#!/usr/bin/env bash
#
# gitea-api — authenticated Gitea REST API calls that never expose the token.
#
# Why this exists: an AI agent doing Gitea work needs the credential, but the
# credential must never land in the agent's transcript, logs, or context. This
# script is the boundary: it reads the token from git's credential helper,
# hands it straight to curl, and scrubs it from anything it prints. The caller
# only ever sees API responses.
#
# The token is deliberately NOT passed on curl's command line (that would make
# it briefly visible in `ps` to any process of this user) — it goes through
# curl --config on stdin instead.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  gitea-api <METHOD> <PATH> [JSON_BODY]     raw API call, PATH is after /api/v1

  gitea-api whoami                          the authenticated user
  gitea-api repo list [LIMIT] [--json]       repo table (default 30; --json raw array)
  gitea-api repo get <owner/repo>           one repository
  gitea-api repo create <name> [DESC]       create a repository (private)
  gitea-api repo describe <owner/repo> <TEXT>   set the description
  gitea-api issue list <owner/repo>         open issues
  gitea-api issue create <owner/repo> <TITLE> [BODY]
  gitea-api pr list <owner/repo>            open pull requests

  gitea-api ci [status]                     latest CI run (repo auto-detected)
  gitea-api ci log [full]                   its failing job's log (tail by default)
  gitea-api ci rerun                        re-run the failed jobs
  gitea-api ci all                          one line per repository the token can see
    …the others optionally take owner/repo, in any position (e.g. `ci owner/repo log`).

Host resolution, in order:
  1. $GITEA_HOST
  2. ~/.config/gitea-api/host
  3. the host of the current repo's `origin` remote (if it is https)

Examples:
  gitea-api whoami
  gitea-api repo describe MrNoname3/machine-setup "Machine setup playbook"
  gitea-api GET /repos/MrNoname3/machine-setup/issues
  gitea-api POST /repos/MrNoname3/machine-setup/issues '{"title":"Bug","body":"..."}'
EOF
}

die() { printf 'gitea-api: %s\n' "$*" >&2; exit 1; }

# owner/repo of the current checkout, derived from origin. Lets `ci` and
# friends work with no arguments — an agent inside a clone should not have to
# be told which repository it is standing in.
detect_repo() {
  local url
  url=$(git config --get remote.origin.url 2>/dev/null) \
    || die "not in a git repo — pass <owner/repo> explicitly"
  url="${url%.git}"
  case "${url}" in
    https://*) printf '%s' "${url#https://}" | cut -d/ -f2- ;;
    *:*)       printf '%s' "${url##*:}" ;;
    *) die "cannot derive owner/repo from origin '${url}' — pass it explicitly" ;;
  esac
}


# JSON-encode a string (quotes included), so titles/descriptions containing
# quotes, newlines or backslashes cannot break the request body.
json_str() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json,sys; sys.stdout.write(json.dumps(sys.argv[1]))' "$1"
  else
    local s=${1//\\/\\\\}
    s=${s//\"/\\\"}; s=${s//$'\n'/\\n}; s=${s//$'\r'/\\r}; s=${s//$'\t'/\\t}
    printf '"%s"' "${s}"
  fi
}

# --- host ------------------------------------------------------------------
resolve_host() {
  if [[ -n "${GITEA_HOST:-}" ]]; then printf '%s' "${GITEA_HOST}"; return; fi
  local conf="${XDG_CONFIG_HOME:-${HOME}/.config}/gitea-api/host"
  if [[ -r "${conf}" ]]; then tr -d '[:space:]' < "${conf}"; return; fi
  local url
  url=$(git config --get remote.origin.url 2>/dev/null || true)
  case "${url}" in
    https://*) printf '%s' "${url#https://}" | cut -d/ -f1; return ;;
    *) ;;
  esac
  die "no Gitea host. Set GITEA_HOST, or write one into ${conf}, or run inside a repo whose origin is an https Gitea URL."
}

# --- credential ------------------------------------------------------------
# Fills GITEA_USER / GITEA_PASS from git's credential helper. Both stay in
# shell variables; nothing is printed. Callers must never echo them.
load_credential() {
  local cred
  cred=$(printf 'protocol=https\nhost=%s\n\n' "${HOST}" | git credential fill 2>/dev/null) \
    || die "git credential helper failed for the Gitea host"
  GITEA_USER=$(printf '%s\n' "${cred}" | sed -n 's/^username=//p' | head -1)
  GITEA_PASS=$(printf '%s\n' "${cred}" | sed -n 's/^password=//p' | head -1)
  [[ -n "${GITEA_PASS}" ]] || die "no stored credential for the Gitea host. Authenticate once (e.g. git push to a repository there) so the credential helper stores it."
}

