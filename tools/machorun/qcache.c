// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// What an old iPad's processor misses in its caches while a program runs, by
// what qemu-arm (10.2) records of it (caches.py runs both):
//
//   mkfifo log; ./qcache log out [blocks [code]] &
//   VI_QEMU_FLAGS="-d in_asm,exec,nochain -D log" run.sh PROGRAM ARGUMENTS...
//
// Every block that runs is fetched through what a Cortex-A9 (Apple's A5) has
// between it and the memory. |out| is one line: instructions, lines fetched,
// misses in the L1 cache, the micro TLB, the main TLB and the L2 cache, and
// pages touched. Instructions only: the data that share the main TLB and the
// L2 cache are not in the record, so these two are of a half (64 entries,
// 512 KB). Roughly 25, 8, 40 and 120 cycles for a miss. Into |blocks|, for
// every block that missed in L1: "address times misses"; into |code|, those
// outside of the program (V8's generated code) with their bytes.

#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define N (1 << 21)
static struct {
  uint32_t pc, arm, thumb, bytes;
  uint64_t times, missed;
  unsigned char* code;
} t[N];
static unsigned at(uint32_t pc) {
  unsigned h = (pc * 2654435761u) >> 11;
  while (t[h].pc && t[h].pc != pc)
    h = (h + 1) & (N - 1);
  t[h].pc = pc;
  return h;
}
static inline uint32_t hex(const char** p) {
  uint32_t v = 0;
  for (;; ++*p) {
    char c = **p;
    if (c >= '0' && c <= '9')
      v = v << 4 | (c - '0');
    else if (c >= 'a' && c <= 'f')
      v = v << 4 | (c - 'a' + 10);
    else
      return v;
  }
}
// A set-associative cache of tags, the least recently used one goes.
struct cache {
  unsigned sets, ways;
  uint32_t* tag;
  uint32_t* age;
  uint32_t now;
  uint64_t misses;
};
static void make(struct cache* c, unsigned sets, unsigned ways) {
  c->sets = sets;
  c->ways = ways;
  c->tag = calloc(sets * ways, 4);
  c->age = calloc(sets * ways, 4);
  c->now = 0;
  c->misses = 0;
}
static inline int look(struct cache* c,
                       uint32_t key) {  // (key + 1: 0 is empty)
  uint32_t* g = c->tag + (key % c->sets) * c->ways;
  uint32_t* a = c->age + (key % c->sets) * c->ways;
  unsigned old = 0;
  ++c->now;
  for (unsigned i = 0; i < c->ways; ++i) {
    if (g[i] == key + 1) {
      a[i] = c->now;
      return 1;
    }
    if (a[i] < a[old])
      old = i;
  }
  g[old] = key + 1;
  a[old] = c->now;
  ++c->misses;
  return 0;
}
static uint8_t touched[1 << 20];
int main(int argc, char** argv) {
  FILE* f = fopen(argv[1], "r");
  if (!f)
    return 1;
  fcntl(fileno(f), F_SETPIPE_SZ, 1 << 20);
  setvbuf(f, malloc(1 << 20), _IOFBF, 1 << 20);
  struct cache l1, micro, tlb, l2;
  make(&l1, 256, 4);
  make(&micro, 1, 32);
  make(&tlb, 32, 2);
  make(&l2, 2048, 8);
  char line[4096];
  static unsigned char code[65536];
  int in = 0;
  uint32_t start = 0, bytes = 0, last = ~0u, lastpage = ~0u;
  uint64_t insns = 0, lines = 0;
  while (fgets_unlocked(line, sizeof(line), f)) {
    if (line[0] == 'T' && line[1] == 'r') {
      const char* p = strchr(line, '[');
      if (!p)
        continue;
      ++p;
      int thumb = hex(&p) >> 23 & 1;  // (TBFLAG_AM32's THUMB)
      ++p;
      uint32_t pc = hex(&p);
      unsigned h = at(pc);
      insns += thumb ? t[h].thumb : t[h].arm;
      ++t[h].times;
      uint32_t to = (pc + (t[h].bytes ? t[h].bytes : 2) - 1) >> 5;
      for (uint32_t l = pc >> 5; l <= to; ++l) {
        if (l == last)
          continue;  // (still in the fetch buffer)
        last = l;
        ++lines;
        uint32_t page = l >> 7;
        if (page != lastpage) {
          lastpage = page;
          if (!look(&micro, page))
            look(&tlb, page);
          touched[page] = 1;
        }
        if (!look(&l1, l)) {
          look(&l2, l);
          ++t[h].missed;
        }
      }
    } else if (line[0] == 'I' && line[1] == 'N') {
      in = 1;
      start = bytes = 0;
    } else if (in && line[0] == '0' && line[1] == 'x') {
      const char* p = line + 2;
      start = hex(&p);
    } else if (in && !strncmp(line, "OBJD-T: ", 8)) {
      const char* p = line + 8;  // (this qemu has no disassembler: the bytes)
      while (p[0] >= '0' && p[1] >= '0' && bytes < sizeof(code)) {
        char two[3] = {p[0], p[1], 0};
        code[bytes++] = strtoul(two, 0, 16);
        p += 2;
      }
    } else if (in && line[0] == '\n') {
      if (bytes) {
        unsigned h = at(start), n = 0;
        for (uint32_t i = 0; i + 1 < bytes; ++n)
          i += code[i + 1] >= 0xe8 ? 4 : 2;
        t[h].thumb = n;
        t[h].arm = bytes / 4;
        t[h].bytes = bytes;
        if (argc > 4 && start > 0x2000000) {  // (d8 ends before)
          t[h].code = realloc(t[h].code, bytes);
          memcpy(t[h].code, code, bytes);
        }
      }
      in = 0;
    }
  }
  unsigned pages = 0;
  for (unsigned i = 0; i < sizeof(touched); ++i)
    pages += touched[i];
  FILE* o = fopen(argv[2], "w");
  fprintf(o, "%llu %llu %llu %llu %llu %llu %u\n", (unsigned long long)insns,
          (unsigned long long)lines, (unsigned long long)l1.misses,
          (unsigned long long)micro.misses, (unsigned long long)tlb.misses,
          (unsigned long long)l2.misses, pages);
  fclose(o);
  if (argc > 3) {
    o = fopen(argv[3], "w");
    for (int i = 0; i < N; ++i)
      if (t[i].missed)
        fprintf(o, "%x %llu %llu\n", t[i].pc, (unsigned long long)t[i].times,
                (unsigned long long)t[i].missed);
    fclose(o);
  }
  if (argc > 4) {
    o = fopen(argv[4], "w");
    for (int i = 0; i < N; ++i)
      if (t[i].code) {
        fprintf(o, "%x %llu %llu ", t[i].pc, (unsigned long long)t[i].times,
                (unsigned long long)t[i].missed);
        for (unsigned j = 0; j < t[i].bytes; ++j)
          fprintf(o, "%02x", t[i].code[j]);
        fputc('\n', o);
      }
    fclose(o);
  }
}
