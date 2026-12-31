// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The libSystem functions iOS 5 lacks that the engine's code (base, libc++,
// BoringSSL, PartitionAlloc) calls.
//
// The engine is compiled for iOS 9 (see ios_emulated_tls). Of what came after
// iOS 5, the compiler makes a weak reference only to what came after 9
// (clock_gettime, os_unfair_lock, aligned_alloc), and the code calls those
// without asking; the rest is a plain reference, which dyld refuses to start
// the program over. Each is defined here instead, hidden, so the engine's
// references bind to it: it calls the system's own where the system has one
// (found by name at the first call; this one is not exported, so the name
// finds the system's) and does the same with what iOS 5 has otherwise.

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#include <dirent.h>
#include <libkern/OSAtomic.h>

#include "venetium_ios/compat/compat.h"

// --- time (iOS 10) -------------------------------------------------------------
// libc++'s clocks and base's.

VI_HIDDEN int clock_gettime(clockid_t clock, struct timespec* ts) {
  VI_SYSTEM(clock_gettime);
  if (real_) {
    return real_(clock, ts);
  }
  switch (clock) {
    case CLOCK_REALTIME: {
      struct timeval tv;
      gettimeofday(&tv, NULL);
      ts->tv_sec = tv.tv_sec;
      ts->tv_nsec = tv.tv_usec * 1000;
      return 0;
    }
    case CLOCK_MONOTONIC:
    case CLOCK_MONOTONIC_RAW:
    case CLOCK_MONOTONIC_RAW_APPROX:
    case CLOCK_UPTIME_RAW:
    case CLOCK_UPTIME_RAW_APPROX: {
      // mach_absolute_time stops while the device sleeps, as UPTIME does;
      // for MONOTONIC (which goes on) it is the closest iOS 5 has.
      static mach_timebase_info_data_t timebase;
      if (timebase.denom == 0) {
        mach_timebase_info(&timebase);
      }
      unsigned long long ns =
          mach_absolute_time() * timebase.numer / timebase.denom;
      ts->tv_sec = (time_t)(ns / 1000000000ull);
      ts->tv_nsec = (long)(ns % 1000000000ull);
      return 0;
    }
    case CLOCK_THREAD_CPUTIME_ID: {
      // (perfetto's thread time.)
      thread_basic_info_data_t info;
      mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
      if (thread_info(pthread_mach_thread_np(pthread_self()),
                      THREAD_BASIC_INFO, (thread_info_t)&info,
                      &count) != KERN_SUCCESS) {
        errno = EINVAL;
        return -1;
      }
      long long us =
          (long long)info.user_time.seconds * 1000000 +
          info.user_time.microseconds +
          (long long)info.system_time.seconds * 1000000 +
          info.system_time.microseconds;
      ts->tv_sec = (time_t)(us / 1000000);
      ts->tv_nsec = (long)(us % 1000000) * 1000;
      return 0;
    }
    case CLOCK_PROCESS_CPUTIME_ID: {
      struct rusage usage;
      if (getrusage(RUSAGE_SELF, &usage) != 0) {
        return -1;
      }
      long long us = (long long)usage.ru_utime.tv_sec * 1000000 +
                     usage.ru_utime.tv_usec +
                     (long long)usage.ru_stime.tv_sec * 1000000 +
                     usage.ru_stime.tv_usec;
      ts->tv_sec = (time_t)(us / 1000000);
      ts->tv_nsec = (long)(us % 1000000) * 1000;
      return 0;
    }
    default:
      errno = EINVAL;
      return -1;
  }
}

VI_HIDDEN unsigned long long clock_gettime_nsec_np(clockid_t clock) {
  struct timespec ts;
  if (clock_gettime(clock, &ts) != 0) {
    return 0;
  }
  return (unsigned long long)ts.tv_sec * 1000000000ull + ts.tv_nsec;
}

// --- memory (iOS 13) -----------------------------------------------------------

VI_HIDDEN void* aligned_alloc(size_t alignment, size_t size) {
  void* p = NULL;
  if (alignment < sizeof(void*)) {
    alignment = sizeof(void*);
  }
  if (posix_memalign(&p, alignment, size) != 0) {
    return NULL;
  }
  return p;
}

