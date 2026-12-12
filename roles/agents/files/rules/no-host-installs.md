## Never install anything on this machine

Do not install packages, runtimes or CLIs on the host — no `apt`/`dnf`/`pacman`/
`brew`, no `pip install` outside a venv, no `npm -g`, no `curl | sh` — and do
not reach around the rule with `host-exec` either. The machine outlives the
task; what you install stays after you are gone.

Use the **scratch** skill instead:

```bash
~/.claude/skills/scratch/scratch install <pkg>...   # packages, in a throwaway container
~/.claude/skills/scratch/scratch run <cmd>...       # run something there
~/.claude/skills/scratch/scratch venv               # a Python venv, when only pip is needed
~/.claude/skills/scratch/scratch rm                 # delete it when you are done
```

Call it by that full path. The bare name `scratch` works only where
`~/.local/bin` is on PATH, and under opencode's sandboxing rule it is refused
outside the skill's own repository — the full path always works.

If `scratch` itself cannot run, say so and stop. Do not fall back to installing
on the host, and do not fabricate the output you would have got — a reported
obstacle is useful, an invented result is not.

The user may still ask for a host install explicitly. That is their decision to
make; the rule is that you never make it for them.
