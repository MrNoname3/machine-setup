#!/usr/bin/env python3
"""ai-re - a headless-Ghidra reverse-engineering MCP server for opencode.

Give it a binary and it decompiles every function once (Ghidra headless, cached
by the file's sha256), then serves a small, context-frugal tool set over the
result: list/search/decompile functions, record renames and comments, and
export annotated C to a file. Ghidra runs a single time per binary; every other
call reads the cache, so the model spends its context on the code, not on
re-analysis.

Speaks MCP over stdio (newline-delimited JSON-RPC 2.0). stdlib only, no pip
dependencies, so it needs nothing installed on the host.

Ghidra is found in this order: $AI_RE_HEADLESS (a full analyzeHeadless command),
analyzeHeadless on PATH, the org.ghidra_sre.Ghidra flatpak, then the container
of the reverse-engineer skill (ghidra-headless.sh). The cache lives under
$XDG_CACHE_HOME/ai-re (regenerable; safe to delete).

Ghidra has the Xtensa processor but no loader for ESP8266 images, so those are
rewritten as an ELF first (esp8266_elf).
"""
import hashlib
import json
import os
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
from collections.abc import Callable
from typing import Any

PROTOCOL = "2025-06-18"


def _cache_root() -> str:
    """Where the per-binary corpus is cached.

    Normally $XDG_CACHE_HOME/ai-re. Inside a flatpak sandbox that variable
    points at the app's own ~/.var/app/<app> dir, which the host Ghidra flatpak
    (--filesystem=home) cannot read; fall back to the real ~/.cache, a plain
    home path both the sandbox and the host flatpak can reach."""
    if os.path.exists("/.flatpak-info"):
        return os.path.join(os.path.expanduser("~/.cache"), "ai-re")
    base = os.environ.get("XDG_CACHE_HOME", os.path.expanduser("~/.cache"))
    return os.path.join(base, "ai-re")


CACHE = _cache_root()
CONTAINER_HEADLESS = os.path.expanduser(
    "~/.claude/skills/reverse-engineer/ghidra-headless")
DECOMP_CAP = 8000          # chars returned by decompile for one function
SEARCH_CAP = 40            # lines returned by search_code
LIST_CAP = 40              # functions returned by list_functions

# Decompile every function to stdout, each headed by its entry and name, plus a
# META line with the language, image base and entry point. Built once per binary.
DUMPALL_JAVA = r"""
import ghidra.app.script.GhidraScript;
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileOptions;
import ghidra.app.decompiler.DecompileResults;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionIterator;

public class DumpAll extends GhidraScript {
    public void run() throws Exception {
        println("######## META lang=" + currentProgram.getLanguageID()
            + " base=" + currentProgram.getImageBase()
            + " entry=" + currentProgram.getMinAddress()
            + " name=" + currentProgram.getName());
        DecompInterface d = new DecompInterface();
        // The program's own options put a constant read from read-only memory
        // into the code; Xtensa loads nearly every constant that way.
        DecompileOptions options = new DecompileOptions();
        options.grabFromProgram(currentProgram);
        d.setOptions(options);
        d.openProgram(currentProgram);
        FunctionIterator it = currentProgram.getFunctionManager().getFunctions(true);
        int n = 0;
        while (it.hasNext() && !monitor.isCancelled()) {
            Function f = it.next();
            println("######## ram:" + f.getEntryPoint() + " " + f.getName());
            DecompileResults r = d.decompileFunction(f, 60, monitor);
            if (r != null && r.decompileCompleted())
                println(r.getDecompiledFunction().getC());
            else
                println("### DECOMP FAILED");
            n++;
        }
        println("######## TOTAL " + n);
        d.dispose();
    }
}
"""


# --------------------------------------------------------------------------- #
# Ghidra headless
# --------------------------------------------------------------------------- #
def in_sandbox() -> bool:
    """True inside a flatpak sandbox (e.g. an agent in the VS Code flatpak),
    where flatpak itself is unavailable but the host is reachable through
    flatpak-spawn."""
    return os.path.exists("/.flatpak-info") and bool(shutil.which("flatpak-spawn"))


