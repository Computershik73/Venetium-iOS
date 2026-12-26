// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#ifndef VENETIUM_IOS_SHELL_VI_SYSTEM_MEMORY_H_
#define VENETIUM_IOS_SHELL_VI_SYSTEM_MEMORY_H_

namespace venetium {

// Has iOS's own libraries leave the process the addresses that they reserve and
// hardly use: malloc's regions and JavaScriptCore's room for compiled code (32
// bits only). To be called first of all in main(), before any other thread is
// there. (nozone in Venetium's files does without.)
void SaveSystemsAddresses();

// How many KB of malloc's regions were given back at the start, for the log.
int SystemsMallocGivenBackKB();

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_SYSTEM_MEMORY_H_
