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
# without limits, run shellcheck's style checks over its own scripts, and run
# the iwlwifi-akm-patch tests.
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
  if [[ ! -L "${f}" ]] && head -n 1 -- "${f}" 2>/dev/null | grep -qE '^#!.*\bpython3?\b'; then echo "${f}"; fi
done)
"${VENV}/bin/ruff" check "${bare_python[@]}"
"${VENV}/bin/pyright" "${bare_python[@]}"
echo "OK (${#bare_python[@]} scripts)"

# The rendered templates are checked outside the repository, where its
# .shellcheckrc is not found.
export SHELLCHECK_OPTS="--rcfile=${PWD}/.shellcheckrc"
gate_shellcheck

# The style checks of shellcheck hold for this repository's own scripts; the ones
# repo-template manages keep its style.
step "shellcheck style (own scripts and templates)"
style="--enable=require-variable-braces,require-double-brackets,quote-safe-variables,add-default-case"
mapfile -t own_shell < <(git ls-files ':(exclude)*.j2' | while IFS= read -r f; do
  [[ -L "${f}" ]] && continue
  grep -qx '# Managed by repo-template: .*' -- "${f}" && continue
  case "${f}" in
    *.sh) echo "${f}" ;;
    *) head -n 1 -- "${f}" | grep -qE '^#!.*\b(ba|da)?sh\b' && echo "${f}" ;;
  esac
done)
"${VENV}/bin/shellcheck" "${style}" "${own_shell[@]}"
mapfile -t sh_templates < <(git ls-files '*.sh.j2')
SHELLCHECK_OPTS="${SHELLCHECK_OPTS} ${style}" \
  "${VENV}/bin/python" scripts/lib/shellcheck-templates.py "${VENV}/bin/shellcheck" "${sh_templates[@]}"
echo "OK (${#own_shell[@]} scripts, ${#sh_templates[@]} templates)"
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

gate_done
