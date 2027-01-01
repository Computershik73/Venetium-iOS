// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The history, the bookmarks and the tabs closed lately: Chrome's own pages
// (chrome://history, ...) are its browser layer's, which content_shell has
// not; native lists stand in for them, as Chrome for iOS has. The settings
// are vi_settings.mm.

#include <math.h>

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_site_icons.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

void VIPaintTable(UITableView* table) {
  VIPalette* palette = [VIPalette current];
  // (A plain list's ground is the theme's: iOS 7 takes nil for clear, and
  // the window under it is black. A grouped one keeps iOS 6's own in the
  // light theme, and has iOS 7's gray from then on.)
  if (table.style == UITableViewStylePlain) {
    table.backgroundColor = palette.dark ? palette.ground : palette.menu;
  } else {
    table.backgroundColor = palette.dark        ? palette.ground
                            : VIFlatLook()      ? VIRGB(0xfafafa)
                            : VISystemIsFlat() ? VIRGB(0xefeff4)
                                                : nil;
  }
  if (palette.dark || VIFlatLook()) {
    table.backgroundView = nil;
  }
  table.separatorColor = palette.divider;
  // (iOS 6's line between two rows of a grouped list has a white one under it.)
  if (table.style == UITableViewStyleGrouped && !VISystemIsFlat()) {
    table.separatorStyle = palette.dark || VIFlatLook()
                               ? UITableViewCellSeparatorStyleSingleLine
                               : UITableViewCellSeparatorStyleSingleLineEtched;
  }
}

// On iOS 10 a cell with a value at its right (UITableViewCellStyleValue1) has its
// words at its very edge, in an app that is shown as iOS 6's are: an iPad 4. Where
// they have their distance nothing is moved.
@interface VIListCell : UITableViewCell
@end

@implementation VIListCell

- (void)layoutSubviews {
  [super layoutSubviews];
  constexpr CGFloat kEdge = 10;
  UILabel* title = self.textLabel;
  UILabel* value = self.detailTextLabel;
  UIImageView* image = self.imageView.image ? self.imageView : nil;
  const CGFloat right = self.contentView.bounds.size.width - kEdge;
  const CGFloat left = image ? CGRectGetMinX(image.frame) : CGRectGetMinX(title.frame);
  const bool value_beside =
      value.text.length && CGRectGetMinX(value.frame) > CGRectGetMinX(title.frame) &&
      fabs(CGRectGetMidY(value.frame) - CGRectGetMidY(title.frame)) < 4;
  if (!title.text.length || left >= kEdge - 2) {
    return;
  }
  const CGFloat by = kEdge - left;
  if (image) {
    image.frame = CGRectOffset(image.frame, by, 0);
  }
  CGRect words = CGRectOffset(title.frame, by, 0);
  CGFloat end = right;
  if (value_beside) {
    CGRect frame = value.frame;
    frame.origin.x = MIN(frame.origin.x, right - frame.size.width);
    // (Too little room for both: the value gives way.)
    const CGFloat least = CGRectGetMinX(words) + MIN(words.size.width, right / 2) + 6;
    if (frame.origin.x < least) {
      frame.size.width = MAX(0, CGRectGetMaxX(frame) - least);
      frame.origin.x = least;
    }
    value.frame = frame;
    end = frame.origin.x - 6;
  } else if (value.text.length) {
    value.frame = CGRectOffset(value.frame, by, 0);
  }
  words.size.width = MIN(words.size.width, end - words.origin.x);
  title.frame = words;
}

@end

UITableViewCell* VINewCell(UITableViewCellStyle style) {
  return [[VIListCell alloc] initWithStyle:style reuseIdentifier:nil];
}

// (Every cell's colours set: an iOS 6 table's labels are otherwise black on
// a cell of no colour.)
void VIPaintCell(UITableViewCell* cell) {
  VIPalette* palette = [VIPalette current];
  cell.backgroundColor = palette.menu;
  cell.textLabel.textColor = palette.text;
  cell.textLabel.backgroundColor = [UIColor clearColor];
  cell.detailTextLabel.textColor = palette.secondaryText;
  cell.detailTextLabel.backgroundColor = [UIColor clearColor];
}

