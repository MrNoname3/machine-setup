#!/usr/bin/env bash
#
# github — the GitHub CLI in a container, with publishing left to the user.
#
# gh runs in a locally built image and keeps its login in a podman volume, so
# nothing is installed on the host and the token never reaches the caller.
# Only read-only gh commands pass through. Text that would appear under the
# user's name goes out as a `draft`: a GitHub page with it filled in, which
# the user reviews and submits.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage:
  ${SELF} login                  sign in (device flow: prints a code for the browser)
  ${SELF} status                 who is signed in, and the token's scopes
  ${SELF} whoami                 login and the noreply address to commit with
  ${SELF} fork <owner/repo>      fork a repository into your account
  ${SELF} push <remote> <branch> [--force-with-lease]
                               push to a repository you own
  ${SELF} draft pr <owner/repo> <branch> <title> <body-file> [--base <branch>]
  ${SELF} draft issue <owner/repo> <title> <body-file>
                               print a GitHub page with the text filled in;
                               the user reviews it there and submits
  ${SELF} <gh command>...        read-only gh: pr/issue/run list|view, api GET, ...
  ${SELF} update                 rebuild the image with current packages
  ${SELF} logout                 sign out and delete the stored login

Runs in the current directory, which the container mounts at /work.
EOF
}

die() { printf '%s: %s\n' "${SELF}" "$*" >&2; exit 1; }

SCRIPT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
HOST_EXEC="${SCRIPT_DIR}/../host-exec/host-exec"
IMAGE=localhost/ai-stack-github
VOLUME=ai-stack-github-config
# GitHub cuts off a prefilled page whose URL is longer than this.
URL_MAX=8000

if command -v podman >/dev/null 2>&1; then
  PODMAN=(podman)
elif [[ -x "${HOST_EXEC}" ]]; then
  PODMAN=("${HOST_EXEC}" podman)
else
  die "podman is not reachable from here, and ${HOST_EXEC} is missing."
fi

# The image carries the hash of the Containerfile it was built from, so a
# changed file (a Renovate bump, pulled in) rebuilds it on the next call.
HASH_LABEL=ai-stack.containerfile-sha256
containerfile_hash() { sha256sum "${SCRIPT_DIR}/Containerfile" | cut -d' ' -f1; }

image_current() {
  [[ -z "${IMAGE_OK:-}" ]] || return 0
  [[ "$("${PODMAN[@]}" image inspect --format "{{index .Labels \"${HASH_LABEL}\"}}" "${IMAGE}" 2>/dev/null)" \
    = "$(containerfile_hash)" ]] && IMAGE_OK=1
}

# Builds the image, then removes the one it replaces.
build_image() {
  local old new
  old=$("${PODMAN[@]}" image inspect --format '{{.Id}}' "${IMAGE}" 2>/dev/null || true)
  [[ -z "${old}" ]] || printf '%s: rebuilding %s\n' "${SELF}" "${IMAGE}" >&2
  "${PODMAN[@]}" build -q "$@" --label "${HASH_LABEL}=$(containerfile_hash)" -t "${IMAGE}" \
    -f "${SCRIPT_DIR}/Containerfile" "${SCRIPT_DIR}" >/dev/null || die "could not build ${IMAGE}"
  new=$("${PODMAN[@]}" image inspect --format '{{.Id}}' "${IMAGE}")
  if [[ -n "${old}" ]] && [[ "${old}" != "${new}" ]]; then
    "${PODMAN[@]}" image rm "${old}" >/dev/null 2>&1 \
      || printf '%s: the previous image %s is still in use; remove it later\n' "${SELF}" "${old:0:12}" >&2
  fi
  IMAGE_OK=1
}

# The mount must not expose the home directory, which holds other credentials.
work_dir() {
  local dir home
  dir=$(pwd -P); home=$(cd "${HOME}" && pwd -P)
  case "${dir}" in
    "${home}"|/) die "run this from a project directory: ${dir} would be mounted whole" ;;
    *) ;;
  esac
  printf '%s' "${dir}"
}

scrub() { sed -E 's/(gh[opsur]|github_pat)_[A-Za-z0-9_]{20,}/\1_[redacted]/g'; }

in_box() {
  image_current || build_image
  # Git hooks are off: a repository's hooks would run beside the gh login, and
  # most need tools this image does not carry.
  "${PODMAN[@]}" run --rm -i --security-opt label=disable \
    -e GH_NO_UPDATE_NOTIFIER=1 -e GH_PROMPT_DISABLED=1 \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=core.hooksPath -e GIT_CONFIG_VALUE_0=/dev/null \
    -v "${VOLUME}:/root/.config/gh" -v "$(work_dir):/work" -w /work \
    "${IMAGE}" "$@"
}

# Output passes through scrub on both streams; the exit status is gh's.
gh_box() { { in_box gh "$@" 2> >(scrub >&2); } | scrub; }

# gh commands that only read, plus fork, which creates a copy under the
# user's own account. Everything else in gh can publish or change something.
allowed() {
  case "${1:-} ${2:-}" in
    "pr list"|"pr view"|"pr diff"|"pr checks"|"pr status"|"pr checkout" \
    |"issue list"|"issue view"|"issue status" \
    |"repo view"|"repo list"|"repo clone" \
    |"run list"|"run view"|"run watch"|"run download" \
    |"workflow list"|"workflow view" \
    |"release list"|"release view"|"release download" \
    |"label list"|"gist list"|"gist view"|"cache list"|"ruleset list"|"ruleset view" \
    |"search "*|"status "*|"version "*|"help "*) return 0 ;;
    "api "*) api_is_read "${@:2}" ;;
    *) return 1 ;;
  esac
}