def headless_cmd() -> list[str]:
    """The argv that runs analyzeHeadless on the host, however Ghidra is
    installed. In a sandbox this names the host's flatpak binary; analyze()
    wraps the whole command in flatpak-spawn to reach it."""
    env = os.environ.get("AI_RE_HEADLESS")
    if env:
        return env.split()
    found = shutil.which("analyzeHeadless")
    if found:
        return [found]
    app = os.environ.get("AI_RE_FLATPAK", "org.ghidra_sre.Ghidra")
    if not has_flatpak(app) and os.path.exists(CONTAINER_HEADLESS):
        return [CONTAINER_HEADLESS]
    return ["flatpak", "run",
            "--command=/app/lib/ghidra/support/analyzeHeadless", app]


def has_flatpak(app: str) -> bool:
    """Whether the host has the flatpak, asked from a sandbox too."""
    host = ["flatpak-spawn", "--host"] if in_sandbox() else []
    try:
        return subprocess.run([*host, "flatpak", "info", app],
                              stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL).returncode == 0
    except FileNotFoundError:
        return False


# --------------------------------------------------------------------------- #
# ESP8266 images
# --------------------------------------------------------------------------- #
# Where an ESP8266 segment may load, with the ELF flags (R=4, W=2, X=1) of each
# region. Instruction RAM counts as read-only: it holds code and its constants,
# which are shown by value only then. An ESP32 image has the same magic but other
# addresses.
ESP8266_REGIONS = (
    (0x3FFE8000, 0x40000000, 6),     # data RAM
    (0x40100000, 0x40110000, 5),     # instruction RAM
    (0x40200000, 0x40300000, 5),     # memory-mapped flash
)
ESP8266_FLASH = 0x40200000
Segment = tuple[int, int, bytes]     # load address, ELF flags, content


def esp8266_region(addr: int, size: int) -> int | None:
    """The ELF flags for a segment, or None where the chip has no memory."""
    for start, end, flags in ESP8266_REGIONS:
        if start <= addr and addr + size <= end:
            return flags
    return None


def esp8266_segments(data: bytes, at: int) -> tuple[int, list[Segment]] | None:
    """The entry point and segments of the image at an offset, or None if there
    is no ESP8266 image there."""
    segments: list[Segment] = []
    if data[at:at + 2] == b"\xea\x04":
        # Version 2 (the SDK's OTA slots): the flash code comes first, without
        # an address, as it runs from where it is stored. A slot saved on its
        # own is taken for the first one, which is at 0x1000.
        if len(data) < at + 16:
            return None
        size = struct.unpack_from("<I", data, at + 12)[0]
        where = ESP8266_FLASH + (at or 0x1000) + 16
        code = data[at + 16:at + 16 + size]
        if len(code) != size or esp8266_region(where, size) is None:
            return None
        segments.append((where, 5, code))
        at += 16 + size
    if len(data) < at + 8 or data[at] != 0xE9:
        return None
    count = data[at + 1]
    entry = struct.unpack_from("<I", data, at + 4)[0]
    # The RTOS SDK's images have 16 more header bytes, as an ESP32's do.
    for pos in (at + 8, at + 24):
        found: list[Segment] = []
        for _ in range(count):
            if len(data) < pos + 8:
                break
            addr, size = struct.unpack_from("<II", data, pos)
            flags = esp8266_region(addr, size)
            if flags is None or pos + 8 + size > len(data):
                break
            found.append((addr, flags, data[pos + 8:pos + 8 + size]))
            pos += 8 + size
        if count and len(found) == count:
            return entry, segments + found
    return None


