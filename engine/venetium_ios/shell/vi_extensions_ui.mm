// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_extensions_ui.h"

#include <math.h>

#include <algorithm>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#import <QuartzCore/QuartzCore.h>

#include "base/apple/scoped_cftyperef.h"
#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/single_thread_task_runner.h"
#include "base/time/time.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/file_select_listener.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/page_navigator.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_view_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/shell/browser/shell.h"
#include "skia/ext/skia_utils_ios.h"
#include "third_party/blink/public/common/web_preferences/web_preferences.h"
#include "third_party/blink/public/mojom/context_menu/context_menu.mojom.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"
#include "venetium_ios/extensions/vi_extensions.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_downloads.h"
#import "venetium_ios/shell/vi_files.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_info_bar.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

using venetium::ExtensionButton;
using venetium::ExtensionFacts;
using venetium::ExtensionMenuItem;
using venetium::ExtensionMenuPlace;
using venetium::ExtensionQuestion;
using venetium::Extensions;
using venetium::ExtensionSource;

namespace {

// Posted when the list, a button or an icon has changed.
NSString* const kChanged = @"VIExtensionsChanged";

constexpr char kStore[] = "https://chromewebstore.google.com/category/extensions";

// The list's icons, and the menu's, in points.
constexpr CGFloat kListIcon = 32;
constexpr CGFloat kMenuIcon = 22;
constexpr CGFloat kHeadIcon = 20;
constexpr CGFloat kBadgeHeight = 18;

// How long (s) a notice of an extension's stays.
constexpr NSTimeInterval kNoticeShown = 12;

NSString* Text(const std::string& text) {
  return base::SysUTF8ToNSString(text) ?: @"";
}

std::string Plain(NSString* text) {
  return base::SysNSStringToUTF8(text ?: @"");
}

VIBrowserController* Browser() {
  return [VIBrowserController sharedController];
}

void Say(NSString* text) {
  [Browser() showNotice:text];
}

UIColor* ColorOf(SkColor color) {
  return [UIColor colorWithRed:SkColorGetR(color) / 255.0
                         green:SkColorGetG(color) / 255.0
                          blue:SkColorGetB(color) / 255.0
                         alpha:SkColorGetA(color) / 255.0];
}

UIImage* ImageOf(const SkBitmap& bitmap) {
  if (bitmap.drawsNothing()) {
    return nil;
  }
  base::apple::ScopedCFTypeRef<CGColorSpaceRef> space(
      CGColorSpaceCreateDeviceRGB());
  return skia::SkBitmapToUIImageWithColorSpace(bitmap, 1, space.get());
}

// (null: this Venetium has none.)
Extensions* Engine() {
  return Extensions::Get();
}

bool FactsOf(const std::string& name, ExtensionFacts* facts) {
  Extensions* engine = Engine();
  if (!engine) {
    return false;
  }
  for (ExtensionFacts& one : engine->List()) {
    if (one.id == name) {
      *facts = std::move(one);
      return true;
    }
  }
  return false;
}

// The page in front, if there is one.
content::WebContents* PageInFront() {
  VITab* tab = Browser().selectedTab;
  return tab.shell && !tab.ntp ? tab.shell->web_contents() : nullptr;
}

void OpenInTab(const GURL& url) {
  [Browser() openTab:url select:YES at:-1];
}

// |then| once no list is over the browser.
void WithoutLists(void (^then)(void)) {
  VIBrowserController* browser = Browser();
  if (browser.presentedViewController) {
    [browser dismissViewControllerAnimated:YES completion:then];
  } else {
    then();
  }
}

// What is over everything else that the browser shows.
UIView* ViewInFront() {
  UIViewController* controller = Browser();
  while (controller.presentedViewController) {
    controller = controller.presentedViewController;
  }
  return controller.view;
}

}  // namespace

// --- Icons ------------------------------------------------------------------

// The engine reads them from files: one is asked for once, and a piece of a puzzle
// stands for it until it is there.
@interface VIExtensionIcons : NSObject
+ (VIExtensionIcons*)shared;
- (UIImage*)iconOf:(const ExtensionFacts&)facts size:(CGFloat)size;
// (The menu's are asked for before it is opened: it is gone again too soon to wait
// for them.)
- (void)fetchPinned;
- (void)tellSoon;
@end

@implementation VIExtensionIcons {
  // By "ID VERSION SIZE" (a newer version may have another): a picture, or NSNull (asked for, or it has none).
  NSMutableDictionary* _icons;
}

+ (VIExtensionIcons*)shared {
  static VIExtensionIcons* icons = [[VIExtensionIcons alloc] init];
  return icons;
}

- (instancetype)init {
  if ((self = [super init])) {
    _icons = [NSMutableDictionary dictionary];
  }
  return self;
}

- (UIImage*)iconOf:(const ExtensionFacts&)facts size:(CGFloat)size {
  NSString* key = [NSString stringWithFormat:@"%@ %@ %d", Text(facts.id),
                                             Text(facts.version),
                                             static_cast<int>(size)];
  id known = [_icons objectForKey:key];
  if (!known) {
    [_icons setObject:[NSNull null] forKey:key];
    __weak VIExtensionIcons* weakSelf = self;
    Engine()->Icon(
        facts.id, static_cast<int>(size * [UIScreen mainScreen].scale),
        base::BindOnce(^(const SkBitmap& bitmap) {
          if (UIImage* image = ImageOf(bitmap)) {
            [weakSelf keep:VIImageOfSize(image, size) as:key];
          }
        }));
    known = [_icons objectForKey:key];
  }
  if ([known isKindOfClass:[UIImage class]]) {
    return known;
  }
  return VIIconImage(VIIconExtension, size, [VIPalette current].fieldIcon);
}

- (void)keep:(UIImage*)image as:(NSString*)key {
  [_icons setObject:image forKey:key];
  [self tellSoon];
}

- (void)fetchPinned {
  NSArray* pinned = [[VIStore sharedStore] pinnedExtensions];
  for (const ExtensionFacts& facts : Engine()->List()) {
    if ([pinned containsObject:Text(facts.id)]) {
      [self iconOf:facts size:kMenuIcon];
      [self iconOf:facts size:kHeadIcon];
    }
  }
}

// (Once for all that come in at a time.)
- (void)tellSoon {
  [NSObject cancelPreviousPerformRequestsWithTarget:self
                                           selector:@selector(tell)
                                             object:nil];
  [self performSelector:@selector(tell) withObject:nil afterDelay:0.05];
}

- (void)tell {
  [[NSNotificationCenter defaultCenter] postNotificationName:kChanged
                                                      object:nil];
}

@end

// --- The menu's rows --------------------------------------------------------

@implementation VIExtensionRow {
  NSString* _badge;
  UIColor* _badgeColor;
  UIColor* _badgeTextColor;
}

@synthesize extensionId = _extensionId;
@synthesize title = _title;
@synthesize icon = _icon;
@synthesize enabled = _enabled;
@synthesize badgeWidth = _badgeWidth;

- (instancetype)initWithFacts:(const ExtensionFacts&)facts
                       button:(const ExtensionButton&)button {
  if ((self = [super init])) {
    _extensionId = Text(facts.id);
    _title = Text(facts.name);
    _icon = [[VIExtensionIcons shared] iconOf:facts size:kMenuIcon];
    // (One with no button has nothing to press, but its page tells of it.)
    _enabled = !button.there || button.enabled;
    _badge = Text(button.badge);
    if (_badge.length) {
      // (What an extension does not say Chrome makes blue.)
      _badgeColor = SkColorGetA(button.badge_color)
                        ? ColorOf(button.badge_color)
                        : [VIPalette current].accent;
      _badgeTextColor = ColorOf(button.badge_text_color);
      _badgeWidth =
          MAX(kBadgeHeight,
              ceil([_badge sizeWithFont:[self badgeFont]].width) + 12);
    }
  }
  return self;
}

- (UIFont*)badgeFont {
  return [UIFont boldSystemFontOfSize:12];
}

- (UIView*)badgeView {
  UILabel* label = [[UILabel alloc]
      initWithFrame:CGRectMake(0, 0, _badgeWidth, kBadgeHeight)];
  label.text = _badge;
  label.font = [self badgeFont];
  label.textAlignment = NSTextAlignmentCenter;
  label.textColor = _badgeTextColor;
  label.backgroundColor = [UIColor clearColor];
  label.layer.backgroundColor = _badgeColor.CGColor;
  label.layer.cornerRadius = kBadgeHeight / 2;
  label.userInteractionEnabled = NO;
  return label;
}

