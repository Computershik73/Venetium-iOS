// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import <QuartzCore/QuartzCore.h>

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

constexpr CGFloat kBarHeight = 48;
constexpr CGFloat kGap = 12;
constexpr CGFloat kCardHeader = 34;

}  // namespace

// A tab: its title and a close button over its page's picture.
@interface VITabCard : UIView
@property(nonatomic, strong) VITab* tab;
@property(nonatomic, strong) UILabel* title;
@property(nonatomic, strong) UIButton* close;
@property(nonatomic, strong) UIImageView* picture;
@end

@implementation VITabCard

@synthesize tab = _tab;
@synthesize title = _title;
@synthesize close = _close;
@synthesize picture = _picture;

- (void)layoutSubviews {
  [super layoutSubviews];
  CGSize size = self.bounds.size;
  _title.frame = CGRectMake(10, 0, size.width - 10 - 34, kCardHeader);
  _close.frame = CGRectMake(size.width - 36, 0, 36, kCardHeader);
  // The picture as wide as the card, its top at the top (the page's top, as
  // Chrome's cards show): the card cuts off the rest.
  CGFloat height = size.height - kCardHeader;
  UIImage* image = _picture.image;
  if (image.size.width > 0) {
    height = MAX(height, size.width * image.size.height / image.size.width);
  }
  _picture.frame = CGRectMake(0, kCardHeader, size.width, height);
}

@end

// (The cards' taps: vi_tab_grid.mm's gestureRecognizer:shouldReceiveTouch:.)
@interface VITabGrid () <UIGestureRecognizerDelegate>
@end

