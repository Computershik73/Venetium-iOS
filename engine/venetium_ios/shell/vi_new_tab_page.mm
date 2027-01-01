// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The new tab page of Chrome for iOS as it was on iOS 6: the sites visited most
// as tiles, each with the picture of its page and its icon, the tabs closed
// lately under them, and a bar at the bottom that leads to the bookmarks (and
// here to the history: there are no other devices to show the tabs of).

#include <algorithm>

#import <QuartzCore/QuartzCore.h>

#include "base/strings/sys_string_conversions.h"
#include "url/gurl.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_site_icons.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

constexpr CGFloat kBarHeight = 45;
constexpr CGFloat kIcon = 16;

// Room for the tabs' strip and the words in the bar: an iPad's.
BOOL IsWide(CGFloat width) {
  return width >= 600;
}

enum Panel {
  kMostVisited,
  kBookmarks,
  kHistory,
  kPanels,
};

// The tiles' places in a window |width| wide.
struct Tiles {
  explicit Tiles(CGFloat width) {
    const BOOL wide = IsWide(width);
    columns = wide ? (width >= 900 ? 4 : 3) : (width >= 460 ? 4 : 2);
    rows = wide ? (width >= 900 ? 2 : 3) : (width >= 460 ? 2 : 3);
    margin = wide ? 29 : (columns == 2 ? floor(width * 0.09) : 20);
    const CGFloat gap = wide ? 31 : (columns == 2 ? floor(width * 0.13) : 20);
    tile_width = floor((width - 2 * margin - (columns - 1) * gap) / columns);
    tile_height = round(tile_width * 2 / 3);
    across = tile_width + gap;
    down = tile_height + (wide ? 68 : 38);
    top = wide ? 21 : 18;
  }

  CGRect At(int i) const {
    return CGRectMake(margin + (i % columns) * across,
                      top + (i / columns) * down, tile_width, down);
  }

  int columns;
  int rows;
  CGFloat margin;
  CGFloat tile_width;
  CGFloat tile_height;
  CGFloat across;
  CGFloat down;
  CGFloat top;
};

NSString* HostOf(NSString* url) {
  NSString* host = [[NSURL URLWithString:url] host] ?: url;
  for (NSString* prefix in @[ @"www.", @"m." ]) {
    if ([host hasPrefix:prefix]) {
      host = [host substringFromIndex:prefix.length];
    }
  }
  return host;
}

UILabel* Label(CGFloat size, UIColor* color) {
  UILabel* label = [[UILabel alloc] init];
  label.font = [UIFont systemFontOfSize:size];
  label.textColor = color;
  label.backgroundColor = [UIColor clearColor];
  label.userInteractionEnabled = NO;
  return label;
}

CGFloat WidthOf(NSString* text, UIFont* font) {
  return ceil([text sizeWithFont:font].width);
}

}  // namespace

// --- A tile -----------------------------------------------------------------

// A site: the picture of its page, or its icon in large, or its letter, on a
// box; under it its icon and its name. Without a site it is the one that adds
// one.
@interface VITile : UIButton
@property(nonatomic, strong) VIPage* page;
@property(nonatomic, assign) CGFloat faceHeight;
- (instancetype)initWithPage:(VIPage*)page pinned:(BOOL)pinned wide:(BOOL)wide;
@end

@implementation VITile {
  UIImageView* _face;
  UIImageView* _picture;
  UILabel* _letter;
  UIImageView* _icon;
  UILabel* _name;
  UIImageView* _pin;
}

