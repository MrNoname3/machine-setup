#!/usr/bin/env bash
# Release gate — the single entry point for every repo check.
#
#   ./scripts/check.sh
#
# CI (.github/workflows/ci.yml) runs exactly this script, so a local pass means
# a CI pass. The steps come from scripts/lib/gate.sh (managed by
# repo-template): the toolchain, the ansible syntax check and ansible-lint
# ('production' profile, see .ansible-lint), ruff and pyright (strict, see
# pyproject.toml), shellcheck over every tracked shell script and the rendered
# shell templates, and the secret scan. The repository is public, so the scan
# also fails on machine identifiers; the values that only look like one are
# in .secret-allow, and private patterns (own domains, real MACs, ...) in the
# untracked .secret-patterns.local. This repository's own steps lint the
# Python scripts that have no .py, render the CI runner's config with and
# without limits, run the iwlwifi-akm-patch and ai-re tests, and check
# the roles' C++ where there is a g++.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=lib/gate.sh
. scripts/lib/gate.sh

gate_toolchain
gate_ansible
gate_python

# ruff and pyright find Python by its .py; the scripts an image's overlay tree
# keeps under a bare name are found by their shebang instead.
step "ruff and pyright (Python without .py)"
mapfile -t bare_python < <(git ls-files ':(exclude)*.py' ':(exclude)*.j2' | while IFS= read -r f; do
  if [[ ! -L "${f}" ]] && grep -qE '^#!.*\bpython3?\b' < <(head -n 1 -- "${f}" 2>/dev/null); then echo "${f}"; fi
done)
"${VENV}/bin/ruff" check "${bare_python[@]}"
"${VENV}/bin/pyright" "${bare_python[@]}"
echo "OK (${#bare_python[@]} scripts)"

gate_shellcheck
gate_secret_scan

# The runner's limits may render to nothing; the config has to stay YAML either way.
step "ci-runner config renders to YAML"
"${VENV}/bin/python" -I - roles/ci-runner/templates/config.yaml.j2 <<'PY'
import sys
import jinja2
import yaml
src = open(sys.argv[1]).read()
for memory, cpus in (("4g", "3"), ("", "")):
    out = jinja2.Template(src).render(
        ci_runner_capacity=2, ci_runner_job_image="ghcr.io/owner/act-ubuntu:26.04",
        ci_runner_job_memory=memory, ci_runner_job_cpus=cpus)
    print("options:", repr(yaml.safe_load(out)["container"]["options"]))
PY
echo "OK"

step "iwlwifi-akm-patch tests"
python3 -I -m unittest discover -s tools/iwlwifi-akm-patch -p 'test_*.py'
echo "OK"

step "ai-re tests"
python3 -I -m unittest discover -s roles/ai-stack/tests -p 'test_*.py'
echo "OK"

# A host without a compiler and the libraries leaves this to CI, which installs
# them.
step "C++ checks"
cpp_roles=(ir-remote ambient-light)
cpp_ready() { command -v g++ >/dev/null && pkg-config --exists libdrm egl glesv2 2>/dev/null; }
if ! cpp_ready && [[ -n "${CI:-}" ]]; then
  sudo apt-get update -qq && sudo apt-get install -y -qq --no-install-recommends \
    g++ make pkg-config libdrm-dev libegl-dev libgles-dev >/dev/null
fi
if cpp_ready; then
  for role in "${cpp_roles[@]}"; do scripts/check-cpp.sh "${role}"; done
else
  echo "SKIPPED: no g++ or libraries here; run scripts/check-cpp.sh ROLE where they are (${cpp_roles[*]})"
fi

gate_done
