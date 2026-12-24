// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import <QuartzCore/QuartzCore.h>

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

constexpr CGFloat kWidth = 288;
constexpr CGFloat kIconRowHeight = 56;
constexpr CGFloat kItemHeight = 48;
// The card keeps off the screen's edges (and the status bar) by this.
constexpr CGFloat kMargin = 8;
constexpr CGFloat kTopMargin = 24;

UIImage* ColorImage(UIColor* color) {
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(1, 1), YES, 1);
  [color setFill];
  UIRectFill(CGRectMake(0, 0, 1, 1));
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return image;
}

UIImage* CheckImage(CGFloat size, UIColor* color) {
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0);
  UIBezierPath* path = [UIBezierPath bezierPath];
  [path moveToPoint:CGPointMake(size * 0.22, size * 0.52)];
  [path addLineToPoint:CGPointMake(size * 0.42, size * 0.72)];
  [path addLineToPoint:CGPointMake(size * 0.8, size * 0.3)];
  path.lineWidth = 2;
  path.lineCapStyle = kCGLineCapRound;
  path.lineJoinStyle = kCGLineJoinRound;
  [color setStroke];
  [path stroke];
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return image;
}

// A menu's card, not placed yet.
UIView* Card(VIPalette* palette) {
  UIView* card = [[UIView alloc] init];
  card.backgroundColor = palette.menu;
  card.layer.cornerRadius = 8;
  card.layer.shadowColor = [UIColor blackColor].CGColor;
  card.layer.shadowOpacity = palette.dark ? 0.6 : 0.3;
  card.layer.shadowRadius = 8;
  card.layer.shadowOffset = CGSizeMake(0, 2);
  return card;
}

// A command's row, |y| from the top of what holds it.
UIButton* Row(CGFloat y, VIPalette* palette) {
  UIButton* row = [UIButton buttonWithType:UIButtonTypeCustom];
  row.frame = CGRectMake(0, y, kWidth, kItemHeight);
  [row setBackgroundImage:ColorImage(palette.highlight)
                 forState:UIControlStateHighlighted];
  return row;
}

UILabel* RowTitle(NSString* text, CGFloat left, CGFloat right,
                  VIPalette* palette) {
  UILabel* title = [[UILabel alloc]
      initWithFrame:CGRectMake(left, 0, kWidth - left - right, kItemHeight)];
  title.text = text;
  title.font = [UIFont systemFontOfSize:16];
  // (One size for every command; a long one on two lines.)
  title.numberOfLines = 2;
  title.textColor = palette.text;
  title.backgroundColor = [UIColor clearColor];
  return title;
}

// With its shadow drawn along its edge, which is known.
void PlaceCard(UIView* card, CGRect frame) {
  card.frame = frame;
  card.layer.shadowPath =
      [UIBezierPath bezierPathWithRoundedRect:card.bounds cornerRadius:8]
          .CGPath;
}

void ShowCard(UIView* card) {
  card.alpha = 0;
  card.transform = CGAffineTransformMakeScale(0.92, 0.92);
  [UIView animateWithDuration:0.15
                   animations:^{
                     card.alpha = 1;
                     card.transform = CGAffineTransformIdentity;
                   }];
}

}  // namespace

@implementation VIMenu {
  __weak VIBrowserController* _browser;
  UIView* _card;
}

+ (void)showInView:(UIView*)view
            anchor:(CGRect)anchor
           browser:(VIBrowserController*)browser {
  VIMenu* menu = [[VIMenu alloc] initWithFrame:view.bounds
                                       browser:browser
                                        anchor:anchor];
  [view addSubview:menu];
  ShowCard(menu->_card);
}

- (instancetype)initWithFrame:(CGRect)frame
                      browser:(VIBrowserController*)browser
                       anchor:(CGRect)anchor {
  if ((self = [super initWithFrame:frame])) {
    _browser = browser;
    self.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = [UIColor clearColor];
    [self buildCardAt:anchor];
  }
  return self;
}

