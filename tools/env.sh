# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# Build environment shared by the tools/*.sh scripts. Source it, do not run it.
# Everything runs inside WSL 2 (Ubuntu); the repository itself may sit on the
# Windows disk (/mnt/c/...), but the Chromium tree, its output and theos'
# staging live on WSL's own ext4 disk: building on /mnt/c is many times
# slower, and WSL gives every file there mode 777, which dpkg-deb refuses.
#
# Every location has a default and can be overridden by setting the variable
# before the script runs:
#
#   VI_WORK            work area on the Linux disk                 (~/vi)
#   VI_SRC             the Chromium tree                           ($VI_WORK/src)
#   VI_ARCH            armv7 or arm64                              (armv7)
#   VI_OUT             output directory, relative to VI_SRC        (out/$VI_ARCH)
#   THEOS              theos, with its Linux iPhone toolchain      (~/theos)
#   VI_SDK             the SDK the engine is compiled against      ($VI_WORK/sdks/iOS-SDKs/iPhoneOS26.2.sdk,
#                                                                  fetched by tools/setup-tree.sh)
#   VI_LINK_SDK        the SDK the engine is linked against        ($VI_WORK/sdks/link-ios5.sdk: theos'
#                                                                  iPhoneOS16.5.sdk and the frameworks only
#                                                                  26.2 has, made by tools/setup-tree.sh)
#   VI_LD64            Apple's ld64 (cctools-port, theos)          ($THEOS/toolchain/linux/iphone/bin/ld)
#   VI_PROFILE         the profile the engine is optimized with    ($VI_WORK/pgo/ios-armv7.profdata for armv7,
#                                                                  made by tools/pgo-profile.sh)
#   VI_ORDER           the order its functions are linked in       ($VI_WORK/order/ios-armv7.txt for armv7,
#                                                                  made by tools/order-file.sh)
#   VI_JOBS            parallel jobs                               (CPUs)
#
# Why two SDKs: Chromium 150's Apple code is written against the iOS 26
# SDK's headers; 16.5's stubs are Apple's own, whose $ld$ directives put a
# symbol where iOS 5 has it (see docs/PORTING-IOS.md, "Two SDKs").

VI_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export VI_ROOT
export VI_WORK="${VI_WORK:-$HOME/vi}"
export VI_SRC="${VI_SRC:-$VI_WORK/src}"
export VI_ARCH="${VI_ARCH:-armv7}"
export VI_OUT="${VI_OUT:-out/$VI_ARCH}"
export THEOS="${THEOS:-$HOME/theos}"
export VI_SDK="${VI_SDK:-$VI_WORK/sdks/iOS-SDKs/iPhoneOS26.2.sdk}"
export VI_LINK_SDK="${VI_LINK_SDK:-$VI_WORK/sdks/link-ios5.sdk}"
export VI_LD64="${VI_LD64:-$THEOS/toolchain/linux/iphone/bin/ld}"
export VI_DOWNLOADS="${VI_DOWNLOADS:-$VI_WORK/dl}"
export VI_CHROMIUM_VERSION="${VI_CHROMIUM_VERSION:-150.0.7871.222}"

if [ -z "$VI_JOBS" ]; then
  VI_JOBS="$(nproc 2> /dev/null || echo 4)"
fi
export VI_JOBS

case "$VI_ARCH" in
  armv7)
    VI_CPU=arm
    VI_PROFILE="${VI_PROFILE:-$VI_WORK/pgo/ios-armv7.profdata}"
    VI_ORDER="${VI_ORDER:-$VI_WORK/order/ios-armv7.txt}"
    ;;
  arm64)
    VI_CPU=arm64
    VI_PROFILE="${VI_PROFILE:-$VI_WORK/pgo/ios-arm64.profdata}"
    ;;
  *) echo "VI_ARCH must be armv7 or arm64, not $VI_ARCH" >&2; return 1 2> /dev/null || exit 1 ;;
esac
export VI_CPU VI_PROFILE VI_ORDER

# The tree's own tools: Chromium's clang (tools/setup-tree.sh), gn and node.
export VI_CLANG="$VI_SRC/third_party/llvm-build/Release+Asserts"
export VI_GN="$VI_SRC/buildtools/linux64/gn"
export PYTHONDONTWRITEBYTECODE=1
