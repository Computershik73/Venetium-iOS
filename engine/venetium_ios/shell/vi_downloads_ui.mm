// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// How downloads look: the bar at the page's bottom, which asks, then shows how
// far the file is and at last opens it; and the menu's list of them.

#include <math.h>

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_downloads.h"
#import "venetium_ios/shell/vi_files.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_info_bar.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

// How long (s) the bar says that a file is there.
constexpr NSTimeInterval kDoneShown = 12;

NSString* Joined(NSArray* parts) {
  return [parts componentsJoinedByString:@" · "];
}

// "3.1 MB of 12 MB", or what there is of one whose size is not known.
NSString* AmountText(VIDownload* download) {
  NSString* received = VISizeText(download.received);
  return download.total > 0
             ? [NSString stringWithFormat:L(@"%1$@ of %2$@"), received,
                                          VISizeText(download.total)]
             : received;
}

NSString* LeftText(NSInteger seconds) {
  if (seconds < 60) {
    return [NSString stringWithFormat:L(@"%d s left"),
                                      static_cast<int>(MAX(1, seconds))];
  }
  if (seconds < 90 * 60) {
    return [NSString stringWithFormat:L(@"%d min left"),
                                      static_cast<int>((seconds + 30) / 60)];
  }
  return [NSString stringWithFormat:L(@"%d h left"),
                                    static_cast<int>((seconds + 1800) / 3600)];
}

double PartOf(VIDownload* download) {
  return download.total > 0
             ? static_cast<double>(download.received) / download.total
             : 0;
}

NSString* DayText(NSTimeInterval time) {
  NSDateFormatter* format = [[NSDateFormatter alloc] init];
  format.locale =
      [[NSLocale alloc] initWithLocaleIdentifier:VICurrentLanguage()];
  format.dateStyle = NSDateFormatterMediumStyle;
  format.timeStyle = NSDateFormatterNoStyle;
  return [format stringFromDate:[NSDate
                                    dateWithTimeIntervalSinceReferenceDate:time]];
}

// The line below its name. (When it was done is for the list.)
NSString* StateText(VIDownload* download, BOOL in_list) {
  NSMutableArray* parts = [NSMutableArray array];
  switch (download.state) {
    case VIDownloadAsked:
      if (download.total > 0) {
        [parts addObject:VISizeText(download.total)];
      }
      [parts addObject:download.site];
      break;
    case VIDownloadRunning:
      [parts addObject:AmountText(download)];
      if (download.speed > 0) {
        [parts addObject:[NSString stringWithFormat:L(@"%@/s"),
                                                    VISizeText(download.speed)]];
      }
      if (download.secondsLeft >= 0) {
        [parts addObject:LeftText(download.secondsLeft)];
      }
      break;
    case VIDownloadPaused:
      [parts addObject:L(@"Paused")];
      [parts addObject:AmountText(download)];
      break;
    case VIDownloadFailed:
      [parts addObject:download.problem];
      [parts addObject:download.triesAgain ? L(@"retrying…")
                                           : AmountText(download)];
      break;
    case VIDownloadDone:
      [parts addObject:VISizeText(download.total)];
      [parts addObject:download.site];
      if (in_list) {
        [parts addObject:DayText(download.time)];
      }
      break;
  }
  return Joined(parts);
}