// --- os_unfair_lock (iOS 10) -----------------------------------------------------
// base's locks and PartitionAlloc's. In the same 32 bits, a lock whose
// waiters look on for the few microseconds most locks are held, where there
// is a second CPU for the holder, and then sleep on a semaphore until it is
// released. (It was an OSSpinLock, which iOS 5 has: its waiters give their
// time slice away and look again a millisecond or more later.) Whoever comes
// first takes a released lock, which is the quickest way for all, but one
// who has been woken in vain is handed it the next time. The
// system's own (iOS 10) are looked up by the image's initializer, while the
// process has one thread and holds no lock: not at a lock's first use, where
// dlsym's malloc came back to the same lock (PartitionAlloc's), and a lock
// taken one way could be released the other.

typedef struct {
  unsigned int opaque;
} vi_unfair_lock;

// A lock's states.
enum {
  kFree = 0,
  kHeld = 1,
  kAwaited = 2,  // held, and somebody may be asleep over it
};

// Who sleeps, in lists by the lock's address. The entries are static, each
// with a semaphore for good: a lock may be malloc's.
struct vi_waiter {
  const vi_unfair_lock* lock;
  struct vi_waiter* next;
  semaphore_t semaphore;
  bool woken;   // in vain, before
  bool handed;  // woken with the lock in hand
};

enum { kWaiters = 128, kLists = 32 };
static struct vi_waiter g_waiters[kWaiters];
static struct vi_waiter* g_idle_waiters;
static int g_waiters_used;
static OSSpinLock g_idle_lock;

static struct {
  OSSpinLock lock;
  struct vi_waiter* first;
  struct vi_waiter** last;
} g_lists[kLists];

static int g_looks;  // before a sleep; none where there is one CPU

static __typeof__(&g_lists[0]) ListOf(const vi_unfair_lock* lock) {
  uintptr_t address = (uintptr_t)lock;
  return &g_lists[((address >> 2) ^ (address >> 9)) % kLists];
}

static struct vi_waiter* TakeWaiter(void) {
  OSSpinLockLock(&g_idle_lock);
  struct vi_waiter* waiter = g_idle_waiters;
  if (waiter) {
    g_idle_waiters = waiter->next;
  } else if (g_waiters_used < kWaiters) {
    waiter = &g_waiters[g_waiters_used++];
  }
  OSSpinLockUnlock(&g_idle_lock);
  if (waiter && !waiter->semaphore &&
      semaphore_create(mach_task_self(), &waiter->semaphore, SYNC_POLICY_FIFO,
                       0) != KERN_SUCCESS) {
    waiter->semaphore = MACH_PORT_NULL;
  }
  return waiter;
}

static void ReturnWaiter(struct vi_waiter* waiter) {
  OSSpinLockLock(&g_idle_lock);
  waiter->next = g_idle_waiters;
  g_idle_waiters = waiter;
  OSSpinLockUnlock(&g_idle_lock);
}

// The app's thread that comes after all others, while there is one (compat.h).
// Whoever sleeps over a lock lends it a place among the others for that time: it
// may be the one that holds the lock, and it would not come to release it as
// long as any other thread has something to do.
static thread_t g_last_thread;
static int g_last_importance;
static int g_lenders;
static OSSpinLock g_lending;

static void SetImportance(thread_t thread, integer_t importance) {
  thread_precedence_policy_data_t policy = {importance};
  thread_policy_set(thread, THREAD_PRECEDENCE_POLICY, (thread_policy_t)&policy,
                    THREAD_PRECEDENCE_POLICY_COUNT);
}

VI_HIDDEN void vi_set_last_thread(thread_t thread, int importance) {
  OSSpinLockLock(&g_lending);
  g_last_importance = importance;
  __atomic_store_n(&g_last_thread, thread, __ATOMIC_RELAXED);
  if (thread && g_lenders == 0) {
    SetImportance(thread, importance);
  }
  OSSpinLockUnlock(&g_lending);
}

static bool Lend(void) {
  const thread_t last = __atomic_load_n(&g_last_thread, __ATOMIC_RELAXED);
  if (!last || last == pthread_mach_thread_np(pthread_self())) {
    return false;
  }
  OSSpinLockLock(&g_lending);
  if (g_lenders++ == 0 && g_last_thread) {
    SetImportance(g_last_thread, 0);
  }
  OSSpinLockUnlock(&g_lending);
  return true;
}