@implementation VITabGrid {
  __weak VIBrowserController* _browser;
  UIView* _bar;
  UIButton* _add;
  UILabel* _count;
  UIButton* _done;
  UIButton* _closeAll;
  UIScrollView* _scroller;
  NSMutableArray* _cards;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithFrame:CGRectZero])) {
    _browser = browser;
    self.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scroller = [[UIScrollView alloc] init];
    _scroller.alwaysBounceVertical = YES;
    [self addSubview:_scroller];
    _bar = [[UIView alloc] init];
    [self addSubview:_bar];
    _add = [UIButton buttonWithType:UIButtonTypeCustom];
    _add.showsTouchWhenHighlighted = YES;
    [_add addTarget:self
                  action:@selector(addTab)
        forControlEvents:UIControlEventTouchUpInside];
    [_bar addSubview:_add];
    _count = [[UILabel alloc] init];
    _count.font = [UIFont boldSystemFontOfSize:17];
    _count.textAlignment = NSTextAlignmentCenter;
    _count.backgroundColor = [UIColor clearColor];
    [_bar addSubview:_count];
    _closeAll = [UIButton buttonWithType:UIButtonTypeCustom];
    _closeAll.titleLabel.font = [UIFont systemFontOfSize:15];
    _closeAll.titleLabel.adjustsFontSizeToFitWidth = YES;
    [_closeAll addTarget:self
                  action:@selector(closeAll)
        forControlEvents:UIControlEventTouchUpInside];
    [_bar addSubview:_closeAll];
    _done = [UIButton buttonWithType:UIButtonTypeCustom];
    _done.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    _done.titleLabel.adjustsFontSizeToFitWidth = YES;
    [_done addTarget:self
                  action:@selector(done)
        forControlEvents:UIControlEventTouchUpInside];
    [_bar addSubview:_done];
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
  VITabCard* card = static_cast<VITabCard*>(tap.view);
  [_browser selectTab:card.tab];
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

- (void)closeTapped:(UIButton*)button {
  VITabCard* card = static_cast<VITabCard*>(button.superview);
  VITab* tab = card.tab;
  [UIView animateWithDuration:0.15
      animations:^{
        card.alpha = 0;
        card.transform = CGAffineTransformMakeScale(0.8, 0.8);
      }
      completion:^(BOOL) {
        [self->_browser closeTab:tab];
      }];
}

- (void)reload {
  VIPalette* palette = [VIPalette current];
  self.backgroundColor = palette.ground;
  _bar.backgroundColor = palette.toolbar;
  [_add setImage:VIIconImage(VIIconPlus, 24, palette.icon)
        forState:UIControlStateNormal];
  _count.textColor = palette.text;
  [_done setTitleColor:palette.accent forState:UIControlStateNormal];
  [_closeAll setTitleColor:palette.secondaryText
                  forState:UIControlStateNormal];
  [_closeAll setTitle:L(@"Close all") forState:UIControlStateNormal];
  [_done setTitle:L(@"Done") forState:UIControlStateNormal];
  NSArray* tabs = _browser.tabs;
  // (No plural to put in every language's form.)
  _count.text = [NSString
      stringWithFormat:L(@"Tabs: %lu"), (unsigned long)tabs.count];
  for (UIView* card in _cards) {
    [card removeFromSuperview];
  }
  [_cards removeAllObjects];
  for (VITab* tab in tabs) {
    VITabCard* card = [[VITabCard alloc] init];
    card.tab = tab;
    card.backgroundColor = palette.card;
    card.layer.cornerRadius = 10;
    card.clipsToBounds = YES;
    BOOL selected = tab == _browser.selectedTab;
    card.layer.borderWidth = selected ? 3 : 0;
    card.layer.borderColor = palette.accent.CGColor;
    card.title = [[UILabel alloc] init];
    card.title.text = [tab displayTitle];
    card.title.font = [UIFont systemFontOfSize:13];
    card.title.textColor = palette.text;
    card.title.backgroundColor = [UIColor clearColor];
    [card addSubview:card.title];
    card.close = [UIButton buttonWithType:UIButtonTypeCustom];
    [card.close setImage:VIIconImage(VIIconClose, 16, palette.icon)
                forState:UIControlStateNormal];
    [card.close addTarget:self
                   action:@selector(closeTapped:)
         forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:card.close];
    card.picture = [[UIImageView alloc] init];
    card.picture.backgroundColor = palette.toolbar;
    card.picture.contentMode = UIViewContentModeScaleAspectFill;
    card.picture.clipsToBounds = YES;
    card.picture.image = tab.thumbnail;
    [card addSubview:card.picture];
    UITapGestureRecognizer* tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(cardTapped:)];
    tap.delegate = self;
    [card addGestureRecognizer:tap];
    [_scroller addSubview:card];
    [_cards addObject:card];
  }
  [self setNeedsLayout];
}

- (void)layoutSubviews {
  [super layoutSubviews];
  CGSize size = self.bounds.size;
  CGFloat inset = VIStatusBarInset(self);
  _bar.frame = CGRectMake(0, 0, size.width, inset + kBarHeight);
  _add.frame = CGRectMake(2, inset, 48, kBarHeight);
  _closeAll.frame = CGRectMake(54, inset, 80, kBarHeight);
  _done.frame = CGRectMake(size.width - 74, inset, 70, kBarHeight);
  _count.frame = CGRectMake(140, inset, size.width - 280, kBarHeight);
  CGFloat top = inset + kBarHeight;
  _scroller.frame = CGRectMake(0, top, size.width, size.height - top);
  NSUInteger columns = MAX(2, (NSUInteger)(size.width / 230));
  CGFloat width = floor((size.width - (columns + 1) * kGap) / columns);
  // (Of the page's shape, a little shorter.)
  CGFloat height =
      floor(kCardHeader + width * MIN(1.4, (size.height - top) / size.width) *
                              0.85);
  CGFloat y = kGap;
  for (NSUInteger i = 0; i < _cards.count; ++i) {
    UIView* card = [_cards objectAtIndex:i];
    card.frame = CGRectMake(kGap + (i % columns) * (width + kGap),
                            kGap + (i / columns) * (height + kGap), width,
                            height);
    y = CGRectGetMaxY(card.frame) + kGap;
  }
  _scroller.contentSize = CGSizeMake(size.width, y);
}

@end
