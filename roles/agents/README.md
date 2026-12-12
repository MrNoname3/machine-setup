# agents

The coding agents' shared equipment, for Claude Code, Codex and opencode alike:
skills, the machine-wide rules, and a guard on the git credentials. Every
machine an agent works on wants it, so it is a role of its own rather than part
of [ai-stack](../ai-stack/README.md), whose opencode config is for the local
models only.

```bash
./scripts/apply.sh <host> --tags agents    # desktop-bazzite: add -e ansible_become=false
```

## Skills

`files/skills/` holds the skills. Claude Code discovers skills in
`~/.claude/skills/`, Codex in `~/.agents/skills/`, and opencode in both; the
role links every directory with a `SKILL.md` into both, and the commands in
`agents_skill_commands` ([vars/main.yml](vars/main.yml)) into `~/.local/bin`.
The links point into the main checkout, so an edit there reaches the agents at
once and `git pull` is the whole update.

| Skill | What it does |
|-------|--------------|
| `gitea` | Manage the Gitea instance (repos, descriptions, PRs, issues, CI runs and logs, raw API) through `gitea-api`, a wrapper that reads the token from git's credential helper, passes it to curl over stdin so it never appears in `ps`, and scrubs it from all output. The agent never sees the credential. |
| `github` | GitHub through `github`, which runs gh in a container with its login in a podman volume, so nothing is installed and the token never reaches the agent. Read-only gh passes through; fork and push to the user's own fork are allowed, the latter only for commits carrying the GitHub noreply address. Nothing is published under the user's name: `github draft` prints a GitHub page with the PR or issue filled in, and the user reviews and submits it. |
| `host-exec` | Answer "am I in a sandbox?" and run commands on the real host when the answer is yes. A containerised shell makes an installed program look missing and a running service look stopped; `host-exec --check` settles it instead of letting an agent guess. Reports `native` plainly on a bare machine and passes commands straight through, so it never invents a sandbox that isn't there. |
| `scratch` | Keep installs off the host. `scratch install` / `scratch run` put packages and experiments in a throwaway podman box that mounts the current directory at `/work`; `scratch venv` covers Python-only needs; `scratch list` / `scratch rm` make cleanup possible. Deliberately not distrobox: that mounts the real `$HOME`, which is what we are protecting. |
| `commits-and-comments` | Where each kind of prose belongs in a change, and the pass to run before pushing — including the scan that keeps a private forge's hostname, a token or a home path out of what gets published. |
| `audit-findings` | How to work through a review or static-analyser list: confirm each finding against the code before fixing it, and prove a fix by making the test fail without it. |


Call skill helpers by their full path — `~/.claude/skills/<name>/<helper>`. The
bare name needs `~/.local/bin` on PATH, which several shells here do not have,
and opencode's sandboxing rule refuses a bare name outside the skill's own
directory.

The executables keep their bare names (`gitea-api`, `github`, `host-exec`,
`scratch`): they are what the agents call. The `github` skill's image, volume
and labels keep the `ai-stack-` prefix of the repository they started in, so
an existing gh login and the boxes already built stay in use.

## Global rules

Some instructions are about the machine rather than any one repository — "don't
install things on the host" is as true in a scratch directory as in a checkout.
Those live in `files/rules/`, and the role writes them, in name order, as a
marked block at the top of the file each agent reads globally:
`~/.claude/CLAUDE.md` (Claude Code), `~/.config/opencode/AGENTS.md` (opencode)
and `~/.codex/AGENTS.md` (Codex). The rest of each file is the user's.

A rule reaches the local model reliably; a skill's description alone does not.
It reached for `scratch` only once the rule was in place, and it still writes
commit messages without opening `commits-and-comments` unless the skill is
named in the prompt.

## Credential guard

The `gitea` and `github` skills keep their tokens out of an agent's context by
never printing them, but that binds only an agent that uses them. The role adds
a `permissions.deny` rule per file of `agents_credential_files`
([defaults/main.yml](defaults/main.yml)) to `~/.claude/settings.json`, merged
into the user's settings, so Claude Code's file tools (Read, Grep, Glob) cannot
read the git credential store or gh's login. A Bash `cat` still can: this is
one layer, not a wall. See [ai-stack's SECURITY.md](../ai-stack/SECURITY.md)
for the reasoning, and opencode's half of it.
