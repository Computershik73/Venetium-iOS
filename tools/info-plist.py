#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""What differs between the packages of the two engines, armv7's (iOS 5 to 10) and
arm64's (iOS 11 and later): app/Makefile's.

    info-plist.py ARCH Info.plist OUT      the app's description
    info-plist.py --control ARCH FILE      the package's, changed in place

ARCH may be arm64-trollstore: arm64's for TrollStore, a .tipa for iOS 14 and
later. It has a name of its own, so that iOS never takes it and a jailbreak's
package for one app.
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
        text, m = re.subn(r"iOS 5–10", "iOS 11 и новее (64 бита)", text)
        # A package of its own: a source has one architecture, iphoneos-arm, for
        # the two, and of one name would offer each device the newer of them, not
        # its own. They are one app to iOS, so not both at a time.
        text, k = re.subn(r"(?m)^Package: (\S+)$",
                          r"Package: \1.ios11\nConflicts: \1\nReplaces: \1",
                          text)
        # (Where the system's partition lets no program become root, as iOS 14's,
        # it only says that there is a newer one, and fetches it.)
        text = text.replace("обновляется сам", "сообщает о новых версиях")
        text, l = re.subn(r"(?m)^Name: Venetium$", "Name: Venetium (iOS 11+)",
                          text)
        if (n, m, k, l) != (1, 1, 1, 1):
            sys.exit("app/control is not as it was")
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        return
    arch, source, out = sys.argv[1:4]
    trollstore = arch == "arm64-trollstore"
    if trollstore:
        arch = "arm64"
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
    if trollstore:
        info["MinimumOSVersion"] = "14.0"
        info["CFBundleIdentifier"] += ".trollstore"
        info["CFBundleURLTypes"][0]["CFBundleURLName"] += ".trollstore"
    with open(out, "wb") as f:
        plistlib.dump(info, f)


if __name__ == "__main__":
    main()
