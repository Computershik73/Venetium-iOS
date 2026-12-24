#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# Runs a command line program for 32-bit iOS (V8's shell, d8) on the build
# machine under qemu-arm: the very machine code a device runs, without one.
#
#   tools/machorun/run.sh PROGRAM [ARGUMENTS...]
#   tools/machorun/run.sh                         (the loader only: made)
#
# Needs qemu-arm and arm-linux-gnueabi-gcc (Ubuntu: qemu-user,
# gcc-arm-linux-gnueabi). VI_QEMU_CPU: cortex-a9 (the A5), cortex-a8 (the A4),
# cortex-a15 (an A6 has its instructions). VI_QEMU_FLAGS: more options for
# qemu. MACHORUN_LOG=1: what the program imports that the loader has not.
set -e
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
loader="${VI_WORK:-$HOME/vi}/machorun"
if [ ! "$loader" -nt "$here/machorun.c" ]; then
  mkdir -p "$(dirname "$loader")"
  # (iOS's calling convention is the soft-float one; the loader lies where no
  # program of iOS's does.)
  arm-linux-gnueabi-gcc -static -O2 -marm -march=armv7-a -mfpu=neon \
    -mfloat-abi=softfp -fno-stack-protector -Wno-pointer-to-int-cast \
    -Wno-int-to-pointer-cast -Wl,-Ttext-segment=0x70000000 \
    -o "$loader.new" "$here/machorun.c" -lpthread -lm
  mv "$loader.new" "$loader"
fi
[ $# -gt 0 ] || exit 0
# (A program is mapped where it was linked to be, at 0x4000 and up, which
# Linux gives to nobody: guest addresses are moved up.)
exec qemu-arm -B 0x10000000000 -cpu "${VI_QEMU_CPU:-cortex-a9}" \
  $VI_QEMU_FLAGS "$loader" "$@"
