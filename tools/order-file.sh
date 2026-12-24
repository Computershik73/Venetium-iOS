#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# The order the linker lays the engine's functions out in:
# $VI_ORDER, which tools/gen.sh then links with.
#
# As the object files come, what runs is spread over all of the engine's 110 MB
# of code: a page of YouTube's kept 58 MB of it in an iPad 2's memory, for
# some 27 MB of functions that ever run. In order, they share their pages, and
# the busiest lie together at the start, where the app reads them ahead
# (shell/vi_main.cc), each beside those it calls: an A5's processor knows the
# places of 128 pages at a time, of code and data (tools/callorder.py).
#
# What runs is known from the profile the engine was compiled with
# (tools/pgo-profile.sh) and from devices: engine/venetium_ios/order/
# has the functions seen on top of a stack or calling, in samples of a running
# engine (running.txt.xz), and those that ran at all, in the order they first
# did (ran.txt.xz).
#
# Needs a linked build ($VI_OUT) with the profile; then tools/gen.sh, and
# tools/ninja.sh links it again. (tools/build-all.sh does.)
set -e
source "$(dirname "$0")/env.sh"
[ -n "$VI_ORDER" ] || { echo "for armv7 only" >&2; exit 1; }
dir="$(dirname "$VI_ORDER")"
mkdir -p "$dir"
lists="$VI_ROOT/engine/venetium_ios/order"

echo "=== the symbols"
cd "$VI_SRC/$VI_OUT"
# The link as ninja does it, but for the stripping.
cmd="$(ninja -t commands Venetium | tail -1)"
cmd="${cmd/ -Wcrl,strip,-x,-S/}"
cmd="${cmd/-o \".\/Venetium\"/-o \"$dir/Venetium.unstripped\"}"
echo "$cmd" | grep -q 'Wcrl,strip,-x' && { echo "the strip flag is still there" >&2; exit 1; }
echo "$cmd" | grep -q "$dir/Venetium.unstripped" || { echo "the output is not replaced" >&2; exit 1; }
eval "$cmd"
"$VI_CLANG/bin/llvm-nm" -n --defined-only "$dir/Venetium.unstripped" > "$dir/Venetium.nm"

echo "=== the order"
running=(); [ -f "$lists/running.txt.xz" ] && running=(--samples "$lists/running.txt.xz")
ran=(); [ -f "$lists/ran.txt.xz" ] && ran=(--ran "$lists/ran.txt.xz")
calls=(); [ -d thinlto/Venetium/obj ] && calls=(--objects thinlto/Venetium/obj --llvm "$VI_CLANG/bin")
python3 "$VI_ROOT/tools/order-file.py" "$dir/Venetium.nm" "$VI_PROFILE" \
  "$VI_ORDER.new" "${calls[@]}" "${running[@]}" "${ran[@]}"
mv "$VI_ORDER.new" "$VI_ORDER"
rm -f "$dir/Venetium.unstripped" "$dir/Venetium.nm"
# (ninja knows the file's name only, not when it changes.)
rm -f "$VI_SRC/$VI_OUT/Venetium"
ls -la "$VI_ORDER"
