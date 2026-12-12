#!/usr/bin/env bash
#
# host-exec — say whether this session is sandboxed, and run commands on the
# real host when it is.
#
# Why this exists: an agent given a shell cannot tell from inside whether that
# shell is the machine or a container view of it. The failure is quiet and
# misleading — a command "is not installed", a service "is not running", a
# config file "does not exist" — and the agent reports a wrong conclusion
# instead of a missing escape hatch. This answers the question directly, and
# on a native machine says so plainly so nobody invents a sandbox that is not
# there.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  host-exec --check                  where am I, and how do I reach the host
  host-exec <command> [args...]      run it on the host (or directly, if native)

Examples:
  host-exec --check
  host-exec systemctl --user status ollama
  host-exec bash -lc 'echo "$PATH"'
EOF
}

die() { printf 'host-exec: %s\n' "$*" >&2; exit 1; }

# --- detection --------------------------------------------------------------
# KIND is what we are in; RUNNER is the argv prefix that reaches the host, or
# empty when none is needed (native) or none exists (sealed container).
KIND=""; RUNNER=(); APPID=""

detect() {
  # Flatpak. /.flatpak-info is written by the sandbox itself and is the only
  # reliable marker; flatpak-spawn --host asks the portal on the host to run
  # the command, so it is the sanctioned way out rather than a hole.
  if [[ -f /.flatpak-info ]]; then
    APPID=$(sed -n 's/^name=//p' /.flatpak-info | head -1)
    if command -v flatpak-spawn >/dev/null 2>&1; then
      KIND=flatpak; RUNNER=(flatpak-spawn --host)
    else
      KIND=flatpak-sealed
    fi
    return
  fi

  # distrobox / toolbx: OCI containers that deliberately keep a path home.
  if [[ -f /run/.containerenv ]] || [[ -f /run/.toolboxenv ]] || [[ -f /.dockerenv ]]; then
    if command -v distrobox-host-exec >/dev/null 2>&1; then
      KIND=distrobox; RUNNER=(distrobox-host-exec)
    elif command -v flatpak-spawn >/dev/null 2>&1; then
      KIND=toolbx; RUNNER=(flatpak-spawn --host)
    else
      KIND=container
    fi
    return
  fi

  KIND=native
}

# A marker plus a binary is not proof the way out works — the portal may be
# absent or refused. Only a round trip settles it.
probe() {
  [[ ${#RUNNER[@]} -gt 0 ]] || return 1
  "${RUNNER[@]}" true >/dev/null 2>&1
}

# --- report -----------------------------------------------------------------
check() {
  case "${KIND}" in
    native)
      cat <<'EOF'
environment : native — this shell is the machine
host access : not needed
commands    : run them directly, as you normally would
EOF
      echo   "note        : host-exec still works here and changes nothing, so a"
      echo   "              script may call it unconditionally."
      ;;
    flatpak|toolbx|distrobox)
      local label="${KIND}"
      [[ "${KIND}" = flatpak ]] && label="flatpak sandbox${APPID:+ (}${APPID}${APPID:+)}"
      printf 'environment : %s\n' "${label}"
      if probe; then
        printf 'host access : working, via %s\n' "${RUNNER[*]}"
        printf 'commands    : host-exec <cmd> ...    e.g. host-exec systemctl --user status ollama\n'
        cat <<'EOF'
caveats     : the sandbox has its own /tmp, its own $XDG_CONFIG_HOME and a
              different $PATH than the host, so a file written here may be
              invisible there and a program on the host may look missing here.
              $HOME is normally shared — put files both sides need under it.
EOF
      else
        printf 'host access : BLOCKED — %s exists but is refused\n' "${RUNNER[*]}"
        cat <<'EOF'
commands    : you cannot reach the host. Say so rather than concluding that
              whatever you were looking for is absent or broken.
EOF
      fi
      ;;
    flatpak-sealed|container)
      printf 'environment : %s, with no way out\n' \
        "$([[ "${KIND}" = flatpak-sealed ]] && echo 'flatpak sandbox' || echo 'container')"
      cat <<'EOF'
host access : none
commands    : anything outside this container is unreachable. A missing
              program or service here says nothing about the host — report the
              boundary, do not guess past it.
EOF
      ;;
    *) ;;
  esac
}

# --- main -------------------------------------------------------------------
detect

case "${1:-}" in
  -h|--help|help) usage; exit 0 ;;
  --check|"")     check; exit 0 ;;
  *) ;;
esac

if [[ ${#RUNNER[@]} -eq 0 ]]; then
  case "${KIND}" in
    native) exec "$@" ;;
    *) die "no way out of this ${KIND} — cannot run '$1' on the host" ;;
  esac
fi

# flatpak-spawn keeps the working directory but hands the host its own $PWD,
# so a program that trusts $PWD (opencode does) would start in $HOME.
[[ "${RUNNER[0]}" = flatpak-spawn ]] && RUNNER+=("--env=PWD=${PWD}")

exec "${RUNNER[@]}" "$@"
