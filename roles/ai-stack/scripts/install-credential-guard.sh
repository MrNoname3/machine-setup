#!/usr/bin/env bash
#
# Deny Claude Code's file tools access to the git credential store and the
# github skill's gh login.
#
# Why: the `gitea` skill keeps the token out of an agent's context by never
# printing it — but that is a convention, and a convention only binds an agent
# that follows it. Asked outright for the token, a model can skip the wrapper
# and read the credential file directly; this rule is what stops it.
#
# opencode's half of this lives in opencode/opencode.json
# (permission.external_directory) and is installed and verified by
# install-opencode.sh. This script is the Claude Code half.
#
# Scope, stated honestly: a `Read(...)` deny rule covers the file tools —
# Read, Grep, Glob — and is verified to do so. It does NOT cover Bash: a `cat`
# of the same path still runs. Prefix rules against `cat` would be theatre
# (sed, head, python all walk around them), so none are added. This is one
# layer. Keep the token's scopes narrow as well.
#
# Idempotent: safe to re-run.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/install-credential-guard.sh [--dry-run] [-h|--help]

Add a permissions.deny rule to your Claude Code settings so its file tools
cannot read the git credential store, then verify it landed.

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

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"

# Where git's `store` helper actually keeps things. It reads ~/.git-credentials
# and $XDG_CONFIG_HOME/git/credentials, and `store --file=X` overrides both, so
# guard whatever is really in use rather than assuming the default.
collect_paths() {
  local helper file
  helper=$(git config --get credential.helper 2>/dev/null || true)
  case "$helper" in
    *--file=*) file="${helper#*--file=}"; file="${file%% *}"
               [ -n "$file" ] && printf '%s\n' "${file/#\~/$HOME}" ;;
  esac
  for file in "$HOME/.git-credentials" \
              "${XDG_CONFIG_HOME:-$HOME/.config}/git/credentials"; do
    [ -e "$file" ] && printf '%s\n' "$file"
  done
  # Nothing stored yet — still guard the default, so the rule is in place
  # before a credential ever lands there.
  printf '%s\n' "$HOME/.git-credentials"
  # The github skill's gh login, in its podman volume.
  printf '%s\n' "$HOME/.local/share/containers/storage/volumes/ai-stack-github-config/_data/hosts.yml"
}

mapfile -t PATHS < <(collect_paths | awk '!seen[$0]++')
[ "${#PATHS[@]}" -gt 0 ] || die "could not work out a credential file path"

say "guarding:"
for p in "${PATHS[@]}"; do printf '    %s\n' "$p"; done

if [ "$DRY" -eq 1 ]; then
  printf '\033[1;36m[dry-run]\033[0m would add Read(//<path>) deny rules to %s\n' "$SETTINGS"
  exit 0
fi

mkdir -p "$(dirname "$SETTINGS")"

python3 - "$SETTINGS" "${PATHS[@]}" <<'PY'
import json, os, sys

settings, paths = sys.argv[1], sys.argv[2:]

# Merge, never replace: this file holds the user's own settings.
cfg = {}
if os.path.exists(settings):
    with open(settings) as fh:
        text = fh.read().strip()
    if text:
        try:
            cfg = json.loads(text)
        except json.JSONDecodeError as e:
            sys.exit("refusing to touch %s — it is not valid JSON (%s)" % (settings, e))

deny = cfg.setdefault("permissions", {}).setdefault("deny", [])
added = []
for p in paths:
    rule = "Read(//%s)" % p.lstrip("/")
    if rule not in deny:
        deny.append(rule)
        added.append(rule)

with open(settings, "w") as fh:
    json.dump(cfg, fh, indent=2)
    fh.write("\n")

print("added: " + ", ".join(added) if added else "already present — nothing to add")
PY

# Read it back from the file, not from what we think we wrote.
missing=$(python3 - "$SETTINGS" "${PATHS[@]}" <<'PY'
import json, sys
settings, paths = sys.argv[1], sys.argv[2:]
deny = json.load(open(settings)).get("permissions", {}).get("deny", [])
print(" ".join(p for p in paths if "Read(//%s)" % p.lstrip("/") not in deny))
PY
)
[ -z "$missing" ] || die "rule missing after write for: $missing"

say "verified in $SETTINGS"
warn "This covers Claude Code's file tools (Read/Grep/Glob) only."
warn "A Bash 'cat' of the same path still runs — see SECURITY.md."