@end

NSArray* VIPinnedExtensionRows() {
  NSMutableArray* rows = [NSMutableArray array];
  Extensions* engine = Engine();
  if (!engine) {
    return rows;
  }
  const std::vector<ExtensionFacts> all = engine->List();
  content::WebContents* page = PageInFront();
  for (NSString* name in [[VIStore sharedStore] pinnedExtensions]) {
    const std::string wanted = Plain(name);
    for (const ExtensionFacts& facts : all) {
      if (facts.id == wanted && facts.enabled) {
        [rows addObject:[[VIExtensionRow alloc]
                            initWithFacts:facts
                                   button:engine->Button(facts.id, page)]];
      }
    }
  }
  return rows;
}

// --- The question -----------------------------------------------------------

namespace {

constexpr CGFloat kSide = 16;

// A button with words, as the bars' at the page's bottom.
UIButton* WordButton(NSString* title, BOOL wanted) {
  VIPalette* palette = [VIPalette current];
  UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
  button.titleLabel.font = [UIFont boldSystemFontOfSize:14];
  button.titleLabel.adjustsFontSizeToFitWidth = YES;
  [button setTitle:title forState:UIControlStateNormal];
  [button setTitleColor:wanted ? [UIColor whiteColor] : palette.text
               forState:UIControlStateNormal];
  [button setBackgroundImage:VIButtonImage(wanted, NO)
                    forState:UIControlStateNormal];
  [button setBackgroundImage:VIButtonImage(wanted, YES)
                    forState:UIControlStateHighlighted];
  return button;
}

UILabel* Label(NSString* text, UIFont* font, UIColor* color) {
  UILabel* label = [[UILabel alloc] init];
  label.text = text;
  label.font = font;
  label.textColor = color;
  label.numberOfLines = 0;
  label.backgroundColor = [UIColor clearColor];
  return label;
}

CGFloat HeightOf(UILabel* label, CGFloat width) {
  return ceil([label.text sizeWithFont:label.font
                     constrainedToSize:CGSizeMake(width, 2000)
                         lineBreakMode:NSLineBreakByWordWrapping]
                  .height);
}

}  // namespace

// What an extension may do, told before it is installed: a card in the middle, over
// whatever is shown. Only its buttons answer: a tap beside it is none.
@interface VIExtensionQuestion : UIView
- (instancetype)initWithQuestion:(const ExtensionQuestion&)question
                          answer:(base::OnceCallback<void(bool)>)answer;
- (void)answer:(BOOL)yes;
@end

static __weak VIExtensionQuestion* g_question = nil;

@implementation VIExtensionQuestion {
  VICard* _card;
  UIImageView* _icon;
  UILabel* _title;
  UILabel* _version;
  UIScrollView* _scroll;
  NSMutableArray* _lines;
  UIButton* _yes;
  UIButton* _no;
  base::OnceCallback<void(bool)> _answer;
}

- (instancetype)initWithQuestion:(const ExtensionQuestion&)question
                          answer:(base::OnceCallback<void(bool)>)answer {
  if ((self = [super initWithFrame:CGRectZero])) {
    _answer = std::move(answer);
    VIPalette* palette = [VIPalette current];
    self.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    _card = [[VICard alloc] init];
    [self addSubview:_card];
    UIView* inside = _card.inside;
    UIImage* icon = ImageOf(question.icon);
    _icon = [[UIImageView alloc]
        initWithImage:icon ? VIImageOfSize(icon, 40)
                           : VIIconImage(VIIconExtension, 40,
                                         palette.fieldIcon)];
    [inside addSubview:_icon];
    NSString* name = Text(question.name);
    _title = Label(
        [NSString stringWithFormat:question.more_rights
                                       ? L(@"“%@” wants to do more")
                                       : L(@"Install “%@”?"),
                                   name],
        [UIFont boldSystemFontOfSize:17], palette.text);
    [inside addSubview:_title];
    _version = Label(question.version.empty()
                         ? @""
                         : [NSString stringWithFormat:L(@"Version %@"),
                                                      Text(question.version)],
                     [UIFont systemFontOfSize:13], palette.secondaryText);
    [inside addSubview:_version];
    _scroll = [[UIScrollView alloc] init];
    _scroll.backgroundColor = [UIColor clearColor];
    [inside addSubview:_scroll];
    _lines = [NSMutableArray array];
    UIFont* font = [UIFont systemFontOfSize:15];
    if (question.permissions.empty()) {
      [_lines addObject:Label(L(@"It asks for no special permissions."), font,
                              palette.text)];
    } else {
      [_lines addObject:Label(L(@"It will be able to:"), font, palette.text)];
      for (const std::string& line : question.permissions) {
        [_lines addObject:Label([@"•  " stringByAppendingString:Text(line)],
                                font, palette.text)];
      }
    }
    for (UILabel* line in _lines) {
      [_scroll addSubview:line];
    }
    _yes = WordButton(question.more_rights ? L(@"Allow") : L(@"Install"), YES);
    _no = WordButton(question.more_rights ? L(@"Don’t allow") : L(@"Cancel"),
                     NO);
    [_yes addTarget:self
                  action:@selector(yes)
        forControlEvents:UIControlEventTouchUpInside];
    [_no addTarget:self
                  action:@selector(no)
        forControlEvents:UIControlEventTouchUpInside];
    [inside addSubview:_yes];
    [inside addSubview:_no];
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  const CGFloat width = MIN(340, size.width - 24);
  const CGFloat inner = width - 2 * kSide;
  const CGFloat beside = inner - 40 - 12;
  const CGFloat title = MIN(HeightOf(_title, beside), 66);
  const CGFloat version = _version.text.length ? 18 : 0;
  _icon.frame = CGRectMake(kSide, kSide, 40, 40);
  const CGFloat head = MAX(40, title + version);
  const CGFloat top = kSide + floor((head - title - version) / 2);
  _title.frame = CGRectMake(kSide + 52, top, beside, title);
  _version.frame = CGRectMake(kSide + 52, top + title, beside, version);
  CGFloat y = 0;
  for (UILabel* line in _lines) {
    const CGFloat height = HeightOf(line, inner);
    line.frame = CGRectMake(kSide, y, inner, height);
    y += height + 7;
  }
  y = MAX(0, y - 7);
  const CGFloat above = kSide + head + 14;
  constexpr CGFloat kButtons = 14 + 36 + 14;
  const CGFloat room = size.height - 2 * 30 - above - kButtons;
  const CGFloat text = MIN(y, MAX(40, room));
  _scroll.frame = CGRectMake(0, above, width, text);
  _scroll.contentSize = CGSizeMake(width, y);
  const CGFloat half = floor((inner - 10) / 2);
  const CGFloat buttons = above + text + 14;
  _no.frame = CGRectMake(kSide, buttons, half, 36);
  _yes.frame = CGRectMake(width - kSide - half, buttons, half, 36);
  const CGFloat height = above + text + kButtons;
  [_card placeBox:CGRectMake(floor((size.width - width) / 2),
                             floor((size.height - height) / 2), width, height)
          arrowAt:CGPointMake(NAN, NAN)];
}

- (void)show {
  // (Another one that waits for its answer is none any more.)
  [g_question answer:NO];
  g_question = self;
  UIView* view = ViewInFront();
  self.frame = view.bounds;
  [view endEditing:YES];
  [view addSubview:self];
  [self layoutIfNeeded];
  if (_scroll.contentSize.height > _scroll.bounds.size.height) {
    [_scroll flashScrollIndicators];
  }
  self.alpha = 0;
  [UIView animateWithDuration:0.15
                   animations:^{
                     self.alpha = 1;
                   }];
}

- (void)yes {
  [self answer:YES];
}

- (void)no {
  [self answer:NO];
}

- (void)answer:(BOOL)yes {
  if (!_answer) {
    return;
  }
  base::OnceCallback<void(bool)> answer = std::move(_answer);
  self.userInteractionEnabled = NO;
  [UIView animateWithDuration:0.12
      animations:^{
        self.alpha = 0;
      }
      completion:^(BOOL) {
        [self removeFromSuperview];
      }];
  std::move(answer).Run(yes);
}

// (What it was over was closed: nobody can answer any more. Only covered by a list,
// it waits.)
- (void)dealloc {
  if (_answer) {
    base::OnceCallback<void(bool)> answer = std::move(_answer);
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(answer), false));
  }
}