# Replace the token and the host with placeholders anywhere they might appear
# in output. Error bodies carry the server's own URL, and the host is not to
# leave this machine any more than the token is.
scrub() {
  local s="${1//${GITEA_PASS}/***REDACTED***}"
  printf '%s' "${s//"${HOST}"/<gitea-host>}"
}

# --- request ---------------------------------------------------------------
# api <METHOD> <PATH> [BODY] [soft]
#   With `soft`, a 403 returns 3 without printing anything, for a caller that
#   has another way to ask. Every other failure still exits.
api() {
  local method="$1" path="$2" body="${3:-}" soft="${4:-}" out status
  [[ "${path#/}" != "${path}" ]] || path="/${path}"

  # curl reads the credential from stdin, so it never appears in argv.
  # Escape backslashes and quotes for curl's config syntax.
  local esc_user="${GITEA_USER//\\/\\\\}" esc_pass="${GITEA_PASS//\\/\\\\}"
  esc_user="${esc_user//\"/\\\"}"; esc_pass="${esc_pass//\"/\\\"}"

  set +e
  out=$(printf 'user = "%s:%s"\n' "${esc_user}" "${esc_pass}" \
    | curl -sS --config - \
        -w $'\n%{http_code}' \
        -X "${method}" \
        -H 'Content-Type: application/json' \
        -H 'Accept: application/json' \
        ${body:+--data-binary "${body}"} \
        "https://${HOST}/api/v1${path}" 2>&1)
  local rc=$?
  set -e
  [[ "${rc}" -eq 0 ]] || { scrub "${out}" >&2; echo >&2; die "curl failed (exit ${rc})"; }

  status="${out##*$'\n'}"
  out="${out%$'\n'*}"

  case "${status}" in
    2*)  scrub "${out}"; echo; return 0 ;;
    403)
      [[ "${soft}" = soft ]] && return 3
      scrub "${out}" >&2; echo >&2; die "HTTP 403" ;;
    *)   scrub "${out}" >&2; echo >&2; die "HTTP ${status}" ;;
  esac
}

# `ci all`: one line per repository the token can see, so "check my repos" is
# one command. It lists through /repos/search, which needs no read:user.
ci_all() {
  local page=1 per=50 all="" chunk repo line resp
  IFS= read -r -d '' PY_NAMES <<'PY' || true
import json,sys
r = json.load(sys.stdin)
a = r["data"] if isinstance(r, dict) else r
print("\n".join(sorted((x["full_name"] for x in a), key=str.lower)))
PY
  IFS= read -r -d '' PY_LINE <<'PY' || true
import json,sys
r = json.load(sys.stdin)
runs = r.get("workflow_runs") if isinstance(r, dict) else None
if runs is None:
    print("error"); sys.exit(0)
if not runs:
    print("no CI runs"); sys.exit(0)
x = runs[0]
c = x.get("conclusion") or x.get("status")
state = "OK" if c == "success" else (c if c else x.get("status"))
wf = x["path"].replace("@refs/heads/", "@").replace("@refs/pull/", "@pr/").replace("@refs/tags/", "@")
print("#%-5s %-8s %s" % (x["run_number"], state, wf))
PY
  # The server caps a page at its own maximum whatever limit is asked for, so
  # a short page proves nothing; only an empty one ends the listing.
  while :; do
    chunk=$(api GET "/repos/search?limit=${per}&page=${page}" | python3 -c "${PY_NAMES}")
    [[ -n "${chunk}" ]] || break
    all+="${chunk}"$'\n'
    page=$((page + 1))
  done
  all=$(printf '%s' "${all}" | sort -f)$'\n'
  printf '%s' "${all}" | while IFS= read -r repo; do
    [[ -n "${repo}" ]] || continue
    # api exits on a failed request; inside this loop that would end the whole
    # listing, so one repository that cannot be asked is reported and skipped.
    if resp=$(api GET "/repos/${repo}/actions/runs?limit=1" 2>&1); then
      line=$(printf '%s' "${resp}" | python3 -c "${PY_LINE}")
    else
      line="error (${resp##*gitea-api: })"
    fi
    printf '%-24s %s\n' "${repo##*/}" "${line}"
  done
}

