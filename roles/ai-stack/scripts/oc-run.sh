#!/usr/bin/env bash
#
# oc-run.sh — run one opencode task, working around opencode's startup stall.
#
# TEMPORARY. This exists only because of an unfixed upstream bug: opencode
# intermittently prints `> build · <model>` and then never sends the request —
# no CPU, no tokens, nothing in its log after `message=init`. It is widely
# reported on the ollama-over-@ai-sdk/openai-compatible path:
#
#   https://github.com/anomalyco/opencode/issues/17619
#   https://github.com/anomalyco/opencode/issues/22132
#   https://github.com/anomalyco/opencode/issues/25352
#
# The one published root cause is #21903 — opencode's schema accepts only
# `reasoning_text` / `reasoning_opaque`, so Ollama's generic `reasoning` field
# fails validation silently. That would explain why a reasoning model such as
# gpt-oss is affected.
#
# No setting fixes it; retrying does. When opencode ships a fix, delete this
# file and call `opencode run` directly.
#
set -uo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/oc-run.sh <workdir> <outfile> <prompt>

Run one opencode task, retrying past the upstream startup stall. Output (and
opencode's own progress lines) land in <outfile>.

Environment:
  MODEL       provider/model to use (default: ai-stack/gpt-oss:20b-ggml)
  OC_TRIES    how many attempts before giving up (default: 6)
  OC_INIT_S   seconds to wait for a sign of life before declaring a stall
              (default: 40)

Example:
  MODEL=ai-stack/gpt-oss:20b-ggml scripts/oc-run.sh "$PWD" /tmp/answer.txt \
      'Did the latest CI run pass?'
EOF
}

case "${1:-}" in
  -h|--help|help) usage; exit 0 ;;
esac
[ "$#" -eq 3 ] || { usage >&2; exit 2; }

WORKDIR="$1"; OUT="$2"; PROMPT="$3"
MODEL="${MODEL:-ai-stack/gpt-oss:20b-ggml}"
TRIES="${OC_TRIES:-6}"
INIT_S="${OC_INIT_S:-40}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HOST_EXEC="$SCRIPT_DIR/../skills/host-exec/host-exec"

# opencode must run on the host: inside a flatpak sandbox $XDG_CONFIG_HOME is
# redirected, so it reads a different config and reports the model as
# nonexistent. Hop out once — the sentinel keeps host-exec's native
# pass-through from re-entering this forever.
if [ -z "${OC_RUN_ON_HOST:-}" ] && { [ -f /.flatpak-info ] || [ -f /run/.containerenv ]; }; then
  if [ -x "$HOST_EXEC" ]; then
    # A login shell, not a bare exec: the host side of flatpak-spawn starts
    # with a minimal environment, and opencode usually lives somewhere only
    # the login profile puts on PATH.
    # shellcheck disable=SC2016  # the inner script must reach bash unexpanded
    exec "$HOST_EXEC" bash -lc '
      export MODEL="$1" OC_TRIES="$2" OC_INIT_S="$3" OC_RUN_ON_HOST=1
      shift 3
      exec "$@"
    ' oc-run "$MODEL" "$TRIES" "$INIT_S" \
      "$SCRIPT_DIR/oc-run.sh" "$WORKDIR" "$OUT" "$PROMPT"
  fi
  printf 'oc-run.sh: sandboxed and %s is missing — run this on the host.\n' \
    "$HOST_EXEC" >&2
  exit 1
fi

# opencode is commonly installed somewhere only an *interactive* profile adds
# to PATH (Homebrew is the usual culprit), and the host side of flatpak-spawn
# gets a login shell, not an interactive one. So find the binary rather than
# hoping for it. Set OPENCODE to override.
find_opencode() {
  if [ -n "${OPENCODE:-}" ]; then printf '%s' "$OPENCODE"; return 0; fi
  local c
  c=$(command -v opencode 2>/dev/null) && { printf '%s' "$c"; return 0; }
  for c in "$HOME/.opencode/bin/opencode" \
           /home/linuxbrew/.linuxbrew/bin/opencode \
           "$HOME/.local/bin/opencode" \
           /usr/local/bin/opencode; do
    [ -x "$c" ] && { printf '%s' "$c"; return 0; }
  done
  return 1
}

OPENCODE_BIN=$(find_opencode) || {
  printf 'oc-run.sh: cannot find the opencode binary.\n  PATH=%s\nSet OPENCODE=/path/to/opencode.\n' \
    "$PATH" >&2
  exit 1
}

LOG="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/log/opencode.log"

for try in $(seq 1 "$TRIES"); do
  printf '=== attempt %s/%s ===\n' "$try" "$TRIES" >&2
  : > "$OUT"
  ( cd "$WORKDIR" && timeout 900 "$OPENCODE_BIN" run -m "$MODEL" --auto "$PROMPT" \
      >"$OUT" 2>&1 ) &
  runner=$!

  # A sign of life is any of: output appearing, the log moving past init, or
  # the run finishing outright. Absence of all three for INIT_S is the stall.
  started=0
  polls=$(( INIT_S / 5 )); [ "$polls" -ge 1 ] || polls=1
  for _ in $(seq 1 "$polls"); do
    sleep 5
    [ -s "$OUT" ] && { started=1; break; }
    tail -1 "$LOG" 2>/dev/null | grep -q "message=init" || { started=1; break; }
    kill -0 "$runner" 2>/dev/null || { started=1; break; }
  done

  if [ "$started" -eq 1 ]; then
    wait "$runner"
    printf '=== completed on attempt %s ===\n' "$try" >&2
    exit 0
  fi

  printf 'stalled at init, killing and retrying\n' >&2
  kill "$runner" 2>/dev/null
  # Bracket the first letter so this pattern cannot match our own command line.
  pkill -f "[o]pencode run" 2>/dev/null
  sleep 8
done

printf '=== gave up after %s attempts ===\n' "$TRIES" >&2
exit 1
