// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The tab switcher of a phone, as Chrome for iOS had it on iOS 6: the tabs as
// cards that lie over each other, each with its title and its site's icon in a
// piece of the frame at its upper right. A card is closed by its button or
// thrown out sideways. (A window wide enough for it has the tabs over its
// toolbar instead: vi_tab_strip.mm.)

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

constexpr CGFloat kBarHeight = 44;
constexpr CGFloat kEdge = 5;
constexpr CGFloat kShadow = 10;
// How far a card's neighbour lies below it: as far as they have room, within
// these.
constexpr CGFloat kLeastDown = 92;
constexpr CGFloat kMostDown = 168;

}  // namespace

// --- A card -----------------------------------------------------------------

@interface VITabCard : UIView
@property(nonatomic, strong) VITab* tab;
@property(nonatomic, strong) UIButton* close;
@end

@implementation VITabCard {
  UIImageView* _shadow;
  UIImageView* _board;
  UIImageView* _picture;
  UIImageView* _titleGround;
  UIImageView* _icon;
  UIImageView* _record;
  UILabel* _title;
}

- (instancetype)initWithTab:(VITab*)tab front:(BOOL)front {
  if ((self = [super initWithFrame:CGRectZero])) {
    _tab = tab;
    VIPalette* palette = [VIPalette current];
    _shadow = [[UIImageView alloc] initWithImage:VICardShadowImage()];
    [self addSubview:_shadow];
    _board = [[UIImageView alloc] initWithImage:VICardImage()];
    [self addSubview:_board];
    // (A tab of the last run has none of its own yet: its site's.)
    UIImage* picture = tab.thumbnail;
    if (!picture && !tab.ntp) {
      picture = [[VISiteIcons sharedIcons] pictureOf:tab.url];
    }
    _picture = [[UIImageView alloc] initWithImage:picture];
    _picture.backgroundColor = palette.page;
    _picture.contentMode = UIViewContentModeScaleToFill;
    [self addSubview:_picture];
    _titleGround = [[UIImageView alloc] initWithImage:VICardTitleImage()];
    [self addSubview:_titleGround];
    _icon = [[UIImageView alloc]
        initWithImage:[[VISiteIcons sharedIcons] iconOf:tab.ntp ? @"" : tab.url
                                                   size:16]];
    [self addSubview:_icon];
    if (tab.capturing) {
      _record = [[UIImageView alloc]
          initWithImage:VIIconImage(VIIconRecord, 14, VIRGB(kVIRecordColor))];
      [self addSubview:_record];
    }
    _title = [[UILabel alloc] init];
    _title.font = VIFlatLook() ? [UIFont systemFontOfSize:15]
                               : [UIFont boldSystemFontOfSize:14];
    _title.backgroundColor = [UIColor clearColor];
    _title.textColor = front ? palette.accent : palette.text;
    _title.text = [tab displayTitle];
    [self addSubview:_title];
    _close = [UIButton buttonWithType:UIButtonTypeCustom];
    _close.accessibilityLabel = L(@"Close");
    [_close setImage:VIBarIconImage(VIIconClose, 13, palette.fieldIcon,
                                    palette.iconLight)
            forState:UIControlStateNormal];
    [self addSubview:_close];
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  _shadow.frame = CGRectMake(3, -kShadow, size.width - 6, kShadow + 3);
  _board.frame = self.bounds;
  const CGFloat width = size.width - 2 * kEdge;
  const CGFloat height = size.height - 2 * kEdge;
  _picture.frame = CGRectMake(kEdge, kEdge - 1, width, height + 1);
  const CGSize picture = _picture.image.size;
  if (picture.width > 0 && picture.height > 0) {
    // The picture's top as wide as the card: what is lower is cut off.
    const CGFloat shown =
        MIN(1, (height + 1) / (picture.height * width / picture.width));
    _picture.layer.contentsRect = CGRectMake(0, 0, 1, shown);
    _picture.frame =
        CGRectMake(kEdge, kEdge - 1, width,
                   MIN(height + 1, picture.height * width / picture.width));
  }
  if (VIFlatLook()) {
    // (Its title over the whole width, the page's picture below it.)
    _titleGround.frame =
        CGRectMake(1, 1, size.width - 2, kVICardTitleHeight - 1);
    _picture.frame = CGRectOffset(_picture.frame, 0, kVICardTitleHeight - kEdge);
    const CGFloat most = size.height - kEdge - _picture.frame.origin.y;
    if (_picture.frame.size.height > most) {
      const CGRect shown = _picture.layer.contentsRect;
      _picture.layer.contentsRect = CGRectMake(
          0, 0, 1, shown.size.height * most / _picture.frame.size.height);
      CGRect frame = _picture.frame;
      frame.size.height = most;
      _picture.frame = frame;
    }
    _icon.frame = CGRectMake(10, 8, 16, 16);
    _record.center = CGPointMake(25, 22);
    _title.frame = CGRectMake(34, 2, size.width - 34 - 42, 28);
    _close.frame = CGRectMake(size.width - 40, 0, 40, 32);
    return;
  }
  const CGFloat title = MAX(170, floor(size.width * 0.58));
  const CGFloat x = size.width - title;
  _titleGround.frame = CGRectMake(x, 3, title - 2, kVICardTitleHeight - 3);
  _icon.frame = CGRectMake(x + 25, 9, 16, 16);
  _record.center = CGPointMake(x + 40, 23);
  _title.frame = CGRectMake(x + 46, 3, title - 46 - 38, 28);
  _close.frame = CGRectMake(size.width - 40, 0, 40, 34);
}

@end

// --- The stack --------------------------------------------------------------

// (The cards' taps and throws: gestureRecognizer:shouldReceiveTouch:.)
@interface VITabStack () <UIGestureRecognizerDelegate>
@end

@implementation VITabStack {
  __weak VIBrowserController* _browser;
  UIImageView* _ground;
  UIButton* _add;
  UIButton* _closeAll;
  UIButton* _done;
  UIScrollView* _scroller;
  NSMutableArray* _cards;
  BOOL _placed;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithFrame:CGRectZero])) {
    _browser = browser;
    self.clipsToBounds = YES;
    self.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _ground = [[UIImageView alloc] init];
    [self addSubview:_ground];
    _scroller = [[UIScrollView alloc] init];
    _scroller.alwaysBounceVertical = YES;
    _scroller.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    [self addSubview:_scroller];
    _add = [UIButton buttonWithType:UIButtonTypeCustom];
    _add.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    _add.titleEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 0);
    _add.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 4);
    _add.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    _add.showsTouchWhenHighlighted = YES;
    [_add addTarget:self
                  action:@selector(addTab)
        forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_add];
    _closeAll = [UIButton buttonWithType:UIButtonTypeCustom];
    _closeAll.titleLabel.font = [UIFont systemFontOfSize:14];
    _closeAll.titleLabel.adjustsFontSizeToFitWidth = YES;
    _closeAll.showsTouchWhenHighlighted = YES;
    [_closeAll addTarget:self
                  action:@selector(closeAll)
        forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_closeAll];
    _done = [UIButton buttonWithType:UIButtonTypeCustom];
    _done.accessibilityLabel = L(@"Done");
    _done.showsTouchWhenHighlighted = YES;
    [_done addTarget:self
                  action:@selector(done)
        forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_done];
    _cards = [NSMutableArray array];
  }
  return self;
}

