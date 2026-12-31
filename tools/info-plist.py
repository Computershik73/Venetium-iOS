#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""What differs between the packages of the two engines, armv7's (iOS 5 to 10) and
arm64's (iOS 11 and later): app/Makefile's.

    info-plist.py ARCH Info.plist OUT      the app's description
    info-plist.py --control ARCH FILE      the package's, changed in place
"""

import plistlib
import re
import sys


def main():
    if sys.argv[1] == "--control":
        arch, path = sys.argv[2:4]
        if arch != "arm64":
            return
        with open(path, encoding="utf-8") as f:
            text = f.read()
        text, n = re.subn(r"firmware \(>= 5\.0\), firmware \(<< 11\.0\)",
                          "firmware (>= 11.0)", text)
        text, m = re.subn(r"iOS 5–10", "iOS 11 и новее", text)
        if n != 1 or m != 1:
            sys.exit("app/control is not as it was")
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        return
    arch, source, out = sys.argv[1:4]
    with open(source, "rb") as f:
        info = plistlib.load(f)
    if arch == "arm64":
        info["MinimumOSVersion"] = "11.0"
        info["UIRequiredDeviceCapabilities"] = ["arm64"]
        # (As the engine says it is linked: engine/venetium_ios/BUILD.gn.)
        info["DTSDKName"] = "iphoneos12.4"
        info["DTPlatformVersion"] = "12.4"
        info["DTPlatformName"] = "iphoneos"
        # (White letters: of the style iOS 6 had for them iOS 14 makes black ones.)
        info["UIStatusBarStyle"] = "UIStatusBarStyleLightContent"
    with open(out, "wb") as f:
        plistlib.dump(info, f)


if __name__ == "__main__":
    main()
