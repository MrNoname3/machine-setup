---
name: reverse-engineer
description: Reverse-engineer a binary into readable, annotated C — function names and one-line comments — with the machine's own headless Ghidra. Use when asked to decompile or reverse-engineer an executable or firmware (ESP8266 images included), or to turn a binary into C. Where the machine has opencode with a local model, the heavy work is delegated to its reverse-engineer agent, so an annotated .c file comes out without spending this session's context or any cost; elsewhere you drive the ghidra-re MCP tools (the `ai-re` command) yourself and do the naming.
---

# Reverse-engineering a binary to annotated C

**Headless Ghidra** decompiles the whole binary once (cached by the file's
sha256), and a small tool set — `open_binary`, `list_functions`,
`search_code`, `decompile`, `annotate` (rename + comment, propagated),
`export_c` — works over the result. It is the `ai-re` MCP server; see
[roles/ai-stack/README.md](../../../ai-stack/README.md) (the "Reverse
engineering" section). Nothing needs installing: it uses the host's flatpak
Ghidra, or without one the container `ghidra-headless` builds on first use
(a download of about 1 GB; say so before the first run).

`command -v opencode` decides who reads the code: with it, **delegate**, which
keeps the decompiled code out of your own context; without it, **call the tools
directly**.

## Delegate to the opencode agent

opencode's `reverse-engineer` agent drives the tools on a local model. Hand it
the whole job and read only the `.c` file it writes:

```bash
opencode run --agent reverse-engineer --auto --archived \
  "Reverse-engineer <path-to-binary>: understand it, give functions meaningful
   names and one-line comments, and export the annotated C to <out>.c"
```

- `--auto` approves the tool calls; `--archived` keeps the run out of the
  session list. The model is local (no API cost), so a long run is fine.
- The deliverable is `<out>.c`. Read **that file**, not the raw decompilation,
  to stay context-frugal.
- **Raw firmware** with no ELF/PE/Mach-O header: tell the agent the Ghidra
  language id and load address, e.g. "it is raw ARC firmware, processor
  ARC:LE:32:default, base 0x0". Common ids: `ARC:LE:32:default`,
  `Xtensa:LE:32:default`.
- If the background opencode service is wedged (an error about a missing
  directory), add `--standalone` to run a fresh private server.
- Two drivers exist for the same workflow: `reverse-engineer` (gpt-oss) and
  `reverse-engineer-glimmer` (Muse Glimmer). If one names a binary's functions
  poorly, try the other.

## Call the tools directly

The tools are the `ghidra-re` MCP server. In this repository `.mcp.json` wires
it; for every other project, `claude mcp add --scope user ghidra-re --
~/.claude/skills/reverse-engineer/ai-re` does. Also useful beside opencode, to
steer to one function rather than annotate the whole binary.

1. `open_binary`. Ghidra runs only on the first one of a given file, from half
   a minute to many for a large firmware; the decompiled corpus is cached under
   `$XDG_CACHE_HOME/ai-re`, so later calls are instant.
2. Find what matters with `search_code` (strings, constants, calls) and
   `list_functions`; `decompile` those functions one at a time, never the lot.
3. `annotate` each function as you understand it: its callers read better at
   once. Names and comments live in the server until `export_c` writes them.
4. `export_c`, and hand over the file rather than pasting it.

What `decompile` returns goes to the cloud model you run on. For a binary the
user calls confidential, say so first and offer the machine with opencode.

## ESP8266 firmware

`open_binary` recognises an ESP8266 image by itself (esptool's versions 1 and
2, the RTOS SDK's, and an Arduino or PlatformIO `firmware.bin` or flash dump
with its boot loader) and loads each segment at its address; give no
`processor`. Calls to `0x4000xxxx` go to the boot ROM, which is not in the
image: the SDK's `eagle.rom.addr.v6.ld` names those addresses. The old SDK's
image without OTA keeps its flash code in a second file (`0x10000.bin`), which
is raw: `Xtensa:LE:32:default`, base `0x40210000`; its constants then show as
`DAT_…` rather than by value.

## Static libraries

`open_binary` takes an object file, not an `.a` archive. Merge the archive into
one object with its own toolchain first, which keeps every symbol and shows
calls between its members by name:
`<target>-ld -r --whole-archive -o lib.o lib.a` (`xtensa-lx106-elf-ld` for the
ESP8266 SDK's). Addresses are then Ghidra's own, and a function named under
"Unable to disassemble EXTERNAL block" is one the library only calls.

## What it is good and bad at

opencode's local 20B model reads and annotates decompiled code reliably. It is **weak
at navigating an unfamiliar stripped firmware to a single buggy function on its
own** — for a specific bug hunt, find the area yourself (drive the tools
directly, or point the agent at the function) rather than asking it to search
blind.
