#!/usr/bin/env bash
#
# tts.sh — turn text into an audio file using the speech service.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage: $SELF [options] [text...]
       <something> | $SELF [options]

Speak text into an audio file. The text comes from the arguments, or from
stdin when none are given.

Options:
  -o FILE    output path (default: speech.<format>). Its extension selects the
             format, so '-o notes.flac' is enough.
  -f FMT     mp3, opus, aac, flac, wav or pcm (default: mp3)
  -v VOICE   voice (default: \$TTS_VOICE, else af_heart)
  -m MODEL   model (default: \$TTS_MODEL, else kokoros)
  -u URL     API base URL (default: \$TTS_URL, else http://127.0.0.1:4000/v1)
  -l         list the models this server has, then exit
  -h         show this help and exit

Environment:
  TTS_URL, TTS_MODEL, TTS_VOICE   defaults for -u, -m and -v
  AI_STACK_API_KEY                bearer token; read from
                                  services/litellm/litellm.env when unset

Examples:
  $SELF -o welcome.mp3 "Dinner is ready."
  $SELF -o article.mp3 < article.txt
  $SELF -o line.flac -v af_bella "Anything you like."
EOF
}

die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

URL="${TTS_URL:-http://127.0.0.1:4000/v1}"
MODEL="${TTS_MODEL:-kokoros}"
VOICE="${TTS_VOICE:-af_heart}"
OUT=""
FMT=""

while getopts ':o:f:v:m:u:lh' opt; do
  case "$opt" in
    o) OUT="$OPTARG" ;;
    f) FMT="$OPTARG" ;;
    v) VOICE="$OPTARG" ;;
    m) MODEL="$OPTARG" ;;
    u) URL="$OPTARG" ;;
    l) LIST=1 ;;
    h) usage; exit 0 ;;
    :) die "option -$OPTARG needs a value (see -h)" ;;
    \?) die "unknown option -$OPTARG (see -h)" ;;
  esac
done
shift $((OPTIND - 1))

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

if [ -n "${LIST:-}" ]; then
  curl -sf --max-time 10 "${auth[@]}" "$URL/models" \
    | python3 -c 'import sys,json
for m in json.load(sys.stdin)["data"]: print(" ", m["id"])' \
    || die "cannot reach $URL — is the service running? (scripts/status.sh)"
  exit 0
fi

# Format follows the output extension unless -f overrode it, so naming the file
# is usually the only choice to make.
case "$OUT" in
  *.*) ext="${OUT##*.}" ;;
  *)   ext="" ;;
esac
: "${FMT:=${ext:-mp3}}"
case "$FMT" in
  mp3|opus|aac|flac|wav|pcm) ;;
  *) die "unsupported format '$FMT' (mp3, opus, aac, flac, wav, pcm)" ;;
esac
: "${OUT:=speech.$FMT}"

if [ "$#" -gt 0 ]; then
  TEXT="$*"
else
  [ -t 0 ] && { usage >&2; exit 2; }
  TEXT=$(cat)
fi
[ -n "${TEXT//[[:space:]]/}" ] || die "nothing to say — give text as arguments or on stdin."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Build the request with python3 rather than string-quoting in shell: the text
# is arbitrary, and a stray quote, backslash or newline would otherwise break
# the JSON. Posting it from a file also keeps long input off the command line.
python3 -c 'import json,sys
json.dump({"model":sys.argv[1],"voice":sys.argv[2],"input":sys.argv[3],
           "response_format":sys.argv[4]}, open(sys.argv[5],"w"))' \
  "$MODEL" "$VOICE" "$TEXT" "$FMT" "$tmp/req.json"

code=$(curl -s -o "$tmp/out" -w '%{http_code}' --max-time 900 \
  -H 'Content-Type: application/json' "${auth[@]}" \
  -d "@$tmp/req.json" "$URL/audio/speech") \
  || die "cannot reach $URL — is the service running? (scripts/status.sh)"

if [ "$code" != 200 ]; then
  # The server reports a bad voice or a missing model as JSON in the body, so
  # show that rather than the status code alone.
  msg=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["error"]["message"])
except Exception: print(open(sys.argv[1]).read()[:200])' "$tmp/out" 2>/dev/null || true)
  die "server returned HTTP $code: ${msg:-no details}"
fi
[ -s "$tmp/out" ] || die "server returned HTTP 200 but no audio."

mv "$tmp/out" "$OUT"
printf '%s: wrote %s (%s, %s bytes)\n' "$SELF" "$OUT" "$FMT" "$(wc -c <"$OUT" | tr -d ' ')"
