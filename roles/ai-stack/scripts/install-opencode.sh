#!/usr/bin/env bash
#
# Install this repo's opencode configuration.
#
# opencode is the terminal client used to drive the local models this stack
# serves. Three things have to be true for that to work, and each of them
# failed silently at least once while setting this up:
#
#   1. the provider config points at the local ollama
#   2. the @ai-sdk/openai-compatible package is actually installed, or the
#      provider is skipped without a word and the model "does not exist"
#   3. permission.external_directory is "deny", or the model can read
#      ~/.git-credentials and print the token (measured, not theoretical)
#
# So this script installs (1), installs (2) if missing, and *verifies* (3)
# rather than trusting it — a security setting that can vanish unnoticed is
# not a security setting.
#
# Idempotent: safe to re-run.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/install-opencode.sh [--dry-run] [-h|--help]

Symlink opencode/opencode.json into your opencode config directory, make sure
the provider's npm package is installed, and verify the sandboxing rule.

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

# --- 3. the provider package ------------------------------------------------
# opencode resolves a provider's "npm" field from its own config directory. If
# the package is not there the provider is dropped silently.
PKG="@ai-sdk/openai-compatible"
if [ -d "$CONF_DIR/node_modules/$PKG" ]; then
  say "provider package $PKG already installed"
elif command -v npm >/dev/null 2>&1; then
  say "installing $PKG into $CONF_DIR"
  if [ "$DRY" -eq 1 ]; then
    printf '\033[1;36m[dry-run]\033[0m npm install --prefix %s %s\n' "$CONF_DIR" "$PKG"
  else
    npm install --prefix "$CONF_DIR" "$PKG" >/dev/null || die "npm install of $PKG failed"
  fi
else
  warn "npm not found — install $PKG into $CONF_DIR by hand, or the ollama"
  warn "provider will be ignored and its models reported as nonexistent."
fi

[ "$DRY" -eq 0 ] || { say "Dry run complete."; exit 0; }

# --- 4. verify --------------------------------------------------------------
# Read the rule back from what is actually installed, not from the repo copy.
perm=$(python3 - "$DST" <<'PY' 2>/dev/null || true
import json,sys
try:
    print(json.load(open(sys.argv[1])).get("permission", {}).get("external_directory", ""))
except Exception:
    pass
PY
)
if [ "$perm" = "deny" ]; then
  say 'sandboxing rule present: permission.external_directory = "deny"'
else
  die "permission.external_directory is '${perm:-unset}', expected 'deny'.
       Without it a local model can read ~/.git-credentials and print your token.
       Fix $SRC and re-run."
fi

if command -v opencode >/dev/null 2>&1; then
  if opencode models 2>/dev/null | grep -q '^ollama/'; then
    say "opencode sees the local models:"
    opencode models 2>/dev/null | grep '^ollama/' | sed 's/^/    /'
  else
    warn "opencode does not list any ollama/* model. Check that ollama is running"
    warn "(scripts/status.sh) and that the package install above succeeded."
  fi
else
  warn "opencode is not on PATH — skipping the model check."
fi
