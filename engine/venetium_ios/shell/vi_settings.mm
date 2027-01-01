// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The settings, as Chrome's and Venetium for Windows 10 Mobile's: the
// search engine, the home page and the language; the toolbar's place and
// sliding, the theme and the pages' zoom; what sites may do; clearing what
// browsing leaves; the engine's switches and log; and About Venetium.

#include <vector>

#include "venetium_ios/shell/vi_ad_block.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_extensions_ui.h"
#import "venetium_ios/shell/vi_files.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_password_ui.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"
#import "venetium_ios/shell/vi_update.h"

namespace {

NSString* AppVersion() {
  return [[[NSBundle mainBundle] infoDictionary]
             objectForKey:@"CFBundleShortVersionString"]
             ?: @"?";
}

NSString* ChromiumVersion() {
#if defined(CONTENT_SHELL_VERSION)
  return @CONTENT_SHELL_VERSION;
#else
  return @"150";
#endif
}

// A host for a list's detail ("New tab page" or "example.com").
NSString* HostOf(NSString* address) {
  NSURL* url = [NSURL URLWithString:address];
  NSString* host = url.host.length ? url.host : address;
  return [host hasPrefix:@"www."] ? [host substringFromIndex:4] : host;
}

// Every row's words in one font, as Chrome's settings have them (iOS 6's
// grouped rows are bold 17, its details blue 17): 16 points, a long title on
// two lines rather than in smaller letters.
UITableViewCell* NewCell(UITableViewCellStyle style) {
  UITableViewCell* cell =
      [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:nil];
  cell.textLabel.font = [UIFont systemFontOfSize:16];
  cell.textLabel.numberOfLines = 2;
  cell.detailTextLabel.font = [UIFont
      systemFontOfSize:style == UITableViewCellStyleSubtitle ? 13 : 16];
  return cell;
}

}  // namespace

// --- The search engine ------------------------------------------------------

@interface VISearchEngines : UITableViewController
@end

@implementation VISearchEngines

- (instancetype)init {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    self.title = L(@"Search engine");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return [VIStore searchEngineNames].count;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell = NewCell(UITableViewCellStyleDefault);
  cell.textLabel.text = [[VIStore searchEngineNames] objectAtIndex:path.row];
  cell.accessoryType = path.row == [VIStore sharedStore].searchEngine
                           ? UITableViewCellAccessoryCheckmark
                           : UITableViewCellAccessoryNone;
  VIPaintCell(cell);
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [VIStore sharedStore].searchEngine = path.row;
  [table reloadData];
  [self.navigationController popViewControllerAnimated:YES];
}

@end

// --- The home page ----------------------------------------------------------

// The Home button's page: the new tab page, the page one is on, or an
// address typed in.
@interface VIHomePageList : UITableViewController <UITextFieldDelegate>
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

