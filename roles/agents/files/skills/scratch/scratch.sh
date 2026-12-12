#!/usr/bin/env bash
#
# scratch — install and try things in a throwaway environment, never on the host.
#
# `scratch install foo` is no harder to type than `apt install foo`, and lands
# in a plain podman container that can be deleted without trace.
#
set -euo pipefail

SELF=$(basename "$0")

usage() {
  cat <<EOF
Usage:
  ${SELF} install <pkg>...      install packages in the throwaway box
  ${SELF} run <cmd>...          run a command in it (created on first use)
  ${SELF} shell                 interactive shell in it
  ${SELF} venv [dir]            a Python venv instead, when only pip is needed
  ${SELF} list                  what this has created, and how old
  ${SELF} rm [name|--all]       delete it / them

The box mounts the current directory at /work and starts there. It is per
directory, so separate projects get separate boxes.

\`run\` with a single argument treats it as a shell line ("a && b | c");
with several it runs them as an argv, so quoting survives.

Environment:
  SCRATCH_IMAGE   base image (default: docker.io/library/ubuntu:24.04)
EOF
}

die() { printf '%s: %s\n' "${SELF}" "$*" >&2; exit 1; }

# Resolved through the symlink ~/.local/bin/scratch, so host-exec is found next
# to the real script.
SCRIPT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
HOST_EXEC="${SCRIPT_DIR}/../host-exec/host-exec"
IMAGE="${SCRATCH_IMAGE:-docker.io/library/ubuntu:24.04}"
LABEL="ai-stack.scratch"
# Deliberately $HOME, not $XDG_CACHE_HOME: a flatpak sandbox redirects the
# latter, so the same project would get one venv inside the sandbox and another
# on the host, and `list` would only ever see one of them. $HOME is shared.
VENV_ROOT="${HOME}/.cache/scratch-venvs"

# podman lives on the host. Inside a sandbox it is not on PATH at all, which is
# what host-exec is for — so the same command works in both places.
if command -v podman >/dev/null 2>&1; then
  PODMAN=(podman)
elif [[ -x "${HOST_EXEC}" ]]; then
  PODMAN=("${HOST_EXEC}" podman)
else
  die "podman is not reachable from here, and ${HOST_EXEC} is missing.
     For Python-only needs try '${SELF} venv', which needs no container."
fi

# One box per directory: distinct projects must not share state, and the name
# has to be stable across invocations. The hash disambiguates same-named dirs.
box_name() {
  local dir base hash
  # Resolve symlinks first. /home is a symlink to /var/home on atomic Fedora,
  # so the same project reached by either spelling would otherwise hash to two
  # different names — and the box you created would not be the box you delete.
  dir=$(cd "${PWD}" && pwd -P)
  base=$(basename "${dir}" | tr -c '[:alnum:]_.-' '-' | cut -c1-24)
  hash=$(printf '%s' "${dir}" | cksum | cut -d' ' -f1)
  printf 'scratch-%s-%s' "${base}" "${hash}"
}

exists() { "${PODMAN[@]}" container exists "$1" 2>/dev/null; }

ensure_box() {
  local name="$1"
  if exists "${name}"; then
    # A stopped box still holds everything installed in it — restart, don't recreate.
    "${PODMAN[@]}" start "${name}" >/dev/null 2>&1 || true
    return
  fi
  local dir; dir=$(cd "${PWD}" && pwd -P)
  printf '%s: creating throwaway box %s from %s\n' "${SELF}" "${name}" "${IMAGE}" >&2
  # No --userns=keep-id: rootless podman already maps container root to the
  # host user, so apt works and files in /work come out owned by you.
  "${PODMAN[@]}" run -d --name "${name}" \
    --label "${LABEL}=1" \
    --label "${LABEL}.dir=${dir}" \
    `# label=disable rather than a :z mount: relabelling would write new` \
    `# SELinux labels onto the user's own files to serve a throwaway box.` \
    --security-opt label=disable \
    `# Debian/Ubuntu drop some binaries in /usr/games, which a non-login shell` \
    `# never sees — so an installed program looks missing right after install.` \
    -e PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/usr/local/games \
    -v "${dir}:/work" -w /work \
    "${IMAGE}" sleep infinity >/dev/null \
    || die "could not create the box"
}

in_box() {
  local name="$1"; shift
  "${PODMAN[@]}" exec -i "${name}" "$@"
}

