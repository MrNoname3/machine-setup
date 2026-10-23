#!/usr/bin/env bash
#
# Install this repo's opencode configuration.
#
# opencode is the terminal client used to drive the local models this stack
# serves. Two things have to be true for that to work:
#
#   1. the provider config points at the gateway, with a key of its own
#   2. an external_directory rule denies paths outside the project, or the
#      model can read ~/.git-credentials and print the token
#
# So this script installs (1) and *verifies* (2) rather than trusting it — a
# security setting that can vanish unnoticed is not a security setting.
#
# Idempotent: safe to re-run.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/install-opencode.sh [--dry-run] [-h|--help]

Symlink opencode/opencode.json into your opencode config directory, give
opencode its API key, and verify the sandboxing rule.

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
SRC="$REPO_DIR/opencode/opencode.json"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
DST="$CONF_DIR/opencode.json"

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY" -eq 1 ]; then printf '\033[1;36m[dry-run]\033[0m %s\n' "$*"; else "$@"; fi; }

[ -f "$SRC" ] || die "missing $SRC"

# Inside a sandbox $XDG_CONFIG_HOME points into the sandbox's private config,
# so we would install where the real opencode never looks — and the symptom is
# an unhelpful "Model not found ... Did you mean: ollama-cloud?".
if [ -f /.flatpak-info ]; then
  die "running inside a flatpak sandbox, where \$XDG_CONFIG_HOME is redirected to
       ${CONF_DIR}
       Installing there would have no effect on the real opencode. Run this on the
       host instead:  host-exec ${BASH_SOURCE[0]}"
fi

run mkdir -p "$CONF_DIR"

# --- 1. the config ----------------------------------------------------------
if [ -e "$DST" ] && [ ! -L "$DST" ]; then
  warn "$DST exists and is not a symlink — leaving it alone."
  warn "Compare it with $SRC yourself, then remove it and re-run."
else
  say "config '$SRC' -> $DST"
  run ln -sfn "$SRC" "$DST"
fi

# --- 2. the API key ---------------------------------------------------------
# opencode reads its key out of this file, because {env:...} does not reach a
# custom provider's apiKey while {file:...} does. The path is the one named in
# opencode.json, so the two have to agree. opencode gets a key of its own, so
# revoking it leaves every other client working.
KEY_DST="$CONF_DIR/ai-stack-key"
KEY_TOOL="$SCRIPT_DIR/api-key.sh"
if key=$("$KEY_TOOL" opencode 2>/dev/null); then
  say "API key 'opencode' -> $KEY_DST"
elif [ "$DRY" -eq 1 ]; then
  say "would create API key 'opencode'"
else
  say "creating API key 'opencode'"
  key=$("$KEY_TOOL" new opencode) || die "could not create a key for opencode"
fi
if [ "$DRY" -eq 1 ]; then
  printf '\033[1;36m[dry-run]\033[0m write %s\n' "$KEY_DST"
else
  # No trailing newline: the file's whole content becomes the header value.
  (umask 077; printf '%s' "$key" > "$KEY_DST")
fi

[ "$DRY" -eq 0 ] || { say "Dry run complete."; exit 0; }

# --- 3. verify --------------------------------------------------------------
# Read the rule back from what is actually installed, not from the repo copy.
# opencode applies its rules in order and the last match wins, so the rule
# must be the last word on external_directory for every path.
perm=$(python3 - "$DST" <<'PY' 2>/dev/null || true
import json,sys
try:
    rules = [r for r in json.load(open(sys.argv[1])).get("permissions", [])
             if r.get("action") == "external_directory"]
    if rules:
        print("%s %s" % (rules[-1].get("resource", ""), rules[-1].get("effect", "")))
except Exception:
    pass
PY
)
if [ "$perm" = "* deny" ]; then
  say 'sandboxing rule present: external_directory "*" -> deny'
else
  die "the last external_directory rule is '${perm:-missing}', expected '* deny'.
       Without it a local model can read ~/.git-credentials and print your token.
       Fix $SRC and re-run."
fi

# The provider ID is the key under "providers", and every model is listed as
# <provider>/<model>.
prov=$(python3 -c 'import json,sys; print(next(iter(json.load(open(sys.argv[1]))["providers"])))' "$DST" 2>/dev/null || true)
# Homebrew's bin is on PATH only in an interactive profile; see README
# "Finding the binary".
OC=$(command -v opencode 2>/dev/null || true)
[ -n "$OC" ] || [ ! -x /home/linuxbrew/.linuxbrew/bin/opencode ] || OC=/home/linuxbrew/.linuxbrew/bin/opencode
if [ -n "$OC" ]; then
  if [ -n "$prov" ] && "$OC" models 2>/dev/null | grep -q "^$prov/"; then
    say "opencode sees the local models:"
    "$OC" models 2>/dev/null | grep "^$prov/" | sed 's/^/    /'
  else
    warn "opencode does not list any ${prov:-ai-stack}/* model. Check that the"
    warn "stack is running (scripts/status.sh) and that the key file above exists."
  fi
else
  warn "opencode not found — skipping the model check."
fi