- (instancetype)initWithPage:(VIPage*)page pinned:(BOOL)pinned wide:(BOOL)wide {
  if ((self = [super initWithFrame:CGRectZero])) {
    _page = page;
    VIPalette* palette = [VIPalette current];
    _face = [[UIImageView alloc] initWithImage:VITileImage()];
    [self addSubview:_face];
    _name =
        Label(wide ? 14 : 13, palette.dark ? palette.text : VIRGB(0x555555));
    [self addSubview:_name];
    if (!page) {
      _picture = [[UIImageView alloc]
          initWithImage:VIIconImage(VIIconPlus, wide ? 34 : 26,
                                    palette.fieldIcon)];
      _picture.contentMode = UIViewContentModeCenter;
      [self addSubview:_picture];
      _name.text = L(@"Add a site");
      self.accessibilityLabel = _name.text;
      return self;
    }
    VISiteIcons* icons = [VISiteIcons sharedIcons];
    UIImage* icon = [icons iconOf:page.url];
    UIImage* picture = [icons pictureOf:page.url];
    _picture = [[UIImageView alloc] init];
    if (picture) {
      _picture.contentMode = UIViewContentModeScaleAspectFill;
      _picture.clipsToBounds = YES;
      _picture.image = picture;
    } else if (icon) {
      // (A small one is not blown up to where it is a few squares.)
      const CGFloat size =
          MIN(wide ? 48 : 36, MAX(24, 1.5 * icon.size.width * icon.scale));
      _picture.contentMode = UIViewContentModeCenter;
      _picture.image = [icons iconOf:page.url size:size];
    } else {
      NSString* host = HostOf(page.url);
      _letter = Label(wide ? 52 : 34, palette.fieldIcon);
      _letter.font = [UIFont fontWithName:@"HelveticaNeue-Light"
                                     size:_letter.font.pointSize]
                         ?: _letter.font;
      _letter.text =
          host.length ? [[host substringToIndex:1] uppercaseString] : @"?";
      _letter.textAlignment = NSTextAlignmentCenter;
      [self addSubview:_letter];
    }
    [self addSubview:_picture];
    _icon = [[UIImageView alloc] initWithImage:[icons iconOf:page.url
                                                        size:kIcon]];
    [self addSubview:_icon];
    _name.text = [page displayTitle];
    self.accessibilityLabel = _name.text;
    if (pinned) {
      // (On a disc: the picture under it may be of any colour.)
      _pin = [[UIImageView alloc]
          initWithImage:VIIconImage(VIIconPin, 12, palette.icon)];
      _pin.contentMode = UIViewContentModeCenter;
      _pin.backgroundColor = [palette.page colorWithAlphaComponent:0.85];
      _pin.layer.cornerRadius = 10;
      [self addSubview:_pin];
    }
  }
  return self;
}

- (void)setHighlighted:(BOOL)highlighted {
  [super setHighlighted:highlighted];
  _picture.alpha = _letter.alpha = highlighted ? 0.6 : 1;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGFloat width = self.bounds.size.width;
  _face.frame = CGRectMake(0, 0, width, _faceHeight);
  const CGFloat line = VIHairline();
  _picture.frame = CGRectInset(_face.frame, line, line);
  _letter.frame = _face.frame;
  // (The icon and the name together in the middle.)
  const CGFloat icon = _icon ? kIcon + 5 : 0;
  const CGFloat most = width - icon;
  const CGFloat text = MIN(most, WidthOf(_name.text, _name.font));
  const CGFloat left = floor((width - text - icon) / 2);
  const CGFloat y = _faceHeight + 8;
  _icon.frame = CGRectMake(left, y + 1, kIcon, kIcon);
  _name.frame = CGRectMake(left + icon, y, text, 18);
  _pin.frame = CGRectMake(width - 24, 4, 20, 20);
}

@end

// --- A tab closed lately ----------------------------------------------------

// Its icon and its title: a row of a list, or a word in a box.
@interface VIClosedTab : UIButton
@property(nonatomic, strong) VIPage* page;
- (CGFloat)wantedWidth;
@end

@implementation VIClosedTab {
  UIImageView* _icon;
  UILabel* _name;
}

- (instancetype)initWithPage:(VIPage*)page {
  if ((self = [super initWithFrame:CGRectZero])) {
    _page = page;
    VIPalette* palette = [VIPalette current];
    _icon = [[UIImageView alloc]
        initWithImage:[[VISiteIcons sharedIcons] iconOf:page.url size:kIcon]];
    [self addSubview:_icon];
    _name = Label(13, palette.dark ? palette.text : VIRGB(0x444444));
    _name.text = [page displayTitle];
    [self addSubview:_name];
    [self setBackgroundImage:VIColorImage(palette.highlight)
                    forState:UIControlStateHighlighted];
    self.accessibilityLabel = _name.text;
  }
  return self;
}

- (CGFloat)wantedWidth {
  return 10 + kIcon + 6 + MIN(130, WidthOf(_name.text, _name.font)) + 10;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  _icon.frame = CGRectMake(10, floor((size.height - kIcon) / 2), kIcon, kIcon);
  _name.frame = CGRectMake(10 + kIcon + 6, 0, size.width - 42, size.height);
}

@end

// --- The page ---------------------------------------------------------------

// (UIAlertView is on every iOS from 5 on; what took its place is iOS 8's.)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface VINewTabPage () <UITableViewDataSource,
                            UITableViewDelegate,
                            UIAlertViewDelegate>