static void TakeBack(void) {
  OSSpinLockLock(&g_lending);
  if (--g_lenders == 0 && g_last_thread) {
    SetImportance(g_last_thread, g_last_importance);
  }
  OSSpinLockUnlock(&g_lending);
}

// Sleeps until the lock is released, unless it is no longer awaited. True if
// it was handed over.
static bool SleepOver(const vi_unfair_lock* lock, bool woken) {
  struct vi_waiter* waiter = TakeWaiter();
  if (!waiter || !waiter->semaphore) {
    if (waiter) {
      ReturnWaiter(waiter);
    }
    thread_switch(MACH_PORT_NULL, SWITCH_OPTION_WAIT, 1);
    return false;
  }
  waiter->lock = lock;
  waiter->next = NULL;
  waiter->woken = woken;
  waiter->handed = false;
  __typeof__(&g_lists[0]) list = ListOf(lock);
  OSSpinLockLock(&list->lock);
  bool sleep = __atomic_load_n(&lock->opaque, __ATOMIC_RELAXED) == kAwaited;
  if (sleep) {
    if (list->first) {
      *list->last = waiter;
    } else {
      list->first = waiter;
    }
    list->last = &waiter->next;
  }
  OSSpinLockUnlock(&list->lock);
  if (sleep) {
    const bool lent = Lend();
    while (semaphore_wait(waiter->semaphore) == KERN_ABORTED) {
    }
    __atomic_thread_fence(__ATOMIC_ACQUIRE);
    if (lent) {
      TakeBack();
    }
  }
  bool handed = waiter->handed;
  ReturnWaiter(waiter);
  return handed;
}

// Releases an awaited lock and wakes who has slept longest over it. (Once it
// is free only its address is used: the lock itself may be gone.)
static __attribute__((noinline)) void UnlockAwaited(vi_unfair_lock* lock) {
  __typeof__(&g_lists[0]) list = ListOf(lock);
  OSSpinLockLock(&list->lock);
  struct vi_waiter** link = &list->first;
  while (*link && (*link)->lock != lock) {
    link = &(*link)->next;
  }
  struct vi_waiter* waiter = *link;
  if (waiter) {
    *link = waiter->next;
    if (!waiter->next) {
      list->last = link;
    }
  }
  if (waiter && waiter->woken) {
    waiter->handed = true;
  } else {
    __atomic_store_n(&lock->opaque, kFree, __ATOMIC_RELEASE);
  }
  OSSpinLockUnlock(&list->lock);
  if (waiter) {
    semaphore_signal(waiter->semaphore);
  }
}

static inline bool Take(vi_unfair_lock* lock, unsigned int state) {
  unsigned int free = kFree;
  return __atomic_compare_exchange_n(&lock->opaque, &free, state, false,
                                     __ATOMIC_ACQUIRE, __ATOMIC_RELAXED);
}

static bool LookOn(vi_unfair_lock* lock, unsigned int state) {
  for (int i = g_looks; i > 0; --i) {
    if (__atomic_load_n(&lock->opaque, __ATOMIC_RELAXED) == kFree &&
        Take(lock, state)) {
      return true;
    }
#if defined(__arm__) || defined(__aarch64__)
    __asm__ volatile("yield");
#endif
  }
  return false;
}

static __attribute__((noinline)) void LockContended(vi_unfair_lock* lock) {
  if (LookOn(lock, kHeld)) {
    return;
  }
  // (From here on it is taken as awaited: others may be asleep over it.)
  bool woken = false;
  while (__atomic_exchange_n(&lock->opaque, kAwaited, __ATOMIC_ACQUIRE) !=
         kFree) {
    if (SleepOver(lock, woken) || LookOn(lock, kAwaited)) {
      return;
    }
    woken = true;
  }
}

static inline void Lock(vi_unfair_lock* lock) {
  if (!Take(lock, kHeld)) {
    LockContended(lock);
  }
}

// What may be asked of the system's own lock (libplatform's lock_private.h):
// PartitionAlloc asks for both. The second is iOS 13's (Darwin 19), and an iOS
// that does not know an option ends the process for it ("BUG IN CLIENT OF
// LIBPLATFORM: Invalid options") as soon as two threads want one lock: on iOS 10
// that was within the first second of every start, up to 150.7871.222.23. (Found
// by Arthur Fontana, issue 10.)
enum { kDataSynchronization = 0x10000, kAdaptiveSpin = 0x40000 };