# gh api sends a POST as soon as a field is given, unless -X GET says otherwise.
# GraphQL is refused wherever it appears, since a query can carry a mutation.
api_is_read() {
  local method="" fields=0 a
  while [[ $# -gt 0 ]]; do
    a=$1; shift
    case "${a}" in
      graphql|/graphql) return 1 ;;
      -X|--method) method=${1:-}; shift || true ;;
      -X*) method=${a#-X} ;;
      --method=*) method=${a#--method=} ;;
      -f|-F|--field|--raw-field|--input) fields=1; shift || true ;;
      -f*|-F*|--field=*|--raw-field=*|--input=*) fields=1 ;;
      *) ;;
    esac
  done
  method=$(printf '%s' "${method}" | tr '[:lower:]' '[:upper:]')
  [[ "${method}" = GET ]] || { [[ -z "${method}" ]] && [[ "${fields}" -eq 0 ]]; }
}

cmd_login() {
  printf '%s: open https://github.com/login/device and enter the code below.\n' "${SELF}" >&2
  { in_box env BROWSER=true gh auth login --hostname github.com --git-protocol https --web </dev/null \
      2> >(scrub >&2); } | scrub
}

cmd_status() { gh_box auth status 2>&1 | grep -v -i 'token:'; }

cmd_whoami() {
  gh_box api user --jq '"\(.login) \(.id)+\(.login)@users.noreply.github.com"'
}