@end

// --- The popup --------------------------------------------------------------

@interface VIExtensionPopup : UIView
- (instancetype)initWithFacts:(const ExtensionFacts&)facts
                     contents:(std::unique_ptr<content::WebContents>)contents;
- (void)show;
- (void)pageWants:(CGSize)size;
// The page's ground, which goes on beside one that is narrower than the screen.
- (void)pageIsOf:(UIColor*)color;
- (void)close;
@end

namespace {

// (Chrome's limits for a popup.)
constexpr CGFloat kMostWide = 800;
constexpr CGFloat kMostHigh = 600;
constexpr CGFloat kHead = 40;
// A page that says less of its width than this goes with any.
constexpr CGFloat kFixedFrom = 240;

// The popup's page: what it asks of its window.
class PopupPage : public content::WebContentsDelegate,
                  public content::WebContentsObserver {
 public:
  PopupPage(VIExtensionPopup* popup,
            std::unique_ptr<content::WebContents> contents)
      : content::WebContentsObserver(contents.get()),
        popup_(popup),
        contents_(std::move(contents)) {
    contents_->SetDelegate(this);
    // (It is made for a window of its own size: none of a phone's ways with a page
    // that has no viewport of its own, which lay it out 980 points wide.)
    blink::web_pref::WebPreferences preferences =
        contents_->GetOrCreateWebPreferences();
    preferences.viewport_enabled = false;
    preferences.viewport_meta_enabled = false;
    contents_->SetWebPreferences(preferences);
    AskForSize();
  }

  ~PopupPage() override {
    Observe(nullptr);
    contents_->SetDelegate(nullptr);
  }

  content::WebContents* contents() { return contents_.get(); }

  // content::WebContentsObserver:
  void RenderFrameCreated(content::RenderFrameHost* frame) override {
    if (frame->IsInPrimaryMainFrame()) {
      AskForSize();
    }
  }

  void OnBackgroundColorChanged() override {
    const std::optional<SkColor> color = contents_->GetBackgroundColor();
    if (color && SkColorGetA(*color) == 0xff) {
      [popup_ pageIsOf:ColorOf(*color)];
    }
  }

  // content::WebContentsDelegate:
  void UpdatePreferredSize(content::WebContents* contents,
                           const gfx::Size& size) override {
    [popup_ pageWants:CGSizeMake(size.width(), size.height())];
  }

  void CloseContents(content::WebContents* contents) override {
    // (Not from within its own call.)
    __weak VIExtensionPopup* popup = popup_;
    dispatch_async(dispatch_get_main_queue(), ^{
      [popup close];
    });
  }

  content::WebContents* OpenURLFromTab(
      content::WebContents* source,
      const content::OpenURLParams& params,
      base::OnceCallback<void(content::NavigationHandle&)> then) override {
    if (params.disposition == WindowOpenDisposition::CURRENT_TAB) {
      source->GetController().LoadURLWithParams(
          content::NavigationController::LoadURLParams(params));
      return source;
    }
    return Opened(params.url,
                  params.disposition !=
                      WindowOpenDisposition::NEW_BACKGROUND_TAB);
  }

  content::WebContents* AddNewContents(
      content::WebContents* source,
      std::unique_ptr<content::WebContents> new_contents,
      const GURL& target,
      WindowOpenDisposition disposition,
      const blink::mojom::WindowFeatures& features,
      bool user_gesture,
      bool* was_blocked) override {
    // (Its address in a tab; the window that was made for it is given up.)
    const GURL url = target;
    __weak VIExtensionPopup* popup = popup_;
    dispatch_async(dispatch_get_main_queue(), ^{
      [popup close];
      if (url.is_valid() && !url.IsAboutBlank()) {
        OpenInTab(url);
      }
    });
    return nullptr;
  }

  bool HandleContextMenu(content::RenderFrameHost& frame,
                         const content::ContextMenuParams& params) override {
    return true;
  }

  void RunFileChooser(content::RenderFrameHost* frame,
                      scoped_refptr<content::FileSelectListener> listener,
                      const blink::mojom::FileChooserParams& params) override {
    // (A popup would be closed by what chooses the file: its options' page is
    // the place for one.)
    listener->FileSelectionCanceled();
    Say(L(@"Open the extension’s options to choose a file"));
  }

 private:
  void AskForSize() {
    if (content::RenderViewHost* host =
            contents_->GetPrimaryMainFrame()->GetRenderViewHost()) {
      host->EnablePreferredSizeMode();
    }
  }

  content::WebContents* Opened(const GURL& url, bool select) {
    __weak VIExtensionPopup* popup = popup_;
    const GURL kept = url;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (select) {
        [popup close];
      }
      [Browser() openTab:kept select:select at:-1];
    });
    return nullptr;
  }

  __weak VIExtensionPopup* popup_;
  std::unique_ptr<content::WebContents> contents_;
};

}  // namespace

static __weak VIExtensionPopup* g_popup = nil;

// An extension's own page over the browser: on a phone a sheet out of the screen's
// bottom, on an iPad a card at the menu's button. A tap beside it closes it.
@implementation VIExtensionPopup {
  std::unique_ptr<PopupPage> _page;
  ExtensionFacts _facts;
  VICard* _card;
  UIView* _head;
  UIView* _line;
  UIImageView* _icon;
  UILabel* _name;
  UIButton* _closeButton;
  UIView* _place;
  // What the page says it needs (0: nothing yet).
  CGSize _wanted;
  CGFloat _keyboard;
  BOOL _closing;
}