- (void)buildCardAt:(CGRect)anchor {
  VIPalette* palette = [VIPalette current];
  VITab* tab = _browser.selectedTab;
  BOOL page = tab && !tab.ntp && tab.shell;

  _card = Card(palette);
  [self addSubview:_card];

  // The first row: Forward, the bookmark star, Share, Reload.
  struct Icon {
    VIIcon icon;
    SEL action;
    BOOL enabled;
  };
  BOOL forward = tab.ntp ? tab.shell != nullptr : tab.canGoForward;
  const Icon icons[] = {
      {VIIconForward, @selector(forward), forward},
      {[_browser isBookmarked] ? VIIconStarFilled : VIIconStar,
       @selector(bookmark), page},
      {VIIconShare, @selector(share), page},
      {tab.loading && page ? VIIconClose : VIIconReload, @selector(reload),
       page},
  };
  const int count = sizeof(icons) / sizeof(icons[0]);
  CGFloat column = kWidth / count;
  for (int i = 0; i < count; ++i) {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(i * column, 4, column, kIconRowHeight - 8);
    UIColor* color = icons[i].icon == VIIconStarFilled ? palette.accent
                                                       : palette.icon;
    [button setImage:VIIconImage(icons[i].icon, 24, color)
            forState:UIControlStateNormal];
    [button setImage:VIIconImage(icons[i].icon, 24, palette.disabledIcon)
            forState:UIControlStateDisabled];
    button.showsTouchWhenHighlighted = YES;
    button.enabled = icons[i].enabled;
    [button addTarget:self
                  action:icons[i].action
        forControlEvents:UIControlEventTouchUpInside];
    [_card addSubview:button];
  }
  UIView* divider = [[UIView alloc]
      initWithFrame:CGRectMake(0, kIconRowHeight, kWidth,
                               1 / [UIScreen mainScreen].scale)];
  divider.backgroundColor = palette.divider;
  [_card addSubview:divider];

  // The commands, in Chrome for Android's order (as Venetium for Windows 10
  // Mobile's menu has them), under the icons; they scroll when the screen
  // is short (a phone on its side).
  struct Item {
    VIIcon icon;
    NSString* title;
    SEL action;
    BOOL enabled;
    int check;  // -1: none
  };
  const Item items[] = {
      {VIIconPlus, L(@"New tab"), @selector(newTab), YES, -1},
      {VIIconClock, L(@"History"), @selector(history), YES, -1},
      {VIIconTrash, L(@"Clear browsing data"), @selector(clearData), YES, -1},
      {VIIconStar, L(@"Bookmarks"), @selector(bookmarks), YES, -1},
      {VIIconTabs, L(@"Recent tabs"), @selector(recentTabs), YES, -1},
      {VIIconSearch, L(@"Find in page"), @selector(find), page, -1},
      {VIIconDesktop, L(@"Desktop site"), @selector(desktop), page,
       [_browser isDesktopSite] ? 1 : 0},
      {VIIconShield, L(@"Block ads"), @selector(adBlock), page,
       [_browser isAdBlockOn] ? 1 : 0},
      {VIIconSettings, L(@"Settings"), @selector(settings), YES, -1},
      {VIIconInfo, L(@"About Venetium"), @selector(about), YES, -1},
  };
  UIScrollView* list = [[UIScrollView alloc] init];
  list.backgroundColor = [UIColor clearColor];
  [_card addSubview:list];
  CGFloat y = 4;
  for (const Item& item : items) {
    UIButton* row = Row(y, palette);
    [row addTarget:self
                  action:item.action
        forControlEvents:UIControlEventTouchUpInside];
    row.enabled = item.enabled;
    UIImageView* icon = [[UIImageView alloc]
        initWithImage:VIIconImage(item.icon, 22, palette.icon)];
    icon.frame = CGRectMake(16, 13, 22, 22);
    [row addSubview:icon];
    [row addSubview:RowTitle(item.title, 56, item.check >= 0 ? 48 : 12,
                             palette)];
    if (item.check >= 0) {
      UIView* box =
          [[UIView alloc] initWithFrame:CGRectMake(kWidth - 38, 15, 18, 18)];
      box.layer.cornerRadius = 2;
      box.layer.borderWidth = 2;
      box.userInteractionEnabled = NO;
      if (item.check) {
        box.backgroundColor = palette.accent;
        box.layer.borderColor = palette.accent.CGColor;
        UIImageView* mark = [[UIImageView alloc]
            initWithImage:CheckImage(18, palette.menu)];
        mark.frame = CGRectMake(-2, -2, 18, 18);
        [box addSubview:mark];
      } else {
        box.layer.borderColor = palette.icon.CGColor;
      }
      [row addSubview:box];
    }
    if (!item.enabled) {
      for (UIView* view in row.subviews) {
        view.alpha = 0.4;
      }
    }
    [list addSubview:row];
    y += kItemHeight;
  }
  CGFloat listHeight = y + 4;
  list.contentSize = CGSizeMake(kWidth, listHeight);

  // Down from the menu button, or up from it when the toolbar is at the
  // bottom; as tall as the screen lets it be.
  CGFloat screenHeight = self.bounds.size.height;
  BOOL up = CGRectGetMidY(anchor) > screenHeight / 2;
  CGFloat room = up ? CGRectGetMaxY(anchor) - 4 - kTopMargin
                    : screenHeight - kMargin - (CGRectGetMinY(anchor) + 4);
  listHeight = MAX(kItemHeight, MIN(listHeight, room - kIconRowHeight));
  list.frame = CGRectMake(0, kIconRowHeight, kWidth, listHeight);
  if (list.contentSize.height > listHeight) {
    [list flashScrollIndicators];
  }
  CGFloat height = kIconRowHeight + listHeight;
  CGFloat right = MIN(CGRectGetMaxX(anchor), self.bounds.size.width - 6);
  CGFloat top = up ? CGRectGetMaxY(anchor) - 4 - height
                   : CGRectGetMinY(anchor) + 4;
  PlaceCard(_card, CGRectMake(right - kWidth, top, kWidth, height));
  // (Scaled from its corner by the menu button.)
  _card.layer.anchorPoint = CGPointMake(1, up ? 1 : 0);
  _card.frame = CGRectMake(right - kWidth, top, kWidth, height);
}

