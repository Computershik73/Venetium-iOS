#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""Reads LLVM's indexed instrumentation profile (.profdata) without
LLVM's own tool, which Chromium's clang package has not.

  profdata.py info FILE
  profdata.py dump FILE OUT     a line a function: hash, counters, max, entry, name

The file: a header, summaries, then an on-disk hash table: buckets of (count
u16, then hash u64, key length u64, data length u64, name, records), and the
table of the buckets' offsets. A record: function hash u64, counters u64 and
as many u64, bitmap length u64 and bytes, value profile data."""
import hashlib, mmap, struct, sys

MAGIC = b"\xfflprofi\x81"


class Profile:
    def __init__(self, path):
        self.file = open(path, "rb")
        self.m = mmap.mmap(self.file.fileno(), 0, access=mmap.ACCESS_READ)
        assert self.m[:8] == MAGIC
        w = struct.unpack_from("<9Q", self.m, 0)
        self.version, self.hash_offset = w[1] & 0xffffffff, w[4]
        self.memprof, self.binary_ids, self.traces, self.vtables = w[5:9]
        self.fields, self.cutoffs = struct.unpack_from("<2Q", self.m, 72)
        self.summary_at = 72
        self.payload = 72 + 16 + self.fields * 8 + self.cutoffs * 24
        self.summary = struct.unpack_from("<%dQ" % self.fields, self.m, 88)
        self.buckets, self.entries = struct.unpack_from("<2Q", self.m, self.hash_offset)

    def items(self):
        """(name, data) of every function; data is its records' bytes."""
        m, at, seen = self.m, self.payload, 0
        unpack = struct.unpack_from
        while seen < self.entries:
            n = unpack("<H", m, at)[0]
            at += 2
            for _ in range(n):
                h, klen, dlen = unpack("<3Q", m, at)
                at += 24
                yield m[at:at + klen], m[at + klen:at + klen + dlen]
                at += klen + dlen
                seen += 1

    @staticmethod
    def records(data):
        """(hash, counters, rest) of each record of a function."""
        at, out = 0, []
        while at < len(data):
            start = at
            fhash, n = struct.unpack_from("<2Q", data, at)
            at += 16
            counts = struct.unpack_from("<%dQ" % n, data, at)
            at += 8 * n
            bitmap = struct.unpack_from("<Q", data, at)[0]
            at += 8 + ((bitmap + 7) & ~7)
            total, kinds = struct.unpack_from("<2I", data, at)
            at += total
            out.append((fhash, counts, data[start:at]))
        assert at == len(data), (at, len(data))
        return out


if __name__ == "__main__":
    p = Profile(sys.argv[2])
    print("version %d: %d functions in %d buckets; summary: functions %d, blocks %d, max function count %d, max count %d, total %d" %
          ((p.version, p.entries, p.buckets) + p.summary[:3] + p.summary[3:4] + p.summary[5:6]))
    if sys.argv[1] == "dump":
        with open(sys.argv[3], "wb") as out:
            for name, data in p.items():
                for fhash, counts, raw in p.records(data):
                    out.write(b"%016x %d %d %d %s\n" % (fhash, len(counts), max(counts) if counts else 0, counts[0] if counts else 0, name))
