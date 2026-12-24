// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// How the app ended, in its own log. iOS's crash reports are on the device
// where a computer finds them, and none is written once their folder holds as
// many as iOS allows (an iPad of ours was there: a crash left nothing); the
// log is in Venetium's settings, to read or to send.
//
// A crash comes as a signal to the thread it happened in. The handler writes
// down where that was, into the run's log and into crash.new beside it, and
// lets the fault happen again with nobody to catch it: iOS's own report is
// made as ever. The next start begins its log with that record and keeps it as
// crash.log.

#ifndef VENETIUM_IOS_SHELL_VI_CRASH_LOG_H_
#define VENETIUM_IOS_SHELL_VI_CRASH_LOG_H_

// From main(), before the engine: |documents| is Venetium's own directory
// (vi_main.cc).
void VICatchCrashes(const char* documents);

// Once there is a log to write to: how the last run ended, unless it ended as
// it should. And crashes are caught again: the engine's start gives all signals
// back to the system (content/app/content_main.cc).
void VIReportLastRun();

// The app is in front, or no longer. One that ends in front with no crash was
// ended by iOS, for its memory or for not answering, which leaves no record of
// its own; one in the background iOS may end at any time.
void VISetInFront(bool in_front);

#endif  // VENETIUM_IOS_SHELL_VI_CRASH_LOG_H_