- (void)addTab {
  [_browser newTab];
}

- (void)done {
  [_browser selectTab:_browser.selectedTab];
}

- (void)closeAll {
  [_browser closeAllTabs];
}

- (void)cardTapped:(UITapGestureRecognizer*)tap {
  [_browser selectTab:static_cast<VITabCard*>(tap.view).tab];
}

// A card's tap selects its tab, but not a tap on its close button. UIKit
// gives a button its tap over its parent's recognizer from iOS 6 on, but
// only to an app linked for iOS 6 or later: Venetium, linked for iOS 5,
// had the card's recognizer take every tap, and the close buttons did
// nothing on any iOS.
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)recognizer
       shouldReceiveTouch:(UITouch*)touch {
  for (UIView* view = touch.view; view && view != recognizer.view;
       view = view.superview) {
    if ([view isKindOfClass:[UIControl class]]) {
      return NO;
    }
  }
  return YES;
}

// (Up and down scrolls the stack.)
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)recognizer {
  if (![recognizer isKindOfClass:[UIPanGestureRecognizer class]]) {
    return YES;
  }
  const CGPoint speed =
      [static_cast<UIPanGestureRecognizer*>(recognizer) velocityInView:self];
  return fabs(speed.x) > 1.5 * fabs(speed.y);
}

