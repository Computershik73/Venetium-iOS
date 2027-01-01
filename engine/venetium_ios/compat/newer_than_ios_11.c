// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// What the 64-bit engine, linked for iOS 11, asks of the system without a
// question and iOS 11 and 12 lack. (The 32-bit one has all of this, and more, in
// libsystem.c.) Without it .26 and .27 closed within seconds of their start
// there: an iPhone 6 with iOS 12.5.8. They had run on iOS 14 only.

#include <dlfcn.h>
#include <os/lock.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/sysctl.h>

#define VI_HIDDEN __attribute__((visibility("hidden")))

// --- memory (iOS 13) -----------------------------------------------------------
// libc++ calls it for every `new` of an over-aligned type. A weak import, it was
// null: the first such `new` was the end.

VI_HIDDEN void* aligned_alloc(size_t alignment, size_t size) {
  void* p = NULL;
  if (alignment < sizeof(void*)) {
    alignment = sizeof(void*);
  }
  return posix_memalign(&p, alignment, size) == 0 ? p : NULL;
}

// --- os_unfair_lock's options (the second is iOS 13's) ---------------------------
// PartitionAlloc asks for both, and an iOS that does not know one ends the process
// ("BUG IN CLIENT OF LIBPLATFORM: Invalid options") as soon as two threads want
// one lock: see libsystem.c, where Arthur Fontana found it for iOS 10.

enum { kDataSynchronization = 0x10000, kAdaptiveSpin = 0x40000 };

static uint32_t g_options = kDataSynchronization;
static void (*g_lock_with_options)(os_unfair_lock_t, uint32_t);

__attribute__((constructor)) static void FindLock(void) {
  char release[32] = "";
  size_t size = sizeof(release) - 1;
  if (sysctlbyname("kern.osrelease", release, &size, NULL, 0) == 0 &&
      atoi(release) >= 19) {
    g_options |= kAdaptiveSpin;
  }
  // (Hidden, the function below is not what is found.)
  g_lock_with_options = (void (*)(os_unfair_lock_t, uint32_t))dlsym(
      RTLD_DEFAULT, "os_unfair_lock_lock_with_options");
}

VI_HIDDEN void os_unfair_lock_lock_with_options(os_unfair_lock_t lock,
                                                uint32_t options) {
  if (g_lock_with_options) {
    g_lock_with_options(lock, options & g_options);
  } else {
    os_unfair_lock_lock(lock);
  }
}

// --- signposts (iOS 12) ----------------------------------------------------------
// None enabled, and nothing emitted.

VI_HIDDEN bool os_signpost_enabled(void* log) {
  return false;
}

VI_HIDDEN uint64_t os_signpost_id_generate(void* log) {
  return 0;
}

VI_HIDDEN void _os_signpost_emit_with_name_impl(void* dso,
                                                void* log,
                                                uint8_t type,
                                                uint64_t id,
                                                const char* name,
                                                const char* format,
                                                uint8_t* buffer,
                                                uint32_t size) {}