// A sheet of paper with the file's ending on it.
UIImage* FileImage(NSString* name) {
  static NSCache* cache = [[NSCache alloc] init];
  VIPalette* palette = [VIPalette current];
  NSString* ending = name.pathExtension.uppercaseString;
  if (ending.length > 4) {
    ending = @"";
  }
  NSString* key = [NSString stringWithFormat:@"%@ %d", ending, palette.dark];
  if (UIImage* image = [cache objectForKey:key]) {
    return image;
  }
  constexpr CGFloat kWidth = 30;
  constexpr CGFloat kHeight = 36;
  constexpr CGFloat kFold = 9;
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(kWidth, kHeight), NO, 0);
  const CGFloat edge = VIHairline() / 2;
  UIBezierPath* sheet = [UIBezierPath bezierPath];
  [sheet moveToPoint:CGPointMake(1 + edge, 1 + edge)];
  [sheet addLineToPoint:CGPointMake(kWidth - 1 - kFold, 1 + edge)];
  [sheet addLineToPoint:CGPointMake(kWidth - 1 - edge, 1 + kFold)];
  [sheet addLineToPoint:CGPointMake(kWidth - 1 - edge, kHeight - 1 - edge)];
  [sheet addLineToPoint:CGPointMake(1 + edge, kHeight - 1 - edge)];
  [sheet closePath];
  [(palette.dark ? VIRGB(0x3a3a3a) : VIRGB(0xfbfbfb)) setFill];
  [sheet fill];
  [palette.fieldIcon setStroke];
  sheet.lineWidth = MAX(1, 2 * VIHairline());
  [sheet stroke];
  UIBezierPath* fold = [UIBezierPath bezierPath];
  [fold moveToPoint:CGPointMake(kWidth - 1 - kFold, 1 + edge)];
  [fold addLineToPoint:CGPointMake(kWidth - 1 - kFold, 1 + kFold)];
  [fold addLineToPoint:CGPointMake(kWidth - 1 - edge, 1 + kFold)];
  fold.lineWidth = sheet.lineWidth;
  [fold stroke];
  if (ending.length) {
    UIFont* font = [UIFont boldSystemFontOfSize:ending.length > 3 ? 8 : 9.5];
    const CGSize size = [ending sizeWithFont:font];
    [palette.accent setFill];
    [ending drawAtPoint:CGPointMake(floor((kWidth - size.width) / 2), 18)
               withFont:font];
  }
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  [cache setObject:image forKey:key];
  return image;
}

void Say(NSString* text) {
  [[VIBrowserController sharedController] showNotice:text];
}

// A done one's file shown, or, where nothing here shows such a one, what else can
// be done with it.
void Open(VIDownload* download,
          UIViewController* controller,
          UIView* view,
          CGRect rect,
          void (^deleting)(void)) {
  if (![download isThere]) {
    Say(L(@"The file is no longer there"));
    return;
  }
  if (!VIShowFile(download.path, controller)) {
    VIShowFileActions(download.path, download.url, controller, view, rect,
                      deleting);
  }
}

}  // namespace

// --- The bar ----------------------------------------------------------------

@interface VIDownloadBars : NSObject
+ (VIDownloadBars*)shared;
- (void)show:(VIDownload*)download;
@end

@implementation VIDownloadBars {
  // Each {download, bar}; and those whose bar the user closed before the end.
  NSMutableArray* _shown;
  NSMutableArray* _closed;
}

+ (VIDownloadBars*)shared {
  static VIDownloadBars* bars = [[VIDownloadBars alloc] init];
  return bars;
}

- (instancetype)init {
  if ((self = [super init])) {
    _shown = [NSMutableArray array];
    _closed = [NSMutableArray array];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(changed)
                                                 name:VIDownloadsChanged
                                               object:nil];
  }
  return self;
}

- (NSDictionary*)entryOf:(VIDownload*)download {
  for (NSDictionary* entry in _shown) {
    if ([entry objectForKey:@"download"] == download) {
      return entry;
    }
  }
  return nil;
}

- (void)show:(VIDownload*)download {
  NSDictionary* entry = [self entryOf:download];
  if (!entry) {
    VIInfoBar* bar = [[VIInfoBar alloc] initWithIcon:VIIconDownload];
    entry = @{@"download" : download, @"bar" : bar};
    [_shown addObject:entry];
    __weak VIDownloadBars* weakSelf = self;
    __weak VIDownload* weakDownload = download;
    bar.tapped = ^(NSUInteger) {
      [weakSelf tapped:weakDownload];
    };
    bar.closed = ^{
      [weakSelf closed:weakDownload];
    };
  }
  VIInfoBar* bar = [entry objectForKey:@"bar"];
  [self fill:bar from:download];
  [[VIBrowserController sharedController] showInfoBar:bar];
}