- (void)cardThrown:(UIPanGestureRecognizer*)pan {
  VITabCard* card = static_cast<VITabCard*>(pan.view);
  const CGFloat width = card.bounds.size.width;
  const CGFloat moved = [pan translationInView:self].x;
  if (pan.state == UIGestureRecognizerStateChanged) {
    card.transform = CGAffineTransformMakeTranslation(moved, 0);
    card.alpha = 1 - 0.7 * MIN(1, fabs(moved) / width);
    return;
  }
  if (pan.state != UIGestureRecognizerStateEnded &&
      pan.state != UIGestureRecognizerStateCancelled) {
    return;
  }
  const CGFloat speed = [pan velocityInView:self].x;
  const BOOL out =
      pan.state == UIGestureRecognizerStateEnded &&
      (fabs(moved) > width * 0.4 || (fabs(speed) > 700 && speed * moved > 0));
  if (out) {
    [self closeCard:card to:moved > 0 ? width * 1.2 : -width * 1.2];
    return;
  }
  [UIView animateWithDuration:0.2
                   animations:^{
                     card.transform = CGAffineTransformIdentity;
                     card.alpha = 1;
                   }];
}

- (void)closeTapped:(UIButton*)button {
  VITabCard* card = static_cast<VITabCard*>(button.superview);
  [self closeCard:card to:card.bounds.size.width * 1.2];
}

- (void)closeCard:(VITabCard*)card to:(CGFloat)away {
  VITab* tab = card.tab;
  card.userInteractionEnabled = NO;
  [UIView animateWithDuration:0.18
      animations:^{
        card.alpha = 0;
        card.transform = CGAffineTransformMakeTranslation(away, 0);
      }
      completion:^(BOOL) {
        [self->_browser closeTab:tab];
      }];
}

- (void)reload {
  UIColor* white = [UIColor whiteColor];
  _ground.image = VIStackImage();
  [_add setImage:VIIconImage(VIIconPlus, 20, white)
        forState:UIControlStateNormal];
  [_add setTitle:L(@"New tab") forState:UIControlStateNormal];
  [_closeAll setTitleColor:[UIColor colorWithWhite:0.75 alpha:1]
                  forState:UIControlStateNormal];
  [_closeAll setTitle:L(@"Close all") forState:UIControlStateNormal];
  NSArray* tabs = _browser.tabs;
  [_done setImage:VITabCountImage(tabs.count, white, nil)
         forState:UIControlStateNormal];
  for (UIView* card in _cards) {
    [card removeFromSuperview];
  }
  [_cards removeAllObjects];
  for (VITab* tab in tabs) {
    VITabCard* card =
        [[VITabCard alloc] initWithTab:tab front:tab == _browser.selectedTab];
    [card.close addTarget:self
                   action:@selector(closeTapped:)
         forControlEvents:UIControlEventTouchUpInside];
    UITapGestureRecognizer* tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(cardTapped:)];
    tap.delegate = self;
    [card addGestureRecognizer:tap];
    UIPanGestureRecognizer* pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(cardThrown:)];
    pan.delegate = self;
    [card addGestureRecognizer:pan];
    [_scroller addSubview:card];
    [_cards addObject:card];
  }
  [self setNeedsLayout];
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  const CGFloat inset = VIStatusBarInset(self);
  _ground.frame = self.bounds;
  [_add sizeToFit];
  // (Its title stands apart from its plus, of which UIKit counts nothing.)
  _add.frame = CGRectMake(
      0, inset, MIN(_add.bounds.size.width + 12, size.width - 140), kBarHeight);
  _done.frame = CGRectMake(size.width - 48, inset, 48, kBarHeight);
  _closeAll.frame = CGRectMake(size.width - 48 - 92, inset, 90, kBarHeight);
  const CGFloat top = inset + kBarHeight;
  const CGFloat room = size.height - top;
  _scroller.frame = CGRectMake(0, top, size.width, room);
  const NSUInteger count = _cards.count;
  if (!count) {
    return;
  }
  const CGFloat width = MIN(size.width - 20, 560);
  // (No higher than a page's picture is at this width.)
  const CGFloat height = floor(
      MIN(width * (size.height - kVIToolbarHeight) / size.width + 2 * kEdge,
          MAX(kMostDown, room * 0.86)));
  const CGFloat down =
      MAX(kLeastDown, MIN(kMostDown, floor((room - 90) / MIN(count, 4))));
  const CGFloat left = floor((size.width - width) / 2);
  CGFloat y = kShadow;
  CGFloat front = 0;
  for (VITabCard* card in _cards) {
    // (Not its frame, which it may be moved out of.)
    card.bounds = CGRectMake(0, 0, width, height);
    card.center = CGPointMake(left + width / 2, y + height / 2);
    if (card.tab == _browser.selectedTab) {
      front = y;
    }
    y += down;
  }
  _scroller.contentSize = CGSizeMake(size.width, y - down + height + 10);
  if (!_placed) {
    _placed = YES;
    const CGFloat most = MAX(0, _scroller.contentSize.height - room);
    _scroller.contentOffset =
        CGPointMake(0, MAX(0, MIN(most, front - room / 3)));
  }
}

@end