- (void)touchesEnded:(NSSet*)touches withEvent:(UIEvent*)event {
  [self dismissThen:nil];
}

- (void)dismissThen:(void (^)(void))then {
  [UIView animateWithDuration:0.1
      animations:^{
        self.alpha = 0;
      }
      completion:^(BOOL) {
        [self removeFromSuperview];
      }];
  if (then) {
    then();
  }
}

- (void)forward {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser goForward];
  }];
}

- (void)bookmark {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser toggleBookmark];
  }];
}

- (void)share {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser share:nil];
  }];
}

- (void)reload {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser reloadOrStop];
  }];
}

- (void)newTab {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser newTab];
  }];
}

- (void)history {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showHistory];
  }];
}

- (void)bookmarks {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showBookmarks];
  }];
}

- (void)find {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showFindBar];
  }];
}

- (void)desktop {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser toggleDesktopSite];
  }];
}

- (void)adBlock {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser toggleAdBlockForSite];
  }];
}

- (void)settings {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showSettings];
  }];
}

- (void)clearData {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showClearBrowsingData];
  }];
}

- (void)recentTabs {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showRecentTabs];
  }];
}

- (void)about {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showAbout];
  }];
}

@end

// The one shown.
static __weak VIContextMenu* g_context_menu = nil;

@implementation VIContextMenu {
  UIView* _card;
  void (^_chosen)(NSUInteger);
  // The size it was placed for.
  CGSize _size;
}

