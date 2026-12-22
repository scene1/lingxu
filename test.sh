#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash Source/build.sh
bash Tests/run.sh
bin="灵序.app/Contents/MacOS/ShiLan"
if [[ ${1:-} == --gui ]]; then
  out=$(mktemp -d)
  echo "Test output $out"
  "$bin" --test --events
  "$bin" --smoke --read-test
  "$bin" --smoke --tool-test "$out"
  "$bin" --smoke --snip-test "$out"
  "$bin" --smoke --own-test
  "$bin" --smoke "$out/menu.png"
  "$bin" --smoke --grid-panel "$out/grid.png"
fi