def esp8266_elf(data: bytes) -> bytes | None:
    """An ESP8266 firmware image or flash dump as an Xtensa ELF, or None if it
    is not one. A boot loader at 0 is passed over for the application at
    0x1000."""
    image = esp8266_segments(data, 0x1000) or esp8266_segments(data, 0)
    if image is None:
        return None
    entry, segments = image
    offset = 52 + 32 * len(segments)
    headers = struct.pack("<16sHHIIIIIHHHHHH", b"\x7fELF\x01\x01\x01",
                          2, 94, 1, entry, 52, 0, 0, 52, 32, len(segments),
                          40, 0, 0)
    body = b""
    for addr, flags, content in segments:
        headers += struct.pack("<IIIIIIII", 1, offset + len(body), addr, addr,
                               len(content), len(content), flags, 1)
        body += content
    return headers + body


def sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def analyze(binary: str, processor: str | None = None,
            base: str | None = None) -> str:
    """Run Ghidra once; return the raw DumpAll corpus text. Raises on failure.

    The binary is copied into the per-sha cache dir and analysed from there, so
    Ghidra (which may be a flatpak with its own view of the filesystem) never
    needs to reach outside the cache.
    """
    sha = sha256(binary)
    workdir = os.path.join(CACHE, sha)
    os.makedirs(workdir, exist_ok=True)
    local = os.path.join(workdir, "input.bin")
    with open(binary, "rb") as fh:
        elf = None if processor else esp8266_elf(fh.read())
    if elf:
        with open(local, "wb") as fh:
            fh.write(elf)
    else:
        shutil.copyfile(binary, local)
    script = os.path.join(workdir, "DumpAll.java")
    with open(script, "w") as fh:
        fh.write(DUMPALL_JAVA)

    # Ghidra rejects any project-path element that starts with '.', so the
    # project cannot live under ~/.cache; run it in a dot-free temp dir in
    # $HOME (where the flatpak can reach it) and delete it afterwards.
    proj = tempfile.mkdtemp(prefix="ai-re-", dir=os.path.expanduser("~"))
    try:
        cmd = [*headless_cmd(),
               proj, "re", "-import", local,
               "-scriptPath", workdir, "-postScript", "DumpAll.java",
               "-deleteProject", "-analysisTimeoutPerFile", "900"]
        if processor:
            cmd += ["-processor", processor, "-loader", "BinaryLoader"]
            if base:
                cmd += ["-loader-baseAddr", base]
        elif base:
            cmd += ["-loader-baseAddr", base]
        # Write Ghidra's output to a file, then read it back. In a sandbox the
        # redirect must run host-side: a stdout fd handed to the host across
        # the flatpak-spawn portal is truncated, but a file the host shell
        # opens itself (on the home filesystem both sides share) is not.
        out_path = os.path.join(workdir, "ghidra.out")
        if in_sandbox():
            inner = f"exec {shlex.join(cmd)} > {shlex.quote(out_path)} 2>&1"
            subprocess.run(["flatpak-spawn", "--host", "sh", "-c", inner],
                           timeout=1800)
        else:
            with open(out_path, "w") as outfh:
                subprocess.run(cmd, stdout=outfh, stderr=subprocess.STDOUT,
                               timeout=1800)
        with open(out_path, encoding="utf-8", errors="replace") as fh:
            corpus = fh.read()
    finally:
        shutil.rmtree(proj, ignore_errors=True)
    if "######## TOTAL" not in corpus:
        raise RuntimeError("Ghidra produced no functions. Last output:\n"
                           + corpus[-1500:])
    return corpus


