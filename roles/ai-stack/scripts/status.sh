#!/usr/bin/env bash
# Show the server service + container status.
set -euo pipefail
systemctl --user --no-pager status ollama.service || true
echo
podman ps --filter name=ollama --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