@implementation VIHomePageList {
  __weak VIBrowserController* _browser;
  UITextField* _field;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _browser = browser;
    self.title = L(@"Home page");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (NSString*)currentPage {
  VITab* tab = _browser.selectedTab;
  if (!tab || tab.ntp || ![tab.url hasPrefix:@"http"]) {
    return nil;
  }
  return tab.url;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return 3;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  return L(@"The Home button opens it.");
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  NSString* home = [VIStore sharedStore].homePage;
  UITableViewCell* cell = NewCell(UITableViewCellStyleValue1);
  if (path.row == 0) {
    cell.textLabel.text = L(@"New tab page");
    cell.accessoryType = home.length ? UITableViewCellAccessoryNone
                                     : UITableViewCellAccessoryCheckmark;
  } else if (path.row == 1) {
    NSString* current = [self currentPage];
    cell.textLabel.text = L(@"This page");
    cell.detailTextLabel.text = current ? HostOf(current) : @"";
    cell.accessoryType = current && [home isEqualToString:current]
                             ? UITableViewCellAccessoryCheckmark
                             : UITableViewCellAccessoryNone;
    if (!current) {
      cell.selectionStyle = UITableViewCellSelectionStyleNone;
      cell.textLabel.enabled = NO;
    }
  } else {
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    _field = [[UITextField alloc]
        initWithFrame:CGRectInset(cell.contentView.bounds, 12, 6)];
    _field.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _field.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    _field.placeholder = L(@"Web address");
    _field.text = home;
    _field.font = [UIFont systemFontOfSize:16];
    _field.textColor = [VIPalette current].text;
    _field.keyboardType = UIKeyboardTypeURL;
    _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.clearButtonMode = UITextFieldViewModeWhileEditing;
    _field.returnKeyType = UIReturnKeyDone;
    _field.delegate = self;
    [cell.contentView addSubview:_field];
  }
  VIPaintCell(cell);
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  VIStore* store = [VIStore sharedStore];
  if (path.row == 0) {
    store.homePage = @"";
  } else if (path.row == 1 && [self currentPage]) {
    store.homePage = [self currentPage];
  } else {
    return;
  }
  [_field resignFirstResponder];
  [table reloadData];
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
  [field resignFirstResponder];
  return NO;
}

- (void)textFieldDidEndEditing:(UITextField*)field {
  [VIStore sharedStore].homePage = field.text;
  [self.tableView reloadData];
}

@end

// --- The language -----------------------------------------------------------

// "Automatic" (the system's), then every language Venetium has, each in its
// own words and in the interface's.
@interface VILanguageList : UITableViewController
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

@implementation VILanguageList {
  __weak VIBrowserController* _browser;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _browser = browser;
    self.title = L(@"Language");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return 2;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return section == 0 ? 1 : VILanguages().count;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  return section == 0 ? L(@"The system's language, if Venetium has it.")
                      : L(@"Venetium's words, and the language websites are "
                          @"asked for.");
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell = NewCell(UITableViewCellStyleValue1);
  NSString* chosen = VIChosenLanguage();
  if (path.section == 0) {
    cell.textLabel.text = L(@"Automatic");
    cell.detailTextLabel.text = VILanguageName(VISystemLanguage());
    cell.accessoryType = chosen.length ? UITableViewCellAccessoryNone
                                       : UITableViewCellAccessoryCheckmark;
  } else {
    NSArray* language = [VILanguages() objectAtIndex:path.row];
    NSString* code = [language objectAtIndex:0];
    cell.textLabel.text = [language objectAtIndex:1];
    // (Its name in the interface's language, which NSLocale knows.)
    NSLocale* locale =
        [[NSLocale alloc] initWithLocaleIdentifier:VICurrentLanguage()];
    NSString* name = [locale displayNameForKey:NSLocaleIdentifier value:code];
    cell.detailTextLabel.text =
        [name isEqualToString:[language objectAtIndex:1]] ? nil : name;
    cell.accessoryType = [chosen isEqualToString:code]
                             ? UITableViewCellAccessoryCheckmark
                             : UITableViewCellAccessoryNone;
  }
  VIPaintCell(cell);
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  NSString* code =
      path.section == 0
          ? @""
          : [[VILanguages() objectAtIndex:path.row] objectAtIndex:0];
  VISetChosenLanguage(code);
  VIBrowserController* browser = _browser;
  [browser applyLanguage];
  // (The settings again, in their new words.)
  [self.navigationController dismissViewControllerAnimated:NO
                                                completion:^{
                                                  [browser showSettings];
                                                }];
}

@end

// --- The pages' zoom --------------------------------------------------------

@interface VIPageZoomList : UITableViewController
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

@implementation VIPageZoomList {
  __weak VIBrowserController* _browser;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _browser = browser;
    self.title = L(@"Page zoom");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return [VIStore pageZoomChoices].count;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  return L(@"How large pages are drawn: their text, pictures and layout.");
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell = NewCell(UITableViewCellStyleDefault);
  NSInteger zoom =
      [[[VIStore pageZoomChoices] objectAtIndex:path.row] integerValue];
  cell.textLabel.text = [NSString stringWithFormat:@"%ld%%", (long)zoom];
  cell.accessoryType = zoom == [VIStore sharedStore].pageZoom
                           ? UITableViewCellAccessoryCheckmark
                           : UITableViewCellAccessoryNone;
  VIPaintCell(cell);
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [VIStore sharedStore].pageZoom =
      [[[VIStore pageZoomChoices] objectAtIndex:path.row] integerValue];
  [_browser applyPageZoom];
  [self.navigationController popViewControllerAnimated:YES];
}

@end

// --- Clear browsing data ----------------------------------------------------

// Chrome's: the history, cookies and site data, and the cache, each
// checked or not, then "Clear data".
@interface VIClearData : UITableViewController
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

namespace {

NSString* const kClearKeys[] = {@"VIClearHistory", @"VIClearSiteData",
                                @"VIClearCache"};

// (What was checked last time, everything at first, as Chrome.)
BOOL ClearChecked(NSInteger row) {
  id value = [[NSUserDefaults standardUserDefaults] objectForKey:kClearKeys[row]];
  return value ? [value boolValue] : YES;
}

}  // namespace

@implementation VIClearData {
  __weak VIBrowserController* _browser;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _browser = browser;
    self.title = L(@"Clear browsing data");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
  if ([self.navigationController.viewControllers objectAtIndex:0] == self) {
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:L(@"Cancel")
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(close)];
  }
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return 2;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return section == 0 ? 3 : 1;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  // (The button's row centred: a subtitle's row is not, on iOS 7.)
  UITableViewCell* cell = NewCell(path.section == 1
                                      ? UITableViewCellStyleDefault
                                      : UITableViewCellStyleSubtitle);
  VIPaintCell(cell);
  if (path.section == 1) {
    cell.textLabel.text = L(@"Clear data");
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.textLabel.textColor = [UIColor colorWithRed:0.85
                                               green:0.19
                                                blue:0.15
                                               alpha:1];
    return cell;
  }
  NSString* titles[] = {L(@"Browsing history"), L(@"Cookies and site data"),
                        L(@"Cached images and files")};
  NSString* details[] = {L(@"Also the recent tabs and the list of downloads"),
                         L(@"Signs you out of most sites"),
                         L(@"Pages load slower the next time")};
  cell.textLabel.text = titles[path.row];
  cell.detailTextLabel.text = details[path.row];
  cell.detailTextLabel.adjustsFontSizeToFitWidth = YES;
  cell.detailTextLabel.minimumFontSize = 9;
  cell.accessoryType = ClearChecked(path.row)
                           ? UITableViewCellAccessoryCheckmark
                           : UITableViewCellAccessoryNone;
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (path.section == 0) {
    [[NSUserDefaults standardUserDefaults] setBool:!ClearChecked(path.row)
                                            forKey:kClearKeys[path.row]];
    [table reloadData];
    return;
  }
  if (!ClearChecked(0) && !ClearChecked(1) && !ClearChecked(2)) {
    return;
  }
  VIBrowserController* browser = _browser;
  [browser clearHistory:ClearChecked(0)
               siteData:ClearChecked(1)
                  cache:ClearChecked(2)];
  [browser showNotice:L(@"Browsing data cleared")];
  if ([self.navigationController.viewControllers objectAtIndex:0] == self) {
    [self close];
  } else {
    [self.navigationController popViewControllerAnimated:YES];
  }
}

