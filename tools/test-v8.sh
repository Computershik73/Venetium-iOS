#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# Tests the engine's changes to V8 on the build machine: V8's shell for it,
# whose generated code an ARM simulator runs, as V8's snapshot is made with,
# and whose collector's threads are the machine's own. V8's own test suite is
# not in Chromium's source archive; these are tools/v8-tests'.
#
#   tools/test-v8.sh [d8]      (without d8: built first)
#   tools/test-v8.sh device    the machine code for 32-bit iOS itself, built and
#                              run under qemu-arm (tools/machorun)
set -e
source "$(dirname "$0")/env.sh"
d8=("$1")
if [ -z "$1" ]; then
  "$(dirname "$0")/ninja.sh" venetium_ios:vi_v8_simulator
  d8=("$(ls "$VI_SRC/$VI_OUT"/clang_x86_v8_*/d8)")
elif [ "$1" = device ]; then
  "$(dirname "$0")/ninja.sh" d8
  "$VI_ROOT/tools/machorun/run.sh"
  d8=("$VI_ROOT/tools/machorun/run.sh" "$VI_SRC/$VI_OUT/obj/v8/d8"
    "--icu-data-file=$VI_SRC/$VI_OUT/icudtl.dat")
fi
tests="$VI_ROOT/tools/v8-tests"
log="$(mktemp -d)"
trap 'rm -rf "$log"' EXIT
# A line of flags each: how the collector works by itself, and pressed in
# every way V8 has a flag for.
flags=(
  ""
  "--max-semi-space-size=2"
  "--optimize-for-size"
  "--sqrt-allocation-limits --max-semi-space-size=2"
  "--stress-marking=60"
  "--stress-incremental-marking"
  "--stress-compaction"
  "--stress-compaction-random --max-semi-space-size=1"
  "--stress-concurrent-allocation"
  "--stress-per-context-marking-worklist --stress-marking=60"
  "--gc-interval=4000"
  "--single-threaded-gc"
  "--no-concurrent-marking"
  "--concurrent-marking-max-worker-num=1 --stress-marking=60"
  "--flush-baseline-code --stress-flush-code --always-sparkplug"
  "--flush-baseline-code --memory-saver-mode --max-semi-space-size=2"
  "--jitless"
)
# And everything else, with each of the compilers.
features=(
  ""
  "--jitless"
  "--always-sparkplug"
  "--stress-maglev"
  "--no-maglev --interrupt-budget=2000"
  "--single-threaded"
  "--flush-baseline-code --stress-flush-code --always-sparkplug --gc-interval=3000"
  "--flush-baseline-code --memory-saver-mode --bytecode-old-time=3 --gc-interval=3000"
)
# Random regular expressions, which have to give one answer whatever way V8 runs
# them: as it does by itself (interpreted, then compiled), always one or the
# other, and without what makes the bytecode shorter.
regexps=(
  ""
  "--regexp-interpret-all"
  "--no-regexp-tier-up"
  "--regexp-tier-up-ticks=16"
  "--no-regexp-peephole-optimization"
)
failed=0
run() {
  local n="$1" test="$2" f="$3"
  if [ "$test" = regexp-random ]; then
    timeout 600 "${d8[@]}" $f "$tests/$test.js" -- "$((${ROUNDS:-3} * 700))" "${SEED:-1}" > "$log/$n" 2>&1
    tail -1 "$log/$n" > "$log/answer.$n"
    return 0
  fi
  if timeout 600 "${d8[@]}" $f "$tests/$test.js" -- "${ROUNDS:-3}" "$n" > "$log/$n" 2>&1 \
      && [ "$(tail -1 "$log/$n")" = ok ]; then
    echo "ok    $test [$f]"
  else
    echo "FAIL  $test [$f]"; tail -5 "$log/$n"; return 1
  fi
}
runs=()
for f in "${flags[@]}"; do runs+=("gc-graph $f"); done
for f in "${features[@]}"; do runs+=("features $f"); done
for f in "${regexps[@]}"; do runs+=("regexp-random $f"); done
pids=()
for i in "${!runs[@]}"; do
  run "$((i + 1))" "${runs[$i]%% *}" "${runs[$i]#* }" & pids+=($!)
  # (Each has the collector's threads: a few at once.)
  while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-5}" ]; do sleep 0.2; done
done
for p in "${pids[@]}"; do wait "$p" || failed=1; done
if [ "$(sort -u "$log"/answer.* | wc -l)" = 1 ] && grep -q "^regexp-random: .* sum " "$log"/answer.*; then
  echo "ok    $(head -1 "$log/answer.${#runs[@]}")"
else
  echo "FAIL  regexp-random: $(cat "$log"/answer.*)"; failed=1
fi
exit $failed
