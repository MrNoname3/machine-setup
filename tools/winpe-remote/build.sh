#!/usr/bin/env bash
#
# build.sh [-k layout] [-d drivers-dir] [-x extra-dir] <public-key-file>...
#
# Builds a Hiren's BootCD PE (Windows 11 based) ISO that can be driven from
# another machine: OpenSSH with the given keys only and a fixed host key, and
# a TightVNC server bound to loopback, reached through an SSH tunnel. The ISO
# boots from a Ventoy stick as it is.
#
#   -k ID    keyboard layout as wpeutil SetKeyboardLayout takes it
#            (default 040e:0000040e, Hungarian; 0409:00000409 is US)
#   -d DIR   Windows drivers (.inf with their files), loaded with drvload at
#            startup, for hardware Windows has no inbox driver for
#   -x DIR   anything else to carry along; it appears as Remote\extra on the
#            boot medium and, copied at startup, as X:\Remote\extra. Tools
#            that may not be redistributed go here, never into this repository.
#
# Environment:
#   WR_CACHE   downloads (default ~/.cache/winpe-remote)
#   WR_STATE   host key, known_hosts entry, the first public key (for winpe.sh)
#              and the finished ISO
#              (default ~/.local/state/winpe-remote). The host key is created
#              on the first run and reused, so a rebuild keeps the same identity.
#
set -euo pipefail

HBCD_ISO=HBCD_PE_x64.iso
HBCD_URL=https://www.hirensbootcd.org/files/${HBCD_ISO}
HBCD_SHA256=8c4c670c9c84d6c4b5a9c32e0aa5a55d8c23de851d259207d54679ea774c2498

OSSH_VERSION=10.4.0.0p1-Preview
OSSH_ZIP=OpenSSH-Win64.zip
OSSH_URL=https://github.com/PowerShell/Win32-OpenSSH/releases/download/${OSSH_VERSION}/${OSSH_ZIP}
OSSH_SHA256=b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957

TVNC_VERSION=2.8.85
TVNC_MSI=tightvnc-${TVNC_VERSION}-gpl-setup-64bit.msi
TVNC_URL=https://www.tightvnc.com/download/${TVNC_VERSION}/${TVNC_MSI}
TVNC_SHA256=d8fbed7b27ebab86df6f780f6e86f723668f3715cee521ccaa4568812aef5f3e

SRC=$(dirname "$(readlink -f "$0")")
WR_CACHE=${WR_CACHE:-${HOME}/.cache/winpe-remote}
WR_STATE=${WR_STATE:-${HOME}/.local/state/winpe-remote}
HOSTKEY=${WR_STATE}/ssh_host_ed25519_key
OUT_ISO=${WR_STATE}/winpe-remote.iso

die() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }

USAGE="usage: build.sh [-k layout] [-d drivers-dir] [-x extra-dir] <public-key-file>..."
layout=040e:0000040e drivers='' extra=''
while getopts k:d:x: opt; do
  case ${opt} in
    k) layout=${OPTARG}; [[ ${layout} =~ ^[0-9a-fA-F]{4}:[0-9a-fA-F]{8}$ ]] || die "bad layout: ${layout}" ;;
    d) drivers=${OPTARG}; [[ -d "${drivers}" ]] || die "no such directory: ${drivers}" ;;
    x) extra=${OPTARG}; [[ -d "${extra}" ]] || die "no such directory: ${extra}" ;;
    *) die "${USAGE}" ;;
  esac