static unsigned int g_unfair_options = kDataSynchronization;
static void (*g_unfair_lock)(vi_unfair_lock*);
static void (*g_unfair_lock_with_options)(vi_unfair_lock*, unsigned int);
static int (*g_unfair_trylock)(vi_unfair_lock*);
static void (*g_unfair_unlock)(vi_unfair_lock*);

__attribute__((constructor)) static void FindUnfairLock(void) {
  __typeof__(g_unfair_lock) lock = (__typeof__(g_unfair_lock))dlsym(
      RTLD_DEFAULT, "os_unfair_lock_lock");
  __typeof__(g_unfair_lock_with_options) lock_with_options =
      (__typeof__(g_unfair_lock_with_options))dlsym(
          RTLD_DEFAULT, "os_unfair_lock_lock_with_options");
  __typeof__(g_unfair_trylock) trylock = (__typeof__(g_unfair_trylock))dlsym(
      RTLD_DEFAULT, "os_unfair_lock_trylock");
  __typeof__(g_unfair_unlock) unlock = (__typeof__(g_unfair_unlock))dlsym(
      RTLD_DEFAULT, "os_unfair_lock_unlock");
  // (All or none.)
  if (lock && lock_with_options && trylock && unlock) {
    g_unfair_lock = lock;
    g_unfair_lock_with_options = lock_with_options;
    g_unfair_trylock = trylock;
    g_unfair_unlock = unlock;
    char release[32] = "";
    size_t size = sizeof(release) - 1;
    if (sysctlbyname("kern.osrelease", release, &size, NULL, 0) == 0 &&
        atoi(release) >= 19) {
      g_unfair_options |= kAdaptiveSpin;
    }
  }
  // (Some 10 microseconds.)
  g_looks = sysconf(_SC_NPROCESSORS_CONF) > 1 ? 1500 : 0;
}

VI_HIDDEN void os_unfair_lock_lock(vi_unfair_lock* lock) {
  if (g_unfair_lock) {
    g_unfair_lock(lock);
    return;
  }
  Lock(lock);
}

VI_HIDDEN void os_unfair_lock_lock_with_options(vi_unfair_lock* lock,
                                                unsigned int options) {
  if (g_unfair_lock_with_options) {
    g_unfair_lock_with_options(lock, options & g_unfair_options);
    return;
  }
  Lock(lock);
}

VI_HIDDEN int os_unfair_lock_trylock(vi_unfair_lock* lock) {
  if (g_unfair_trylock) {
    return g_unfair_trylock(lock);
  }
  return Take(lock, kHeld);
}

VI_HIDDEN void os_unfair_lock_unlock(vi_unfair_lock* lock) {
  if (g_unfair_unlock) {
    g_unfair_unlock(lock);
    return;
  }
  unsigned int held = kHeld;
  if (!__atomic_compare_exchange_n(&lock->opaque, &held, kFree, false,
                                   __ATOMIC_RELEASE, __ATOMIC_RELAXED)) {
    UnlockAwaited(lock);
  }
}

VI_HIDDEN void os_unfair_lock_assert_owner(const vi_unfair_lock* lock) {
  VI_SYSTEM(os_unfair_lock_assert_owner);
  if (real_) {
    real_(lock);
  }
}

VI_HIDDEN void os_unfair_lock_assert_not_owner(const vi_unfair_lock* lock) {
  VI_SYSTEM(os_unfair_lock_assert_not_owner);
  if (real_) {
    real_(lock);
  }
}

// --- randomness (iOS 8) ----------------------------------------------------------
// BoringSSL's and base's.

VI_HIDDEN int CCRandomGenerateBytes(void* bytes, size_t count) {
  VI_SYSTEM(CCRandomGenerateBytes);
  if (real_) {
    return real_(bytes, count);
  }
  arc4random_buf(bytes, count);
  return 0;  // kCCSuccess
}

