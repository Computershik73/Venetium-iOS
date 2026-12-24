// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Who holds the process's memory, for tests on a device: SIGUSR1
// (vi_platform_delegate.mm) has it written. And how short of it the device is.

#ifndef VENETIUM_IOS_SHELL_VI_MEMORY_REPORT_H_
#define VENETIUM_IOS_SHELL_VI_MEMORY_REPORT_H_

#include <string>

// With --vi-heap-report (a line of Venetium's flags file): from here on one
// allocation in every 32 KB of native memory is noted with its stack. Costs
// speed, so only then (content/shell/app/shell_main_delegate.cc hooks the
// allocator for it by the same switch).
void VIStartHeapReport();

// What the engine's parts say they hold (Chromium's own accounts, as in a
// memory-infra trace: V8's spaces, Blink's caches, the tiles, the GPU's
// textures...), a line in the log; and, with --vi-heap-report, the noted
// allocations still alive in |heap_file|. On the UI thread.
void VIReportMemory(const std::string& heap_file);

// Tells the engine how short of memory it is at this moment, whatever it was
// told before (vi_platform_delegate.mm, which goes on telling it as that
// changes). On the UI thread.
void VISayMemoryPressure();

#endif  // VENETIUM_IOS_SHELL_VI_MEMORY_REPORT_H_
