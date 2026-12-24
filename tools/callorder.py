# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""The calls between a build's functions, and the order they should lie in for
them (for tools/order-file.py).

clang writes how often each function calls which other, by the profile, into the
objects it makes (__LLVM,__cg_profile), for lld to put callers and callees side by
side. Ours are linked by ld64, which knows nothing of it. So lld is given an ELF
object with an empty section of each function's size and the calls as a text, and
where it puts the sections is the order."""
import multiprocessing, os, struct, subprocess, tempfile


def calls_of(path):
    """{(from, to): count} of a 32-bit Mach-O object."""
    result = {}
    with open(path, "rb") as f:
        data = f.read()
    if data[:4] != b"\xce\xfa\xed\xfe":
        return result
    at, calls, symbols = 28, None, None
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, length = struct.unpack_from("<II", data, at)
        if command == 1:
            for i in range(struct.unpack_from("<I", data, at + 48)[0]):
                section = at + 56 + 68 * i
                if data[section:section + 12] == b"__cg_profile":
                    calls = struct.unpack_from("<II", data, section + 36)
        elif command == 2:
            symbols = struct.unpack_from("<IIII", data, at + 8)
        at += length
    if not calls or not symbols:
        return result

    def name(i):
        start = symbols[2] + struct.unpack_from("<I", data, symbols[0] + 12 * i)[0]
        return data[start:data.index(b"\0", start)]

    for i in range(calls[0] // 16):
        a, b, count = struct.unpack_from("<IIQ", data, calls[1] + 16 * i)
        key = (name(a), name(b))
        result[key] = result.get(key, 0) + count
    return result


def calls_of_many(paths):
    result = {}
    for path in paths:
        for key, count in calls_of(path).items():
            result[key] = result.get(key, 0) + count
    return result


def read_calls(folder, jobs=6):
    """{(from, to): count} of all the objects in |folder|."""
    paths = sorted(os.path.join(d, f) for d, _, files in os.walk(folder)
                   for f in files if f.endswith(".o"))
    result = {}
    # (Forked: started anew, Python 3.14's way, each would run the script that asks.)
    with multiprocessing.get_context("fork").Pool(jobs) as pool:
        for part in pool.imap_unordered(calls_of_many, [paths[i:i + 200] for i in range(0, len(paths), 200)]):
            for key, count in part.items():
                result[key] = result.get(key, 0) + count
    return result


def order(names, size, calls, llvm):
    """|names| by lld's --call-graph-profile-sort=cdsort: those with calls among
    them first, the others after them as they came."""
    number = {name: i for i, name in enumerate(names)}
    called = set()
    with tempfile.TemporaryDirectory() as d:
        with open(d + "/x.s", "w") as f:
            f.write(".syntax unified\n.thumb\n")
            for i, name in enumerate(names):
                f.write('.section .text.f%d,"ax",%%progbits\n.globl f%d\n'
                        ".type f%d,%%function\n.p2align 1\nf%d:\n.zero %d\n" % (i, i, i, i, max(size[name], 2)))
        with open(d + "/calls", "w") as f:
            for (a, b), count in sorted(calls.items()):
                i, j = number.get(a), number.get(b)
                if i is not None and j is not None and i != j and count > 0:
                    f.write("f%d f%d %d\n" % (i, j, count))
                    called |= {i, j}
        if not called:
            return list(names)
        subprocess.run([llvm + "/clang", "--target=armv7-linux-gnueabi", "-c", d + "/x.s", "-o", d + "/x.o"], check=True)
        subprocess.run([llvm + "/ld.lld", "-e", "0", "--no-gc-sections", "--call-graph-ordering-file=" + d + "/calls",
                        "--call-graph-profile-sort=cdsort", d + "/x.o", "-o", d + "/x"], check=True)
        # (By the addresses: lld prints an order it has made of another kind only.
        # The sections without calls may lie on both sides.)
        out = subprocess.run([llvm + "/llvm-nm", "-n", "--format=just-symbols", d + "/x"], check=True,
                             stdout=subprocess.PIPE, universal_newlines=True).stdout.split()
    placed = [int(x[1:]) for x in out if x[0] == "f" and x[1:].isdigit()]
    placed = [i for i in placed if i in called]
    assert len(placed) == len(called), (len(placed), len(called))
    return [names[i] for i in placed] + [n for i, n in enumerate(names) if i not in called]