// --- quality-of-service classes (iOS 8) -------------------------------------------
// Each of the engine's threads has one: the page's, the compositor's and the
// GPU's the highest, those of base's pool the class of the task they run.
// Before iOS 8 there are none, and what was meant for the background took
// turns with the page as its equal. What the kernel has there is a thread's
// importance, a number it adds to the priority. The highest class has more than
// any thread is made with: what composes and shows a frame works for a few
// milliseconds and has to get them at once, with a site's scripts at work on
// both cores or not. Of the same class but less urgent by some steps (base's
// SetCurrentThreadLessUrgentBy()) are what decodes a video, by 2, and the page's
// own thread, by 4: that is at 0. The other classes are below. The kernel lowers
// a thread that has had the processor for long as well (by 10 or more while it
// has a third of one and others wait), so the least important get their turns,
// and a few steps between two threads say little.

// What user-initiated, utility and background are less by, and user-interactive
// is more (vi_main.cc has others from the flags file, for trying them on a
// device; the last as 0: the page is the frames' equal). The interface's thread
// has 16.
VI_HIDDEN int vi_thread_importance[4] = {-4, -12, -20, 12};

static integer_t ImportanceOf(unsigned int qos, int priority) {
  if (qos < QOS_CLASS_BACKGROUND) {
    return 0;
  }
  if (qos >= QOS_CLASS_USER_INTERACTIVE) {
    // (|priority|: 0 to -15.)
    const integer_t importance = vi_thread_importance[3] + 3 * priority;
    return importance > 0 ? importance : 0;
  }
  return vi_thread_importance[qos >= QOS_CLASS_DEFAULT   ? 0
                              : qos >= QOS_CLASS_UTILITY ? 1
                                                         : 2];
}

VI_HIDDEN int pthread_set_qos_class_self_np(qos_class_t qos, int priority) {
  VI_SYSTEM(pthread_set_qos_class_self_np);
  if (real_) {
    // (On iOS 8 and 9 a thread of the background class gets next to no time
    // while others have work, and may hold a lock they wait for: ours, above,
    // does not lend it their class, as the system's does from iOS 10 on.)
    if (qos == QOS_CLASS_BACKGROUND && !g_unfair_lock) {
      qos = QOS_CLASS_UTILITY;
    }
    return real_(qos, priority);
  }
  SetImportance(pthread_mach_thread_np(pthread_self()),
                ImportanceOf(qos, priority));
  return 0;
}

VI_HIDDEN qos_class_t qos_class_self(void) {
  VI_SYSTEM(qos_class_self);
  if (real_) {
    return real_();
  }
  return QOS_CLASS_UNSPECIFIED;
}

// A thread that others of a higher class wait for has theirs meanwhile (V8's
// helpers before a collection, a job's threads as it is joined).
struct vi_override {
  thread_t thread;
  integer_t importance;
};

VI_HIDDEN pthread_override_t
pthread_override_qos_class_start_np(pthread_t thread,
                                    qos_class_t qos,
                                    int priority) {
  VI_SYSTEM(pthread_override_qos_class_start_np);
  if (real_) {
    return real_(thread, qos, priority);
  }
  thread_t port = pthread_mach_thread_np(thread);
  thread_precedence_policy_data_t now;
  mach_msg_type_number_t count = THREAD_PRECEDENCE_POLICY_COUNT;
  boolean_t get_default = FALSE;
  integer_t importance = ImportanceOf(qos, priority);
  if (thread_policy_get(port, THREAD_PRECEDENCE_POLICY, (thread_policy_t)&now,
                        &count, &get_default) != KERN_SUCCESS ||
      now.importance >= importance) {
    return NULL;  // base takes NULL for "no override"
  }
  struct vi_override* override = malloc(sizeof(*override));
  if (!override) {
    return NULL;
  }
  override->thread = port;
  override->importance = now.importance;
  SetImportance(port, importance);
  return (pthread_override_t)override;
}

VI_HIDDEN int pthread_override_qos_class_end_np(pthread_override_t started) {
  VI_SYSTEM(pthread_override_qos_class_end_np);
  if (real_) {
    return real_(started);
  }
  struct vi_override* override = (struct vi_override*)started;
  SetImportance(override->thread, override->importance);
  free(override);
  return 0;
}

// --- abort with a message (iOS 11) ---------------------------------------------------

VI_HIDDEN void abort_report_np(const char* format, ...) {
  char message[1024];
  va_list args;
  va_start(args, format);
  vsnprintf(message, sizeof(message), format, args);
  va_end(args);
  VI_SYSTEM(abort_report_np);
  if (real_) {
    real_("%s", message);
  }
  fprintf(stderr, "%s\n", message);
  abort();
}