cmd_install() {
  [[ $# -ge 1 ]] || die "usage: ${SELF} install <pkg>..."
  local name; name=$(box_name); ensure_box "${name}"
  # Refresh the package index once per box, not once per install.
  in_box "${name}" sh -c 'test -f /var/lib/.scratch-updated || { apt-get update -qq && touch /var/lib/.scratch-updated; }'
  in_box "${name}" env DEBIAN_FRONTEND=noninteractive \
    apt-get install -y --no-install-recommends "$@"
}

cmd_run() {
  [[ $# -ge 1 ]] || die "usage: ${SELF} run <cmd>..."
  local name; name=$(box_name); ensure_box "${name}"
  if [[ $# -eq 1 ]]; then
    in_box "${name}" bash -lc "$1"
  else
    in_box "${name}" "$@"
  fi
}

cmd_shell() {
  local name; name=$(box_name); ensure_box "${name}"
  "${PODMAN[@]}" exec -it "${name}" bash -l
}

cmd_venv() {
  local dir="${1:-${VENV_ROOT}/$(box_name)}"
  command -v python3 >/dev/null 2>&1 || die "python3 not found"
  if [[ ! -x "${dir}/bin/python" ]]; then
    mkdir -p "$(dirname "${dir}")"
    python3 -m venv "${dir}" || die "could not create a venv at ${dir}"
  fi
  cat <<EOF
venv: ${dir}

Use it without activating anything (no shell state to leak between commands):
  ${dir}/bin/pip install <pkg>
  ${dir}/bin/python your_script.py

Remove it with:  rm -rf "${dir}"
EOF
}

cmd_list() {
  printf 'Throwaway boxes:\n'
  # `.Label "a.b"`: a dotted key is out of reach of dot syntax, and podman 6
  # renders .Labels in ps as a string, which `index` cannot look into.
  local rows
  rows=$("${PODMAN[@]}" ps -a --filter "label=${LABEL}=1" \
    --format "  {{.Names}}\t{{.Status}}\t{{.Label \"${LABEL}.dir\"}}") \
    || die "podman ps failed"
  if [[ -n "${rows}" ]]; then printf '%s\n' "${rows}"; else printf '  (none)\n'; fi
  printf '\nThrowaway venvs:\n'
  if [[ -d "${VENV_ROOT}" ]] && [[ -n "$(ls -A "${VENV_ROOT}" 2>/dev/null)" ]]; then
    for d in "${VENV_ROOT}"/*/; do
      printf '  %s\t(%s)\n' "${d%/}" "$(date -r "${d%/}" '+%Y-%m-%d' 2>/dev/null || echo '?')"
    done
  else
    printf '  (none)\n'
  fi
  printf '\nDelete what you are done with: %s rm [name|--all]\n' "${SELF}"
}

cmd_rm() {
  case "${1:-}" in
    --all)
      local ids
      mapfile -t ids < <("${PODMAN[@]}" ps -aq --filter "label=${LABEL}=1" 2>/dev/null || true)
      if [[ "${#ids[@]}" -gt 0 ]]; then
        "${PODMAN[@]}" rm -f --time 0 "${ids[@]}" >/dev/null && printf '%s: removed all boxes\n' "${SELF}"
      else
        printf '%s: no boxes to remove\n' "${SELF}"
      fi
      [[ -d "${VENV_ROOT}" ]] && rm -rf "${VENV_ROOT:?}" && printf '%s: removed all venvs\n' "${SELF}"
      ;;
    "")
      local name; name=$(box_name)
      exists "${name}" || die "no box for this directory (${name})"
      "${PODMAN[@]}" rm -f --time 0 "${name}" >/dev/null && printf '%s: removed %s\n' "${SELF}" "${name}"
      ;;
    *)
      "${PODMAN[@]}" rm -f --time 0 "$1" >/dev/null && printf '%s: removed %s\n' "${SELF}" "$1"
      ;;
  esac
}

case "${1:-}" in
  -h|--help|help|"") usage; [[ -n "${1:-}" ]] && exit 0 || exit 2 ;;
  install) shift; cmd_install "$@" ;;
  run)     shift; cmd_run "$@" ;;
  shell)   shift; cmd_shell ;;
  venv)    shift; cmd_venv "$@" ;;
  list)    shift; cmd_list ;;
  rm)      shift; cmd_rm "$@" ;;
  *) die "unknown command '$1' (see --help)" ;;
esac