- (instancetype)initWithFacts:(const ExtensionFacts&)facts
                     contents:(std::unique_ptr<content::WebContents>)contents {
  if ((self = [super initWithFrame:CGRectZero])) {
    VIPalette* palette = [VIPalette current];
    self.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = [UIColor clearColor];
    _card = [[VICard alloc] init];
    [self addSubview:_card];
    UIView* inside = _card.inside;
    _place = [[UIView alloc] init];
    _place.clipsToBounds = YES;
    // (A page that says nothing of its ground is white, as in Chrome.)
    _place.backgroundColor = [UIColor whiteColor];
    inside.backgroundColor = [UIColor whiteColor];
    [inside addSubview:_place];
    _head = [[UIView alloc] init];
    _head.backgroundColor = palette.menu;
    [inside addSubview:_head];
    _line = [[UIView alloc] init];
    _line.backgroundColor = palette.menuEdge;
    [_head addSubview:_line];
    _icon = [[UIImageView alloc]
        initWithImage:[[VIExtensionIcons shared] iconOf:facts size:kHeadIcon]];
    [_head addSubview:_icon];
    _name = Label(Text(facts.name), [UIFont boldSystemFontOfSize:15],
                  palette.text);
    _name.numberOfLines = 1;
    [_head addSubview:_name];
    _closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [_closeButton setImage:VIIconImage(VIIconClose, 18, palette.icon)
                  forState:UIControlStateNormal];
    _closeButton.accessibilityLabel = L(@"Close");
    [_closeButton addTarget:self
                     action:@selector(close)
           forControlEvents:UIControlEventTouchUpInside];
    [_head addSubview:_closeButton];
    _facts = facts;
    _page = std::make_unique<PopupPage>(self, std::move(contents));
    [_place addSubview:[self pageView]];
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    [center addObserver:self
               selector:@selector(keyboardChanges:)
                   name:UIKeyboardWillShowNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(keyboardGoes:)
                   name:UIKeyboardWillHideNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(changed)
                   name:kChanged
                 object:nil];
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// (Its icon has come.)
- (void)changed {
  _icon.image = [[VIExtensionIcons shared] iconOf:_facts size:kHeadIcon];
}

- (UIView*)pageView {
  return _page->contents()->GetNativeView().Get();
}

- (BOOL)isSheet {
  return self.bounds.size.width < 600;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  if (_closing) {
    return;
  }
  const CGSize size = self.bounds.size;
  const CGFloat top = VIStatusBarInset(Browser().view);
  const CGFloat bottom = size.height - _keyboard;
  CGRect box;
  CGPoint at = CGPointMake(NAN, NAN);
  // (Until the page has said what it needs: as much as most of them do.)
  CGFloat height = _wanted.height > 0 ? _wanted.height : 240;
  CGFloat width = _wanted.width >= kFixedFrom ? _wanted.width : 0;
  if ([self isSheet]) {
    // (The card's lower corners are under the screen's edge. At least a strip of
    // what is behind it stays in sight, for the tap that closes it.)
    constexpr CGFloat kBelow = 8;
    const CGFloat room = bottom - top - kHead - (_keyboard > 0 ? 0 : 44);
    height = MAX(80, MIN(height, room));
    width = MIN(width > 0 ? width : size.width, size.width);
    box = CGRectMake(0, bottom - height - kHead, size.width,
                     height + kHead + kBelow);
  } else {
    const CGRect anchor = [Browser() menuButtonFrame];
    const BOOL up = CGRectGetMidY(anchor) > size.height / 2;
    const CGFloat point =
        up ? CGRectGetMinY(anchor) + 6 : CGRectGetMaxY(anchor) - 6;
    constexpr CGFloat kArrow = 10;
    constexpr CGFloat kMargin = 6;
    const CGFloat room = (up ? point - top : bottom - point) - kArrow - kHead -
                         2 * kMargin;
    height = MAX(80, MIN(MIN(height, kMostHigh), room));
    width = MIN(width > 0 ? width : 360,
                MIN(kMostWide, size.width - 2 * kMargin));
    const CGFloat right = MIN(CGRectGetMaxX(anchor), size.width) - kMargin;
    const CGFloat left = MAX(kMargin, right - width);
    const CGFloat whole = height + kHead;
    box = CGRectMake(floor(left),
                     floor(up ? point - kArrow - whole : point + kArrow),
                     width, whole);
    at = CGPointMake(CGRectGetMidX(anchor), point);
  }
  [_card placeBox:box arrowAt:at];
  const CGFloat all = box.size.width;
  _head.frame = CGRectMake(0, 0, all, kHead);
  _line.frame = CGRectMake(0, kHead - VIHairline(), all, VIHairline());
  _icon.frame = CGRectMake(14, 10, 20, 20);
  _closeButton.frame = CGRectMake(all - 44, 0, 44, kHead);
  _name.frame = CGRectMake(44, 0, all - 44 - 48, kHead);
  _place.frame = CGRectMake(floor((all - width) / 2), kHead, width, height);
  const CGRect page = CGRectMake(0, 0, width, height);
  if (!CGRectEqualToRect([self pageView].frame, page)) {
    [self pageView].frame = page;
  }
}

- (void)pageIsOf:(UIColor*)color {
  _place.backgroundColor = color;
  _card.inside.backgroundColor = color;
}

- (void)pageWants:(CGSize)size {
  // (The empty page that is there before the popup's own is a few points high.)
  if (CGSizeEqualToSize(size, _wanted) || _closing || size.height < 24) {
    return;
  }
  const BOOL first = _wanted.height <= 0;
  _wanted = size;
  LOG(WARNING) << "vi: the extension's page wants " << size.width << "x"
               << size.height;
  [self setNeedsLayout];
  if (first) {
    [UIView animateWithDuration:0.15
                     animations:^{
                       [self layoutIfNeeded];
                     }];
  }
}

- (void)keyboardChanges:(NSNotification*)notification {
  CGRect frame = [[notification.userInfo
      objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
  frame = [self convertRect:frame fromView:nil];
  [self keyboardTakes:MAX(0, self.bounds.size.height - CGRectGetMinY(frame))
                   as:notification];
}

- (void)keyboardGoes:(NSNotification*)notification {
  [self keyboardTakes:0 as:notification];
}

- (void)keyboardTakes:(CGFloat)height as:(NSNotification*)notification {
  _keyboard = height;
  [self setNeedsLayout];
  [UIView animateWithDuration:[[notification.userInfo
                                  objectForKey:
                                      UIKeyboardAnimationDurationUserInfoKey]
                                  doubleValue]
                   animations:^{
                     [self layoutIfNeeded];
                   }];
}

- (void)show {
  [g_popup removeAtOnce];
  g_popup = self;
  UIView* view = Browser().view;
  self.frame = view.bounds;
  [view addSubview:self];
  [self layoutIfNeeded];
  _page->contents()->WasShown();
  _page->contents()->Focus();
  if ([self isSheet]) {
    const CGPoint center = _card.center;
    _card.center =
        CGPointMake(center.x, center.y + _card.bounds.size.height);
    [UIView animateWithDuration:0.22
                     animations:^{
                       self->_card.center = center;
                       self.backgroundColor = [UIColor colorWithWhite:0
                                                                alpha:0.25];
                     }];
  } else {
    _card.alpha = 0;
    [UIView animateWithDuration:0.15
                     animations:^{
                       self->_card.alpha = 1;
                     }];
  }
}

- (void)touchesEnded:(NSSet*)touches withEvent:(UIEvent*)event {
  if (!CGRectContainsPoint(_card.frame,
                           [[touches anyObject] locationInView:self])) {
    [self close];
  }
}

- (void)close {
  if (_closing) {
    return;
  }
  _closing = YES;
  self.userInteractionEnabled = NO;
  [self endEditing:YES];
  const BOOL sheet = [self isSheet];
  [UIView animateWithDuration:0.15
      animations:^{
        if (sheet) {
          self->_card.center = CGPointMake(
              self->_card.center.x,
              self->_card.center.y + self->_card.bounds.size.height);
          self.backgroundColor = [UIColor clearColor];
        } else {
          self.alpha = 0;
        }
      }
      completion:^(BOOL) {
        [self removeAtOnce];
      }];
}

// (With its page: an extension that is asked whether its popup is open is told
// that it is not.)
- (void)removeAtOnce {
  _closing = YES;
  if (_page) {
    [[self pageView] removeFromSuperview];
    _page.reset();
  }
  [self removeFromSuperview];
}

@end

void VIClosePopup() {
  [g_popup removeAtOnce];
}

void VIPressExtension(NSString* name) {
  ExtensionFacts facts;
  Extensions* engine = Engine();
  if (!FactsOf(Plain(name), &facts) || !facts.enabled) {
    return;
  }
  content::WebContents* page = PageInFront();
  const ExtensionButton button = engine->Button(facts.id, page);
  if (!button.there) {
    // (It works by itself; what there is to say of it.)
    [Browser() showExtension:name];
    return;
  }
  if (!button.enabled) {
    Say([NSString
        stringWithFormat:L(@"“%@” does nothing on this page"), Text(facts.name)]);
    return;
  }
  if (std::unique_ptr<content::WebContents> contents =
          engine->Press(facts.id, page)) {
    [[[VIExtensionPopup alloc] initWithFacts:facts
                                    contents:std::move(contents)] show];
  }
}

// --- What the engine asks for -----------------------------------------------

@interface VIExtensionNotices : NSObject
+ (VIExtensionNotices*)shared;
- (void)show:(NSString*)title
        text:(NSString*)text
          as:(const std::string&)notice
          of:(const std::string&)name;
@end

@implementation VIExtensionNotices {
  NSMutableDictionary* _bars;
}

+ (VIExtensionNotices*)shared {
  static VIExtensionNotices* notices = [[VIExtensionNotices alloc] init];
  return notices;
}

- (void)show:(NSString*)title
        text:(NSString*)text
          as:(const std::string&)notice
          of:(const std::string&)name {
  NSString* key = Text(name + " " + notice);
  if (!_bars) {
    _bars = [NSMutableDictionary dictionary];
  }
  VIInfoBar* bar = [_bars objectForKey:key];
  if (!title.length && !text.length) {
    [Browser() hideInfoBar:bar];
    [_bars removeObjectForKey:key];
    return;
  }
  if (!bar) {
    bar = [[VIInfoBar alloc] initWithIcon:VIIconExtension];
    bar.wraps = YES;
    [_bars setObject:bar forKey:key];
    NSMutableDictionary* bars = _bars;
    const std::string whose = name;
    const std::string which = notice;
    __weak VIInfoBar* shown = bar;
    bar.closed = ^{
      [bars removeObjectForKey:key];
      Engine()->NoticeClosed(whose, which);
    };
    bar.touched = ^{
      [Browser() hideInfoBar:shown];
      [bars removeObjectForKey:key];
      Engine()->NoticeTapped(whose, which);
    };
  }
  bar.text = title.length ? title : text;
  bar.detail = title.length ? text : nil;
  [Browser() showInfoBar:bar];
  __weak VIInfoBar* weakBar = bar;
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW,
                    static_cast<int64_t>(kNoticeShown * NSEC_PER_SEC)),
      dispatch_get_main_queue(), ^{
        if (weakBar && [self->_bars objectForKey:key] == weakBar) {
          [Browser() hideInfoBar:weakBar];
          [self->_bars removeObjectForKey:key];
        }
      });
}

@end

namespace {

class Interface : public venetium::ExtensionsInterface {
 public:
  void ExtensionsChanged() override {
    [[VIExtensionIcons shared] fetchPinned];
    [[VIExtensionIcons shared] tellSoon];
  }

  void AskAboutExtension(const ExtensionQuestion& question,
                         base::OnceCallback<void(bool)> answer) override {
    VIClosePopup();
    [[[VIExtensionQuestion alloc] initWithQuestion:question
                                            answer:std::move(answer)] show];
  }

  std::vector<content::WebContents*> Tabs() override {
    std::vector<content::WebContents*> tabs;
    for (VITab* tab in Browser().tabs) {
      if (tab.shell) {
        tabs.push_back(tab.shell->web_contents());
      }
    }
    return tabs;
  }

  content::WebContents* SelectedTab() override { return PageInFront(); }

  content::WebContents* OpenTab(const GURL& url,
                                bool select,
                                int index) override {
    if (select) {
      // (A popup that opens a tab is done; not from within its own call.)
      dispatch_async(dispatch_get_main_queue(), ^{
        [g_popup close];
      });
    }
    NSArray* all = Browser().tabs;
    NSInteger at = index < 0 ? static_cast<NSInteger>(all.count)
                             : PlaceOf(index);
    VITab* tab = [Browser() openTab:url select:select at:at];
    return tab.shell ? tab.shell->web_contents() : nullptr;
  }

  void SelectTab(content::WebContents* contents) override {
    if (VITab* tab = [Browser() tabOfContents:contents]) {
      [Browser() selectTab:tab];
    }
  }

  void CloseTab(content::WebContents* contents) override {
    if (VITab* tab = [Browser() tabOfContents:contents]) {
      [Browser() closeTab:tab];
    }
  }

  bool MoveTab(content::WebContents* contents, int index) override {
    VITab* tab = [Browser() tabOfContents:contents];
    if (!tab) {
      return false;
    }
    const std::vector<content::WebContents*> before = Tabs();
    const int from = static_cast<int>(std::ranges::find(before, contents) -
                                      before.begin());
    const int to =
        index < 0 ? static_cast<int>(before.size()) - 1
                  : std::min(index, static_cast<int>(before.size()) - 1);
    if (from == to) {
      return true;
    }
    VITab* there = [Browser() tabOfContents:before[to]];
    [Browser() moveTab:tab to:[Browser().tabs indexOfObject:there]];
    Engine()->TabMoved(contents, from, to);
    return true;
  }

  std::string TitleOfTab(content::WebContents* contents) override {
    return Plain([[Browser() tabOfContents:contents] displayTitle]);
  }

  void ShowExtensionPopup(const std::string& name) override {
    NSString* text = Text(name);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!Browser().presentedViewController) {
        VIPressExtension(text);
      }
    });
  }

  void ShowExtensionNotice(const std::string& name,
                           const std::string& notice,
                           const std::string& title,
                           const std::string& text) override {
    [[VIExtensionNotices shared] show:Text(title)
                                 text:Text(text)
                                   as:notice
                                   of:name];
  }

 private:
  // A place among the tabs that have a page, as one among all of them (one whose
  // page was closed for memory's sake is there too).
  static NSInteger PlaceOf(int index) {
    NSInteger place = 0;
    for (VITab* tab in Browser().tabs) {
      if (tab.shell && index-- == 0) {
        return place;
      }
      ++place;
    }
    return place;
  }
};

}  // namespace

