// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// A bar at the page's bottom that asks or tells something, as Chrome for iOS had
// on iOS 6 ("Do you want to save your password?"): the page stays in use, and
// the bar stays until it is answered or closed. A download and how far it is
// (vi_downloads_ui.mm), a password to save (vi_password_ui.mm), a newer Venetium
// (vi_update_ui.mm).
//
// The browser shows one at a time, the last one asked for, and the one before
// when that is gone (VIBrowserController's showInfoBar:).

#ifndef VENETIUM_IOS_SHELL_VI_INFO_BAR_H_
#define VENETIUM_IOS_SHELL_VI_INFO_BAR_H_

#import <UIKit/UIKit.h>

#import "venetium_ios/shell/vi_icons.h"

@interface VIInfoBar : UIView

- (instancetype)initWithIcon:(VIIcon)icon;

@property(nonatomic, assign) VIIcon icon;
// One line of what it is about (a name is cut in its middle) and a smaller one
// below; or as many of both as they take, where |wraps| is set.
@property(nonatomic, copy) NSString* text;
@property(nonatomic, copy) NSString* detail;
@property(nonatomic, assign) BOOL wraps;
// From 0 to 1, a line along the bar's top; NAN: none.
@property(nonatomic, assign) double progress;
// The buttons' titles, the first one what is most likely wanted; and what a tap
// on one does, and one on the bar beside them (nil: nothing).
@property(nonatomic, copy) NSArray* buttons;
@property(nonatomic, copy) void (^tapped)(NSUInteger index);
@property(nonatomic, copy) void (^touched)(void);
// The cross was tapped: the bar is gone.
@property(nonatomic, copy) void (^closed)(void);

- (CGFloat)heightForWidth:(CGFloat)width;
// The theme or the language has changed.
- (void)paint;

@end

#endif  // VENETIUM_IOS_SHELL_VI_INFO_BAR_H_
