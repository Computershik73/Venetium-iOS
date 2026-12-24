#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# From nothing to the engine for one architecture (VI_ARCH, armv7 by default):
#   fetch-source -> setup-tree -> clang builtins -> apply-patches -> gn gen ->
#   ninja -> the ad blocker's lists
# Each step can be run on its own; each skips what is already done.
set -e
TOOLS="$(cd "$(dirname "$0")" && pwd)"
source "$TOOLS/env.sh"

echo "=== fetch the sources"
bash "$TOOLS/fetch-source.sh"

echo "=== what gclient's hooks would have fetched"
bash "$TOOLS/setup-tree.sh"

echo "=== libclang_rt.ios.a"
[ -f "$VI_CLANG/lib/clang/23/lib/darwin/libclang_rt.ios.a" ] ||
  bash "$TOOLS/build-clang-builtins.sh"

echo "=== apply the patch series"
bash "$TOOLS/apply-patches.sh"

if [ "$VI_ARCH" = armv7 ]; then
  echo "=== BoringSSL's assembly for 32-bit ARM"
  bash "$TOOLS/gen-boringssl-asm.sh"
fi

echo "=== gn gen"
bash "$TOOLS/gen.sh"

echo "=== build"
bash "$TOOLS/ninja.sh" venetium_ios

# What makes the engine fast on such a device comes from a finished build of
# it: the profile it is compiled with again, then the order of its functions.
# (To do without, for trying a change: out of the way with $VI_PROFILE and
# $VI_ORDER.)
if [ "$VI_ARCH" = armv7 ]; then
  if [ ! -s "$VI_PROFILE" ]; then
    echo "=== the profile, and build again"
    bash "$TOOLS/ninja.sh" Venetium
    bash "$TOOLS/pgo-profile.sh"
    bash "$TOOLS/gen.sh"
  fi
  bash "$TOOLS/ninja.sh" Venetium
  if [ ! -s "$VI_ORDER" ]; then
    echo "=== the order of the functions, and link again"
    bash "$TOOLS/order-file.sh"
    bash "$TOOLS/gen.sh"
    bash "$TOOLS/ninja.sh" Venetium
  fi
fi

echo "=== the ad blocker's lists"
[ -f "$VI_SRC/$VI_OUT/venetium_filters/filters.indexed" ] ||
  bash "$TOOLS/build-filters.sh"
