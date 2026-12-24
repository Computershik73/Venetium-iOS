// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Writes out the counters of objects compiled with -fprofile-generate, in LLVM's
// raw form (tools/pgo-add.py reads it): at exit, to the file that VI_PROFILE names,
// and in the app, which is not started with an environment and seldom exits, at
// each SIGWINCH (which means nothing to an app otherwise), to counters.profraw
// beside its log.
// Goes with the parts of compiler-rt's lib/profile that need no files:
// InstrProfiling{,Buffer,Internal,NameVar,PlatformDarwin,Value,VersionVar,Writer}.c.

#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "InstrProfiling.h"
#include "InstrProfilingInternal.h"

// (What instrumented objects refer to, to have the runtime linked in.)
int __llvm_profile_runtime;

static uint32_t WriteOut(ProfDataWriter* self, ProfDataIOVec* parts,
                         uint32_t count) {
  static const char zeros[64];
  const int fd = (int)(intptr_t)self->WriterCtx;
  for (uint32_t i = 0; i < count; i++) {
    size_t left = parts[i].ElmSize * parts[i].NumElm;
    const char* data = parts[i].Data;
    while (left) {
      size_t n = left;
      if (!data && n > sizeof(zeros)) n = sizeof(zeros);
      const ssize_t done = write(fd, data ? data : zeros, n);
      if (done <= 0) return 1;
      left -= done;
      if (data) data += done;
    }
  }
  return 0;
}

#define FOLDER "/var/mobile/Library/Venetium/"

static semaphore_t asked;

void vi_profile_write(void) {
  const char* path = getenv("VI_PROFILE");
  if (!path) path = FOLDER "counters.new";
  const int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0) return;
  ProfDataWriter writer = {WriteOut, (void*)(intptr_t)fd};
  lprofWriteData(&writer, lprofGetVPDataReader(), 0);
  close(fd);
}

static void* Wait(void* unused) {
  for (;;) {
    if (semaphore_wait(asked) != KERN_SUCCESS) continue;
    vi_profile_write();
    rename(FOLDER "counters.new", FOLDER "counters.profraw");
  }
}

static void Ask(int number) { semaphore_signal(asked); }

__attribute__((constructor)) static void Start(void) {
  if (getenv("VI_PROFILE")) {
    atexit(vi_profile_write);
    return;
  }
  pthread_t thread;
  if (semaphore_create(mach_task_self(), &asked, SYNC_POLICY_FIFO, 0) ||
      pthread_create(&thread, 0, Wait, 0)) {
    return;
  }
  pthread_detach(thread);
  struct sigaction action = {.sa_handler = Ask, .sa_flags = SA_RESTART};
  sigaction(SIGWINCH, &action, 0);
}
