#!/usr/bin/env bash
# The checks of a role's C++ program: clang-format, clang-tidy, and the tests
# under the sanitizers. Needs g++ 13 or newer, the libraries the program uses
# and the repository's .venv.
#
#   ./scripts/check-cpp.sh ROLE
#
# The role keeps its source in files/src, with a Makefile whose targets are
# "test", "generated" (the sources made by the build) and "flags" (prints the
# libraries' compiler flags), and its tests in tests/. scripts/check.sh runs this where there is a g++; an agent whose host
# has none runs it in its own sandbox.
set -euo pipefail
if [[ $# -ne 1 ]]; then echo "usage: $0 ROLE" >&2; exit 2; fi
cd "$(dirname "$0")/.."
role=roles/$1
build=$(mktemp -d)
trap 'rm -rf -- "${build}"' EXIT
mapfile -t sources < <(find "${role}" -name '*.cpp')
mapfile -t headers < <(find "${role}" -name '*.hpp')

# The programs themselves, as their Python wrappers in .venv/bin run only
# where .venv was built.
clang_tool() { echo .venv/lib/python3*/site-packages/"$1"; }
"$(clang_tool clang_format/data/bin/clang-format)" --dry-run --Werror "${sources[@]}" "${headers[@]}"
echo "$1 clang-format: OK"

make -s -C "${build}" -f "${PWD}/${role}/files/src/Makefile" generated
read -ra flags < <(make -s -C "${build}" -f "${PWD}/${role}/files/src/Makefile" flags)
make -s -C "${build}" -f "${PWD}/${role}/files/src/Makefile" test 2>"${build}/test.log" &
tests=$!

# g++'s own include directories, wherever this g++ lives.
mapfile -t includes < <(g++ -x c++ -E -v /dev/null 2>&1 >/dev/null |
  sed -n '/search starts here/,/^End/s/^ \(\/.*\)/-isystem\1/p')
tidy=0
printf '%s\0' "${sources[@]}" |
  xargs -0 -I{} -P "$(nproc)" "$(clang_tool clang_tidy/data/bin/clang-tidy)" --quiet \
    --header-filter="${role}/" {} -- -std=c++23 "-I${role}/files/src" "-I${build}" "${flags[@]}" "${includes[@]}" \
    >"${build}/tidy.log" 2>&1 || tidy=$?
if [[ ${tidy} -ne 0 ]]; then
  cat "${build}/tidy.log" >&2
  echo "$1 clang-tidy: FAILED" >&2
else
  echo "$1 clang-tidy: OK"
fi

if ! wait "${tests}"; then
  cat "${build}/test.log" >&2
  exit 1
fi
exit "${tidy}"
