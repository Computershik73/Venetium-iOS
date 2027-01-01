// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include <math.h>

#include "base/logging.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_downloads.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_info_bar.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"
#import "venetium_ios/shell/vi_update.h"

namespace {

// What there is to say of it, and the one thing there is to do about it.
NSString* StateText(VIUpdate* update) {
  switch (update.state) {
    case VIUpdateLooking:
      return L(@"Checking for updates…");
    case VIUpdateThere:
      return [NSString stringWithFormat:L(@"Venetium %@ is available"),
                                        update.version];
    case VIUpdateFetching:
      return [NSString stringWithFormat:L(@"Venetium %@ is being downloaded"),
                                        update.version];
    case VIUpdateReady:
      return [NSString stringWithFormat:L(@"Venetium %@ is ready to install"),
                                        update.version];
    case VIUpdateInstalling:
      return L(@"Venetium is being updated…");
    case VIUpdateNone:
      return update.lookedAt ? L(@"You have the latest version") : @"";
  }
}

NSString* ActionText(VIUpdate* update) {
  switch (update.state) {
    case VIUpdateThere:
      return update.installs ? L(@"Update") : L(@"Download");
    case VIUpdateReady:
      return L(@"Install");
    case VIUpdateNone:
      return L(@"Check for updates");
    default:
      return nil;
  }
}

void Act(VIUpdate* update) {
  switch (update.state) {
    case VIUpdateThere:
      [update fetch];
      break;
    case VIUpdateReady:
      [update install];
      break;
    case VIUpdateNone:
      [update look];
      break;
    default:
      break;
  }
}

NSString* DetailText(VIUpdate* update) {
  if (update.problem.length) {
    return update.problem;
  }
  switch (update.state) {
    case VIUpdateFetching:
      return [NSString stringWithFormat:L(@"%1$@ of %2$@"),
                                        VISizeText(update.received),
                                        VISizeText(update.size)];
    case VIUpdateReady:
    case VIUpdateInstalling:
      return L(@"Venetium will close for a minute or two and open again");
    case VIUpdateThere:
      return VISizeText(update.size);
    default:
      return @"";
  }
}

double PartOf(VIUpdate* update) {
  return update.state == VIUpdateFetching && update.size > 0
             ? static_cast<double>(update.received) / update.size
             : NAN;
}

}  // namespace

// --- The bar ----------------------------------------------------------------

@interface VIUpdateBar : NSObject
@end

@implementation VIUpdateBar {
  VIInfoBar* _bar;
}

+ (VIUpdateBar*)shared {
  static VIUpdateBar* bar = [[VIUpdateBar alloc] init];
  return bar;
}

- (instancetype)init {
  if ((self = [super init])) {
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(changed)
                                                 name:VIUpdateChanged
                                               object:nil];
  }
  return self;
}

- (void)show {
  if (!_bar) {
    _bar = [[VIInfoBar alloc] initWithIcon:VIIconUpdate];
    _bar.wraps = YES;
    __weak VIUpdateBar* weakSelf = self;
    _bar.tapped = ^(NSUInteger) {
      Act([VIUpdate sharedUpdate]);
    };
    _bar.closed = ^{
      [weakSelf closed];
    };
  }
  [self fill];
  [[VIBrowserController sharedController] showInfoBar:_bar];
}

- (void)closed {
  _bar = nil;
  [[VIUpdate sharedUpdate] putOff];
}

- (void)fill {
  VIUpdate* update = [VIUpdate sharedUpdate];
  _bar.text = StateText(update);
  _bar.detail = DetailText(update);
  _bar.progress = PartOf(update);
  NSString* action = ActionText(update);
  _bar.buttons = action ? @[ action ] : @[];
  // (It may need another height.)
  [[VIBrowserController sharedController] layoutInfoBar];
}

- (void)changed {
  if (!_bar) {
    return;
  }
  if ([VIUpdate sharedUpdate].state == VIUpdateNone) {
    [[VIBrowserController sharedController] hideInfoBar:_bar];
    _bar = nil;
    return;
  }
  [self fill];
}

