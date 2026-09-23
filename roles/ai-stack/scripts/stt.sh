#!/usr/bin/env bash
#
# stt.sh — transcribe audio files with the speech service.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage: $SELF [options] <file>...

Transcribe one or more audio files. With a single file the transcript is
printed on its own; with several, each line is prefixed with the file name and
a tab, so the output stays greppable.

Options:
  -m MODEL   model (default: \$STT_MODEL, else whisper-large-q5_0)
  -g LANG    language hint, e.g. 'en' (default: let the model detect it)
  -u URL     API base URL (default: \$STT_URL, else http://127.0.0.1:4000/v1)
  -j         print the server's full JSON (segments, timings) instead of text
  -h         show this help and exit

Environment:
  STT_URL, STT_MODEL   defaults for -u and -m
  AI_STACK_API_KEY     bearer token; read from services/litellm/litellm.env
                       when unset

Examples:
  $SELF recording.mp3
  $SELF -g en audio/*.mp3
  $SELF -j clip.wav > clip.json
EOF
}

die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

URL="${STT_URL:-http://127.0.0.1:4000/v1}"
MODEL="${STT_MODEL:-whisper-large-q5_0}"
LANG_HINT=""
JSON=0

while getopts ':m:g:u:jh' opt; do
  case "$opt" in
    m) MODEL="$OPTARG" ;;
    g) LANG_HINT="$OPTARG" ;;
    u) URL="$OPTARG" ;;
    j) JSON=1 ;;
    h) usage; exit 0 ;;
    :) die "option -$OPTARG needs a value (see -h)" ;;
    \?) die "unknown option -$OPTARG (see -h)" ;;
  esac
done
shift $((OPTIND - 1))

[ "$#" -gt 0 ] || { usage >&2; exit 2; }
command -v curl    >/dev/null 2>&1 || die "'curl' not found in PATH."
command -v python3 >/dev/null 2>&1 || die "'python3' not found in PATH."

# The gateway wants a key. Read it out of the service's env file when the
# environment does not carry one, so the script works straight after setup.sh.
if [ -z "${AI_STACK_API_KEY:-}" ]; then
  key_file="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/services/litellm/litellm.env"
  [ -r "$key_file" ] &&
    AI_STACK_API_KEY=$(sed -n 's/^LITELLM_MASTER_KEY=//p' "$key_file")
fi

auth=()
[ -n "${AI_STACK_API_KEY:-}" ] && auth=(-H "Authorization: Bearer $AI_STACK_API_KEY")

lang=()
[ -n "$LANG_HINT" ] && lang=(-F "language=$LANG_HINT")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

show_name=0
[ "$#" -gt 1 ] && show_name=1

status=0
for f in "$@"; do
  [ -r "$f" ] || { printf '%s: cannot read %s\n' "$SELF" "$f" >&2; status=1; continue; }

  code=$(curl -s -o "$tmp/out" -w '%{http_code}' --max-time 900 \
    "${auth[@]}" -F "file=@$f" -F "model=$MODEL" "${lang[@]}" \
    "$URL/audio/transcriptions") \
    || die "cannot reach $URL — is the service running? (scripts/status.sh)"

  if [ "$code" != 200 ]; then
    msg=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["error"]["message"])
except Exception: print(open(sys.argv[1]).read()[:200])' "$tmp/out" 2>/dev/null || true)
    printf '%s: %s: HTTP %s: %s\n' "$SELF" "$f" "$code" "${msg:-no details}" >&2
    status=1
    continue
  fi

  if [ "$JSON" -eq 1 ]; then
    cat "$tmp/out"
    printf '\n'
  else
    # A name-prefixed, tab-separated line per file keeps multi-file output
    # usable with cut and grep; a lone file prints just its transcript.
    python3 -c 'import json,sys
text = json.load(open(sys.argv[1])).get("text", "").strip()
print(f"{sys.argv[2]}\t{text}" if sys.argv[3] == "1" else text)' \
      "$tmp/out" "$f" "$show_name"
  fi
done

exit "$status"