@end

// --- Certificate exceptions -------------------------------------------------

// The sites whose certificates' errors are trusted (the error page's
// "Always trust"), each with all of its subdomains; a swipe removes one.
@interface VICertExceptions : UITableViewController
@end

@implementation VICertExceptions

- (instancetype)init {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    self.title = L(@"Certificate exceptions");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return [[VIStore sharedStore] certExceptions].count;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  return [[VIStore sharedStore] certExceptions].count
             ? L(@"Their certificate errors are not shown: the site and all "
                 @"of its subdomains. Swipe one to remove it.")
             : L(@"None. A certificate error's page adds one: Advanced, "
                 @"then “Always trust”.");
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell = NewCell(UITableViewCellStyleDefault);
  cell.textLabel.text = [NSString
      stringWithFormat:@"*.%@",
                       [[[VIStore sharedStore] certExceptions]
                           objectAtIndex:path.row]];
  cell.selectionStyle = UITableViewCellSelectionStyleNone;
  VIPaintCell(cell);
  return cell;
}

- (void)tableView:(UITableView*)table
    commitEditingStyle:(UITableViewCellEditingStyle)style
     forRowAtIndexPath:(NSIndexPath*)path {
  if (style != UITableViewCellEditingStyleDelete) {
    return;
  }
  [[VIStore sharedStore]
      removeCertException:[[[VIStore sharedStore] certExceptions]
                              objectAtIndex:path.row]];
  [table reloadData];
}

- (NSString*)tableView:(UITableView*)table
    titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath*)path {
  return L(@"Delete");
}

@end

// --- Engine switches --------------------------------------------------------

// The engine's switches (Venetium's "flags" file), one a line.
@interface VIEngineSwitches : UIViewController
@end

@implementation VIEngineSwitches {
  UITextView* _text;
}

- (instancetype)init {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    self.title = L(@"Engine switches");
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:L(@"Save")
                                         style:UIBarButtonItemStyleDone
                                        target:self
                                        action:@selector(save)];
  }
  return self;
}

