#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# Where the engine's sources name the imports that are NULL on an older iOS:
# the weak imports newer than iOS 5 that are data or functions. (A class is
# nil there, and may be sent a message; these, read or called, end the
# program: GCControllerDidConnectNotification did on iOS 5 and 6, for a page
# that asked for the gamepads.) Each place has to ask first, or be out of a
# page's reach.
#
#   tools/weak-uses.sh [BINARY]     (default: $VI_SRC/out/armv7/Venetium)
set -e
source "$(dirname "$0")/env.sh"
binary="${1:-$VI_SRC/out/armv7/Venetium}"
list="$(mktemp)"
names="$(mktemp)"
found="$(mktemp)"
trap 'rm -f "$list" "$names" "$found"' EXIT

# "iOS 7.0 _GCControllerDidConnectNotification GameController" a line.
python3 "$VI_ROOT/tools/check-imports.py" --list --sdk "$VI_SDK" "$binary" |
  sed -n '/^weak, newer than/,/^undeclared/p' |
  awk '$1 == "iOS" && $3 !~ /^_OBJC_(META)?CLASS_/ {
         print $2, substr($3, 2), $4 }' > "$list"
cut -d' ' -f2 "$list" > "$names"
[ -s "$names" ] || { echo "no weak imports newer than iOS 5" >&2; exit 1; }

cd "$VI_SRC"
grep -rnwF -f "$names" \
    --include='*.mm' --include='*.m' --include='*.cc' --include='*.cpp' \
    --include='*.c' --include='*.h' \
    base cc components content crypto device gpu ipc media mojo net printing \
    services skia sql storage ui url venetium_ios third_party/blink/renderer \
    third_party/webrtc third_party/angle/src third_party/dawn/src \
    third_party/skia/src third_party/skia/include 2> /dev/null |
  grep -v '_unittest\.\|_test\.\|/test/\|/tests/\|fuzz' > "$found" || true

while read -r ios name lib; do
  echo "iOS $ios  $name  ($lib)"
  grep -w -- "$name" "$found" | cut -c1-200 | sed 's/^/    /' || true
done < "$list"