BOOL VIHasExtensions() {
  return Engine() != nullptr;
}

void VIStartExtensions() {
  static base::NoDestructor<Interface> interface;
  if (Extensions* engine = Engine()) {
    engine->SetInterface(interface.get());
    [[VIExtensionIcons shared] fetchPinned];
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidEnterBackgroundNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification*) {
                  Engine()->Save();
                }];
  }
}

void VITellExtensionsOfTab(VIExtensionsTabEvent event,
                           content::WebContents* contents) {
  Extensions* engine = Engine();
  if (!engine || !contents) {
    return;
  }
  // (The one last told of: a tab in front is shown anew for many reasons.)
  static content::WebContents* selected = nullptr;
  switch (event) {
    case VIExtensionsTabOpened:
      engine->TabOpened(contents);
      break;
    case VIExtensionsTabSelected:
      if (selected != contents) {
        selected = contents;
        engine->TabSelected(contents);
      }
      break;
    case VIExtensionsTabClosing:
      if (selected == contents) {
        selected = nullptr;
      }
      engine->TabClosing(contents);
      break;
  }
}

// --- The store's bar --------------------------------------------------------

@interface VIStoreBar : NSObject
+ (VIStoreBar*)shared;
- (void)showFor:(VITab*)tab;
@end

@implementation VIStoreBar {
  VIInfoBar* _bar;
  // The extension it is about, the address it was shown for, and the one whose bar
  // the user closed.
  NSString* _name;
  NSString* _address;
  NSString* _refused;
  // One that is being installed: its bar stays wherever the user goes.
  NSString* _installing;
}

+ (VIStoreBar*)shared {
  static VIStoreBar* bar = [[VIStoreBar alloc] init];
  return bar;
}

- (instancetype)init {
  if ((self = [super init])) {
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(changed)
                                                 name:kChanged
                                               object:nil];
  }
  return self;
}

// "Dark Reader - Chrome Web Store": without the store's name.
- (NSString*)titleOf:(VITab*)tab {
  NSString* title = tab.title ?: @"";
  for (NSString* mark in @[ @" - ", @" – ", @" — " ]) {
    const NSRange at = [title rangeOfString:mark options:NSBackwardsSearch];
    if (at.location != NSNotFound && at.location > 0) {
      return [title substringToIndex:at.location];
    }
  }
  // (Not there yet: an address is no name.)
  return [title rangeOfString:@"/"].location == NSNotFound ? title : @"";
}

- (void)showFor:(VITab*)tab {
  Extensions* engine = Engine();
  if (!engine || _installing) {
    return;
  }
  NSString* address = tab.ntp || !tab.shell ? @"" : tab.url ?: @"";
  NSString* name = _name;
  if (![address isEqualToString:_address ?: @""]) {
    _address = [address copy];
    name = address.length ? Text(engine->IdOfStorePage(GURL(Plain(address))))
                          : @"";
    if (!name.length || ![name isEqualToString:_refused ?: @""]) {
      _refused = nil;
    }
  }
  if (!name.length || _refused) {
    _name = name;
    [self hide];
    return;
  }
  NSString* title = [self titleOf:tab];
  if (!title.length) {
    return;
  }
  const BOOL another = ![name isEqualToString:_name ?: @""];
  _name = name;
  if (another || !_bar) {
    [self hide];
    _bar = [[VIInfoBar alloc] initWithIcon:VIIconExtension];
    _bar.wraps = YES;
    __weak VIStoreBar* weakSelf = self;
    _bar.tapped = ^(NSUInteger) {
      [weakSelf tapped];
    };
    _bar.closed = ^{
      [weakSelf closed];
    };
    [self say:title];
    [Browser() showInfoBar:_bar];
  } else if (!_bar.detail.length) {
    [self say:title];
  }
}

- (void)say:(NSString*)title {
  const BOOL there = Engine()->IsInstalled(Plain(_name));
  NSString* text = [NSString
      stringWithFormat:there ? L(@"“%@” is installed") : L(@"Install “%@”?"),
                       title];
  if (![_bar.text isEqualToString:text]) {
    _bar.text = text;
    _bar.buttons = @[ there ? L(@"Show") : L(@"Install") ];
    [Browser() layoutInfoBar];
  }
}

// (The list has changed: installed, or taken away, meanwhile.)
- (void)changed {
  if (_bar && !_installing) {
    [self say:[self titleOf:Browser().selectedTab]];
  }
}

- (void)hide {
  if (_bar) {
    [Browser() hideInfoBar:_bar];
    _bar = nil;
  }
}

- (void)closed {
  _bar = nil;
  _refused = _name;
  _installing = nil;
}

