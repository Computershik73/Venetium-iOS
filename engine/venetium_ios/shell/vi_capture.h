// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// A page that wants the camera or the microphone, for a call: the questions to
// the user (whom a site may see and hear: content's shell_media_access.h
// remembers the answer). On the main thread.

#ifndef VENETIUM_IOS_SHELL_VI_CAPTURE_H_
#define VENETIUM_IOS_SHELL_VI_CAPTURE_H_

#import <Foundation/Foundation.h>

// Whether the site named |site| may have them. One question at a time.
void VIAskForCapture(NSString* site,
                     BOOL microphone,
                     BOOL camera,
                     void (^answer)(BOOL allowed));

// iOS's own, for the app: for the microphone from iOS 7 on, for the camera from
// iOS 8 (it asks the user the first time only). |answer| has what of the two it
// gives; what it does not is said in a notice, with where that is changed.
void VIAskSystemForCapture(BOOL microphone,
                           BOOL camera,
                           void (^answer)(BOOL microphone, BOOL camera));

#endif  // VENETIUM_IOS_SHELL_VI_CAPTURE_H_