// A list's or the settings' window: it turns with the browser. (UIKit's own stays
// upright in an app of iOS 5's SDK: it turned the screen over a browser that lay
// on its side, and stayed so itself.)
@interface VINavigation : UINavigationController
@end

@implementation VINavigation

// (The status bar's letters are white over the browser; over a light bar of a list
// they are dark while it is there.)
- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  if (self.navigationBar.barStyle == UIBarStyleDefault &&
      kCFCoreFoundationVersionNumber >= 847.2 /* iOS 7.0 */) {
    [[UIApplication sharedApplication]
        setStatusBarStyle:static_cast<UIStatusBarStyle>(
                              kCFCoreFoundationVersionNumber >= 1665.15 /* 13 */
                                  ? 3 /* UIStatusBarStyleDarkContent */
                                  : 0)];
  }
}

- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  [[VIBrowserController sharedController] applyTheme];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:
    (UIInterfaceOrientation)orientation {
  return YES;
}

- (BOOL)shouldAutorotate {
  return YES;
}

- (NSUInteger)supportedInterfaceOrientations {
  return UIInterfaceOrientationMaskAll;
}

@end

// (Before iOS 7 Chrome's own were black in either theme, as the window's
// frame.)
namespace {

// The flat look's bar: one grey, its words dark, its buttons' blue, without boxes.
// The buttons go by UIKit's appearance, which is asked for with every new bar; in
// the other look it is UIKit's own again.
void PaintFlatBar(UINavigationBar* bar, BOOL flat) {
  VIPalette* palette = [VIPalette current];
  UIBarButtonItem* items =
      [UIBarButtonItem appearanceWhenContainedIn:[VINavigation class], nil];
  UIImage* clear = flat ? VIColorImage([UIColor clearColor]) : nil;
  [items setBackgroundImage:clear
                   forState:UIControlStateNormal
                 barMetrics:UIBarMetricsDefault];
  if (!VISystemIsFlat()) {
    [items setBackButtonBackgroundImage:clear
                               forState:UIControlStateNormal
                             barMetrics:UIBarMetricsDefault];
  }
  // (Nothing asked for does not take back what was: the words stayed blue, on a blue
  // button. So what iOS 6 has is asked for.)
  static BOOL was_flat = NO;
  was_flat = was_flat || flat;
  NSDictionary* words = nil;
  if (flat) {
    words = @{
      UITextAttributeTextColor : palette.accent,
      UITextAttributeTextShadowColor : [UIColor clearColor],
    };
  } else if (was_flat && !VISystemIsFlat()) {
    words = @{
      UITextAttributeTextColor : [UIColor whiteColor],
      UITextAttributeTextShadowColor : [UIColor colorWithWhite:0 alpha:0.5],
      UITextAttributeTextShadowOffset :
          [NSValue valueWithUIOffset:UIOffsetMake(0, -1)],
    };
  }
  [items setTitleTextAttributes:words forState:UIControlStateNormal];
  if (!flat) {
    return;
  }
  [bar setBackgroundImage:VIColorImage(palette.barTop)
            forBarMetrics:UIBarMetricsDefault];
  if ([bar respondsToSelector:@selector(setShadowImage:)]) {
    bar.shadowImage = VIColorImage(palette.barEdge);
  }
  if (VISystemIsFlat()) {
    bar.tintColor = palette.accent;
  }
  bar.titleTextAttributes = @{
    UITextAttributeTextColor : palette.text,
    UITextAttributeTextShadowColor : [UIColor clearColor],
  };
}

}  // namespace

// (The sections' heads, blue in the flat look; for our own lists only. iOS 6 and
// later ask for this.)
@implementation UITableViewController (VIFlatHeads)

- (void)tableView:(UITableView*)table
    willDisplayHeaderView:(UIView*)view
               forSection:(NSInteger)section {
  VIPalette* palette = [VIPalette current];
  // (iOS 6's own are for a light ground: a light shadow under gray words.)
  if (!(VIFlatLook() || (palette.dark && !VISystemIsFlat())) ||
      ![self.navigationController isKindOfClass:[VINavigation class]] ||
      ![view respondsToSelector:@selector(textLabel)]) {
    return;
  }
  UILabel* label = [static_cast<UITableViewHeaderFooterView*>(view) textLabel];
  label.textColor = VIFlatLook() ? palette.accent : palette.secondaryText;
  label.shadowColor = [UIColor clearColor];
}

