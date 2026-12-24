#!/usr/bin/env bash
#
# ghidra-headless — Ghidra's analyzeHeadless in a container.
#
#   ghidra-headless <project dir> <project name> -import <file> [option]...
#
# Takes analyzeHeadless's own arguments. The container has no network and sees
# only the project directory (writable), the imported files and the -scriptPath
# directory (read-only), each under its own path. The image is built on first
# use from the Containerfile beside this script. GHIDRA_HEADLESS_MAXMEM sets
# Java's heap (Ghidra's default: 2G).
#
set -euo pipefail

SELF=$(basename "$0")
die() { printf '%s: %s\n' "${SELF}" "$*" >&2; exit 1; }

SCRIPT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
IMAGE=localhost/ghidra-headless
HASH_LABEL=machine-setup.containerfile-sha256

command -v podman >/dev/null 2>&1 || die "podman is not reachable from here"
[[ $# -ge 2 ]] || die "usage: ${SELF} <project dir> <project name> -import <file> [option]..."
[[ -d "$1" ]] || die "no such project directory: $1"

hash=$(sha256sum "${SCRIPT_DIR}/Containerfile" | cut -d' ' -f1)
built=$(podman image inspect --format "{{index .Labels \"${HASH_LABEL}\"}}" "${IMAGE}" 2>/dev/null || true)
if [[ "${built}" != "${hash}" ]]; then
  printf '%s: building %s\n' "${SELF}" "${IMAGE}" >&2
  old=$(podman image inspect --format '{{.Id}}' "${IMAGE}" 2>/dev/null || true)
  podman build --label "${HASH_LABEL}=${hash}" -t "${IMAGE}" \
    -f "${SCRIPT_DIR}/Containerfile" "${SCRIPT_DIR}" >&2 || die "could not build ${IMAGE}"
  if [[ -n "${old}" ]]; then
    podman image rm "${old}" >/dev/null 2>&1 || true
  fi
fi

project=$(realpath "$1"); shift
mounts=(-v "${project}:${project}")
args=("${project}")
option=""
for arg in "$@"; do
  case "${arg}" in
    -*) option=${arg} ;;
    *)
      if [[ "${option}" == -import || "${option}" == -scriptPath ]]; then
        [[ -e "${arg}" ]] || die "no such file: ${arg}"
        arg=$(realpath "${arg}")
        mounts+=(-v "${arg}:${arg}:ro")
      fi ;;
  esac
  args+=("${arg}")
done

# Ghidra keeps its settings and compiled scripts in the home directory, which
# goes away with the container.
exec podman run --rm --network none --cap-drop all --security-opt no-new-privileges \
  --security-opt label=disable --read-only --tmpfs /tmp --tmpfs /root \
  -e HOME=/root -e GHIDRA_HEADLESS_MAXMEM="${GHIDRA_HEADLESS_MAXMEM:-2G}" \
  "${mounts[@]}" "${IMAGE}" "${args[@]}"
