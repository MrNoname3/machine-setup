#!/usr/bin/env bash
#
# Install this repo's global agent rules for Claude Code, opencode and Codex.
#
# Why global and not per-project: the rules here are about the machine, not
# about any one repository — "don't install things on the host" is as true in
# a scratch directory as it is in a checkout. A project-level AGENTS.md would
# only fire inside that project, which is exactly where the rule is least
# needed.
#
# Why a marked block rather than a whole file: these files are the user's, and
# may already hold their own instructions. Everything between the markers is
# ours to rewrite; everything outside is left untouched.
#
# Where they land:
#   ~/.claude/CLAUDE.md              read by Claude Code
#   ~/.config/opencode/AGENTS.md     read by opencode (it also falls back to
#                                    the Claude Code file, but relying on a
#                                    fallback makes the behaviour depend on
#                                    what else exists, so write both)
#   ~/.codex/AGENTS.md               read by Codex ($CODEX_HOME if set)
#
# Idempotent: safe to re-run.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/install-agent-rules.sh [--dry-run] [--remove] [-h|--help]

Insert (or refresh) this repo's rules/*.md as a marked block in the global
instruction files that Claude Code, opencode and Codex read.

Options:
  --dry-run   Show what would be written, without changing anything.
  --remove    Take the block out again, leaving the rest of the files alone.
  -h, --help  Show this help and exit.
EOF
}

DRY=0; REMOVE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dry-run) DRY=1 ;;
    --remove)  REMOVE=1 ;;
    *) printf 'Unknown argument: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
RULES_DIR="$REPO_DIR/rules"

BEGIN="<!-- BEGIN ai-stack agent rules — managed by scripts/install-agent-rules.sh -->"
END="<!-- END ai-stack agent rules -->"

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ -d "$RULES_DIR" ] || die "no rules/ directory in $REPO_DIR"

# Inside a flatpak sandbox $XDG_CONFIG_HOME is redirected, so the opencode file
# would land somewhere the real opencode never reads — and silently, since the
# write succeeds. ~/.claude is not redirected, so only one of the two targets
# is affected; refusing both is still right, because a half-installed rule set
# is worse than none.
if [ -f /.flatpak-info ]; then
  die "running inside a flatpak sandbox, where \$XDG_CONFIG_HOME points at
       ${XDG_CONFIG_HOME:-unset}
       The opencode rules would be written where nothing reads them. Run this on
       the host instead:  host-exec ${BASH_SOURCE[0]}"
fi

TARGETS=(
  "$HOME/.claude/CLAUDE.md"
  "${XDG_CONFIG_HOME:-$HOME/.config}/opencode/AGENTS.md"
  "${CODEX_HOME:-$HOME/.codex}/AGENTS.md"
)

# Build the block once: every rules/*.md, in name order so the result is stable.
build_block() {
  printf '%s\n' "$BEGIN"
  printf '%s\n' "<!-- Do not edit here; edit rules/ in the ai-stack repo and re-run the script. -->"
  local f first=1
  for f in "$RULES_DIR"/*.md; do
    [ -f "$f" ] || continue
    [ "$first" -eq 1 ] || printf '\n'
    first=0
    cat "$f"
  done
  printf '%s\n' "$END"
}

BLOCK=$(build_block)
[ -n "$BLOCK" ] || die "rules/ produced nothing"

for target in "${TARGETS[@]}"; do
  action="inserting"
  [ -f "$target" ] && grep -qF "$BEGIN" "$target" && action="refreshing"
  [ "$REMOVE" -eq 1 ] && action="removing"

  if [ "$DRY" -eq 1 ]; then
    printf '\033[1;36m[dry-run]\033[0m %s block in %s\n' "$action" "$target"
    continue
  fi

  mkdir -p "$(dirname "$target")"
  [ -f "$target" ] || : > "$target"

  BLOCK="$BLOCK" BEGIN="$BEGIN" END="$END" REMOVE="$REMOVE" \
  python3 - "$target" <<'PY'
import os, sys

path  = sys.argv[1]
begin = os.environ["BEGIN"]
end   = os.environ["END"]
block = os.environ["BLOCK"]
remove = os.environ["REMOVE"] == "1"

text = open(path, encoding="utf-8").read()

# Strip any existing block, so a refresh never stacks copies.
if begin in text and end in text:
    head, rest = text.split(begin, 1)
    _, tail = rest.split(end, 1)
    text = head.rstrip("\n") + ("\n" + tail.lstrip("\n") if tail.strip() else "\n")
elif begin in text or end in text:
    sys.exit("refusing to touch %s — it has one marker but not the other; "
             "fix it by hand" % path)

if not remove:
    text = (text.rstrip("\n") + "\n\n" if text.strip() else "") + block + "\n"

open(path, "w", encoding="utf-8").write(text)
PY

  # Read it back rather than trusting the write.
  if [ "$REMOVE" -eq 1 ]; then
    grep -qF "$BEGIN" "$target" && die "block still present in $target"
    say "removed from $target"
  else
    grep -qF "$BEGIN" "$target" || die "block missing from $target after write"
    say "$action in $target"
  fi
done

[ "$DRY" -eq 1 ] && { say "Dry run complete."; exit 0; }
[ "$REMOVE" -eq 1 ] && exit 0

say "Rules installed:"
for f in "$RULES_DIR"/*.md; do [ -f "$f" ] && printf '    %s\n' "$(basename "$f")"; done
warn "Already-running agent sessions keep their old instructions until restarted."
