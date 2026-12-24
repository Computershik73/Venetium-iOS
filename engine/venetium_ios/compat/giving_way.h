// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Lets other programs have the processor while requests wait for the network:
// see giving_way.c.

#ifndef VENETIUM_IOS_COMPAT_GIVING_WAY_H_
#define VENETIUM_IOS_COMPAT_GIVING_WAY_H_

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The current thread has this name: some give way (base's SetName()).
void vi_thread_named(const char* name);

// Has them give way, from the first request on: looks after every |every_ms|
// of their work whether another program has something to do, and lets it work
// for |upto_ms| at most, until it had nothing to do for |linger_ms|.
// |bytes_received| says what the network has brought so far.
void vi_start_giving_way(int every_ms,
                         int upto_ms,
                         int linger_ms,
                         uint64_t (*bytes_received)(void));

// So many requests are under way over the network.
void vi_requests_under_way(int requests);

// The page in front is being left: the next one was asked for, and what the old
// one still does is worth less than what brings the new one.
void vi_page_is_left(bool left);

// For how many milliseconds they have given way so far.
unsigned vi_given_way_ms(void);

#ifdef __cplusplus
}
#endif

#endif  // VENETIUM_IOS_COMPAT_GIVING_WAY_H_