@end

@implementation VINewTabPage {
  __weak VIBrowserController* _browser;
  Panel _panel;

  UIScrollView* _most;
  NSMutableArray* _tiles;
  // What the page is for, as long as it has no site to show.
  UILabel* _hint;
  UILabel* _closedTitle;
  UIImageView* _closedBox;
  NSMutableArray* _closed;
  // Of the width it was made for.
  CGFloat _width;

  UITableView* _list;
  // {title, pages}
  NSArray* _sections;

  UIView* _bar;
  UIView* _barLine;
  UIImageView* _logo;
  UILabel* _logoText;
  NSMutableArray* _panelButtons;
  UIView* _chosen;
  UIView* _chosenLine;

  BOOL _reloadScheduled;
}

- (instancetype)initWithBrowser:(VIBrowserController*)browser {
  if ((self = [super initWithFrame:CGRectZero])) {
    _browser = browser;
    self.clipsToBounds = YES;
    _most = [[UIScrollView alloc] init];
    _most.alwaysBounceVertical = YES;
    [self addSubview:_most];
    _tiles = [NSMutableArray array];
    _closed = [NSMutableArray array];

    _bar = [[UIView alloc] init];
    [self addSubview:_bar];
    _chosen = [[UIView alloc] init];
    [_bar addSubview:_chosen];
    _barLine = [[UIView alloc] init];
    [_bar addSubview:_barLine];
    _chosenLine = [[UIView alloc] init];
    [_bar addSubview:_chosenLine];
    _logo = [[UIImageView alloc]
        initWithImage:VIImageOfSize([UIImage imageNamed:@"Icon-72.png"]
                                        ?: [UIImage imageNamed:@"Icon.png"],
                                    22)];
    _logo.layer.cornerRadius = 4;
    _logo.clipsToBounds = YES;
    [_bar addSubview:_logo];
    _logoText = Label(19, [UIColor grayColor]);
    _logoText.font = [UIFont fontWithName:@"HelveticaNeue-Light" size:19]
                         ?: [UIFont systemFontOfSize:19];
    _logoText.text = @"venetium";
    [_bar addSubview:_logoText];
    _panelButtons = [NSMutableArray array];
    for (int i = 0; i < kPanels; ++i) {
      UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
      button.tag = i;
      button.titleLabel.font = [UIFont systemFontOfSize:14];
      [button addTarget:self
                    action:@selector(panelTapped:)
          forControlEvents:UIControlEventTouchUpInside];
      [_bar addSubview:button];
      [_panelButtons addObject:button];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(iconsChanged)
                                                 name:VISiteIconsChanged
                                               object:nil];
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// (Icons come in one after the other.)
- (void)iconsChanged {
  if (_reloadScheduled || self.hidden || !self.window) {
    return;
  }
  _reloadScheduled = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2),
                 dispatch_get_main_queue(), ^{
                   self->_reloadScheduled = NO;
                   if (!self.hidden && self->_panel == kMostVisited) {
                     [self rebuildTiles];
                   }
                 });
}

- (void)reload {
  VIPalette* palette = [VIPalette current];
  self.backgroundColor = palette.page;
  _bar.backgroundColor = palette.pageBar;
  _barLine.backgroundColor = palette.pageBarEdge;
  _chosen.backgroundColor = palette.chosen;
  _chosenLine.backgroundColor = palette.accent;
  _logoText.textColor = palette.secondaryText;
  [self paintPanelButtons];
  if (_panel != kMostVisited) {
    [self reloadList];
  }
  [self rebuildTiles];
  [self setNeedsLayout];
}

- (void)paintPanelButtons {
  VIPalette* palette = [VIPalette current];
  const BOOL wide = IsWide(self.bounds.size.width);
  NSArray* names = @[ L(@"Most visited"), L(@"Bookmarks"), L(@"History") ];
  const VIIcon icons[] = {VIIconGrid, VIIconStarFilled, VIIconClock};
  for (UIButton* button in _panelButtons) {
    const NSInteger i = button.tag;
    NSString* name = [names objectAtIndex:i];
    button.accessibilityLabel = name;
    [button setTitle:wide ? name : nil forState:UIControlStateNormal];
    // (The flat look has no ground under the chosen one: its word is blue.)
    const BOOL blue = VIFlatLook() && i == _panel;
    [button setTitleColor:blue           ? palette.accent
                          : palette.dark ? palette.text
                                         : VIRGB(0x6b6b6b)
                 forState:UIControlStateNormal];
    [button setImage:wide ? nil
                          : VIIconImage(icons[i], 24,
                                        blue ? palette.accent : palette.icon)
            forState:UIControlStateNormal];
  }
}

