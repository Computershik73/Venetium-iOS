#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""pgo-add.py OUT PROFILE RAW... [--map LINKMAP] [--keep FILE]: PROFILE (indexed, pgo-merge.py's)
with the counters of our own runs for the functions it does not fit.

Of a function whose control flow is not the one it had in the profile's build (an #ifdef, a change
of ours) the compiler takes nothing, and compiles it as if it was never measured. RAW are what
tools/pgo-runtime.c wrote in a program whose hot files were compiled with -fprofile-generate. Their
counters go in beside the profile's records, as many times theirs as those of the same function had
more there (or, of a new function, as those of all functions had).

--keep writes what was missing (the counters as they were, and how many times more all functions had
there) as a small text, compressed: such a FILE serves as the only RAW another time
(engine/venetium_ios/pgo, which tools/pgo-profile.sh adds).

The profile's summary stays: it has to be the same in all bitcode that is linked together."""
import bisect, collections, hashlib, lzma, re, statistics, struct, sys, zlib
sys.path.insert(0, __file__.rsplit("/", 1)[0])
from profdata import Profile

args = sys.argv[1:]; linkmap = keep = None
if "--map" in args: i = args.index("--map"); linkmap = args[i + 1]; del args[i:i + 2]
if "--keep" in args: i = args.index("--keep"); keep = args[i + 1]; del args[i:i + 2]
out_path, profile_path, raws = args[0], args[1], args[2:]
def md5(b): return struct.unpack("<Q", hashlib.md5(b).digest()[:8])[0]
U = struct.unpack_from


def uleb(b, at):
    v = shift = 0
    while True:
        c = b[at]; at += 1; v |= (c & 127) << shift; shift += 7
        if c < 128: return v, at


def read_raw(path):
    """{name hash: name}, [(name hash, function hash, counters, {kind: [{value: count}...]})], {address: name hash}"""
    b = open(path, "rb").read()
    magic, version, ids, n, pad0, ncounters, pad1, nbitmap, pad2, names_size, delta, _, _, nvt, vn, last = U("<16Q", b, 0)
    assert magic == 0xff6c70726f665281 and version & 0xffffffff == 10 and last == 2, (hex(magic), hex(version), last)    # (32-bit)
    data_at = 128 + ids; counters_at = data_at + n * 48 + pad0; names_at = counters_at + ncounters * 8 + pad1 + nbitmap + pad2
    names, at, end = {}, names_at, names_at + names_size
    while at < end:
        if b[at] == 0: at += 1; continue
        full, at = uleb(b, at); packed, at = uleb(b, at)
        s = zlib.decompress(b[at:at + packed]) if packed else b[at:at + full]; at += packed or full
        for x in s.split(b"\1"): names[md5(x)] = x
    at = names_at + names_size; at += -at % 8
    at += nvt * 16 + vn; at += -at % 8
    recs, address = [], {}
    for i in range(n):
        ref, fhash, cptr, bptr, fn, values, nc, s0, s1, s2, nb = U("<2Q5I3H2xI", b, data_at + 48 * i)
        off = (cptr - (delta - i * 48)) & 0xffffffff; assert off + nc * 8 <= ncounters * 8, (i, off, nc)
        if fn: address[fn] = ref
        kinds = {}
        if s0 or s1 or s2:
            total, nk = U("<2I", b, at); p = at + 8
            for _ in range(nk):
                kind, sites = U("<2I", b, p); per = b[p + 8:p + 8 + sites]; p += (8 + sites + 7) & ~7; l = []
                for k in per: l.append({U("<Q", b, p + 16 * j)[0]: U("<Q", b, p + 16 * j + 8)[0] for j in range(k)}); p += 16 * k
                kinds[kind] = l
            assert p == at + total, (p, at, total); at = p
        recs.append((ref, fhash, U("<%dQ" % nc, b, counters_at + off), kinds))
    return names, recs, address


