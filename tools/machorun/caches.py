#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""What a command line program for 32-bit iOS (V8's shell) costs an old iPad.

  tools/machorun/caches.py PROGRAM [ARGUMENTS...]

Runs it on the build machine (run.sh) and has qcache.c look at every block of
code that runs. Prints the instructions, what fetching them misses in an A5's
caches for each 1000 of them, and both as cycles. These are rough (one cycle
an instruction, nothing for what waits for data), but tell which of two ways
to compile something, or of two sets of V8's flags, is the better one:
instructions alone do not, as larger code often runs fewer. To leave out what
the program's start takes, run it with nothing to do too (d8 -e 1), and
subtract. It takes some 50 times as long as run.sh.

(The program's own output goes to stderr. A program is best stripped first,
with llvm-strip -x -S: the loader is slow with a large table of symbols.)
"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.environ.get("VI_WORK", os.path.expanduser("~/vi"))
# Cycles for a miss in the L1 cache, the micro TLB, the main TLB, the L2 cache.
CYCLES = (25, 8, 40, 120)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    model, source = WORK + "/qcache", HERE + "/qcache.c"
    if (not os.path.exists(model)
            or os.path.getmtime(model) < os.path.getmtime(source)):
        subprocess.check_call(["gcc", "-O2", "-o", model, source])
    with tempfile.TemporaryDirectory() as d:
        os.mkfifo(d + "/log")
        counter = subprocess.Popen([model, d + "/log", d + "/out"])
        env = dict(os.environ, VI_QEMU_FLAGS="-d in_asm,exec,nochain -D " + d +
                   "/log")
        r = subprocess.run(["bash", HERE + "/run.sh"] + sys.argv[1:], env=env,
                           stdout=sys.stderr)
        if not os.path.exists(d + "/out") and counter.poll() is None:
            # (Nothing was run, so nobody has opened the pipe for writing.)
            try:
                os.close(os.open(d + "/log", os.O_WRONLY | os.O_NONBLOCK))
            except OSError:
                counter.kill()
        counter.wait()
        if r.returncode:
            sys.exit("the program's exit code: %d" % r.returncode)
        n, _, *misses, pages = map(int, open(d + "/out").read().split())
    cycles = n + sum(m * c for m, c in zip(misses, CYCLES))
    print("%.1f million instructions, %d pages; misses in 1000: L1 %.2f, "
          "micro TLB %.2f, TLB %.2f, L2 %.2f; %.1f million cycles" %
          (n / 1e6, pages, *(1000 * m / n for m in misses), cycles / 1e6))


if __name__ == "__main__":
    main()
