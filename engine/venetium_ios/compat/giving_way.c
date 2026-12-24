// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Lets other programs have the processor while requests wait for the network.
//
// iOS 7 runs a program in the background with next to the lowest priority
// there is, 4, where an app's threads have 31: launchd does, unless the
// program's list of properties asks for more, and on a jailbroken device a
// VPN's or a proxy's does not. Threads with a higher priority run before it,
// always, however long they have run: while a page's scripts were at work on an
// iPhone 4's one core, the program that all of the page's connections went
// through did not run at all. The names of servers were not found within the 30
// seconds the system gives that, a connection took 13 seconds instead of 2, and
// the scripts were waiting for what these were to bring.
//
// A thread cannot have a priority below 4, and what gives the processor up
// (sched_yield()) gives it to threads of the same priority and above, or for
// moments only. So while requests are under way, a thread here, the watching
// one, looks every few milliseconds whether the page's thread is running, and
// if so closes a gate: by a signal it has the page's thread come and wait at
// it, and so the helpers' (the thread pool's, workers') that are in the way.
// Then it asks another thread, the looking one, which is the least important of
// all: it notes the time when nothing with a priority above the background's
// has anything to do, puts itself below everybody else and notes when it runs
// again. At once: nobody was waiting, and the gate opens; all that takes some
// 0.15 ms on an A4. Later: a program of the background's had something to do.
// Then the gate stays closed until none had for some milliseconds, but not for
// long, and the page has at least a third of the time: one that is being left
// for another, a seventh.
//
// A signal can come to a thread anywhere, with a lock taken too: whoever waits
// for that lock waits until the gate opens, which it does by itself for each
// thread (the time it waits is limited). All that is done here with the gate
// closed are calls of the kernel; no lock is taken and no memory allocated.

#include "venetium_ios/compat/giving_way.h"

#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/semaphore.h>
#include <mach/thread_switch.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "venetium_ios/compat/compat.h"

// --- the threads that give way ------------------------------------------------------

enum { kMostThreads = 96 };

// By their ports (0: a free place); the first is the page's.
static volatile thread_t g_threads[kMostThreads];
static pthread_key_t g_place;
static pthread_once_t g_place_once = PTHREAD_ONCE_INIT;

static void LeavePlace(void* place) {
  *(volatile thread_t*)place = 0;
}

static void MakePlaceKey(void) {
  pthread_key_create(&g_place, LeavePlace);
}

VI_HIDDEN void vi_thread_named(const char* name) {
  // (Not what shows frames, plays sound or video, or works for the network.)
  static const char* const kGiveWay[] = {
      "Chrome_InProcRendererThread",  "ThreadPoolForegroundWorker",
      "ThreadPoolBackgroundWorker",   "CompositorTileWorker",
      "DedicatedWorker",              "SharedWorker",
      "ServiceWorker",
  };
  int kind = -1;
  for (unsigned i = 0; i < sizeof(kGiveWay) / sizeof(kGiveWay[0]); ++i) {
    if (!strncmp(name, kGiveWay[i], strlen(kGiveWay[i]))) {
      kind = (int)i;
    }
  }
  pthread_once(&g_place_once, MakePlaceKey);
  volatile thread_t* place = (volatile thread_t*)pthread_getspecific(g_place);
  if (place || kind < 0) {
    if (place && kind < 0) {
      *place = 0;
      pthread_setspecific(g_place, NULL);
    }
    return;
  }
  const thread_t self = pthread_mach_thread_np(pthread_self());
  for (int i = kind ? 1 : 0; i < kMostThreads; ++i) {
    if (__sync_bool_compare_and_swap(&g_threads[i], 0, self)) {
      pthread_setspecific(g_place, (const void*)&g_threads[i]);
      return;
    }
  }
}

static void SetOwnImportance(integer_t importance) {
  thread_precedence_policy_data_t policy = {importance};
  thread_policy_set(pthread_mach_thread_np(pthread_self()),
                    THREAD_PRECEDENCE_POLICY, (thread_policy_t)&policy,
                    THREAD_PRECEDENCE_POLICY_COUNT);
}

// --- time ------------------------------------------------------------------------------

// Of mach_absolute_time(), a tenth of a millisecond.
static uint64_t g_tenth;

