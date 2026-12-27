// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The tabs over the toolbar, where the window is wide enough (an iPad's), as
// Chrome for iOS had them on iOS 6: each with its site's icon, its title and a
// button that closes it, the one in front lighter and one with the toolbar.
// They grow narrower as there are more of them, then the strip scrolls.

#include <math.h>

#include <algorithm>

#import <QuartzCore/QuartzCore.h>

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_site_icons.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

// From one tab's left end to the next one's.
constexpr CGFloat kMostAcross = 204;
constexpr CGFloat kLeastAcross = 92;
// Narrower ones have no button to close them, but for the one in front.
constexpr CGFloat kLeastWithClose = 118;
constexpr CGFloat kLeft = 3;
constexpr CGFloat kAddWidth = 46;
constexpr CGFloat kTabTop = 2;
constexpr CGFloat kIcon = 16;

}  // namespace

// --- A tab ------------------------------------------------------------------

@interface VIStripTab : UIButton
@property(nonatomic, strong) VITab* tab;
@property(nonatomic, strong) UIButton* close;
@property(nonatomic, assign) BOOL front;
@property(nonatomic, assign) BOOL closes;
- (void)refresh;
@end

@implementation VIStripTab {
  UIImageView* _ground;
  UIImageView* _icon;
  UIActivityIndicatorView* _busy;
  // At its icon's lower corner: the page has the camera or the microphone.
  UIImageView* _record;
  UILabel* _title;
  UIImageView* _fade;
}

- (instancetype)initWithTab:(VITab*)tab {
  if ((self = [super initWithFrame:CGRectZero])) {
    _tab = tab;
    _ground = [[UIImageView alloc] init];
    [self addSubview:_ground];
    _icon = [[UIImageView alloc] init];
    [self addSubview:_icon];
    _title = [[UILabel alloc] init];
    _title.font = [UIFont systemFontOfSize:13];
    _title.backgroundColor = [UIColor clearColor];
    // (Cut off at the end, where it fades.)
    _title.lineBreakMode = NSLineBreakByClipping;
    [self addSubview:_title];
    _fade = [[UIImageView alloc] init];
    [self addSubview:_fade];
    _close = [UIButton buttonWithType:UIButtonTypeCustom];
    _close.accessibilityLabel = L(@"Close");
    [self addSubview:_close];
  }
  return self;
}

- (void)refresh {
  VIPalette* palette = [VIPalette current];
  _ground.image = VITabImage(_front);
  _fade.image = VITabFadeImage(_front);
  _title.textColor = palette.text;
  _title.text = [_tab displayTitle];
  self.accessibilityLabel = _title.text;
  [_close setImage:VIBarIconImage(
                       VIIconClose, 11,
                       palette.dark ? palette.fieldIcon : VIRGB(0xa2a2a2),
                       palette.iconLight)
          forState:UIControlStateNormal];
  [_close
      setImage:VIBarIconImage(VIIconClose, 11, palette.icon, palette.iconLight)
      forState:UIControlStateHighlighted];
  const BOOL loading = _tab.loading && !_tab.ntp;
  if (loading && !_busy) {
    _busy = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:palette.dark
                                           ? UIActivityIndicatorViewStyleWhite
                                           : UIActivityIndicatorViewStyleGray];
    _busy.transform = CGAffineTransformMakeScale(0.8, 0.8);
    _busy.userInteractionEnabled = NO;
    [self addSubview:_busy];
    [_busy startAnimating];
    [self setNeedsLayout];
  } else if (!loading && _busy) {
    [_busy stopAnimating];
    [_busy removeFromSuperview];
    _busy = nil;
  }
  if (_tab.capturing && !_record) {
    _record = [[UIImageView alloc]
        initWithImage:VIIconImage(VIIconRecord, 14, VIRGB(kVIRecordColor))];
    [self addSubview:_record];
    [self setNeedsLayout];
  } else if (!_tab.capturing && _record) {
    [_record removeFromSuperview];
    _record = nil;
  }
  _icon.hidden = loading;
  _icon.image = [[VISiteIcons sharedIcons] iconOf:_tab.ntp ? @"" : _tab.url
                                             size:kIcon];
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGFloat width = self.bounds.size.width;
  const CGFloat height = kVITabStripHeight - kTabTop;
  _ground.frame = CGRectMake(0, 0, width, _ground.image.size.height);
  _icon.frame = CGRectMake(23, 8, kIcon, kIcon);
  _busy.center = CGPointMake(31, 16);
  _record.center = CGPointMake(38, 22);
  _close.hidden = !_closes;
  _close.frame = CGRectMake(width - 48, 0, 34, height);
  const CGFloat end = _closes ? width - 42 : width - 20;
  const CGFloat left = 45;
  _title.frame = CGRectMake(left, 0, MAX(0, end - left), height);
  _fade.hidden = [_title.text sizeWithFont:_title.font].width <= end - left;
  _fade.frame = CGRectMake(end - _fade.image.size.width, 2,
                           _fade.image.size.width, _fade.image.size.height);
}

