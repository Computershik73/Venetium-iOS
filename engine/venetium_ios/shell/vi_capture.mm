// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_capture.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

#include "base/logging.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_strings.h"

// (UIAlertView is on every iOS from 5 to 10; what took its place is iOS 8's.)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface VICaptureQuestion : NSObject <UIAlertViewDelegate>
@end

@implementation VICaptureQuestion {
  UIAlertView* _alert;
  void (^_answer)(BOOL allowed);
}

// (An alert does not hold its delegate; and one may come over another, for the
// camera over the location's.)
static NSMutableArray* g_questions;

- (void)ask:(NSString*)question
        for:(NSString*)site
     answer:(void (^)(BOOL allowed))answer {
  if (!g_questions) {
    g_questions = [[NSMutableArray alloc] init];
  }
  [g_questions addObject:self];
  _answer = [answer copy];
  _alert = [[UIAlertView alloc] initWithTitle:site
                                      message:question
                                     delegate:self
                            cancelButtonTitle:L(@"Don’t allow")
                            otherButtonTitles:L(@"Allow"), nil];
  [_alert show];
}

- (void)alertView:(UIAlertView*)alert
    didDismissWithButtonIndex:(NSInteger)button {
  [self answered:button != alert.cancelButtonIndex];
}

// (By the system: a call comes in.)
- (void)alertViewCancel:(UIAlertView*)alert {
  [self answered:NO];
}

- (void)answered:(BOOL)allowed {
  void (^answer)(BOOL) = _answer;
  _answer = nil;
  _alert.delegate = nil;
  [g_questions removeObject:self];
  if (answer) {
    answer(allowed);
  }
}

@end

#pragma clang diagnostic pop

void VIAskForCapture(NSString* site,
                     BOOL microphone,
                     BOOL camera,
                     void (^answer)(BOOL allowed)) {
  NSString* question =
      microphone && camera
          ? L(@"This site wants to use the camera and the microphone.")
      : camera ? L(@"This site wants to use the camera.")
               : L(@"This site wants to use the microphone.");
  [[[VICaptureQuestion alloc] init] ask:question for:site answer:answer];
}

void VIAskForLocation(NSString* site, void (^answer)(BOOL allowed)) {
  [[[VICaptureQuestion alloc] init] ask:L(@"This site wants to know your location.")
                                    for:site
                                 answer:answer];
}

void VIAskSystemForCapture(BOOL microphone,
                           BOOL camera,
                           void (^answer)(BOOL microphone, BOOL camera)) {
  void (^answered)(BOOL, BOOL) = ^(BOOL hears, BOOL sees) {
    if (hears != microphone || sees != camera) {
      LOG(WARNING) << "vi: iOS does not let the app use the "
                   << (hears != microphone ? "microphone" : "camera");
      [[VIBrowserController sharedController]
          showNotice:hears != microphone
                         ? L(@"The microphone is switched off for Venetium in "
                             @"the device’s settings (Privacy)")
                         : L(@"The camera is switched off for Venetium in the "
                             @"device’s settings (Privacy)")];
    }
    answer(hears, sees);
  };
  // (Both answers may come on any thread.)
  void (^askForCamera)(BOOL) = ^(BOOL hears) {
    if (!camera ||
        ![AVCaptureDevice respondsToSelector:@selector
                          (requestAccessForMediaType:completionHandler:)]) {
      answered(hears, camera);
      return;
    }
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                             completionHandler:^(BOOL granted) {
                               dispatch_async(dispatch_get_main_queue(), ^{
                                 answered(hears, granted);
                               });
                             }];
  };
  AVAudioSession* session = [AVAudioSession sharedInstance];
  if (!microphone ||
      ![session respondsToSelector:@selector(requestRecordPermission:)]) {
    askForCamera(microphone);
    return;
  }
  [session requestRecordPermission:^(BOOL granted) {
    dispatch_async(dispatch_get_main_queue(), ^{
      askForCamera(granted);
    });
  }];
}
