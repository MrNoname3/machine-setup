#!/usr/bin/env bash
# The checks of ir-remote's C++: clang-format, clang-tidy, and the tests under
# the sanitizers. Needs g++ 13 or newer and the repository's .venv.
#
#   ./roles/ir-remote/tests/check.sh
#
# scripts/check.sh runs it where there is a g++; an agent whose host has none
# runs it in its own sandbox.
set -euo pipefail
cd "$(dirname "$0")/../../.."
role=roles/ir-remote
build=$(mktemp -d)
trap 'rm -rf -- "${build}"' EXIT
mapfile -t sources < <(find "${role}" -name '*.cpp')
mapfile -t headers < <(find "${role}" -name '*.hpp')

# The programs themselves, as their Python wrappers in .venv/bin run only
# where .venv was built.
clang_tool() { echo .venv/lib/python3*/site-packages/"$1"; }
"$(clang_tool clang_format/data/bin/clang-format)" --dry-run --Werror "${sources[@]}" "${headers[@]}"
echo "clang-format: OK"

make -s -C "${build}" -f "${PWD}/${role}/files/src/Makefile" keyNames.inc
make -s -C "${build}" -f "${PWD}/${role}/files/src/Makefile" test 2>"${build}/test.log" &
tests=$!

# g++'s own include directories, wherever this g++ lives.
mapfile -t includes < <(g++ -x c++ -E -v /dev/null 2>&1 >/dev/null |
  sed -n '/search starts here/,/^End/s/^ \(\/.*\)/-isystem\1/p')
tidy=0
printf '%s\0' "${sources[@]}" |
  xargs -0 -I{} -P "$(nproc)" "$(clang_tool clang_tidy/data/bin/clang-tidy)" --quiet \
    --header-filter="${role}/" {} -- -std=c++23 "-I${role}/files/src" "-I${build}" "${includes[@]}" \
    >"${build}/tidy.log" 2>&1 || tidy=$?
if [[ ${tidy} -ne 0 ]]; then
  cat "${build}/tidy.log" >&2
  echo "clang-tidy: FAILED" >&2
else
  echo "clang-tidy: OK"
fi

if ! wait "${tests}"; then
  cat "${build}/test.log" >&2
  exit 1
fi
exit "${tidy}"
