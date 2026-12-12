#!/usr/bin/env bash
#
# ai-decide — ask a decision model typed questions about a text or images.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage: ${SELF} [options] -n|-c|-r QUESTION...
       <something> | ${SELF} [options] -n|-c|-r QUESTION...

Ask a decision model questions about a text, and print each answer with its
probabilities. The text comes from -s, from -f, or from stdin.

Questions (repeat them; up to 64 in one call):
  -n 'NAME=TEXT'                 yes or no: prints the chance that it is true
  -c 'NAME=TEXT|OPT|OPT=DESC'    pick one of 2 to 26 options; DESC says when an
                                 option applies, without it the name says so
  -r 'NAME=TEXT|LEVEL|LEVEL'     rate on 2 to 26 levels, lowest first
  NAME= is optional: unnamed questions are called q1, q2, ...

Options:
  -s TEXT    the text to judge
  -f FILE    read the text from FILE; a .json file is sent as structured data
  -i FILE    an image (png, jpg or webp) judged with the text; repeatable
  -m MODEL   model (default: \$DECIDE_MODEL, else nimble; with -i,
             \$DECIDE_IMAGE_MODEL, else clef-flash)
  -u URL     API base URL (default: \$DECIDE_URL, else http://127.0.0.1:4000/v1)
  -J         print the server's JSON answer instead of the summary
  -h         show this help and exit

Environment:
  DECIDE_URL, DECIDE_MODEL   defaults for -u and -m
  DECIDE_IMAGE_MODEL         default for -m with -i
  AI_STACK_API_KEY           bearer token; the 'cli' key from ai-key when
                             unset

Examples:
  ${SELF} -s "I was charged twice, please refund one." \\
    -c 'team=Which team should handle it?|billing=Payments and refunds|technical=Bugs and outages|sales' \\
    -n 'refund=Does the customer ask for a refund?' \\
    -r 'urgency=How urgent is it?|Routine|Soon|Urgent'
  ${SELF} -f mail.txt -n 'Is this spam?'
  ${SELF} -i photo.jpg -n 'Is it snowing?' -c 'Time of day?|morning|noon|evening|night'
EOF
}

die() { printf '%s: %s\n' "${SELF}" "$*" >&2; exit 1; }

URL="${DECIDE_URL:-http://127.0.0.1:4000/v1}"
MODEL=""
STATE=""
STATE_FILE=""
HAVE_STATE=false
RAW=false
images=()
questions=()

while getopts ':n:c:r:s:f:i:m:u:Jh' opt; do
  case "${opt}" in
    n|c|r) questions+=("${opt}:${OPTARG}") ;;
    s) STATE="${OPTARG}"; HAVE_STATE=true ;;
    f) STATE_FILE="${OPTARG}"; HAVE_STATE=true ;;
    i) images+=("${OPTARG}") ;;
    m) MODEL="${OPTARG}" ;;
    u) URL="${OPTARG}" ;;
    J) RAW=true ;;
    h) usage; exit 0 ;;
    :) die "option -${OPTARG} needs a value (see -h)" ;;
    \?) die "unknown option -${OPTARG} (see -h)" ;;
    *) ;;
  esac
done
shift $((OPTIND - 1))

[[ "$#" -eq 0 ]] || die "unexpected argument '$1': questions go after -n, -c or -r (see -h)"
[[ "${#questions[@]}" -gt 0 ]] || { usage >&2; exit 2; }
[[ -z "${STATE_FILE}" ]] || [[ -r "${STATE_FILE}" ]] || die "cannot read '${STATE_FILE}'."
for f in ${images[@]+"${images[@]}"}; do
  [[ -r "${f}" ]] || die "cannot read '${f}'."
  case "${f,,}" in
    *.png|*.jpg|*.jpeg|*.webp) ;;
    *) die "'${f}' is not a png, jpg or webp." ;;
  esac
done

if [[ -z "${MODEL}" ]]; then
  if [[ "${#images[@]}" -gt 0 ]]; then
    MODEL="${DECIDE_IMAGE_MODEL:-clef-flash}"
  else
    MODEL="${DECIDE_MODEL:-nimble}"
  fi
fi

command -v curl    >/dev/null 2>&1 || die "'curl' not found in PATH."
command -v python3 >/dev/null 2>&1 || die "'python3' not found in PATH."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Without -s or -f the text is stdin, unless stdin is a terminal and images
# alone are being judged.
if ! ${HAVE_STATE}; then
  if [[ ! -t 0 ]]; then
    cat > "${tmp}/state.txt"
    STATE_FILE="${tmp}/state.txt"
  elif [[ "${#images[@]}" -eq 0 ]]; then
    die "no text to judge: give -s, -f or pipe it in (see -h)"
  fi