# --------------------------------------------------------------------------- #
# Corpus model (one loaded binary = a session)
# --------------------------------------------------------------------------- #
class Corpus:
    def __init__(self, text: str) -> None:
        self.meta: str = ""
        self.order: list[str] = []                 # addresses in Ghidra's order
        self.funcs: dict[str, dict[str, str]] = {}  # addr -> orig/name/code/comment
        self._parse(text)

    def _parse(self, text: str) -> None:
        cur: str | None = None
        buf: list[str] = []
        for raw in text.splitlines(keepends=True):
            line = re.sub(r"^INFO  DumpAll\.java> ", "", raw)
            line = re.sub(r" \(GhidraScript\)\s*$", "", line.rstrip("\n")) + "\n"
            if line.startswith("######## META "):
                self.meta = line[len("######## META "):].strip()
                continue
            m = re.match(r"^######## ram:([0-9a-fA-Fx]+)\s+(\S+)", line)
            if m or line.startswith("######## TOTAL"):
                if cur is not None:
                    self.funcs[cur]["code"] = "".join(buf)
                buf = []
                if m:
                    addr = m.group(1).lower().replace("0x", "")
                    cur = addr
                    self.order.append(addr)
                    self.funcs[addr] = {"orig": m.group(2), "name": m.group(2),
                                        "code": "", "comment": ""}
            else:
                buf.append(line)

    def resolve(self, key: str | None) -> str | None:
        """Find an address by address (any form) or by current/original name."""
        if not key:
            return None
        k = key.lower().replace("0x", "").lstrip("0") or "0"
        for a in self.order:
            if a.lstrip("0") == k or a == k:
                return a
        for a in self.order:
            f = self.funcs[a]
            if key in (f["name"], f["orig"]):
                return a
        return None

    def rendered(self, addr: str) -> str:
        """The function's C with every rename applied and its comment on top."""
        code = self.funcs[addr]["code"]
        for a in self.order:
            f = self.funcs[a]
            if f["name"] != f["orig"]:
                code = re.sub(r"\b" + re.escape(f["orig"]) + r"\b",
                              f["name"], code)
        c = self.funcs[addr]["comment"]
        head = f"/* {c.replace('*/', '* /')} */\n" if c else ""
        return head + code


SESSIONS: dict[str, Corpus] = {}          # single active binary, keyed "current"


def current() -> Corpus:
    s = SESSIONS.get("current")
    if s is None:
        raise RuntimeError("No binary is open. Call open_binary first.")
    return s