// --- the *at() file functions (iOS 8) ----------------------------------------------
// base's and libc++'s directory walks. A directory descriptor's path is asked
// of the kernel (F_GETPATH, which iOS 5 has) and the call made on the joined
// path: the same result, without *at()'s guarantee against the directory
// being moved meanwhile.

static int vi_at_path(int dirfd, const char* path, char* out) {
  if (path[0] == '/' || dirfd == AT_FDCWD) {
    if (strlen(path) >= PATH_MAX) {
      errno = ENAMETOOLONG;
      return -1;
    }
    strcpy(out, path);
    return 0;
  }
  char dir[PATH_MAX];
  if (fcntl(dirfd, F_GETPATH, dir) == -1) {
    return -1;
  }
  if (snprintf(out, PATH_MAX, "%s/%s", dir, path) >= PATH_MAX) {
    errno = ENAMETOOLONG;
    return -1;
  }
  return 0;
}

VI_HIDDEN int openat(int dirfd, const char* path, int flags, ...) {
  int mode = 0;
  if (flags & O_CREAT) {
    va_list args;
    va_start(args, flags);
    mode = va_arg(args, int);
    va_end(args);
  }
  VI_SYSTEM(openat);
  if (real_) {
    return real_(dirfd, path, flags, mode);
  }
  char full[PATH_MAX];
  if (vi_at_path(dirfd, path, full) != 0) {
    return -1;
  }
  return open(full, flags, mode);
}

VI_HIDDEN int fstatat(int dirfd, const char* path, struct stat* st, int flags) {
  VI_SYSTEM(fstatat);
  if (real_) {
    return real_(dirfd, path, st, flags);
  }
  char full[PATH_MAX];
  if (vi_at_path(dirfd, path, full) != 0) {
    return -1;
  }
  return (flags & AT_SYMLINK_NOFOLLOW) ? lstat(full, st) : stat(full, st);
}

VI_HIDDEN int unlinkat(int dirfd, const char* path, int flags) {
  VI_SYSTEM(unlinkat);
  if (real_) {
    return real_(dirfd, path, flags);
  }
  char full[PATH_MAX];
  if (vi_at_path(dirfd, path, full) != 0) {
    return -1;
  }
  return (flags & AT_REMOVEDIR) ? rmdir(full) : unlink(full);
}

VI_HIDDEN int mkdirat(int dirfd, const char* path, mode_t mode) {
  VI_SYSTEM(mkdirat);
  if (real_) {
    return real_(dirfd, path, mode);
  }
  char full[PATH_MAX];
  if (vi_at_path(dirfd, path, full) != 0) {
    return -1;
  }
  return mkdir(full, mode);
}

VI_HIDDEN ssize_t readlinkat(int dirfd,
                             const char* path,
                             char* buf,
                             size_t size) {
  VI_SYSTEM(readlinkat);
  if (real_) {
    return real_(dirfd, path, buf, size);
  }
  char full[PATH_MAX];
  if (vi_at_path(dirfd, path, full) != 0) {
    return -1;
  }
  return readlink(full, buf, size);
}

VI_HIDDEN DIR* fdopendir(int fd) {
  VI_SYSTEM(fdopendir);
  if (real_) {
    return real_(fd);
  }
  char path[PATH_MAX];
  if (fcntl(fd, F_GETPATH, path) == -1) {
    return NULL;
  }
  DIR* dir = opendir(path);
  if (dir) {
    // The descriptor now belongs to the DIR, which has one of its own.
    close(fd);
  }
  return dir;
}

// --- a directory stream's descriptor ---------------------------------------------
// (A macro of the headers before it was a function.)

#undef dirfd
VI_HIDDEN int dirfd(DIR* dir) {
  VI_SYSTEM(dirfd);
  if (real_) {
    return real_(dir);
  }
  return dir->__dd_fd;
}

// --- waiting on an address (iOS 10) ----------------------------------------------
// libc++'s std::atomic wait and notify. Without it, a wait is a short sleep:
// libc++ checks the value again after every return, as after a spurious wake.

int __ulock_wait(uint32_t operation, void* addr, uint64_t value,
                 uint32_t timeout_us);
int __ulock_wake(uint32_t operation, void* addr, uint64_t wake_value);