// Now, in tenths of a millisecond; compared by differences (it goes round
// after five days).
static uint32_t Now(void) {
  return (uint32_t)(mach_absolute_time() / g_tenth);
}

static mach_timespec_t Span(int32_t tenths) {
  if (tenths < 1) {
    tenths = 1;
  }
  mach_timespec_t span = {(unsigned)tenths / 10000, tenths % 10000 * 100000};
  return span;
}

static void Rest(int32_t tenths) {
  mach_wait_until(mach_absolute_time() + (uint64_t)tenths * g_tenth);
}

// --- the gate --------------------------------------------------------------------------

// The turn the gate is closed for; 0: it is open.
static volatile int g_closed;
static volatile uint32_t g_until;
static semaphore_t g_gate;

static void WaitAtGate(int signal_number) {
  const int turn = g_closed;
  while (turn && g_closed == turn) {
    const int32_t left = (int32_t)(g_until - Now());
    if (left <= 0) {
      return;
    }
    semaphore_timedwait(g_gate, Span(left));
  }
}

static bool IsRunning(thread_t thread) {
  thread_basic_info_data_t info;
  mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
  return thread &&
         thread_info(thread, THREAD_BASIC_INFO, (thread_info_t)&info, &count) ==
             KERN_SUCCESS &&
         info.run_state == TH_STATE_RUNNING;
}

// pthread_kill() takes a lock.
static void CallToGate(thread_t thread) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  syscall(SYS___pthread_kill, thread, SIGURG);
#pragma clang diagnostic pop
}

static void CallHelpersToGate(void) {
  for (int i = 1; i < kMostThreads; ++i) {
    const thread_t thread = g_threads[i];
    if (IsRunning(thread)) {
      CallToGate(thread);
    }
  }
}

// --- the looking thread -----------------------------------------------------------------

// Which look it is at, has begun, and has done; whether somebody was waiting.
static volatile int g_look, g_look_begun, g_look_done;
static volatile bool g_somebody;
static semaphore_t g_look_asked, g_look_answered;

static void* LookingThread(void* unused) {
  pthread_setname_np("vi looks for others");
  // Above the background's programs, below all else.
  SetOwnImportance(-24);
  for (;;) {
    if (semaphore_wait(g_look_asked) != KERN_SUCCESS) {
      continue;
    }
    const int look = g_look;
    g_look_begun = look;
    const uint32_t begun = Now();
    thread_switch(MACH_PORT_NULL, SWITCH_OPTION_DEPRESS, 1000);
    g_somebody = Now() - begun > 3;
    g_look_done = look;
    semaphore_signal(g_look_answered);
  }
  return NULL;
}

enum Found { kNobody, kSomebody, kTimeOver };

static enum Found Look(void) {
  const int look = ++g_look;
  semaphore_signal(g_look_asked);
  for (int times = 0;; ++times) {
    const int32_t left = (int32_t)(g_until - Now());
    if (left <= 0) {
      return g_look_begun == look ? kSomebody : kTimeOver;
    }
    const kern_return_t result =
        semaphore_timedwait(g_look_answered, Span(left < 30 ? left : 30));
    if (g_look_done == look) {
      return g_somebody ? kSomebody : kNobody;
    }
    // It did not come to look in 3 ms: a helper may be at work.
    if (result != KERN_SUCCESS && (g_look_begun != look || times % 4 == 3)) {
      CallHelpersToGate();
    }
  }
}

// --- the watching thread ----------------------------------------------------------------

static int32_t g_every, g_upto, g_linger;
static uint64_t (*g_bytes_received)(void);
static volatile int g_requests;
static volatile bool g_left;
static volatile unsigned g_given;
static semaphore_t g_wake;

