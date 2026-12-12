#!/usr/bin/env bash
#
# api-key.sh — one API key per client of the stack, kept where nginx reads them.
#
set -euo pipefail

SELF=$(basename "$0")
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEYS="$REPO/services/nginx/keys/clients.map"
URL="${AI_STACK_URL:-http://127.0.0.1:4000}"

usage() {
  cat <<EOF
Usage: $SELF <name>           print the key of client <name>
       $SELF new <name>       create a key for a new client
       $SELF revoke <name>    remove a client's key
       $SELF list             names of the clients that have a key

Every client sends its own key as 'Authorization: Bearer <key>', and nginx logs
the name it belongs to. Revoking one client leaves the others working.

Examples:
  $SELF new homeassistant
  curl -H "Authorization: Bearer \$($SELF homeassistant)" localhost:4000/v1/models
EOF
}

die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

# The name ends up as an nginx map value and in the access log.
check_name() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] ||
    die "'$1' is not a valid name: lowercase letters, digits and '-' only."
}

key_of() {
  [ -r "$KEYS" ] || return 1
  sed -n "s/^\"Bearer \([0-9a-f]*\)\"[[:space:]]*$1;\$/\1/p" "$KEYS" | head -1
}

# nginx reads the map at startup and on reload; a key file that changes under
# a running server does nothing until then. Test first, so a bad line cannot
# take the running configuration down with it. Returns 1 when there is no
# running nginx to reload.
reload() {
  if ! command -v podman >/dev/null 2>&1; then
    printf '%s: podman not found here — reload nginx on the host:\n' "$SELF" >&2
    printf '  podman exec nginx nginx -s reload -c /etc/nginx/ai/nginx.conf\n' >&2
    return 1
  fi
  if ! podman container exists nginx 2>/dev/null; then
    return 1
  fi
  podman exec nginx nginx -t -q -c /etc/nginx/ai/nginx.conf ||
    die "nginx rejected the key file; the running configuration is unchanged."
  podman exec nginx nginx -s reload -c /etc/nginx/ai/nginx.conf 2>/dev/null ||
    die "nginx did not take the reload; check: podman logs nginx"
}

# A reload hands over to new workers asynchronously, so a revoked key keeps
# working for a moment after nginx has been told. Ask with the key until the
# answer is the one expected, rather than reporting done while it is not.
confirm() { # key expected-status
  local got=""
  for _ in $(seq 1 50); do
    got=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 \
            -H "Authorization: Bearer $1" "$URL/v1/models" || true)
    [ "$got" = "$2" ] && return 0
    sleep 0.1
  done
  die "nginx still answers $got for that key, not $2."
}

[ "$#" -ge 1 ] || { usage >&2; exit 2; }

case "$1" in
  -h|--help)
    usage ;;

  list)
    [ -r "$KEYS" ] || exit 0
    sed -n 's/^"Bearer [0-9a-f]*"[[:space:]]*\([a-z0-9-]*\);$/\1/p' "$KEYS" ;;

  new)
    [ "$#" -eq 2 ] || die "usage: $SELF new <name>"
    check_name "$2"
    [ -z "$(key_of "$2")" ] || die "'$2' already has a key; revoke it first to replace it."
    mkdir -p "$(dirname "$KEYS")"
    key=$(od -An -tx1 -N24 /dev/urandom | tr -d ' \n')
    umask 077
    printf '"Bearer %s" %s;\n' "$key" "$2" >> "$KEYS"
    if reload; then confirm "$key" 200; fi
    printf '%s\n' "$key" ;;

  revoke)
    [ "$#" -eq 2 ] || die "usage: $SELF revoke <name>"
    check_name "$2"
    old=$(key_of "$2")
    [ -n "$old" ] || die "'$2' has no key."
    tmp=$(mktemp "$KEYS.XXXXXX")
    grep -v "\"[[:space:]]*$2;\$" "$KEYS" > "$tmp" || true
    chmod 600 "$tmp"
    mv "$tmp" "$KEYS"
    if reload; then confirm "$old" 401; fi ;;

  *)
    [ "$#" -eq 1 ] || { usage >&2; exit 2; }
    check_name "$1"
    key=$(key_of "$1")
    [ -n "$key" ] || die "'$1' has no key. Create one with: $SELF new $1"
    printf '%s\n' "$key" ;;
esac
