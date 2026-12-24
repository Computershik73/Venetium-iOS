#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""pgo-merge.py OUT NAMES ANDROID LINUX [USED]: one PGO profile for the armv7
iOS build (tools/pgo-profile.sh runs it).

Chrome's profile for 32-bit Android was taken from code like ours (pointers,
standard library, inliner's choices of 32-bit ARM), but size_t and uintptr_t
are unsigned int there and unsigned long on Darwin, so half of the names
differ; the Linux one is of our very revision, its uint64_t being unsigned
long. NAMES are our build's functions (llvm-nm's symbols of the objects).
Each of them gets the records Android's profile has under the name with the
types changed, then Linux's where Android's has none; the compiler takes the
record whose control flow hash is the function's, if one is.

What ran on Android and is not among NAMES may have been inlined into all of
its callers in our build (std::vector's and blink::Vector's members, mostly).
Such a function's records are given to every name it can have here, with
unsigned long for some or all of its unsigned ints.

USED are functions that do run on iOS, whatever the profiles say: those they
have as never run (which the compiler makes as small, not as fast, as it can)
are left out, and compiled as without a profile."""
import collections, hashlib, re, struct, subprocess, sys, time
sys.path.insert(0, __file__.rsplit("/", 1)[0])
from profdata import Profile, MAGIC

CUTOFFS = [10000, 100000, 200000, 300000, 400000, 500000, 600000, 700000, 800000,
           900000, 950000, 990000, 999000, 999900, 999990, 999999]
start = time.time()
def say(*a): print("%5.0f s" % (time.time() - start), *a, flush=True)
def md5(b): return struct.unpack("<Q", hashlib.md5(b).digest()[:8])[0]

def demangle(names):
    out = subprocess.run(["c++filt"], input=b"\n".join(names) + b"\n", stdout=subprocess.PIPE).stdout.split(b"\n")
    return out[:len(names)]

VARIANT = re.compile(rb"[CD][0-5]E")
# (c++filt does not know C++20's requires-clauses, which base::span's members have: of the names
# it leaves as they are, the letters of these types are made one, in identifiers too.)
LETTERS32, LETTERS64 = bytes.maketrans(b"jl", b"mi"), bytes.maketrans(b"xy", b"lm")
def canon32(name, plain):
    """As 32-bit names with int for long: Android's and ours alike."""
    if plain == name: return name.translate(LETTERS32)
    s = plain.replace(b"unsigned long long", b"U").replace(b"long long", b"L")
    s = s.replace(b"unsigned long", b"u").replace(b"unsigned int", b"u")
    s = re.sub(rb"\blong\b(?! double)", b"int", s)
    s = re.sub(rb"(\d)ull\b", rb"\1U", s); s = re.sub(rb"(\d)ul\b", rb"\1u", s); s = re.sub(rb"(\d)l\b", rb"\1", s)
    return s + b"|" + b"".join(VARIANT.findall(name))
def canon64(name, plain):
    """As names with long for long long: Linux's and ours alike."""
    if plain == name: return name.translate(LETTERS64)
    s = plain.replace(b"unsigned long long", b"U").replace(b"unsigned long", b"U")
    s = re.sub(rb"\blong long\b", b"L", s); s = re.sub(rb"\blong\b(?! double)", b"L", s)
    s = re.sub(rb"(\d)ull\b", rb"\1U", s); s = re.sub(rb"(\d)ul\b", rb"\1U", s); s = re.sub(rb"(\d)ll\b", rb"\1L", s); s = re.sub(rb"(\d)l\b", rb"\1L", s)
    return s + b"|" + b"".join(VARIANT.findall(name))

def letters(name):
    """Where a mangled name has unsigned int (j), not a letter of an identifier: nearly always."""
    out, i = [], 2
    while i < len(name):
        m = re.compile(rb"[ST][0-9A-Z]{0,3}_|(?<=E)\d+E|L[a-z]n?\d+E|(\d+)").match(name, i)
        if m and name[i:i + 2] == b"Lj": out.append(i + 1)
        if m and m.group(1): i = m.end() + int(m.group(1))
        elif m: i = m.end()
        else:
            if name[i] == 106: out.append(i)
            i += 1
    return out