- (void)giveBack {
  for (NSMutableArray* views in @[ _tiles, _closed ]) {
    for (UIView* view in views) {
      [view removeFromSuperview];
    }
    [views removeAllObjects];
  }
  _sections = nil;
  [_list reloadData];
  [[VISiteIcons sharedIcons] forgetPictures];
}

- (void)panelTapped:(UIButton*)button {
  [self showPanel:button.tag];
}

- (void)showPanel:(int)panel {
  if (panel < 0 || panel >= kPanels) {
    return;
  }
  _panel = static_cast<Panel>(panel);
  [self paintPanelButtons];
  if (_panel != kMostVisited) {
    [self reloadList];
    [_list setContentOffset:CGPointZero animated:NO];
  }
  [self setNeedsLayout];
}

// --- Most visited -----------------------------------------------------------

- (void)rebuildTiles {
  const CGFloat width = self.bounds.size.width;
  if (width <= 0) {
    return;
  }
  _width = width;
  VIPalette* palette = [VIPalette current];
  for (NSArray* views in @[ _tiles, _closed ]) {
    for (UIView* view in views) {
      [view removeFromSuperview];
    }
  }
  [_tiles removeAllObjects];
  [_closed removeAllObjects];
  const BOOL wide = IsWide(width);
  const Tiles tiles(width);
  // As many as the screen has places for, or more if the user put more there;
  // and after them the one that adds a site.
  VIStore* store = [VIStore sharedStore];
  const NSUInteger pinned = [store pinnedSites].count;
  const NSUInteger places = tiles.columns * tiles.rows;
  NSArray* pages = [store mostVisited:MAX(places, pinned)];
  const int count = static_cast<int>(pages.count) + 1;
  NSMutableArray* urls = [NSMutableArray array];
  for (int i = 0; i < count; ++i) {
    VIPage* page = i < count - 1 ? [pages objectAtIndex:i] : nil;
    VITile* tile =
        [[VITile alloc] initWithPage:page
                              pinned:static_cast<NSUInteger>(i) < pinned
                                wide:wide];
    tile.faceHeight = tiles.tile_height;
    tile.frame = tiles.At(i);
    if (page) {
      [urls addObject:page.url];
      [tile addTarget:self
                    action:@selector(tileTapped:)
          forControlEvents:UIControlEventTouchUpInside];
      [tile addGestureRecognizer:[[UILongPressGestureRecognizer alloc]
                                     initWithTarget:self
                                             action:@selector(tileHeld:)]];
    } else {
      [tile addTarget:self
                    action:@selector(addTapped)
          forControlEvents:UIControlEventTouchUpInside];
    }
    [_most addSubview:tile];
    [_tiles addObject:tile];
  }

  const int rows = (count + tiles.columns - 1) / tiles.columns;
  CGFloat y = tiles.top + rows * tiles.down;
  if (!_hint) {
    _hint = Label(15, palette.secondaryText);
    _hint.numberOfLines = 0;
    _hint.textAlignment = NSTextAlignmentCenter;
    [_most addSubview:_hint];
  }
  _hint.hidden = pages.count > 0;
  if (!pages.count) {
    _hint.textColor = palette.secondaryText;
    _hint.text = L(@"The sites you visit most will appear here. Tap + to add "
                   @"one yourself.");
    const CGFloat room = MIN(width - 2 * tiles.margin, 420);
    const CGFloat height =
        ceil([_hint.text sizeWithFont:_hint.font
                    constrainedToSize:CGSizeMake(room, 400)]
                 .height);
    _hint.frame = CGRectMake(floor((width - room) / 2), y + 4, room, height);
    y += height + 24;
  }

  NSArray* closed = [store recentlyClosed];
  if (!_closedTitle) {
    _closedTitle = Label(15, palette.secondaryText);
    _closedTitle.font = [UIFont boldSystemFontOfSize:15];
    [_most addSubview:_closedTitle];
    _closedBox = [[UIImageView alloc] init];
    [_most insertSubview:_closedBox atIndex:0];
  }
  _closedTitle.text = L(@"Recently closed");
  _closedTitle.textColor = palette.secondaryText;
  _closedBox.image = VITileImage();
  _closedTitle.hidden = _closedBox.hidden = !closed.count;
  y += wide ? 0 : 6;
  if (closed.count) {
    _closedTitle.frame =
        CGRectMake(tiles.margin, y, width - 2 * tiles.margin, 20);
    y += 20 + 12;
    const CGFloat box = width - 2 * tiles.margin;
    CGFloat x = 0;
    const CGFloat top = y;
    for (VIPage* page in closed) {
      VIClosedTab* tab = [[VIClosedTab alloc] initWithPage:page];
      if (wide) {
        const CGFloat wanted = [tab wantedWidth];
        if (x + wanted > box) {
          break;
        }
        tab.frame = CGRectMake(tiles.margin + x, y, wanted, 42);
        x += wanted;
      } else {
        if (_closed.count == 5) {
          break;
        }
        tab.frame = CGRectMake(tiles.margin, y, box, 40);
        y += 40;
      }
      [tab addTarget:self
                    action:@selector(closedTapped:)
          forControlEvents:UIControlEventTouchUpInside];
      [_most addSubview:tab];
      [_closed addObject:tab];
    }
    if (wide) {
      y += 42;
    }
    _closedBox.frame = CGRectMake(tiles.margin, top, box, y - top);
    y += 20;
  }
  _most.contentSize = CGSizeMake(width, y);
  [_browser fetchIconsOfSites:urls];
}