// (Not in the corners beside its slanted sides, where another tab is.)
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event {
  const CGFloat margin = kVITabOverlap / 2;
  return point.x >= margin && point.x < self.bounds.size.width - margin &&
         point.y >= -kTabTop && point.y < self.bounds.size.height;
}

@end

// --- The strip --------------------------------------------------------------

@implementation VITabStrip {
  __weak VIBrowserController* _browser;
  UIImageView* _ground;
  UIScrollView* _scroller;
  UIButton* _add;
  NSMutableArray* _views;
  // The tab that was in front as the strip was last laid out.
  __weak VITab* _shown;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithFrame:CGRectZero])) {
    _browser = browser;
    _ground = [[UIImageView alloc] init];
    [self addSubview:_ground];
    _scroller = [[UIScrollView alloc] init];
    _scroller.showsHorizontalScrollIndicator = NO;
    _scroller.scrollsToTop = NO;
    [self addSubview:_scroller];
    _add = [UIButton buttonWithType:UIButtonTypeCustom];
    _add.accessibilityLabel = L(@"New tab");
    [_add addTarget:self
                  action:@selector(addTapped)
        forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_add];
    _views = [NSMutableArray array];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(refresh)
                                                 name:VISiteIconsChanged
                                               object:nil];
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)addTapped {
  [_browser newTab];
}

- (void)tabTapped:(VIStripTab*)view {
  if (view.tab == _browser.selectedTab) {
    return;
  }
  [_browser selectTab:view.tab];
}

- (void)closeTapped:(UIButton*)button {
  [_browser closeTab:static_cast<VIStripTab*>(button.superview).tab];
}

- (VIStripTab*)viewOf:(VITab*)tab {
  for (VIStripTab* view in _views) {
    if (view.tab == tab) {
      return view;
    }
  }
  return nil;
}

- (void)reload {
  NSArray* tabs = _browser.tabs;
  NSMutableArray* views = [NSMutableArray array];
  BOOL changed = tabs.count != _views.count;
  for (VITab* tab in tabs) {
    VIStripTab* view = [self viewOf:tab];
    if (!view) {
      changed = YES;
      view = [[VIStripTab alloc] initWithTab:tab];
      [view addTarget:self
                    action:@selector(tabTapped:)
          forControlEvents:UIControlEventTouchUpInside];
      [view.close addTarget:self
                     action:@selector(closeTapped:)
           forControlEvents:UIControlEventTouchUpInside];
      [_scroller addSubview:view];
    }
    [views addObject:view];
  }
  const BOOL first = !_views.count;
  for (VIStripTab* view in _views) {
    if (![views containsObject:view]) {
      [view removeFromSuperview];
    }
  }
  _views = views;
  [self refresh];
  [self setNeedsLayout];
  if (changed && !first && self.window) {
    // (A tab that is new is where it belongs at once.)
    for (VIStripTab* view in _views) {
      if (CGRectIsEmpty(view.frame)) {
        view.frame = [self frameAt:[_views indexOfObject:view]];
        [view layoutIfNeeded];
      }
    }
    [UIView animateWithDuration:0.18
                     animations:^{
                       [self layoutIfNeeded];
                     }];
  }
}

