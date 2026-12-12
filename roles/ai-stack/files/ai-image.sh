#!/usr/bin/env bash
#
# ai-image — generate a PNG from a prompt, or edit an image by instruction.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage: ${SELF} [options] [prompt...]
       <something> | ${SELF} [options]

Generate an image from a prompt, or with -i edit an existing one: the prompt
then says what to change. The prompt comes from the arguments, or from stdin
when none are given.

Options:
  -i FILE    image to edit (png or jpg); repeat it to give more references
  -o FILE    output path (default: image.png)
  -s WxH     size (default: the first -i image's, else 1024x1024); the server
             rounds each side up to a multiple of 32
  -n STEPS   sampling steps (default: the model's own); fewer is faster and
             rougher
  -m MODEL   model (default: \$IMAGE_MODEL, else z-image-turbo; with -i,
             \$EDIT_MODEL, else flux2-klein-9b)
  -u URL     API base URL (default: \$IMAGE_URL, else http://127.0.0.1:4000/v1)
  -h         show this help and exit

Environment:
  IMAGE_URL, IMAGE_MODEL   defaults for -u and -m
  EDIT_MODEL               default for -m with -i
  AI_STACK_API_KEY         bearer token; the 'cli' key from ai-key when
                           unset

Examples:
  ${SELF} -o cat.png "A ginger cat asleep on a knitted blanket, photorealistic"
  ${SELF} -s 1344x768 -o banner.png < prompt.txt
  ${SELF} -i shop.png -o shop2.png 'Change the sign to read "CUKRÁSZDA"'
  ${SELF} -i room.png -o room2.png "Make the sofa dark blue"
  ${SELF} -i street.png -i man.png -o out.png \\
      "Put the man from the second image into the first, walking on the street"
EOF
}

die() { printf '%s: %s\n' "${SELF}" "$*" >&2; exit 1; }

URL="${IMAGE_URL:-http://127.0.0.1:4000/v1}"
MODEL=""
OUT="image.png"
SIZE=""
STEPS=""
INPUTS=()

while getopts ':i:o:s:n:m:u:h' opt; do
  case "${opt}" in
    i) INPUTS+=("${OPTARG}") ;;
    o) OUT="${OPTARG}" ;;
    s) SIZE="${OPTARG}" ;;
    n) STEPS="${OPTARG}" ;;
    m) MODEL="${OPTARG}" ;;
    u) URL="${OPTARG}" ;;
    h) usage; exit 0 ;;
    :) die "option -${OPTARG} needs a value (see -h)" ;;
    \?) die "unknown option -${OPTARG} (see -h)" ;;
    *) ;;
  esac
done
shift $((OPTIND - 1))

for f in ${INPUTS[@]+"${INPUTS[@]}"}; do
  [[ -r "${f}" ]] || die "cannot read '${f}'."
done
if [[ "${#INPUTS[@]}" -gt 0 ]]; then
  : "${MODEL:=${EDIT_MODEL:-flux2-klein-9b}}"
else
  : "${MODEL:=${IMAGE_MODEL:-z-image-turbo}}"
fi
[[ -z "${SIZE}" ]] || [[ "${SIZE}" =~ ^[1-9][0-9]*x[1-9][0-9]*$ ]] || die "size '${SIZE}' is not WxH, e.g. 1024x1024."
[[ -z "${STEPS}" ]] || [[ "${STEPS}" =~ ^[1-9][0-9]*$ ]] || die "steps '${STEPS}' is not a positive number."

command -v curl    >/dev/null 2>&1 || die "'curl' not found in PATH."
command -v python3 >/dev/null 2>&1 || die "'python3' not found in PATH."

if [[ -z "${AI_STACK_API_KEY:-}" ]]; then
  AI_STACK_API_KEY=$("$(dirname "${BASH_SOURCE[0]}")/ai-key" cli 2>/dev/null || true)
fi

auth=()
[[ -n "${AI_STACK_API_KEY:-}" ]] && auth=(-H "Authorization: Bearer ${AI_STACK_API_KEY}")

if [[ "$#" -gt 0 ]]; then
  PROMPT="$*"
else
  [[ -t 0 ]] && { usage >&2; exit 2; }
  PROMPT=$(cat)
fi
[[ -n "${PROMPT//[[:space:]]/}" ]] || die "no prompt — give it as arguments or on stdin."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# b64_json brings the image back in this one response, so there is no second
# request for a URL that localai only keeps for a while. The images to edit
# travel as base64 in ref_images; an edit without -s keeps the first one's size.
SIZE=$(python3 - "${MODEL}" "${PROMPT}" "${SIZE}" "${STEPS}" "${tmp}/req.json" \
         ${INPUTS[@]+"${INPUTS[@]}"} <<'PY'
import base64, json, struct, sys
model, prompt, size, steps, out, *inputs = sys.argv[1:]

def dimensions(data):
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return struct.unpack(">II", data[16:24])
    if data[:2] == b"\xff\xd8":
        i = 2
        while i + 9 < len(data):
            marker, length = data[i + 1], struct.unpack(">H", data[i + 2:i + 4])[0]
            if marker in (0xC0, 0xC1, 0xC2):
                h, w = struct.unpack(">HH", data[i + 5:i + 9])
                return w, h
            i += 2 + length
    sys.exit("ai-image: '%s' is not a png or jpg." % path)

refs = []
for path in inputs:
    data = open(path, "rb").read()
    w, h = dimensions(data)
    if not size:
        size = "%dx%d" % (w, h)
    refs.append(base64.b64encode(data).decode())
size = size or "1024x1024"
req = {"model": model, "prompt": prompt, "size": size, "response_format": "b64_json"}
if steps:
    req["step"] = int(steps)
if refs:
    req["ref_images"] = refs
json.dump(req, open(out, "w"))
print(size)
PY
) || exit 1

code=$(curl -s -o "${tmp}/out.json" -w '%{http_code}' --max-time 1800 \
  -H 'Content-Type: application/json' "${auth[@]}" \
  -d "@${tmp}/req.json" "${URL}/images/generations") \
  || die "cannot reach ${URL} — is the service running? (ai-status)"

if [[ "${code}" != 200 ]]; then
  msg=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["error"]["message"])
except Exception: print(open(sys.argv[1]).read()[:200])' "${tmp}/out.json" 2>/dev/null || true)
  die "server returned HTTP ${code}: ${msg:-no details}"
fi

python3 -c 'import base64,json,sys
open(sys.argv[2], "wb").write(base64.b64decode(json.load(open(sys.argv[1]))["data"][0]["b64_json"]))' \
  "${tmp}/out.json" "${tmp}/out.png" 2>/dev/null || die "server returned HTTP 200 but no image."

mv "${tmp}/out.png" "${OUT}"
printf '%s: wrote %s (%s, %s bytes)\n' "${SELF}" "${OUT}" "${SIZE}" "$(wc -c <"${OUT}" | tr -d ' ')"
