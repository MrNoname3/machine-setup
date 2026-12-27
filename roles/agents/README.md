# agents

The coding agents' shared equipment, for Claude Code, Codex and opencode alike:
skills, the machine-wide rules, and a guard on the git credentials. Every
machine an agent works on wants it, so it is a role of its own rather than part
of [ai-stack](../ai-stack/README.md), whose opencode config is for the local
models only.

```bash
./scripts/apply.sh <host> --tags agents    # desktop-ryzen-5950x: add -e ansible_become=false
```

## Skills

`files/skills/<name>/SKILL.md` is each skill, and says what it does. Claude
Code discovers skills in `~/.claude/skills/`, Codex in `~/.agents/skills/`,
opencode in both; the role links every skill directory into both, and the
commands in `agents_skill_commands` ([vars/main.yml](vars/main.yml)) into
`~/.local/bin`. The links point into the main checkout, so an edit there
reaches the agents at once and `git pull` is the whole update.

| Skill | In short |
|-------|----------|
| `gitea` | `gitea-api`: the Gitea API and CI runs, with the token never shown to the agent |
| `github` | `github`: gh in a container; reads, forks and pushes to the user's fork, and drafts what the user then submits |
| `host-exec` | whether the shell is a sandbox, and running commands on the host when it is |
| `scratch` | installs and experiments in a throwaway container or venv, never on the host |
| `commits-and-comments` | where each kind of prose goes, and the pre-push privacy pass |
| `audit-findings` | working through a review or analyser report, one proven finding at a time |
| `reverse-engineer` | a binary to annotated C with headless Ghidra, delegated to opencode's agent where there is one |

Skill commands are called by their full path,
`~/.claude/skills/<name>/<command>`: the bare name needs `~/.local/bin` on
PATH, which several shells here lack, and opencode's sandboxing rule refuses a
bare name outside the skill's own directory. Each command is `<command>.sh`,
with a `<command>` symlink beside it for that path. The `github` skill's image,
volume and labels keep the `ai-stack-` prefix they started with, so an
existing gh login stays in use.

`reverse-engineer/ghidra-headless` runs Ghidra in a container without network
on a machine that has no Ghidra flatpak. Its
[Containerfile](files/skills/reverse-engineer/Containerfile) pins the version
and is where an extension goes; the image (1.4 GB) is built on first use.

## Global rules

Rules about the machine rather than a repository ("don't install things on the
host") are in `files/rules/`. The role writes them, in name order, as a marked
block at the top of each agent's global instructions: `~/.claude/CLAUDE.md`,
`~/.config/opencode/AGENTS.md` and `~/.codex/AGENTS.md`. The rest of each file
is the user's. A rule reaches a local model reliably where a skill's
description alone does not.

## Credential guard

The `gitea` and `github` skills keep their tokens out of an agent's context by
never printing them, but a wrapper binds only an agent that chooses to use it:
asked for the token, a local model read `~/.git-credentials` directly
([ai-stack's SECURITY.md](../ai-stack/SECURITY.md) has opencode's guard).

For Claude Code, the role merges a `permissions.deny` rule per file of
`agents_credential_files` ([defaults/main.yml](defaults/main.yml)) into
`~/.claude/settings.json`, keeping the user's other settings. The file tools
(Read, Grep, Glob) then cannot read the git credential store or gh's login. A
Bash `cat` still can, and prefix rules against `cat` would be theatre (`sed`,
`head` and `python` walk around them), so this is one layer, not a wall.

What a leaked token buys is kept small at the source: the Gitea token has the
`write:repository` scope only; gh's login always carries `repo`, `read:org`
and `gist`, so `github logout` and revoking the grant on GitHub end it when it
is no longer needed. A token that was ever printed is rotated.