def split(name):
    path, _, n = name.rpartition(b";")
    return path, n

out_path, names_path, android_path, linux_path = sys.argv[1:5]
used = set(l.strip() for l in open(sys.argv[5], "rb")) if len(sys.argv) > 5 else ()
ours = sorted(set(l.strip() for l in open(names_path, "rb") if l.strip()))
say("%d names of ours" % len(ours))
plain = demangle(ours)
by32, by64 = collections.defaultdict(list), collections.defaultdict(list)
for n, p in zip(ours, plain):
    if n.startswith(b"_Z"):
        by32[canon32(n, p)].append(n); by64[canon64(n, p)].append(n)
known = set(ours)
say("canonical: %d, %d" % (len(by32), len(by64)))

entries = {}    # our PGO name -> {hash: record bytes}
guessed = set() # those of them that are guesses (the summary counts none twice)
renamed = {}    # md5 of a profile's name -> md5 of ours
stats = collections.Counter()
def add(path, canon, table, label, only_missing):
    prof = Profile(path)
    items = list(prof.items())
    say("%s: %d functions" % (label, len(items)))
    names = [split(n)[1] for n, _ in items]
    plains = demangle(names)
    say("demangled")
    lost = []
    for (full, data), n, p in zip(items, names, plains):
        file = split(full)[0]
        targets = []
        if n in known: targets.append(n)
        if n.startswith(b"_Z"):
            for o in table.get(canon(n, p), ()):
                if o != n: targets.append(o)
        if not targets:
            targets.append(n)      # (Inlined everywhere in ours, or not there.)
            stats[label + " not among ours"] += 1
        elif targets[0] == n: stats[label + " same name"] += 1
        else: stats[label + " translated"] += 1
        records = prof.records(data)
        if targets == [n] and n not in known and n.startswith(b"_Z") and not only_missing and any(any(c) for _, c, _ in records):
            lost.append((file, n, p, records))
        for t in targets:
            key = file + b";" + t if file else t
            if key != full and full not in entries: renamed.setdefault(md5(full), md5(key))
            e = entries.setdefault(key, {})
            for fhash, counts, raw in records:
                old = e.get(fhash)
                # (Two functions of theirs under one name of ours: the busier.)
                if old is None or (not only_missing and max(counts, default=0) > old[1]):
                    e[fhash] = (raw, max(counts, default=0), label)
    # (A letter j is unsigned int where the name with an m there reads the same but for the type.)
    spots = [(l, at) for l in lost for at in range(len(l[1])) if l[1][at] == 106]
    tried = [l[1][:at] + b"m" + l[1][at + 1:] for l, at in spots]
    places = {id(l): letters(l[1]) if l[1] == l[2] else [] for l in lost}
    for (l, at), t, q in zip(spots, tried, demangle(tried)):
        if q != t and canon(t, q) == canon(l[1], l[2]): places[id(l)].append(at)
    for l in lost:
        at = places[id(l)]; k = len(at)
        for some in (range(1, 1 << k) if k <= 4 else [(1 << k) - 1]):
            t = bytearray(l[1])
            for i in range(k):
                if some >> i & 1: t[at[i]] = 109
            key = l[0] + b";" + bytes(t) if l[0] else bytes(t)
            if key in entries: continue
            entries[key] = {h: (raw, max(counts, default=0), label) for h, counts, raw in l[3]}
            guessed.add(key); stats[label + " guessed names"] += 1
        if k: stats[label + " under guessed names"] += 1
add(android_path, canon32, by32, "android", False)
add(linux_path, canon64, by64, "linux", True)
for k, v in sorted(stats.items()): say(k, v)
say("%d names, %d records" % (len(entries), sum(len(e) for e in entries.values())))

