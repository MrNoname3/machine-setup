#!/usr/bin/env python3
"""pmu-scripts.py [--c | --header PREFIX [--mhz REPORTED=NAME]...] <trace.mmio> [bar0-map-id]

Follows the writes into the PMU's data memory (address port 0x10a1c0, data
port 0x10a1c4) and prints every script uploaded to 0x5800, the script buffer,
decoded as (nwords << 16 | opcode) followed by its arguments. Other data the
driver places there, which does not end in opcode 0x16, is left out. MARK lines
are printed where they fall, so each script sits in the step that sent it.

With --c, each script is printed as a C array of its raw words instead, named
after the MARK before it and its place after that MARK.

With --header, the memory clock scripts (those that set the memory PLL's
coefficients, 0x132004) become a C header of arrays named
PREFIX_<from>_<to>, one per distinct change: <to> is the memory clock the next
"level ... clocks <core>,<memory>" MARK reports, <from> the one before it, or
"boot" for the first. --mhz renames a reported clock, as in --mhz 793=800.
"""
import re
import sys
from collections.abc import Iterable, Iterator

# A trace event: ("mark", its text) or ("script", its words).
Event = tuple[str, str | list[int]]

BAR0 = 0xd0000000
SCRIPT = 0x5800
LEVEL = re.compile(r"level \d+ clocks \d+,(\d+)")


def decode(words: list[int]) -> list[str]:
    i = 0
    out: list[str] = []
    while i < len(words):
        hdr = words[i]
        n, op = hdr >> 16, hdr & 0xffff
        if n == 0 or i + n > len(words):
            out.append(f"    ?? {' '.join(f'{w:08x}' for w in words[i:])}")
            break
        args = words[i + 1:i + n]
        if op == 0x21 and len(args) % 2 == 0:
            pairs = ' '.join(f"{args[j]:06x}={args[j + 1]:08x}" for j in range(0, len(args), 2))
            out.append(f"    op21 wr   {pairs}")
        else:
            out.append(f"    op{op:02x}      {' '.join(f'{a:08x}' for a in args)}")
        i += n
    return out


def c_array(name: str, words: list[int]) -> str:
    lines = [f"static const u32 {name}[] = {{"]
    for i in range(0, len(words), 6):
        lines.append("\t" + " ".join(f"0x{w:08x}," for w in words[i:i + 6]))
    lines.append("};")
    return "\n".join(lines)


def commands(words: list[int]) -> Iterator[tuple[int, list[int]]]:
    i = 0
    while i < len(words):
        n = words[i] >> 16
        if n == 0:
            return
        yield words[i] & 0xffff, words[i + 1:i + n]
        i += n


def ends_script(words: list[int]) -> bool:
    return any(op == 0x16 for op, _ in commands(words))


def sets_memory_pll(words: list[int]) -> bool:
    return any(op == 0x21 and 0x132004 in args[0::2] for op, args in commands(words))


def events(path: str, bar0: str) -> Iterator[Event]:
    """The trace's MARKs, as ("mark", text), and scripts, as ("script", words)."""
    block_start: int | None = None
    block: list[int] = []

    def flush() -> Iterator[Event]:
        nonlocal block_start, block
        if block_start == SCRIPT and ends_script(block):
            yield "script", block
        block_start, block = None, []

    with open(path, errors="replace") as f:
        for line in f:
            p = line.split()
            if not p:
                continue
            if p[0] == "MARK":
                yield from flush()
                yield "mark", " ".join(p[2:])
                continue
            if p[0] != "W" or p[3] != bar0:
                continue
            off = int(p[4], 16) - BAR0
            if off == 0x10a1c0:
                yield from flush()
                block_start = int(p[5], 16) & 0xfffc
            elif off == 0x10a1c4:
                block.append(int(p[5], 16))
    yield from flush()


def header(evs: Iterable[Event], prefix: str, mhz: dict[str, str]) -> None:
    changes: dict[tuple[str, str], list[int]] = {}
    pending: list[list[int]] = []
    current = "boot"
    for _, data in evs:
        if isinstance(data, list):
            if sets_memory_pll(data):
                pending.append(data)
        elif pending and (m := LEVEL.search(data)):
            target = mhz.get(m.group(1), m.group(1))
            for words in pending:
                key = (current, target)
                if key in changes and changes[key] != words:
                    sys.exit(f"pmu-scripts.py: two different scripts for {current} -> {target}")
                changes.setdefault(key, words)
            pending, current = [], target
    guard = f"__{prefix.upper()}_H__"
    out = ["/* SPDX-License-Identifier: MIT */",
           "/* Memory clock change scripts as the driver hands them to the PMU:",
           " * each command is (nwords << 16 | opcode) followed by its arguments. */",
           f"#ifndef {guard}", f"#define {guard}"]
    for (src, dst), words in changes.items():
        start = "the clocks the VBIOS leaves" if src == "boot" else f"{src} MHz"
        out += ["", f"/* {start} to {dst} MHz */", c_array(f"{prefix}_{src}_{dst}", words)]
    out.append("#endif")
    print("\n".join(out))


def main() -> None:
    args = sys.argv[1:]
    mode = "text"
    prefix = ""
    mhz: dict[str, str] = {}
    rest: list[str] = []
    i = 0
    while i < len(args):
        if args[i] == "--c":
            mode = "c"
        elif args[i] == "--header":
            mode, prefix = "header", args[i + 1]
            i += 1
        elif args[i] == "--mhz":
            reported, name = args[i + 1].split("=")
            mhz[reported] = name
            i += 1
        else:
            rest.append(args[i])
        i += 1
    path = rest[0]
    bar0 = rest[1] if len(rest) > 1 else "3"
    evs = events(path, bar0)

    if mode == "header":
        header(evs, prefix, mhz)
        return
    mark, count = "start", 0
    for _, data in evs:
        if isinstance(data, str):
            mark, count = data, 0
            if mode == "text":
                print(f"== {mark}")
        elif mode == "text":
            print(f"  script ({len(data)} words)")
            print("\n".join(decode(data)))
        else:
            count += 1
            print(f"/* after \"{mark}\", script {count} */")
            print(c_array(f"script_{''.join(c if c.isalnum() else '_' for c in mark)}_{count}", data))


if __name__ == "__main__":
    main()
