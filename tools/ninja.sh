#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# Runs ninja in the engine's build directory. Arguments go to ninja:
#   tools/ninja.sh venetium_engine
set -e
source "$(dirname "$0")/env.sh"
cd "$VI_SRC"
# (Blink's bindings generators, of which ninja runs ten at once, each start a
# process of 270 MB for every processor. Three will do. Python 3.13 and later
# read this.)
export PYTHON_CPU_COUNT="${PYTHON_CPU_COUNT:-3}"
# (The lists of files that links read are kept: tools/order-file.sh links the
# engine once more by hand.)
exec ninja -C "$VI_OUT" -j "$VI_JOBS" -d keeprsp "$@"
