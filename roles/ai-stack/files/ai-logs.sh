#!/usr/bin/env bash
# Follow one AI-stack service's logs.
#   Usage: ai-logs <ollama|localai|nginx> [tail-lines]
set -euo pipefail

case "${1:-}" in
  ollama|localai|nginx) ;;
  *) printf 'Usage: %s <ollama|localai|nginx> [tail-lines]\n' "$(basename "$0")" >&2; exit 2 ;;
esac

exec podman logs -f --tail "${2:-50}" "$1"