@end

UINavigationController* VIInNavigation(UIViewController* root) {
  UINavigationController* navigation =
      [[VINavigation alloc] initWithRootViewController:root];
  const BOOL flat = VIFlatLook();
  if ([VIPalette current].dark || (!VISystemIsFlat() && !flat)) {
    navigation.navigationBar.barStyle = UIBarStyleBlack;
  }
  PaintFlatBar(navigation.navigationBar, flat);
  return navigation;
}

UIBarButtonItem* VIDoneItem(id target, SEL action) {
  return [[UIBarButtonItem alloc] initWithTitle:L(@"Done")
                                          style:UIBarButtonItemStyleDone
                                         target:target
                                         action:action];
}

namespace {

NSString* ShortURL(NSString* url) {
  for (NSString* scheme in @[ @"https://", @"http://" ]) {
    if ([url hasPrefix:scheme]) {
      url = [url substringFromIndex:scheme.length];
      break;
    }
  }
  return [url stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding]
             ?: url;
}

}  // namespace

void VIPaintPageCell(UITableViewCell* cell, VIPage* page) {
  VIPalette* palette = [VIPalette current];
  VIPaintCell(cell);
  cell.textLabel.text = [page displayTitle];
  cell.textLabel.font = [UIFont systemFontOfSize:15];
  cell.detailTextLabel.text = ShortURL(page.url);
  cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
  cell.detailTextLabel.textColor = palette.link;
  cell.imageView.image = [[VISiteIcons sharedIcons] iconOf:page.url size:16];
  if (palette.dark) {
    UIView* selection = [[UIView alloc] init];
    selection.backgroundColor = palette.highlight;
    cell.selectedBackgroundView = selection;
  }
}

NSArray* VIHistoryByDays() {
  // (The days in the interface's language.)
  NSDateFormatter* format = [[NSDateFormatter alloc] init];
  format.locale =
      [[NSLocale alloc] initWithLocaleIdentifier:VICurrentLanguage()];
  format.dateStyle = NSDateFormatterLongStyle;
  format.timeStyle = NSDateFormatterNoStyle;
  // (A day is named once, not for each of its pages: a formatter is slow.)
  NSTimeZone* zone = [NSTimeZone localTimeZone];
  NSMutableArray* sections = [NSMutableArray array];
  double day = NAN;
  NSMutableArray* current = nil;
  for (VIPage* page in [[VIStore sharedStore] history]) {
    NSDate* date = [NSDate dateWithTimeIntervalSinceReferenceDate:page.time];
    const double pageDay =
        floor((page.time + [zone secondsFromGMTForDate:date]) / (24 * 3600));
    if (pageDay != day) {
      day = pageDay;
      current = [NSMutableArray array];
      [sections addObject:@{
        @"title" : [format stringFromDate:date],
        @"pages" : current
      }];
    }
    [current addObject:page];
  }
  return sections;
}

namespace {

enum ListKind {
  kHistoryList,
  kBookmarksList,
  kRecentTabsList,
};

}  // namespace

// --- The history, the bookmarks, the recent tabs ----------------------------

@interface VIPageList : UITableViewController <UIActionSheetDelegate>
- (instancetype)initWithBrowser:(VIBrowserController*)browser
                           kind:(ListKind)kind;
@end