- (void)tapped {
  Extensions* engine = Engine();
  if (_installing || !_name.length) {
    return;
  }
  const std::string name = Plain(_name);
  if (engine->IsInstalled(name)) {
    [Browser() showExtension:_name];
    return;
  }
  _installing = _name;
  VIInfoBar* bar = _bar;
  bar.detail = L(@"Downloading…");
  bar.buttons = @[];
  bar.progress = 0;
  [Browser() layoutInfoBar];
  __weak VIInfoBar* weakBar = bar;
  __weak VIStoreBar* weakSelf = self;
  engine->InstallFromStore(
      name, base::BindRepeating(^(double part) {
        weakBar.progress = part;
      }),
      base::BindOnce(^(const std::string& installed, const std::string& error) {
        [weakSelf installed:installed error:error];
      }));
}

- (void)installed:(const std::string&)name error:(const std::string&)error {
  _installing = nil;
  VIInfoBar* bar = _bar;
  bar.progress = NAN;
  ExtensionFacts facts;
  if (error.empty() && FactsOf(name, &facts)) {
    Say([NSString
        stringWithFormat:L(@"“%@” was installed. It is in the menu, under "
                           @"Extensions."),
                         Text(facts.name)]);
  }
  // (The refusal of the question is an error with no words.)
  bar.detail = error.empty() ? nil : Text(error);
  if (bar) {
    bar.text = @"";
    [self say:[self titleOf:Browser().selectedTab]];
  }
  _address = nil;
  [self showFor:Browser().selectedTab];
  [Browser() layoutInfoBar];
}

@end

void VIShowStoreBarFor(VITab* tab) {
  if (VIHasExtensions()) {
    [[VIStoreBar shared] showFor:tab];
  }
}

// --- The menu of a long press -----------------------------------------------

namespace {

NSString* TitleOf(const ExtensionMenuItem& item) {
  NSMutableString* title = [NSMutableString string];
  for (int i = 1; i < item.depth; ++i) {
    [title appendString:@"   "];
  }
  if (item.checkable && item.checked) {
    [title appendString:@"✓ "];
  }
  [title appendString:Text(item.title)];
  return title;
}

}  // namespace

void VIAddExtensionsCommands(content::WebContents* contents,
                             const content::ContextMenuParams& params,
                             UIView* view,
                             void (^add)(NSString* command,
                                         void (^action)(void))) {
  Extensions* engine = Engine();
  if (!engine || ![Browser() tabOfContents:contents]) {
    return;
  }
  ExtensionMenuPlace place;
  place.page = params.page_url;
  place.frame = params.frame_url;
  place.link = params.link_url;
  if (params.media_type == blink::mojom::ContextMenuDataMediaType::kImage) {
    place.image = params.src_url;
  }
  place.selection = base::UTF16ToUTF8(params.selection_text);
  place.editable = params.is_editable;
  // By extension, in the order they come.
  std::vector<std::vector<ExtensionMenuItem>> groups;
  for (const ExtensionMenuItem& item : engine->MenuFor(contents, place)) {
    if (!item.enabled) {
      continue;
    }
    if (groups.empty() ||
        groups.back().front().extension_id != item.extension_id) {
      groups.emplace_back();
    }
    groups.back().push_back(item);
  }
  const base::WeakPtr<content::WebContents> page = contents->GetWeakPtr();
  void (^choose)(const ExtensionMenuItem&) =
      ^(const ExtensionMenuItem& item) {
        if (page) {
          Engine()->MenuItemChosen(page.get(), place, item);
        }
      };
  const CGPoint point = CGPointMake(params.x, params.y);
  for (const std::vector<ExtensionMenuItem>& group : groups) {
    if (group.size() <= 2) {
      for (const ExtensionMenuItem& item : group) {
        const ExtensionMenuItem kept = item;
        add(TitleOf(item), ^{
          choose(kept);
        });
      }
      continue;
    }
    // (Too many for the page's own menu: one row, and a menu of their own.)
    const std::vector<ExtensionMenuItem> kept = group;
    NSString* name = Text(group.front().extension_name);
    __weak UIView* weakView = view;
    add([name stringByAppendingString:@" ›"], ^{
      NSMutableArray* titles = [NSMutableArray array];
      for (const ExtensionMenuItem& item : kept) {
        [titles addObject:TitleOf(item)];
      }
      [Browser() showContextMenuAt:point
                            ofView:weakView
                             title:name
                          commands:titles
                            chosen:^(NSUInteger index) {
                              if (index < kept.size()) {
                                choose(kept[index]);
                              }
                            }];
    });
  }
}

// --- One extension ----------------------------------------------------------

namespace {

UITableViewCell* NewCell(UITableViewCellStyle style) {
  UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:style
                                                 reuseIdentifier:nil];
  cell.textLabel.font = [UIFont systemFontOfSize:16];
  VIPaintCell(cell);
  if ([VIPalette current].dark) {
    UIView* selection = [[UIView alloc] init];
    selection.backgroundColor = [VIPalette current].highlight;
    cell.selectedBackgroundView = selection;
  }
  return cell;
}

UIControl<VIOnOff>* Switch(BOOL on, id target, SEL action) {
  UIControl<VIOnOff>* toggle = VINewSwitch();
  toggle.on = on;
  [toggle addTarget:target
                action:action
      forControlEvents:UIControlEventValueChanged];
  return toggle;
}

// A cell of words, as high as they are.
UIFont* WordsFont() {
  return [UIFont systemFontOfSize:15];
}

CGFloat WordsHeight(NSString* text, CGFloat width) {
  return ceil([text sizeWithFont:WordsFont()
                     constrainedToSize:CGSizeMake(width, 4000)
                         lineBreakMode:NSLineBreakByWordWrapping]
                  .height) +
         24;
}

}  // namespace

// Its name, icon and version over its rows.
@interface VIExtensionHead : UITableViewCell
@end

@implementation VIExtensionHead

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.contentView.bounds.size;
  self.imageView.frame =
      CGRectMake(14, floor((size.height - 44) / 2), 44, 44);
  const CGFloat left = 72;
  const CGFloat width = size.width - left - 12;
  self.textLabel.frame = CGRectMake(left, 10, width, size.height - 10 - 30);
  self.detailTextLabel.frame =
      CGRectMake(left, size.height - 28, width, 16);
}

@end

@interface VIExtensionDetail : UITableViewController
- (instancetype)initWithName:(NSString*)name own:(BOOL)own;
@end

@implementation VIExtensionDetail {
  NSString* _name;
  ExtensionFacts _facts;
  // Each section: its title, and its rows by name.
  std::vector<std::vector<NSString*>> _sections;
}

- (instancetype)initWithName:(NSString*)name own:(BOOL)own {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _name = [name copy];
    self.title = L(@"Extension");
    if (own) {
      self.navigationItem.leftBarButtonItem = VIDoneItem(self, @selector(done));
    }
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
                                               name:kChanged
                                             object:nil];
  [self reload];
}

- (void)done {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)reload {
  _sections.clear();
  _sections.push_back({@"head"});
  if (_facts.enabled || _facts.problem.empty()) {
    _sections[0].push_back(@"on");
  } else {
    _sections[0].push_back(@"problem");
    _sections[0].push_back(@"on");
  }
  if (_facts.enabled) {
    std::vector<NSString*> rows = {@"pin"};
    const ExtensionButton button = Engine()->Button(_facts.id, PageInFront());
    if (button.there && button.enabled) {
      rows.push_back(@"open");
    }
    if (_facts.options.is_valid()) {
      rows.push_back(@"options");
    }
    _sections.push_back(rows);
  }
  if (!_facts.description.empty()) {
    _sections.push_back({@"description"});
  }
  _sections.push_back({@"permissions"});
  std::vector<NSString*> last;
  if (_facts.store_page.is_valid()) {
    last.push_back(@"store");
  }
  if (_facts.source == ExtensionSource::kDirectory &&
      Engine()->DeveloperMode()) {
    last.push_back(@"reload");
  }
  last.push_back(@"remove");
  _sections.push_back(last);
  [self.tableView reloadData];
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self changed];
}

- (void)changed {
  if (FactsOf(Plain(_name), &_facts)) {
    [self reload];
    return;
  }
  // (It is gone.)
  if (self.navigationController.viewControllers.count > 1) {
    [self.navigationController popViewControllerAnimated:YES];
  } else {
    [self done];
  }
}

- (NSString*)rowAt:(NSIndexPath*)path {
  return _sections[path.section][path.row];
}