- (void)fill:(VIInfoBar*)bar from:(VIDownload*)download {
  bar.text = download.name;
  bar.detail = StateText(download, /*in_list=*/NO);
  const BOOL whole = download.state == VIDownloadDone;
  bar.icon = whole ? VIIconFile : VIIconDownload;
  bar.progress = download.state == VIDownloadAsked || whole ? NAN
                                                            : PartOf(download);
  switch (download.state) {
    case VIDownloadAsked:
      bar.buttons = @[ L(@"Download") ];
      break;
    case VIDownloadRunning:
      bar.buttons = @[];
      break;
    case VIDownloadPaused:
      bar.buttons = @[ L(@"Resume") ];
      break;
    case VIDownloadFailed:
      bar.buttons = download.triesAgain ? @[] : @[ L(@"Try again") ];
      break;
    case VIDownloadDone:
      bar.buttons = @[ L(@"Open") ];
      break;
  }
  // (A tap on it leads to the list, once it is no question.)
  bar.touched = ^{
    if (download.state != VIDownloadAsked) {
      [[VIBrowserController sharedController] showDownloads];
    }
  };
}

- (void)hide:(NSDictionary*)entry {
  [_shown removeObject:entry];
  [[VIBrowserController sharedController]
      hideInfoBar:[entry objectForKey:@"bar"]];
}

- (void)changed {
  NSArray* all = [VIDownloads sharedDownloads].downloads;
  for (NSDictionary* entry in [_shown copy]) {
    VIDownload* download = [entry objectForKey:@"download"];
    VIInfoBar* bar = [entry objectForKey:@"bar"];
    if (![all containsObject:download]) {
      [self hide:entry];
      continue;
    }
    const BOOL wasDone = bar.icon == VIIconFile;
    [self fill:bar from:download];
    if (download.state == VIDownloadDone && !wasDone) {
      [[VIBrowserController sharedController] layoutInfoBar];
      dispatch_after(
          dispatch_time(DISPATCH_TIME_NOW,
                        static_cast<int64_t>(kDoneShown * NSEC_PER_SEC)),
          dispatch_get_main_queue(), ^{
            if ([self->_shown containsObject:entry]) {
              [self hide:entry];
            }
          });
    }
  }
  for (VIDownload* download in [_closed copy]) {
    if (download.state == VIDownloadDone) {
      [_closed removeObject:download];
      if ([all containsObject:download]) {
        Say([NSString stringWithFormat:L(@"Downloaded: %@"), download.name]);
      }
    } else if (![all containsObject:download]) {
      [_closed removeObject:download];
    }
  }
}

- (void)tapped:(VIDownload*)download {
  NSDictionary* entry = [self entryOf:download];
  if (!entry) {
    return;
  }
  VIDownloads* downloads = [VIDownloads sharedDownloads];
  switch (download.state) {
    case VIDownloadAsked:
      [downloads take:download];
      break;
    case VIDownloadPaused:
    case VIDownloadFailed:
      [downloads goOn:download];
      break;
    case VIDownloadDone: {
      [self hide:entry];
      VIBrowserController* browser = [VIBrowserController sharedController];
      const CGRect bounds = browser.view.bounds;
      Open(download, browser, browser.view,
           CGRectMake(CGRectGetMidX(bounds), CGRectGetMaxY(bounds) - 60, 1, 1),
           ^{
             [downloads remove:download withFile:YES];
           });
      break;
    }
    case VIDownloadRunning:
      break;
  }
}

- (void)closed:(VIDownload*)download {
  NSDictionary* entry = [self entryOf:download];
  if (!entry) {
    return;
  }
  [_shown removeObject:entry];
  if (download.state == VIDownloadAsked) {
    [[VIDownloads sharedDownloads] refuse:download];
  } else if (download.state != VIDownloadDone) {
    [_closed addObject:download];
  }
}

@end

void VIShowDownloadBar(VIDownload* download) {
  [[VIDownloadBars shared] show:download];
}

// --- The list ---------------------------------------------------------------

@interface VIDownloadCell : UITableViewCell
@property(nonatomic, readonly, strong) UIButton* button;
- (void)fillFrom:(VIDownload*)download;
@end

@implementation VIDownloadCell {
  UIView* _track;
  UIView* _line;
  double _part;
}

@synthesize button = _button;

- (instancetype)initWithReuse:(NSString*)reuse {
  if ((self = [super initWithStyle:UITableViewCellStyleSubtitle
                   reuseIdentifier:reuse])) {
    _track = [[UIView alloc] init];
    [self.contentView addSubview:_track];
    _line = [[UIView alloc] init];
    [_track addSubview:_line];
    _button = [UIButton buttonWithType:UIButtonTypeCustom];
    _button.frame = CGRectMake(0, 0, 44, 44);
    self.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
  }
  return self;
}