- (void)loadView {
  VIPalette* palette = [VIPalette current];
  UIView* root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 400)];
  root.backgroundColor = palette.menu;
  UILabel* note = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 296, 56)];
  note.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  note.numberOfLines = 3;
  note.font = [UIFont systemFontOfSize:13];
  note.textColor = palette.secondaryText;
  note.backgroundColor = [UIColor clearColor];
  note.text = L(@"One switch a line, as --enable-features=Name. Venetium "
                @"reads them when it starts again.");
  [root addSubview:note];
  _text = [[UITextView alloc] initWithFrame:CGRectMake(8, 68, 304, 324)];
  _text.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _text.font = [UIFont fontWithName:@"Courier" size:14];
  _text.autocapitalizationType = UITextAutocapitalizationTypeNone;
  _text.autocorrectionType = UITextAutocorrectionTypeNo;
  _text.backgroundColor = palette.field;
  _text.textColor = palette.text;
  _text.text = [[VIStore sharedStore] engineFlags];
  [root addSubview:_text];
  self.view = root;
}

- (void)save {
  [[VIStore sharedStore] setEngineFlags:_text.text];
  [self.navigationController popViewControllerAnimated:YES];
}

@end

// --- The log ----------------------------------------------------------------

// Venetium's log, its end (as Venetium for Windows 10 Mobile's "Log"), and
// Share in place of its "Copy logs to Pictures".
@interface VILogView : UIViewController
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

@implementation VILogView {
  __weak VIBrowserController* _browser;
  UITextView* _text;
  UIPopoverController* _popover;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    _browser = browser;
    self.title = L(@"Log");
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:L(@"Share")
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(share)];
  }
  return self;
}

- (void)loadView {
  VIPalette* palette = [VIPalette current];
  _text = [[UITextView alloc] initWithFrame:CGRectMake(0, 0, 320, 400)];
  _text.editable = NO;
  _text.font = [UIFont fontWithName:@"Courier" size:11];
  _text.backgroundColor = palette.menu;
  _text.textColor = palette.text;
  // (The last 64 KB: a long log is slow in a text view of iOS 5.)
  _text.text = [[VIStore sharedStore] logTail:64 * 1024];
  self.view = _text;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  if ([self.navigationController.viewControllers objectAtIndex:0] == self) {
    self.navigationItem.leftBarButtonItem = VIDoneItem(self, @selector(close));
  }
}

- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  if (_text.text.length) {
    [_text scrollRangeToVisible:NSMakeRange(_text.text.length - 1, 1)];
  }
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)share {
  NSString* log = _text.text ?: @"";
  Class activityClass = NSClassFromString(@"UIActivityViewController");
  if (!activityClass) {
    // (iOS 5 has no sharing sheet: the log is copied.)
    [UIPasteboard generalPasteboard].string = log;
    [_browser showNotice:L(@"Log copied")];
    return;
  }
  UIViewController* activity =
      [[activityClass alloc] initWithActivityItems:@[ log ]
                             applicationActivities:nil];
  if ([[UIDevice currentDevice] userInterfaceIdiom] ==
      UIUserInterfaceIdiomPad) {
    if ([activity respondsToSelector:@selector(popoverPresentationController)]) {
      activity.modalPresentationStyle = UIModalPresentationPopover;
      activity.popoverPresentationController.barButtonItem =
          self.navigationItem.rightBarButtonItem;
      [self presentViewController:activity animated:YES completion:nil];
    } else {
      _popover =
          [[UIPopoverController alloc] initWithContentViewController:activity];
      [_popover
          presentPopoverFromBarButtonItem:self.navigationItem.rightBarButtonItem
                 permittedArrowDirections:UIPopoverArrowDirectionAny
                                 animated:YES];
    }
    return;
  }
  [self presentViewController:activity animated:YES completion:nil];
}

@end

// --- About Venetium ---------------------------------------------------------

// As Venetium for Windows 10 Mobile's About: what Venetium is, its version,
// who ported it (with where to find and to help him), and thanks to what it
// comes from: Venetium for Windows 10 Mobile and hamed7ir's Venetium. Its
// links open in a new tab.
@interface VIAboutList : UITableViewController
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

