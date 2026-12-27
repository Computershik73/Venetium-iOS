// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#ifndef VENETIUM_IOS_SHELL_VI_SYSTEM_MEMORY_H_
#define VENETIUM_IOS_SHELL_VI_SYSTEM_MEMORY_H_

namespace venetium {

// Has iOS's own libraries leave the process the addresses that they reserve and
// hardly use: malloc's regions and JavaScriptCore's room for compiled code (32
// bits only). To be called first of all in main(), before any other thread is
// there. `documents`: Venetium's directory, "" if there is none. (nozone in it
// does without.)
//
// It is iOS's own code that is changed, and not every version of it was there
// to try this on: after a start that did not come through with it the next one
// does without, and if a second try fails too, all of this build do. (Nothing
// is changed on a device that gives a process 2 GB of addresses.)
void SaveSystemsAddresses(const char* documents);

// The app has started: this try is over.
void SystemsAddressesCameThrough();

// Whether this start does it, whether this device needs it, and how many KB of
// malloc's regions were given back then, for the log.
bool AreSystemsAddressesSaved();
bool AreSystemsAddressesNeeded();
int SystemsMallocGivenBackKB();

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_SYSTEM_MEMORY_H_
