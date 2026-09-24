#!/usr/bin/env bash
#
# tls.sh — certificates for the LAN listener: the stack's own CA, the server
# certificate nginx presents, and one client certificate per machine allowed in.
#
set -euo pipefail

SELF=$(basename "$0")
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SVC="$REPO/services/nginx"
TLS="$SVC/tls"          # mounted into nginx: public certs, server key, serials
CA="$SVC/ca"            # never mounted: the CA key and the issued client bundles
MAP="$TLS/clients.map"
URL="${AI_STACK_TLS_URL:-https://127.0.0.1:8443}"
DAYS=825                # what Apple platforms accept for a leaf certificate

usage() {
  cat <<EOF
Usage: $SELF init            create the CA and the server certificate, and
                             switch the LAN listener on
       $SELF server          issue the server certificate again, e.g. after
                             this machine's address has changed
       $SELF new <name>      issue a client certificate
       $SELF revoke <name>   stop accepting a client certificate
       $SELF list            names of the accepted client certificates

A client needs three files from $CA/clients/<name>/: client.crt and client.key
to prove who it is, and ca.crt to check that it reached this machine.

Example:
  $SELF new laptop
  curl --cacert ca.crt --cert client.crt --key client.key \\
       -H "Authorization: Bearer \$(scripts/api-key.sh laptop)" \\
       https://$(hostname):8443/v1/models
EOF
}

die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

check_name() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] ||
    die "'$1' is not a valid name: lowercase letters, digits and '-' only."
}

serial() { od -An -tx1 -N16 /dev/urandom | tr -d ' \n'; }

# Sign a CSR with the CA. $1 csr, $2 out, $3 extensions.
sign() {
  openssl x509 -req -in "$1" -CA "$TLS/ca.crt" -CAkey "$CA/ca.key" \
    -set_serial "0x$(serial)" -days "$DAYS" -out "$2" \
    -extfile <(printf '%s\n' "$3") 2>/dev/null
}

# nginx reads certificates and serials only at startup and on reload. Test
# first, so a bad file cannot take the running configuration down with it.
# Returns 1 when there is no running nginx to reload.
reload() {
  command -v podman >/dev/null 2>&1 || {
    printf '%s: podman not found here — reload nginx on the host:\n' "$SELF" >&2
    printf '  podman exec nginx nginx -s reload -c /etc/nginx/ai/nginx.conf\n' >&2
    return 1
  }
  podman container exists nginx 2>/dev/null || return 1
  podman exec nginx nginx -t -q -c /etc/nginx/ai/nginx.conf ||
    die "nginx rejected the certificates; the running configuration is unchanged."
  podman exec nginx nginx -s reload -c /etc/nginx/ai/nginx.conf 2>/dev/null ||
    die "nginx did not take the reload; check: podman logs nginx"
}

# A reload reaches new workers asynchronously. Ask with the certificate until
# nginx answers as expected: 401 means the certificate got through and only
# the key is missing, 403 that the certificate is refused.
confirm() { # client-dir expected-status
  local got=""
  for _ in $(seq 1 50); do
    got=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 \
            --cacert "$TLS/ca.crt" --cert "$1/client.crt" --key "$1/client.key" \
            "$URL/v1/models" || true)
    [ "$got" = "$2" ] && return 0
    sleep 0.1
  done
  die "nginx answers $got for that certificate, not $2."
}

server_cert() {
  local san ip
  san="DNS:$(hostname),DNS:localhost,IP:127.0.0.1"
  # Every address this machine answers on, so a client may use any of them.
  for ip in $(ip -4 -o addr show scope global | awk '{sub(/\/.*/, "", $4); print $4}'); do
    san="$san,IP:$ip"
  done
  openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -keyout "$TLS/server.key" -out "$CA/server.csr" -subj "/CN=$(hostname)" 2>/dev/null
  sign "$CA/server.csr" "$TLS/server.crt" \
"basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=$san"
  rm -f "$CA/server.csr"
  printf 'server certificate for: %s\n' "${san//,/ }"
}

name_of_serial_line() { sed -n "s/^[0-9A-Fa-f]*[[:space:]]*\($1\);\$/\1/p" "$MAP" 2>/dev/null; }

[ "$#" -ge 1 ] || { usage >&2; exit 2; }
command -v openssl >/dev/null 2>&1 || die "'openssl' not found in PATH."
umask 077

case "$1" in
  -h|--help)
    usage ;;

  init)
    mkdir -p "$TLS" "$CA/clients"
    if [ -f "$CA/ca.key" ]; then
      printf 'CA already exists — keeping it, so issued certificates stay valid.\n'
    else
      openssl req -x509 -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
        -keyout "$CA/ca.key" -out "$TLS/ca.crt" -days 3650 \
        -subj "/CN=ai-stack CA ($(hostname))" \
        -addext "basicConstraints=critical,CA:TRUE" \
        -addext "keyUsage=critical,keyCertSign" 2>/dev/null
      printf 'CA created.\n'
    fi
    server_cert
    touch "$MAP"
    printf 'include /etc/nginx/ai/tls-server.conf;\n' > "$TLS/listener.conf"
    chmod 644 "$TLS/ca.crt" "$TLS/server.crt" "$TLS/listener.conf" "$MAP"
    reload || true ;;

  server)
    [ -f "$CA/ca.key" ] || die "no CA yet — run: $SELF init"
    server_cert
    chmod 644 "$TLS/server.crt"
    reload || true ;;

  list)
    sed -n 's/^[0-9A-Fa-f]*[[:space:]]*\([a-z0-9-]*\);$/\1/p' "$MAP" 2>/dev/null || true ;;

  new)
    [ "$#" -eq 2 ] || die "usage: $SELF new <name>"
    check_name "$2"
    [ -f "$CA/ca.key" ] || die "no CA yet — run: $SELF init"
    [ -z "$(name_of_serial_line "$2")" ] || die "'$2' already has a certificate; revoke it first."
    dir="$CA/clients/$2"
    rm -rf "$dir"; mkdir -p "$dir"
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
      -keyout "$dir/client.key" -out "$dir/client.csr" -subj "/CN=$2" 2>/dev/null
    sign "$dir/client.csr" "$dir/client.crt" \
"basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=clientAuth"
    rm -f "$dir/client.csr"
    cp "$TLS/ca.crt" "$dir/ca.crt"
    sn=$(openssl x509 -in "$dir/client.crt" -noout -serial | sed 's/^serial=//')
    printf '%s %s;\n' "$sn" "$2" >> "$MAP"
    chmod 644 "$MAP"
    if reload; then confirm "$dir" 401; fi
    printf '%s\n' "$dir" ;;

  revoke)
    [ "$#" -eq 2 ] || die "usage: $SELF revoke <name>"
    check_name "$2"
    [ -n "$(name_of_serial_line "$2")" ] || die "'$2' has no certificate."
    tmp=$(mktemp "$MAP.XXXXXX")
    grep -v "[[:space:]]$2;\$" "$MAP" > "$tmp" || true
    chmod 644 "$tmp"
    mv "$tmp" "$MAP"
    dir="$CA/clients/$2"
    if [ -f "$dir/client.crt" ] && reload; then confirm "$dir" 403; fi
    rm -rf "$dir" ;;

  *)
    usage >&2; exit 2 ;;
esac