cmd_fork() {
  [[ $# -eq 1 ]] || die "usage: ${SELF} fork <owner/repo>"
  gh_box repo fork "$1" --clone=false
}

# Pushes only to a repository owned by the signed-in account, and only commits
# that carry its noreply address, so a private email never reaches GitHub.
cmd_push() {
  [[ $# -ge 2 ]] || die "usage: ${SELF} push <remote> <branch> [--force-with-lease]"
  local remote=$1 branch=$2; shift 2
  case "${1:-}" in ""|--force-with-lease) ;; *) die "unsupported push option: $1" ;; esac
  # shellcheck disable=SC2016  # expanded by the shell inside the container
  { in_box sh -euc '
      remote=$1 branch=$2 lease=$3
      # A refspec would push something other than the branch the checks read.
      case "$branch" in -*|+*|*:*) echo "$branch: give a plain local branch name" >&2; exit 1 ;; esac
      git rev-parse -q --verify "refs/heads/$branch" >/dev/null || { echo "$branch is not a local branch" >&2; exit 1; }
      login=$(gh api user --jq .login)
      # Every URL git pushes to, pushurl and pushInsteadOf applied.
      urls=$(git remote get-url --push --all "$remote")
      for url in $urls; do
        owner=$(printf "%s" "$url" | sed -nE "s#^(https://github\.com/|git@github\.com:)([^/]+)/.*#\2#p")
        [ -n "$owner" ] || { echo "$remote pushes to $url, which is not on GitHub" >&2; exit 1; }
        [ "$owner" = "$login" ] || { echo "$remote pushes to $owner, not to $login: push to your fork" >&2; exit 1; }
      done
      # Commits already on a GitHub remote are public there; those on any other
      # remote, a private forge included, still count as unpublished.
      gh_remotes=$(git remote -v | sed -nE "s#^([^[:space:]]+)[[:space:]]+(https://github\.com/|git@github\.com:).*#--remotes=\1#p" | sort -u)
      emails=$(git log --format="%ae%n%ce" "refs/heads/$branch" --not $gh_remotes)
      other=$(printf "%s\n" "$emails" | grep -v "@users\.noreply\.github\.com$" | grep -c . || true)
      [ "$other" -eq 0 ] || { echo "$other author/committer fields on unpushed commits are not a GitHub noreply address (see: whoami)" >&2; exit 1; }
      git -c credential.helper= -c "credential.https://github.com.helper=!gh auth git-credential" \
        push ${lease:+"$lease"} "$remote" "refs/heads/$branch"
    ' sh "${remote}" "${branch}" "${1:-}" 2> >(scrub >&2); } | scrub
}

uri() { in_box jq -sRr @uri; }

cmd_draft() {
  local kind=${1:-}; shift || true
  local repo url title body base=""
  case "${kind}" in
    pr)
      [[ $# -ge 4 ]] || die "usage: ${SELF} draft pr <owner/repo> <branch> <title> <body-file> [--base <branch>]"
      repo=$1; local branch=$2; title=$3; body=$4; shift 4
      case "$#:${1:-}" in
        0:) ;;
        2:--base) base=$2 ;;
        *) die "unexpected arguments after the body file: $*" ;;
      esac
      [[ -n "${base}" ]] || base=$(gh_box api "repos/${repo}" --jq .default_branch)
      local login; login=$(gh_box api user --jq .login)
      url="https://github.com/${repo}/compare/${base}...${login}:${branch}?quick_pull=1&title=$(printf '%s' "${title}" | uri)"
      ;;
    issue)
      [[ $# -eq 3 ]] || die "usage: ${SELF} draft issue <owner/repo> <title> <body-file>"
      repo=$1; title=$2; body=$3
      url="https://github.com/${repo}/issues/new?title=$(printf '%s' "${title}" | uri)"
      ;;
    *) die "usage: ${SELF} draft pr|issue ..." ;;
  esac
  [[ -f "${body}" ]] || die "no such body file: ${body}"
  local full; full="${url}&body=$(uri < "${body}")"
  if [[ "${#full}" -le "${URL_MAX}" ]]; then
    printf '%s\n' "${full}"
  else
    printf '%s\n' "${url}"
    printf '%s: the body is too long for the link; paste %s into the page by hand.\n' "${SELF}" "${body}" >&2
  fi
}

cmd_logout() {
  gh_box auth logout --hostname github.com || true
  "${PODMAN[@]}" volume rm -f "${VOLUME}" >/dev/null
  printf '%s: signed out and the stored login deleted. Revoke the "GitHub CLI" grant under\n' "${SELF}"
  printf '  https://github.com/settings/applications to invalidate the token itself.\n'
}

case "${1:-}" in
  -h|--help|"") usage; [[ -n "${1:-}" ]] && exit 0 || exit 2 ;;
  login)  cmd_login ;;
  status) cmd_status ;;
  whoami) cmd_whoami ;;
  fork)   shift; cmd_fork "$@" ;;
  push)   shift; cmd_push "$@" ;;
  draft)  shift; cmd_draft "$@" ;;
  update) build_image --pull=always --no-cache && printf '%s: image rebuilt\n' "${SELF}" ;;
  logout) cmd_logout ;;
  *)
    allowed "$@" || die "'gh $*' can publish or change something on GitHub, so it is not run.
  Text for the user to submit goes out as '${SELF} draft'; anything else, ask the user to do."
    gh_box "$@"
    ;;
esac
