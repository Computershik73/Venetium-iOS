// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// machorun: runs a command line program for 32-bit iOS (V8's shell) on Linux,
// under qemu-arm: the very machine code a device runs, tested without one.
//
//   machorun PROGRAM ARGUMENTS...      MACHORUN_LOG=1: what is missing
//
// The program is mapped where it was linked to be (it is not position
// independent), and what it imports from iOS's libraries is bound to functions
// of glibc or of this file. The calling conventions differ: iOS's stack is
// aligned to 4 bytes only and so are 64-bit arguments in it (a pair of registers
// may begin with r1), r9 is any function's to change, and doubles are passed in
// integer registers, as here (the soft-float "arm-linux-gnueabi").
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <malloc.h>
#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <semaphore.h>
#include <signal.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/uio.h>
#include <sys/wait.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
#include <wchar.h>

typedef uint32_t u32;
typedef uint64_t u64;
#define JOIN(lo, hi) ((int64_t)(((u64)(u32)(hi) << 32) | (u32)(lo)))

static int g_log;
static uint8_t* g_file;
static const char* g_path;
static u32 g_text_base;

// ---- thunks ---------------------------------------------------------------

// From the program to glibc: the stack aligned to 8 bytes, eight words of
// arguments from it copied.
__asm__(
    ".arm\n.align 2\nmr_align:\n"
    "  push {r4, r5, r6, lr}\n"
    "  mov r4, sp\n"
    "  sub sp, sp, #32\n"
    "  bic sp, sp, #7\n"
    "  add r5, r4, #16\n"
    "  mov r6, sp\n"
    "  push {r0-r3}\n"
    "  ldmia r5!, {r0-r3}\n"
    "  stmia r6!, {r0-r3}\n"
    "  ldmia r5, {r0-r3}\n"
    "  stmia r6, {r0-r3}\n"
    "  pop {r0-r3}\n"
    "  blx ip\n"
    "  mov sp, r4\n"
    "  pop {r4, r5, r6, pc}\n");
extern char mr_align[];

// Functions of printf's kind: |c_NAME| gets a pointer to all of the arguments,
// one after the other.
#define VARIADIC(name)                    \
  __asm__(".arm\n.align 2\nmr_" #name ":\n" \
          "  push {r0-r3}\n"              \
          "  mov r0, sp\n"                \
          "  push {r4, lr}\n"             \
          "  mov r4, sp\n"                \
          "  bic sp, sp, #7\n"            \
          "  bl c_" #name "\n"            \
          "  mov sp, r4\n"                \
          "  pop {r4, lr}\n"              \
          "  add sp, sp, #16\n"           \
          "  bx lr\n");                   \
  extern char mr_##name[];                \
  __attribute__((used)) int c_##name(char* a)

static u32* g_thunks;
static size_t g_thunks_left;
static pthread_mutex_t g_thunk_lock = PTHREAD_MUTEX_INITIALIZER;