+ (void)showInView:(UIView*)view
             point:(CGPoint)point
              area:(CGRect)area
             title:(NSString*)title
          commands:(NSArray*)commands
            chosen:(void (^)(NSUInteger))chosen {
  [g_context_menu removeFromSuperview];
  VIContextMenu* menu = [[VIContextMenu alloc] initWithFrame:view.bounds];
  menu->_chosen = [chosen copy];
  menu->_size = view.bounds.size;
  menu.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  menu.backgroundColor = [UIColor clearColor];
  [menu buildCardWithTitle:title commands:commands];
  [menu placeCardAt:point area:area];
  [view addSubview:menu];
  g_context_menu = menu;
  ShowCard(menu->_card);
}

- (void)buildCardWithTitle:(NSString*)title commands:(NSArray*)commands {
  VIPalette* palette = [VIPalette current];
  _card = Card(palette);
  [self addSubview:_card];
  CGFloat y = 4;
  if (title.length) {
    UILabel* label =
        [[UILabel alloc] initWithFrame:CGRectMake(16, 8, kWidth - 32, 36)];
    label.text = title;
    label.font = [UIFont systemFontOfSize:13];
    label.numberOfLines = 2;
    label.textColor = palette.secondaryText;
    label.backgroundColor = [UIColor clearColor];
    [_card addSubview:label];
    UIView* divider = [[UIView alloc]
        initWithFrame:CGRectMake(0, 51, kWidth,
                                 1 / [UIScreen mainScreen].scale)];
    divider.backgroundColor = palette.divider;
    [_card addSubview:divider];
    y = 56;
  }
  for (NSUInteger i = 0; i < commands.count; ++i) {
    UIButton* row = Row(y, palette);
    row.tag = i;
    [row addTarget:self
                  action:@selector(tapped:)
        forControlEvents:UIControlEventTouchUpInside];
    [row addSubview:RowTitle([commands objectAtIndex:i], 16, 16, palette)];
    [_card addSubview:row];
    y += kItemHeight;
  }
  _card.frame = CGRectMake(0, 0, kWidth, y + 4);
}

// Under the finger, or over it where there is no room under it: what was
// pressed stays in sight.
- (void)placeCardAt:(CGPoint)point area:(CGRect)area {
  constexpr CGFloat kFromFinger = 24;
  const CGFloat height = _card.bounds.size.height;
  const CGFloat bottom = CGRectGetMaxY(area) - kMargin - height;
  CGFloat top = point.y + kFromFinger;
  if (top > bottom) {
    top = point.y - kFromFinger - height;
  }
  top = MAX(CGRectGetMinY(area) + kMargin, MIN(top, bottom));
  const CGFloat left =
      MAX(CGRectGetMinX(area) + kMargin,
          MIN(point.x - kWidth / 2, CGRectGetMaxX(area) - kMargin - kWidth));
  PlaceCard(_card, CGRectMake(floor(left), floor(top), kWidth, height));
}

// (The interface has turned: the card is where it no longer belongs. Not
// closed in here, where the views' sizes are being set.)
- (void)layoutSubviews {
  [super layoutSubviews];
  if (!CGSizeEqualToSize(self.bounds.size, _size)) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self removeFromSuperview];
    });
  }
}

- (void)touchesEnded:(NSSet*)touches withEvent:(UIEvent*)event {
  // (Beside the card, or on its title.)
  if (!CGRectContainsPoint(_card.frame,
                           [[touches anyObject] locationInView:self])) {
    [self close];
  }
}

- (void)close {
  // (No second tap while it goes.)
  self.userInteractionEnabled = NO;
  [UIView animateWithDuration:0.1
      animations:^{
        self.alpha = 0;
      }
      completion:^(BOOL) {
        [self removeFromSuperview];
      }];
}

- (void)tapped:(UIButton*)row {
  void (^chosen)(NSUInteger) = _chosen;
  [self close];
  if (chosen) {
    chosen(row.tag);
  }
}

@end