namespace {

struct Link {
  NSString* title;
  NSString* url;
};

enum AboutSection {
  kAboutVersions,
  kAboutDeveloper,
  kAboutThanks,
  kAboutSectionCount,
};

std::vector<Link> AboutLinks(NSInteger section) {
  if (section == kAboutDeveloper) {
    return {
        {L(@"Profile on 4pda"),
         @"https://4pda.to/forum/index.php?showuser=4458524"},
        {L(@"Telegram channel @cmplog"), @"https://t.me/cmplog"},
        {L(@"Donate (within the CIS for now)"),
         @"https://pay.cloudtips.ru/p/83821e32"},
    };
  }
  if (section == kAboutThanks) {
    return {
        {L(@"Venetium for Windows 10 Mobile on GitHub"),
         @"https://github.com/Computershik73/venetium-w10m"},
        {L(@"Venetium on GitHub"), @"https://github.com/hamed7ir/venetium"},
    };
  }
  return {};
}

}  // namespace

@implementation VIAboutList {
  __weak VIBrowserController* _browser;
  CGFloat _headerWidth;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _browser = browser;
    self.title = L(@"About Venetium");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
  if ([self.navigationController.viewControllers objectAtIndex:0] == self) {
    self.navigationItem.leftBarButtonItem = VIDoneItem(self, @selector(close));
  }
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:nil];
}

// The name, as the new tab page's, and what Venetium is: the table's
// header, laid out for its width.
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  CGFloat width = self.tableView.bounds.size.width;
  if (width == _headerWidth) {
    return;
  }
  _headerWidth = width;
  VIPalette* palette = [VIPalette current];
  CGFloat textWidth = MIN(width - 40, 480);
  CGFloat left = floor((width - textWidth) / 2);
  UIView* header = [[UIView alloc] init];
  UILabel* name = [[UILabel alloc]
      initWithFrame:CGRectMake(left, 20, textWidth, 52)];
  name.text = @"Venetium";
  name.font = [UIFont fontWithName:@"HelveticaNeue-Light" size:40]
                  ?: [UIFont systemFontOfSize:40];
  name.textAlignment = NSTextAlignmentCenter;
  name.textColor = palette.text;
  name.backgroundColor = [UIColor clearColor];
  [header addSubview:name];
  UILabel* what = [[UILabel alloc] init];
  what.text = L(@"Venetium is Chromium — the engine of Chrome — "
                @"running on iOS 5 and later.");
  what.font = [UIFont systemFontOfSize:15];
  what.numberOfLines = 0;
  what.textAlignment = NSTextAlignmentCenter;
  what.textColor = palette.secondaryText;
  what.backgroundColor = [UIColor clearColor];
  CGSize size = [what.text sizeWithFont:what.font
                      constrainedToSize:CGSizeMake(textWidth, 400)
                          lineBreakMode:NSLineBreakByWordWrapping];
  what.frame = CGRectMake(left, 78, textWidth, ceil(size.height));
  [header addSubview:what];
  header.frame = CGRectMake(0, 0, width, 78 + ceil(size.height) + 8);
  self.tableView.tableHeaderView = header;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return kAboutSectionCount;
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  switch (section) {
    case kAboutDeveloper:
      return L(@"Ported to iOS by Computershik");
    case kAboutThanks:
      return L(@"Thanks");
    default:
      return nil;
  }
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  switch (section) {
    case kAboutVersions:
      return L(@"The engine's version is Chromium's; the port's is "
               @"Venetium's own.");
    case kAboutDeveloper:
      return L(@"Porting, building and debugging on the device. Outside the "
               @"CIS and would like to help? Send a message to the Telegram "
               @"channel.");
    case kAboutThanks:
      return L(@"Venetium is Chromium 150 for Windows 10 on 32-bit ARM "
               @"(Surface RT, Surface 2): the whole ARM32 port of the engine "
               @"is hamed7ir's work. Venetium for Windows 10 Mobile is built "
               @"on it, at hamed7ir's request, and Venetium for iOS carries "
               @"its name and its interface.");
    default:
      return nil;
  }
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  if (section == kAboutVersions) {
    return 2;
  }
  return AboutLinks(section).size();
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell = NewCell(UITableViewCellStyleValue1);
  VIPaintCell(cell);
  if (path.section == kAboutVersions) {
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = path.row == 0 ? L(@"Version") : L(@"Engine");
    cell.detailTextLabel.text =
        path.row == 0
            ? AppVersion()
            : [@"Chromium " stringByAppendingString:ChromiumVersion()];
    return cell;
  }
  Link link = AboutLinks(path.section)[path.row];
  cell.textLabel.text = link.title;
  cell.textLabel.textColor = [VIPalette current].accent;
  cell.imageView.image =
      VIIconImage(VIIconGlobe, 20, [VIPalette current].accent);
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (path.section == kAboutVersions) {
    return;
  }
  NSString* url = AboutLinks(path.section)[path.row].url;
  VIBrowserController* browser = _browser;
  [self.navigationController
      dismissViewControllerAnimated:YES
                         completion:^{
                           [browser openInNewTabAndSelect:url];
                         }];
}