fi

if [[ -z "${AI_STACK_API_KEY:-}" ]]; then
  AI_STACK_API_KEY=$("$(dirname "${BASH_SOURCE[0]}")/ai-key" cli 2>/dev/null || true)
fi

auth=()
[[ -n "${AI_STACK_API_KEY:-}" ]] && auth=(-H "Authorization: Bearer ${AI_STACK_API_KEY}")

# The images travel base64-encoded inside the JSON, far too large for a command
# line, so python3 writes the request to a file for curl to post.
python3 - "${MODEL}" "${STATE}" "${STATE_FILE}" "${tmp}/req.json" "${#images[@]}" \
  ${images[@]+"${images[@]}"} "${questions[@]}" <<'PY' || exit 1
import base64, json, re, sys
model, state, state_file, out, n_images, *rest = sys.argv[1:]
images, specs = rest[:int(n_images)], rest[int(n_images):]

if state_file:
    text = open(state_file, encoding="utf-8").read()
    if state_file.lower().endswith(".json"):
        try:
            state = json.loads(text)
        except ValueError as e:
            sys.exit("ai-decide: %s is not valid JSON: %s" % (state_file, e))
    else:
        state = text.strip()

questions = {}
for i, spec in enumerate(specs, 1):
    kind, spec = spec[0], spec[2:]
    head, *options = [part.strip() for part in spec.split("|")]
    # NAME= only counts as a name when it looks like one, so a question such
    # as "Is a = b?" keeps its text.
    m = re.match(r"([A-Za-z_][\w-]*)=(.*)", head)
    name, text = (m.group(1), m.group(2).strip()) if m else ("q%d" % i, head)
    if name in questions:
        sys.exit("ai-decide: two questions are called '%s'." % name)
    if not text:
        sys.exit("ai-decide: question '%s' has no text." % name)
    if kind == "n":
        if options:
            sys.exit("ai-decide: -n '%s' is yes or no and takes no options." % name)
        questions[name] = {"type": "noul", "instructions": text}
        continue
    if not 2 <= len(options) <= 26:
        sys.exit("ai-decide: '%s' needs 2 to 26 options, separated by '|'." % name)
    if kind == "c":
        criteria = {}
        for opt in options:
            key, _, desc = opt.partition("=")
            criteria[key.strip()] = desc.strip() or None
        questions[name] = {"type": "choice", "instructions": text, "criteria": criteria}
    else:
        questions[name] = {"type": "score", "instructions": text, "criteria": options}

req = {"model": model, "state": state, "questions": questions}
if images:
    req["images"] = [base64.b64encode(open(p, "rb").read()).decode() for p in images]
json.dump(req, open(out, "w"))
PY

curl -s --max-time 900 -H 'Content-Type: application/json' ${auth[@]+"${auth[@]}"} \
  -d "@${tmp}/req.json" "${URL}/systemone" > "${tmp}/answer" || true

python3 - "${tmp}/answer" "${RAW}" <<'PY'
import json, re, sys
raw = open(sys.argv[1], encoding="utf-8", errors="replace").read()
try:
    answers = json.loads(raw)["answers"]
except Exception:
    try:
        msg = json.loads(raw)["error"]
        msg = msg.get("message", msg) if isinstance(msg, dict) else msg
    except Exception:
        title = re.search(r"<title>(.*?)</title>", raw)
        msg = (title.group(1) if title else raw.strip()[:200]) or \
            "no answer - is the service running? (ai-status)"
    print("ai-decide: %s" % msg, file=sys.stderr)
    sys.exit(1)

if sys.argv[2] == "true":
    print(raw.strip())
    sys.exit(0)

def spread(probs, labels=None):
    ranked = sorted(probs.items(), key=lambda kv: -kv[1])
    return "  ".join("%s %.3f" % ((labels or {}).get(k, k), p) for k, p in ranked)

width = max(len(name) for name in answers)
for name, a in answers.items():
    kind = a.get("type")
    if kind == "noul":
        p = a["noul"]
        line = "%-3s %.3f" % ("yes" if p >= 0.5 else "no", p)
    elif kind == "choice":
        line = "%s  (%s)" % (a["choice"], spread(a["probabilities"]))
    elif kind == "score":
        legend = a.get("legend", {})
        nearest = legend.get(str(round(a["score"])), "")
        line = "%.2f %s  (%s)" % (a["score"], nearest, spread(a["probabilities"], legend))
    else:
        line = json.dumps(a)
    print("%-*s  %s" % (width, name, line))
PY
