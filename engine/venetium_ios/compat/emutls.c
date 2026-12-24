// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// thread_local on 32-bit ARM, a few times faster than compiler-rt's.
//
// Emulated TLS (ios_emulated_tls) calls __emutls_get_address at every use of
// a thread_local: which isolate, which heap, which task a thread has, some
// hundred thousand times while a page loads. compiler-rt's looks the
// variable's number up behind a memory barrier and asks pthread_getspecific,
// through dyld's stub, for the thread's array of variables. This one is what
// both come to: a dozen instructions that read the array from the thread's
// own memory, where pthread_getspecific would find it. Anything unusual (the
// first use of a variable, in the program or in a thread) goes to the C
// below, which does what compiler-rt's does, with its data layout.
//
// Defined in the engine itself, it is the one the linker takes; the
// archive's (tools/build-clang-builtins.sh) stays out. 64-bit builds keep
// that one.

#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "venetium_ios/compat/compat.h"

#if defined(__arm__) && defined(__thumb2__)

// What the compiler makes for each variable.
struct vi_emutls_control {
  size_t size;
  size_t align;
  uintptr_t index;  // from 1; 0 until its first use (see kIndirect)
  const void* value;  // to start with, or null for zeros
};

// A thread's variables.
struct vi_emutls_array {
  uintptr_t rounds;  // of destructors to let pass before this is freed
  uintptr_t size;
  void* data[];
};

// The destructors of thread_local objects (tlv_atexit.c) run from a key made
// after this one, which libpthread calls after it in each round: the memory
// goes in the last of Darwin's four.
enum { kRoundsToSkip = 3 };

// Set in an index when the array has to be asked of pthread_getspecific: the
// quick path takes it for an index past the array's end.
static const uintptr_t kIndirect = 0x80000000u;

static pthread_key_t g_key;
static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_mutex = PTHREAD_MUTEX_INITIALIZER;
static uintptr_t g_variables;
static uintptr_t g_index_flag;

// From the thread register to the key's value, in bytes.
VI_HIDDEN uintptr_t vi_emutls_slot;

static void Free(void* value) {
  struct vi_emutls_array* array = value;
  if (array->rounds > 0) {
    --array->rounds;
    pthread_setspecific(g_key, array);
    return;
  }
  for (uintptr_t i = 0; i < array->size; ++i) {
    free(array->data[i]);
  }
  free(array);
}

// Where libpthread keeps a thread's values, relative to the register: it
// points at them since iOS 7 and at the pthread_t they are part of before.
static bool FindSlot(void) {
  static const char marks[2];
  uintptr_t self;
  __asm__("mrc p15, 0, %0, c13, c0, 3" : "=r"(self));
  self &= ~(uintptr_t)3;
  bool found = false;
  for (uintptr_t start = 0; start <= 0x100 && !found; start += 4) {
    uintptr_t offset = start + g_key * sizeof(void*);
    void* const volatile* slot = (void* const volatile*)(self + offset);
    found = true;
    for (int i = 0; i < 4 && found; ++i) {
      pthread_setspecific(g_key, &marks[i & 1]);
      found = *slot == &marks[i & 1];
    }
    if (found) {
      vi_emutls_slot = offset;
    }
  }
  pthread_setspecific(g_key, NULL);
  return found;
}

static void Init(void) {
  if (pthread_key_create(&g_key, Free) != 0) {
    abort();
  }
  g_index_flag = FindSlot() ? 0 : kIndirect;
}

// (At load, before there is a second thread to see the slot unset.)
__attribute__((constructor)) static void InitAtLoad(void) {
  pthread_once(&g_once, Init);
}

static void* NewVariable(const struct vi_emutls_control* control) {
  size_t align = control->align;
  if (align < sizeof(void*)) {
    align = sizeof(void*);
  }
  void* object = NULL;
  if (align & (align - 1) ||
      posix_memalign(&object, align, control->size) != 0) {
    abort();
  }
  if (control->value) {
    memcpy(object, control->value, control->size);
  } else {
    memset(object, 0, control->size);
  }
  return object;
}

// The array with room for `index` variables, in blocks of 16 words.
static struct vi_emutls_array* ArrayFor(uintptr_t index) {
  struct vi_emutls_array* array = pthread_getspecific(g_key);
  if (array && index <= array->size) {
    return array;
  }
  const uintptr_t header = sizeof(*array) / sizeof(void*);
  uintptr_t size = ((index + header + 15) & ~(uintptr_t)15) - header;
  struct vi_emutls_array* larger = calloc(size + header, sizeof(void*));
  if (!larger) {
    abort();
  }
  // (Again: the allocation may have used a thread_local of its own.)
  array = pthread_getspecific(g_key);
  if (array && index <= array->size) {
    free(larger);
    return array;
  }
  larger->rounds = kRoundsToSkip;
  larger->size = size;
  if (array) {
    memcpy(larger->data, array->data, array->size * sizeof(void*));
  }
  pthread_setspecific(g_key, larger);
  free(array);
  return larger;
}

VI_HIDDEN __attribute__((used)) void* vi_emutls_slow(
    struct vi_emutls_control* control) {
  pthread_once(&g_once, Init);
  uintptr_t index = __atomic_load_n(&control->index, __ATOMIC_ACQUIRE);
  if (!index) {
    pthread_mutex_lock(&g_mutex);
    index = control->index;
    if (!index) {
      index = ++g_variables | g_index_flag;
      __atomic_store_n(&control->index, index, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&g_mutex);
  }
  index &= ~kIndirect;
  struct vi_emutls_array* array = ArrayFor(index);
  if (!array->data[index - 1]) {
    // (Asked for again after the allocation, which may use thread_locals of
    // its own and move the array.)
    void* object = NewVariable(control);
    array = ArrayFor(index);
    array->data[index - 1] = object;
  }
  return array->data[index - 1];
}

// No barrier: a thread that finds a variable in its own array put it there.
VI_HIDDEN __attribute__((naked)) void* __emutls_get_address(void* control) {
  __asm__(
      "ldr   r1, [r0, #8]            \n"  // the variable's index
      "mrc   p15, 0, r2, c13, c0, 3  \n"  // the thread's own memory
#if defined(__PIC__)
      "movw  r3, :lower16:(_vi_emutls_slot-(1f+4)) \n"
      "movt  r3, :upper16:(_vi_emutls_slot-(1f+4)) \n"
      "1:                            \n"
      "add   r3, pc                  \n"
#else
      "movw  r3, :lower16:_vi_emutls_slot \n"
      "movt  r3, :upper16:_vi_emutls_slot \n"
#endif
      "ldr   r3, [r3]                \n"
      "bic   r2, r2, #3              \n"
      "ldr   r2, [r2, r3]            \n"  // its array
      "subs  r1, r1, #1              \n"  // (0, not numbered yet: past any end)
      "cbz   r2, 2f                  \n"
      "ldr   r3, [r2, #4]            \n"
      "cmp   r1, r3                  \n"
      "bhs   2f                      \n"
      "add   r2, r2, r1, lsl #2      \n"
      "ldr   r2, [r2, #8]            \n"
      "cbz   r2, 2f                  \n"
      "mov   r0, r2                  \n"
      "bx    lr                      \n"
      "2:                            \n"
      "b.w   _vi_emutls_slow         \n");
}

#endif  // defined(__arm__) && defined(__thumb2__)
