// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The interface's icons, drawn on a 24-point grid: an iOS 5 app has no symbol
// font and tints no template image. And its colours. Both are those of Chrome
// for iOS in the days of iOS 6 (2012, 2013; measured on screenshots of it), or
// a dark theme made of the same shapes. What is drawn with them: vi_look.h.

#ifndef VENETIUM_IOS_SHELL_VI_ICONS_H_
#define VENETIUM_IOS_SHELL_VI_ICONS_H_

#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, VIIcon) {
  VIIconBack,
  VIIconForward,
  VIIconReload,
  VIIconClose,
  VIIconHome,
  VIIconPlus,
  VIIconPin,
  VIIconLeaveFullscreen,
  VIIconMenu,
  VIIconLock,
  VIIconInfo,
  VIIconSearch,
  VIIconStar,
  VIIconStarFilled,
  VIIconShare,
  VIIconUp,
  VIIconDown,
  VIIconGlobe,
  VIIconClock,
  VIIconDesktop,
  VIIconSettings,
  VIIconCopy,
  VIIconShield,
  VIIconTrash,
  VIIconTabs,
  // The new tab page's "Most visited".
  VIIconGrid,
  // A page has the camera or the microphone, in kVIRecordColor.
  VIIconRecord,
  // Files (vi_downloads_ui.mm, vi_folders.mm), passwords, a newer Venetium.
  VIIconDownload,
  VIIconFile,
  VIIconFolder,
  VIIconPause,
  VIIconGoOn,
  VIIconKey,
  VIIconUpdate,
  // An extension (a piece of a puzzle).
  VIIconExtension,
};

constexpr int kVIRecordColor = 0xd93025;

// |icon| |size| points square in |color| (cached).
UIImage* VIIconImage(VIIcon icon, CGFloat size, UIColor* color);
// The same as if pressed into a bar: with a line of |light| below it.
UIImage* VIBarIconImage(VIIcon icon,
                        CGFloat size,
                        UIColor* color,
                        UIColor* light);

// The tab switcher's button: two tabs, one behind the other, and how many there
// are (":D" for a hundred and more, as Chrome's).
UIImage* VITabCountImage(NSUInteger count, UIColor* color, UIColor* light);

UIColor* VIRGB(int rgb);

// Two looks: that of Chrome for iOS on iOS 6, and, if the settings ask for it, the
// flat one of Chrome 40 (January 2015), the first in Material Design. Its bars
// have no gradients and no lines of light, its corners hardly a radius.
BOOL VIFlatLook();
// Only from iOS 7 on, whose own look is flat; iOS 5 and 6 are not asked about it.
BOOL VIMayLookFlat();

@interface VIPalette : NSObject
// The theme the settings ask for (VIStore's darkTheme).
+ (VIPalette*)current;
@property(nonatomic, readonly) BOOL dark;
// The window's frame: the status bar's strip, and the ground behind the tabs,
// which grows lighter downwards.
@property(nonatomic, readonly, strong) UIColor* frame;
@property(nonatomic, readonly, strong) UIColor* frameBottom;
// The tab in front (its bottom is the toolbar's top) and those behind it, each
// with a light line along its top; and the dark one under those behind.
@property(nonatomic, readonly, strong) UIColor* tabLine;
@property(nonatomic, readonly, strong) UIColor* tabTop;
@property(nonatomic, readonly, strong) UIColor* tabBottom;
@property(nonatomic, readonly, strong) UIColor* backTabLine;
@property(nonatomic, readonly, strong) UIColor* backTabTop;
@property(nonatomic, readonly, strong) UIColor* backTabBottom;
@property(nonatomic, readonly, strong) UIColor* backTabEdge;
// The toolbar: a light line, its ground, the dark line at the page.
@property(nonatomic, readonly, strong) UIColor* barLine;
@property(nonatomic, readonly, strong) UIColor* barTop;
@property(nonatomic, readonly, strong) UIColor* barBottom;
@property(nonatomic, readonly, strong) UIColor* barEdge;
// The address's field and its edges, the upper one darker.
@property(nonatomic, readonly, strong) UIColor* field;
@property(nonatomic, readonly, strong) UIColor* fieldBottom;
@property(nonatomic, readonly, strong) UIColor* fieldEdgeTop;
@property(nonatomic, readonly, strong) UIColor* fieldEdge;
@property(nonatomic, readonly, strong) UIColor* icon;
@property(nonatomic, readonly, strong) UIColor* disabledIcon;
// The line of light below an icon in a bar; the icons in the field, and the
// lock of a page that is secure.
@property(nonatomic, readonly, strong) UIColor* iconLight;
@property(nonatomic, readonly, strong) UIColor* fieldIcon;
@property(nonatomic, readonly, strong) UIColor* lock;
@property(nonatomic, readonly, strong) UIColor* text;
@property(nonatomic, readonly, strong) UIColor* secondaryText;
@property(nonatomic, readonly, strong) UIColor* placeholder;
@property(nonatomic, readonly, strong) UIColor* accent;
@property(nonatomic, readonly, strong) UIColor* divider;
// A page's ground before it is there, and the new tab page's; its tiles' edge;
// and the bar at its bottom, with the part of it that is chosen.
@property(nonatomic, readonly, strong) UIColor* page;
@property(nonatomic, readonly, strong) UIColor* tileEdge;
@property(nonatomic, readonly, strong) UIColor* tile;
@property(nonatomic, readonly, strong) UIColor* tileBottom;
@property(nonatomic, readonly, strong) UIColor* pageBar;
@property(nonatomic, readonly, strong) UIColor* pageBarEdge;
@property(nonatomic, readonly, strong) UIColor* chosen;
// A web address in a list.
@property(nonatomic, readonly, strong) UIColor* link;
// The dark theme's lists' ground, and a menu's or a list's rows.
@property(nonatomic, readonly, strong) UIColor* ground;
@property(nonatomic, readonly, strong) UIColor* menu;
@property(nonatomic, readonly, strong) UIColor* menuEdge;
@property(nonatomic, readonly, strong) UIColor* highlight;
@end

#endif  // VENETIUM_IOS_SHELL_VI_ICONS_H_