# Emit, as one JSON array, up to LIMIT repositories from /user/repos. That
# endpoint needs read:user; without it a soft 403 switches to /repos/search,
# whose envelope is unwrapped so the array shape stays the same. Pages are
# requested until LIMIT is reached or one comes back empty, because the server
# caps a page below what may be asked for.
emit_repo_array() {
  local want="$1" page=1 per=50 base=/user/repos chunk pages="" n total=0
  if ! chunk=$(api GET "${base}?limit=${per}&page=1" "" soft); then
    printf 'gitea-api: no read:user scope — listing via /repos/search\n' >&2
    base=/repos/search
    chunk=$(api GET "${base}?limit=${per}&page=1")
  fi
  while :; do
    n=$(printf '%s' "${chunk}" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(len(d["data"] if isinstance(d, dict) else d))')
    [[ "${n}" -gt 0 ]] || break
    pages+="${chunk}"$'\n'
    total=$((total + n))
    [[ "${total}" -lt "${want}" ]] || break
    page=$((page + 1))
    chunk=$(api GET "${base}?limit=${per}&page=${page}")
  done
  printf '%s' "${pages}" | python3 -c '
import json,sys
out = []
for line in sys.stdin:
    if line.strip():
        d = json.loads(line)
        out += d["data"] if isinstance(d, dict) else d
print(json.dumps(out[:int(sys.argv[1])]))
' "${want}"
}

# --- main ------------------------------------------------------------------
[[ $# -gt 0 ]] || { usage; exit 0; }
case "$1" in -h|--help|help) usage; exit 0 ;; *) ;; esac

HOST=$(resolve_host)
load_credential

case "$1" in
  GET|POST|PATCH|PUT|DELETE)
    [[ $# -ge 2 ]] || die "usage: gitea-api $1 <PATH> [JSON_BODY]"
    api "$1" "$2" "${3:-}"
    ;;
  whoami)
    api GET /user
    ;;
  repo)
    sub="${2:-}"; shift 2 || true
    case "${sub}" in
      list)
        json=0; limit=30
        for a in "$@"; do
          case "${a}" in
            --json) json=1 ;;
            *)      limit="${a}" ;;
          esac
        done
        # It goes into the request URL, so nothing but digits gets that far.
        [[ "${limit}" =~ ^[1-9][0-9]*$ ]] ||
          die "LIMIT must be a positive whole number, got '${limit}'"
        if [[ "${json}" = 1 ]]; then
          emit_repo_array "${limit}"
        else
          emit_repo_array "${limit}" | python3 -c '
import json,sys
for r in json.load(sys.stdin):
    print("%-26s %-7s %s" % (r["full_name"], "private" if r["private"] else "public", r["default_branch"]))
