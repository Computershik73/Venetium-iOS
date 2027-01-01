// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include <math.h>

#include <iterator>
#include <vector>

#import <QuartzCore/QuartzCore.h>

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_extensions_ui.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

// A card is as wide as its longest command, within these.
constexpr CGFloat kLeastWidth = 225;
constexpr CGFloat kMostWidth = 290;
constexpr CGFloat kIconRowHeight = 48;
constexpr CGFloat kSide = 14;
constexpr CGFloat kCheck = 18;
constexpr CGFloat kRadius = 5;
constexpr CGFloat kExtensionIcon = 22;
// The card's arrow, to the menu's button.
constexpr CGFloat kArrow = 10;
// The card keeps off the screen's edges (and the status bar) by this.
constexpr CGFloat kMargin = 6;
constexpr CGFloat kTopMargin = 24;

CGFloat RowHeight() {
  return VIIsPad() ? 50 : 44;
}

UIFont* RowFont() {
  return [UIFont systemFontOfSize:17];
}

UIImage* CheckImage(CGFloat size, UIColor* color) {
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0);
  UIBezierPath* path = [UIBezierPath bezierPath];
  [path moveToPoint:CGPointMake(size * 0.14, size * 0.54)];
  [path addLineToPoint:CGPointMake(size * 0.4, size * 0.78)];
  [path addLineToPoint:CGPointMake(size * 0.86, size * 0.2)];
  path.lineWidth = 2.5;
  path.lineJoinStyle = kCGLineJoinRound;
  [color setStroke];
  [path stroke];
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return image;
}

CGFloat WidthFor(NSArray* titles, CGFloat besides) {
  CGFloat width = kLeastWidth;
  for (NSString* title in titles) {
    width = MAX(width, ceil([title sizeWithFont:RowFont()].width) + besides);
  }
  return MIN(width, kMostWidth);
}

// A command's row, |y| from the top of what holds it, with a line over it
// unless it is the first.
UIButton* Row(CGFloat y, CGFloat width, BOOL first, VIPalette* palette) {
  UIButton* row = [UIButton buttonWithType:UIButtonTypeCustom];
  row.frame = CGRectMake(0, y, width, RowHeight());
  [row setBackgroundImage:VIColorImage(palette.highlight)
                 forState:UIControlStateHighlighted];
  if (!first) {
    UIView* line =
        [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, VIHairline())];
    line.backgroundColor = palette.menuEdge;
    line.userInteractionEnabled = NO;
    [row addSubview:line];
  }
  return row;
}

UILabel* RowTitle(NSString* text, CGFloat width, VIPalette* palette) {
  UILabel* title = [[UILabel alloc]
      initWithFrame:CGRectMake(kSide, 0, width - 2 * kSide, RowHeight())];
  title.text = text;
  title.font = RowFont();
  // (One size for every command, but for a very long one.)
  title.adjustsFontSizeToFitWidth = YES;
  title.minimumFontSize = 13;
  title.textColor = palette.text;
  title.backgroundColor = [UIColor clearColor];
  return title;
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

// --- A card -----------------------------------------------------------------

@implementation VICard {
  CAShapeLayer* _shape;
}

- (instancetype)init {
  if ((self = [super initWithFrame:CGRectZero])) {
    VIPalette* palette = [VIPalette current];
    _shape = [CAShapeLayer layer];
    _shape.fillColor = palette.menu.CGColor;
    _shape.strokeColor = palette.menuEdge.CGColor;
    _shape.lineWidth = VIHairline();
    _shape.shadowColor = [UIColor blackColor].CGColor;
    _shape.shadowOpacity = palette.dark ? 0.7 : VIFlatLook() ? 0.35 : 0.45;
    _shape.shadowRadius = 7;
    _shape.shadowOffset = CGSizeMake(0, 3);
    [self.layer addSublayer:_shape];
    _inside = [[UIView alloc] init];
    _inside.clipsToBounds = YES;
    _inside.layer.cornerRadius = VIFlatLook() ? 2 : kRadius;
    [self addSubview:_inside];
  }
  return self;
}

- (void)placeBox:(CGRect)box arrowAt:(CGPoint)at {
  self.frame = box;
  _inside.frame = self.bounds;
  const CGFloat width = box.size.width;
  const CGFloat height = box.size.height;
  UIBezierPath* path = [UIBezierPath bezierPathWithRoundedRect:self.bounds
                                                  cornerRadius:VIFlatLook()
                                                                   ? 2
                                                                   : kRadius];
  // (No arrow on a sheet of the flat look.)
  if (!isnan(at.x) && !VIFlatLook()) {
    const BOOL over = at.y < CGRectGetMidY(box);
    const CGFloat x = MAX(kRadius + kArrow,
                          MIN(at.x - box.origin.x, width - kRadius - kArrow));
    // (One outline, clockwise from the upper left corner.)
    path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(0, kRadius)];
    [path addArcWithCenter:CGPointMake(kRadius, kRadius)
                    radius:kRadius
                startAngle:M_PI
                  endAngle:1.5 * M_PI
                 clockwise:YES];
    if (over) {
      [path addLineToPoint:CGPointMake(x - kArrow, 0)];
      [path addLineToPoint:CGPointMake(x, -kArrow)];
      [path addLineToPoint:CGPointMake(x + kArrow, 0)];
    }
    [path addArcWithCenter:CGPointMake(width - kRadius, kRadius)
                    radius:kRadius
                startAngle:1.5 * M_PI
                  endAngle:0
                 clockwise:YES];
    [path addArcWithCenter:CGPointMake(width - kRadius, height - kRadius)
                    radius:kRadius
                startAngle:0
                  endAngle:0.5 * M_PI
                 clockwise:YES];
    if (!over) {
      [path addLineToPoint:CGPointMake(x + kArrow, height)];
      [path addLineToPoint:CGPointMake(x, height + kArrow)];
      [path addLineToPoint:CGPointMake(x - kArrow, height)];
    }
    [path addArcWithCenter:CGPointMake(kRadius, height - kRadius)
                    radius:kRadius
                startAngle:0.5 * M_PI
                  endAngle:M_PI
                 clockwise:YES];
    [path closePath];
  }
  _shape.path = path.CGPath;
  _shape.shadowPath = path.CGPath;
}

