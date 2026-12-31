#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""pgo-forget.py PROFILE NAMES OUT: OUT is PROFILE without what it says of the
functions in NAMES that never ran where it was taken.

The compiler makes a function that never ran as small, not as fast, as it can. A
profile taken where no page plays a video has all of the decoders so (see
tools/pgo-profile.sh); without a word about them they are compiled as usual. The
names are made unfindable where they stand: the file's order is by their hashes.
"""

import shutil
import struct
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from profdata import Profile


def main():
    source, names, out = sys.argv[1:4]
    with open(names, "rb") as f:
        used = set(f.read().split())
    profile = Profile(source)
    m, at, seen = profile.m, profile.payload, 0
    known, spots = 0, []
    while seen < profile.entries:
        count = struct.unpack_from("<H", m, at)[0]
        at += 2
        for _ in range(count):
            _, key, data = struct.unpack_from("<3Q", m, at)
            at += 24
            # (A static function's has its file's name before it.)
            name = m[at:at + key].rsplit(b";", 1)[-1]
            if name in used:
                known += 1
                records = Profile.records(m[at + key:at + key + data])
                if not any(any(counts) for _, counts, _ in records):
                    spots.append(at)
            at += key + data
            seen += 1
    shutil.copyfile(source, out)
    with open(out, "r+b") as f:
        for spot in spots:
            f.seek(spot)
            f.write(b"\x01")
    print("%d functions, %d of them ours to look at, %d of those never ran: "
          "forgotten" % (profile.entries, known, len(spots)))


if __name__ == "__main__":
    main()
