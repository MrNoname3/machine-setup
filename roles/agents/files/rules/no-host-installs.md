## Never install anything on this machine

No packages, runtimes or CLIs on the host: no `apt`/`dnf`/`pacman`/`brew`, no
`pip install` outside a venv, no `npm -g`, no `curl | sh`, and no detour
through `host-exec`. Use the **scratch** skill by its full path (opencode's
sandbox refuses the bare name):

```bash
~/.claude/skills/scratch/scratch install <pkg>... | run <cmd>...  # throwaway container
~/.claude/skills/scratch/scratch venv | rm                        # Python venv; clean up
```

If scratch cannot run, say so and stop: never install on the host instead, and
never invent the output. A host install happens only when the user asks for it.
