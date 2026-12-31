#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# The profile the engine for 32-bit ARM is optimized with (clang's PGO):
# $VI_PROFILE, which tools/gen.sh then builds with.
#
# There is none for iOS on 32-bit ARM. Google's for Chrome on 32-bit Android
# fits the code (the same processor, pointers of the same size), but half of
# its functions have other names there: size_t is unsigned int on Android and
# unsigned long on Darwin, which C++ writes into every name. So its names are
# translated to ours, and what it lacks comes from the profile of Chrome on
# Linux for our very revision (tools/pgo-merge.py).
#
# Neither was taken where a page streams video, over QUIC or at all, where it
# plays sound or draws with WebGL, or from a server with a real certificate:
# the code of all that counts as never run in them, which is for the compiler
# to make small and slow. Of the directories in USED such functions are left
# out of ours, and compiled as without a profile.
#
# Of a function whose control flow is another here than there (an #ifdef, a
# change of ours) the compiler takes nothing. Counters of our own for those,
# from runs of our code (tools/pgo-runtime.c), are in engine/venetium_ios/pgo
# (tools/pgo-add.py --keep).
#
# Ours are read from the object files of a finished build of any kind
# ($VI_OUT): build once without the profile, run this, tools/gen.sh, and
# build again. (tools/build-all.sh does.)
#
# Fetches the Android profile: 224 MB, from Google's
# storage.googleapis.com/chromium-optimization-profiles, by the name the tree
# has in chrome/build/android-arm32.pgo.txt. The Linux one is in the tarball.
set -e
source "$(dirname "$0")/env.sh"
TOOLS="$VI_ROOT/tools"
USED='^obj/(third_party/(ffmpeg|libvpx|dav1d|libyuv|boringssl|snappy|pffft|leveldatabase)/'\
'|third_party/harfbuzz/harfbuzz/hb-aat|third_party/angle/(libANGLE|angle_common|src/|libGLESv2)'\
'|net/third_party/quiche/quiche/|net/net/(quic|spdy|http2|hpack|websocket|ssl|cert|trust)'\
'|media/(base|filters|formats|audio|renderers|video|ffmpeg|gpu|mojo/services|mojo/clients)/|services/audio/'\
'|gpu/command_buffer/(client|service|common)/'\
'|third_party/blink/renderer/modules/(webaudio|webgl|mediasource|indexeddb|websockets|canvas)/'\
'|third_party/blink/renderer/platform/(media/|platform/(webgl|audio|web_audio|canvas|video|media|hrtf|fft|vector|biquad|push_pull|sinc|iir|reverb|dynamics|delay|stereo)))'
cd "$VI_SRC"
dir="$(dirname "$VI_PROFILE")"
mkdir -p "$dir"

if [ "$VI_ARCH" = arm64 ]; then
  # Google's for Chrome on an ARM Mac is what upstream builds its own iOS port with:
  # our revision, and names as ours are (288 MB). Only what never ran there and
  # does here is left out (tools/pgo-forget.py).
  name="$(cat chrome/build/mac-arm.pgo.txt)"
  if [ ! -s "$dir/$name" ]; then
    curl -fL --retry 3 -o "$dir/$name.part" \
      "https://storage.googleapis.com/chromium-optimization-profiles/pgo_profiles/$name"
    mv "$dir/$name.part" "$dir/$name"
  fi
  (cd "$VI_OUT" && find obj -name '*.o' | grep -E "$USED" | tr '\n' '\0' |
    xargs -0 -n 200 "$VI_CLANG/bin/llvm-nm" --defined-only \
      --format=just-symbols 2> /dev/null) | grep -a '^_' | cut -c2- |
    LC_ALL=C sort -u > "$dir/used-arm64.txt"
  python3 "$TOOLS/pgo-forget.py" "$dir/$name" "$dir/used-arm64.txt" "$VI_PROFILE.new"
  mv "$VI_PROFILE.new" "$VI_PROFILE"
  exit
fi

name="$(cat chrome/build/android-arm32.pgo.txt)"
android="$dir/$name"
if [ ! -s "$android" ]; then
  echo "=== $name"
  curl -fL --retry 3 -o "$android.part" \
    "https://storage.googleapis.com/chromium-optimization-profiles/pgo_profiles/$name"
  mv "$android.part" "$android"
fi
linux="chrome/build/pgo_profiles/$(cat chrome/build/linux.pgo.txt)"
[ -s "$linux" ] || { echo "no $linux in the tree" >&2; exit 1; }

echo "=== the names of our functions"
# (The host's tools are not ours: other toolchains' directories.)
names="$dir/names-$VI_ARCH.txt"
used="$dir/used-$VI_ARCH.txt"
names_of() {  # Object files' paths on its input.
  tr '\n' '\0' | xargs -0 -n 200 -P "$VI_JOBS" sh -c \
    '"$0" --defined-only --format=just-symbols "$@" 2> /dev/null > "$(mktemp "'"$dir"'/names.XXXXXX")"' \
    "$VI_CLANG/bin/llvm-nm"
  # (The profile has them without Mach-O's underscore.)
  cat "$dir"/names.?????? | grep -a '^_' | cut -c2- | LC_ALL=C sort -u
  rm -f "$dir"/names.??????
}
cd "$VI_OUT"
find obj -name '*.o' | names_of > "$names"
find obj -name '*.o' | grep -E "$USED" | names_of > "$used"
cd "$VI_SRC"
wc -l "$names" "$used"

echo "=== merge"
python3 "$TOOLS/pgo-merge.py" "$VI_PROFILE.new" "$names" "$android" "$linux" "$used"
for own in "$VI_ROOT"/engine/venetium_ios/pgo/*.xz; do
  [ -s "$own" ] || continue
  echo "=== $(basename "$own")"
  python3 "$TOOLS/pgo-add.py" "$VI_PROFILE.added" "$VI_PROFILE.new" "$own"
  mv "$VI_PROFILE.added" "$VI_PROFILE.new"
done
mv "$VI_PROFILE.new" "$VI_PROFILE"
ls -la "$VI_PROFILE"