'
        fi ;;
      get)      [[ $# -ge 1 ]] || die "usage: gitea-api repo get <owner/repo>"
                api GET "/repos/$1" ;;
      create)   [[ $# -ge 1 ]] || die "usage: gitea-api repo create <name> [DESC]"
                api POST /user/repos \
                  "$(printf '{"name":%s,"description":%s,"private":true,"auto_init":false}' \
                      "$(json_str "$1")" "$(json_str "${2:-}")")" ;;
      describe) [[ $# -ge 2 ]] || die "usage: gitea-api repo describe <owner/repo> <TEXT>"
                api PATCH "/repos/$1" "$(printf '{"description":%s}' "$(json_str "$2")")" ;;
      *) die "unknown repo subcommand '${sub}' (see --help)" ;;
    esac
    ;;
  issue)
    sub="${2:-}"; shift 2 || true
    case "${sub}" in
      list)   [[ $# -ge 1 ]] || die "usage: gitea-api issue list <owner/repo>"
              api GET "/repos/$1/issues?state=open" ;;
      create) [[ $# -ge 2 ]] || die "usage: gitea-api issue create <owner/repo> <TITLE> [BODY]"
              api POST "/repos/$1/issues" \
                "$(printf '{"title":%s,"body":%s}' "$(json_str "$2")" "$(json_str "${3:-}")")" ;;
      *) die "unknown issue subcommand '${sub}' (see --help)" ;;
    esac
    ;;
  pr)
    sub="${2:-}"; shift 2 || true
    case "${sub}" in
      list) [[ $# -ge 1 ]] || die "usage: gitea-api pr list <owner/repo>"
            api GET "/repos/$1/pulls?state=open" ;;
      *) die "unknown pr subcommand '${sub}' (see --help)" ;;
    esac
    ;;
  ci)
    # One-step CI answers. Repo defaults to the current checkout's origin, so
    # "why did CI fail" needs no ids, paths or URLs from the caller.
    shift
    # Everything after `ci`, in any order: the action, `full`, and/or
    # owner/repo. Repo may lead, so `ci <owner/repo>` needs no subcommand.
    sub=""; full=0; repo=""
    for a in "$@"; do
      case "${a}" in
        status|log|rerun|all)
          [[ -z "${sub}" ]] || die "ci takes one action, got '${sub}' and '${a}'"
          sub="${a}" ;;
        full) full=1 ;;
        */*)  repo="${a}" ;;
        *)    die "unexpected argument '${a}' (use: ci [status|log|rerun|all] [full] [owner/repo])" ;;
      esac
    done
    sub="${sub:-status}"
    if [[ "${sub}" = all ]]; then
      [[ -z "${repo}" ]] || die "ci all takes no owner/repo — it lists every repository the token can see"
      ci_all
      exit 0
    fi
    repo="${repo:-$(detect_repo)}"
    # Python snippets live in variables: a heredoc piped to `python3 -` would
    # take over stdin, leaving no way to feed it the JSON.
    IFS= read -r -d '' PY_RUNID <<'PY' || true
import json,sys
r = json.load(sys.stdin)["workflow_runs"]
print(r[0]["id"] if r else "")
PY
    IFS= read -r -d '' PY_STATUS <<'PY' || true
import json,sys
r = json.load(sys.stdin)["workflow_runs"][0]
print("repo      :", sys.argv[1])
print("run       : #%s (id %s)" % (r["run_number"], r["id"]))
print("workflow  :", r["path"])
print("branch    :", r.get("head_branch") or r["path"].split("@")[-1])
print("status    : %s   conclusion: %s" % (r.get("status"), r.get("conclusion")))
print("title     :", r["display_title"])
print("url       :", r["html_url"])
PY
    IFS= read -r -d '' PY_JOB <<'PY' || true
import json,sys
jobs = json.load(sys.stdin).get("jobs", [])
bad = [j for j in jobs if j.get("conclusion") not in ("success", None)]
pick = bad or jobs
print(pick[0]["id"] if pick else "")
PY

    runs=$(api GET "/repos/${repo}/actions/runs?limit=1")
    run_id=$(printf '%s' "${runs}" | python3 -c "${PY_RUNID}")
    [[ -n "${run_id}" ]] || die "no CI runs found for ${repo}"

    case "${sub}" in
      status)
        printf '%s' "${runs}" | python3 -c "${PY_STATUS}" "${repo}"
        ;;
      log)
        # The failing job's log — that is what actually explains a red build.
        job=$(api GET "/repos/${repo}/actions/runs/${run_id}/jobs" | python3 -c "${PY_JOB}")
        [[ -n "${job}" ]] || die "no jobs found for run ${run_id}"
        log=$(api GET "/repos/${repo}/actions/jobs/${job}/logs")
        if [[ "${full}" -eq 1 ]]; then
          printf '%s\n' "${log}"
        else
          # A whole job log is tens of KB; the failure is almost always at the
          # end. Show the tail by default so an agent does not drown in setup
          # noise, and say how to get the rest.
          total=$(printf '%s\n' "${log}" | wc -l)
          if [[ "${total}" -gt 80 ]]; then
            printf '... (showing last 80 of %s lines; use "ci log full" for all)\n\n' "${total}"
          fi
          printf '%s\n' "${log}" | tail -80
        fi
        ;;
      rerun)
        api POST "/repos/${repo}/actions/runs/${run_id}/rerun-failed-jobs" >/dev/null \
          && echo "re-ran failed jobs of run ${run_id} in ${repo}"
        ;;
      *) die "unknown ci subcommand '${sub}' (use: status | log | rerun)" ;;
    esac
    ;;
  *) die "unknown command '$1' (see --help)" ;;
esac
