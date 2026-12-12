#!/usr/bin/env bash
# Release gate — the single entry point for every repo check.
#
#   ./scripts/check.sh
#
# CI (.github/workflows/ci.yml) runs exactly this script, so a local pass means
# a CI pass. The shared steps come from scripts/lib/gate.sh (managed by
# repo-template), with this repository's yamllint over the workflows. The
# shell check covers the skills' executables too, as they are what agents run.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=lib/gate.sh
. scripts/lib/gate.sh

gate_toolchain
gate_shellcheck

step "yamllint (workflows)"
"$VENV/bin/yamllint" .github/workflows/
echo "OK"
gate_secret_scan
gate_done