VI_HIDDEN int __ulock_wait(uint32_t operation, void* addr, uint64_t value,
                           uint32_t timeout_us) {
  VI_SYSTEM(__ulock_wait);
  if (real_) {
    return real_(operation, addr, value, timeout_us);
  }
  usleep(timeout_us && timeout_us < 100 ? timeout_us : 100);
  return 0;
}

VI_HIDDEN int __ulock_wake(uint32_t operation, void* addr,
                           uint64_t wake_value) {
  VI_SYSTEM(__ulock_wake);
  if (real_) {
    return real_(operation, addr, wake_value);
  }
  return 0;
}

// --- guarded descriptors ------------------------------------------------------------
// net's UDP sockets guard theirs against a stray close; without the guards
// they are plain descriptors.

typedef uint64_t vi_guardid_t;
int change_fdguard_np(int fd, const vi_guardid_t* guard, unsigned guardflags,
                      const vi_guardid_t* nguard, unsigned nguardflags,
                      int* fdflagsp);
int guarded_close_np(int fd, const vi_guardid_t* guard);

VI_HIDDEN int change_fdguard_np(int fd, const vi_guardid_t* guard,
                                unsigned guardflags,
                                const vi_guardid_t* nguard,
                                unsigned nguardflags, int* fdflagsp) {
  VI_SYSTEM(change_fdguard_np);
  if (real_) {
    return real_(fd, guard, guardflags, nguard, nguardflags, fdflagsp);
  }
  return 0;
}

VI_HIDDEN int guarded_close_np(int fd, const vi_guardid_t* guard) {
  VI_SYSTEM(guarded_close_np);
  if (real_) {
    return real_(fd, guard);
  }
  return close(fd);
}

// --- memory: mapping and its page size -------------------------------------------
// V8 reserves its address space with mach_vm_map; a 32-bit process does the
// same with vm_map.

kern_return_t mach_vm_map(vm_map_t task, mach_vm_address_t* address,
                          mach_vm_size_t size, mach_vm_offset_t mask, int flags,
                          mem_entry_name_port_t object,
                          memory_object_offset_t offset, boolean_t copy,
                          vm_prot_t cur_protection, vm_prot_t max_protection,
                          vm_inherit_t inheritance);

VI_HIDDEN kern_return_t mach_vm_map(vm_map_t task, mach_vm_address_t* address,
                                    mach_vm_size_t size, mach_vm_offset_t mask,
                                    int flags, mem_entry_name_port_t object,
                                    memory_object_offset_t offset,
                                    boolean_t copy, vm_prot_t cur_protection,
                                    vm_prot_t max_protection,
                                    vm_inherit_t inheritance) {
  VI_SYSTEM(mach_vm_map);
  if (real_) {
    return real_(task, address, size, mask, flags, object, offset, copy,
                 cur_protection, max_protection, inheritance);
  }
  vm_address_t address32 = (vm_address_t)*address;
  kern_return_t result =
      vm_map(task, &address32, (vm_size_t)size, (vm_address_t)mask, flags,
             object, (vm_offset_t)offset, copy, cur_protection, max_protection,
             inheritance);
  *address = address32;
  return result;
}

// base's memory dumps (iOS 7): the kernel's page size, which a 32-bit process
// shares; set before main from the system's where it has one.
VI_HIDDEN vm_size_t vm_kernel_page_size = 4096;

__attribute__((constructor)) static void vi_kernel_page_size(void) {
  const vm_size_t* real = dlsym(RTLD_DEFAULT, "vm_kernel_page_size");
  vm_kernel_page_size = real ? *real : vm_page_size;
}

int proc_regionfilename(int pid, uint64_t address, void* buffer,
                        uint32_t buffer_size);

VI_HIDDEN int proc_regionfilename(int pid, uint64_t address, void* buffer,
                                  uint32_t buffer_size) {
  VI_SYSTEM(proc_regionfilename);
  if (real_) {
    return real_(pid, address, buffer, buffer_size);
  }
  return 0;
}

// --- os_log (iOS 10) and os objects ------------------------------------------------
// ANGLE's and TensorFlow Lite's logs, which only go to the system's log: a log
// object of this file's own, which nothing is written to. (A message's
// arguments cannot be passed on to the system's _os_log_internal, so newer
// systems do without these messages too.)

VI_HIDDEN struct { int unused; } _os_log_default;