static u32* NewThunk(size_t words) {
  pthread_mutex_lock(&g_thunk_lock);
  if (g_thunks_left < words) {
    g_thunks = mmap(0, 1 << 16, PROT_READ | PROT_WRITE | PROT_EXEC,
                    MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (g_thunks == MAP_FAILED) abort();
    g_thunks_left = (1 << 16) / 4;
  }
  u32* t = g_thunks;
  g_thunks += words;
  g_thunks_left -= words;
  pthread_mutex_unlock(&g_thunk_lock);
  return t;
}

static void* AlignedThunk(void* target) {
  u32* t = NewThunk(4);
  t[0] = 0xe59fc004;  // ldr ip, [pc, #4]
  t[1] = 0xe51ff004;  // ldr pc, [pc, #-4]
  t[2] = (u32)mr_align;
  t[3] = (u32)target;
  __builtin___clear_cache((char*)t, (char*)(t + 4));
  return t;
}

// From glibc to the program: r9 kept (all of what glibc expects to be).
static void* Callback(void* function) {
  static struct { void* f; void* t; } known[1024];
  static unsigned count;
  if (!function) return 0;
  unsigned n = __atomic_load_n(&count, __ATOMIC_ACQUIRE);
  for (unsigned i = 0; i < n; ++i)
    if (known[i].f == function) return known[i].t;
  u32* t = NewThunk(8);
  t[0] = 0xe92d4ff0;  // push {r4-r11, lr}
  t[1] = 0xe24dd004;  // sub sp, sp, #4
  t[2] = 0xe59fc008;  // ldr ip, [pc, #8]
  t[3] = 0xe12fff3c;  // blx ip
  t[4] = 0xe28dd004;  // add sp, sp, #4
  t[5] = 0xe8bd8ff0;  // pop {r4-r11, pc}
  t[6] = (u32)function;
  __builtin___clear_cache((char*)t, (char*)(t + 7));
  pthread_mutex_lock(&g_thunk_lock);
  if (count < 1024) {
    known[count].f = function;
    known[count].t = t;
    __atomic_store_n(&count, count + 1, __ATOMIC_RELEASE);
  }
  pthread_mutex_unlock(&g_thunk_lock);
  return t;
}

static void Missing(const char* name) {
  fprintf(stderr, "machorun: %s is not there\n", name);
  _exit(99);
}

// ---- errno ----------------------------------------------------------------

static int DarwinErrno(int e) {
  switch (e) {
    case EAGAIN: return 35;
    case EINPROGRESS: return 36;
    case ETIMEDOUT: return 60;
    case ENAMETOOLONG: return 63;
    case ENOTEMPTY: return 66;
    case ENOSYS: return 78;
    case EDEADLK: return 11;
    case EILSEQ: return 92;
    case EOVERFLOW: return 84;
    case ENOTSUP: return 45;
  }
  return e;
}

static int* mr___error(void) {
  static __thread int e;
  if (errno) {
    e = DarwinErrno(errno);
    errno = 0;
  }
  return &e;
}

// ---- printf ---------------------------------------------------------------

static u32 Word(char** a) {
  u32 v = *(u32*)*a;
  *a += 4;
  return v;
}

static int Format(char* out, size_t size, const char* f, char* a) {
  size_t len = 0;
#define ROOM (out && len < size ? out + len : 0), (out && len < size ? size - len : 0)
  while (*f) {
    const char* p = strchrnul(f, '%');
    if (p != f) {
      for (; f != p; ++f, ++len)
        if (out && len + 1 < size) out[len] = *f;
      continue;
    }
    char spec[64];
    size_t n = 0;
    spec[n++] = *p++;
    while (*p && strchr("-+ #0'", *p) && n < 16) spec[n++] = *p++;
    for (int part = 0; part < 2; ++part) {
      if (part) {
        if (*p != '.') break;
        spec[n++] = *p++;
      }
      if (*p == '*') {
        n += sprintf(spec + n, "%d", (int)Word(&a));
        ++p;
      } else {
        while (*p >= '0' && *p <= '9' && n < 40) spec[n++] = *p++;
      }
    }
    int longs = 0;
    for (;; ++p) {
      if (*p == 'l') ++longs;
      else if (*p == 'q' || *p == 'j') longs = 2;
      else if (*p == 'h') spec[n++] = 'h';
      else if (*p != 'z' && *p != 't' && *p != 'L') break;
    }
    char c = *p;
    if (!c) break;
    f = p + 1;
    int r = 0;
    if (c == '%') {
      if (out && len + 1 < size) out[len] = '%';
      ++len;
      continue;
    }
    if (strchr("diouxX", c)) {
      if (longs >= 2) {
        spec[n++] = 'l';
        spec[n++] = 'l';
        spec[n++] = c;
        spec[n] = 0;
        u32 lo = Word(&a), hi = Word(&a);
        r = snprintf(ROOM, spec, (long long)JOIN(lo, hi));
      } else {
        spec[n++] = c;
        spec[n] = 0;
        r = snprintf(ROOM, spec, Word(&a));
      }
    } else if (strchr("fFeEgGaA", c)) {
      spec[n++] = c;
      spec[n] = 0;
      union { u32 w[2]; double d; } v;
      v.w[0] = Word(&a);
      v.w[1] = Word(&a);
      r = snprintf(ROOM, spec, v.d);
    } else if (c == 'n') {
      *(int*)Word(&a) = len;
    } else {  // c, s, p
      if (longs && (c == 's' || c == 'c')) spec[n++] = 'l';
      spec[n++] = c;
      spec[n] = 0;
      r = snprintf(ROOM, spec, (void*)Word(&a));
    }
    if (r > 0) len += r;
  }
  if (out && size) out[len < size ? len : size - 1] = 0;
  return len;
}

static int Print(FILE* f, const char* format, char* a) {
  char small[512];
  int n = Format(small, sizeof(small), format, a);
  if (n < (int)sizeof(small)) return fwrite(small, 1, n, f), n;
  char* big = malloc(n + 1);
  Format(big, n + 1, format, a);
  fwrite(big, 1, n, f);
  free(big);
  return n;
}

VARIADIC(printf) { const char* f = (char*)Word(&a); return Print(stdout, f, a); }
VARIADIC(fprintf) { FILE* o = (FILE*)Word(&a); const char* f = (char*)Word(&a); return Print(o, f, a); }
VARIADIC(sprintf) { char* s = (char*)Word(&a); const char* f = (char*)Word(&a); return Format(s, 1 << 30, f, a); }
VARIADIC(snprintf) { char* s = (char*)Word(&a); u32 n = Word(&a); const char* f = (char*)Word(&a); return Format(s, n, f, a); }
VARIADIC(snprintf_l) { char* s = (char*)Word(&a); u32 n = Word(&a); Word(&a); const char* f = (char*)Word(&a); return Format(s, n, f, a); }
VARIADIC(asprintf) {
  char** s = (char**)Word(&a); const char* f = (char*)Word(&a);
  int n = Format(0, 0, f, a);
  *s = malloc(n + 1);
  return Format(*s, n + 1, f, a);
}
VARIADIC(asprintf_l) {
  char** s = (char**)Word(&a); Word(&a); const char* f = (char*)Word(&a);
  int n = Format(0, 0, f, a);
  *s = malloc(n + 1);
  return Format(*s, n + 1, f, a);
}
static int mr_vprintf(const char* f, char* a) { return Print(stdout, f, a); }
static int mr_vfprintf(FILE* o, const char* f, char* a) { return Print(o, f, a); }
static int mr_vsnprintf(char* s, size_t n, const char* f, char* a) { return Format(s, n, f, a); }

// ---- files and memory -----------------------------------------------------

#pragma pack(push, 4)
struct DarwinStat {
  int32_t dev; uint16_t mode, nlink; u64 ino; u32 uid, gid; int32_t rdev;
  int32_t atime[2], mtime[2], ctime[2], birthtime[2];
  int64_t size, blocks; int32_t blksize; u32 flags, gen; int32_t spare; int64_t qspare[2];
};
#pragma pack(pop)

static int FillStat(int r, const struct stat* s, struct DarwinStat* d) {
  if (r) return r;
  memset(d, 0, sizeof(*d));
  d->dev = s->st_dev; d->mode = s->st_mode; d->nlink = s->st_nlink; d->ino = s->st_ino;
  d->uid = s->st_uid; d->gid = s->st_gid; d->size = s->st_size; d->blocks = s->st_blocks;
  d->blksize = s->st_blksize; d->atime[0] = s->st_atime; d->mtime[0] = s->st_mtime; d->ctime[0] = s->st_ctime;
  return 0;
}
static int mr_stat(const char* p, struct DarwinStat* d) { struct stat s; return FillStat(stat(p, &s), &s, d); }
static int mr_fstat(int f, struct DarwinStat* d) { struct stat s; return FillStat(fstat(f, &s), &s, d); }
static int mr_open(const char* p, int flags, int mode) {
  int f = flags & 3;
  if (flags & 4) f |= O_NONBLOCK;
  if (flags & 8) f |= O_APPEND;
  if (flags & 0x200) f |= O_CREAT;
  if (flags & 0x400) f |= O_TRUNC;
  if (flags & 0x800) f |= O_EXCL;
  if (flags & 0x1000000) f |= O_CLOEXEC;
  return open(p, f, mode);
}
static int mr_fseeko(FILE* f, u32 lo, u32 hi, int whence) { return fseeko64(f, JOIN(lo, hi), whence); }
static int64_t mr_ftello(FILE* f) { return ftello64(f); }
static int64_t mr_lseek(int f, u32 lo, u32 hi, int whence) { return lseek64(f, JOIN(lo, hi), whence); }
static int64_t mr_pread(int f, void* b, u32 n, u32 lo, u32 hi) { return pread64(f, b, n, JOIN(lo, hi)); }

static void* mr_mmap(void* at, size_t n, int prot, int flags, int fd, u32 lo, u32 hi) {
  int f = flags & 3;  // MAP_SHARED, MAP_PRIVATE
  if (flags & 0x10) f |= MAP_FIXED;
  if (flags & 0x40) f |= MAP_NORESERVE;
  if (flags & 0x1000) { f |= MAP_ANONYMOUS; fd = -1; }
  return mmap64(at, n, prot, f, fd, JOIN(lo, hi));
}
static int mr_madvise(void* at, size_t n, int advice) {
  switch (advice) {
    case 5: case 7:  // MADV_FREE, MADV_FREE_REUSABLE: at worst, zeros
      return madvise(at, n, MADV_DONTNEED);
    case 8: case 6: case 10:  // MADV_FREE_REUSE, MADV_ZERO_WIRED_PAGES, ...
      return 0;
  }
  return madvise(at, n, advice);
}
static int mr_posix_madvise(void* at, size_t n, int advice) { return advice >= 5 ? mr_madvise(at, n, advice) : 0; }
static int mr_vm_map(u32 task, u32* at, u32 size, u32 mask, int flags, u32 object, u32 offset, int copy) {
  if (object) return 4;
  if (!(flags & 1)) {
    void* r = mmap((void*)*at, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
    return r == MAP_FAILED ? 3 : 0;
  }
  char* r = mmap((void*)*at, size + mask, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
  if (r == MAP_FAILED) return 3;
  char* b = (char*)(((u32)r + mask) & ~mask);
  if (b != r) munmap(r, b - r);
  if (b + size != r + size + mask) munmap(b + size, r + mask - b);
  *at = (u32)b;
  return 0;
}
static void mr_memset_pattern16(char* b, const char* pattern, size_t n) {
  for (size_t i = 0; i < n; ++i) b[i] = pattern[i & 15];
}

// Zones of malloc(), as the program (PartitionAlloc) puts its own in the place
// of the system's.
struct Zone {
  void *reserved1, *reserved2;
  size_t (*size)(struct Zone*, const void*);
  void* (*malloc)(struct Zone*, size_t);
  void* (*calloc)(struct Zone*, size_t, size_t);
  void* (*valloc)(struct Zone*, size_t);
  void (*free)(struct Zone*, void*);
  void* (*realloc)(struct Zone*, void*, size_t);
  void (*destroy)(struct Zone*);
  const char* name;
  void* (*batch_malloc);
  void* (*batch_free);
  void* introspect;
  unsigned version;
  void* (*memalign)(struct Zone*, size_t, size_t);
  void (*free_definite_size)(struct Zone*, void*, size_t);
  size_t (*pressure_relief)(struct Zone*, size_t);
};
static size_t SystemSize(struct Zone* z, const void* p) { return malloc_usable_size((void*)p); }
static void* SystemMalloc(struct Zone* z, size_t n) { return malloc(n); }
static void* SystemCalloc(struct Zone* z, size_t n, size_t m) { return calloc(n, m); }
static void* SystemValloc(struct Zone* z, size_t n) { return memalign(4096, n); }
static void SystemFree(struct Zone* z, void* p) { free(p); }
static void* SystemRealloc(struct Zone* z, void* p, size_t n) { return realloc(p, n); }
static void* SystemMemalign(struct Zone* z, size_t a, size_t n) { return memalign(a, n); }
static void SystemFreeDefinite(struct Zone* z, void* p, size_t n) { free(p); }
static size_t SystemRelief(struct Zone* z, size_t n) { return 0; }
static void SystemDestroy(struct Zone* z) {}
static struct Zone g_system_zone;
static struct Zone* g_zones[32];
static unsigned g_zone_count;
static int g_foreign;  // Zones that are not the system's (called by callbacks).

static struct Zone* ZoneOf(const void* p) {
  for (unsigned i = 0; i < g_zone_count; ++i) {
    struct Zone* z = g_zones[i];
    if (z != &g_system_zone && z->size(z, p)) return z;
  }
  return &g_system_zone;
}
static void* mr_malloc(size_t n) { return g_zones[0]->malloc(g_zones[0], n); }
static void* mr_calloc(size_t n, size_t m) { return g_zones[0]->calloc(g_zones[0], n, m); }
static void mr_free(void* p) { if (p) { struct Zone* z = ZoneOf(p); z->free(z, p); } }
static void* mr_realloc(void* p, size_t n) {
  if (!p) return mr_malloc(n);
  struct Zone* z = ZoneOf(p);
  return z->realloc(z, p, n);
}
static size_t mr_malloc_size(const void* p) { if (!p) return 0; struct Zone* z = ZoneOf(p); return z->size(z, p); }
static int mr_posix_memalign(void** p, size_t a, size_t n) {
  struct Zone* z = g_zones[0];
  *p = z->memalign(z, a, n);
  return *p ? 0 : 12;
}
static struct Zone* mr_malloc_default_zone(void) { return g_zones[0]; }
static int mr_malloc_get_all_zones(u32 task, void* reader, struct Zone*** zones, unsigned* count) {
  *zones = g_zones;
  *count = g_zone_count;
  return 0;
}
static void mr_malloc_zone_register(struct Zone* z) { if (g_zone_count < 32) g_zones[g_zone_count++] = z; }
static void mr_malloc_zone_unregister(struct Zone* z) {
  for (unsigned i = 0; i < g_zone_count; ++i)
    if (g_zones[i] == z) {
      g_zones[i] = g_zones[--g_zone_count];
      return;
    }
}

// ---- threads --------------------------------------------------------------

struct DarwinMutex { u32 sig; u32 state; pthread_mutex_t m; };  // of 44 bytes
struct DarwinCond { u32 sig; pthread_cond_t* c; };              // of 28
struct DarwinAttr { u32 sig; u32 stack; u32 detached; };        // of 40
#define READY 0x4d52444d

static pthread_mutex_t* Mutex(struct DarwinMutex* d) {
  if (__atomic_load_n(&d->sig, __ATOMIC_ACQUIRE) == READY) return &d->m;
  static pthread_mutex_t making = PTHREAD_MUTEX_INITIALIZER;
  pthread_mutex_lock(&making);
  if (d->sig != READY) {
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    if (d->sig == 0x32AAABA2) pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&d->m, &a);
    __atomic_store_n(&d->sig, READY, __ATOMIC_RELEASE);
  }
  pthread_mutex_unlock(&making);
  return &d->m;
}
static int mr_pthread_mutex_init(struct DarwinMutex* d, const u32* attr) {
  _Static_assert(sizeof(struct DarwinMutex) <= 44, "mutex");
  pthread_mutexattr_t a;
  pthread_mutexattr_init(&a);
  // (Darwin's PTHREAD_MUTEX_ERRORCHECK is 1, RECURSIVE 2.)
  if (attr && attr[1] == 2) pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
  if (attr && attr[1] == 1) pthread_mutexattr_settype(&a, PTHREAD_MUTEX_ERRORCHECK);
  pthread_mutex_init(&d->m, &a);
  d->sig = READY;
  return 0;
}
static int mr_pthread_mutex_destroy(struct DarwinMutex* d) { d->sig = 0; return 0; }
static int mr_pthread_mutex_lock(struct DarwinMutex* d) { return DarwinErrno(pthread_mutex_lock(Mutex(d))); }
static int mr_pthread_mutex_trylock(struct DarwinMutex* d) { return DarwinErrno(pthread_mutex_trylock(Mutex(d))); }
static int mr_pthread_mutex_unlock(struct DarwinMutex* d) { return DarwinErrno(pthread_mutex_unlock(Mutex(d))); }
static int mr_pthread_mutexattr_init(u32* a) { a[0] = READY; a[1] = 0; return 0; }
static int mr_pthread_mutexattr_settype(u32* a, int type) { a[1] = type; return 0; }
static int mr_zero(void) { return 0; }

static pthread_cond_t* Cond(struct DarwinCond* d) {
  if (__atomic_load_n(&d->sig, __ATOMIC_ACQUIRE) == READY) return d->c;
  static pthread_mutex_t making = PTHREAD_MUTEX_INITIALIZER;
  pthread_mutex_lock(&making);
  if (d->sig != READY) {
    d->c = malloc(sizeof(pthread_cond_t));
    pthread_cond_init(d->c, 0);
    __atomic_store_n(&d->sig, READY, __ATOMIC_RELEASE);
  }
  pthread_mutex_unlock(&making);
  return d->c;
}
static int mr_pthread_cond_init(struct DarwinCond* d, void* a) { d->sig = 0; Cond(d); return 0; }
static int mr_pthread_cond_destroy(struct DarwinCond* d) {
  if (d->sig == READY) { pthread_cond_destroy(d->c); free(d->c); }
  d->sig = 0;
  return 0;
}
static int mr_pthread_cond_signal(struct DarwinCond* d) { return pthread_cond_signal(Cond(d)); }
static int mr_pthread_cond_broadcast(struct DarwinCond* d) { return pthread_cond_broadcast(Cond(d)); }
static int mr_pthread_cond_wait(struct DarwinCond* d, struct DarwinMutex* m) { return DarwinErrno(pthread_cond_wait(Cond(d), Mutex(m))); }
static int mr_pthread_cond_timedwait(struct DarwinCond* d, struct DarwinMutex* m, const int32_t* t) {
  struct timespec ts = {t[0], t[1]};
  return DarwinErrno(pthread_cond_timedwait(Cond(d), Mutex(m), &ts));
}
static int mr_pthread_cond_timedwait_relative_np(struct DarwinCond* d, struct DarwinMutex* m, const int32_t* t) {
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  ts.tv_sec += t[0];
  ts.tv_nsec += t[1];
  if (ts.tv_nsec >= 1000000000) { ts.tv_nsec -= 1000000000; ++ts.tv_sec; }
  return DarwinErrno(pthread_cond_timedwait(Cond(d), Mutex(m), &ts));
}
static int mr_pthread_attr_init(struct DarwinAttr* a) { a->sig = READY; a->stack = 512 << 10; a->detached = 0; return 0; }
static int mr_pthread_attr_setstacksize(struct DarwinAttr* a, size_t n) { a->stack = n; return 0; }
static int mr_pthread_attr_setdetachstate(struct DarwinAttr* a, int d) { a->detached = d == 2; return 0; }
static int mr_pthread_create(pthread_t* t, const struct DarwinAttr* d, void* f, void* arg) {
  pthread_attr_t a;
  pthread_attr_init(&a);
  size_t n = d ? d->stack : 512 << 10;
  pthread_attr_setstacksize(&a, n < 64 << 10 ? 64 << 10 : n);
  if (d && d->detached) pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  int r = pthread_create(t, &a, (void* (*)(void*))Callback(f), arg);
  pthread_attr_destroy(&a);
  return DarwinErrno(r);
}
static int mr_pthread_key_create(pthread_key_t* k, void* f) { return DarwinErrno(pthread_key_create(k, (void (*)(void*))Callback(f))); }
static int mr_pthread_once(u32* once, void (*f)(void)) {
  u32 zero = 0;
  if (__atomic_load_n(&once[1], __ATOMIC_ACQUIRE) == 2) return 0;
  if (__atomic_compare_exchange_n(&once[1], &zero, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
    ((void (*)(void))Callback(f))();
    __atomic_store_n(&once[1], 2, __ATOMIC_RELEASE);
  } else {
    while (__atomic_load_n(&once[1], __ATOMIC_ACQUIRE) != 2) sched_yield();
  }
  return 0;
}
static void mr_dispatch_once(u32* once, void** block) {
  u32 zero = 0;
  if (__atomic_load_n(once, __ATOMIC_ACQUIRE) == ~0u) return;
  if (__atomic_compare_exchange_n(once, &zero, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
    ((void (*)(void*))Callback(block[3]))(block);
    __atomic_store_n(once, ~0u, __ATOMIC_RELEASE);
  } else {
    while (__atomic_load_n(once, __ATOMIC_ACQUIRE) != ~0u) sched_yield();
  }
}
static u32 mr_pthread_mach_thread_np(pthread_t t) {
  return pthread_equal(t, pthread_self()) ? (u32)syscall(SYS_gettid) << 8 | 3 : (u32)t | 3;
}
static int mr_pthread_threadid_np(pthread_t t, int32_t* id) { id[0] = syscall(SYS_gettid); id[1] = 0; return 0; }
static void* mr_pthread_get_stackaddr_np(pthread_t t) {
  pthread_attr_t a; void* at = 0; size_t n = 0;
  pthread_getattr_np(t, &a);
  pthread_attr_getstack(&a, &at, &n);
  pthread_attr_destroy(&a);
  return (char*)at + n;
}
static size_t mr_pthread_get_stacksize_np(pthread_t t) {
  pthread_attr_t a; void* at = 0; size_t n = 0;
  pthread_getattr_np(t, &a);
  pthread_attr_getstack(&a, &at, &n);
  pthread_attr_destroy(&a);
  return n;
}
static int mr_semaphore_create(u32 task, sem_t** s, int policy, int value) {
  *s = malloc(sizeof(sem_t));
  sem_init(*s, 0, value);
  return 0;
}
static int mr_semaphore_destroy(u32 task, sem_t* s) { sem_destroy(s); free(s); return 0; }
static int mr_semaphore_signal(sem_t* s) { return sem_post(s) ? 5 : 0; }
static int mr_semaphore_wait(sem_t* s) {
  while (sem_wait(s))
    if (errno != EINTR) return 5;
  return 0;
}
static int mr_semaphore_timedwait(sem_t* s, u32 sec, u32 nsec) {
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  ts.tv_sec += sec;
  ts.tv_nsec += nsec;
  if (ts.tv_nsec >= 1000000000) { ts.tv_nsec -= 1000000000; ++ts.tv_sec; }
  while (sem_timedwait(s, &ts))
    if (errno != EINTR) return 49;  // KERN_OPERATION_TIMED_OUT
  return 0;
}
static sem_t* mr_dispatch_semaphore_create(long value) {
  sem_t* s = malloc(sizeof(sem_t));
  sem_init(s, 0, value);
  return s;
}
static int mr_dispatch_semaphore_wait(sem_t* s, u32 lo, u32 hi) {
  if ((lo & hi) == ~0u) return mr_semaphore_wait(s);
  int64_t ns = JOIN(lo, hi);  // (Only "now", 0, is asked for.)
  if (!ns) return sem_trywait(s) ? 49 : 0;
  return mr_semaphore_timedwait(s, 0, 10000000);
}
static int mr_dispatch_semaphore_signal(sem_t* s) { sem_post(s); return 0; }
static int mr_thread_switch(u32 thread, int option, u32 ms) {
  if (option) usleep(ms ? ms * 1000 : 100);
  else sched_yield();
  return 0;
}
static void mr_OSSpinLockLock(int* l) { while (__atomic_exchange_n(l, 1, __ATOMIC_ACQUIRE)) sched_yield(); }
static void mr_OSSpinLockUnlock(int* l) { __atomic_store_n(l, 0, __ATOMIC_RELEASE); }
static int mr_OSSpinLockTry(int* l) { return !__atomic_exchange_n(l, 1, __ATOMIC_ACQUIRE); }

// ---- time -----------------------------------------------------------------

static u64 mr_mach_absolute_time(void) {  // An iPad 2's: 24 MHz.
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (u64)ts.tv_sec * 24000000 + (u64)ts.tv_nsec * 3 / 125;
}
static int mr_mach_timebase_info(u32* i) { i[0] = 125; i[1] = 3; return 0; }
static int mr_gettimeofday(int32_t* t, void* z) {
  struct timeval tv;
  gettimeofday(&tv, 0);
  if (t) { t[0] = tv.tv_sec; t[1] = tv.tv_usec; }
  return 0;
}
static int32_t mr_time(int32_t* t) { int32_t v = time(0); if (t) *t = v; return v; }
static struct tm* mr_gmtime(const int32_t* t) { time_t v = *t; return gmtime(&v); }
static struct tm* mr_localtime(const int32_t* t) { time_t v = *t; return localtime(&v); }
static struct tm* mr_localtime_r(const int32_t* t, struct tm* r) { time_t v = *t; return localtime_r(&v, r); }
static struct tm* mr_gmtime_r(const int32_t* t, struct tm* r) { time_t v = *t; return gmtime_r(&v, r); }
static int32_t mr_mktime(struct tm* t) { return mktime(t); }
static int mr_nanosleep(const int32_t* t, int32_t* left) {
  struct timespec ts = {t[0], t[1]}, rest = {0, 0};
  int r = nanosleep(&ts, &rest);
  if (left) { left[0] = rest.tv_sec; left[1] = rest.tv_nsec; }
  return r;
}
static size_t mr_strftime_l(char* s, size_t n, const char* f, const struct tm* t, void* l) { return strftime(s, n, f, t); }
static int mr_thread_info(u32 thread, int flavor, int32_t* out, u32* count) {
  struct timespec ts;
  memset(out, 0, *count * 4);
  if (flavor != 3) return 4;  // THREAD_BASIC_INFO
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
  out[0] = ts.tv_sec;
  out[1] = ts.tv_nsec / 1000;
  return 0;
}

// ---- the system -----------------------------------------------------------

struct Setting { const char* name; int64_t value; const char* text; };
static const struct Setting kSettings[] = {
    {"hw.ncpu", 2}, {"hw.activecpu", 2}, {"hw.physicalcpu", 2}, {"hw.logicalcpu", 2}, {"hw.memsize", 512 << 20},
    {"hw.physmem", 512 << 20}, {"hw.usermem", 300 << 20}, {"hw.pagesize", 4096}, {"hw.cputype", 12},
    {"hw.cpusubtype", 9}, {"hw.optional.neon", 1}, {"kern.memorystatus_level", 50},
    {"hw.machine", 0, "iPad2,1"}, {"hw.model", 0, "K93AP"}, {"kern.osversion", 0, "10B329"},
    {"kern.osrelease", 0, "13.0.0"}, {"kern.ostype", 0, "Darwin"}, {"hw.l2cachesize", 1 << 20}, {"hw.cachelinesize", 32},
};
static int Answer(const struct Setting* s, void* out, size_t* size) {
  if (s->text) {
    size_t n = strlen(s->text) + 1;
    if (out) {
      if (*size < n) { errno = ENOMEM; return -1; }
      memcpy(out, s->text, n);
    }
    *size = n;
    return 0;
  }
  if (out && *size >= 8) { memcpy(out, &s->value, 8); *size = 8; }
  else if (out) { memcpy(out, &s->value, 4); *size = 4; }
  else *size = 4;
  return 0;
}
static int mr_sysctlbyname(const char* name, void* out, size_t* size, void* in, size_t in_size) {
  for (size_t i = 0; i < sizeof(kSettings) / sizeof(*kSettings); ++i)
    if (!strcmp(kSettings[i].name, name)) {
      // (Only memsize is of 64 bits.)
      if (out && *size >= 8 && !kSettings[i].text && strcmp(name, "hw.memsize")) *size = 4;
      return Answer(&kSettings[i], out, size);
    }
  if (g_log) fprintf(stderr, "machorun: sysctlbyname(%s)\n", name);
  errno = ENOENT;
  return -1;
}
static int mr_sysctl(const int* mib, u32 n, void* out, size_t* size, void* in, size_t in_size) {
  if (n == 2 && mib[0] == 6)
    switch (mib[1]) {
      case 3: case 25: return mr_sysctlbyname("hw.ncpu", out, size, in, in_size);
      case 5: return mr_sysctlbyname("hw.physmem", out, size, in, in_size);
      case 7: return mr_sysctlbyname("hw.pagesize", out, size, in, in_size);
      case 24: return mr_sysctlbyname("hw.memsize", out, size, in, in_size);
      case 1: return mr_sysctlbyname("hw.machine", out, size, in, in_size);
    }
  if (n == 2 && mib[0] == 1 && mib[1] == 65) return mr_sysctlbyname("kern.osversion", out, size, in, in_size);
  if (n == 2 && mib[0] == 1 && mib[1] == 2) return mr_sysctlbyname("kern.osrelease", out, size, in, in_size);
  if (g_log) fprintf(stderr, "machorun: sysctl(%u: %d, %d)\n", n, mib[0], mib[1]);
  errno = ENOENT;
  return -1;
}
static long mr_sysconf(int name) {
  switch (name) {
    case 57: case 58: return 2;  // _SC_NPROCESSORS_CONF, _ONLN
    case 29: return 4096;        // _SC_PAGESIZE
    case 200: return (512 << 20) / 4096;
    case 3: return 100;
  }
  if (g_log) fprintf(stderr, "machorun: sysconf(%d)\n", name);
  return -1;
}
static int mr_uname(char* u) {
  memset(u, 0, 5 * 256);
  strcpy(u, "Darwin");
  strcpy(u + 256, "iPad");
  strcpy(u + 512, "13.0.0");
  strcpy(u + 768, "Darwin Kernel Version 13.0.0: RELEASE_ARM_S5L8940X");
  strcpy(u + 1024, "iPad2,1");
  return 0;
}
static int mr_getrlimit(int what, u32* l) {
  struct rlimit r;
  getrlimit((what & 0xfff) == 8 ? RLIMIT_NOFILE : (what & 0xfff) == 3 ? RLIMIT_STACK : RLIMIT_DATA, &r);
  l[0] = (what & 0xfff) == 3 ? 1 << 20 : r.rlim_cur; l[1] = 0; l[2] = r.rlim_max; l[3] = 0x7fffffff;
  return 0;
}
static int mr_getrusage(int who, int32_t* out) {
  struct rusage r;
  getrusage(who, &r);
  memset(out, 0, 72);
  out[0] = r.ru_utime.tv_sec; out[1] = r.ru_utime.tv_usec;
  out[2] = r.ru_stime.tv_sec; out[3] = r.ru_stime.tv_usec;
  out[4] = r.ru_maxrss << 10;
  return 0;
}
static const char* mr_getprogname(void) { return "machorun"; }
static const char* mr_mach_error_string(int e) { static char s[32]; sprintf(s, "mach error %d", e); return s; }

static u32 g_rune[1024];  // _RuneLocale
static void FillRunes(void) {
  u32* t = g_rune + 52 / 4;
  for (int c = 0; c < 128; ++c) {
    u32 v = 0;
    if (isalpha(c)) v |= 0x100;
    if (iscntrl(c)) v |= 0x200;
    if (isdigit(c)) v |= 0x400 | (c - '0');
    if (isgraph(c)) v |= 0x800;
    if (islower(c)) v |= 0x1000;
    if (ispunct(c)) v |= 0x2000;
    if (isspace(c)) v |= 0x4000;
    if (isupper(c)) v |= 0x8000;
    if (isxdigit(c)) v |= 0x10000 | (isdigit(c) ? c - '0' : tolower(c) - 'a' + 10);
    if (isblank(c)) v |= 0x20000;
    if (isprint(c)) v |= 0x40000;
    t[c] = v;
    t[256 + c] = tolower(c);
    t[512 + c] = toupper(c);
  }
  for (int c = 128; c < 256; ++c) t[256 + c] = t[512 + c] = c;
}
static int mr___maskrune(int c, u32 f) { return c >= 0 && c < 256 ? g_rune[13 + c] & f : 0; }
static int mr___mb_cur_max_l(void* l) { return 1; }
static void* mr_newlocale(void) { return (void*)g_rune; }
static void* mr_catopen(void) { return (void*)-1; }
static const char* mr_catgets(void* c, int s, int n, const char* text) { return text; }
static int mr_one(void) { return 1; }
static int mr_two(void) { return 2; }

static __thread int (*t_compare)(const void*, const void*);
static int Compare(const void* a, const void* b) { return t_compare(a, b); }
static void mr_qsort(void* b, size_t n, size_t s, void* f) {
  void* before = t_compare;
  t_compare = Callback(f);
  qsort(b, n, s, Compare);
  t_compare = before;
}
extern int __cxa_atexit(void (*)(void*), void*, void*);
static int mr___cxa_atexit(void* f, void* a, void* d) { return __cxa_atexit((void (*)(void*))Callback(f), a, 0); }
static int mr_atexit(void* f) { return __cxa_atexit((void (*)(void*))Callback(f), 0, 0); }
static void mr___stack_chk_fail(void) {
  fprintf(stderr, "machorun: stack smashed, called from %p\n", __builtin_return_address(0));
  _exit(98);
}

// ---- the program's image --------------------------------------------------

struct Segment { char name[17]; u32 at, size, off, filesize, prot, flags; };
static struct Segment g_segments[16];
static unsigned g_segment_count;
static const u32* g_symtab;  // symoff, nsyms, stroff, strsize
struct Nlist { u32 name; uint8_t type, sect; uint16_t desc; u32 value; };

static u32 OwnSymbol(const char* name) {  // (With its underscore.)
  const struct Nlist* n = (const void*)(g_file + g_symtab[0]);
  const char* strings = (char*)g_file + g_symtab[2];
  for (u32 i = 0; i < g_symtab[1]; ++i)
    if ((n[i].type & 0x0e) == 0x0e && !(n[i].type & 0xe0) && !strcmp(strings + n[i].name, name))
      return n[i].value | (n[i].desc & 8 ? 1 : 0);
  return 0;
}

static void* mr_getsectiondata(const void* header, const char* segment, const char* section, u32* size) {
  const u32* h = (const u32*)g_file;
  const u32* c = h + 7;
  for (u32 i = 0; i < h[4]; ++i, c = (const u32*)((const char*)c + c[1]))
    if (c[0] == 1)
      for (u32 s = 0; s < c[12]; ++s) {
        const u32* x = c + 14 + 17 * s;
        if (!strncmp((char*)x, section, 16) && !strncmp((char*)x + 16, segment, 16)) {
          *size = x[9];
          return (void*)x[8];
        }
      }
  *size = 0;
  return 0;
}
static const void* mr__dyld_get_image_header(u32 i) { return i ? 0 : (void*)g_text_base; }
static const char* mr__dyld_get_image_name(u32 i) { return i ? 0 : g_path; }
static int mr__NSGetExecutablePath(char* b, u32* n) {
  if (*n < strlen(g_path) + 1) return -1;
  strcpy(b, g_path);
  return 0;
}

extern int __xpg_strerror_r(int, char*, size_t);
static void* mr_dlsym(void* h, const char* name);
static FILE *g_stdin, *g_stdout, *g_stderr;
static u32 g_guard = 0x5ca1ab1e, g_task_self = 0x103, g_page = 4096, g_block_class[64], g_string_class[64];
static char** g_environ;

struct Symbol { const char* name; void* at; int direct; };
#define G(n) {#n, (void*)n, 0}                 // glibc's, by the aligning thunk
#define L(n) {#n, (void*)n, 1}                 // glibc's that need no alignment; data
#define M(n) {#n, (void*)mr_##n, 0}            // this file's
#define P(n) {#n, (void*)mr_##n, 1}            // this file's, of printf's kind
#define V(n, v) {#n, (void*)(v), 1}            // data
#define R(n, f) {#n, (void*)(f), 0}
static const struct Symbol kSymbols[] = {
    L(memcpy), L(memmove), L(memset), L(memcmp), L(memchr), L(strlen), L(strcmp), L(strcpy), L(strncmp), L(strchr),
    L(strrchr), L(strcat), L(strncpy), L(strncat), L(strstr), L(wcslen), L(wmemchr), M(memset_pattern16),
    P(printf), P(fprintf), P(sprintf), P(snprintf), P(snprintf_l), P(asprintf), P(asprintf_l), M(vprintf), M(vfprintf),
    M(vsnprintf), G(sscanf), G(puts), G(putchar), G(fputc), G(fputs), G(fwrite), G(fread), G(fopen), G(fclose), G(fflush),
    G(fseek), G(ftell), M(fseeko), M(ftello), G(feof), G(ferror), G(fgets), G(fileno), G(fdopen), G(getc), G(ungetc),
    G(rewind), G(setbuf), G(setvbuf), G(tmpfile), G(getwc), G(ungetwc), G(fputwc), G(close), G(read), G(write), G(writev),
    G(dup), G(dup2), G(pipe), G(poll), G(chdir), G(getcwd), G(mkdir), G(rmdir), G(unlink), G(umask), G(fsync), G(fchmod),
    R(fcntl, fcntl64), M(open), M(stat), M(fstat), M(lseek), M(pread), M(mmap), G(munmap), G(mprotect), M(madvise), M(posix_madvise),
    M(vm_map), M(malloc), M(calloc), M(realloc), M(free), M(malloc_size), M(posix_memalign), M(malloc_default_zone),
    R(malloc_default_purgeable_zone, mr_malloc_default_zone), M(malloc_get_all_zones), M(malloc_zone_register),
    M(malloc_zone_unregister), G(abort), G(exit), G(_exit), G(getenv), G(setenv), G(unsetenv), G(getpid), G(geteuid),
    G(kill), G(fork), G(execvp), G(waitpid), G(socket), G(connect), G(send), G(recv), G(select), G(sched_yield), G(usleep),
    G(atoi), G(strtol), G(strtoul), G(strtoll), G(strtoull), G(strtod), G(strtof), R(strtod_l, strtod), R(strtof_l, strtof),
    R(strtold_l, strtod), G(strerror), R(strerror_r, __xpg_strerror_r), G(strftime), M(strftime_l), G(setlocale), G(div),
    M(qsort), G(arc4random_buf), G(mbrlen), R(mbrlen_l, mbrlen), R(mbrtowc_l, mbrtowc), R(mbsnrtowcs_l, mbsnrtowcs),
    R(mbsrtowcs_l, mbsrtowcs), R(mbtowc_l, mbtowc), R(wcrtomb_l, wcrtomb), R(wcsnrtombs_l, wcsnrtombs),
    M(newlocale), R(freelocale, mr_zero), {"___mb_cur_max_l", mr___mb_cur_max_l}, M(__maskrune), R(__tolower, tolower), R(__toupper, toupper),
    M(catopen), M(catgets), R(catclose, mr_zero), G(asin), G(atan), G(atan2), G(ceil), G(ceilf), G(cos), G(exp), G(exp2),
    G(expf), G(floor), G(floorf), G(fmod), G(frexp), G(ldexp), G(log), G(log2), G(lrint), G(modf), G(modff), G(nearbyint),
    G(nearbyintf), G(nextafter), G(nextafterf), G(pow), G(powf), G(round), G(sin), G(tan), G(tanh), G(tanhf), G(trunc),
    G(truncf), G(roundf), G(sinf), G(cosf), G(logf), G(sqrt), G(fmodf), G(cbrt), G(exp10), G(log10), G(sinh), G(cosh), G(acos),
    R(__exp10, exp10), R(feclearexcept, mr_zero), R(feraiseexcept, mr_zero), R(__math_errhandling, mr_two), M(__error), M(gettimeofday), M(time), M(gmtime),
    {"realpath$DARWIN_EXTSN", realpath}, M(localtime), M(localtime_r), M(gmtime_r), M(mktime), M(nanosleep), G(tzset), V(tzname, tzname), M(mach_absolute_time),
    M(mach_timebase_info), M(thread_info), M(sysctlbyname), M(sysctl), M(sysconf), M(uname), M(getrlimit), M(getrusage),
    M(getprogname), M(mach_error_string), R(sigaction, mr_zero), R(signal, mr_zero), R(pthread_sigmask, mr_zero),
    R(pthread_kill, mr_zero), R(sys_icache_invalidate, mr_zero), R(thread_policy_set, mr_zero), R(thread_policy_get, mr_zero), R(task_policy_set, mr_zero),
    R(backtrace, mr_zero), R(backtrace_symbols, mr_zero), R(backtrace_symbols_fd, mr_zero),
    R(__darwin_check_fd_set_overflow, mr_one), M(pthread_mutex_init), M(pthread_mutex_destroy), M(pthread_mutex_lock),
    M(pthread_mutex_trylock), M(pthread_mutex_unlock), M(pthread_mutexattr_init), M(pthread_mutexattr_settype),
    R(pthread_mutexattr_setprotocol, mr_zero), R(pthread_mutexattr_destroy, mr_zero), M(pthread_cond_init), M(pthread_cond_destroy),
    M(pthread_cond_signal), M(pthread_cond_broadcast), M(pthread_cond_wait), M(pthread_cond_timedwait),
    M(pthread_cond_timedwait_relative_np), M(pthread_attr_init), R(pthread_attr_destroy, mr_zero), M(pthread_attr_setstacksize),
    M(pthread_attr_setdetachstate), M(pthread_create), G(pthread_join), G(pthread_detach), L(pthread_self), G(pthread_exit), M(pthread_key_create),
    G(pthread_key_delete), L(pthread_getspecific), G(pthread_setspecific), M(pthread_once), M(pthread_mach_thread_np),
    M(pthread_threadid_np), M(pthread_get_stackaddr_np), M(pthread_get_stacksize_np), R(pthread_getname_np, mr_zero),
    R(pthread_setname_np, mr_zero), R(pthread_getschedparam, mr_zero), R(pthread_setschedparam, mr_zero), M(semaphore_create), M(semaphore_destroy),
    M(semaphore_signal), M(semaphore_wait), M(semaphore_timedwait), M(dispatch_semaphore_create), M(dispatch_semaphore_wait),
    M(dispatch_semaphore_signal), R(dispatch_release, mr_zero), M(dispatch_once), M(thread_switch), M(OSSpinLockLock),
    M(OSSpinLockUnlock), M(OSSpinLockTry), M(__cxa_atexit), M(atexit), M(__stack_chk_fail), M(getsectiondata), M(_dyld_get_image_header),
    M(_dyld_get_image_name), R(_dyld_get_image_vmaddr_slide, mr_zero), R(_dyld_image_count, mr_one), M(_NSGetExecutablePath),
    M(dlsym), R(dlopen, mr_zero), R(dlclose, mr_zero), R(dladdr, mr_zero), R(objc_msgSend, mr_zero), R(objc_msgSend_stret, mr_zero), R(objc_autoreleasePoolPush, mr_zero),
    R(objc_autoreleasePoolPop, mr_zero), R(objc_release, mr_zero), R(objc_retain, mr_zero), R(object_getClass, mr_zero),
    R(class_addMethod, mr_zero), R(_Unwind_SjLj_Register, mr_zero), R(_Unwind_SjLj_Unregister, mr_zero), R(dyld_stub_binder, mr_zero),
    V(__stack_chk_guard, &g_guard), V(mach_task_self_, &g_task_self), V(vm_page_size, &g_page), V(__stdinp, &g_stdin),
    V(__stdoutp, &g_stdout), V(__stderrp, &g_stderr), V(_DefaultRuneLocale, g_rune), V(_NSConcreteGlobalBlock, g_block_class),
    V(_NSConcreteStackBlock, g_block_class), V(__CFConstantStringClassReference, g_string_class), V(environ, &g_environ),
};

// |name| as the program has it, with its underscore.
static void* Import(const char* name, int weak) {
  static struct { char name[96]; void* at; } known[1024];
  static unsigned count;
  for (unsigned i = 0; i < count; ++i)
    if (!strcmp(known[i].name, name)) return known[i].at;
  void* at = 0;
  const char* plain = name[0] == '_' ? name + 1 : name;
  for (size_t i = 0; i < sizeof(kSymbols) / sizeof(*kSymbols); ++i)
    if (!strcmp(kSymbols[i].name, plain)) {
      at = kSymbols[i].direct ? kSymbols[i].at : AlignedThunk(kSymbols[i].at);
      break;
    }
  if (!at) at = (void*)OwnSymbol(name);
  if (!at && (strstr(name, "OBJC_CLASS_$_") || strstr(name, "OBJC_METACLASS_$_"))) at = calloc(1, 256);
  if (!at) {
    if (g_log) fprintf(stderr, "machorun: no %s%s\n", name, weak ? " (weak)" : "");
    if (!weak) {
      u32* t = NewThunk(4);
      t[0] = 0xe59f0004;  // ldr r0, [pc, #4]
      t[1] = 0xe51ff004;  // ldr pc, [pc, #-4]
      t[2] = (u32)Missing;
      t[3] = (u32)strdup(name);
      at = t;
    }
  }
  if (count < 1024 && strlen(name) < 96) {
    strcpy(known[count].name, name);
    known[count++].at = at;
  }
  return at;
}
static void* mr_dlsym(void* h, const char* name) {
  char n[128];
  snprintf(n, sizeof(n), "_%s", name);
  static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  pthread_mutex_lock(&lock);
  void* r = Import(n, 1);
  pthread_mutex_unlock(&lock);
  return r;
}

static u32 Uleb(const uint8_t** p) {
  u32 v = 0, s = 0;
  uint8_t b;
  do {
    b = *(*p)++;
    if (s < 32) v |= (u32)(b & 0x7f) << s;
    s += 7;
  } while (b & 0x80);
  return v;
}
static int32_t Sleb(const uint8_t** p) {
  int32_t v = 0; u32 s = 0;
  uint8_t b;
  do {
    b = *(*p)++;
    v |= (int32_t)(b & 0x7f) << s;
    s += 7;
  } while (b & 0x80);
  if (s < 32 && (b & 0x40)) v |= -(1 << s);
  return v;
}

static void Bind(const uint8_t* p, u32 size, int kind) {  // 0 bind, 1 weak, 2 lazy
  const uint8_t* end = p + size;
  const char* name = "";
  int flags = 0;
  int32_t addend = 0;
  u32 at = 0;
#define DO_BIND()                                                            \
  do {                                                                       \
    void* v = kind == 1 ? (void*)OwnSymbol(name) : Import(name, flags & 1);  \
    if (v || kind != 1) *(u32*)at = v ? (u32)v + addend : 0;                 \
    at += 4;                                                                 \
  } while (0)
  while (p < end) {
    uint8_t op = *p & 0xf0, imm = *p & 0x0f;
    ++p;
    switch (op) {
      case 0x00: if (kind != 2) return; break;
      case 0x10: case 0x30: break;
      case 0x20: Uleb(&p); break;
      case 0x40: flags = imm; name = (const char*)p; p += strlen(name) + 1; break;
      case 0x50: break;
      case 0x60: addend = Sleb(&p); break;
      case 0x70: at = g_segments[imm].at + Uleb(&p); break;
      case 0x80: at += Uleb(&p); break;
      case 0x90: DO_BIND(); break;
      case 0xa0: DO_BIND(); at += Uleb(&p); break;
      case 0xb0: DO_BIND(); at += imm * 4; break;
      case 0xc0: {
        u32 n = Uleb(&p), skip = Uleb(&p);
        while (n--) { DO_BIND(); at += skip; }
        break;
      }
      default: fprintf(stderr, "machorun: bind opcode %02x\n", op); _exit(97);
    }
  }
}

static void Crashed(int sig, siginfo_t* info, void* context) {
  static int again;
  mcontext_t* m = &((ucontext_t*)context)->uc_mcontext;
  if (again++) _exit(96);
  fprintf(stderr, "\nmachorun: signal %d at address %p, pc %08lx lr %08lx sp %08lx\n", sig, info->si_addr, m->arm_pc,
          m->arm_lr, m->arm_sp);
  fprintf(stderr, "  r0 %08lx r1 %08lx r2 %08lx r3 %08lx r4 %08lx r5 %08lx r6 %08lx\n  r7 %08lx r8 %08lx r9 %08lx r10 %08lx "
          "r11 %08lx r12 %08lx cpsr %08lx\n", m->arm_r0, m->arm_r1, m->arm_r2, m->arm_r3, m->arm_r4, m->arm_r5, m->arm_r6,
          m->arm_r7, m->arm_r8, m->arm_r9, m->arm_r10, m->arm_fp, m->arm_ip, m->arm_cpsr);
  u32* f = (u32*)m->arm_r7;  // iOS's frame pointer
  for (int i = 0; i < 24 && (u32)f > m->arm_sp && !((u32)f & 3) && (u32)f < m->arm_sp + (1 << 20); ++i) {
    fprintf(stderr, "  frame %08x\n", f[1]);
    if ((u32*)f[0] <= f) break;
    f = (u32*)f[0];
  }
  _exit(128 + sig);
}

static int g_argc;
static char** g_argv;
static u32 g_entry, g_main;

static void* Main(void* unused) {
  const u32* h = (const u32*)g_file;
  const u32* c = h + 7;
  char* apple[2] = {(char*)g_path, 0};
  for (u32 i = 0; i < h[4]; ++i, c = (const u32*)((const char*)c + c[1]))
    if (c[0] == 1)
      for (u32 s = 0; s < c[12]; ++s) {
        const u32* x = c + 14 + 17 * s;
        if ((x[14] & 0xff) == 9)  // S_MOD_INIT_FUNC_POINTERS
          for (u32 k = 0; k < x[9] / 4; ++k)
            ((void (*)(int, char**, char**, char**, void*))((u32*)x[8])[k])(g_argc, g_argv, g_environ, apple, 0);
      }
  if (g_main) exit(((int (*)(int, char**, char**, char**))Callback((void*)g_main))(g_argc, g_argv, g_environ, apple));
  int envs = 0;
  while (g_environ[envs]) ++envs;
  u32 n = 1 + g_argc + 1 + envs + 1 + 2;
  u32* top = alloca((n + 2) * 4);
  u32* p = top;
  if (g_log) fprintf(stderr, "machorun: %d arguments, %s\n", g_argc, g_argv[0]);
  *p++ = g_argc;
  for (int i = 0; i < g_argc; ++i) *p++ = (u32)g_argv[i];
  *p++ = 0;
  for (int i = 0; i < envs; ++i) *p++ = (u32)g_environ[i];
  *p++ = 0;
  *p++ = (u32)g_path;
  *p++ = 0;
  __asm__ volatile("mov r7, #0\n mov sp, %0\n bx %1" : : "r"(top), "r"(g_entry) : "r7", "memory");
  __builtin_unreachable();
}

int main(int argc, char** argv, char** envp) {
  if (argc < 2) { fprintf(stderr, "machorun PROGRAM ARGUMENTS...\n"); return 2; }
  g_log = !!getenv("MACHORUN_LOG");
  g_path = argv[1];
  g_argc = argc - 1;
  g_argv = argv + 1;
  g_environ = envp;
  g_stdin = stdin; g_stdout = stdout; g_stderr = stderr;
  FillRunes();
  g_system_zone = (struct Zone){.size = SystemSize, .malloc = SystemMalloc, .calloc = SystemCalloc, .valloc = SystemValloc,
      .free = SystemFree, .realloc = SystemRealloc, .destroy = SystemDestroy, .name = "system", .version = 8, .memalign = SystemMemalign,
      .free_definite_size = SystemFreeDefinite, .pressure_relief = SystemRelief};
  static u32 introspect[16];
  for (int i = 0; i < 16; ++i) introspect[i] = (u32)mr_zero;
  g_system_zone.introspect = introspect;
  g_zones[g_zone_count++] = &g_system_zone;

  int fd = open(argv[1], O_RDONLY);
  struct stat st;
  if (fd < 0 || fstat(fd, &st)) { perror(argv[1]); return 1; }
  g_file = mmap(0, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
  const u32* h = (const u32*)g_file;
  if (h[0] != 0xfeedface || h[1] != 12) { fprintf(stderr, "machorun: no 32-bit ARM Mach-O\n"); return 1; }
  const u32* info = 0;
  const u32* c = h + 7;
  for (u32 i = 0; i < h[4]; ++i, c = (const u32*)((const char*)c + c[1])) {
    if (c[0] == 1) {
      struct Segment* s = &g_segments[g_segment_count++];
      memcpy(s->name, c + 2, 16);
      s->at = c[6]; s->size = c[7]; s->off = c[8]; s->filesize = c[9]; s->prot = c[11];
      if (!s->prot) continue;  // __PAGEZERO
      if (!strcmp(s->name, "__TEXT")) g_text_base = s->at;
      void* m = mmap((void*)s->at, (s->size + 4095) & ~4095, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
      if (m != (void*)s->at) { perror("machorun: mmap"); return 1; }
      memcpy(m, g_file + s->off, s->filesize);
    } else if (c[0] == 2) {
      g_symtab = c + 2;
    } else if ((c[0] & 0x7fffffff) == 0x22) {
      info = c;
    } else if (c[0] == 5) {  // LC_UNIXTHREAD
      g_entry = c[4 + 15];
    } else if (c[0] == 0x80000028) {  // LC_MAIN
      g_main = g_text_base + c[2];
    }
  }
  Bind(g_file + info[4], info[5], 0);
  Bind(g_file + info[6], info[7], 1);
  Bind(g_file + info[8], info[9], 2);
  for (unsigned i = 0; i < g_segment_count; ++i)
    if (g_segments[i].prot)
      mprotect((void*)g_segments[i].at, (g_segments[i].size + 4095) & ~4095, g_segments[i].prot & 7);

  struct sigaction sa = {.sa_sigaction = Crashed, .sa_flags = SA_SIGINFO | SA_ONSTACK};
  static char stack[1 << 16];
  stack_t ss = {.ss_sp = stack, .ss_size = sizeof(stack)};
  sigaltstack(&ss, 0);
  int signals[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT};
  for (int i = 0; i < 6; ++i) sigaction(signals[i], &sa, 0);
  pthread_attr_t a;
  pthread_attr_init(&a);
  pthread_attr_setstacksize(&a, 8 << 20);
  pthread_t t;
  if (pthread_create(&t, &a, Main, 0)) { perror("machorun: thread"); return 1; }
  pthread_join(t, 0);
  return 0;
}
