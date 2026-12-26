// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#ifndef VENETIUM_IOS_SHELL_VI_PROGRAMS_AHEAD_H_
#define VENETIUM_IOS_SHELL_VI_PROGRAMS_AHEAD_H_

#include <string>

namespace venetium {

// The driver of a PowerVR SGX compiles a GL program for the hardware when
// something is first drawn with it, on the one thread that draws everything:
// 0.1 to 3 s each on an iPhone 4, often in the middle of a scroll. On iOS 6 and
// 7 it keeps what it compiled until the device's next start, for every context
// of the app. So the programs that pages are drawn with are written to |file|,
// and after the device's next start a thread of low priority has the driver
// compile them, before they are needed. A device that has no such file yet does
// it with those that come with the app.
//
// To be called once, before anything is drawn.
void MakeProgramsAhead(const std::string& file);

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_PROGRAMS_AHEAD_H_
