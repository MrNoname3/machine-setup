#!/usr/bin/env bash
#
# ai-vision — ask the vision model a question about one or more images.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage: ${SELF} [options] <image>...

Ask a question about the images and print the answer as it is written. Several
images go into one question, so they can be compared.

Options:
  -q TEXT    the question (default: describe the image)
  -e LEVEL   how long the model thinks first: low, medium or high (default:
             the model's own)
  -m MODEL   model (default: \$VISION_MODEL, else gemma4:12b-it-q8_0)
  -u URL     API base URL (default: \$VISION_URL, else http://127.0.0.1:4000/v1)
  -h         show this help and exit

Environment:
  VISION_URL, VISION_MODEL   defaults for -u and -m
  AI_STACK_API_KEY           bearer token; the 'cli' key from ai-key when
                             unset

Examples:
  ${SELF} photo.jpg
  ${SELF} -q "What does the sign say?" street.png
  ${SELF} -q "What changed between these two?" before.png after.png
  ${SELF} -e low -q "How many people are in it?" party.jpg
EOF
}

die() { printf '%s: %s\n' "${SELF}" "$*" >&2; exit 1; }

URL="${VISION_URL:-http://127.0.0.1:4000/v1}"
MODEL="${VISION_MODEL:-gemma4:12b-it-q8_0}"
QUESTION="Describe this image in detail."
EFFORT=""

while getopts ':q:e:m:u:h' opt; do
  case "${opt}" in
    q) QUESTION="${OPTARG}" ;;
    e) EFFORT="${OPTARG}" ;;
    m) MODEL="${OPTARG}" ;;
    u) URL="${OPTARG}" ;;
    h) usage; exit 0 ;;
    :) die "option -${OPTARG} needs a value (see -h)" ;;
    \?) die "unknown option -${OPTARG} (see -h)" ;;
    *) ;;
  esac
done
shift $((OPTIND - 1))

[[ "$#" -gt 0 ]] || { usage >&2; exit 2; }
case "${EFFORT}" in
  ''|low|medium|high) ;;
  *) die "effort '${EFFORT}' is not low, medium or high." ;;
esac
for f in "$@"; do
  [[ -r "${f}" ]] || die "cannot read '${f}'."
  case "${f,,}" in
    *.png|*.jpg|*.jpeg|*.webp|*.gif) ;;
    *) die "'${f}' is not a png, jpg, webp or gif." ;;
  esac
done

command -v curl    >/dev/null 2>&1 || die "'curl' not found in PATH."
command -v python3 >/dev/null 2>&1 || die "'python3' not found in PATH."

if [[ -z "${AI_STACK_API_KEY:-}" ]]; then
  AI_STACK_API_KEY=$("$(dirname "${BASH_SOURCE[0]}")/ai-key" cli 2>/dev/null || true)
fi

auth=()
[[ -n "${AI_STACK_API_KEY:-}" ]] && auth=(-H "Authorization: Bearer ${AI_STACK_API_KEY}")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The images travel inside the JSON as data: URIs, which makes the request far
# too large for a command line; python3 writes it to a file for curl to post.
python3 - "${MODEL}" "${QUESTION}" "${EFFORT}" "${tmp}/req.json" "$@" <<'PY'
import base64, json, mimetypes, sys
model, question, effort, out, *images = sys.argv[1:]
content = [{"type": "text", "text": question}]
for path in images:
    mime = mimetypes.guess_type(path)[0] or "image/png"
    data = base64.b64encode(open(path, "rb").read()).decode()
    content.append({"type": "image_url",
                    "image_url": {"url": "data:%s;base64,%s" % (mime, data)}})
req = {"model": model, "stream": True,
       "messages": [{"role": "user", "content": content}]}
if effort:
    req["reasoning_effort"] = effort
json.dump(req, open(out, "w"))
PY

# Stream the answer so a long description starts appearing at once. Only the
# answer is printed; the model's reasoning arrives in a field of its own.
curl -sN --max-time 900 -H 'Content-Type: application/json' "${auth[@]}" \
  -d "@${tmp}/req.json" "${URL}/chat/completions" | python3 -c '
import json, re, sys
raw, printed = "", False
for line in sys.stdin:
    raw += line
    line = line.strip()
    if not line.startswith("data: ") or line == "data: [DONE]":
        continue
    try:
        piece = json.loads(line[6:])["choices"][0].get("delta", {}).get("content")
    except (ValueError, KeyError, IndexError):
        continue
    if piece:
        sys.stdout.write(piece)
        sys.stdout.flush()
        printed = True
if printed:
    print()
    sys.exit(0)
try:
    msg = json.loads(raw)["error"]["message"]
except Exception:
    title = re.search(r"<title>(.*?)</title>", raw)
    msg = (title.group(1) if title else raw.strip()[:200]) or \
        "no answer - is the service running? (ai-status)"
print("ai-vision: " + msg, file=sys.stderr)
sys.exit(1)
'