- (NSString*)permissionsText {
  if (_facts.permissions.empty()) {
    return L(@"It asks for no special permissions.");
  }
  NSMutableArray* lines = [NSMutableArray array];
  for (const std::string& line : _facts.permissions) {
    [lines addObject:[@"•  " stringByAppendingString:Text(line)]];
  }
  return [lines componentsJoinedByString:@"\n"];
}

- (NSString*)wordsOf:(NSString*)row {
  return [row isEqualToString:@"description"]   ? Text(_facts.description)
         : [row isEqualToString:@"permissions"] ? [self permissionsText]
         : [row isEqualToString:@"problem"]     ? Text(_facts.problem)
                                                : nil;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return _sections.size();
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return _sections[section].size();
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  return [_sections[section][0] isEqualToString:@"permissions"]
             ? L(@"Permissions")
             : nil;
}

- (CGFloat)tableView:(UITableView*)table
    heightForRowAtIndexPath:(NSIndexPath*)path {
  NSString* row = [self rowAt:path];
  if ([row isEqualToString:@"head"]) {
    return 72;
  }
  if (NSString* words = [self wordsOf:row]) {
    // (A grouped table of iOS 6's kind is narrower by its margins.)
    return WordsHeight(words, table.bounds.size.width -
                                  (VISystemIsFlat() ? 32 : VIIsPad() ? 110 : 44));
  }
  return 44;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  VIPalette* palette = [VIPalette current];
  NSString* row = [self rowAt:path];
  if ([row isEqualToString:@"head"]) {
    UITableViewCell* cell =
        [[VIExtensionHead alloc] initWithStyle:UITableViewCellStyleSubtitle
                               reuseIdentifier:nil];
    VIPaintCell(cell);
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.imageView.image =
        [[VIExtensionIcons shared] iconOf:_facts size:44];
    cell.textLabel.text = Text(_facts.name);
    cell.textLabel.font = [UIFont boldSystemFontOfSize:17];
    cell.textLabel.numberOfLines = 2;
    cell.textLabel.adjustsFontSizeToFitWidth = YES;
    cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
    NSMutableArray* parts = [NSMutableArray
        arrayWithObject:[NSString stringWithFormat:L(@"Version %@"),
                                                   Text(_facts.version)]];
    const uint64_t memory = Engine()->Memory(_facts.id);
    if (_facts.enabled && memory) {
      [parts addObject:VISizeText(memory)];
    }
    cell.detailTextLabel.text = [parts componentsJoinedByString:@" · "];
    return cell;
  }
  UITableViewCell* cell = NewCell(UITableViewCellStyleDefault);
  if (NSString* words = [self wordsOf:row]) {
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = words;
    cell.textLabel.font = WordsFont();
    cell.textLabel.numberOfLines = 0;
    if ([row isEqualToString:@"problem"]) {
      cell.textLabel.textColor = VIRGB(kVIRecordColor);
    }
  } else if ([row isEqualToString:@"on"]) {
    cell.textLabel.text = L(@"On");
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryView = Switch(_facts.enabled, self, @selector(onToggled:));
  } else if ([row isEqualToString:@"pin"]) {
    cell.textLabel.text = L(@"A row of its own in the menu");
    cell.textLabel.adjustsFontSizeToFitWidth = YES;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryView = Switch(
        [[[VIStore sharedStore] pinnedExtensions] containsObject:_name], self,
        @selector(pinToggled:));
  } else {
    cell.textLabel.text = [row isEqualToString:@"open"] ? L(@"Open")
                          : [row isEqualToString:@"options"]
                              ? L(@"Options")
                          : [row isEqualToString:@"store"]
                              ? L(@"Its page in the store")
                          : [row isEqualToString:@"reload"] ? L(@"Reload")
                                                            : L(@"Remove");
    if ([row isEqualToString:@"remove"]) {
      cell.textLabel.textColor = VIRGB(kVIRecordColor);
    } else if ([row isEqualToString:@"reload"]) {
      cell.textLabel.textColor = palette.accent;
    } else {
      cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
  }
  return cell;
}

- (void)onToggled:(UIControl<VIOnOff>*)toggle {
  Engine()->SetEnabled(_facts.id, toggle.on);
}

- (void)pinToggled:(UIControl<VIOnOff>*)toggle {
  [[VIStore sharedStore] setExtension:_name pinned:toggle.on];
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  NSString* row = [self rowAt:path];
  if ([row isEqualToString:@"open"]) {
    NSString* name = _name;
    WithoutLists(^{
      VIPressExtension(name);
    });
  } else if ([row isEqualToString:@"options"] ||
             [row isEqualToString:@"store"]) {
    const GURL url =
        [row isEqualToString:@"options"] ? _facts.options : _facts.store_page;
    WithoutLists(^{
      OpenInTab(url);
    });
  } else if ([row isEqualToString:@"reload"]) {
    Engine()->Reload(_facts.id);
  } else if ([row isEqualToString:@"remove"]) {
    NSString* name = _name;
    VIShowSheet([NSString stringWithFormat:L(@"Remove “%@” and what it keeps?"),
                                           Text(_facts.name)],
                @[ L(@"Remove") ], 0, table,
                [table rectForRowAtIndexPath:path], ^(NSUInteger) {
                  [[VIStore sharedStore] setExtension:name pinned:NO];
                  Engine()->Uninstall(Plain(name));
                });
  }
}

@end

UIViewController* VIExtensionPage(NSString* name, BOOL own) {
  return [[VIExtensionDetail alloc] initWithName:name own:own];
}

// --- The list ---------------------------------------------------------------

// An extension's row: its icon, its name, and how it is.
@interface VIExtensionCell : UITableViewCell
@end

@implementation VIExtensionCell

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.contentView.bounds.size;
  self.imageView.frame = CGRectMake(14, floor((size.height - kListIcon) / 2),
                                    kListIcon, kListIcon);
  const CGFloat left = 14 + kListIcon + 12;
  const CGFloat width = MAX(0, size.width - left - 8);
  self.textLabel.frame =
      CGRectMake(left, floor(size.height / 2) - 20, width, 21);
  self.detailTextLabel.frame =
      CGRectMake(left, floor(size.height / 2) + 2, width, 16);
}

@end

@interface VIExtensionsTable : UITableViewController
- (instancetype)initWithOwn:(BOOL)own;
@end

@implementation VIExtensionsTable {
  BOOL _own;
  std::vector<ExtensionFacts> _all;
  // What is being installed or looked for, in words.
  NSString* _busy;
}

enum {
  kTheirRows,
  kStoreRows,
  kDeveloperRows,
  kSectionCount,
};

- (instancetype)initWithOwn:(BOOL)own {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _own = own;
    self.title = L(@"Extensions");
    if (own) {
      self.navigationItem.leftBarButtonItem = VIDoneItem(self, @selector(done));
    }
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
                                               name:kChanged
                                             object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self changed];
}