void* _os_log_create(const char* subsystem, const char* category);
void _os_log_internal(void* dso, void* log, uint8_t type, const char* message,
                      ...);
void os_release(void* object);

VI_HIDDEN void* _os_log_create(const char* subsystem, const char* category) {
  return &_os_log_default;
}

VI_HIDDEN void _os_log_internal(void* dso, void* log, uint8_t type,
                                const char* message, ...) {}

VI_HIDDEN void os_release(void* object) {
  if (object == &_os_log_default) {
    return;
  }
  VI_SYSTEM(os_release);
  if (real_) {
    real_(object);
  }
}

// --- mach ports (iOS 7) ---------------------------------------------------------
// base's ports (a WaitableEvent's, a mojo channel's: each service the engine
// starts in its one process): a receive right of mach_port_allocate's, with
// the queue limit and send right asked for. (MPO_CONTEXT_AS_GUARD's guard iOS
// 6 has not: the port is left unguarded.)

VI_HIDDEN kern_return_t mach_port_construct(ipc_space_t task,
                                            mach_port_options_ptr_t options,
                                            mach_port_context_t context,
                                            mach_port_name_t* name) {
  VI_SYSTEM(mach_port_construct);
  if (real_) {
    return real_(task, options, context, name);
  }
  kern_return_t kr = mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, name);
  if (kr != KERN_SUCCESS) {
    return kr;
  }
  if (options->flags & MPO_QLIMIT) {
    mach_port_limits_t limits = {options->mpl.mpl_qlimit};
    kr = mach_port_set_attributes(task, *name, MACH_PORT_LIMITS_INFO,
                                  (mach_port_info_t)&limits,
                                  MACH_PORT_LIMITS_INFO_COUNT);
  }
  if (kr == KERN_SUCCESS && (options->flags & MPO_INSERT_SEND_RIGHT)) {
    kr = mach_port_insert_right(task, *name, *name, MACH_MSG_TYPE_MAKE_SEND);
  }
  if (kr != KERN_SUCCESS) {
    mach_port_mod_refs(task, *name, MACH_PORT_RIGHT_RECEIVE, -1);
    *name = MACH_PORT_NULL;
  }
  return kr;
}

// --- a dispatch queue made with its target (iOS 10) ------------------------------
// (Declared here: dispatch.h names it by its symbol, _V2's.)

void* dispatch_queue_create(const char* label, void* attr);
void dispatch_set_target_queue(void* object, void* queue);
VI_HIDDEN void* vi_dispatch_queue_create_with_target(const char* label,
                                                     void* attr,
                                                     void* target)
    __asm__("_dispatch_queue_create_with_target$V2");

VI_HIDDEN void* vi_dispatch_queue_create_with_target(const char* label,
                                                     void* attr,
                                                     void* target) {
  static void* (*real)(const char*, void*, void*);
  static int looked;
  if (!looked) {
    real = (void* (*)(const char*, void*, void*))dlsym(
        RTLD_DEFAULT, "dispatch_queue_create_with_target$V2");
    looked = 1;
  }
  if (real) {
    return real(label, attr, target);
  }
  void* queue = dispatch_queue_create(label, attr);
  if (queue && target) {
    dispatch_set_target_queue(queue, target);
  }
  return queue;
}

// --- signposts (iOS 12) -----------------------------------------------------------
// Of the log objects above (this file's own, which the system's functions do
// not take, newer systems' too): none enabled, and nothing emitted.

typedef uint64_t vi_signpost_id_t;
bool os_signpost_enabled(void* log);
vi_signpost_id_t os_signpost_id_generate(void* log);
void _os_signpost_emit_with_name_impl(void* dso, void* log, uint8_t type,
                                      vi_signpost_id_t id, const char* name,
                                      const char* format, uint8_t* buffer,
                                      uint32_t size);

VI_HIDDEN bool os_signpost_enabled(void* log) {
  return false;
}

VI_HIDDEN vi_signpost_id_t os_signpost_id_generate(void* log) {
  return 0;
}

VI_HIDDEN void _os_signpost_emit_with_name_impl(void* dso, void* log,
                                                uint8_t type,
                                                vi_signpost_id_t id,
                                                const char* name,
                                                const char* format,
                                                uint8_t* buffer,
                                                uint32_t size) {}
