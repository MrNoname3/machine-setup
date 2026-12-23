---
name: reverse-engineer
description: Reverse-engineer a binary into readable, annotated C — function names and one-line comments — with the machine's local headless-Ghidra pipeline, no cloud model and no cost. Use when asked to decompile or reverse-engineer an executable or firmware, or to turn a binary into C. The heavy work is delegated to opencode's reverse-engineer agent (a local gpt-oss driving the ghidra-re tools), so a binary goes in and an annotated .c file comes out without spending this session's context on pages of decompiled code. The same tools are also callable directly as the ghidra-re MCP (the `ai-re` command) when you need fine control.
---

# Reverse-engineering a binary to annotated C

The machine has a local pipeline for this: **headless Ghidra** decompiles the
whole binary once (cached by the file's sha256), and a small tool set —
`open_binary`, `list_functions`, `search_code`, `decompile`, `annotate`
(rename + comment, propagated), `export_c` — works over the result. It lives in
the `ai-stack` role as the `ai-re` MCP server; see
[roles/ai-stack/README.md](../../../ai-stack/README.md) (the "Reverse
engineering" section). Nothing needs installing — it uses the host's flatpak
Ghidra.

There are two ways in. **Prefer delegation**: it keeps the decompiled code out
of your own context.

## Delegate to the opencode agent (default)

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

## Call the tools directly (fine control)

The same tools are the `ghidra-re` MCP server, run by the `ai-re` command. In
this repository `.mcp.json` wires it, so `ghidra_re_open_binary`,
`ghidra_re_decompile`, `ghidra_re_annotate`, `ghidra_re_export_c` and the rest
are callable here directly — useful when you want to steer to one function
rather than annotate the whole binary. Elsewhere, `claude mcp add ghidra-re --
ai-re` adds it, or run `ai-re` as a plain MCP stdio server.

Ghidra runs only on the first `open_binary` of a given file; the decompiled
corpus is cached under `$XDG_CACHE_HOME/ai-re`, so later calls are instant.

## What it is good and bad at

The local 20B model reads and annotates decompiled code reliably. It is **weak
at navigating an unfamiliar stripped firmware to a single buggy function on its
own** — for a specific bug hunt, find the area yourself (drive the tools
directly, or point the agent at the function) rather than asking it to search
blind.