static void* WatchingThread(void* unused) {
  pthread_setname_np("vi gives way");
  SetOwnImportance(32);
  int turn = 0;
  uint64_t bytes = 0;
  int32_t for_nothing = 0;
  for (;;) {
    while (!g_requests) {
      semaphore_wait(g_wake);
    }
    int32_t theirs = g_every;
    int in_vain = 0;
    while (g_requests) {
      Rest(theirs);
      // The helpers alone may be at work too.
      thread_t running = g_threads[0];
      if (!IsRunning(running)) {
        running = 0;
        for (int i = 1; i < kMostThreads && !running; ++i) {
          const thread_t thread = g_threads[i];
          if (IsRunning(thread)) {
            running = thread;
          }
        }
      }
      if (!running) {
        // The others have the processor as it is.
        theirs = theirs < 800 ? theirs * 2 : 1600;
        continue;
      }
      const uint32_t from = Now();
      turn = turn < 0x7fffffff ? turn + 1 : 1;
      g_until = from + (uint32_t)g_upto;
      __sync_synchronize();
      g_closed = turn;
      CallToGate(running);
      bool wanted = false;
      uint32_t busy = from;
      while (g_requests) {
        const enum Found found = Look();
        const uint32_t now = Now();
        if (found == kSomebody) {
          wanted = true;
          busy = now;
        }
        if (found == kTimeOver || !wanted ||
            (int32_t)(now - busy) >= g_linger ||
            (int32_t)(g_until - now) <= 0) {
          break;
        }
        Rest(15);
      }
      g_closed = 0;
      semaphore_signal_all(g_gate);
      const int32_t took = (int32_t)(Now() - from);
      // What wants the processor need not be what the requests wait for: when
      // nothing has come in spite of all that was given, no more for a while.
      if (g_bytes_received && g_bytes_received() != bytes) {
        bytes = g_bytes_received();
        for_nothing = 0;
      }
      if (wanted) {
        g_given += (unsigned)took;
        for_nothing += took;
        in_vain = 0;
      } else {
        ++in_vain;
      }
      if (for_nothing > 40000) {
        for (int i = 0; i < 40 && g_requests; ++i) {
          Rest(1000);
          if (g_bytes_received && g_bytes_received() != bytes) {
            break;
          }
        }
        for_nothing = 30000;
        theirs = g_every;
      } else if (!g_left && took / 2 > g_every) {
        theirs = took / 2;
      } else {
        theirs = in_vain < 30 ? g_every : in_vain < 100 ? 2 * g_every
                                                        : 3 * g_every;
      }
    }
  }
  return NULL;
}

VI_HIDDEN void vi_requests_under_way(int requests) {
  const int before = g_requests;
  g_requests = requests;
  if (!before && requests && g_wake) {
    semaphore_signal(g_wake);
  }
}

VI_HIDDEN void vi_page_is_left(bool left) {
  g_left = left;
}

VI_HIDDEN unsigned vi_given_way_ms(void) {
  return g_given / 10;
}

VI_HIDDEN void vi_start_giving_way(int every_ms,
                                   int upto_ms,
                                   int linger_ms,
                                   uint64_t (*bytes_received)(void)) {
  mach_timebase_info_data_t base;
  if (g_wake || every_ms <= 0 || upto_ms <= 0 ||
      mach_timebase_info(&base) != KERN_SUCCESS) {
    return;
  }
  g_tenth = 100000ull * base.denom / base.numer;
  g_every = every_ms * 10;
  g_upto = upto_ms * 10;
  g_linger = linger_ms * 10;
  g_bytes_received = bytes_received;
  const task_t self = mach_task_self();
  semaphore_t wake = 0;
  if (semaphore_create(self, &g_gate, SYNC_POLICY_FIFO, 0) != KERN_SUCCESS ||
      semaphore_create(self, &g_look_asked, SYNC_POLICY_FIFO, 0) !=
          KERN_SUCCESS ||
      semaphore_create(self, &g_look_answered, SYNC_POLICY_FIFO, 0) !=
          KERN_SUCCESS ||
      semaphore_create(self, &wake, SYNC_POLICY_FIFO, 0) != KERN_SUCCESS) {
    return;
  }
  // (Nothing else here has a use for this signal, and one without a handler
  // is ignored.)
  struct sigaction action;
  memset(&action, 0, sizeof(action));
  action.sa_handler = WaitAtGate;
  action.sa_flags = SA_RESTART;
  sigfillset(&action.sa_mask);
  sigaction(SIGURG, &action, NULL);
  pthread_attr_t attributes;
  pthread_attr_init(&attributes);
  pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
  pthread_attr_setstacksize(&attributes, 64 * 1024);
  pthread_t thread;
  g_wake = wake;
  if (!pthread_create(&thread, &attributes, LookingThread, NULL)) {
    pthread_create(&thread, &attributes, WatchingThread, NULL);
  }
  pthread_attr_destroy(&attributes);
}