@end

// --- The settings -----------------------------------------------------------

@interface VISettingsList : UITableViewController
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
@end

namespace {

enum Row {
  kSearchEngine,
  kHomePage,
  kLanguage,
  kToolbarAtBottom,
  kHideToolbarOnScroll,
  kDarkTheme,
  kFlatLook,
  kPageZoom,
  kAdBlock,
  kBlockPopups,
  kJavaScript,
  kImages,
  kDesktopByDefault,
  kDownloadFolder,
  kAskBeforeDownload,
  kExtensions,
  kPasswords,
  kClearBrowsingData,
  kCertExceptions,
  kJit,
  kHardwareGraphics,
  kEngineSwitches,
  kLog,
  kUpdates,
  kAbout,
};

enum SectionName {
  kBasics,
  kAppearance,
  kSiteSettings,
  kDownloads,
  kPrivacy,
  kEngine,
  kAboutSection,
};

struct Section {
  SectionName name;
  std::vector<Row> rows;
};

const std::vector<Section>& Sections() {
  static const std::vector<Section> sections = [] {
    std::vector<Section> all = {
      {kBasics, {kSearchEngine, kHomePage, kLanguage}},
      {kAppearance,
       {kToolbarAtBottom, kHideToolbarOnScroll, kDarkTheme, kPageZoom}},
      {kSiteSettings,
       {kAdBlock, kBlockPopups, kJavaScript, kImages, kDesktopByDefault}},
      {kDownloads, {kDownloadFolder, kAskBeforeDownload}},
      {kPrivacy, {kPasswords, kClearBrowsingData, kCertExceptions}},
      {kEngine, {kJit, kHardwareGraphics, kEngineSwitches, kLog}},
      {kAboutSection, {kUpdates, kAbout}},
    };
    if (VIMayLookFlat()) {
      std::vector<Row>& rows = all[1].rows;
      rows.insert(rows.end() - 1, kFlatLook);
    }
    if (VIHasExtensions()) {
      all[2].rows.push_back(kExtensions);
    }
    return all;
  }();
  return sections;
}

}  // namespace

@implementation VISettingsList {
  __weak VIBrowserController* _browser;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _browser = browser;
    self.title = L(@"Settings");
    self.navigationItem.rightBarButtonItem = VIDoneItem(self, @selector(done));
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self.tableView reloadData];
}