@implementation VIPageList {
  __weak VIBrowserController* _browser;
  ListKind _kind;
  // Sections (the history's days), each {title, pages}.
  NSArray* _sections;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser
                           kind:(ListKind)kind {
  if ((self = [super initWithStyle:UITableViewStylePlain])) {
    _browser = browser;
    _kind = kind;
    self.title = kind == kHistoryList     ? L(@"History")
                 : kind == kBookmarksList ? L(@"Bookmarks")
                                          : L(@"Recent tabs");
    self.navigationItem.leftBarButtonItem = VIDoneItem(self, @selector(done));
    if (kind != kBookmarksList) {
      self.navigationItem.rightBarButtonItem =
          [[UIBarButtonItem alloc] initWithTitle:L(@"Clear")
                                           style:UIBarButtonItemStylePlain
                                          target:self
                                          action:@selector(clear)];
    }
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.tableView.rowHeight = 48;
  VIPaintTable(self.tableView);
  [self reload];
}

- (void)reload {
  VIStore* store = [VIStore sharedStore];
  if (_kind != kHistoryList) {
    NSArray* pages = _kind == kBookmarksList ? [store bookmarks]
                                             : [store recentlyClosed];
    _sections = pages.count ? @[ @{@"title" : @"", @"pages" : pages} ] : @[];
  } else {
    _sections = VIHistoryByDays();
  }
  self.navigationItem.rightBarButtonItem.enabled = _sections.count > 0;
  [self.tableView reloadData];
}

- (VIPage*)pageAt:(NSIndexPath*)path {
  return [[[_sections objectAtIndex:path.section] objectForKey:@"pages"]
      objectAtIndex:path.row];
}

- (void)done {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)clear {
  BOOL history = _kind == kHistoryList;
  UIActionSheet* sheet = [[UIActionSheet alloc]
               initWithTitle:history ? L(@"Clear the history?")
                                     : L(@"Clear the list of recent tabs?")
                    delegate:self
           cancelButtonTitle:L(@"Cancel")
      destructiveButtonTitle:history ? L(@"Clear history") : L(@"Clear")
           otherButtonTitles:nil];
  [sheet showFromBarButtonItem:self.navigationItem.rightBarButtonItem
                      animated:YES];
}

- (void)actionSheet:(UIActionSheet*)sheet
    clickedButtonAtIndex:(NSInteger)index {
  if (index != sheet.destructiveButtonIndex) {
    return;
  }
  if (_kind == kHistoryList) {
    [[VIStore sharedStore] clearHistory];
  } else {
    [[VIStore sharedStore] clearRecentlyClosed];
  }
  [self reload];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return MAX(1, _sections.count);
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  if (!_sections.count) {
    return _kind == kHistoryList     ? L(@"No pages visited yet")
           : _kind == kBookmarksList ? L(@"No bookmarks yet")
                                     : L(@"No tabs closed lately");
  }
  NSString* title = [[_sections objectAtIndex:section] objectForKey:@"title"];
  return title.length ? title : nil;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  if (!_sections.count) {
    return 0;
  }
  return [[[_sections objectAtIndex:section] objectForKey:@"pages"] count];
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell = [table dequeueReusableCellWithIdentifier:@"page"];
  if (!cell) {
    cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                  reuseIdentifier:@"page"];
  }
  VIPaintPageCell(cell, [self pageAt:path]);
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  NSString* url = [self pageAt:path].url;
  VIBrowserController* browser = _browser;
  BOOL reopen = _kind == kRecentTabsList;
  [self dismissViewControllerAnimated:YES
                           completion:^{
                             // (A closed tab opens as a tab again.)
                             if (reopen) {
                               [browser openRecentTab:url];
                             } else {
                               [browser navigateToText:url];
                             }
                           }];
}

- (void)tableView:(UITableView*)table
    commitEditingStyle:(UITableViewCellEditingStyle)style
     forRowAtIndexPath:(NSIndexPath*)path {
  if (style != UITableViewCellEditingStyleDelete) {
    return;
  }
  NSString* url = [self pageAt:path].url;
  VIStore* store = [VIStore sharedStore];
  switch (_kind) {
    case kHistoryList:
      [store removeFromHistory:url];
      break;
    case kBookmarksList:
      [store removeBookmark:url];
      break;
    case kRecentTabsList:
      [store removeRecentlyClosed:url];
      break;
  }
  [self reload];
}

- (NSString*)tableView:(UITableView*)table
    titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath*)path {
  return L(@"Delete");
}

@end

UIViewController* VIHistoryList(VIBrowserController* browser) {
  return VIInNavigation([[VIPageList alloc] initWithBrowser:browser
                                                       kind:kHistoryList]);
}

UIViewController* VIBookmarksList(VIBrowserController* browser) {
  return VIInNavigation([[VIPageList alloc] initWithBrowser:browser
                                                       kind:kBookmarksList]);
}

UIViewController* VIRecentTabsList(VIBrowserController* browser) {
  return VIInNavigation([[VIPageList alloc] initWithBrowser:browser
                                                       kind:kRecentTabsList]);
}