- (void)fillFrom:(VIDownload*)download {
  VIPalette* palette = [VIPalette current];
  VIPaintCell(self);
  const BOOL done = download.state == VIDownloadDone;
  const BOOL gone = done && ![download isThere];
  self.textLabel.font = [UIFont systemFontOfSize:15];
  self.textLabel.text = download.name;
  self.textLabel.textColor = gone ? palette.secondaryText : palette.text;
  self.detailTextLabel.font = [UIFont systemFontOfSize:12];
  self.detailTextLabel.text =
      gone ? Joined(@[ L(@"Deleted"), download.site ])
           : StateText(download, /*in_list=*/YES);
  self.imageView.image = FileImage(download.name);
  _part = done ? NAN : PartOf(download);
  _track.hidden = done;
  _track.backgroundColor = palette.divider;
  _line.backgroundColor =
      download.state == VIDownloadRunning ? palette.accent : palette.fieldIcon;
  // Pause, or go on; what is done has its menu there.
  const VIIcon icon = done ? VIIconMenu
                      : download.state == VIDownloadRunning ||
                              download.triesAgain
                          ? VIIconPause
                          : VIIconGoOn;
  [_button setImage:VIIconImage(icon, 20, palette.icon)
           forState:UIControlStateNormal];
  _button.accessibilityLabel = icon == VIIconMenu    ? L(@"Menu")
                               : icon == VIIconPause ? L(@"Pause")
                                                     : L(@"Resume");
  self.accessoryView = _button;
  if (palette.dark) {
    UIView* selection = [[UIView alloc] init];
    selection.backgroundColor = palette.highlight;
    self.selectedBackgroundView = selection;
  }
  [self setNeedsLayout];
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.contentView.bounds.size;
  const CGFloat left = 56;
  const CGFloat width = MAX(0, size.width - left - 4);
  self.imageView.frame = CGRectMake(13, floor((size.height - 36) / 2), 30, 36);
  const BOOL lined = !_track.hidden;
  const CGFloat top = floor((size.height - (lined ? 43 : 36)) / 2);
  self.textLabel.frame = CGRectMake(left, top, width, 20);
  _track.frame = CGRectMake(left, top + 23, width - 4, 3);
  _line.frame = CGRectMake(
      0, 0, (width - 4) * (isnan(_part) ? 0 : MAX(0, MIN(1, _part))), 3);
  self.detailTextLabel.frame =
      CGRectMake(left, top + (lined ? 28 : 21), width, 15);
}

@end

@interface VIDownloadsList : UITableViewController
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

@implementation VIDownloadsList {
  __weak VIBrowserController* _browser;
  NSArray* _downloads;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithStyle:UITableViewStylePlain])) {
    _browser = browser;
    self.title = L(@"Downloads");
    self.navigationItem.leftBarButtonItem = VIDoneItem(self, @selector(close));
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:L(@"Clear")
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(clear)];
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.tableView.rowHeight = 60;
  VIPaintTable(self.tableView);
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(changed)
                                               name:VIDownloadsChanged
                                             object:nil];
  [self reload];
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)reload {
  _downloads = [VIDownloads sharedDownloads].downloads;
  self.navigationItem.rightBarButtonItem.enabled = _downloads.count > 0;
  [self.tableView reloadData];
}

// (While one comes in only what it says of itself changes: a row that is held for
// its Delete button, or tapped, stays as it is.)
- (void)changed {
  NSArray* now = [VIDownloads sharedDownloads].downloads;
  if (![now isEqualToArray:_downloads]) {
    [self reload];
    return;
  }
  for (NSIndexPath* path in self.tableView.indexPathsForVisibleRows) {
    if (path.row < static_cast<NSInteger>(now.count)) {
      [static_cast<VIDownloadCell*>([self.tableView cellForRowAtIndexPath:path])
          fillFrom:[now objectAtIndex:path.row]];
    }
  }
}

- (void)clear {
  VIShowSheet(L(@"The downloaded files stay on the device."),
              @[ L(@"Clear the list of downloads") ], 0, self.view,
              CGRectMake(self.view.bounds.size.width - 40,
                         self.tableView.contentOffset.y, 1, 1),
              ^(NSUInteger) {
                [[VIDownloads sharedDownloads] removeDone];
              });
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return _downloads.count;
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  return _downloads.count ? nil : L(@"No downloads yet");
}