- (void)done {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)changed {
  _all = Engine()->List();
  [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return kSectionCount;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  switch (section) {
    case kTheirRows:
      return _all.size();
    case kStoreRows:
      return _all.empty() ? 1 : 2;
    default:
      return Engine()->DeveloperMode() ? 3 : 1;
  }
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  return section == kTheirRows && _all.empty() ? L(@"No extensions yet") : nil;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  switch (section) {
    case kTheirRows:
      return _all.empty()
                 ? L(@"Extensions change pages and add to the browser: they "
                     @"block ads, darken sites, translate.")
                 : L(@"Each one takes memory while it is on.");
    case kStoreRows:
      return L(@"On an extension’s page there, Venetium offers to install "
               @"it.");
    case kDeveloperRows:
      return L(@"Installs extensions from files and folders, which nobody has "
               @"checked. Use it only for those you trust: an extension can "
               @"read what you type and see.");
  }
  return nil;
}

- (CGFloat)tableView:(UITableView*)table
    heightForRowAtIndexPath:(NSIndexPath*)path {
  return path.section == kTheirRows ? 56 : 44;
}

- (NSString*)stateOf:(const ExtensionFacts&)facts {
  if (!facts.enabled) {
    return facts.problem.empty() ? L(@"Off") : Text(facts.problem);
  }
  NSMutableArray* parts = [NSMutableArray array];
  content::WebContents* page = PageInFront();
  if (page && Engine()->Button(facts.id, page).works_here) {
    [parts addObject:L(@"Works on this page")];
  }
  if (const uint64_t memory = Engine()->Memory(facts.id)) {
    [parts addObject:VISizeText(memory)];
  }
  return parts.count ? [parts componentsJoinedByString:@" · "] : L(@"On");
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  VIPalette* palette = [VIPalette current];
  if (path.section == kTheirRows) {
    const ExtensionFacts& facts = _all[path.row];
    UITableViewCell* cell =
        [[VIExtensionCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                               reuseIdentifier:nil];
    VIPaintCell(cell);
    if (palette.dark) {
      UIView* selection = [[UIView alloc] init];
      selection.backgroundColor = palette.highlight;
      cell.selectedBackgroundView = selection;
    }
    cell.imageView.image =
        [[VIExtensionIcons shared] iconOf:facts size:kListIcon];
    cell.imageView.alpha = facts.enabled ? 1 : 0.45;
    cell.textLabel.text = Text(facts.name);
    cell.textLabel.font = [UIFont systemFontOfSize:16];
    cell.detailTextLabel.text = [self stateOf:facts];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
    if (!facts.enabled && !facts.problem.empty()) {
      cell.detailTextLabel.textColor = VIRGB(kVIRecordColor);
    }
    UIControl<VIOnOff>* toggle = Switch(facts.enabled, self, @selector(toggled:));
    toggle.tag = path.row;
    toggle.accessibilityLabel = cell.textLabel.text;
    cell.accessoryView = toggle;
    return cell;
  }
  UITableViewCell* cell = NewCell(UITableViewCellStyleValue1);
  cell.textLabel.textColor = palette.accent;
  if (path.section == kStoreRows) {
    if (path.row == 0) {
      cell.textLabel.text = L(@"Open the Chrome Web Store");
      cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
      cell.textLabel.text = _busy ?: L(@"Check for updates");
    }
    return cell;
  }
  if (path.row == 0) {
    cell.textLabel.text = L(@"Developer mode");
    cell.textLabel.textColor = palette.text;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryView =
        Switch(Engine()->DeveloperMode(), self, @selector(developerToggled:));
  } else {
    cell.textLabel.text = path.row == 1 ? L(@"Install from a file")
                                        : L(@"Install from a folder");
    cell.imageView.image = VIIconImage(
        path.row == 1 ? VIIconFile : VIIconFolder, 22, palette.fieldIcon);
  }
  return cell;
}

- (void)toggled:(UIControl<VIOnOff>*)toggle {
  if (toggle.tag < static_cast<NSInteger>(_all.size())) {
    Engine()->SetEnabled(_all[toggle.tag].id, toggle.on);
  }
}

- (void)developerToggled:(UIControl<VIOnOff>*)toggle {
  Engine()->SetDeveloperMode(toggle.on);
  // (After the switch has moved.)
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4),
                 dispatch_get_main_queue(), ^{
                   [self changed];
                 });
}

- (void)installFrom:(NSString*)path {
  Say(L(@"The extension is being installed…"));
  __weak VIExtensionsTable* weakSelf = self;
  Engine()->InstallFrom(
      base::FilePath(path.fileSystemRepresentation),
      base::BindOnce(^(const std::string& name, const std::string& error) {
        [weakSelf installed:name error:error];
      }));
}

- (void)installed:(const std::string&)name error:(const std::string&)error {
  if (!error.empty()) {
    [self tell:L(@"Couldn’t install the extension") more:Text(error)];
    return;
  }
  [self changed];
  if (!name.empty() && self.navigationController.topViewController == self) {
    [self.navigationController
        pushViewController:VIExtensionPage(Text(name), NO)
                  animated:YES];
  }
}

// (A notice of the browser's is behind the list on a phone.)
- (void)tell:(NSString*)title more:(NSString*)text {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  [[[UIAlertView alloc] initWithTitle:title
                              message:text
                             delegate:nil
                    cancelButtonTitle:L(@"Close")
                    otherButtonTitles:nil] show];
#pragma clang diagnostic pop
}

- (void)update {
  if (_busy) {
    return;
  }
  _busy = L(@"Checking for updates…");
  [self changed];
  __weak VIExtensionsTable* weakSelf = self;
  Engine()->Update(base::BindOnce(^(int updated) {
    [weakSelf updated:updated];
  }));
}

- (void)updated:(int)count {
  _busy = count ? [NSString stringWithFormat:L(@"Updated: %d"), count]
                : L(@"Nothing to update");
  [self changed];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   self->_busy = nil;
                   [self changed];
                 });
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (path.section == kTheirRows) {
    [self.navigationController
        pushViewController:VIExtensionPage(Text(_all[path.row].id), NO)
                  animated:YES];
  } else if (path.section == kStoreRows) {
    if (path.row == 0) {
      WithoutLists(^{
        OpenInTab(GURL(kStore));
      });
    } else {
      [self update];
    }
  } else if (path.row > 0) {
    __weak VIExtensionsTable* weakSelf = self;
    void (^chosen)(NSString*) = ^(NSString* file) {
      [weakSelf installFrom:file];
    };
    if (path.row == 1) {
      VIChooseFile(self.navigationController, L(@"Install from a file"),
                   @[ @"crx", @"zip" ], chosen);
    } else {
      VIChooseFolder(self.navigationController, nil, chosen);
    }
  }
}

@end

UIViewController* VIExtensionsList(BOOL own) {
  return [[VIExtensionsTable alloc] initWithOwn:own];
}

NSString* VIExtensionsCountText() {
  int count = 0;
  for (const ExtensionFacts& facts : Engine()->List()) {
    count += facts.enabled;
  }
  return [NSString stringWithFormat:@"%d", count];
}

// --- A computer's test ------------------------------------------------------

BOOL VIPerformExtensionsCommand(NSString* name) {
  NSString* const page = @"extension:";
  NSString* const popup = @"extension-popup:";
  NSString* const answer = @"extension-answer:";
  NSString* const pin = @"extension-pin:";
  if ([name hasPrefix:page]) {
    [Browser() showExtension:[name substringFromIndex:page.length]];
    return YES;
  }
  if ([name hasPrefix:popup]) {
    VIPressExtension([name substringFromIndex:popup.length]);
    return YES;
  }
  if ([name hasPrefix:pin]) {
    // (On the menu, or off it if it is there.)
    NSString* which = [name substringFromIndex:pin.length];
    [[VIStore sharedStore]
        setExtension:which
              pinned:![[[VIStore sharedStore] pinnedExtensions]
                         containsObject:which]];
    return YES;
  }
  NSString* const install = @"extension-install:";
  if (Engine() && [name hasPrefix:install]) {
    // (A folder, a .zip or a .crx, as from the list: the question is asked.)
    NSString* path = [name substringFromIndex:install.length];
    Engine()->InstallFrom(
        base::FilePath(path.fileSystemRepresentation),
        base::BindOnce([](const std::string& which, const std::string& error) {
          LOG(WARNING) << "vi: extension installed: " << which
                       << (error.empty() ? "" : ", " + error);
        }));
    return YES;
  }
  if (Engine() && [name hasPrefix:@"extension-remove:"]) {
    Engine()->Uninstall(base::SysNSStringToUTF8(
        [name substringFromIndex:[@"extension-remove:" length]]));
    return YES;
  }
  if (Engine() && [name hasPrefix:@"extension-developer:"]) {
    Engine()->SetDeveloperMode([name hasSuffix:@"on"]);
    return YES;
  }
  if ([name isEqualToString:@"extension-menu"] && PageInFront()) {
    // (What a long press in the middle of the page has of theirs.)
    content::WebContents* contents = PageInFront();
    UIView* view = contents->GetNativeView().Get();
    content::ContextMenuParams params;
    params.page_url = contents->GetLastCommittedURL();
    params.x = CGRectGetMidX(view.bounds);
    params.y = CGRectGetMidY(view.bounds);
    NSMutableArray* commands = [NSMutableArray array];
    NSMutableArray* actions = [NSMutableArray array];
    VIAddExtensionsCommands(contents, params, view,
                            ^(NSString* command, void (^action)(void)) {
                              [commands addObject:command];
                              [actions addObject:[action copy]];
                            });
    [Browser() showContextMenuAt:CGPointMake(params.x, params.y)
                          ofView:view
                           title:nil
                        commands:commands
                          chosen:^(NSUInteger index) {
                            void (^action)(void) = [actions objectAtIndex:index];
                            action();
                          }];
    return YES;
  }
  if ([name hasPrefix:answer]) {
    [g_question
        answer:[[name substringFromIndex:answer.length] isEqualToString:@"yes"]];
    return YES;
  }
  return NO;
}