@end

void VIShowUpdateBar() {
  [[VIUpdateBar shared] show];
}

// --- The settings' page -----------------------------------------------------

@interface VIUpdateList : UITableViewController
@end

@implementation VIUpdateList

- (instancetype)init {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    self.title = L(@"Updates");
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(changed)
                                               name:VIUpdateChanged
                                             object:nil];
}

- (void)changed {
  [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return 2;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  if (section == 1) {
    return 2;
  }
  // (Its version; what to do, or what is being done; and what is new in it.)
  return [VIUpdate sharedUpdate].version ? 3 : 2;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  if (section == 1) {
    return L(@"Venetium checks GitHub once a day. An update is installed "
             @"only with your consent and only if it is signed by the "
             @"developer.");
  }
  VIUpdate* update = [VIUpdate sharedUpdate];
  NSMutableArray* lines = [NSMutableArray array];
  for (NSString* line in @[ StateText(update), DetailText(update) ]) {
    if (line.length) {
      [lines addObject:line];
    }
  }
  return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  VIPalette* palette = [VIPalette current];
  UITableViewCell* cell =
      [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                             reuseIdentifier:nil];
  cell.textLabel.font = [UIFont systemFontOfSize:16];
  cell.textLabel.numberOfLines = 2;
  cell.detailTextLabel.font = [UIFont systemFontOfSize:16];
  VIPaintCell(cell);
  cell.selectionStyle = UITableViewCellSelectionStyleNone;
  if (path.section == 1) {
    VIStore* store = [VIStore sharedStore];
    cell.textLabel.text = path.row == 0 ? L(@"Check for updates daily")
                                        : L(@"Download updates over Wi-Fi");
    UIControl<VIOnOff>* toggle = VINewSwitch();
    toggle.on = path.row == 0 ? store.looksForUpdates : store.fetchesUpdates;
    toggle.tag = path.row;
    [toggle addTarget:self
                  action:@selector(toggled:)
        forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    return cell;
  }
  VIUpdate* update = [VIUpdate sharedUpdate];
  if (path.row == 0) {
    cell.textLabel.text = L(@"Version");
    cell.detailTextLabel.text = [VIUpdate ownVersion];
    return cell;
  }
  cell.selectionStyle = UITableViewCellSelectionStyleBlue;
  cell.textLabel.textColor = palette.accent;
  if (path.row == 2) {
    cell.textLabel.text = L(@"What’s new");
    return cell;
  }
  NSString* action = ActionText(update);
  cell.textLabel.text = action ?: StateText(update);
  if (!action) {
    cell.textLabel.textColor = palette.secondaryText;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIActivityIndicatorView* wheel = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:palette.dark
                                           ? UIActivityIndicatorViewStyleWhite
                                           : UIActivityIndicatorViewStyleGray];
    [wheel startAnimating];
    cell.accessoryView = wheel;
  }
  return cell;
}

- (void)toggled:(UIControl<VIOnOff>*)toggle {
  if (toggle.tag == 0) {
    [VIStore sharedStore].looksForUpdates = toggle.on;
  } else {
    [VIStore sharedStore].fetchesUpdates = toggle.on;
  }
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (path.section != 0 || path.row == 0) {
    return;
  }
  VIUpdate* update = [VIUpdate sharedUpdate];
  VIBrowserController* browser = [VIBrowserController sharedController];
  if (path.row == 2 || (update.state == VIUpdateThere && !update.installs)) {
    // (Its page, or its package as a download, in a tab.)
    NSString* page = update.page;
    const BOOL reads = path.row == 2;
    [self.navigationController
        dismissViewControllerAnimated:YES
                           completion:^{
                             if (reads) {
                               [browser openInNewTabAndSelect:page];
                             } else {
                               Act(update);
                             }
                           }];
    return;
  }
  Act(update);
}

@end

UIViewController* VIUpdates() {
  return [[VIUpdateList alloc] init];
}