- (void)tileTapped:(VITile*)tile {
  [_browser navigateToText:tile.page.url];
}

- (void)closedTapped:(VIClosedTab*)tab {
  [_browser openRecentTab:tab.page.url];
}

- (void)tileHeld:(UILongPressGestureRecognizer*)press {
  if (press.state != UIGestureRecognizerStateBegan) {
    return;
  }
  VITile* tile = static_cast<VITile*>(press.view);
  NSString* url = tile.page.url;
  NSString* name = tile.page.title;
  const BOOL pinned = [[VIStore sharedStore] isPinned:url];
  VIBrowserController* browser = _browser;
  __weak VINewTabPage* weakSelf = self;
  [browser
      showContextMenuAt:[press locationInView:tile]
                 ofView:tile
                  title:HostOf(url)
               commands:@[
                 L(@"Open in new tab"), pinned ? L(@"Unpin") : L(@"Pin"),
                 L(@"Delete")
               ]
                 chosen:^(NSUInteger index) {
                   VIStore* store = [VIStore sharedStore];
                   if (index == 0) {
                     [browser openInNewTab:GURL(base::SysNSStringToUTF8(url))];
                     return;
                   }
                   if (index == 1 && !pinned) {
                     [store pinSite:url title:name];
                   } else {
                     [store unpinSite:url];
                   }
                   if (index == 2) {
                     [store hideFromMostVisited:url];
                   }
                   [weakSelf reload];
                 }];
}

// --- A site added by its address --------------------------------------------

- (void)addTapped {
  [self askForSite:nil];
}

// |wrong| is what was typed before, if that was no address.
- (void)askForSite:(NSString*)wrong {
  UIAlertView* alert = [[UIAlertView alloc]
          initWithTitle:L(@"Add a site")
                message:wrong ? L(@"This is not a web address.") : nil
               delegate:self
      cancelButtonTitle:L(@"Cancel")
      otherButtonTitles:L(@"Add"), nil];
  alert.alertViewStyle = UIAlertViewStylePlainTextInput;
  UITextField* field = [alert textFieldAtIndex:0];
  field.placeholder = L(@"Web address");
  field.text = wrong;
  field.keyboardType = UIKeyboardTypeURL;
  field.autocapitalizationType = UITextAutocapitalizationTypeNone;
  field.autocorrectionType = UITextAutocorrectionTypeNo;
  [alert show];
}

- (void)alertView:(UIAlertView*)alert
    didDismissWithButtonIndex:(NSInteger)button {
  if (button != alert.cancelButtonIndex) {
    [self pinText:[alert textFieldAtIndex:0].text];
  }
}

- (void)pinText:(NSString*)text {
  if (!text.length) {
    return;
  }
  NSString* url = [_browser addressFromText:text];
  if (!url) {
    [self askForSite:text];
    return;
  }
  [[VIStore sharedStore] pinSite:url title:nil];
  [self reload];
}

// --- The bookmarks and the history ------------------------------------------

