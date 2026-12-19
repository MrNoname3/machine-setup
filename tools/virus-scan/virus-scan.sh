#!/bin/sh
# Usage: virus-scan.sh [--root] [--offline] PATH...
#   Scans files and directories with ClamAV in a throwaway container and lists
#   what it finds; it never deletes or moves anything.
#   --root     scan as root (sudo), for a whole machine: virus-scan.sh --root /
#   --offline  skip the signature update
# Exit status as clamscan's: 0 nothing found, 1 something found, 2 an error.
set -eu

image=docker.io/clamav/clamav:stable
db=${XDG_CACHE_HOME:-${HOME}/.cache}/virus-scan/db
root=0
update=1

while [ $# -gt 0 ]; do
  case $1 in
  --root) root=1 ;;
  --offline) update=0 ;;
  --) shift; break ;;
  -*) echo "usage: virus-scan.sh [--root] [--offline] PATH..." >&2; exit 2 ;;
  *) break ;;
  esac
  shift
done
if [ $# -eq 0 ]; then
  echo "usage: virus-scan.sh [--root] [--offline] PATH..." >&2
  exit 2
fi

# Signatures live in a directory of the user's, so a scan as root uses them
# too. The first run copies the ones the image ships, so only the newest daily
# signatures are downloaded. label=disable lets the container read any file
# under SELinux without relabelling it.
mkdir -p "${db}"
if [ "${update}" = 1 ]; then
  podman run --rm --pull=newer --security-opt label=disable -v "${db}:/db" \
    --entrypoint sh "${image}" -c '
      [ -e /db/main.cvd ] || [ -e /db/main.cld ] || cp -R /var/lib/clamav/. /db/
      freshclam --foreground --user=root --datadir=/db --stdout --quiet'
elif [ ! -e "${db}/main.cvd" ] && [ ! -e "${db}/main.cld" ]; then
  echo "virus-scan: no signatures in ${db} yet; run once without --offline" >&2
  exit 2
fi

# Each path is bound at /host plus its own path and the container scans /host.
# Podman's ro covers only the top mount, so every mount below is bound again,
# read-only (B); pseudo filesystems and what a user cannot reach are excluded
# (X), and in a scan of / so are /proc, /sys, /dev, /run and ostree's /sysroot.
# The mount option is CSV: paths are quoted, their quotes doubled.
nl='
'
excl=
n=$#
set -f
while [ "${n}" -gt 0 ]; do
  p=$(realpath -e -- "$1") || exit 2
  [ "${p}" = / ] && excl="${excl}${nl}--exclude-dir=^/host/(proc|sys|dev|run|sysroot)(/|$)"
  below=$(awk -v p="${p}" '
    function dec(s, o) {
      while (match(s, /\\[0-7][0-7][0-7]/)) {
        o = o substr(s, 1, RSTART - 1) sprintf("%c", substr(s, RSTART + 1, 1) * 64 \
          + substr(s, RSTART + 2, 1) * 8 + substr(s, RSTART + 3, 1))
        s = substr(s, RSTART + 4)
      }
      return o s
    }
    { for (i = 7; $i != "-"; i++); m = dec($5) }
    m == p || (p != "/" && index(m, p "/") != 1) || seen[m]++ { next }
    p == "/" && m ~ /^\/(proc|sys|dev|run|sysroot)(\/|$)/ { next }
    { print ($(i + 1) ~ /^(proc|sysfs|devtmpfs|devpts|cgroup2?|securityfs|selinuxfs|debugfs|tracefs|pstore|bpf|mqueue|hugetlbfs|configfs|fusectl|autofs|rpc_pipefs|efivarfs|binfmt_misc|nsfs)$/ ? "X" : "B") m }' \
    /proc/self/mountinfo)
  IFS=${nl}
  for m in "B${p}" ${below}; do
    kind=${m%"${m#?}"}
    m=${m#?}
    if [ "${kind}" = B ] && [ "${root}" = 0 ] && [ "${m}" != "${p}" ]; then
      if [ -d "${m}" ]; then (cd "${m}") 2>/dev/null || kind=X
      else [ -r "${m}" ] || kind=X; fi
    fi
    if [ "${kind}" = X ]; then
      re=$(printf '%s' "${m}" | sed 's/[][\\.*^$+?(){}|]/\\&/g')
      excl="${excl}${nl}--exclude-dir=^/host${re}(/|$)"
      continue
    fi
    src=$(printf '%s' "${m}" | sed 's/"/""/g')
    dst=$(printf '%s' "/host${m%/}" | sed 's/"/""/g')
    set -- "$@" --mount "type=bind,\"src=${src}\",\"dst=${dst}\",ro=true"
  done
  unset IFS
  shift
  n=$((n - 1))
done

# The scanner keeps only DAC_READ_SEARCH, for reading as root, and no network;
# the paths are printed as they are on the machine.
IFS=${nl}
# shellcheck disable=SC2016,SC2086  # $ is for the container; one exclusion a line
set -- run --rm --network=none --security-opt label=disable \
  --cap-drop=all --cap-add=DAC_READ_SEARCH -v "${db}:/db:ro" "$@" \
  --entrypoint sh "${image}" -c '
    { clamscan --database=/db --recursive --infected --max-filesize=2000M \
        --max-scansize=2000M "$@" /host 2>&1; echo $? >/tmp/rc; } |
      sed "s|/host/|/|"
    exit "$(cat /tmp/rc)"' sh ${excl}
unset IFS
set +f

if [ "${root}" = 0 ]; then
  exec podman "$@"
fi

# Root's podman gets the user's copy of the image, so it scans with the same
# version offline, and drops it afterwards unless it had the image before.
podman image save -q "${image}" | sudo ${SUDO_ASKPASS:+-A} sh -c '
  image=$1; shift
  had=1; podman image exists "${image}" || had=0
  podman load -q >/dev/null || exit 2
  rc=0; podman "$@" </dev/null || rc=$?
  [ "${had}" = 1 ] || podman image rm -i "${image}" >/dev/null
  exit "${rc}"' sh "${image}" "$@"
