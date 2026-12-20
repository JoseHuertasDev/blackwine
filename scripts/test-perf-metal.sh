#!/bin/zsh
# Run on Apple Silicon against Mullion after applying the BlackWine patch series.
set -euo pipefail
cd "${BW_HOME:-$HOME/.blackwine}/src/mullion"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for test_name in buffer_pool olla s3fifo cpu_copy tile_table render_pass_tile render_pass_descriptor sparse_streaming; do
  flags=()
  case "$test_name" in
    render_pass_descriptor|sparse_streaming)
      flags=(-x objective-c++ -fobjc-arc -framework Foundation -framework Metal) ;;
  esac
  echo "==> $test_name"
  xcrun clang++ -std=c++20 -O1 -UNDEBUG -Isrc/winemetal -Isrc/mullion -Isrc/util -Itests/host/metal \
    "${flags[@]}" "tests/host/$test_name.cpp" -o "$out/$test_name"
  "$out/$test_name"
done