- (void)reloadList {
  if (!_list) {
    _list = [[UITableView alloc] initWithFrame:CGRectZero
                                         style:UITableViewStylePlain];
    _list.dataSource = self;
    _list.delegate = self;
    _list.rowHeight = 46;
    _list.tableFooterView = [[UIView alloc] init];
    [self insertSubview:_list belowSubview:_bar];
  }
  VIPalette* palette = [VIPalette current];
  _list.backgroundColor = palette.page;
  _list.separatorColor = palette.dark ? palette.divider : VIRGB(0xebebeb);
  VIStore* store = [VIStore sharedStore];
  if (_panel == kBookmarks) {
    NSArray* pages = [store bookmarks];
    _sections = pages.count ? @[ @{@"title" : @"", @"pages" : pages} ] : @[];
  } else {
    _sections = VIHistoryByDays();
  }
  [_list reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return MAX(1, _sections.count);
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return _sections.count
             ? [[[_sections objectAtIndex:section] objectForKey:@"pages"] count]
             : 0;
}

- (NSString*)headOf:(NSInteger)section {
  if (!_sections.count) {
    return _panel == kBookmarks ? L(@"No bookmarks yet")
                                : L(@"No pages visited yet");
  }
  return [[_sections objectAtIndex:section] objectForKey:@"title"];
}

- (CGFloat)tableView:(UITableView*)table
    heightForHeaderInSection:(NSInteger)section {
  return [self headOf:section].length ? 32 : 0;
}

- (UIView*)tableView:(UITableView*)table
    viewForHeaderInSection:(NSInteger)section {
  NSString* text = [self headOf:section];
  if (!text.length) {
    return nil;
  }
  UIImageView* head = [[UIImageView alloc] initWithImage:VICardHeadImage()];
  UILabel* title = Label(14, [VIPalette current].text);
  title.font = [UIFont boldSystemFontOfSize:14];
  title.text = text;
  title.frame = CGRectMake(12, 0, 280, 31);
  title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  head.frame = CGRectMake(0, 0, 304, 32);
  [head addSubview:title];
  return head;
}

- (VIPage*)pageAt:(NSIndexPath*)path {
  return [[[_sections objectAtIndex:path.section] objectForKey:@"pages"]
      objectAtIndex:path.row];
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

- (void)tableView:(UITableView*)table
    didSelectRowAtIndexPath:(NSIndexPath*)path {
  NSString* url = [self pageAt:path].url;
  [table deselectRowAtIndexPath:path animated:NO];
  [_browser navigateToText:url];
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
  NSString* url = [self pageAt:path].url;
  if (_panel == kBookmarks) {
    [[VIStore sharedStore] removeBookmark:url];
  } else {
    [[VIStore sharedStore] removeFromHistory:url];
  }
  [self reloadList];
}

// --- Its layout -------------------------------------------------------------

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  const BOOL wide = IsWide(size.width);
  if (size.width != _width) {
    [self paintPanelButtons];
    [self rebuildTiles];
  }
  const CGFloat height = MAX(0, size.height - kBarHeight);
  _most.frame = CGRectMake(0, 0, size.width, height);
  _most.hidden = _panel != kMostVisited;
  _list.hidden = _panel == kMostVisited;
  // (A column in the middle, as wide as one reads.)
  const CGFloat column = MIN(size.width, 720);
  _list.frame = CGRectMake(floor((size.width - column) / 2), wide ? 12 : 0,
                           column, height - (wide ? 12 : 0));

  _bar.frame = CGRectMake(0, height, size.width, kBarHeight);
  const CGFloat line = VIHairline();
  _barLine.frame = CGRectMake(0, 0, size.width, line);
  _logo.frame = CGRectMake(10, 12, 22, 22);
  _logoText.frame = CGRectMake(37, 9, 90, 26);
  CGFloat widths[kPanels];
  CGFloat sum = 0;
  for (int i = 0; i < kPanels; ++i) {
    UIButton* button = [_panelButtons objectAtIndex:i];
    widths[i] = wide ? WidthOf([button titleForState:UIControlStateNormal],
                               button.titleLabel.font) +
                           30
                     : MIN(72, floor((size.width - 125) / kPanels));
    sum += widths[i];
  }
  CGFloat x = wide ? floor((size.width - sum) / 2) : size.width - sum;
  for (int i = 0; i < kPanels; ++i) {
    UIButton* button = [_panelButtons objectAtIndex:i];
    button.frame = CGRectMake(x, 0, widths[i], kBarHeight);
    if (i == _panel) {
      _chosen.frame = CGRectMake(x, line, widths[i], kBarHeight - line);
      _chosenLine.frame = CGRectMake(x, 0, widths[i], 3);
    }
    x += widths[i];
  }
}

@end

#pragma clang diagnostic pop