// Where they are, under them. (A section's own footer is a bar over the rows in
// a list of iOS 6's kind, and cuts it.)
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  const CGFloat width = self.tableView.bounds.size.width;
  if (self.tableView.tableFooterView.bounds.size.width == width) {
    return;
  }
  UILabel* label = [[UILabel alloc] init];
  label.text = [NSString
      stringWithFormat:L(@"Folder: %@"), [VIStore sharedStore].downloadFolder];
  label.font = [UIFont systemFontOfSize:13];
  label.numberOfLines = 0;
  label.textAlignment = NSTextAlignmentCenter;
  label.textColor = [VIPalette current].secondaryText;
  label.backgroundColor = [UIColor clearColor];
  const CGSize size = [label.text sizeWithFont:label.font
                             constrainedToSize:CGSizeMake(width - 32, 200)
                                 lineBreakMode:NSLineBreakByWordWrapping];
  label.frame = CGRectMake(16, 12, width - 32, ceil(size.height));
  UIView* footer = [[UIView alloc]
      initWithFrame:CGRectMake(0, 0, width, ceil(size.height) + 24)];
  [footer addSubview:label];
  self.tableView.tableFooterView = footer;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  VIDownloadCell* cell = [table dequeueReusableCellWithIdentifier:@"download"];
  if (!cell) {
    cell = [[VIDownloadCell alloc] initWithReuse:@"download"];
    [cell.button addTarget:self
                    action:@selector(buttonTapped:)
          forControlEvents:UIControlEventTouchUpInside];
  }
  cell.button.tag = path.row;
  [cell fillFrom:[_downloads objectAtIndex:path.row]];
  return cell;
}

- (CGRect)rectOfRow:(NSInteger)row {
  return [self.tableView
      rectForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
}

- (void)menuOf:(VIDownload*)download row:(NSInteger)row {
  VIShowFileActions(download.path, download.url, self, self.tableView,
                    [self rectOfRow:row], ^{
                      [[VIDownloads sharedDownloads] remove:download
                                                   withFile:YES];
                    });
}

- (void)buttonTapped:(UIButton*)button {
  if (button.tag >= static_cast<NSInteger>(_downloads.count)) {
    return;
  }
  VIDownload* download = [_downloads objectAtIndex:button.tag];
  if (download.state == VIDownloadDone) {
    [self menuOf:download row:button.tag];
  } else {
    [self stopOrGoOn:download];
  }
}

- (void)stopOrGoOn:(VIDownload*)download {
  VIDownloads* downloads = [VIDownloads sharedDownloads];
  if (download.state == VIDownloadAsked) {
    [downloads take:download];
  } else if (download.state == VIDownloadRunning || download.triesAgain) {
    [downloads pause:download];
  } else {
    [downloads goOn:download];
  }
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  VIDownload* download = [_downloads objectAtIndex:path.row];
  if (download.state == VIDownloadDone) {
    Open(download, self, table, [self rectOfRow:path.row], ^{
      [[VIDownloads sharedDownloads] remove:download withFile:YES];
    });
  } else {
    // (As its button beside it, which is small for a finger.)
    [self stopOrGoOn:download];
  }
}

- (NSString*)tableView:(UITableView*)table
    titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath*)path {
  return L(@"Delete");
}

- (void)tableView:(UITableView*)table
    commitEditingStyle:(UITableViewCellEditingStyle)style
     forRowAtIndexPath:(NSIndexPath*)path {
  if (style != UITableViewCellEditingStyleDelete) {
    return;
  }
  VIDownload* download = [_downloads objectAtIndex:path.row];
  VIDownloads* downloads = [VIDownloads sharedDownloads];
  if (![download isThere]) {
    [downloads remove:download withFile:NO];
    return;
  }
  [table setEditing:NO animated:YES];
  VIShowSheet(download.name,
              @[ L(@"Delete the file"), L(@"Remove from the list only") ], 0, table,
              [self rectOfRow:path.row], ^(NSUInteger index) {
                [downloads remove:download withFile:index == 0];
              });
}

@end

UIViewController* VIDownloadsListOf(VIBrowserController* browser) {
  return VIInNavigation([[VIDownloadsList alloc] initWithBrowser:browser]);
}