- (void)refresh {
  if (self.hidden) {
    return;
  }
  _ground.image = VITabStripImage();
  [_add setImage:VINewTabImage(NO) forState:UIControlStateNormal];
  [_add setImage:VINewTabImage(YES) forState:UIControlStateHighlighted];
  VITab* front = _browser.selectedTab;
  const BOOL room = [self across] >= kLeastWithClose;
  for (VIStripTab* view in _views) {
    const BOOL closes = room || view.tab == front;
    if (view.closes != closes) {
      view.closes = closes;
      [view setNeedsLayout];
    }
    view.front = view.tab == front;
    [view refresh];
    [view setNeedsLayout];
  }
}

- (void)setHidden:(BOOL)hidden {
  const BOOL shows = self.hidden && !hidden;
  [super setHidden:hidden];
  if (shows) {
    [self refresh];
  }
}

- (CGFloat)across {
  const CGFloat room =
      self.bounds.size.width - kLeft - kAddWidth - (kVITabOverlap - 4);
  const NSUInteger count = MAX(1, _views.count);
  return MAX(kLeastAcross, MIN(kMostAcross, floor(room / count)));
}

- (CGRect)frameAt:(NSUInteger)index {
  const CGFloat across = [self across];
  return CGRectMake(kLeft + index * across, kTabTop, across + kVITabOverlap,
                    kVITabStripHeight - kTabTop);
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  _ground.frame = CGRectMake(0, 0, size.width, kVITabStripHeight);
  const NSUInteger count = _views.count;
  NSUInteger front = 0;
  for (NSUInteger i = 0; i < count; ++i) {
    VIStripTab* view = [_views objectAtIndex:i];
    view.frame = [self frameAt:i];
    if (view.front) {
      front = i;
    }
  }
  // The nearer to the one in front, the higher it lies.
  for (NSUInteger away = count; away-- > 0;) {
    if (front >= away) {
      [_scroller bringSubviewToFront:[_views objectAtIndex:front - away]];
    }
    if (away && front + away < count) {
      [_scroller bringSubviewToFront:[_views objectAtIndex:front + away]];
    }
  }
  const CGFloat end = kLeft + count * [self across] + kVITabOverlap;
  // The button for a new tab follows the last one; once they fill the strip it
  // stays at its end, and they scroll beside it.
  const BOOL scrolls = end - 6 + kAddWidth > size.width;
  const CGFloat room = scrolls ? size.width - kAddWidth + 2 : size.width;
  _add.frame =
      CGRectMake(scrolls ? size.width - kAddWidth : end - 6, 3, kAddWidth, 27);
  // (A point higher than the strip: the tab in front goes over the toolbar's
  // light line.)
  _scroller.frame = CGRectMake(0, 0, room, kVITabStripHeight + 1);
  _scroller.contentSize = CGSizeMake(MAX(room, end), kVITabStripHeight + 1);
  _scroller.scrollEnabled = scrolls;
  const CGFloat most = _scroller.contentSize.width - room;
  if (_scroller.contentOffset.x > most) {
    _scroller.contentOffset = CGPointMake(most, 0);
  }
  VITab* selected = _browser.selectedTab;
  if (selected != _shown && count) {
    _shown = selected;
    const CGRect frame = [self frameAt:front];
    [_scroller scrollRectToVisible:CGRectInset(frame, -20, 0) animated:YES];
  }
}

@end