def fix_values(raw):
    """The indirect calls' targets are hashes of names: ours."""
    fhash, n = struct.unpack_from("<2Q", raw, 0)
    at = 16 + 8 * n
    bitmap = struct.unpack_from("<Q", raw, at)[0]
    at += 8 + ((bitmap + 7) & ~7)
    total, kinds = struct.unpack_from("<2I", raw, at)
    if not kinds: return raw
    b = bytearray(raw)
    at += 8
    for _ in range(kinds):
        kind, sites = struct.unpack_from("<2I", b, at)
        counts = b[at + 8:at + 8 + sites]
        at += (8 + sites + 7) & ~7
        for _ in range(sum(counts)):
            if kind == 0:
                v = struct.unpack_from("<Q", b, at)[0]
                if v in renamed: struct.pack_into("<Q", b, at, renamed[v]); stats["call targets renamed"] += 1
            at += 16
    return bytes(b)

# (The summary counts these too: they are functions, and never ran there.)
left_out = {name for name, e in entries.items()
            if split(name)[1] in used and not any(r[1] for r in e.values())}
if used: say("%d of the %d functions that run on iOS never ran there: left out" % (len(left_out), len(used)))

freq = collections.Counter()
functions = blocks = max_function = max_count = max_internal = total = 0
buckets = 1 << max(1, (len(entries) * 4 // 3)).bit_length()
table = [[] for _ in range(buckets)]
for name, e in entries.items():
    if name not in left_out: table[md5(name) & (buckets - 1)].append(name)
    if name in guessed: continue
    for fhash, (raw, biggest, label) in e.items():
        n = struct.unpack_from("<Q", raw, 8)[0]
        counts = struct.unpack_from("<%dQ" % n, raw, 16)
        functions += 1; blocks += n
        if counts:
            max_function = max(max_function, counts[0]); max_count = max(max_count, biggest)
            max_internal = max(max_internal, max(counts[1:], default=0)); total += sum(counts)
            freq.update(counts)
say("summary")
lines, at, seen, value = [], 0, 0, 0
order = sorted(freq.items(), reverse=True)
i = 0
for cut in CUTOFFS:
    want = total * cut // 1000000
    while at < want and i < len(order):
        value, k = order[i]; at += value * k; seen += k; i += 1
    lines.append((cut, value, seen))
with open(out_path, "wb") as f:
    f.write(b"\0" * 72)
    f.write(struct.pack("<2Q", 6, len(CUTOFFS)))
    f.write(struct.pack("<6Q", functions, blocks, max_function, max_count, max_internal, total))
    for l in lines: f.write(struct.pack("<3Q", *l))
    offsets, pos = [0] * buckets, f.tell()
    chunk = []
    for b, names in enumerate(table):
        if not names: continue
        offsets[b] = pos
        parts = [struct.pack("<H", len(names))]
        for name in names:
            data = b"".join(fix_values(r[0]) for h, r in sorted(entries[name].items()))
            parts.append(struct.pack("<3Q", md5(name), len(name), len(data))); parts.append(name); parts.append(data)
        s = b"".join(parts); pos += len(s); chunk.append(s)
        if len(chunk) > 4096: f.write(b"".join(chunk)); chunk = []
    f.write(b"".join(chunk))
    pad = -pos % 8
    f.write(b"\0" * pad)
    hash_offset = pos + pad
    f.write(struct.pack("<2Q", buckets, len(entries) - len(left_out)))
    f.write(struct.pack("<%dQ" % buckets, *offsets))
    binary_ids = f.tell(); f.write(struct.pack("<Q", 0))
    vtables = f.tell(); f.write(struct.pack("<Q", 0))
    f.seek(0)
    f.write(MAGIC + struct.pack("<8Q", (1 << 56) | 13, 0, 0, hash_offset, 0, binary_ids, 0, vtables))
say("written; call targets renamed %d; hot from %d, in all %d" % (stats["call targets renamed"], [l for l in lines if l[0] == 990000][0][1], total))
