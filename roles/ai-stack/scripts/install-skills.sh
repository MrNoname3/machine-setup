#!/usr/bin/env bash
#
# Install this repo's agent skills for Claude Code, opencode and Codex.
#
# Claude Code reads ~/.claude/skills/<name>/SKILL.md and Codex reads
# ~/.agents/skills/<name>/SKILL.md; opencode reads both, and a skill found in
# both is loaded once. Symlinks rather than copies: editing the repo updates
# the installed skill immediately, and `git pull` is the whole update procedure.
#
# Idempotent: safe to re-run.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/install-skills.sh [--dry-run] [-h|--help]

Symlink every skill in skills/ into ~/.claude/skills/ (Claude Code, opencode)
and ~/.agents/skills/ (Codex, opencode), and put executable helpers on PATH via
~/.local/bin.

Options:
  --dry-run   Show what would be done, without changing anything.
  -h, --help  Show this help and exit.
EOF
}

DRY=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dry-run) DRY=1 ;;
    *) printf 'Unknown argument: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SRC_DIR="$REPO_DIR/skills"
SKILL_DSTS=("$HOME/.claude/skills" "$HOME/.agents/skills")
BIN_DST="$HOME/.local/bin"

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY" -eq 1 ]; then printf '\033[1;36m[dry-run]\033[0m %s\n' "$*"; else "$@"; fi; }

[ -d "$SRC_DIR" ] || die "no skills/ directory in $REPO_DIR"

run mkdir -p "${SKILL_DSTS[@]}" "$BIN_DST"

for skill in "$SRC_DIR"/*/; do
  [ -f "${skill}SKILL.md" ] || continue
  name=$(basename "$skill")

  for dst in "${SKILL_DSTS[@]}"; do
    link="$dst/$name"
    # Refuse to clobber a real directory that is not ours — that would be
    # someone else's skill of the same name.
    if [ -e "$link" ] && [ ! -L "$link" ]; then
      warn "$link exists and is not a symlink — skipping it"
      continue
    fi
    say "skill '$name' -> $link"
    run ln -sfn "${skill%/}" "$link"
  done

  # Executables shipped with the skill go on PATH too, so agents can call
  # them by bare name from any directory.
  for f in "$skill"*; do
    if [ ! -f "$f" ] || [ ! -x "$f" ]; then continue; fi
    say "  bin '$(basename "$f")' -> $BIN_DST/$(basename "$f")"
    run ln -sfn "$f" "$BIN_DST/$(basename "$f")"
  done
done

if [ "$DRY" -eq 1 ]; then
  say "Dry run complete. Re-run without --dry-run to apply."
  exit 0
fi

case ":$PATH:" in
  *":$BIN_DST:"*) ;;
  *) warn "$BIN_DST is not on your PATH — add it so the helpers are callable by name." ;;
esac

echo
say "Installed skills:"
for dst in "${SKILL_DSTS[@]}"; do ls -l "$dst"; done
