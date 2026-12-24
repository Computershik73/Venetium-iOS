#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# gen-boringssl-asm.sh [--check]: BoringSSL's assembly for 32-bit ARM as Mach-O
# has it.
#
# BoringSSL's Perl scripts still make it (their flavour "ios32"), but BoringSSL
# keeps only what they make for Linux, and its target.h took iOS' 32-bit ARM
# for a processor of no assembly at all: AES, SHA and the public-key
# arithmetic were portable C, several times slower (AES-128-GCM on an iPad 2:
# 3.5 MB a second, and 31 with these). The files go where third_party/
# boringssl/BUILD.gn (our patch) has them. tools/build-all.sh runs this once
# the patches are in: the scripts themselves need none.
#
# --check: compares with what is in the tree, and changes nothing.
set -e
source "$(dirname "$0")/env.sh"
src="$VI_SRC/third_party/boringssl/src"
check=
[ "$1" = "--check" ] && check=1
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
cd "$src"

differ=0
gen() {  # DIR SCRIPT NAME
  perl "crypto/$2" ios32 "$out/$3"
  if [ -n "$check" ]; then
    cmp -s "$out/$3" "gen/$1/$3" || { echo "differs: gen/$1/$3"; differ=1; }
  else
    cp "$out/$3" "gen/$1/$3"
  fi
}
gen bcm fipsmodule/aes/asm/aesv8-armx.pl aesv8-armv7-apple.S
gen bcm fipsmodule/aes/asm/bsaes-armv7.pl bsaes-armv7-apple.S
gen bcm fipsmodule/aes/asm/ghash-armv4.pl ghash-armv4-apple.S
gen bcm fipsmodule/aes/asm/ghashv8-armx.pl ghashv8-armv7-apple.S
gen bcm fipsmodule/aes/asm/vpaes-armv7.pl vpaes-armv7-apple.S
gen bcm fipsmodule/bn/asm/armv4-mont.pl armv4-mont-apple.S
gen bcm fipsmodule/sha/asm/sha1-armv4-large.pl sha1-armv4-large-apple.S
gen bcm fipsmodule/sha/asm/sha256-armv4.pl sha256-armv4-apple.S
gen bcm fipsmodule/sha/asm/sha512-armv4.pl sha512-armv4-apple.S
gen crypto chacha/asm/chacha-armv4.pl chacha-armv4-apple.S
[ -n "$check" ] && [ "$differ" = 0 ] && echo "the same as in the tree"
exit "$differ"