def read_kept(path):
    """The same as read_raw() of what --keep wrote, and the header's ratio."""
    lines = lzma.open(path).read().splitlines(); names, recs = {}, []
    for l in lines[1:]:
        fhash, counts, k0, k1, name = l.split(b" ", 4); ref = md5(name); names[ref] = name; kinds = {}
        for kind, k in ((0, k0), (1, k1)):
            if k != b"-": kinds[kind] = [{int(x.split(b"=")[0], 16): int(x.split(b"=")[1]) for x in site.split(b",") if x} for site in k.split(b";")]
        recs.append((ref, int(fhash, 16), tuple(int(c) for c in counts.split(b",")), kinds))
    return names, recs, float(lines[0].split()[-1])


names, mine, ratio = {}, {}, None
symbols = {}
if linkmap:
    on = False
    for l in open(linkmap, "rb"):
        if l.startswith(b"# "): on = l.startswith(b"# Symbols") or on and not l.startswith(b"# Dead"); continue
        if on and l.startswith(b"0x"):
            a, s, r = l.split(b"\t", 2); s = re.sub(rb"\.llvm\.\d+$", b"", r[r.index(b"]") + 2:].strip())
            symbols[int(a, 16)] = md5(s[1:] if s.startswith(b"_") else s)
for path in raws:
    if open(path, "rb").read(6) == b"\xfd7zXZ\0":
        assert len(raws) == 1; names, recs, ratio = read_kept(path); mine = {r[:2]: r[2:] for r in recs}; break
    nm, recs, address = read_raw(path); names.update(nm)
    for ref, fhash, counts, kinds in recs:
        if not any(counts): continue
        if 0 in kinds:    # (Calls through pointers: addresses to hashes of names.)
            for site in kinds[0]:
                for v in list(site):
                    c = site.pop(v); h = address.get(v) or symbols.get(v & ~1)
                    if h: site[h] = site.get(h, 0) + c
        old = mine.get((ref, fhash))
        if old:
            counts = tuple(a + b for a, b in zip(old[0], counts))
            for kind, l in old[1].items():
                for a, b in zip(kinds.get(kind, []), l):
                    for v, c in b.items(): a[v] = a.get(v, 0) + c
        mine[ref, fhash] = (counts, kinds)
print("ours: %d functions ran, of %d names" % (len(mine), len(names)))

p = Profile(profile_path); m = p.m; mask = p.buckets - 1
def bucket(b):
    at = U("<Q", m, p.hash_offset + 16 + 8 * b)[0]
    if not at: return []
    n = U("<H", m, at)[0]; at += 2; l = []
    for _ in range(n):
        h, k, d = U("<3Q", m, at); at += 24; l.append((m[at:at + k], m[at + k:at + k + d])); at += k + d
    return l
wanted = collections.defaultdict(list)
for (ref, fhash), v in mine.items():
    if ref in names: wanted[ref & mask].append((names[ref], fhash, v))
ratios, todo = [], []
for b, l in wanted.items():
    have = dict(bucket(b))
    for name, fhash, (counts, kinds) in l:
        recs = Profile.records(have[name]) if name in have else []
        same = next((r for r in recs if r[0] == fhash), None); there = max((max(r[1], default=0) for r in recs), default=0)
        if same and max(same[1], default=0): ratios.append((max(same[1]) / max(counts), max(counts)))
        else: todo.append((name, fhash, counts, kinds, there, "never ran there" if same else "another control flow" if recs else "not there"))
ratios.sort(); half = sum(w for r, w in ratios) / 2; acc = 0
for r, w in ratios:
    acc += w
    if acc >= half: break
middle = ratio or statistics.median(x for x, _ in ratios)
if not ratio: print("of %d functions that both have: theirs %.3g times ours in the middle, %.3g by weight" % (len(ratios), middle, r))
if keep:
    def sites(l): return b";".join(b",".join(b"%x=%d" % x for x in sorted(s.items(), key=lambda x: (-x[1], x[0]))[:24]) for s in l) if any(l or ()) else b"-"
    text = [b"function hash, counters, targets of calls, sizes of copies, name; the profile's are times ours: %r" % middle]
    text += [b"%x %s %s %s %s" % (fhash, b",".join(b"%d" % c for c in counts), sites(kinds.get(0)), sites(kinds.get(1)), name)
             for name, fhash, counts, kinds, there, reason in sorted(todo, key=lambda t: t[:2])]
    with lzma.open(keep, "wb", preset=9 | lzma.PRESET_EXTREME) as f: f.write(b"\n".join(text) + b"\n")