done
shift $((OPTIND - 1))
[[ $# -ge 1 ]] || die "${USAGE}"

missing=
for t in curl xorriso unzip msiextract ssh-keygen sha256sum; do
  command -v "${t}" >/dev/null || missing="${missing} ${t}"
done
[[ -z "${missing}" ]] || die "missing tools:${missing}"

mkdir -p "${WR_CACHE}" "${WR_STATE}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/winpe-remote.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

fetch() { # fetch <url> <sha256> -- into the cache once, verified every time
  local f="${WR_CACHE}/${1##*/}"
  if [[ ! -s "${f}" ]]; then
    curl -fL --retry 3 -o "${f}.part" "$1" || die "download failed: $1"
    mv "${f}.part" "${f}"
  fi
  echo "$2  ${f}" | sha256sum -c --quiet - || die "checksum mismatch: ${f}"
}
fetch "${HBCD_URL}" "${HBCD_SHA256}"
fetch "${OSSH_URL}" "${OSSH_SHA256}"
fetch "${TVNC_URL}" "${TVNC_SHA256}"

if [[ ! -s "${HOSTKEY}" ]]; then
  ssh-keygen -q -t ed25519 -N '' -C winpe-remote -f "${HOSTKEY}"
  echo "new host key: ${HOSTKEY}"
fi
echo "winpe-remote $(cut -d' ' -f1,2 "${HOSTKEY}.pub")" >"${WR_STATE}/known_hosts"

R=${WORK}/Remote
mkdir -p "${R}/ssh"
cat "$@" | grep -E '^(ssh|ecdsa|sk)-' >"${R}/ssh/authorized_keys" || die "no public keys in: $*"
echo "$(wc -l <"${R}/ssh/authorized_keys") authorized key(s)"
# winpe.sh offers only this key, so a full agent does not use up the PE's
# authentication attempts on others first.
head -n1 "${R}/ssh/authorized_keys" >"${WR_STATE}/identity.pub"
cp "${HOSTKEY}" "${HOSTKEY}.pub" "${R}/ssh/"

unzip -q "${WR_CACHE}/${OSSH_ZIP}" -d "${WORK}/ossh"
mv "${WORK}"/ossh/OpenSSH-Win64 "${R}/OpenSSH"
msiextract -C "${WORK}/tvnc" "${WR_CACHE}/${TVNC_MSI}" >/dev/null
mkdir -p "${R}/TightVNC"
cp "${WORK}"/tvnc/PFiles/TightVNC/{tvnserver.exe,screenhooks32.dll,screenhooks64.dll,hookldr.exe,sas.dll,LICENSE.txt} "${R}/TightVNC/"

# Windows reads these as text, so they get CRLF line ends.
for f in start-remote.cmd tightvnc.reg; do sed 's/$/\r/' "${SRC}/files/${f}" >"${R}/${f}"; done
sed 's/$/\r/' "${SRC}/files/sshd_config" >"${R}/ssh/sshd_config"
[[ -z "${drivers}" ]] || cp -R "${drivers}" "${R}/drivers"
[[ -z "${extra}" ]] || cp -R "${extra}" "${R}/extra"

# HBCD_PE.ini is Hiren's own startup hook; its ExtPrograms block runs once
# the desktop is up, with the boot medium as Y:.
xorriso -osirrox on -indev "${WR_CACHE}/${HBCD_ISO}" -extract /HBCD_PE.ini "${WORK}/HBCD_PE.ini" 2>/dev/null
chmod u+w "${WORK}/HBCD_PE.ini"
sed -i 's|^_SUB ExtPrograms\r\?$|&\n\tEXEC Y:\\Remote\\start-remote.cmd\r|' "${WORK}/HBCD_PE.ini"
grep -q 'Remote\\start-remote.cmd' "${WORK}/HBCD_PE.ini" || die "HBCD_PE.ini has no ExtPrograms block to hook into"
sed -i 's|^_SUB Keyboard\r\?$|&\n\tEXEC !%WinDir%\\System32\\Wpeutil.exe SetKeyboardLayout '"${layout}"'\r|' "${WORK}/HBCD_PE.ini"
grep -q "SetKeyboardLayout ${layout}" "${WORK}/HBCD_PE.ini" || die "HBCD_PE.ini has no Keyboard block to hook into"

rm -f "${OUT_ISO}"
# Names as in Hiren's own image, which Windows reads through ISO 9660: the BIOS
# loader wants a plain "BOOTMGR" (no ";1", no dot), OpenSSH needs its hyphens.
xorriso -indev "${WR_CACHE}/${HBCD_ISO}" -outdev "${OUT_ISO}" \
  -compliance omit_version:no_force_dots:long_names:long_paths:deep_paths:full_ascii \
  -map "${R}" /Remote -map "${WORK}/HBCD_PE.ini" /HBCD_PE.ini \
  -boot_image any replay 2>&1 | grep -iE 'error|fail' && die "xorriso failed"
[[ -s "${OUT_ISO}" ]] || die "no ISO written"

echo "ISO: ${OUT_ISO}"
echo "host key: $(ssh-keygen -lf "${HOSTKEY}.pub")"
echo "known_hosts entry: ${WR_STATE}/known_hosts"
