// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// A newer Venetium, from its releases on GitHub: looked for once a day, fetched
// over Wi-Fi without a question (both can be turned off), and installed when the
// user says so. The package is what GitHub says it is (its SHA-256), and what
// Venetium's makers signed (installer/update_note.h): the installer, a program of
// its own that runs as root (installer/vi_install.c), checks that again and takes
// no other. Venetium ends for it, and is opened again when it is done.
//
// Where that program is not (an .ipa), or the release has no signature, the
// package is offered as any download.
//
// The main thread's.

#ifndef VENETIUM_IOS_SHELL_VI_UPDATE_H_
#define VENETIUM_IOS_SHELL_VI_UPDATE_H_

#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, VIUpdateState) {
  // This is the newest, as far as is known.
  VIUpdateNone,
  VIUpdateLooking,
  // There is a newer one, not fetched yet; and that it is being fetched.
  VIUpdateThere,
  VIUpdateFetching,
  VIUpdateReady,
  VIUpdateInstalling,
};

// Posted when any of the below has changed.
extern NSString* const VIUpdateChanged;

@interface VIUpdate : NSObject

+ (VIUpdate*)sharedUpdate;
+ (NSString*)ownVersion;

@property(nonatomic, readonly, assign) VIUpdateState state;
// The newer version; its package's size and what there is of it; its page.
@property(nonatomic, readonly, copy) NSString* version;
@property(nonatomic, readonly, assign) long long size;
@property(nonatomic, readonly, assign) long long received;
@property(nonatomic, readonly, copy) NSString* page;
// It can be installed from here, not only downloaded.
@property(nonatomic, readonly, assign) BOOL installs;
// What went wrong last, in words, or nil; and when it was last looked for (0:
// never).
@property(nonatomic, readonly, copy) NSString* problem;
@property(nonatomic, readonly, assign) NSTimeInterval lookedAt;

// Once, when the browser is there.
- (void)start;
- (void)didBecomeActive;
// By the user, who is told how it went.
- (void)look;
- (void)fetch;
- (void)install;
// Not now: for some days nothing is said of this version.
- (void)putOff;

@end

// The bar that tells of it (vi_update_ui.mm), and the settings' "Updates".
void VIShowUpdateBar();
UIViewController* VIUpdates();

#endif  // VENETIUM_IOS_SHELL_VI_UPDATE_H_
