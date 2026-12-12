# shellcheck shell=bash
# Shared by winpe.sh and test-vm.sh; sourced, not run.
#
#   PODMAN     the podman command (default podman; inside a Flatpak sandbox
#              "flatpak-spawn --host podman")
#   WR_STATE   as for build.sh

WR_STATE=${WR_STATE:-${HOME}/.local/state/winpe-remote}
read -r -a PODMAN_CMD <<<"${PODMAN:-podman}"

die() { printf '%s: %s\n' "${0##*/}" "$*" >&2; exit 1; }

# Prints the name of the tools image, building it first if the Containerfile
# changed since the last build: the tag is the Containerfile's own hash.
tools_image() {
  local src tag
  src=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
  tag=localhost/winpe-remote-tools:$(sha256sum "${src}/Containerfile" | cut -c1-12)
  if ! "${PODMAN_CMD[@]}" image exists "${tag}"; then
    echo "building ${tag}" >&2
    local log
    log=$("${PODMAN_CMD[@]}" build -t "${tag}" -f "${src}/Containerfile" "${src}" 2>&1) \
      || { printf '%s\n' "${log}" | tail -20 >&2; die "building the tools image failed"; }
  fi
  echo "${tag}"
}
