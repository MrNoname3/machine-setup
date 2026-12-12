#!/usr/bin/env bash
#
# winpe.sh COMMAND [ARG...]
#
# Drives a machine booted from the winpe-remote ISO: a shell, file transfer,
# and the screen for tools that only have a GUI.
#
#   addr                the machine's address
#   ssh [COMMAND...]    cmd.exe on the PE, or one command run there
#   push SRC... DEST    copy files or directories to the PE (DEST like X:/tools)
#   pull SRC DEST       copy a file or directory from the PE
#   viewer [PORT]       forward the PE's VNC to localhost:PORT (default 5900)
#                       for a VNC viewer, until Ctrl+C
#   shot FILE.png       screenshot
#   click X Y           left click at X,Y
#   type TEXT           type TEXT as it is
#   key KEY...          press keys or chords: enter, esc, tab, super-r, alt-f4 ...
#   run PATH            start a program through Win+R, e.g. 'X:\tools\MPTool.exe'
#
# Environment:
#   WINPE_HOST   address of the PE; by default the cached one if it still
#                presents the image's host key, else what find.sh finds
#   WINPE_PORT   SSH port (default 22; test-vm.sh forwards 2222)
#   WINPE_VNC_PORT  local port the screen commands forward VNC to (default 5959)
#   WINPE_IDENTITY  the key to log in with, its private or (with the private
#                part in an agent) public file; default: the first key
#                build.sh was given
#   PODMAN, WR_STATE  see lib.sh
#
set -euo pipefail
SRC=$(dirname "$(readlink -f "$0")")
. "${SRC}/lib.sh"

port=${WINPE_PORT:-22}
vnc_port=${WINPE_VNC_PORT:-5959}
[[ -s "${WR_STATE}/known_hosts" ]] || die "no ${WR_STATE}/known_hosts; run build.sh first"

# The image's host key is the identity check, so the address can come from
# anywhere. One master connection serves every command and the VNC forward.
ssh_opts=(
  -o User=Administrator -o Port="${port}"
  -o HostKeyAlias=winpe-remote -o UserKnownHostsFile="${WR_STATE}/known_hosts"
  -o StrictHostKeyChecking=yes
  -o IdentitiesOnly=yes -o IdentityFile="${WINPE_IDENTITY:-${WR_STATE}/identity.pub}"
  -o ControlMaster=auto -o ControlPath="${WR_STATE}/ctl-%C" -o ControlPersist=10m
)

presents_key() { # presents_key ADDR -- does ADDR:port serve the image's host key?
  local want
  want=$(cut -d' ' -f2,3 "${WR_STATE}/known_hosts")
  ssh-keyscan -T 3 -p "${port}" -t ed25519 "$1" 2>/dev/null | awk -v w="${want}" '$2 " " $3 == w { f = 1 } END { exit !f }'
}

addr() {
  if [[ -n "${WINPE_HOST:-}" ]]; then echo "${WINPE_HOST}"; return; fi
  local cache=${WR_STATE}/addr a
  if [[ -s "${cache}" ]] && a=$(cat "${cache}") && presents_key "${a}"; then echo "${a}"; return; fi
  a=$("${SRC}/find.sh") || exit 1
  echo "${a}" >"${cache}"
  echo "${a}"
}

host=
target() { [[ -n "${host}" ]] || host=$(addr); }

# The SSH master, started in the background if there is none yet; it lives on
# for ControlPersist after the last command.
master() {
  target
  ssh "${ssh_opts[@]}" -O check "${host}" 2>/dev/null || ssh "${ssh_opts[@]}" -fN "${host}"
}

# Runs COMMAND in the tools container, with vncdo reaching the PE's
# loopback-only VNC port through the master's forward. OUTDIR is /out there.
in_tools() { # in_tools OUTDIR COMMAND...
  local out=$1 img; shift
  master
  ssh "${ssh_opts[@]}" -O forward -L "127.0.0.1:${vnc_port}:127.0.0.1:5900" "${host}" 2>/dev/null || true
  img=$(tools_image)
  "${PODMAN_CMD[@]}" run --rm --network=host --security-opt label=disable \
    -e VNC="127.0.0.1::${vnc_port}" -v "${out}:/out" -w /out "${img}" "$@"
}
vnc() { local out=$1; shift; in_tools "${out}" timeout 120 vncdo -s "127.0.0.1::${vnc_port}" "$@"; }

cmd=${1:-}; [[ $# -eq 0 ]] || shift
case ${cmd} in
  addr) addr ;;
  ssh) target; exec ssh "${ssh_opts[@]}" "${host}" "$@" ;;
  push)
    [[ $# -ge 2 ]] || die "usage: winpe.sh push SRC... DEST"
    target
    exec scp -r "${ssh_opts[@]}" "${@:1:$#-1}" "${host}:${!#}" ;;
  pull)
    [[ $# -eq 2 ]] || die "usage: winpe.sh pull SRC DEST"
    target
    exec scp -r "${ssh_opts[@]}" "${host}:$1" "$2" ;;
  viewer)
    master
    echo "VNC on localhost:${1:-5900}; Ctrl+C ends it"
    exec ssh "${ssh_opts[@]}" -N -L "127.0.0.1:${1:-5900}:127.0.0.1:5900" "${host}" ;;
  shot)
    [[ $# -eq 1 ]] || die "usage: winpe.sh shot FILE.png"
    f=$(realpath -m "$1")
    # Right after a client connects, TightVNC's frame is still all black.
    # shellcheck disable=SC2016  # expands in the container
    in_tools "${f%/*}" sh -c 'for wait in 1 3 5; do
        timeout 60 vncdo -s "$VNC" pause "$wait" capture "$1" || exit 1
        /opt/vnc/bin/python -c "import sys; from PIL import Image; sys.exit(not Image.open(sys.argv[1]).getbbox())" "$1" && exit 0
      done; echo "the screen stays black" >&2; exit 1' sh "/out/${f##*/}" ;;
  click) [[ $# -eq 2 ]] || die "usage: winpe.sh click X Y"; vnc "${PWD}" move "$1" "$2" click 1 ;;
  type) [[ $# -eq 1 ]] || die "usage: winpe.sh type TEXT"; vnc "${PWD}" type "$1" ;;
  key)
    [[ $# -ge 1 ]] || die "usage: winpe.sh key KEY..."
    args=(); for k; do args+=(key "${k}"); done
    vnc "${PWD}" "${args[@]}" ;;
  run)
    [[ $# -eq 1 ]] || die "usage: winpe.sh run PATH"
    vnc "${PWD}" key super-r pause 2 type "$1" pause 1 key enter ;;
  *) sed -n '3,/^set -/{/^set -/d;s/^# \{0,1\}//;p}' "$0" >&2; exit 2 ;;
esac