new = collections.defaultdict(dict); why = collections.Counter(); far = 0
for name, fhash, counts, kinds, there, reason in todo:
    k = there / max(counts) if there else middle
    if not middle / 1000 < k < middle * 1000: far += 1; k = min(max(k, middle / 1000), middle * 1000)
    scaled = [max(1, round(c * k)) if c else 0 for c in counts]
    v = b""; nk = 0
    for kind in (0, 1):    # (Not: tables of virtual functions.)
        if kind not in kinds or not any(kinds[kind]): continue
        nk += 1; tops = [sorted(s.items(), key=lambda x: -x[1])[:24] for s in kinds[kind]]
        head = struct.pack("<2I", kind, len(tops)) + bytes(map(len, tops)); head += b"\0" * (-len(head) % 8)
        v += head + b"".join(struct.pack("<2Q", a, max(1, round(c * k))) for s in tops for a, c in s)
    new[name][fhash] = struct.pack("<2Q", fhash, len(scaled)) + struct.pack("<%dQ" % len(scaled), *scaled) + struct.pack("<Q", 0) + struct.pack("<2I", 8 + len(v), nk) + v
    why[reason] += 1
print("added:", dict(why), "(far off: %d)" % far)

# The file again, with the blocks of the buckets that change made anew.
changed = collections.defaultdict(dict)
for name, recs in new.items(): changed[md5(name) & mask][name] = recs
offsets = U("<%dQ" % p.buckets, m, p.hash_offset + 16); entries = p.entries


def block(b):
    """A bucket's bytes with our records, and the length it had."""
    global entries
    old = bucket(b); out = []; size = 2 + sum(24 + len(n) + len(d) for n, d in old) if old else 0; left = dict(changed[b])
    for name, data in old:
        if name in left:
            recs = {h: raw for h, c, raw in Profile.records(data)}; recs.update(left.pop(name))
            data = b"".join(raw for h, raw in sorted(recs.items()))
        out.append((name, data))
    for name, recs in left.items(): entries += 1; out.append((name, b"".join(raw for h, raw in sorted(recs.items()))))
    return struct.pack("<H", len(out)) + b"".join(struct.pack("<3Q", md5(n), len(n), len(d)) + n + d for n, d in out), size


last = max(range(p.buckets), key=offsets.__getitem__); end = offsets[last] + 2 + sum(24 + len(n) + len(d) for n, d in bucket(last))
with open(out_path, "wb") as f:
    f.write(m[:p.payload]); copied, moved, starts, shifts, placed = p.payload, 0, [0], [0], {}
    for b in sorted((b for b in changed if offsets[b]), key=offsets.__getitem__):
        o = offsets[b]; f.write(m[copied:o]); s, size = block(b); f.write(s); copied = o + size; moved += len(s) - size
        starts.append(o + 1); shifts.append(moved)
    f.write(m[copied:end])
    for b in changed:
        if not offsets[b]: placed[b] = f.tell(); f.write(block(b)[0])
    f.write(b"\0" * (-f.tell() % 8)); at = f.tell()
    f.write(struct.pack("<2Q", p.buckets, entries))
    f.write(struct.pack("<%dQ" % p.buckets, *(o + shifts[bisect.bisect_right(starts, o) - 1] if o else placed.get(b, 0) for b, o in enumerate(offsets))))
    ids = f.tell(); f.write(b"\0" * 16)
    f.seek(32); f.write(struct.pack("<5Q", at, 0, ids, 0, ids + 8))
q = Profile(out_path); assert q.entries == entries and q.summary == p.summary
for (ref, fhash), (counts, kinds) in list(mine.items())[:3000]:    # (Each to be found again as the compiler looks for it.)
    if ref not in names: continue
    n = names[ref]; o = U("<Q", q.m, q.hash_offset + 16 + 8 * (ref & mask))[0]; k = U("<H", q.m, o)[0]; o += 2; found = None
    for _ in range(k):
        h, kl, dl = U("<3Q", q.m, o); o += 24
        if q.m[o:o + kl] == n: found = q.m[o + kl:o + kl + dl]
        o += kl + dl
    assert found and any(r[0] == fhash and any(r[1]) for r in Profile.records(found)), n
print("written: %d names, %.1f MB" % (entries, q.m.size() / 1e6))
