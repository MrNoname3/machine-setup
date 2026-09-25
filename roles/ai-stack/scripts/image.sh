#!/usr/bin/env bash
#
# image.sh — turn a text prompt into a PNG using the image model.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage: $SELF [options] [prompt...]
       <something> | $SELF [options]

Generate an image from a prompt. The prompt comes from the arguments, or from
stdin when none are given. Expect minutes rather than seconds per image.

Options:
  -o FILE    output path (default: image.png)
  -s WxH     size (default: 1024x1024); the server rounds each side up to a
             multiple of 32
  -n STEPS   sampling steps (default: the model's own); fewer is faster and
             rougher
  -m MODEL   model (default: \$IMAGE_MODEL, else qwen-image-2.1)
  -u URL     API base URL (default: \$IMAGE_URL, else http://127.0.0.1:4000/v1)
  -h         show this help and exit

Environment:
  IMAGE_URL, IMAGE_MODEL   defaults for -u and -m
  AI_STACK_API_KEY         bearer token; the 'cli' key from api-key.sh when
                           unset

Examples:
  $SELF -o cat.png "A ginger cat asleep on a knitted blanket, photorealistic"
  $SELF -s 1344x768 -o banner.png < prompt.txt
  $SELF -s 512x512 -n 8 -o draft.png "A quick sketch of a lighthouse"
EOF
}

die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

URL="${IMAGE_URL:-http://127.0.0.1:4000/v1}"
MODEL="${IMAGE_MODEL:-qwen-image-2.1}"
OUT="image.png"
SIZE="1024x1024"
STEPS=""

while getopts ':o:s:n:m:u:h' opt; do
  case "$opt" in
    o) OUT="$OPTARG" ;;
    s) SIZE="$OPTARG" ;;
    n) STEPS="$OPTARG" ;;
    m) MODEL="$OPTARG" ;;
    u) URL="$OPTARG" ;;
    h) usage; exit 0 ;;
    :) die "option -$OPTARG needs a value (see -h)" ;;
    \?) die "unknown option -$OPTARG (see -h)" ;;
  esac
done
shift $((OPTIND - 1))

[[ "$SIZE" =~ ^[1-9][0-9]*x[1-9][0-9]*$ ]] || die "size '$SIZE' is not WxH, e.g. 1024x1024."
[ -z "$STEPS" ] || [[ "$STEPS" =~ ^[1-9][0-9]*$ ]] || die "steps '$STEPS' is not a positive number."

command -v curl    >/dev/null 2>&1 || die "'curl' not found in PATH."
command -v python3 >/dev/null 2>&1 || die "'python3' not found in PATH."

if [ -z "${AI_STACK_API_KEY:-}" ]; then
  AI_STACK_API_KEY=$("$(dirname "${BASH_SOURCE[0]}")/api-key.sh" cli 2>/dev/null || true)
fi

auth=()
[ -n "${AI_STACK_API_KEY:-}" ] && auth=(-H "Authorization: Bearer $AI_STACK_API_KEY")

if [ "$#" -gt 0 ]; then
  PROMPT="$*"
else
  [ -t 0 ] && { usage >&2; exit 2; }
  PROMPT=$(cat)
fi
[ -n "${PROMPT//[[:space:]]/}" ] || die "no prompt — give it as arguments or on stdin."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# b64_json brings the image back in this one response, so there is no second
# request for a URL that localai only keeps for a while.
python3 -c 'import json,sys
req = {"model": sys.argv[1], "prompt": sys.argv[2], "size": sys.argv[3],
       "response_format": "b64_json"}
if sys.argv[4]:
    req["step"] = int(sys.argv[4])
json.dump(req, open(sys.argv[5], "w"))' \
  "$MODEL" "$PROMPT" "$SIZE" "$STEPS" "$tmp/req.json"

code=$(curl -s -o "$tmp/out.json" -w '%{http_code}' --max-time 1800 \
  -H 'Content-Type: application/json' "${auth[@]}" \
  -d "@$tmp/req.json" "$URL/images/generations") \
  || die "cannot reach $URL — is the service running? (scripts/status.sh)"

if [ "$code" != 200 ]; then
  msg=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["error"]["message"])
except Exception: print(open(sys.argv[1]).read()[:200])' "$tmp/out.json" 2>/dev/null || true)
  die "server returned HTTP $code: ${msg:-no details}"
fi

python3 -c 'import base64,json,sys
open(sys.argv[2], "wb").write(base64.b64decode(json.load(open(sys.argv[1]))["data"][0]["b64_json"]))' \
  "$tmp/out.json" "$tmp/out.png" 2>/dev/null || die "server returned HTTP 200 but no image."

mv "$tmp/out.png" "$OUT"
printf '%s: wrote %s (%s, %s bytes)\n' "$SELF" "$OUT" "$SIZE" "$(wc -c <"$OUT" | tr -d ' ')"
