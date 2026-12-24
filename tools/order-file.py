#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""order-file.py NM PROFILE OUT [--objects DIR --llvm BIN] [--samples FILE...]
[--ran FILE...] [--hot N] [--ahead MB]: the order the linker should lay the
functions out in, so the code that runs shares pages.

NM is the unstripped binary's symbols (nm -n), PROFILE the PGO profile the
objects were compiled with, the samples lists of functions seen running on a
device (one a line), RAN functions known to run there at all, in the order they
first did (vi_cov). First what is hot, then what ran, then what the profile has
running, then what it does not know, each in the order it has in the binary,
which keeps an object's functions together, and after them the cold parts split
off their functions; what never runs is left to the linker, after them. With the
machine code's objects (in DIR; BIN has lld), the functions of the first two lie by
their calls, the caller beside the callee."""
import argparse, collections, lzma, re, sys, time
sys.path.insert(0, __file__.rsplit("/", 1)[0])
import callorder
from profdata import Profile

a = argparse.ArgumentParser()
a.add_argument("nm"); a.add_argument("profile"); a.add_argument("out")
a.add_argument("--samples", nargs="*", default=[])
a.add_argument("--ran", nargs="*", default=[])
a.add_argument("--hot", type=int, default=14776)
a.add_argument("--objects"); a.add_argument("--llvm")
a.add_argument("--ahead", type=float, default=12)
o = a.parse_args()
# (vi_main.cc reads the code before it ahead: the first --ahead MB, or less if no
# more is hot.)
LAST_HOT = b"_vi_hot_code_end"
t0 = time.time()
def lines(path):
    """Of a text file, packed or not."""
    with (lzma.open if path.endswith(".xz") else open)(path, "rb") as f:
        for line in f: yield line.strip()
def say(*x): print("%5.0f s" % (time.time() - t0), *x, flush=True)

counts = {}
p = Profile(o.profile)
for name, data in p.items():
    n = name.rpartition(b";")[2]
    c = 0
    for h, cs, raw in p.records(data):
        if cs: c = max(c, max(cs))
    # (A pseudo count: -1 and -2 say hot or warm.)
    if c >= 2**63: c = o.hot
    if c > counts.get(n, -1): counts[n] = c
say("%d functions in the profile, %d of them run" % (len(counts), sum(1 for c in counts.values() if c)))

syms = []
for line in open(o.nm, "rb"):
    f = line.split(None, 2)
    if len(f) == 3 and f[1] in (b"t", b"T"):
        syms.append((int(f[0], 16), f[2].rstrip()))
syms.sort()
say("%d symbols" % len(syms))
# A file's own function that ThinLTO let another file call has a new name for
# that (foo.llvm.123, by the file's contents): the lists know it as foo.
PROMOTED = re.compile(rb"\.llvm\.\d+")
def plain(name): return PROMOTED.sub(b"", name) if b".llvm." in name else name
sampled = set()
for s in o.samples:
    sampled.update(map(plain, lines(s)))
ran = collections.OrderedDict()
for s in o.ran:
    for name in lines(s): ran.setdefault(plain(name))
# The parts the compiler split off functions as cold (foo.cold.1; -hot-cold-split
# in build/config/compiler/pgo) go after the tiers of the functions they are of,
# near enough for a direct call.
COLD = re.compile(rb"\.cold\.\d+$")
TIERS = ("sampled", "hot", "hot, cold parts", "ran", "run", "run, cold parts",
         "no profile", "no profile, cold parts")
PARTS = {"sampled": "hot, cold parts", "hot": "hot, cold parts",
         "ran": "run, cold parts", "run": "run, cold parts",
         "no profile": "no profile, cold parts", "never run": "never run"}
def tier(name):
    n = name[1:] if name.startswith(b"_") else name
    c = counts.get(n)
    return ("sampled" if name in sampled else
            "hot" if c is not None and c >= o.hot else
            "ran" if name in ran else
            "no profile" if c is None else "run" if c else "never run")
seen, tiers = set(), collections.OrderedDict((k, []) for k in TIERS)
sizes, builtins = {}, 0
size = collections.Counter(); number = collections.Counter()
for (addr, name), (end, _) in zip(syms, syms[1:]):
    s = end - addr
    if s > 1 << 22: continue
    if name.startswith(b"_Builtins_"): builtins += s
    if b".island" in name:
        size["islands"] += s; number["islands"] += 1; continue
    known = plain(name)
    whole = COLD.sub(b"", known)
    k = tier(known) if whole == known or known in sampled or known in ran else PARTS[tier(whole)]
    size[k] += s; number[k] += 1
    if k in tiers and name not in seen:
        seen.add(name); tiers[k].append(name); sizes[name] = s
first = {name: i for i, name in enumerate(ran)}
tiers["ran"].sort(key=lambda name: first[plain(name)])
for k in TIERS + ("never run", "islands"):
    say("%-22s %7d functions, %7.2f MB" % (k, number[k], size[k] / 1e6))
if o.objects:
    calls = callorder.read_calls(o.objects)
    say("%d calls" % len(calls))
    for k in ("sampled", "hot"):
        tiers[k] = callorder.order([n for n in tiers[k] if n != LAST_HOT], sizes, calls, o.llvm)
with open(o.out, "wb") as f:
    size, marked = 0, False
    for k, names in tiers.items():
        if k == "hot, cold parts" and not marked:
            f.write(LAST_HOT + b"\n"); marked = True
        f.write(b"# " + k.encode() + b"\n")
        for n in names:
            if n == LAST_HOT: continue
            f.write(n + b"\n")
            # (V8's builtins are one piece, which comes with the first of them.)
            if n.startswith(b"_Builtins_"): size += builtins; builtins = 0
            else: size += sizes[n]
            if not marked and size >= o.ahead * 1e6:
                f.write(LAST_HOT + b"\n"); marked = True
say("written; the first %.1f MB are read ahead" % min(o.ahead, size / 1e6))
