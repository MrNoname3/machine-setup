#!/usr/bin/env bash
#
# test-vm.sh start [ISO] | wait | shot FILE.png | stop
#
# Boots the ISO (default: the one build.sh wrote) in a KVM virtual machine
# inside a container, to try a build without a real machine. KVM is needed:
# emulated, the PE does not get to its desktop. The VM has an
# empty 8 GiB disk to point disk tools at.
#
#   start   boot it; the PE's SSH is on 127.0.0.1:2222, the VM's own screen
#           on VNC 127.0.0.1:5958
#   wait    until the PE's sshd answers with the image's host key (10 min)
#   shot    screenshot of the VM's screen, also before the PE's VNC is up
#   stop    power it off and remove the container
#
# Once it is up, winpe.sh works on it with WINPE_HOST=127.0.0.1 WINPE_PORT=2222.
#
set -euo pipefail
SRC=$(dirname "$(readlink -f "$0")")
. "${SRC}/lib.sh"

NAME=winpe-remote-vm
SSH_PORT=2222
VNC_DISPLAY=58   # QEMU's VNC display: port 5900 + 58

presents_key() {
  local want
  want=$(cut -d' ' -f2,3 "${WR_STATE}/known_hosts")
  ssh-keyscan -T 3 -p "${SSH_PORT}" -t ed25519 127.0.0.1 2>/dev/null | awk -v w="${want}" '$2 " " $3 == w { f = 1 } END { exit !f }'
}

case ${1:-} in
  start)
    iso=$(realpath -e "${2:-${WR_STATE}/winpe-remote.iso}") || die "no ISO: ${2:-${WR_STATE}/winpe-remote.iso}"
    img=$(tools_image)
    # shellcheck disable=SC2016  # $1 expands in the container's shell
    "${PODMAN_CMD[@]}" run -d --rm --name "${NAME}" --network=host --device /dev/kvm \
      --security-opt label=disable -v "${iso%/*}:/iso:ro" "${img}" sh -c '
        qemu-img create -q -f qcow2 /tmp/disk.qcow2 8G &&
        exec qemu-system-x86_64 -machine q35 -accel kvm -cpu host -smp 2 -m 4096 \
          -cdrom "/iso/$1" -boot d \
          -drive file=/tmp/disk.qcow2,if=none,id=d0 -device ide-hd,drive=d0,bus=ide.1 \
          -netdev user,id=n0,hostfwd=tcp:127.0.0.1:'"${SSH_PORT}"'-:22 -device e1000,netdev=n0 \
          -vga std -display vnc=127.0.0.1:'"${VNC_DISPLAY}" sh "${iso##*/}" >/dev/null
    echo "started; '${0##*/} wait' returns once SSH is up"
    ;;
  wait)
    [[ -s "${WR_STATE}/known_hosts" ]] || die "no ${WR_STATE}/known_hosts; run build.sh first"
    for _ in $(seq 120); do
      "${PODMAN_CMD[@]}" container exists "${NAME}" || die "the VM is not running"
      if presents_key; then echo "up: WINPE_HOST=127.0.0.1 WINPE_PORT=${SSH_PORT}"; exit 0; fi
      sleep 5
    done
    die "no SSH after 10 minutes; '${0##*/} shot' shows where it stopped"
    ;;
  shot)
    [[ $# -eq 2 ]] || die "usage: test-vm.sh shot FILE.png"
    f=$(realpath -m "$2")
    "${PODMAN_CMD[@]}" run --rm --network=host --security-opt label=disable \
      -v "${f%/*}:/out" "$(tools_image)" \
      timeout 60 vncdo -s "127.0.0.1::$((5900 + VNC_DISPLAY))" capture "/out/${f##*/}"
    ;;
  stop) "${PODMAN_CMD[@]}" rm -f -t 0 "${NAME}" >/dev/null ;;
  *) sed -n '3,/^set -/{/^set -/d;s/^# \{0,1\}//;p}' "$0" >&2; exit 2 ;;
esac