@end

// --- The menu ---------------------------------------------------------------

@implementation VIMenu {
  __weak VIBrowserController* _browser;
  VICard* _card;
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

// What a narrow toolbar has no room for, as icons in the menu's first row.
- (void)addIconsTo:(UIView*)view width:(CGFloat)width {
  VIPalette* palette = [VIPalette current];
  VITab* tab = _browser.selectedTab;
  const BOOL page = tab && !tab.ntp && tab.shell;
  struct Icon {
    VIIcon icon;
    SEL action;
    BOOL enabled;
    NSString* name;
  };
  const BOOL forward = tab.ntp ? tab.shell != nullptr : tab.canGoForward;
  const Icon icons[] = {
      {VIIconForward, @selector(forward), forward, L(@"Forward")},
      {[_browser isBookmarked] ? VIIconStarFilled : VIIconStar,
       @selector(bookmark),
       page,
       L(@"Bookmarks")},
      {VIIconHome, @selector(home), !tab.ntp, L(@"Home page")},
      {VIIconShare, @selector(share), page, L(@"Share")},
      {tab.loading && page ? VIIconClose : VIIconReload, @selector(reload),
       page, L(@"Reload")},
  };
  const int count = sizeof(icons) / sizeof(icons[0]);
  const CGFloat column = floor(width / count);
  for (int i = 0; i < count; ++i) {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame =
        CGRectMake(i * column, 0, i == count - 1 ? width - i * column : column,
                   kIconRowHeight);
    UIColor* color =
        icons[i].icon == VIIconStarFilled ? palette.accent : palette.icon;
    [button setImage:VIBarIconImage(icons[i].icon, 24, color, palette.iconLight)
            forState:UIControlStateNormal];
    [button setImage:VIIconImage(icons[i].icon, 24, palette.disabledIcon)
            forState:UIControlStateDisabled];
    [button setBackgroundImage:VIColorImage(palette.highlight)
                      forState:UIControlStateHighlighted];
    button.accessibilityLabel = icons[i].name;
    button.enabled = icons[i].enabled;
    [button addTarget:self
                  action:icons[i].action
        forControlEvents:UIControlEventTouchUpInside];
    [view addSubview:button];
  }
  UIView* line =
      [[UIView alloc] initWithFrame:CGRectMake(0, kIconRowHeight - VIHairline(),
                                               width, VIHairline())];
  line.backgroundColor = palette.menuEdge;
  [view addSubview:line];
}

- (void)buildCardAt:(CGRect)anchor {
  VIPalette* palette = [VIPalette current];
  VITab* tab = _browser.selectedTab;
  const BOOL page = tab && !tab.ntp && tab.shell;
  const BOOL wide = self.bounds.size.width >= 600;

  // The commands, in the order of Chrome for iOS's; they scroll when the screen
  // is short.
  struct Item {
    NSString* title;
    SEL action;
    BOOL enabled;
    int check;  // -1: none
    // (An extension that is pinned.)
    VIExtensionRow* extension = nil;
  };
  std::vector<Item> items = {
      {L(@"New tab"), @selector(newTab), YES, -1},
      {L(@"Bookmarks"), @selector(bookmarks), YES, -1},
      {L(@"Recent tabs"), @selector(recentTabs), YES, -1},
      {L(@"History"), @selector(history), YES, -1},
      {L(@"Downloads"), @selector(downloads), YES, -1},
  };
  if (wide) {
    items.push_back({ L(@"Share"), @selector(share), page, -1 });
  }
  const Item others[] = {
      {L(@"Find in page"), @selector(find), page, -1},
      {L(@"Full screen"), @selector(fullScreen), page, -1},
      {L(@"Desktop site"), @selector(desktop), page,
       [_browser isDesktopSite] ? 1 : 0},
      {L(@"Block ads"), @selector(adBlock), page,
       [_browser isAdBlockOn] ? 1 : 0},
      {L(@"Clear browsing data"), @selector(clearData), YES, -1},
      {L(@"Settings"), @selector(settings), YES, -1},
      {L(@"About Venetium"), @selector(about), YES, -1},
  };
  items.insert(items.end(), std::begin(others), std::end(others));
  if (VIHasExtensions()) {
    // (Below "Block ads", the last of what is done with the page; the pinned
    // ones under it.)
    std::vector<Item> rows = {
        {L(@"Extensions"), @selector(extensions), YES, -1}};
    for (VIExtensionRow* row in VIPinnedExtensionRows()) {
      rows.push_back({row.title, @selector(extension:), row.enabled, -1, row});
    }
    items.insert(items.end() - 3, rows.begin(), rows.end());
  }
  NSMutableArray* titles = [NSMutableArray array];
  for (const Item& item : items) {
    [titles addObject:item.title];
  }
  const CGFloat width = MIN(WidthFor(titles, 2 * kSide + kCheck + 8),
                            self.bounds.size.width - 2 * kMargin);

  _card = [[VICard alloc] init];
  [self addSubview:_card];
  const CGFloat above = wide ? 0 : kIconRowHeight;
  if (!wide) {
    [self addIconsTo:_card.inside width:width];
  }
  UIScrollView* list = [[UIScrollView alloc] init];
  list.backgroundColor = [UIColor clearColor];
  [_card.inside addSubview:list];
  CGFloat y = 0;
  for (const Item& item : items) {
    UIButton* row = Row(y, width, y == 0, palette);
    [row addTarget:self
                  action:item.action
        forControlEvents:UIControlEventTouchUpInside];
    row.enabled = item.enabled;
    const CGFloat badge = item.extension ? item.extension.badgeWidth : 0;
    UILabel* title = RowTitle(
        item.title, width - (item.check >= 0 ? kCheck + 8 : 0), palette);
    if (item.extension) {
      const CGFloat left = kSide + kExtensionIcon + 10;
      title.frame = CGRectMake(
          left, 0, width - left - kSide - (badge ? badge + 8 : 0), RowHeight());
      UIImageView* icon =
          [[UIImageView alloc] initWithImage:item.extension.icon];
      icon.frame =
          CGRectMake(kSide, floor((RowHeight() - kExtensionIcon) / 2),
                     kExtensionIcon, kExtensionIcon);
      icon.alpha = item.enabled ? 1 : 0.4;
      [row addSubview:icon];
      if (badge) {
        UIView* mark = [item.extension badgeView];
        mark.center = CGPointMake(width - kSide - badge / 2,
                                  floor(RowHeight() / 2));
        [row addSubview:mark];
      }
      row.accessibilityIdentifier = item.extension.extensionId;
    }
    if (!item.enabled) {
      title.textColor = palette.disabledIcon;
    }
    [row addSubview:title];
    row.accessibilityLabel = item.title;
    if (item.check == 1) {
      UIImageView* mark = [[UIImageView alloc]
          initWithImage:CheckImage(kCheck, item.enabled
                                               ? palette.accent
                                               : palette.disabledIcon)];
      mark.frame =
          CGRectMake(width - kSide - kCheck, floor((RowHeight() - kCheck) / 2),
                     kCheck, kCheck);
      [row addSubview:mark];
    }
    [list addSubview:row];
    y += RowHeight();
  }
  list.contentSize = CGSizeMake(width, y);

  // Down from the menu's button, or up from it where the toolbar is at the
  // bottom; as tall as the screen lets it be.
  const CGSize size = self.bounds.size;
  const BOOL up = CGRectGetMidY(anchor) > size.height / 2;
  const CGFloat point =
      up ? CGRectGetMinY(anchor) + 6 : CGRectGetMaxY(anchor) - 6;
  const CGFloat room =
      up ? point - kArrow - kTopMargin : size.height - kMargin - point - kArrow;
  CGFloat listHeight = MIN(y, room - above);
  if (listHeight < y) {
    // (Half a row at its end says that there are more.)
    listHeight = (floor(listHeight / RowHeight() - 0.5) + 0.5) * RowHeight();
  }
  listHeight = MAX(RowHeight(), listHeight);
  list.frame = CGRectMake(0, above, width, listHeight);
  const CGFloat height = above + listHeight;
  const CGFloat right = MIN(CGRectGetMaxX(anchor), size.width) - kMargin;
  const CGFloat left = MAX(kMargin, right - width);
  const CGRect box = CGRectMake(
      left, up ? point - kArrow - height : point + kArrow, width, height);
  // (Grown out of its corner by the menu's button: the anchor before the
  // frame.)
  _card.layer.anchorPoint = CGPointMake(1, up ? 1 : 0);
  [_card placeBox:box arrowAt:CGPointMake(CGRectGetMidX(anchor), point)];
  if (list.contentSize.height > listHeight) {
    [list flashScrollIndicators];
  }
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

- (void)home {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser goHome];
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

- (void)downloads {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showDownloads];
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

- (void)fullScreen {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser setPageAlone:YES];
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

- (void)extensions {
  VIBrowserController* browser = _browser;
  [self dismissThen:^{
    [browser showExtensions];
  }];
}

- (void)extension:(UIButton*)row {
  NSString* name = row.accessibilityIdentifier;
  [self dismissThen:^{
    VIPressExtension(name);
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
  VICard* _card;
  // The commands: they scroll where the screen is short (a phone on its side).
  UIScrollView* _rows;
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
  _card = [[VICard alloc] init];
  [self addSubview:_card];
  const CGFloat width = WidthFor(commands, 2 * kSide);
  CGFloat y = 0;
  if (title.length) {
    UILabel* label = [[UILabel alloc]
        initWithFrame:CGRectMake(kSide, 6, width - 2 * kSide, 36)];
    label.text = title;
    label.font = [UIFont systemFontOfSize:13];
    label.numberOfLines = 2;
    label.textColor = palette.secondaryText;
    label.backgroundColor = [UIColor clearColor];
    [_card.inside addSubview:label];
    y = 48;
  }
  const CGFloat above = y;
  _rows = [[UIScrollView alloc] init];
  _rows.backgroundColor = [UIColor clearColor];
  [_card.inside addSubview:_rows];
  y = 0;
  for (NSUInteger i = 0; i < commands.count; ++i) {
    UIButton* row = Row(y, width, y == 0 && above == 0, palette);
    row.tag = i;
    [row addTarget:self
                  action:@selector(tapped:)
        forControlEvents:UIControlEventTouchUpInside];
    [row addSubview:RowTitle([commands objectAtIndex:i], width, palette)];
    row.accessibilityLabel = [commands objectAtIndex:i];
    [_rows addSubview:row];
    y += RowHeight();
  }
  _rows.contentSize = CGSizeMake(width, y);
  _rows.frame = CGRectMake(0, above, width, y);
  _card.frame = CGRectMake(0, 0, width, above + y);
}

// Under the finger, or over it where there is no room under it: what was
// pressed stays in sight.
- (void)placeCardAt:(CGPoint)point area:(CGRect)area {
  constexpr CGFloat kFromFinger = 24;
  const CGFloat width = _card.bounds.size.width;
  CGFloat height = _card.bounds.size.height;
  const CGFloat room = area.size.height - 2 * kMargin;
  if (height > room) {
    // (Half a row at its end says that there are more.)
    const CGFloat above = _rows.frame.origin.y;
    const CGFloat rows =
        (floor((room - above) / RowHeight() - 0.5) + 0.5) * RowHeight();
    height = above + MAX(RowHeight(), rows);
    _rows.frame = CGRectMake(0, above, width, height - above);
  }
  const CGFloat bottom = CGRectGetMaxY(area) - kMargin - height;
  CGFloat top = point.y + kFromFinger;
  if (top > bottom) {
    top = point.y - kFromFinger - height;
  }
  top = MAX(CGRectGetMinY(area) + kMargin, MIN(top, bottom));
  const CGFloat left =
      MAX(CGRectGetMinX(area) + kMargin,
          MIN(point.x - width / 2, CGRectGetMaxX(area) - kMargin - width));
  [_card placeBox:CGRectMake(floor(left), floor(top), width, height)
          arrowAt:CGPointMake(NAN, NAN)];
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