- (void)done {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (Row)rowAt:(NSIndexPath*)path {
  return Sections()[path.section].rows[path.row];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return Sections().size();
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  switch (Sections()[section].name) {
    case kBasics:
      return L(@"Basics");
    case kAppearance:
      return L(@"Appearance");
    case kSiteSettings:
      return L(@"Site settings");
    case kDownloads:
      return L(@"Downloads");
    case kPrivacy:
      return L(@"Privacy");
    case kEngine:
      return L(@"Engine");
    case kAboutSection:
      return L(@"About");
  }
  return nil;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  switch (Sections()[section].name) {
    case kSiteSettings:
      return [NSString
          stringWithFormat:L(@"Ads and trackers are blocked with EasyList and "
                             @"EasyPrivacy, on every site unless the menu's "
                             @"“Block ads” is off for it. Blocked "
                             @"since Venetium started: %d."),
                           venetium::AdBlock::Get()->blocked_count()];
    case kEngine:
      // (Why the JIT's switch is off and stays so, where vi_main.cc found
      // that the kernel does not run code the process writes.)
      if (getenv("VI_NO_JIT")) {
        return [NSString
            stringWithFormat:@"%@ %@",
                             L(@"These take effect when Venetium starts "
                               @"again."),
                             [[NSBundle mainBundle].bundleIdentifier
                                 hasSuffix:@".trollstore"]
                                 ? L(@"The JIT is off: in TrollStore, touch "
                                     @"Venetium and choose “Open with JIT”.")
                                 : L(@"The JIT is unavailable: this jailbreak "
                                     @"does not let an app run the code it "
                                     @"generates.")];
      }
      return L(@"These take effect when Venetium starts again.");
    default:
      return nil;
  }
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return Sections()[section].rows.size();
}

- (UIControl<VIOnOff>*)switchFor:(Row)row on:(BOOL)on {
  UIControl<VIOnOff>* toggle = VINewSwitch();
  toggle.on = on;
  toggle.tag = row;
  [toggle addTarget:self
                action:@selector(toggled:)
      forControlEvents:UIControlEventValueChanged];
  return toggle;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell = NewCell(UITableViewCellStyleValue1);
  VIStore* store = [VIStore sharedStore];
  Row row = [self rowAt:path];
  // (A switch's row is not chosen; a row that opens a list is.)
  cell.selectionStyle = UITableViewCellSelectionStyleNone;
  auto opens = ^(NSString* detail) {
    cell.detailTextLabel.text = detail;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleBlue;
  };
  switch (row) {
    case kSearchEngine:
      cell.textLabel.text = L(@"Search engine");
      opens([[VIStore searchEngineNames] objectAtIndex:store.searchEngine]);
      break;
    case kHomePage:
      cell.textLabel.text = L(@"Home page");
      opens(store.homePage.length ? HostOf(store.homePage)
                                  : L(@"New tab page"));
      break;
    case kLanguage:
      cell.textLabel.text = L(@"Language");
      opens(VIChosenLanguage().length ? VILanguageName(VICurrentLanguage())
                                      : L(@"Automatic"));
      break;
    case kToolbarAtBottom:
      cell.textLabel.text = L(@"Address bar at the bottom");
      cell.accessoryView = [self switchFor:row on:store.toolbarAtBottom];
      break;
    case kHideToolbarOnScroll:
      cell.textLabel.text = L(@"Hide the toolbar when scrolling");
      cell.accessoryView = [self switchFor:row on:store.hideToolbarOnScroll];
      break;
    case kDarkTheme:
      cell.textLabel.text = L(@"Black theme");
      cell.accessoryView = [self switchFor:row on:store.darkTheme];
      break;
    case kFlatLook:
      cell.textLabel.text = L(@"Flat look (Material Design)");
      cell.accessoryView = [self switchFor:row on:store.flatLook];
      break;
    case kPageZoom:
      cell.textLabel.text = L(@"Page zoom");
      opens([NSString stringWithFormat:@"%ld%%", (long)store.pageZoom]);
      break;
    case kAdBlock:
      cell.textLabel.text = L(@"Block ads and trackers");
      cell.accessoryView = [self switchFor:row on:store.adBlock];
      break;
    case kBlockPopups:
      cell.textLabel.text = L(@"Block pop-ups");
      cell.accessoryView = [self switchFor:row on:store.blockPopups];
      break;
    case kJavaScript:
      cell.textLabel.text = L(@"JavaScript");
      cell.accessoryView = [self switchFor:row on:store.javascriptEnabled];
      break;
    case kImages:
      cell.textLabel.text = L(@"Images");
      cell.accessoryView = [self switchFor:row on:store.imagesEnabled];
      break;
    case kDesktopByDefault:
      cell.textLabel.text = L(@"Desktop site by default");
      cell.accessoryView = [self switchFor:row on:store.desktopByDefault];
      break;
    case kDownloadFolder:
      cell.textLabel.text = L(@"Folder");
      opens(VIFolderName(store.downloadFolder));
      cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingHead;
      break;
    case kAskBeforeDownload:
      cell.textLabel.text = L(@"Ask before downloading");
      cell.accessoryView = [self switchFor:row on:store.asksBeforeDownload];
      break;
    case kExtensions:
      cell.textLabel.text = L(@"Extensions");
      opens(VIExtensionsCountText());
      break;
    case kPasswords:
      cell.textLabel.text = L(@"Passwords");
      opens(nil);
      break;
    case kClearBrowsingData:
      cell.textLabel.text = L(@"Clear browsing data");
      opens(nil);
      break;
    case kCertExceptions:
      cell.textLabel.text = L(@"Certificate exceptions");
      opens([NSString stringWithFormat:@"%lu",
                                       (unsigned long)[store certExceptions]
                                           .count]);
      break;
    case kJit: {
      const BOOL unavailable = getenv("VI_NO_JIT") != nullptr;
      cell.textLabel.text = L(@"JavaScript JIT");
      UIControl<VIOnOff>* toggle =
          [self switchFor:row
                       on:!unavailable && ![store hasEngineFile:@"jitless"]];
      toggle.enabled = !unavailable;
      cell.accessoryView = toggle;
      break;
    }
    case kHardwareGraphics:
      cell.textLabel.text = L(@"Hardware graphics");
      cell.accessoryView =
          [self switchFor:row on:![store hasEngineFile:@"nogpu"]];
      break;
    case kEngineSwitches:
      cell.textLabel.text = L(@"Engine switches");
      opens(nil);
      break;
    case kLog:
      cell.textLabel.text = L(@"Log");
      opens(nil);
      break;
    case kUpdates:
      cell.textLabel.text = L(@"Updates");
      opens([VIUpdate sharedUpdate].version);
      break;
    case kAbout:
      cell.textLabel.text = L(@"About Venetium");
      opens(AppVersion());
      break;
  }
  VIPaintCell(cell);
  return cell;
}

- (void)toggled:(UIControl<VIOnOff>*)toggle {
  VIStore* store = [VIStore sharedStore];
  switch (static_cast<Row>(toggle.tag)) {
    case kToolbarAtBottom:
      store.toolbarAtBottom = toggle.on;
      [_browser applyToolbarSettings];
      break;
    case kHideToolbarOnScroll:
      store.hideToolbarOnScroll = toggle.on;
      [_browser applyToolbarSettings];
      break;
    case kFlatLook:
    case kDarkTheme: {
      if (toggle.tag == kFlatLook) {
        store.flatLook = toggle.on;
      } else {
        store.darkTheme = toggle.on;
      }
      [_browser applyTheme];
      // (The settings too, in the new colours.)
      VIBrowserController* browser = _browser;
      [self dismissViewControllerAnimated:NO
                               completion:^{
                                 [browser showSettings];
                               }];
      break;
    }
    case kAdBlock:
      store.adBlock = toggle.on;
      [_browser applyAdBlockSettings];
      break;
    case kBlockPopups:
      store.blockPopups = toggle.on;
      break;
    case kJavaScript:
      store.javascriptEnabled = toggle.on;
      [_browser applySiteSettings];
      break;
    case kImages:
      store.imagesEnabled = toggle.on;
      [_browser applySiteSettings];
      break;
    case kDesktopByDefault:
      store.desktopByDefault = toggle.on;
      break;
    case kAskBeforeDownload:
      store.asksBeforeDownload = toggle.on;
      break;
    case kJit:
      [store setEngineFile:@"jitless" present:!toggle.on];
      break;
    case kHardwareGraphics:
      [store setEngineFile:@"nogpu" present:!toggle.on];
      break;
    default:
      break;
  }
}

- (void)push:(UIViewController*)controller {
  [self.navigationController pushViewController:controller animated:YES];
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  VIBrowserController* browser = _browser;
  switch ([self rowAt:path]) {
    case kSearchEngine:
      [self push:[[VISearchEngines alloc] init]];
      break;
    case kHomePage:
      [self push:[[VIHomePageList alloc] initWithBrowser:browser]];
      break;
    case kLanguage:
      [self push:[[VILanguageList alloc] initWithBrowser:browser]];
      break;
    case kPageZoom:
      [self push:[[VIPageZoomList alloc] initWithBrowser:browser]];
      break;
    case kDownloadFolder:
      VIChooseFolder(self.navigationController,
                     [VIStore sharedStore].downloadFolder,
                     ^(NSString* folder) {
                       [VIStore sharedStore].downloadFolder = folder;
                     });
      break;
    case kExtensions:
      [self push:VIExtensionsList(/*own=*/NO)];
      break;
    case kPasswords:
      [self push:VIPasswords()];
      break;
    case kClearBrowsingData:
      [self push:[[VIClearData alloc] initWithBrowser:browser]];
      break;
    case kCertExceptions:
      [self push:[[VICertExceptions alloc] init]];
      break;
    case kEngineSwitches:
      [self push:[[VIEngineSwitches alloc] init]];
      break;
    case kLog:
      [self push:[[VILogView alloc] initWithBrowser:browser]];
      break;
    case kUpdates:
      [self push:VIUpdates()];
      break;
    case kAbout:
      [self push:[[VIAboutList alloc] initWithBrowser:browser]];
      break;
    default:
      break;
  }
}

@end

UIViewController* VISettings(VIBrowserController* browser) {
  return VIInNavigation([[VISettingsList alloc] initWithBrowser:browser]);
}

UIViewController* VIClearBrowsingData(VIBrowserController* browser) {
  return VIInNavigation([[VIClearData alloc] initWithBrowser:browser]);
}

UIViewController* VIAbout(VIBrowserController* browser) {
  return VIInNavigation([[VIAboutList alloc] initWithBrowser:browser]);
}

UIViewController* VILog(VIBrowserController* browser) {
  return VIInNavigation([[VILogView alloc] initWithBrowser:browser]);
}
