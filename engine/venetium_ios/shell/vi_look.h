// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// What Venetium's interface is drawn with: the bars, tabs and boxes of Chrome
// for iOS as it was on iOS 6, in the theme's colours (vi_icons.h's palette).
// They are drawn once for each theme and stretched, so a bar that slides or a
// tab that grows costs no drawing.

#ifndef VENETIUM_IOS_SHELL_VI_LOOK_H_
#define VENETIUM_IOS_SHELL_VI_LOOK_H_

#import <UIKit/UIKit.h>

// The bars' heights: the toolbar's, and that of the tabs over it where the
// window is wide enough for them.
constexpr CGFloat kVIToolbarHeight = 44;
constexpr CGFloat kVITabStripHeight = 33;
constexpr CGFloat kVIFieldHeight = 30;

// How much of a tab's width each of its slanted sides takes, and by how much
// two tabs overlap.
constexpr CGFloat kVITabSlant = 20;
constexpr CGFloat kVITabOverlap = 28;

// The toolbar's ground (kVIToolbarHeight high), its dark line at the page:
// below it, or above it where the bar is at the bottom of the screen.
UIImage* VIToolbarImage(BOOL atBottom);
// The ground behind the tabs (kVITabStripHeight high).
UIImage* VITabStripImage();
// A tab, 2 points less high than their strip; the one in front goes one point
// further, over the toolbar's light line, for the two are one.
UIImage* VITabImage(BOOL front);
// Laid over the end of a tab's title that has no room: it fades away.
UIImage* VITabFadeImage(BOOL front);
UIImage* VINewTabImage(BOOL pressed);
// The address's field (kVIFieldHeight high), and a button of the toolbar held
// down.
UIImage* VIFieldImage();
UIImage* VIPressedImage();
// A button with words, 32 points high: the one that is most likely wanted (blue),
// or another.
UIImage* VIButtonImage(BOOL wanted, BOOL pressed);
// A tile of the new tab page: a site's, or the one that adds one.
UIImage* VITileImage();
// The head of a card of a list on the new tab page.
UIImage* VICardHeadImage();
// The tab switcher's: its ground; a tab's card and the piece of its frame that
// has the title, in its upper right corner; and the shadow it throws on the card
// behind it, over its upper edge.
constexpr CGFloat kVICardTitleHeight = 32;
UIImage* VIStackImage();
UIImage* VICardImage();
UIImage* VICardTitleImage();
UIImage* VICardShadowImage();
// Of one colour.
UIImage* VIColorImage(UIColor* color);

// |image| drawn |size| points large (a site's icon, which comes in any size).
UIImage* VIImageOfSize(UIImage* image, CGFloat size);

// A switch of a list: iOS's, or a flat one where iOS's is still the glossy one of
// iOS 6 and the flat look is on.
@protocol VIOnOff <NSObject>
@property(nonatomic, getter=isOn) BOOL on;
@end
UIControl<VIOnOff>* VINewSwitch();

// One pixel of the screen, in points.
CGFloat VIHairline();

// Whether iOS's own bars and keyboard are the flat ones of iOS 7.
BOOL VISystemIsFlat();

// An iPad, or a phone; and the look of a phone on an iPad (a computer's test:
// performCommand's "size:").
BOOL VIIsPad();
void VILookAsPhone(BOOL phone);

#endif  // VENETIUM_IOS_SHELL_VI_LOOK_H_