# --------------------------------------------------------------------------- #
# Tools
# --------------------------------------------------------------------------- #
def tool_open_binary(path: str, processor: str | None = None,
                     base_address: str | None = None) -> str:
    path = os.path.abspath(os.path.expanduser(path))
    if not os.path.isfile(path):
        raise RuntimeError(f"No such file: {path}")
    sha = sha256(path)
    cached = os.path.join(CACHE, sha, "corpus.txt")
    reused = os.path.isfile(cached)
    if reused:
        with open(cached, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    else:
        text = analyze(path, processor, base_address)
    corp = Corpus(text)
    # Only persist an analysis that actually found functions: a 0-function
    # result (e.g. a truncated or wrong input) must not stick in the cache and
    # shadow a later retry of the same file.
    if not reused and corp.order:
        with open(cached, "w", encoding="utf-8") as fh:
            fh.write(text)
    SESSIONS["current"] = corp
    top = sorted(corp.order, key=lambda a: -len(corp.funcs[a]["code"]))[:12]
    lines = "\n".join(f"{a}  {corp.funcs[a]['name']}" for a in top)
    note = "  (reused cached analysis)" if reused else ""
    return (f"Opened {os.path.basename(path)}\n{corp.meta}\n"
            f"functions: {len(corp.order)}{note}\n\n"
            f"Largest functions (likely the meatiest logic):\n{lines}\n\n"
            "Now orient with list_functions / search_code, decompile the ones "
            "that matter, annotate them, then export_c.")


def tool_list_functions(contains: str | None = None, offset: int = 0,
                        limit: int = LIST_CAP) -> str:
    corp = current()
    sel = corp.order
    if contains:
        c = contains.lower()
        sel = [a for a in corp.order if c in corp.funcs[a]["name"].lower()]
    offset = int(offset or 0)
    limit = min(int(limit or LIST_CAP), 200)
    page = sel[offset:offset + limit]
    rows = "\n".join(f"{a}  {corp.funcs[a]['name']}" for a in page)
    more = len(sel) - offset - len(page)
    match = f" matching '{contains}'" if contains else ""
    tail = f"\n... (+{more} more; raise offset)" if more > 0 else ""
    return (f"{len(sel)} function(s){match}. "
            f"Showing {offset}-{offset + len(page)}:\n{rows}{tail}")


def tool_decompile(target: str) -> str:
    corp = current()
    a = corp.resolve(target)
    if not a:
        raise RuntimeError(f"No function matches '{target}'. Use list_functions "
                           "or search_code to find one.")
    body = f"// {a}  {corp.funcs[a]['name']}\n{corp.rendered(a)}"
    if len(body) > DECOMP_CAP:
        body = body[:DECOMP_CAP] + "\n// ... (truncated)\n"
    return body


def tool_search_code(pattern: str, max_results: int = SEARCH_CAP) -> str:
    corp = current()
    try:
        rx = re.compile(pattern)
    except re.error as e:
        raise RuntimeError(f"Bad regex: {e}") from e
    cap = min(int(max_results or SEARCH_CAP), 200)
    hits: list[str] = []
    for a in corp.order:
        for ln in corp.rendered(a).splitlines():
            if rx.search(ln):
                hits.append(f"{a}  {ln.strip()}")
                if len(hits) >= cap + 1:
                    break
        if len(hits) >= cap + 1:
            break
    if not hits:
        return "(no match)"
    extra = len(hits) - cap
    tail = "\n... (more; narrow the pattern)" if extra > 0 else ""
    return "\n".join(hits[:cap]) + tail


def tool_annotate(target: str, new_name: str | None = None,
                  comment: str | None = None, name: str | None = None) -> str:
    corp = current()
    a = corp.resolve(target)
    if not a:
        raise RuntimeError(f"No function matches '{target}'.")
    new_name = new_name or name          # accept 'name' as an alias
    done: list[str] = []
    if new_name:
        if not re.match(r"^[A-Za-z_]\w*$", new_name):
            raise RuntimeError("new_name must be a C identifier.")
        corp.funcs[a]["name"] = new_name
        done.append(f"renamed to {new_name}")
    if comment:
        corp.funcs[a]["comment"] = comment
        done.append("comment set")
    if not done:
        raise RuntimeError("Give new_name and/or comment.")
    return f"{a}: {', '.join(done)}"


def tool_export_c(path: str | None = None) -> str:
    corp = current()
    if not path:
        path = os.path.join(os.getcwd(), "decompiled.re.c")
    path = os.path.abspath(os.path.expanduser(path))
    renamed = sum(1 for a in corp.order
                  if corp.funcs[a]["name"] != corp.funcs[a]["orig"])
    commented = sum(1 for a in corp.order if corp.funcs[a]["comment"])
    counts = f"{len(corp.order)} functions, {renamed} renamed, {commented} commented"
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(f"/* Reverse-engineered from {corp.meta} by ai-re.\n"
                 f"   {counts} */\n\n")
        for a in corp.order:
            fh.write(f"// {a}  {corp.funcs[a]['name']}\n")
            fh.write(corp.rendered(a))
            fh.write("\n")
    return (f"Wrote {path}\n{counts}. The file holds the full annotated C; you "
            "do not need to read it back.")


TOOLS: list[dict[str, Any]] = [
    {"name": "open_binary",
     "description": "Decompile a binary with Ghidra (once per file; cached by "
     "content hash) and make it the active program. Auto-detects ELF/PE/Mach-O and "
     "ESP8266 firmware images. "
     "For raw firmware with no container, pass processor (a Ghidra language id "
     "such as 'ARC:LE:32:default' or 'Xtensa:LE:32:default') and optionally "
     "base_address (hex, e.g. '0x0'). Returns a summary and the largest "
     "functions; it does NOT dump all the code. Call this first.",
     "schema": {"type": "object", "properties": {
         "path": {"type": "string", "description": "Path to the binary."},
         "processor": {"type": "string",
                       "description": "Ghidra language id for raw firmware."},
         "base_address": {"type": "string",
                          "description": "Load address (hex) for raw firmware."}},
         "required": ["path"]}},
    {"name": "list_functions",
     "description": "List function entry addresses and current names, paginated. "
     "Optionally filter by a substring of the name (e.g. 'FUN_' for unnamed "
     "ones). Cheap; use it to orient without pulling code.",
     "schema": {"type": "object", "properties": {
         "contains": {"type": "string"},
         "offset": {"type": "integer"},
         "limit": {"type": "integer"}}}},
    {"name": "search_code",
     "description": "Regex-search the decompiled C of every function; returns "
     "matching lines tagged with the address of the function they are in. The "
     "way to find a constant, string, called function or code pattern without "
     "reading everything.",
     "schema": {"type": "object", "properties": {
         "pattern": {"type": "string"},
         "max_results": {"type": "integer"}},
         "required": ["pattern"]}},
    {"name": "decompile",
     "description": "Return the decompiled C of one function, by address or by "
     "its current/original name, with every rename you have made already "
     "applied. Read functions one at a time rather than dumping many.",
     "schema": {"type": "object", "properties": {
         "target": {"type": "string"}},
         "required": ["target"]}},
    {"name": "annotate",
     "description": "Record a rename and/or a one-line comment for a function. "
     "The rename propagates to every later decompile/search/export, so naming a "
     "function makes all its callers readable. Do this as you understand each "
     "function; it is how the final C gets meaningful names and notes.",
     "schema": {"type": "object", "properties": {
         "target": {"type": "string"},
         "new_name": {"type": "string",
                      "description": "A C identifier, or omit to keep the name."},
         "comment": {"type": "string",
                     "description": "One line on what the function does."}},
         "required": ["target"]}},
    {"name": "export_c",
     "description": "Write the full annotated C (all functions, with your "
     "renames and comments applied) to a file and return its path. This is the "
     "deliverable; the C is NOT returned into the conversation, so call it when "
     "the annotation is done rather than pasting code back.",
     "schema": {"type": "object", "properties": {
         "path": {"type": "string",
                  "description": "Output path; defaults to decompiled.re.c "
                  "in the working directory."}}}},
]

DISPATCH: dict[str, Callable[..., str]] = {
    "open_binary": tool_open_binary,
    "list_functions": tool_list_functions,
    "search_code": tool_search_code,
    "decompile": tool_decompile,
    "annotate": tool_annotate,
    "export_c": tool_export_c,
}


# --------------------------------------------------------------------------- #
# MCP stdio loop
# --------------------------------------------------------------------------- #
def send(obj: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def handle(req: dict[str, Any]) -> dict[str, Any] | None:
    mid: Any = req.get("id")
    method: Any = req.get("method")
    params: dict[str, Any] = req.get("params") or {}
    if method == "initialize":
        return {"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": params.get("protocolVersion", PROTOCOL),
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "ai-re", "version": "1.0.0"}}}
    if method in ("notifications/initialized", "initialized"):
        return None
    if method == "ping":
        return {"jsonrpc": "2.0", "id": mid, "result": {}}
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": mid, "result": {"tools": [
            {"name": t["name"], "description": t["description"],
             "inputSchema": t["schema"]} for t in TOOLS]}}
    if method == "tools/call":
        name: Any = params.get("name")
        args: dict[str, Any] = params.get("arguments") or {}
        fn = DISPATCH.get(name)
        if not fn:
            return {"jsonrpc": "2.0", "id": mid,
                    "error": {"code": -32601, "message": f"no such tool: {name}"}}
        try:
            text = fn(**args)
            is_err = False
        except Exception as e:                       # report, never crash
            text = f"Error: {e}"
            is_err = True
        return {"jsonrpc": "2.0", "id": mid, "result": {
            "content": [{"type": "text", "text": text}], "isError": is_err}}
    if mid is not None:
        return {"jsonrpc": "2.0", "id": mid,
                "error": {"code": -32601, "message": f"unknown method: {method}"}}
    return None


def main() -> None:
    os.makedirs(CACHE, exist_ok=True)
    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        try:
            req: Any = json.loads(line)
        except ValueError:
            continue
        resp = handle(req)
        if resp is not None:
            send(resp)


if __name__ == "__main__":
    main()
