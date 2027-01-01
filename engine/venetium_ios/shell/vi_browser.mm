// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_browser.h"

#import <QuartzCore/QuartzCore.h>

#include <math.h>

#include <algorithm>
#include <initializer_list>
#include <memory>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/apple/scoped_cftyperef.h"
#include "base/command_line.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/location.h"
#include "base/logging.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/stringprintf.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/current_thread.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "cc/input/browser_controls_offset_tag_modifications.h"
#include "cc/input/browser_controls_state.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browsing_data_remover.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/media_player_id.h"
#include "content/public/browser/media_session.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/reload_type.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/ssl_status.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/common/page_type.h"
#include "content/public/common/stop_find_action.h"
#include "content/shell/browser/shell.h"
#include "venetium_ios/compat/giving_way.h"
#include "venetium_ios/shell/vi_ad_block.h"
#include "venetium_ios/shell/vi_error_page.h"
#include "venetium_ios/shell/vi_identity.h"
#include "venetium_ios/shell/vi_typed_address.h"
#include "net/base/network_anonymization_key.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/base/schemeful_site.h"
#include "net/base/url_util.h"
#include "net/cert/cert_status_flags.h"
#include "services/network/public/mojom/cookie_manager.mojom.h"
#include "services/network/public/mojom/network_context.mojom.h"
#include "skia/ext/skia_utils_ios.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "third_party/blink/public/common/renderer_preferences/renderer_preferences.h"
#include "third_party/blink/public/common/user_agent/user_agent_metadata.h"
#include "third_party/blink/public/mojom/favicon/favicon_url.mojom.h"
#include "third_party/blink/public/mojom/frame/find_in_page.mojom.h"
#include "ui/base/page_transition_types.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"
#include "ui/gfx/geometry/size_conversions.h"
#include "url/gurl.h"
#include "url/scheme_host_port.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_downloads.h"
#import "venetium_ios/shell/vi_extensions_ui.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_info_bar.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_site_icons.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"
#import "venetium_ios/shell/vi_update.h"

namespace {

constexpr CGFloat kProgressHeight = 2.5;
constexpr CGFloat kIconSize = 24;

// How long (s) after a page has loaded its site's icon is asked for, and its
// picture taken: when it is likely done with what it does at first. And how
// long after its first drawing one is taken for the time being: a heavy page
// loads for half a minute, and may be left before.
constexpr NSTimeInterval kIconAfterLoad = 1;
constexpr NSTimeInterval kPictureAfterLoad = 4;
constexpr NSTimeInterval kPictureAfterDrawing = 5;
// Some have only grey boxes to show for themselves by then: so long after a
// picture there is another, if nobody has touched the page (it is at its top).
constexpr NSTimeInterval kPictureOnceMore = 12;
// How many sites have a tile at most (an iPad's new tab page), and how wide one
// is in points, about: on an iPad and on a phone.
constexpr NSUInteger kTiles = 9;
constexpr int kTileWidth = 220;
constexpr int kPhonesTileWidth = 120;

// "Hide the toolbar when scrolling": how long (s) after the app has shown the
// toolbar of itself the page's word for how much of it is to show is not taken
// (it may be from before the page heard of it).
constexpr CFTimeInterval kToolbarHeld = 0.3;

// How long (s) a phone's window waits, as a page with a wide video goes
// fullscreen, for the page to say which way up it wants to be.
constexpr NSTimeInterval kWaitForLock = 0.3;

// Connections made ahead: to so many servers at most, before the next typing;
// and after so long in the background (s). After the longer time those from
// before it are given up.
constexpr NSUInteger kMostConnectedAhead = 3;
constexpr CFTimeInterval kLongAway = 30;
constexpr CFTimeInterval kVeryLongAway = 120;

// Pages kept open at once, the selected tab's among them (the others close
// theirs, oldest first: vi_browser.h): one on a device of 256 MB (an iPad
// 1's), two on one of 512 MB (an iPad 2's, an iPhone 4's), three on one of
// more.
NSUInteger MaxLiveTabs() {
  static const NSUInteger max_live_tabs = [] {
    unsigned long long memory = [NSProcessInfo processInfo].physicalMemory;
    return memory <= 384ull * 1024 * 1024   ? 1u
           : memory <= 768ull * 1024 * 1024 ? 2u
                                            : 3u;
  }();
  return max_live_tabs;
}

// An iPad's width, or a phone's on its side past 600 points: room for every
// button, and for the address to keep its place while one types it. A phone's
// on its side has room for Forward and Reload.
BOOL IsWide(CGFloat width) {
  return width >= 600;
}

BOOL HasRoomForForward(CGFloat width) {
  return width >= 460;
}

CGFloat ButtonWidth(CGFloat width) {
  return IsWide(width) ? 40 : 41;
}

NSString* SpecOf(const GURL& url) {
  return base::SysUTF8ToNSString(url.spec());
}

// A site of a URL, as the ad blocker's choice remembers it.
NSString* SiteOf(const GURL& url) {
  std::string host(url.host());
  if (host.rfind("www.", 0) == 0) {
    host = host.substr(4);
  }
  return base::SysUTF8ToNSString(host);
}

// A site of a URL, as "Desktop site" remembers it: the registrable domain, as
// Chrome does. A choice made on m.youtube.com holds on www.youtube.com, where
// it leads: remembered by hosts, the menu there said "off", and nothing but a
// page of m.youtube.com, which never came again, could turn it off.
NSString* DomainOf(const GURL& url) {
  std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
      url, net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
  return domain.empty() ? SiteOf(url) : base::SysUTF8ToNSString(domain);
}

// YouTube writes "app=desktop" into the address it sends a desktop's agent to,
// and gives its desktop page to whoever comes with that address, a phone too:
// the address without it, for a phone's page.
GURL PhonesAddress(const GURL& url) {
  std::string app;
  if (!url.DomainIs("youtube.com") ||
      !net::GetValueForKeyInQuery(url, "app", &app) || app != "desktop") {
    return url;
  }
  GURL phones = net::AppendOrReplaceQueryParameter(url, "app", std::nullopt);
  return net::AppendOrReplaceQueryParameter(phones, "persist_app",
                                            std::nullopt);
}

// The address to load for one typed or kept (a tab's, a bookmark's).
GURL AddressToLoad(const GURL& url) {
  return [[VIStore sharedStore] desktopForSite:DomainOf(url)]
             ? url
             : PhonesAddress(url);
}

// What one reads in the address bar: no scheme, no "www.", no lone slash.
NSString* DisplayURL(NSString* url) {
  NSString* text = url;
  if ([text isEqualToString:@"about:blank"]) {
    return @"";
  }
  for (NSString* scheme in @[ @"https://", @"http://" ]) {
    if ([text hasPrefix:scheme]) {
      text = [text substringFromIndex:scheme.length];
      break;
    }
  }
  if ([text hasPrefix:@"www."]) {
    text = [text substringFromIndex:4];
  }
  NSRange slash = [text rangeOfString:@"/"];
  if (slash.location != NSNotFound && slash.location == text.length - 1) {
    text = [text substringToIndex:text.length - 1];
  }
  // (A Russian Wikipedia's path in its letters, not %D0%97...)
  return [text stringByReplacingPercentEscapesUsingEncoding:
                   NSUTF8StringEncoding]
             ?: text;
}

// The address bar's text without what is before and after it.
NSString* Trimmed(NSString* text) {
  return [text
      stringByTrimmingCharactersInSet:[NSCharacterSet
                                          whitespaceAndNewlineCharacterSet]];
}

// Whether |text| of the address bar is an address, much as Chrome tells it from
// words to search for. One with a scheme is; else it is one word whose server
// has an ending that there is ("node.js" has none), or is four numbers, or one
// of the network at home. (Two words never are, nor is a mail address.)
BOOL LooksLikeAddress(NSString* text) {
  text = Trimmed(text);
  if (!text.length) {
    return NO;
  }
  const BOOL words =
      [text rangeOfCharacterFromSet:[NSCharacterSet
                                        whitespaceAndNewlineCharacterSet]]
          .location != NSNotFound;
  const std::string spec = base::SysNSStringToUTF8(text);
  const GURL url(spec);
  if ([text rangeOfString:@"://"].location != NSNotFound) {
    return url.is_valid() && (url.SchemeIsHTTPOrHTTPS() || url.SchemeIsFile());
  }
  if (words) {
    return NO;
  }
  if (url.is_valid() && (url.SchemeIs("about") || url.SchemeIs("data"))) {
    return YES;
  }
  const std::string server = spec.substr(0, spec.find_first_of("/?#"));
  const GURL http("http://" + spec);
  if (!http.is_valid() || !http.has_host() ||
      server.find('@') != std::string::npos) {
    return NO;
  }
  if (http.HostIsIPAddress()) {
    // ("1.5" and "2026" can be written for one too.)
    return server[0] == '[' ||
           std::count(server.begin(), server.end(), '.') == 3;
  }
  if (http.has_port()) {
    return YES;
  }
  const std::string_view host = http.host();
  if (host.find('.') == std::string_view::npos) {
    return host == "localhost" || spec.back() == '/';
  }
  for (std::string_view ending :
       {".local", ".lan", ".home", ".internal", ".localhost", ".test"}) {
    if (base::EndsWith(host, ending)) {
      return YES;
    }
  }
  return net::registry_controlled_domains::HostHasRegistryControlledDomain(
      host, net::registry_controlled_domains::EXCLUDE_UNKNOWN_REGISTRIES,
      net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
}

// The address of |text|, else a search of the chosen engine for it.
GURL URLForText(NSString* text) {
  text = Trimmed(text);
  if (LooksLikeAddress(text)) {
    GURL url(base::SysNSStringToUTF8(text));
    if (url.is_valid() && url.has_scheme() &&
        [text rangeOfString:@"://"].location != NSNotFound) {
      return url;
    }
    if (url.is_valid() && (url.SchemeIs("about") || url.SchemeIs("data"))) {
      return url;
    }
    GURL http(base::SysNSStringToUTF8([@"http://" stringByAppendingString:text]));
    if (http.is_valid()) {
      return venetium::HttpsFirst(http);
    }
  }
  return GURL(base::SysNSStringToUTF8(
      [[VIStore sharedStore] searchURLForQuery:text]));
}

// |text| with |part| of it (none: NSNotFound) in |partFont| and |partColor|, on
// a label. iOS 5's labels have one look for all of their text. (The attributes
// by the values of their names: the names are iOS 6's.)
void SetMarkedText(UILabel* label,
                   NSString* text,
                   NSRange part,
                   UIFont* partFont,
                   UIColor* partColor) {
  label.text = text;
  if (part.location == NSNotFound || NSMaxRange(part) > text.length ||
      ![label respondsToSelector:@selector(setAttributedText:)]) {
    return;
  }
  NSMutableAttributedString* marked = [[NSMutableAttributedString alloc]
      initWithString:text
          attributes:@{@"NSFont" : label.font, @"NSColor" : label.textColor}];
  [marked setAttributes:@{@"NSFont" : partFont, @"NSColor" : partColor}
                  range:part];
  label.attributedText = marked;
}

// The words of an empty field in the theme's colour: UIKit's own is made for a
// white one, and on iOS 7 it cannot be read on a dark one.
void SetPlaceholder(UITextField* field, NSString* text) {
  if (text && [field respondsToSelector:@selector(setAttributedPlaceholder:)]) {
    field.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:text
            attributes:@{@"NSColor" : [VIPalette current].placeholder}];
  } else {
    field.placeholder = text;
  }
}

UIView* PageView(content::Shell* shell) {
  return shell->web_contents()->GetNativeView().Get();
}

}  // namespace

// What the tabs' observers tell the browser.
@interface VIBrowserController (Tabs)
- (void)tabChanged:(VITab*)tab;
- (void)tabStartedNavigation:(VITab*)tab;
- (void)tabShowsNewPage:(VITab*)tab;
- (void)tabHasLoaded:(VITab*)tab;
- (void)tabIsDrawn:(VITab*)tab;
@end

namespace {

// How well an icon a page names would do for its site's (VISiteIcons), the more
// the better. One made for a home screen first (it is large and has a ground of
// its own), else the one nearest to what is wanted.
int WorthOf(const blink::mojom::FaviconURL& icon) {
  constexpr int kWanted = 96;
  const bool touch = icon.icon_type != blink::mojom::FaviconIconType::kFavicon;
  int size = 0;
  for (const gfx::Size& named : icon.icon_sizes) {
    if (!size || std::abs(named.width() - kWanted) < std::abs(size - kWanted)) {
      size = named.width();
    }
  }
  if (!size) {
    // (A drawing has any size; nothing said of a home screen's: a large one.)
    size = base::EndsWith(icon.icon_url.path(), ".svg") ? kWanted
           : touch                                      ? 120
           : icon.is_default_icon                       ? 16
                                                        : 32;
  }
  const int worth =
      size >= 48 ? 400 - std::min(300, std::abs(size - kWanted)) : size;
  return touch ? worth + 100 : worth;
}

// A tab's page: its progress, navigations (into the history), title and
// security; and which pages ask for a site's desktop pages.
// (It also writes the log's times. "The video starts 5 s after the tap" is what
// a user can tell, and a log sent with it shall say what the seconds went to:
// the server's answer, a page's thread that was busy, or what the page did with
// it. A touch is noted as the browser hears of it, not when the page does.)
class TabObserver : public content::WebContentsObserver {
 public:
  TabObserver(content::WebContents* contents, VITab* tab)
      : content::WebContentsObserver(contents), tab_(tab) {}
  ~TabObserver() override {
    if (leaving_) {
      vi_page_is_left(false);
    }
  }

  void LoadProgressChanged(double progress) override {
    tab_.progress = progress;
    Changed();
  }

  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (!handle->IsInPrimaryMainFrame() || handle->IsSameDocument()) {
      return;
    }
    asked_ = handle->NavigationStart();
    answered_ = base::TimeTicks();
    given_way_ = vi_given_way_ms();
    if (tab_ && [VIBrowserController sharedController].selectedTab == tab_) {
      leaving_ = handle->GetNavigationId();
      vi_page_is_left(true);
    }
    handle->SetIsOverridingUserAgent(
        [[VIStore sharedStore] desktopForSite:DomainOf(handle->GetURL())]);
    if (VITab* tab = tab_) {
      [[VIBrowserController sharedController] tabStartedNavigation:tab];
    }
  }

  void ReadyToCommitNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && !handle->IsSameDocument()) {
      answered_ = base::TimeTicks::Now();
    }
    NotLeaving(handle);
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    NotLeaving(handle);
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted() &&
        !handle->IsSameDocument() && !answered_.is_null()) {
      LOG(WARNING) << "vi: " << handle->GetURL().host() << ": answered after "
                   << (answered_ - asked_).InMilliseconds() << " ms, begun "
                   << SinceMs(answered_) << " ms later" << GivenWay();
      loading_ = asked_;
    }
    if (VITab* tab = tab_; tab && handle->IsInPrimaryMainFrame() &&
                           handle->HasCommitted() &&
                           !handle->IsSameDocument()) {
      icons_.clear();
      ++page_;
      tab.wideVideo = NO;
      [[VIBrowserController sharedController] tabShowsNewPage:tab];
    }
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted() &&
        !handle->IsErrorPage() && handle->GetURL().SchemeIsHTTPOrHTTPS()) {
      [[VIStore sharedStore]
          addVisit:SpecOf(handle->GetURL())
             title:base::SysUTF16ToNSString(web_contents()->GetTitle())];
    }
    Changed();
  }

  void TitleWasSet(content::NavigationEntry* entry) override {
    if (entry &&
        entry == web_contents()->GetController().GetLastCommittedEntry()) {
      [[VIStore sharedStore] setTitle:base::SysUTF16ToNSString(entry->GetTitle())
                               forURL:SpecOf(entry->GetURL())];
    }
    Changed();
  }

  void DidChangeVisibleSecurityState() override { Changed(); }

  void DidUpdateFaviconURL(
      content::RenderFrameHost* frame,
      const std::vector<blink::mojom::FaviconURLPtr>& candidates) override {
    if (!frame->IsInPrimaryMainFrame()) {
      return;
    }
    std::vector<std::pair<int, GURL>> icons;
    for (const auto& icon : candidates) {
      if (icon->icon_url.SchemeIsHTTPOrHTTPS() ||
          icon->icon_url.SchemeIs("data")) {
        icons.emplace_back(WorthOf(*icon), icon->icon_url);
      }
    }
    std::ranges::stable_sort(
        icons, [](const auto& a, const auto& b) { return a.first > b.first; });
    icons_.clear();
    for (const auto& [worth, url] : icons) {
      icons_.push_back(url);
    }
  }

  // The page's icons, the best first.
  const std::vector<GURL>& icons() const { return icons_; }

  // Nobody has touched the page since it was asked for.
  bool untouched() const { return touched_ < asked_; }

  // Another number for each page that is loaded (whatever a page does to its
  // address).
  int page() const { return page_; }

  // An error page's buttons (vi_error_page.h): only an error page of the
  // tab's main frame is listened to, and a certificate's exception is only
  // ever for the address that page failed to load.
  void OnDidAddMessageToConsole(
      content::RenderFrameHost* frame,
      blink::mojom::ConsoleMessageLevel level,
      const std::u16string& message,
      int32_t line,
      const std::u16string& source,
      const std::optional<std::u16string>& stack) override {
    if (!frame->IsErrorDocument() || !frame->IsInPrimaryMainFrame()) {
      return;
    }
    std::string text = base::UTF16ToUTF8(message);
    if (text.rfind(venetium::kErrorPageMessagePrefix, 0) != 0) {
      return;
    }
    std::string what =
        text.substr(strlen(venetium::kErrorPageMessagePrefix));
    GURL url = frame->GetLastCommittedURL();
    if ((what == "cert-proceed" || what == "cert-always") &&
        url.SchemeIs(url::kHttpsScheme)) {
      venetium::AllowCertificateErrorsFor(url, what == "cert-always");
      web_contents()->GetController().Reload(content::ReloadType::NORMAL,
                                             false);
    } else if (what == "back") {
      if (VITab* tab = tab_) {
        dispatch_async(dispatch_get_main_queue(), ^{
          VIBrowserController* browser =
              [VIBrowserController sharedController];
          // (Back to the page before, else to the new tab page.)
          if (browser.selectedTab == tab) {
            if (tab.canGoBack) {
              [browser goBack];
            } else {
              [browser goHome];
            }
          }
        });
      }
    }
  }
  void DidStartLoading() override { Changed(); }
  void DidStopLoading() override {
    if (!loading_.is_null()) {
      LOG(WARNING) << "vi: the page has loaded " << SinceMs(loading_)
                   << " ms after it was asked for" << GivenWay();
      loading_ = base::TimeTicks();
    }
    Changed();
    if (VITab* tab = tab_) {
      [[VIBrowserController sharedController] tabHasLoaded:tab];
    }
  }

  void DidFirstVisuallyNonEmptyPaint() override {
    if (!loading_.is_null()) {
      LOG(WARNING) << "vi: the page is first drawn " << SinceMs(loading_)
                   << " ms after it was asked for" << GivenWay();
    }
    TellOfSharpness();
    if (VITab* tab = tab_) {
      [[VIBrowserController sharedController] tabIsDrawn:tab];
    }
  }

  // Once: in how many pixels a page is drawn, and shown. (On an iPad 4 with iOS 10
  // pages were not sharp, and nothing in the log said why: issue 10.)
  void TellOfSharpness() {
    static bool told = false;
    content::RenderWidgetHostView* view =
        web_contents()->GetRenderWidgetHostView();
    if (told || !view) {
      return;
    }
    told = true;
    UIScreen* screen = [UIScreen mainScreen];
    UIView* outer = view->GetNativeView().Get();
    std::string views;
    for (UIView* one = outer; one && one != outer.window;
         one = one.superview) {
      const CGSize size = one.bounds.size;
      views += base::StringPrintf(
          " %.1fx%.1f at %.2f/%.2f%s", size.width, size.height,
          one.contentScaleFactor, one.layer.contentsScale,
          CGAffineTransformIsIdentity(one.transform) ? "" : " turned");
    }
    const CGRect inWindow = [outer convertRect:outer.bounds toView:nil];
    LOG(WARNING) << "vi: the screen is "
                 << gfx::Rect(screen.bounds).size().ToString() << " at "
                 << screen.scale << ", a page is drawn at "
                 << view->GetDeviceScaleFactor() << " in "
                 << gfx::ScaleToCeiledSize(view->GetViewBounds().size(),
                                           view->GetDeviceScaleFactor())
                        .ToString()
                 << ", from " << inWindow.origin.x << ", " << inWindow.origin.y
                 << " of the window on; its views, outwards:" << views;
  }

  void DidGetUserInteraction(const blink::WebInputEvent& event) override {
    if (event.GetType() == blink::WebInputEvent::Type::kTouchStart) {
      touched_ = base::TimeTicks::Now();
    }
  }

  void DidToggleFullscreenModeForTab(bool entered, bool will_resize) override {
    LOG(WARNING) << "vi: fullscreen " << (entered ? "on" : "off")
                 << SinceTouch();
    turned_ = base::TimeTicks::Now();
  }

  void PrimaryMainFrameWasResized(bool width_changed) override {
    if (!turned_.is_null()) {
      LOG(WARNING) << "vi: the page has taken its new size "
                   << SinceMs(turned_) << " ms later";
      turned_ = base::TimeTicks();
    }
  }

  void MediaStartedPlaying(const MediaPlayerInfo& info,
                           const content::MediaPlayerId& id) override {
    if (info.has_video) {
      LOG(WARNING) << "vi: a video plays" << SinceTouch();
    }
  }

  void MediaResized(const gfx::Size& size,
                    const content::MediaPlayerId& id) override {
    LOG(WARNING) << "vi: a video of " << size.ToString() << SinceTouch();
    tab_.wideVideo = size.width() > size.height();
  }

 private:
  static int64_t SinceMs(base::TimeTicks time) {
    return (base::TimeTicks::Now() - time).InMilliseconds();
  }

  // The next page is there, or is not to come (a download, a failure).
  void NotLeaving(content::NavigationHandle* handle) {
    if (leaving_ == handle->GetNavigationId()) {
      leaving_ = 0;
      vi_page_is_left(false);
    }
  }

  // How much of the time the page's threads let other programs work
  // (compat/giving_way.c).
  std::string GivenWay() const {
    const unsigned ms = vi_given_way_ms() - given_way_;
    return ms ? ", " + base::NumberToString(ms) +
                    " ms of them given to other programs"
              : "";
  }

  std::string SinceTouch() const {
    if (touched_.is_null() ||
        base::TimeTicks::Now() - touched_ > base::Minutes(2)) {
      return "";
    }
    return ", " + base::NumberToString(SinceMs(touched_)) +
           " ms after the last touch";
  }

  void Changed() {
    if (VITab* tab = tab_) {
      [[VIBrowserController sharedController] tabChanged:tab];
    }
  }

  __weak VITab* tab_;
  // The main frame's navigation under way (asked for, answered), the one whose
  // page loads, the last touch, and a change of fullscreen that the page has
  // not taken its size for yet.
  base::TimeTicks asked_;
  base::TimeTicks answered_;
  base::TimeTicks loading_;
  base::TimeTicks touched_;
  base::TimeTicks turned_;
  // vi_given_way_ms() when the navigation began.
  unsigned given_way_ = 0;
  // The navigation that the page in front is being left for, if any.
  int64_t leaving_ = 0;
  std::vector<GURL> icons_;
  int page_ = 0;
};

}  // namespace

@implementation VITab {
  std::unique_ptr<TabObserver> _observer;
}

@synthesize shell = _shell;
@synthesize url = _url;
@synthesize title = _title;
@synthesize thumbnail = _thumbnail;
@synthesize ntp = _ntp;
@synthesize fromNTP = _fromNTP;
@synthesize loading = _loading;
@synthesize canGoBack = _canGoBack;
@synthesize canGoForward = _canGoForward;
@synthesize secure = _secure;
@synthesize badCertificate = _badCertificate;
@synthesize capturing = _capturing;
@synthesize openedByPage = _openedByPage;
@synthesize opener = _opener;
@synthesize progress = _progress;
@synthesize lastShown = _lastShown;

- (instancetype)init {
  if ((self = [super init])) {
    _url = @"";
    _title = @"";
  }
  return self;
}

- (NSString*)displayTitle {
  if (_ntp || !_url.length || [_url isEqualToString:@"about:blank"]) {
    return L(@"New tab");
  }
  return _title.length ? _title : DisplayURL(_url);
}

- (void)observe {
  _observer = _shell ? std::make_unique<TabObserver>(_shell->web_contents(),
                                                     self)
                     : nullptr;
}

- (void)stopObserving {
  _observer.reset();
}

- (std::vector<GURL>)icons {
  return _observer ? _observer->icons() : std::vector<GURL>();
}

- (BOOL)isUntouched {
  return _observer && _observer->untouched();
}

- (int)page {
  return _observer ? _observer->page() : 0;
}

@end

// --- A suggestion -----------------------------------------------------------

// Its icon, what it is and, smaller under that, its address, where Chrome has
// them.
@interface VISuggestionCell : UITableViewCell
@end

@implementation VISuggestionCell

- (void)layoutSubviews {
  [super layoutSubviews];
  constexpr CGFloat kIcon = 16;
  constexpr CGFloat kLeft = 42;
  const CGSize size = self.contentView.bounds.size;
  const CGFloat width = MAX(0, size.width - kLeft - 10);
  const CGFloat middle = floor(size.height / 2);
  self.imageView.frame = CGRectMake(13, middle - kIcon / 2, kIcon, kIcon);
  if (self.detailTextLabel.text.length) {
    self.textLabel.frame = CGRectMake(kLeft, middle - 20, width, 22);
    self.detailTextLabel.frame = CGRectMake(kLeft, middle + 2, width, 16);
  } else {
    self.textLabel.frame = CGRectMake(kLeft, 0, width, size.height);
  }
}

@end

// --- The browser ------------------------------------------------------------

// The status bar over |view|: none before iOS 7, nor on iOS 7 for an app of
// an older SDK (Venetium is linked for iOS 5, and iOS 7 then keeps the bar
// out of its window, black, as iOS 6 did); 20 points for an app iOS 7 runs
// under the bar. Where the bar is, then, not which iOS this is.
CGFloat VIStatusBarInset(UIView* view) {
  UIApplication* application = [UIApplication sharedApplication];
  if (!view.window || application.statusBarHidden) {
    return 0;
  }
  CGRect bar = [view convertRect:application.statusBarFrame fromView:nil];
  CGRect over = CGRectIntersection(bar, view.bounds);
  if (CGRectIsNull(over) || over.size.width <= 0 || over.size.height <= 0) {
    return 0;
  }
  return MIN(over.size.width, over.size.height);
}

@interface VIBrowserController () <UITextFieldDelegate,
                                   UITableViewDataSource,
                                   UITableViewDelegate> {
  UIWindow* _window;
  NSMutableArray* _tabs;
  VITab* _selected;
  // content_shell's window of start (vi_main.cc gives it about:blank), never
  // shown: while it is there, closing a tab never quits.
  content::Shell* _blank;
  // The tab whose window is being made.
  __weak VITab* _adopting;
  // Windows the browser closes (not their pages).
  std::set<content::Shell*> _closing;
  BOOL _restored;
  GURL _pendingURL;
  BOOL _saveScheduled;

  // The toolbar, with the tabs over it where the window is an iPad's.
  UIView* _toolbar;
  UIImageView* _toolbarGround;
  VITabStrip* _tabStrip;
  // The status bar's strip, where the window has it: over a toolbar that slides
  // up beneath it.
  UIView* _statusStrip;
  UIView* _progress;
  UIButton* _back;
  UIButton* _forward;
  UIButton* _reload;
  UIButton* _home;
  UIButton* _menu;
  UIButton* _tabsButton;
  UIButton* _cancel;
  UIView* _field;
  UIImageView* _fieldGround;
  UIImageView* _fieldIcon;
  UIButton* _star;
  UITextField* _address;
  // The address as one reads it, over the field that one types in, and what it
  // was made of.
  UILabel* _addressLabel;
  NSString* _addressShown;
  UIView* _content;
  VINewTabPage* _ntp;
  // (Until it is loaded again.)
  __weak VITab* _closedForMemory;
  // Over the page while one types: a tap there ends it. And the suggestions in
  // their box.
  UIControl* _shade;
  UIView* _suggestionBox;
  UITableView* _suggestions;
  NSArray* _suggestionItems;
  // One has typed since the field was tapped; and the keyboard alone goes, not
  // what is typed.
  BOOL _typed;
  BOOL _keyboardPutAway;
  // The servers connected to since the typing began, or the app came back.
  NSMutableSet* _connectedAhead;
  // When the app went to the background (0: not yet).
  CFAbsoluteTime _leftAt;
  // How many times what sites keep is still being written.
  int _writing;
  UIView* _findBar;
  UITextField* _findText;
  UILabel* _findCount;
  int _findRequest;
  UIImageView* _findGround;
  UIImageView* _findField;
  VITabStack* _stack;
  UIView* _notice;
  UILabel* _noticeText;
  // The last one is in front.
  NSMutableArray* _infoBars;

  BOOL _editing;
  BOOL _finding;
  BOOL _fullscreen;
  // It is so for the user, not (or not only) for the page: see setPageAlone:.
  BOOL _alone;
  UIButton* _leaveAlone;
  // Fullscreen: whether the view was kept out from under the status bar
  // when the bar was hidden (its strip is then the view's to take, and
  // to give back).
  BOOL _statusBarApart;
  // A fullscreen page's lock of the orientation: the orientations
  // allowed (0: none locked) and whose lock it is; whether the interface
  // was turned for it, from which orientation, and how the device is
  // held meanwhile (0: not known).
  NSUInteger _orientationLock;
  content::Shell* _lockShell;
  BOOL _turnedForLock;
  // A fullscreen that was asked for waits for such a lock; and the page keeps
  // its size while the window goes from one to another.
  BOOL _fullscreenWaits;
  BOOL _pageKeepsSize;
  // The toolbar's heights are others than the page was told.
  BOOL _controlsChanged;
  UIInterfaceOrientation _orientationBeforeLock;
  NSInteger _heldOrientation;
  CGFloat _keyboardHeight;

  // "Hide the toolbar when scrolling": how much of the toolbar shows, from 0
  // to 1; how much of it the selected page has last said is to show (NAN:
  // nothing since the app showed it), and until when that is not taken; and
  // whether the user scrolls the page (from its gesture's start to its
  // fling's end).
  CGFloat _toolbarShown;
  CGFloat _toolbarAsked;
  CFAbsoluteTime _toolbarHeldUntil;
  BOOL _pageDragging;
}
@end

@implementation VIBrowserController

@synthesize window = _window;

+ (VIBrowserController*)sharedController {
  static VIBrowserController* controller = [[VIBrowserController alloc] init];
  return controller;
}

- (instancetype)init {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    _tabs = [NSMutableArray array];
    _infoBars = [NSMutableArray array];
    _toolbarShown = 1;
    _toolbarAsked = NAN;
    [self updateControlsHeights];
    _window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    _window.backgroundColor = [UIColor blackColor];
    _window.rootViewController = self;
    [_window makeKeyAndVisible];
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    [center addObserver:self
               selector:@selector(keyboardWillShow:)
                   name:UIKeyboardWillShowNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(keyboardWillHide:)
                   name:UIKeyboardWillHideNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(discardBackgroundTabs)
                   name:UIApplicationDidReceiveMemoryWarningNotification
                 object:nil];
    [self applyAdBlockSettings];
  }
  return self;
}

- (NSArray*)tabs {
  return [_tabs copy];
}

- (VITab*)selectedTab {
  return _selected;
}

// --- Views ------------------------------------------------------------------

- (UIButton*)iconButton:(VIIcon)icon action:(SEL)action name:(NSString*)name {
  UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
  button.tag = icon;
  button.accessibilityLabel = name;
  [button addTarget:self
                action:action
      forControlEvents:UIControlEventTouchUpInside];
  return button;
}

- (void)paintButton:(UIButton*)button {
  VIPalette* palette = [VIPalette current];
  VIIcon icon = static_cast<VIIcon>(button.tag);
  [button
      setImage:VIBarIconImage(icon, kIconSize, palette.icon, palette.iconLight)
      forState:UIControlStateNormal];
  [button setImage:VIBarIconImage(icon, kIconSize, palette.disabledIcon,
                                  palette.iconLight)
          forState:UIControlStateDisabled];
  [button setBackgroundImage:VIPressedImage()
                    forState:UIControlStateHighlighted];
}

- (NSArray*)toolbarButtons {
  return @[ _back, _forward, _reload, _home, _menu, _tabsButton, _cancel ];
}

- (void)loadView {
  UIView* root =
      [[UIView alloc] initWithFrame:[[UIScreen mainScreen] applicationFrame]];
  root.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  root.clipsToBounds = YES;

  _content = [[UIView alloc] init];
  _content.clipsToBounds = YES;
  [root addSubview:_content];
  _ntp = [[VINewTabPage alloc] initWithBrowser:self];
  _ntp.hidden = YES;
  [_content addSubview:_ntp];

  _shade = [[UIControl alloc] init];
  _shade.backgroundColor = [UIColor blackColor];
  _shade.alpha = 0;
  _shade.hidden = YES;
  [_shade addTarget:self
                action:@selector(cancelEditing)
      forControlEvents:UIControlEventTouchDown];
  [root addSubview:_shade];
  _suggestionBox = [[UIView alloc] init];
  _suggestionBox.hidden = YES;
  _suggestionBox.layer.shadowColor = [UIColor blackColor].CGColor;
  _suggestionBox.layer.shadowOpacity = 0.5;
  _suggestionBox.layer.shadowRadius = 5;
  _suggestionBox.layer.shadowOffset = CGSizeMake(0, 2);
  _suggestions = [[UITableView alloc] initWithFrame:CGRectZero
                                              style:UITableViewStylePlain];
  _suggestions.dataSource = self;
  _suggestions.delegate = self;
  _suggestions.rowHeight = VIIsPad() ? 56 : 50;
  if ([_suggestions respondsToSelector:@selector(setSeparatorInset:)]) {
    _suggestions.separatorInset = UIEdgeInsetsZero;
  }
  // (No separators under the last suggestion.)
  _suggestions.tableFooterView = [[UIView alloc] init];
  _suggestions.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [_suggestionBox addSubview:_suggestions];
  [root addSubview:_suggestionBox];

  _toolbar = [[UIView alloc] init];
  [root addSubview:_toolbar];
  _toolbarGround = [[UIImageView alloc] init];
  [_toolbar addSubview:_toolbarGround];
  _tabStrip = [[VITabStrip alloc] initWithBrowser:self];
  _tabStrip.hidden = YES;
  [_toolbar addSubview:_tabStrip];
  _statusStrip = [[UIView alloc] init];
  [root addSubview:_statusStrip];
  _back = [self iconButton:VIIconBack action:@selector(goBack) name:L(@"Back")];
  _forward = [self iconButton:VIIconForward
                       action:@selector(goForward)
                         name:L(@"Forward")];
  _reload = [self iconButton:VIIconReload
                      action:@selector(reloadOrStop)
                        name:L(@"Reload")];
  _home = [self iconButton:VIIconHome
                    action:@selector(goHome)
                      name:L(@"Home page")];
  _menu = [self iconButton:VIIconMenu
                    action:@selector(showMenu)
                      name:L(@"Menu")];
  _tabsButton = [UIButton buttonWithType:UIButtonTypeCustom];
  [_tabsButton addTarget:self
                  action:@selector(showTabSwitcher)
        forControlEvents:UIControlEventTouchUpInside];
  _cancel = [UIButton buttonWithType:UIButtonTypeCustom];
  _cancel.titleLabel.font = [UIFont boldSystemFontOfSize:14];
  [_cancel addTarget:self
                action:@selector(cancelEditing)
      forControlEvents:UIControlEventTouchUpInside];
  for (UIView* button in [self toolbarButtons]) {
    [_toolbar addSubview:button];
  }

  _field = [[UIView alloc] init];
  _fieldGround = [[UIImageView alloc] init];
  [_field addSubview:_fieldGround];
  _fieldIcon = [[UIImageView alloc] init];
  [_field addSubview:_fieldIcon];
  _address = [[UITextField alloc] init];
  // The usual keyboard, for what is typed here is as often words to search for:
  // UIKit's for addresses has no space bar. What an address needs is in a row
  // over it (vi_keyboard_row.mm).
  _address.keyboardType = UIKeyboardTypeDefault;
  _address.returnKeyType = UIReturnKeyGo;
  _address.enablesReturnKeyAutomatically = YES;
  _address.autocapitalizationType = UITextAutocapitalizationTypeNone;
  _address.autocorrectionType = UITextAutocorrectionTypeNo;
  _address.spellCheckingType = UITextSpellCheckingTypeNo;
  _address.clearButtonMode = UITextFieldViewModeWhileEditing;
  _address.contentVerticalAlignment =
      UIControlContentVerticalAlignmentCenter;
  _address.delegate = self;
  [_address addTarget:self
                action:@selector(addressTyped)
      forControlEvents:UIControlEventEditingChanged];
  [_field addSubview:_address];
  _addressLabel = [[UILabel alloc] init];
  _addressLabel.backgroundColor = [UIColor clearColor];
  _addressLabel.userInteractionEnabled = NO;
  [_field addSubview:_addressLabel];
  _star = [UIButton buttonWithType:UIButtonTypeCustom];
  _star.accessibilityLabel = L(@"Bookmarks");
  [_star addTarget:self
                action:@selector(toggleBookmark)
      forControlEvents:UIControlEventTouchUpInside];
  [_field addSubview:_star];
  [_toolbar addSubview:_field];

  _progress = [[UIView alloc] init];
  [_toolbar addSubview:_progress];

  [self buildFindBar];
  [root addSubview:_findBar];

  _notice = [[UIView alloc] init];
  _notice.layer.cornerRadius = 6;
  _notice.alpha = 0;
  _notice.userInteractionEnabled = NO;
  _noticeText = [[UILabel alloc] init];
  _noticeText.font = [UIFont systemFontOfSize:15];
  _noticeText.backgroundColor = [UIColor clearColor];
  _noticeText.textColor = [UIColor whiteColor];
  _noticeText.numberOfLines = 2;
  [_notice addSubview:_noticeText];
  [root addSubview:_notice];

  self.view = root;
  [self applyTheme];
}

- (void)buildFindBar {
  _findBar = [[UIView alloc] init];
  _findBar.hidden = YES;
  _findGround = [[UIImageView alloc] init];
  [_findBar addSubview:_findGround];
  _findField = [[UIImageView alloc] init];
  [_findBar addSubview:_findField];
  _findText = [[UITextField alloc] init];
  _findText.font = [UIFont systemFontOfSize:16];
  _findText.autocapitalizationType = UITextAutocapitalizationTypeNone;
  _findText.autocorrectionType = UITextAutocorrectionTypeNo;
  _findText.returnKeyType = UIReturnKeySearch;
  _findText.contentVerticalAlignment =
      UIControlContentVerticalAlignmentCenter;
  _findText.delegate = self;
  [_findText addTarget:self
                action:@selector(findChanged)
      forControlEvents:UIControlEventEditingChanged];
  [_findBar addSubview:_findText];
  _findCount = [[UILabel alloc] init];
  _findCount.font = [UIFont systemFontOfSize:14];
  _findCount.textAlignment = NSTextAlignmentRight;
  _findCount.backgroundColor = [UIColor clearColor];
  [_findBar addSubview:_findCount];
  [_findBar addSubview:[self iconButton:VIIconUp
                                 action:@selector(findPrevious)
                                   name:nil]];
  [_findBar addSubview:[self iconButton:VIIconDown
                                 action:@selector(findNext)
                                   name:nil]];
  [_findBar addSubview:[self iconButton:VIIconClose
                                 action:@selector(hideFindBar)
                                   name:L(@"Close")]];
}

- (void)applyTheme {
  if (!self.isViewLoaded) {
    return;
  }
  VIPalette* palette = [VIPalette current];
  // (What iOS draws by itself goes by the browser's theme and not by the device's:
  // lists' grounds, sheets, the keyboard. iOS 13 and later: UIUserInterfaceStyle, 1
  // light, 2 dark.)
  SEL style = NSSelectorFromString(@"setOverrideUserInterfaceStyle:");
  if ([_window respondsToSelector:style]) {
    reinterpret_cast<void (*)(id, SEL, NSInteger)>([_window methodForSelector:style])(
        _window, style, palette.dark ? 2 : 1);
  }
  self.view.backgroundColor = palette.frame;
  _statusStrip.backgroundColor = palette.frame;
  _progress.backgroundColor = palette.accent;
  for (UIButton* button in @[ _back, _forward, _reload, _home, _menu ]) {
    [self paintButton:button];
  }
  [_tabsButton setBackgroundImage:VIPressedImage()
                         forState:UIControlStateHighlighted];
  [_cancel setTitleColor:palette.dark ? palette.text : VIRGB(0x555555)
                forState:UIControlStateNormal];
  [_cancel setTitleColor:palette.fieldIcon forState:UIControlStateHighlighted];
  [_cancel setTitle:L(@"Cancel") forState:UIControlStateNormal];
  _fieldGround.image = VIFieldImage();
  _addressShown = nil;
  _address.textColor = palette.text;
  // (Black before iOS 7 on a phone, as Chrome's was there.)
  _address.keyboardAppearance =
      palette.dark || (!VISystemIsFlat() && !VIIsPad())
          ? UIKeyboardAppearanceAlert
          : UIKeyboardAppearanceDefault;
  __weak VIBrowserController* weakSelf = self;
  _address.inputAccessoryView = VIKeyboardRow(_address, ^{
    [weakSelf addressTyped];
  });
  // (The words too: the language may have changed.)
  SetPlaceholder(_findText, L(@"Find in page"));
  _content.backgroundColor = palette.page;
  _suggestionBox.backgroundColor = palette.menu;
  _suggestions.backgroundColor = palette.menu;
  _suggestions.separatorColor = palette.divider;
  [_suggestions reloadData];
  _findField.image = VIFieldImage();
  _findText.textColor = palette.text;
  _findText.keyboardAppearance =
      palette.dark ? UIKeyboardAppearanceAlert : UIKeyboardAppearanceDefault;
  _findCount.textColor = palette.secondaryText;
  for (UIView* view in _findBar.subviews) {
    if ([view isKindOfClass:[UIButton class]]) {
      [self paintButton:static_cast<UIButton*>(view)];
    }
  }
  _notice.backgroundColor =
      palette.dark ? [UIColor colorWithWhite:0.22 alpha:0.96]
                   : [UIColor colorWithWhite:0.2 alpha:0.94];
  for (VIInfoBar* bar in _infoBars) {
    [bar paint];
  }
  [_ntp reload];
  [_stack reload];
  [_tabStrip reload];
  // (White on black, as the window's frame. iOS 14 takes the black style of iOS 6
  // for black letters: on black, none were to be seen.)
  [[UIApplication sharedApplication]
      setStatusBarStyle:kCFCoreFoundationVersionNumber >= 1665.15 /* iOS 13 */
                            ? static_cast<UIStatusBarStyle>(1)
                            : UIStatusBarStyleBlackOpaque];
  if ([self respondsToSelector:@selector(setNeedsStatusBarAppearanceUpdate)]) {
    [self setNeedsStatusBarAppearanceUpdate];
  }
  [self refreshChrome];
  [self layout];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
  // (UIStatusBarStyleLightContent, iOS 7's.)
  return static_cast<UIStatusBarStyle>(1);
}

- (BOOL)prefersStatusBarHidden {
  return _fullscreen;
}

- (void)viewWillLayoutSubviews {
  [super viewWillLayoutSubviews];
  [self layout];
}

// Whether the toolbar goes as a page scrolls ("Hide the toolbar when
// scrolling"), and comes back.
- (BOOL)toolbarSlides {
  return !_fullscreen && [VIStore sharedStore].hideToolbarOnScroll;
}

// How high the tabs over the toolbar are: an iPad's window has them, unless its
// toolbar is at the bottom, where a button leads to them as on a phone.
- (CGFloat)stripHeight {
  if (!VIIsPad() || [VIStore sharedStore].toolbarAtBottom) {
    return 0;
  }
  // (An iPad's screen is wide enough either way up.)
  return !self.isViewLoaded || IsWide(self.view.bounds.size.width)
             ? kVITabStripHeight
             : 0;
}

- (CGFloat)barsHeight {
  return [self stripHeight] + kVIToolbarHeight;
}

// The pages' compositors slide such a toolbar (Shell::SetControlsHeights), so
// they are told of it: true if they knew otherwise.
- (BOOL)updateControlsHeights {
  static int told_top = 0;
  static int told_bottom = 0;
  const int height =
      [self toolbarSlides]
          ? static_cast<int>([self barsHeight] * [UIScreen mainScreen].scale)
          : 0;
  const BOOL bottom = [VIStore sharedStore].toolbarAtBottom;
  if (told_top == (bottom ? 0 : height) &&
      told_bottom == (bottom ? height : 0)) {
    return NO;
  }
  told_top = bottom ? 0 : height;
  told_bottom = bottom ? height : 0;
  content::Shell::SetControlsHeights(told_top, told_bottom);
  return YES;
}

// The toolbar at the top (under the status bar), with an iPad's tabs over it,
// or at the bottom ("Address bar at the bottom"), where it rises over the
// keyboard while one types in it; none in fullscreen. The page takes the room
// left. If the toolbar slides, the page's view keeps the size it has without
// one: it goes past the screen's end by as much of a toolbar at the top as
// shows, and one at the bottom lies over it.
- (void)layout {
  const CGRect bounds = self.view.bounds;
  const CGFloat width = bounds.size.width;
  const CGFloat height = bounds.size.height;
  const CGFloat inset = _fullscreen ? 0 : VIStatusBarInset(self.view);
  const BOOL bottom = [VIStore sharedStore].toolbarAtBottom;
  const BOOL slides = [self toolbarSlides];
  const CGFloat strip = [self stripHeight];
  const CGFloat room =
      _fullscreen ? height : height - inset - strip - kVIToolbarHeight;
  const BOOL told = [self updateControlsHeights];
  if (!slides) {
    _toolbarShown = 1;
  }
  _toolbar.hidden = _fullscreen;
  _statusStrip.hidden = inset <= 0;
  _statusStrip.frame = CGRectMake(0, 0, width, inset);
  // (The toolbar's own row, from its view's top.)
  const CGFloat top = bottom ? 0 : inset + strip;
  _toolbar.bounds = CGRectMake(0, 0, width, top + kVIToolbarHeight);
  _tabStrip.hidden = strip == 0;
  _tabStrip.frame = CGRectMake(0, inset, width, kVITabStripHeight);
  _toolbarGround.image = VIToolbarImage(bottom);
  _toolbarGround.frame = CGRectMake(0, top, width, kVIToolbarHeight);
  [self layoutToolbarWidth:width top:top];
  _findBar.frame =
      CGRectMake(0, bottom ? height - _keyboardHeight - kVIToolbarHeight : top,
                 width, kVIToolbarHeight);
  _findGround.image = _toolbarGround.image;
  [self layoutProgress];
  _content.bounds =
      CGRectMake(0, 0, width, MAX(0, slides ? height - inset : room));
  [self placeToolbar];
  [self layoutSuggestions];
  _ntp.frame = CGRectMake(0, 0, width, MAX(0, room));
  for (UIView* page in _content.subviews) {
    if (page != _ntp && !_pageKeepsSize) {
      page.frame = _content.bounds;
    }
  }
  // (A page that keeps its size for now is told of the toolbar with the new one:
  // it would lay itself out twice.)
  _controlsChanged |= told;
  if (_controlsChanged && !_pageKeepsSize) {
    _controlsChanged = NO;
    [self layOutPage];
  }
  [self layoutFindBar];
  _stack.frame = bounds;
  CGFloat noticeWidth = MIN(width - 24, 480);
  CGFloat noticeBottom = height - _keyboardHeight;
  if (bottom && _toolbarShown > 0 && !_fullscreen) {
    noticeBottom = MIN(noticeBottom, height - kVIToolbarHeight);
  }
  [self layoutInfoBar];
  [self layoutLeaveAlone];
  VIInfoBar* bar = [_infoBars lastObject];
  if (bar && !bar.hidden) {
    noticeBottom = MIN(noticeBottom, CGRectGetMinY(bar.frame));
  }
  _notice.frame = CGRectMake(floor((width - noticeWidth) / 2),
                             noticeBottom - 64, noticeWidth, 48);
  _noticeText.frame = CGRectInset(_notice.bounds, 16, 4);
}

// The toolbar where the page's scroll has it, and the page's view with it.
// (Only moved, a few times in a scroll: nothing is laid out.)
- (void)placeToolbar {
  const CGRect bounds = self.view.bounds;
  const CGFloat scale = [UIScreen mainScreen].scale;
  const CGFloat bars = [self barsHeight];
  const CGFloat away = round(bars * (1 - _toolbarShown) * scale) / scale;
  const CGFloat inset = _fullscreen ? 0 : VIStatusBarInset(self.view);
  CGFloat toolbarTop;
  CGFloat contentTop = inset;
  if (![VIStore sharedStore].toolbarAtBottom) {
    toolbarTop = -away;
    if (!_fullscreen) {
      contentTop += bars - away;
    }
  } else if (_editing || _finding) {
    toolbarTop = bounds.size.height - _keyboardHeight - kVIToolbarHeight;
  } else {
    toolbarTop = bounds.size.height - kVIToolbarHeight + away;
  }
  _toolbar.center = CGPointMake(CGRectGetMidX(bounds),
                                toolbarTop + _toolbar.bounds.size.height / 2);
  _content.center = CGPointMake(CGRectGetMidX(bounds),
                                contentTop + _content.bounds.size.height / 2);
  if (_infoBars.count) {
    [self layoutInfoBar];
  }
}

// Over the page's bottom: on the keyboard, or on a toolbar that is at the bottom
// (and goes down with it). Not while one types an address or looks for words.
- (void)layoutInfoBar {
  VIInfoBar* bar = [_infoBars lastObject];
  if (!bar) {
    return;
  }
  const CGSize size = self.view.bounds.size;
  const CGFloat height = [bar heightForWidth:size.width];
  CGFloat end = size.height - _keyboardHeight;
  if ([VIStore sharedStore].toolbarAtBottom && !_fullscreen) {
    end = MIN(end, size.height - kVIToolbarHeight * _toolbarShown);
  }
  // (A phone on its side has no room for it beside the keyboard.)
  const BOOL room = !_keyboardHeight || end - height > size.height * 0.3;
  // (A question of a page's is asked there too, unless the page itself has the
  // whole screen.)
  const BOOL covered = _fullscreen && (!_alone || _leaveAlone.hidden);
  const BOOL shown = room && !covered && !_editing && !_finding;
  for (VIInfoBar* one in _infoBars) {
    one.hidden = !shown || one != bar;
  }
  const CGRect frame = CGRectMake(0, end - height, size.width, height);
  if (!CGRectEqualToRect(bar.frame, frame)) {
    bar.frame = frame;
  }
}

- (void)showInfoBar:(VIInfoBar*)bar {
  if ([_infoBars lastObject] == bar) {
    [self layoutInfoBar];
    return;
  }
  [_infoBars removeObject:bar];
  [_infoBars addObject:bar];
  [self.view insertSubview:bar aboveSubview:_content];
  bar.transform = CGAffineTransformIdentity;
  [self layout];
  if (!bar.hidden) {
    // (Up from below.)
    const CGPoint center = bar.center;
    bar.center = CGPointMake(center.x, center.y + bar.bounds.size.height);
    [UIView animateWithDuration:0.2
                     animations:^{
                       bar.center = center;
                     }];
  }
}

- (void)hideInfoBar:(VIInfoBar*)bar {
  if (![_infoBars containsObject:bar]) {
    return;
  }
  const BOOL shown = [_infoBars lastObject] == bar && !bar.hidden;
  [_infoBars removeObject:bar];
  [self layout];
  if (!shown) {
    [bar removeFromSuperview];
    return;
  }
  [UIView animateWithDuration:0.2
      animations:^{
        bar.center = CGPointMake(bar.center.x,
                                 bar.center.y + bar.bounds.size.height);
        bar.alpha = 0;
      }
      completion:^(BOOL) {
        // (Shown again meanwhile.)
        if (![self->_infoBars containsObject:bar]) {
          [bar removeFromSuperview];
        }
        bar.alpha = 1;
      }];
}

// The buttons Chrome for iOS had on an iPad and on a phone, and the address
// between them. On a phone it takes the whole bar while one types it.
- (void)layoutToolbarWidth:(CGFloat)width top:(CGFloat)top {
  const BOOL wide = IsWide(width);
  const BOOL alone = _editing && !wide;
  const CGFloat buttonWidth = ButtonWidth(width);
  NSArray* left;
  NSArray* right;
  if (alone) {
    left = @[];
    right = @[ _cancel ];
  } else {
    left = wide                       ? @[ _back, _forward, _reload, _home ]
           : HasRoomForForward(width) ? @[ _back, _forward, _reload ]
                                      : @[ _back ];
    // (The flat look's menu is the last, as Chrome 40's was.)
    right = [self stripHeight] > 0 ? @[ _menu ]
            : VIFlatLook()         ? @[ _tabsButton, _menu ]
                                   : @[ _menu, _tabsButton ];
  }
  for (UIView* button in [self toolbarButtons]) {
    button.hidden =
        ![left containsObject:button] && ![right containsObject:button];
  }
  CGFloat x = 2;
  for (UIView* button in left) {
    button.frame = CGRectMake(x, top, buttonWidth, kVIToolbarHeight);
    x += buttonWidth;
  }
  CGFloat end = width - (wide ? 0 : 2);
  for (UIView* button in [right reverseObjectEnumerator]) {
    const CGFloat own = button == _cancel
                            ? ceil([[_cancel titleForState:UIControlStateNormal]
                                       sizeWithFont:_cancel.titleLabel.font]
                                       .width) +
                                  14
                            : buttonWidth;
    end -= own;
    button.frame = CGRectMake(end, top, own, kVIToolbarHeight);
  }
  x = alone ? 7 : x + 1;
  end -= alone ? 0 : 2;
  _field.frame = CGRectMake(x, top + (kVIToolbarHeight - kVIFieldHeight) / 2,
                            MAX(0, end - x), kVIFieldHeight);
  _fieldGround.frame = _field.bounds;
  _fieldIcon.frame = CGRectMake(8, (kVIFieldHeight - 16) / 2, 16, 16);
  VITab* tab = _selected;
  _star.hidden = !wide || _editing || tab.ntp || !tab.url.length;
  _star.frame = CGRectMake(end - x - 34, 0, 34, kVIFieldHeight);
  const CGFloat text = 30;
  _address.font = [UIFont systemFontOfSize:wide ? 16 : 15];
  _addressLabel.font = _address.font;
  _address.frame =
      CGRectMake(text, 0, MAX(0, end - x - text - (_star.hidden ? 5 : 34)),
                 kVIFieldHeight);
  _addressLabel.frame = _address.frame;
  _addressLabel.hidden = _editing;
}

// The suggestions: under the field and as wide as it on a wide toolbar (over it
// where the toolbar is at the bottom), and no higher than they are; else all of
// the room there is beside the keyboard.
- (void)layoutSuggestions {
  const CGRect bounds = self.view.bounds;
  const BOOL bottom = [VIStore sharedStore].toolbarAtBottom;
  const CGFloat inset = _fullscreen ? 0 : VIStatusBarInset(self.view);
  const CGFloat top = inset + (bottom ? 0 : [self barsHeight]);
  const CGFloat end =
      bounds.size.height - _keyboardHeight - (bottom ? kVIToolbarHeight : 0);
  _shade.frame =
      CGRectMake(0, top, bounds.size.width, MAX(0, bounds.size.height - top));
  CGRect box = CGRectMake(0, top, bounds.size.width, MAX(0, end - top));
  if (IsWide(bounds.size.width)) {
    const CGFloat height = MIN(MAX(0, end - top - 10),
                               _suggestionItems.count * _suggestions.rowHeight);
    box = CGRectMake(_field.frame.origin.x, bottom ? end - height : top,
                     _field.frame.size.width, height);
  }
  _suggestionBox.frame = box;
  _suggestionBox.layer.shadowPath =
      [UIBezierPath bezierPathWithRect:_suggestionBox.bounds].CGPath;
  _suggestionBox.hidden = !_editing || !_suggestionItems.count;
}

- (void)layoutProgress {
  CGFloat width = self.view.bounds.size.width;
  BOOL shown = _selected.loading && !_selected.ntp && !_editing;
  _progress.hidden = !shown;
  // (On the toolbar's edge by the page: its top when it is at the bottom.)
  CGFloat y = [VIStore sharedStore].toolbarAtBottom
                  ? 0
                  : _toolbar.bounds.size.height - kProgressHeight;
  _progress.frame =
      CGRectMake(0, y, width * MAX(0.05, MIN(1.0, _selected.progress)),
                 kProgressHeight);
}

- (void)layoutFindBar {
  const CGFloat width = _findBar.bounds.size.width;
  const CGFloat buttonWidth = ButtonWidth(width);
  _findGround.frame = _findBar.bounds;
  NSMutableArray* buttons = [NSMutableArray array];
  for (UIView* view in _findBar.subviews) {
    if ([view isKindOfClass:[UIButton class]]) {
      [buttons addObject:view];
    }
  }
  CGFloat end = width - 2;
  for (UIView* button in [buttons reverseObjectEnumerator]) {
    end -= buttonWidth;
    button.frame = CGRectMake(end, 0, buttonWidth, kVIToolbarHeight);
  }
  const CGFloat y = (kVIToolbarHeight - kVIFieldHeight) / 2;
  _findField.frame = CGRectMake(7, y, MAX(0, end - 7 - 3), kVIFieldHeight);
  _findCount.frame = CGRectMake(end - 74, y, 64, kVIFieldHeight);
  // (The count takes its room when there is one.)
  const CGFloat count = _findCount.text.length ? 78 : 12;
  _findText.frame = CGRectMake(16, y, MAX(0, end - count - 16), kVIFieldHeight);
}

// Every orientation the app has (Info.plist's), or those a fullscreen page
// locked the interface to. iOS 5 asks one orientation at a time; iOS 6 and
// later, the set.
- (BOOL)shouldAutorotateToInterfaceOrientation:
    (UIInterfaceOrientation)orientation {
  return !_orientationLock || (_orientationLock & (1u << orientation)) != 0;
}

- (BOOL)shouldAutorotate {
  return YES;
}

- (NSUInteger)supportedInterfaceOrientations {
  return _orientationLock ? _orientationLock : UIInterfaceOrientationMaskAll;
}

// The interface turned to |orientation| whatever way the device is held:
// UIKit follows the device's orientation, which is set (UIDevice's own
// setter, as apps have turned themselves since iOS 3), and asked to look
// again (iOS 5's attemptRotationToDeviceOrientation).
- (void)turnInterfaceTo:(UIInterfaceOrientation)orientation {
  UIDevice* device = [UIDevice currentDevice];
  if (![device respondsToSelector:NSSelectorFromString(@"setOrientation:")]) {
    return;
  }
  // (An interface orientation's number is that of the device orientation it
  // is shown in.)
  [device setValue:[NSNumber numberWithInteger:orientation]
            forKey:@"orientation"];
  [UIViewController attemptRotationToDeviceOrientation];
}

// How the device is held while the interface is turned for a lock: the
// device's orientation is then the one set, and UIKit says nothing when the
// device is turned to match it. So when the lock ends, the interface would
// stay turned in a hand that never turned, or turn back in one that did.
// Gravity tells: UIKit's accelerometer (iOS 2's, still there), asked by name.
- (void)watchHowDeviceIsHeld:(BOOL)watch {
  Class accelerometerClass = NSClassFromString(@"UIAccelerometer");
  SEL shared = NSSelectorFromString(@"sharedAccelerometer");
  if (![accelerometerClass respondsToSelector:shared]) {
    return;
  }
  id (*send)(id, SEL) = reinterpret_cast<id (*)(id, SEL)>(
      [accelerometerClass methodForSelector:shared]);
  id accelerometer = send(accelerometerClass, shared);
  if (watch) {
    _heldOrientation = 0;
    [accelerometer setValue:[NSNumber numberWithDouble:0.25]
                     forKey:@"updateInterval"];
  }
  [accelerometer setValue:(watch ? self : nil) forKey:@"delegate"];
}

// (UIAccelerometerDelegate's. Upright in portrait, gravity is along -y; with
// the home button on the right, along -x, and the interface is then
// landscape right. Lying flat says nothing.)
- (void)accelerometer:(id)accelerometer didAccelerate:(id)acceleration {
  double x = [[acceleration valueForKey:@"x"] doubleValue];
  double y = [[acceleration valueForKey:@"y"] doubleValue];
  if (fabs(x) > fabs(y) && fabs(x) > 0.5) {
    _heldOrientation = x < 0 ? UIInterfaceOrientationLandscapeRight
                             : UIInterfaceOrientationLandscapeLeft;
  } else if (fabs(y) > fabs(x) && fabs(y) > 0.5) {
    _heldOrientation = y < 0 ? UIInterfaceOrientationPortrait
                             : UIInterfaceOrientationPortraitUpsideDown;
  }
}

- (void)lockOrientations:(NSUInteger)orientations
                forShell:(content::Shell*)shell {
  // What the app itself turns to: an iPhone's has no upside down.
  NSUInteger possible =
      [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad
          ? UIInterfaceOrientationMaskAll
          : UIInterfaceOrientationMaskAllButUpsideDown;
  orientations &= possible;
  if (orientations && _fullscreenWaits && _selected.shell == shell) {
    // What it waited for: the window becomes the page's and turns, and the page
    // has its size when that is done.
    [self stopWaitingForLock];
    _pageKeepsSize = YES;
    [self showFullscreen:YES];
    [self lockOrientations:orientations forShell:shell];
    _pageKeepsSize = NO;
    [self layout];
    return;
  }
  if (orientations) {
    if (!_selected || _selected.shell != shell) {
      return;
    }
    UIInterfaceOrientation now =
        [UIApplication sharedApplication].statusBarOrientation;
    if (!_orientationLock) {
      _turnedForLock = NO;
      _orientationBeforeLock = now;
    }
    _orientationLock = orientations;
    _lockShell = shell;
    if (orientations & (1u << now)) {
      return;
    }
    // Of two sides, the one the home button is right of (as a video is
    // usually watched).
    UIInterfaceOrientation to = UIInterfaceOrientationPortrait;
    for (UIInterfaceOrientation candidate :
         {UIInterfaceOrientationLandscapeRight,
          UIInterfaceOrientationLandscapeLeft, UIInterfaceOrientationPortrait,
          UIInterfaceOrientationPortraitUpsideDown}) {
      if (orientations & (1u << candidate)) {
        to = candidate;
        break;
      }
    }
    if (!_turnedForLock) {
      _turnedForLock = YES;
      [self watchHowDeviceIsHeld:YES];
    }
    [self turnInterfaceTo:to];
    return;
  }
  if (!_orientationLock || (shell && _lockShell != shell)) {
    return;
  }
  _orientationLock = 0;
  _lockShell = nullptr;
  if (_turnedForLock) {
    // To how the device is held now, or, that not known, to how the
    // interface was.
    [self watchHowDeviceIsHeld:NO];
    UIInterfaceOrientation back = _orientationBeforeLock;
    if (_heldOrientation && (possible & (1u << _heldOrientation))) {
      back = static_cast<UIInterfaceOrientation>(_heldOrientation);
    }
    [self turnInterfaceTo:back];
  } else {
    [UIViewController attemptRotationToDeviceOrientation];
  }
  _turnedForLock = NO;
}

// --- The tabs' state in the toolbar -----------------------------------------

// YES if what its tab over the toolbar says has changed.
- (BOOL)refreshTab:(VITab*)tab {
  if (!tab.shell) {
    return NO;
  }
  content::WebContents* contents = tab.shell->web_contents();
  NSString* url = SpecOf(contents->GetVisibleURL());
  NSString* title = base::SysUTF16ToNSString(contents->GetTitle());
  const BOOL changed = ![tab.url isEqualToString:url] ||
                       ![tab.title isEqualToString:title] ||
                       tab.loading != contents->IsLoading();
  tab.url = url;
  tab.title = title;
  tab.loading = contents->IsLoading();
  tab.canGoBack = contents->GetController().CanGoBack();
  tab.canGoForward = contents->GetController().CanGoForward();
  // The lock for a page loaded over a connection without a certificate's
  // error only: not while another address loads, not for an error page.
  content::NavigationController& controller = contents->GetController();
  content::NavigationEntry* entry = controller.GetLastCommittedEntry();
  const BOOL signedPage = entry && entry == controller.GetVisibleEntry() &&
                          entry->GetPageType() == content::PAGE_TYPE_NORMAL &&
                          entry->GetURL().SchemeIsCryptographic() &&
                          entry->GetSSL().certificate;
  tab.badCertificate =
      signedPage && net::IsCertStatusError(entry->GetSSL().cert_status);
  tab.secure = signedPage && !tab.badCertificate;
  return changed;
}

- (BOOL)canGoBackIn:(VITab*)tab {
  if (tab.ntp) {
    return tab.shell && tab.url.length &&
           ![tab.url isEqualToString:@"about:blank"];
  }
  return tab.canGoBack || tab.fromNTP;
}

- (void)refreshChrome {
  if (!self.isViewLoaded) {
    return;
  }
  VITab* tab = _selected;
  [self refreshAddress];
  _back.enabled = [self canGoBackIn:tab];
  _forward.enabled = tab.ntp ? tab.shell != nullptr : tab.canGoForward;
  const VIIcon reload = tab.loading && !tab.ntp ? VIIconClose : VIIconReload;
  if (_reload.tag != reload) {
    _reload.tag = reload;
    [self paintButton:_reload];
  }
  _reload.enabled = !tab.ntp;
  [self layoutProgress];
  VIShowStoreBarFor(tab);
}

// The address as one reads it: its server dark, the rest paler, with a lock if
// the page came over a connection that is safe. For a page of the search
// engine's what was searched for, as Chrome showed it from 2013 on. (The page's
// progress comes here too, many times: drawn only if it is another one.)
- (void)refreshAddress {
  VITab* tab = _selected;
  VIPalette* palette = [VIPalette current];
  const BOOL page =
      !tab.ntp && tab.url.length && ![tab.url isEqualToString:@"about:blank"];
  const BOOL starred = page && [[VIStore sharedStore] isBookmarked:tab.url];
  NSString* now = [NSString
      stringWithFormat:@"%d%d%d%d%d%d %@", _editing, page, starred, tab.secure,
                       tab.badCertificate, tab.capturing, page ? tab.url : @""];
  if ([now isEqualToString:_addressShown]) {
    return;
  }
  const BOOL laidOut = _addressShown != nil;
  _addressShown = now;
  NSString* query = page && tab.secure
                        ? [[VIStore sharedStore] searchQueryOfURL:tab.url]
                        : nil;
  NSString* text = query ?: page ? DisplayURL(tab.url) : @"";
  VIIcon icon = VIIconSearch;
  UIColor* color = palette.fieldIcon;
  if (page && !query && !_editing) {
    icon = tab.secure           ? VIIconLock
           : tab.badCertificate ? VIIconInfo
                                : VIIconGlobe;
    color = tab.secure           ? palette.lock
            : tab.badCertificate ? VIRGB(0xc5362b)
                                 : palette.fieldIcon;
  }
  if (page && tab.capturing && !_editing) {
    icon = VIIconRecord;
    color = VIRGB(kVIRecordColor);
  }
  _fieldIcon.image = VIIconImage(icon, 16, color);
  _addressLabel.textColor = palette.text;
  NSRange path = [text rangeOfString:@"/"];
  if (query || path.location == NSNotFound) {
    SetMarkedText(_addressLabel, text, NSMakeRange(NSNotFound, 0), nil, nil);
  } else {
    path.length = text.length - path.location;
    SetMarkedText(_addressLabel, text, path, _addressLabel.font,
                  palette.secondaryText);
  }
  if (!_editing) {
    _address.text = @"";
    _address.accessibilityValue = text;
  }
  SetPlaceholder(_address, _editing || !text.length
                               ? L(@"Search or type web address")
                               : nil);
  [_star setImage:VIIconImage(starred ? VIIconStarFilled : VIIconStar, 18,
                              starred ? palette.accent : palette.fieldIcon)
         forState:UIControlStateNormal];
  // (The star comes and goes with the page.)
  if (laidOut && _star.hidden == (page && !_editing)) {
    [self layoutToolbarWidth:self.view.bounds.size.width
                         top:_toolbar.bounds.size.height - kVIToolbarHeight];
  }
}

- (void)setCapturing:(BOOL)capturing forShell:(content::Shell*)shell {
  VITab* tab = [self tabForShell:shell];
  if (!tab || tab.capturing == capturing) {
    return;
  }
  tab.capturing = capturing;
  [self refreshAddress];
  [_tabStrip refresh];
  [_stack reload];
}

- (void)tabChanged:(VITab*)tab {
  const BOOL changed = [self refreshTab:tab];
  if (tab == _selected) {
    [self refreshChrome];
  }
  if (changed) {
    [_tabStrip refresh];
  }
  [self saveTabsSoon];
}

// A tab on its way to a new page: its toolbar shows again.
- (void)tabStartedNavigation:(VITab*)tab {
  if (tab == _selected) {
    // (Of the page that is left.)
    [self keepPictureOf:tab always:NO];
    [self showToolbarAnimated:YES];
  }
}

// The new page is there. (It has a view of its own, and begins with the toolbar
// shown.)
- (void)tabShowsNewPage:(VITab*)tab {
  if (tab.shell) {
    tab.shell->set_controls_shrink_page(true);
  }
  if (tab == _selected) {
    _pageDragging = NO;
    [self showToolbarAnimated:YES];
    [self layOutPage];
  }
}

// A page is there: its site gets its icon, if there is none of it yet, and its
// tile a picture, if it is one of those that have a tile. A while later, when
// the page is done with what it does at first.
- (void)tabHasLoaded:(VITab*)tab {
  NSString* url = tab.url;
  VISiteIcons* icons = [VISiteIcons sharedIcons];
  __weak VITab* weakTab = tab;
  if ([icons wantsIconOf:url]) {
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      static_cast<int64_t>(kIconAfterLoad * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
          VITab* now = weakTab;
          if (now.shell && [now.url isEqualToString:url] &&
              [icons wantsIconOf:url]) {
            [icons fetchIconOf:url
                    candidates:[now icons]
                       through:now.shell->web_contents()];
          }
        });
  }
  if (![icons wantsPictureOf:url]) {
    return;
  }
  [self after:kPictureAfterLoad
         with:tab
           do:^(VITab* now) {
             [self keepPictureOf:now always:NO];
             [self after:kPictureOnceMore
                    with:now
                      do:^(VITab* later) {
                        if ([later isUntouched]) {
                          [self keepPictureOf:later always:YES];
                        }
                      }];
           }];
}

- (void)tabIsDrawn:(VITab*)tab {
  if ([[VISiteIcons sharedIcons] wantsPictureOf:tab.url]) {
    [self after:kPictureAfterDrawing
           with:tab
             do:^(VITab* now) {
               [self keepPictureOf:now always:NO];
             }];
  }
}

// |what| so much later, if |tab| is still in front with the page it has now.
- (void)after:(NSTimeInterval)seconds
         with:(VITab*)tab
           do:(void (^)(VITab* tab))what {
  const int page = [tab page];
  __weak VITab* weakTab = tab;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                               static_cast<int64_t>(seconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   VITab* now = weakTab;
                   if (now && now == self->_selected && !now.ntp &&
                       [now page] == page) {
                     what(now);
                   }
                 });
}

// Whether the site of |url| is one of those with a tile.
- (BOOL)hasTile:(NSString*)url {
  const GURL page(base::SysNSStringToUTF8(url));
  VIStore* store = [VIStore sharedStore];
  const NSUInteger tiles = MAX(kTiles, [store pinnedSites].count);
  for (VIPage* tile in [store mostVisited:tiles]) {
    if (net::registry_controlled_domains::SameDomainOrHost(
            page, GURL(base::SysNSStringToUTF8(tile.url)),
            net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES)) {
      return YES;
    }
  }
  return NO;
}

// The page's picture for the tile of its site, if that has one: where there is
// none yet or an old one, or |always|. One of a page that still loads is for
// the time being.
- (void)keepPictureOf:(VITab*)tab always:(BOOL)always {
  // (Nor of a call: it would have the faces of those in it.)
  if (!tab.shell || tab.ntp || _fullscreen || tab.capturing) {
    return;
  }
  content::WebContents* contents = tab.shell->web_contents();
  content::NavigationEntry* entry =
      contents->GetController().GetLastCommittedEntry();
  if (!entry || entry->GetPageType() != content::PAGE_TYPE_NORMAL) {
    return;
  }
  // (Not the address that the tab may be on its way to.)
  NSString* url = SpecOf(entry->GetURL());
  if (!(always || [[VISiteIcons sharedIcons] wantsPictureOf:url]) ||
      ![self hasTile:url]) {
    return;
  }
  const BOOL loading = contents->IsLoading();
  const int width = VIIsPad() ? kTileWidth : kPhonesTileWidth;
  [self copyPageOf:tab
            pixels:static_cast<int>(width * [UIScreen mainScreen].scale)
              then:^(UIImage* picture) {
                [[VISiteIcons sharedIcons] keepPicture:picture
                                                    of:url
                                            forNowOnly:loading];
              }];
}

- (void)fetchIconsOfSites:(NSArray*)urls {
  VISiteIcons* icons = [VISiteIcons sharedIcons];
  if (!_blank || ![icons wantsIconsOfSites:urls]) {
    return;
  }
  // By the blank page: another's own rules may forbid it what is not its. (A
  // page that has been hidden for 5 minutes is frozen: it is woken for this.)
  content::WebContents* contents = _blank->web_contents();
  contents->WasShown();
  contents->WasHidden();
  [icons fetchIconsOfSites:urls through:contents];
}

// --- The tabs ---------------------------------------------------------------

- (content::BrowserContext*)browserContext {
  return _blank ? _blank->web_contents()->GetBrowserContext() : nullptr;
}

- (VITab*)tabForShell:(content::Shell*)shell {
  for (VITab* tab in _tabs) {
    if (tab.shell == shell) {
      return tab;
    }
  }
  return nil;
}

- (void)addShell:(content::Shell*)shell {
  content::WebContents* contents = shell->web_contents();
  contents->SetUserAgentOverride(
      blink::UserAgentOverride{
          venetium::DesktopUserAgent(),
          venetium::UserAgentMetadata(venetium::DesktopUserAgent())},
      false);
  // (navigator.languages: the interface's language first, as the requests'
  // Accept-Language, venetium::AcceptLanguages.)
  contents->GetMutableRendererPrefs()->accept_languages =
      venetium::AcceptLanguages();
  contents->SyncRendererPrefs();
  if (!_blank) {
    _blank = shell;
    contents->WasHidden();
    VIStartExtensions();
    [self applyPageZoom];
    // (After content_shell has made it: the tabs make windows of their own.)
    dispatch_async(dispatch_get_main_queue(), ^{
      [self restoreTabs];
    });
    return;
  }
  VITab* tab = _adopting;
  BOOL popup = !tab;
  if (popup) {
    tab = [[VITab alloc] init];
    tab.openedByPage = YES;
    tab.opener = _selected;
    NSUInteger at = _selected ? [_tabs indexOfObject:_selected] + 1 : 0;
    [_tabs insertObject:tab atIndex:MIN(at, _tabs.count)];
  }
  tab.shell = shell;
  [tab observe];
  VITellExtensionsOfTab(VIExtensionsTabOpened, contents);
  [self refreshTab:tab];
  if (popup) {
    [self selectTab:tab];
  } else if (tab != _selected) {
    contents->WasHidden();
  }
}

- (void)removeShell:(content::Shell*)shell {
  if (shell == _blank) {
    _blank = nullptr;
    return;
  }
  VITab* tab = [self tabForShell:shell];
  if (!tab) {
    _closing.erase(shell);
    return;
  }
  [tab stopObserving];
  VITellExtensionsOfTab(VIExtensionsTabClosing, shell->web_contents());
  tab.shell = nullptr;
  if (_lockShell == shell) {
    [self lockOrientations:0 forShell:shell];
  }
  if (_closing.erase(shell)) {
    return;
  }
  // Its page closed it (window.close()): the tab goes too, once the window
  // is.
  dispatch_async(dispatch_get_main_queue(), ^{
    if ([self->_tabs containsObject:tab]) {
      [self closeTab:tab];
    }
  });
}

- (void)leaveEmptyPageOfShell:(content::Shell*)shell {
  VITab* tab = [self tabForShell:shell];
  if (!tab || tab.ntp) {
    return;
  }
  VITab* opener = tab.opener;
  if (tab.openedByPage && opener && [_tabs containsObject:opener]) {
    const BOOL shown = tab == _selected;
    // (Not one of the tabs closed lately.)
    tab.url = @"";
    if (shown) {
      [self selectTab:opener];
    }
    [self closeTab:tab];
    return;
  }
  tab.ntp = YES;
  if (tab == _selected) {
    [self showSelected];
  }
}

- (void)attachContentsOfShell:(content::Shell*)shell {
  if (_selected && _selected.shell == shell) {
    [self showSelected];
  }
}

- (void)updateShell:(content::Shell*)shell {
  if (VITab* tab = [self tabForShell:shell]) {
    [self tabChanged:tab];
  }
}

- (void)makeShellForTab:(VITab*)tab url:(const GURL&)url {
  content::BrowserContext* context = [self browserContext];
  if (!context) {
    return;
  }
  _adopting = tab;
  content::Shell::CreateNewWindow(context, AddressToLoad(url), nullptr,
                                  gfx::Size());
  _adopting = nil;
}

// A tab's page closed by the browser: the tab keeps its place if it is
// still in the list (its page opened again when it is chosen).
- (void)closePageOf:(VITab*)tab {
  content::Shell* shell = tab.shell;
  if (!shell) {
    return;
  }
  [tab stopObserving];
  VITellExtensionsOfTab(VIExtensionsTabClosing, shell->web_contents());
  tab.shell = nullptr;
  tab.capturing = NO;
  [PageView(shell) removeFromSuperview];
  _closing.insert(shell);
  shell->Close();
}

// The page as it is shown now, |pixels| wide.
- (void)copyPageOf:(VITab*)tab
            pixels:(int)pixels
              then:(void (^)(UIImage* picture))then {
  if (tab.ntp || !tab.shell) {
    return;
  }
  content::RenderWidgetHostView* view =
      tab.shell->web_contents()->GetRenderWidgetHostView();
  if (!view || !view->IsSurfaceAvailableForCopy()) {
    return;
  }
  const gfx::Size size = view->GetViewBounds().size();
  if (size.IsEmpty()) {
    return;
  }
  const int height =
      std::max(1, static_cast<int>(static_cast<double>(size.height()) * pixels /
                                   size.width()));
  view->CopyFromSurface(
      gfx::Rect(), gfx::Size(pixels, height), base::TimeDelta(),
      base::BindOnce(^(const content::CopyFromSurfaceResult& result) {
        if (!result.has_value() || result->bitmap.drawsNothing()) {
          return;
        }
        base::apple::ScopedCFTypeRef<CGColorSpaceRef> space(
            CGColorSpaceCreateDeviceRGB());
        if (UIImage* image = skia::SkBitmapToUIImageWithColorSpace(
                result->bitmap, 1, space.get())) {
          then(image);
        }
      }));
}

// A tab's picture for the tab switcher, where there is one. (An iPad's tabs are
// over its toolbar.)
- (void)captureThumbnailOf:(VITab*)tab {
  if ([self stripHeight] > 0 && !_stack) {
    return;
  }
  if (tab.ntp || !tab.shell) {
    if (tab.ntp && _ntp.bounds.size.width > 0) {
      CGSize size = _ntp.bounds.size;
      UIGraphicsBeginImageContextWithOptions(size, YES, 0.4);
      [_ntp.layer renderInContext:UIGraphicsGetCurrentContext()];
      tab.thumbnail = UIGraphicsGetImageFromCurrentImageContext();
      UIGraphicsEndImageContext();
    }
    return;
  }
  __weak VITab* weakTab = tab;
  __weak VIBrowserController* weakSelf = self;
  // (A card's picture: some 300 pixels wide.)
  [self copyPageOf:tab
            pixels:300
              then:^(UIImage* picture) {
                weakTab.thumbnail = picture;
                [weakSelf thumbnailsChanged];
              }];
}

- (void)thumbnailsChanged {
  [_stack reload];
}

- (void)showSelected {
  VITab* tab = _selected;
  if (!tab || !self.isViewLoaded) {
    return;
  }
  _ntp.hidden = !tab.ntp;
  if (tab.ntp) {
    [self setPageAlone:NO];
    [_ntp reload];
    [_content bringSubviewToFront:_ntp];
  } else {
    [_ntp giveBack];
  }
  if (tab.shell) {
    UIView* page = PageView(tab.shell);
    if (tab.ntp) {
      [page removeFromSuperview];
      tab.shell->web_contents()->WasHidden();
    } else {
      if (page.superview != _content) {
        [page removeFromSuperview];
        page.frame = _content.bounds;
        page.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_content insertSubview:page belowSubview:_ntp];
      }
      // (Whose scroll view tells how the page scrolls: "Hide the toolbar when
      // scrolling".)
      if ([page isKindOfClass:[UIScrollView class]]) {
        static_cast<UIScrollView*>(page).delegate = self;
      }
    }
  }
  [self showToolbarAnimated:NO];
  if (tab.shell && !tab.ntp) {
    [self layOutPage];
    tab.shell->web_contents()->WasShown();
  }
  [self refreshChrome];
  [_tabStrip refresh];
  if (tab.shell && !tab.ntp) {
    VITellExtensionsOfTab(VIExtensionsTabSelected, tab.shell->web_contents());
  }
}

- (void)selectTab:(VITab*)tab {
  if (!tab) {
    return;
  }
  [self setPageAlone:NO];
  [self cancelEditing];
  [self hideTabSwitcher];
  if (tab != _selected) {
    VITab* old = _selected;
    if (old) {
      [self keepPictureOf:old always:NO];
      [self captureThumbnailOf:old];
      if (old.shell) {
        old.shell->web_contents()->WasHidden();
        [PageView(old.shell) removeFromSuperview];
      }
    }
    if (_finding) {
      [self hideFindBar];
    }
    [self stopWaitingForLock];
    if (_fullscreen) {
      // (The page is told, which ends its lock of the orientation too;
      // a tab without a page has the window put back all the same.)
      if (old && old.shell) {
        old.shell->web_contents()->ExitFullscreen(true);
      }
      [self showFullscreen:NO];
    }
    [self lockOrientations:0 forShell:nullptr];
    _selected = tab;
    _pageDragging = NO;
  }
  tab.lastShown = [NSDate timeIntervalSinceReferenceDate];
  if (!tab.shell && !tab.ntp && tab.url.length) {
    [self makeShellForTab:tab url:GURL(base::SysNSStringToUTF8(tab.url))];
  }
  [self showSelected];
  [self discardIfNeeded];
  [self tabsChanged];
}

- (void)discardIfNeeded {
  NSMutableArray* live = [NSMutableArray array];
  for (VITab* tab in _tabs) {
    if (tab.shell && tab != _selected && !tab.capturing) {
      [live addObject:tab];
    }
  }
  [live sortUsingComparator:^NSComparisonResult(VITab* a, VITab* b) {
    return a.lastShown < b.lastShown ? NSOrderedAscending
                                     : NSOrderedDescending;
  }];
  while (live.count + 1 > MaxLiveTabs()) {
    [self closePageOf:[live objectAtIndex:0]];
    [live removeObjectAtIndex:0];
  }
}

- (void)discardBackgroundTabs {
  for (VITab* tab in [_tabs copy]) {
    if (tab != _selected && tab.shell && !tab.capturing) {
      [self closePageOf:tab];
    }
  }
}

- (void)closeForMemory {
  VITab* tab = _selected;
  if (!tab.shell || tab.ntp || !tab.url.length) {
    LOG(WARNING) << "vi: no addresses are left, and there is no page to close";
    return;
  }
  static NSTimeInterval last = 0;
  const NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  const BOOL again = now - last < 60;
  last = now;
  LOG(WARNING) << "vi: no addresses are left for the page: it is closed"
               << (again ? ", for the second time in a minute" : "");
  [self setPageAlone:NO];
  if (_fullscreen) {
    tab.shell->web_contents()->ExitFullscreen(true);
    [self showFullscreen:NO];
  }
  [self stopWaitingForLock];
  [self lockOrientations:0 forShell:nullptr];
  [self closePageOf:tab];
  if (again) {
    tab.ntp = YES;
    [self selectTab:tab];
    [self showNotice:L(@"The page was closed: it needs more memory than there "
                       @"is")];
    return;
  }
  _closedForMemory = tab;
  [self showNotice:L(@"The page ran out of memory and was loaded again")];
}

- (void)loadAfterMemory {
  VITab* tab = _closedForMemory;
  _closedForMemory = nil;
  if (tab && tab == _selected && !tab.shell && !tab.ntp) {
    LOG(WARNING) << "vi: the page closed for want of addresses is loaded again";
    [self selectTab:tab];
  }
}

- (void)tabsChanged {
  VIPalette* palette = [VIPalette current];
  [_tabsButton
      setImage:VITabCountImage(_tabs.count, palette.icon, palette.iconLight)
      forState:UIControlStateNormal];
  _tabsButton.accessibilityLabel =
      [NSString stringWithFormat:L(@"Tabs: %lu"), (unsigned long)_tabs.count];
  [_stack reload];
  [_tabStrip reload];
  [self saveTabsSoon];
}

- (void)newTab {
  [self hideTabSwitcher];
  VITab* tab = [[VITab alloc] init];
  tab.ntp = YES;
  [_tabs addObject:tab];
  [self selectTab:tab];
}

- (void)closeTab:(VITab*)tab {
  NSUInteger index = [_tabs indexOfObject:tab];
  if (index == NSNotFound) {
    return;
  }
  BOOL wasSelected = tab == _selected;
  [self rememberClosedTab:tab];
  [_tabs removeObjectAtIndex:index];
  [self closePageOf:tab];
  if (!_tabs.count) {
    _selected = nil;
    VITab* fresh = [[VITab alloc] init];
    fresh.ntp = YES;
    [_tabs addObject:fresh];
    [self selectTab:fresh];
  } else if (wasSelected) {
    _selected = nil;
    [self selectTab:[_tabs objectAtIndex:MIN(index, _tabs.count - 1)]];
  }
  [self tabsChanged];
}

// A closed tab's page for "Recent tabs".
- (void)rememberClosedTab:(VITab*)tab {
  if (!tab.ntp && tab.url.length) {
    [[VIStore sharedStore] addRecentlyClosed:tab.url title:tab.title];
  }
}

- (void)closeAllTabs {
  for (VITab* tab in [[_tabs reverseObjectEnumerator] allObjects]) {
    [self rememberClosedTab:tab];
  }
  for (VITab* tab in [_tabs copy]) {
    [self closePageOf:tab];
  }
  [_tabs removeAllObjects];
  _selected = nil;
  [self newTab];
}

- (void)restoreTabs {
  if (_restored) {
    return;
  }
  _restored = YES;
  VIStore* store = [VIStore sharedStore];
  // A run that ended in its first minute in front (a crash, or iOS ending
  // the app for memory) most likely ended over the page it opened again,
  // the selected tab's: a page that ends the app as it loads (one asking
  // for the gamepads did, on iOS 5 and 6) would then end every run, and
  // Venetium could not be started at all. After such a run the tabs are
  // all there, and an empty one is in front.
  const BOOL endedAtStart = [store lastRunEndedAtStart];
  // (The downloads ask the same: those of the last run go on.)
  [VIDownloads sharedDownloads];
  [store beginStart];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   [[VIStore sharedStore] endStart];
                 });
  for (NSDictionary* saved in [store savedTabs]) {
    VITab* tab = [[VITab alloc] init];
    tab.url = [saved objectForKey:@"url"];
    tab.title = [saved objectForKey:@"title"] ?: @"";
    tab.ntp = !tab.url.length;
    [_tabs addObject:tab];
  }
  if (!_tabs.count) {
    VITab* tab = [[VITab alloc] init];
    tab.ntp = YES;
    [_tabs addObject:tab];
  }
  NSInteger selected = [store savedSelectedTab];
  selected = std::max<NSInteger>(
      0, std::min<NSInteger>(selected, _tabs.count - 1));
  VITab* front = [_tabs objectAtIndex:selected];
  const BOOL pageLeftOut = endedAtStart && !front.ntp;
  if (pageLeftOut) {
    LOG(WARNING) << "vi: the last run ended at its start: an empty tab is "
                    "in front, not the page that was";
    front = [_tabs lastObject];
    if (!front.ntp) {
      front = [[VITab alloc] init];
      front.ntp = YES;
      [_tabs addObject:front];
    }
  }
  [self selectTab:front];
  if (pageLeftOut) {
    [self showNotice:L(@"Venetium closed unexpectedly: the page was not "
                       @"opened again")];
  }
  if (_pendingURL.is_valid()) {
    GURL url = _pendingURL;
    _pendingURL = GURL();
    [self navigateToURL:url];
  }
  [[VIUpdate sharedUpdate] start];
}

- (void)saveTabsNow {
  if (!_restored) {
    return;
  }
  NSMutableArray* saved = [NSMutableArray array];
  for (VITab* tab in _tabs) {
    NSString* url = tab.ntp || [tab.url isEqualToString:@"about:blank"]
                        ? @""
                        : tab.url ?: @"";
    [saved addObject:@{@"url" : url, @"title" : tab.title ?: @""}];
  }
  NSUInteger selected = [_tabs indexOfObject:_selected];
  [[VIStore sharedStore] saveTabs:saved
                         selected:selected == NSNotFound ? 0 : selected];
}

- (void)saveTabsSoon {
  if (_saveScheduled) {
    return;
  }
  _saveScheduled = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   self->_saveScheduled = NO;
                   [self saveTabsNow];
                 });
}

// --- Navigation -------------------------------------------------------------

- (void)navigateToURL:(const GURL&)url {
  VITab* tab = _selected;
  if (!tab || !url.is_valid()) {
    return;
  }
  if (tab.shell) {
    tab.shell->LoadURL(AddressToLoad(url));
    tab.ntp = NO;
  } else {
    tab.fromNTP = tab.ntp;
    tab.ntp = NO;
    tab.url = SpecOf(url);
    [self makeShellForTab:tab url:url];
  }
  [self showSelected];
}

- (NSString*)addressFromText:(NSString*)text {
  if (!LooksLikeAddress(text)) {
    return nil;
  }
  const GURL url = URLForText(text);
  return url.is_valid() && url.SchemeIsHTTPOrHTTPS()
             ? base::SysUTF8ToNSString(url.spec())
             : nil;
}

- (void)navigateToText:(NSString*)text {
  if (!text.length) {
    return;
  }
  const GURL url = URLForText(text);
  if (LooksLikeAddress(text) &&
      [text rangeOfString:@"://"].location == NSNotFound) {
    // (By http, if https is not answered.)
    venetium::SetTypedAddress(AddressToLoad(url));
  }
  [self navigateToURL:url];
}

- (void)openURL:(const GURL&)url {
  if (!_restored) {
    _pendingURL = url;
    return;
  }
  [self hideTabSwitcher];
  [self navigateToURL:url];
}

- (void)openInNewTab:(const GURL&)url {
  VITab* tab = [[VITab alloc] init];
  tab.url = SpecOf(url);
  tab.title = DisplayURL(tab.url);
  NSUInteger at = _selected ? [_tabs indexOfObject:_selected] + 1 : 0;
  [_tabs insertObject:tab atIndex:MIN(at, _tabs.count)];
  [self tabsChanged];
  [self showNotice:L(@"Opened in a new tab")];
}

- (VITab*)openTab:(const GURL&)url select:(BOOL)select at:(NSInteger)index {
  if (!url.is_valid() || !_restored) {
    return nil;
  }
  VITab* tab = [[VITab alloc] init];
  tab.url = SpecOf(url);
  tab.title = DisplayURL(tab.url);
  NSUInteger at = index >= 0  ? static_cast<NSUInteger>(index)
                  : _selected ? [_tabs indexOfObject:_selected] + 1
                              : _tabs.count;
  [_tabs insertObject:tab atIndex:MIN(at, _tabs.count)];
  [self makeShellForTab:tab url:url];
  if (select) {
    [self hideTabSwitcher];
    [self selectTab:tab];
  } else {
    tab.lastShown = [NSDate timeIntervalSinceReferenceDate];
    [self discardIfNeeded];
    [self tabsChanged];
  }
  return tab.shell ? tab : nil;
}

- (void)moveTab:(VITab*)tab to:(NSUInteger)index {
  const NSUInteger from = [_tabs indexOfObject:tab];
  if (from == NSNotFound) {
    return;
  }
  [_tabs removeObjectAtIndex:from];
  [_tabs insertObject:tab atIndex:MIN(index, _tabs.count)];
  [self tabsChanged];
}

- (VITab*)tabOfContents:(content::WebContents*)contents {
  for (VITab* tab in _tabs) {
    if (tab.shell && tab.shell->web_contents() == contents) {
      return tab;
    }
  }
  return nil;
}

- (void)openInNewTabAndSelect:(NSString*)url {
  [self hideTabSwitcher];
  VITab* tab = [[VITab alloc] init];
  tab.ntp = YES;
  NSUInteger at = _selected ? [_tabs indexOfObject:_selected] + 1 : 0;
  [_tabs insertObject:tab atIndex:MIN(at, _tabs.count)];
  [self selectTab:tab];
  [self navigateToText:url];
}

- (void)goBack {
  [self cancelEditing];
  VITab* tab = _selected;
  if (tab.ntp) {
    if ([self canGoBackIn:tab]) {
      tab.ntp = NO;
      [self showSelected];
    }
    return;
  }
  if (tab.canGoBack && tab.shell) {
    tab.shell->GoBackOrForward(-1);
  } else if (tab.fromNTP) {
    [self goHome];
  }
}

- (void)goForward {
  [self cancelEditing];
  VITab* tab = _selected;
  if (tab.ntp) {
    if (tab.shell) {
      tab.ntp = NO;
      [self showSelected];
    }
    return;
  }
  if (tab.canGoForward && tab.shell) {
    tab.shell->GoBackOrForward(1);
  }
}

- (void)reloadOrStop {
  [self cancelEditing];
  VITab* tab = _selected;
  if (tab.ntp || !tab.shell) {
    return;
  }
  if (tab.loading) {
    tab.shell->Stop();
  } else {
    tab.shell->Reload();
  }
}

- (void)goHome {
  [self cancelEditing];
  VITab* tab = _selected;
  if (!tab) {
    return;
  }
  if (_finding) {
    [self hideFindBar];
  }
  // (The home page of the settings, else the new tab page.)
  NSString* home = [VIStore sharedStore].homePage;
  if (home.length) {
    [self navigateToText:home];
    return;
  }
  if (tab.ntp) {
    return;
  }
  // (The page as it is left, for its tile.)
  [self keepPictureOf:tab always:YES];
  tab.ntp = YES;
  [self showSelected];
}

// --- The address bar --------------------------------------------------------

- (void)focusAddressBar {
  [_address becomeFirstResponder];
}

- (void)cancelEditing {
  if (_address.isFirstResponder) {
    [_address resignFirstResponder];
  } else if (_editing) {
    [self endEditing];
  }
}

- (void)textFieldDidBeginEditing:(UITextField*)field {
  if (field != _address || _editing) {
    return;
  }
  _editing = YES;
  _typed = NO;
  [self showToolbarAnimated:YES];
  [_connectedAhead removeAllObjects];
  VITab* tab = _selected;
  // (A search's page: the words, to be changed.)
  NSString* text =
      tab.ntp || [tab.url isEqualToString:@"about:blank"] ? @"" : tab.url;
  if (NSString* query = tab.secure && text.length
                            ? [[VIStore sharedStore] searchQueryOfURL:text]
                            : nil) {
    text = query;
  }
  _address.text = text;
  [self addressChanged];
  _shade.hidden = NO;
  [UIView animateWithDuration:0.15
                   animations:^{
                     self->_shade.alpha = 0.5;
                     [self layout];
                   }];
  [self refreshChrome];
  // (Selected once the field has taken the text in.)
  dispatch_async(dispatch_get_main_queue(), ^{
    [self->_address selectAll:nil];
  });
}

- (void)textFieldDidEndEditing:(UITextField*)field {
  if (field == _address && !_keyboardPutAway) {
    [self endEditing];
  }
}

- (void)endEditing {
  _editing = NO;
  [self letToolbarSlide];
  [UIView animateWithDuration:0.15
      animations:^{
        self->_shade.alpha = 0;
        [self layout];
      }
      completion:^(BOOL) {
        self->_shade.hidden = !self->_editing;
      }];
  [self refreshChrome];
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
  if (field == _findText) {
    [self findNext];
    return NO;
  }
  NSString* text = Trimmed(_address.text);
  if (!text.length) {
    return NO;
  }
  [self cancelEditing];
  [self navigateToText:text];
  return NO;
}

// A connection to |url|'s server, begun before the page is asked for: through a
// VPN on an iPhone 4 one takes 1 to 3.5 s.
- (void)connectAhead:(const GURL&)url {
  content::BrowserContext* context = [self browserContext];
  if (!context || !url.SchemeIsHTTPOrHTTPS()) {
    return;
  }
  NSString* server = base::SysUTF8ToNSString(url::SchemeHostPort(url).Serialize());
  if (!_connectedAhead) {
    _connectedAhead = [[NSMutableSet alloc] init];
  }
  if (_connectedAhead.count >= kMostConnectedAhead ||
      [_connectedAhead containsObject:server]) {
    return;
  }
  [_connectedAhead addObject:server];
  context->GetDefaultStoragePartition()->GetNetworkContext()->PreconnectSockets(
      /*num_streams=*/1, url.GetWithEmptyPath(),
      network::mojom::CredentialsMode::kInclude,
      net::NetworkAnonymizationKey::CreateSameSite(net::SchemefulSite(url)),
      /*network_restrictions_id=*/std::nullopt,
      net::MutableNetworkTrafficAnnotationTag(),
      /*keepalive_config=*/std::nullopt, mojo::NullRemote());
}

// While one types, a connection to where the letters lead: to a page of the
// history or a bookmark whose address they begin, else to the search engine.
// (An address that is not known yet may be half of another: nothing is done for
// it.)
- (void)addressTyped {
  _typed = YES;
  [self addressChanged];
  NSString* text = [Trimmed(_address.text) lowercaseString];
  if (text.length < 2) {
    return;
  }
  for (NSDictionary* item in _suggestionItems) {
    if ([item objectForKey:@"known"] &&
        [[item objectForKey:@"detail"] hasPrefix:text]) {
      [self connectAhead:GURL(base::SysNSStringToUTF8(
                             [item objectForKey:@"go"]))];
      return;
    }
  }
  if (!LooksLikeAddress(text)) {
    [self connectAhead:URLForText(text)];
  }
}

// A suggestion: {icon, or site: an address whose site's icon it has; title;
// detail; and go: an address, or typed: a text; known: it is from the history
// or the bookmarks}. Before one types, the sites visited most (which are on the
// new tab page as tiles, under this).
- (void)addressChanged {
  NSString* text = _typed ? Trimmed(_address.text) : @"";
  NSMutableArray* items = [NSMutableArray array];
  if (text.length) {
    NSString* engine = [[VIStore searchEngineNames]
        objectAtIndex:[VIStore sharedStore].searchEngine];
    NSDictionary* search = @{
      @"icon" : [NSNumber numberWithInteger:VIIconSearch],
      @"title" : text,
      @"detail" : [NSString stringWithFormat:L(@"%@ search"), engine],
      @"go" : [[VIStore sharedStore] searchURLForQuery:text],
    };
    if (LooksLikeAddress(text)) {
      [items addObject:@{
        @"icon" : [NSNumber numberWithInteger:VIIconGlobe],
        @"title" : text,
        @"detail" : L(@"Go to address"),
        @"typed" : text,
      }];
    }
    [items addObject:search];
  }
  VIStore* store = [VIStore sharedStore];
  NSArray* pages = text.length     ? [store pagesMatching:text limit:6]
                   : _selected.ntp ? @[]
                                   : [store mostVisited:6];
  for (VIPage* page in pages) {
    [items addObject:@{
      @"site" : page.url,
      @"title" : [page displayTitle],
      @"detail" : DisplayURL(page.url),
      @"go" : page.url,
      @"known" : @YES,
    }];
  }
  _suggestionItems = items;
  [_suggestions reloadData];
  [_suggestions setContentOffset:CGPointZero animated:NO];
  [self layoutSuggestions];
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return _suggestionItems.count;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell =
      [table dequeueReusableCellWithIdentifier:@"suggestion"];
  if (!cell) {
    cell = [[VISuggestionCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                   reuseIdentifier:@"suggestion"];
  }
  VIPalette* palette = [VIPalette current];
  NSDictionary* item = [_suggestionItems objectAtIndex:path.row];
  NSString* site = [item objectForKey:@"site"];
  cell.backgroundColor = palette.menu;
  cell.contentView.backgroundColor = palette.menu;
  cell.textLabel.backgroundColor = [UIColor clearColor];
  cell.detailTextLabel.backgroundColor = [UIColor clearColor];
  cell.textLabel.textColor = palette.text;
  cell.textLabel.font = [UIFont systemFontOfSize:16];
  cell.textLabel.text = [item objectForKey:@"title"];
  cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
  cell.detailTextLabel.textColor = site ? palette.link : palette.secondaryText;
  // (What was typed is bold where it is in an address.)
  NSString* detail = [item objectForKey:@"detail"];
  NSString* typed = _typed ? Trimmed(_address.text) : @"";
  const NSRange found = site && typed.length
                            ? [detail rangeOfString:typed
                                            options:NSCaseInsensitiveSearch]
                            : NSMakeRange(NSNotFound, 0);
  SetMarkedText(cell.detailTextLabel, detail, found,
                [UIFont boldSystemFontOfSize:13], palette.link);
  cell.imageView.image =
      site
          ? [[VISiteIcons sharedIcons] iconOf:site size:16]
          : VIIconImage(
                static_cast<VIIcon>([[item objectForKey:@"icon"] integerValue]),
                16, palette.fieldIcon);
  UIView* selection = [[UIView alloc] init];
  selection.backgroundColor = palette.highlight;
  cell.selectedBackgroundView = selection;
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  NSDictionary* item = [_suggestionItems objectAtIndex:path.row];
  [table deselectRowAtIndexPath:path animated:NO];
  [self cancelEditing];
  if (NSString* typed = [item objectForKey:@"typed"]) {
    [self navigateToText:typed];
    return;
  }
  [self navigateToURL:GURL(base::SysNSStringToUTF8([item objectForKey:@"go"]))];
}

// The scroll views' delegate: the suggestions', and a page's (its
// WebContents' view, which does not scroll itself: RenderWidgetHostViewIOS
// tells of the user's scrolls with the calls below, and with
// pageView:controlsShown: how much of the toolbar the page's last frame leaves
// room for).
- (BOOL)isSelectedPage:(UIScrollView*)scrollView {
  return _selected.shell && !_selected.ntp &&
         PageView(_selected.shell) == scrollView;
}

- (void)scrollViewWillBeginDragging:(UIScrollView*)scrollView {
  if (scrollView == _suggestions) {
    // The keyboard makes room for them, and what is typed stays.
    _keyboardPutAway = YES;
    [_address resignFirstResponder];
    _keyboardPutAway = NO;
  } else if ([self isSelectedPage:scrollView]) {
    _pageDragging = YES;
    _toolbarHeldUntil = 0;
  }
}

- (void)scrollViewWillEndDragging:(UIScrollView*)scrollView
                     withVelocity:(CGPoint)velocity
              targetContentOffset:(inout CGPoint*)targetContentOffset {
}

- (void)scrollViewDidEndDragging:(UIScrollView*)scrollView
                  willDecelerate:(BOOL)decelerate {
  if ([self isSelectedPage:scrollView]) {
    _pageDragging = NO;
    [self toolbarFollowsPage];
  }
}

- (void)pageView:(UIScrollView*)scrollView controlsShown:(CGFloat)shown {
  if ([self isSelectedPage:scrollView]) {
    _toolbarAsked = shown;
    [self toolbarFollowsPage];
  }
}

// The toolbar as the page has it: it slides with the page under the finger, and
// the page's compositor sends it the rest of its way once the finger is off.
- (void)toolbarFollowsPage {
  if (isnan(_toolbarAsked) || _editing || _finding || ![self toolbarSlides] ||
      CFAbsoluteTimeGetCurrent() < _toolbarHeldUntil) {
    return;
  }
  if (_toolbarShown != _toolbarAsked) {
    _toolbarShown = _toolbarAsked;
    [self placeToolbar];
  }
  if (!_pageDragging && (_toolbarShown == 0 || _toolbarShown == 1)) {
    [self setPageBesideToolbar:_toolbarShown == 1];
  }
}

// Whether the page is laid out in the room beside the toolbar, or in the whole
// of its view. While the toolbar slides neither changes, only what the page's
// compositor shows of it: a page is not laid out in the middle of a scroll.
- (void)setPageBesideToolbar:(BOOL)beside {
  content::Shell* shell = _selected.shell;
  if (shell && shell->controls_shrink_page() != beside) {
    shell->set_controls_shrink_page(beside);
    [self layOutPage];
  }
}

// The page is told its size, if that is another now: at once, with the change
// itself.
- (void)layOutPage {
  if (!_selected.shell) {
    return;
  }
  for (UIView* view in PageView(_selected.shell).subviews) {
    [view setNeedsLayout];
    [view layoutIfNeeded];
  }
}

// The toolbar shown, however far the page is scrolled, and the page told so.
- (void)showToolbarAnimated:(BOOL)animated {
  _toolbarAsked = NAN;
  _toolbarHeldUntil = CFAbsoluteTimeGetCurrent() + kToolbarHeld;
  if ([self toolbarSlides] && _selected.shell) {
    // (It stays while one types an address, or looks for words in the page.)
    _selected.shell->web_contents()->UpdateBrowserControlsState(
        _editing || _finding ? cc::BrowserControlsState::kShown
                             : cc::BrowserControlsState::kBoth,
        cc::BrowserControlsState::kShown, /*animate=*/false, std::nullopt);
    [self setPageBesideToolbar:YES];
    // (What the page says meanwhile holds after all: a finger may be on it.)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 static_cast<int64_t>((kToolbarHeld + 0.05) *
                                                      NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     [self toolbarFollowsPage];
                   });
  }
  if (_toolbarShown == 1) {
    return;
  }
  _toolbarShown = 1;
  if (!self.isViewLoaded) {
    return;
  }
  if (!animated) {
    [self placeToolbar];
    return;
  }
  [UIView animateWithDuration:0.2
                   animations:^{
                     [self placeToolbar];
                   }];
}

// Typing, or looking for words, is over: the toolbar may go again.
- (void)letToolbarSlide {
  if ([self toolbarSlides] && _selected.shell) {
    _selected.shell->web_contents()->UpdateBrowserControlsState(
        cc::BrowserControlsState::kBoth, cc::BrowserControlsState::kBoth,
        /*animate=*/false, std::nullopt);
  }
}

- (void)keyboardWillShow:(NSNotification*)notification {
  CGRect frame = [[notification.userInfo
      objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
  frame = [self.view convertRect:frame fromView:nil];
  _keyboardHeight =
      MAX(0, CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(frame));
  [self layoutWithKeyboard:notification];
}

- (void)keyboardWillHide:(NSNotification*)notification {
  _keyboardHeight = 0;
  [self layoutWithKeyboard:notification];
}

// (With the keyboard's own animation: a toolbar at the bottom rides on it.)
- (void)layoutWithKeyboard:(NSNotification*)notification {
  NSTimeInterval duration = [[notification.userInfo
      objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
  if (duration <= 0 || ![VIStore sharedStore].toolbarAtBottom) {
    [self layout];
    return;
  }
  [UIView animateWithDuration:duration
                   animations:^{
                     [self layout];
                   }];
}

// --- Find in page -----------------------------------------------------------

- (void)showFindBar {
  VITab* tab = _selected;
  if (tab.ntp || !tab.shell) {
    return;
  }
  _finding = YES;
  [self showToolbarAnimated:YES];
  _findBar.hidden = NO;
  _findCount.text = @"";
  [self.view bringSubviewToFront:_findBar];
  [_findText becomeFirstResponder];
  [self findChanged];
}

- (void)hideFindBar {
  _finding = NO;
  [self letToolbarSlide];
  _findBar.hidden = YES;
  [_findText resignFirstResponder];
  if (_selected.shell) {
    _selected.shell->web_contents()->StopFinding(
        content::STOP_FIND_ACTION_CLEAR_SELECTION);
  }
}

- (void)find:(BOOL)forward newSession:(BOOL)newSession {
  content::WebContents* contents =
      _selected.shell ? _selected.shell->web_contents() : nullptr;
  if (!contents) {
    return;
  }
  NSString* text = _findText.text;
  if (!text.length) {
    contents->StopFinding(content::STOP_FIND_ACTION_CLEAR_SELECTION);
    _findCount.text = @"";
    [self layoutFindBar];
    return;
  }
  auto options = blink::mojom::FindOptions::New();
  options->forward = forward;
  options->new_session = newSession;
  options->find_match = true;
  contents->Find(++_findRequest, base::SysNSStringToUTF16(text),
                 std::move(options), /*skip_delay=*/false);
}

- (void)findChanged {
  [self find:YES newSession:YES];
}

- (void)findNext {
  [self find:YES newSession:NO];
}

- (void)findPrevious {
  [self find:NO newSession:NO];
}

- (void)findReplyForShell:(content::Shell*)shell
                  matches:(int)matches
                   active:(int)active {
  if (!_finding || _selected.shell != shell) {
    return;
  }
  _findCount.text = [NSString stringWithFormat:@"%d/%d", matches ? active : 0,
                                               matches];
  [self layoutFindBar];
}

// --- The menu and what it opens ---------------------------------------------

- (void)showMenu {
  [self cancelEditing];
  [VIMenu showInView:self.view
              anchor:[self.view convertRect:_menu.frame fromView:_toolbar]
             browser:self];
}

- (CGRect)menuButtonFrame {
  return [self.view convertRect:_menu.frame fromView:_toolbar];
}

- (void)showContextMenuAt:(CGPoint)point
                   ofView:(UIView*)view
                    title:(NSString*)title
                 commands:(NSArray*)commands
                   chosen:(void (^)(NSUInteger index))chosen {
  // (A page of a tab that is not shown, or under a list, has nowhere to show
  // one.)
  UIView* root = self.view;
  if (!root.window || ![view isDescendantOfView:root] || !commands.count) {
    return;
  }
  CGRect area = root.bounds;
  const CGFloat top = VIStatusBarInset(root);
  area.origin.y += top;
  area.size.height -= top + _keyboardHeight;
  [VIContextMenu showInView:root
                      point:[root convertPoint:point fromView:view]
                       area:area
                      title:title
                   commands:commands
                     chosen:chosen];
}

- (BOOL)isBookmarked {
  VITab* tab = _selected;
  return !tab.ntp && [[VIStore sharedStore] isBookmarked:tab.url];
}

- (void)toggleBookmark {
  VITab* tab = _selected;
  if (tab.ntp || !tab.url.length) {
    return;
  }
  VIStore* store = [VIStore sharedStore];
  if ([store isBookmarked:tab.url]) {
    [store removeBookmark:tab.url];
    [self showNotice:L(@"Bookmark removed")];
  } else {
    [store addBookmark:tab.url title:tab.title];
    [self showNotice:L(@"Bookmarked")];
  }
  [self refreshAddress];
}

- (BOOL)isDesktopSite {
  VITab* tab = _selected;
  if (tab.ntp || !tab.shell) {
    return [VIStore sharedStore].desktopByDefault;
  }
  return [[VIStore sharedStore]
      desktopForSite:DomainOf(
                         tab.shell->web_contents()->GetLastCommittedURL())];
}

- (void)toggleDesktopSite {
  VITab* tab = _selected;
  if (tab.ntp || !tab.shell) {
    return;
  }
  content::WebContents* contents = tab.shell->web_contents();
  GURL url = contents->GetLastCommittedURL();
  NSString* site = DomainOf(url);
  BOOL desktop = ![[VIStore sharedStore] desktopForSite:site];
  [[VIStore sharedStore] setDesktop:desktop forSite:site];
  content::NavigationController& controller = contents->GetController();
  content::NavigationEntry* entry = controller.GetLastCommittedEntry();
  if (!entry || entry->IsInitialEntry()) {
    return;
  }
  entry->SetIsOverridingUserAgent(desktop);
  GURL phones = desktop ? url : PhonesAddress(url);
  if (phones != url) {
    content::NavigationController::LoadURLParams params(phones);
    params.should_replace_current_entry = true;
    params.transition_type = ui::PAGE_TRANSITION_RELOAD;
    controller.LoadURLWithParams(params);
    return;
  }
  // The address asked for at first, as Chrome for Android does: the one a site
  // sent on from is where it chooses between its pages.
  controller.LoadOriginalRequestURL();
}

- (void)applyAdBlockSettings {
  VIStore* store = [VIStore sharedStore];
  std::set<std::string> sites;
  for (NSString* host in [store adsAllowedHosts]) {
    sites.insert(base::SysNSStringToUTF8(host));
  }
  venetium::AdBlock::Get()->SetEnabled(store.adBlock);
  venetium::AdBlock::Get()->SetAllowedSites(std::move(sites));
}

- (BOOL)isAdBlockOn {
  VITab* tab = _selected;
  if (tab.ntp || !tab.shell) {
    return [VIStore sharedStore].adBlock;
  }
  return [[VIStore sharedStore]
      adBlockForHost:SiteOf(tab.shell->web_contents()->GetLastCommittedURL())];
}

- (void)toggleAdBlockForSite {
  VITab* tab = _selected;
  if (tab.ntp || !tab.shell) {
    return;
  }
  VIStore* store = [VIStore sharedStore];
  NSString* site = SiteOf(tab.shell->web_contents()->GetLastCommittedURL());
  BOOL block = ![self isAdBlockOn];
  if (block && !store.adBlock) {
    // (Turned on for a site while off for all: on for all, the others'
    // choices kept.)
    store.adBlock = YES;
  }
  [store setAdBlock:block forHost:site];
  [self applyAdBlockSettings];
  [self showNotice:block ? L(@"Ads blocked on this site")
                         : L(@"Ads allowed on this site")];
  tab.shell->Reload();
}

- (void)share:(UIView*)from {
  VITab* tab = _selected;
  if (tab.ntp || !tab.url.length) {
    return;
  }
  NSURL* url = [NSURL URLWithString:tab.url];
  Class activityClass = NSClassFromString(@"UIActivityViewController");
  if (!activityClass || !url) {
    [UIPasteboard generalPasteboard].string = tab.url;
    [self showNotice:L(@"Link copied")];
    return;
  }
  UIViewController* activity =
      [[activityClass alloc] initWithActivityItems:@[ url ]
                             applicationActivities:nil];
  CGRect anchor = [self.view convertRect:_menu.frame fromView:_toolbar];
  if ([[UIDevice currentDevice] userInterfaceIdiom] ==
      UIUserInterfaceIdiomPad) {
    if ([activity respondsToSelector:@selector(popoverPresentationController)]) {
      activity.modalPresentationStyle = UIModalPresentationPopover;
      activity.popoverPresentationController.sourceView = self.view;
      activity.popoverPresentationController.sourceRect = anchor;
      [self presentViewController:activity animated:YES completion:nil];
    } else {
      static UIPopoverController* popover;
      popover = [[UIPopoverController alloc]
          initWithContentViewController:activity];
      [popover presentPopoverFromRect:anchor
                               inView:self.view
             permittedArrowDirections:UIPopoverArrowDirectionAny
                             animated:YES];
    }
    return;
  }
  [self presentViewController:activity animated:YES completion:nil];
}

- (void)present:(UIViewController*)controller {
  if ([[UIDevice currentDevice] userInterfaceIdiom] ==
      UIUserInterfaceIdiomPad) {
    controller.modalPresentationStyle = UIModalPresentationFormSheet;
  }
  [self presentViewController:controller animated:YES completion:nil];
}

- (void)showHistory {
  [self present:VIHistoryList(self)];
}

- (void)showBookmarks {
  [self present:VIBookmarksList(self)];
}

- (void)showSettings {
  [self present:VISettings(self)];
}

- (void)showRecentTabs {
  [self present:VIRecentTabsList(self)];
}

- (void)showClearBrowsingData {
  [self present:VIClearBrowsingData(self)];
}

- (void)showAbout {
  [self present:VIAbout(self)];
}

- (void)showLog {
  [self present:VILog(self)];
}

- (void)showDownloads {
  [self present:VIDownloadsListOf(self)];
}

- (void)showExtension:(NSString*)name {
  if (VIHasExtensions()) {
    [self present:VIInNavigation(VIExtensionPage(name, /*own=*/YES))];
  }
}

- (void)showExtensions {
  if (VIHasExtensions()) {
    [self present:VIInNavigation(VIExtensionsList(/*own=*/YES))];
  }
}

// A list's page in a new tab ("Recent tabs" reopens a tab so).
- (void)openRecentTab:(NSString*)url {
  [[VIStore sharedStore] removeRecentlyClosed:url];
  [self openInNewTabAndSelect:url];
}

- (void)applyToolbarSettings {
  [self showToolbarAnimated:NO];
  if (self.isViewLoaded) {
    [self layout];
  }
}

// JavaScript and images (vi_site_settings.h): the pages' preferences again.
- (void)applySiteSettings {
  for (VITab* tab in _tabs) {
    if (tab.shell) {
      tab.shell->web_contents()->OnWebPreferencesChanged();
    }
  }
}

- (void)applyPageZoom {
  content::BrowserContext* context = [self browserContext];
  if (!context) {
    return;
  }
  content::HostZoomMap::GetDefaultForBrowserContext(context)
      ->SetDefaultZoomLevel(blink::ZoomFactorToZoomLevel(
          [VIStore sharedStore].pageZoom / 100.0));
}

// The interface's language changed (vi_strings.h): its words, and what
// pages are told of it.
- (void)applyLanguage {
  std::string languages = venetium::AcceptLanguages();
  if (content::BrowserContext* context = [self browserContext]) {
    context->GetDefaultStoragePartition()->GetNetworkContext()
        ->SetAcceptLanguage(languages);
  }
  for (VITab* tab in _tabs) {
    if (tab.shell) {
      content::WebContents* contents = tab.shell->web_contents();
      contents->GetMutableRendererPrefs()->accept_languages = languages;
      contents->SyncRendererPrefs();
    }
  }
  [self applyTheme];
  [self refreshTab:_selected];
  [self tabsChanged];
}

- (void)showTabSwitcher {
  if (_stack) {
    [self hideTabSwitcher];
    return;
  }
  [self cancelEditing];
  _stack = [[VITabStack alloc] initWithBrowser:self];
  [self captureThumbnailOf:_selected];
  _stack.frame = self.view.bounds;
  _stack.alpha = 0;
  [self.view addSubview:_stack];
  [_stack reload];
  [UIView animateWithDuration:0.2
                   animations:^{
                     self->_stack.alpha = 1;
                   }];
}

- (void)hideTabSwitcher {
  if (!_stack) {
    return;
  }
  VITabStack* stack = _stack;
  _stack = nil;
  [UIView animateWithDuration:0.15
      animations:^{
        stack.alpha = 0;
      }
      completion:^(BOOL) {
        [stack removeFromSuperview];
      }];
}

- (void)clearSiteDataAndCache {
  [self clearHistory:NO siteData:YES cache:YES];
}

- (void)clearHistory:(BOOL)history siteData:(BOOL)siteData cache:(BOOL)cache {
  if (history) {
    [[VIStore sharedStore] clearHistory];
    [[VIStore sharedStore] clearRecentlyClosed];
    // (The files stay.)
    [[VIDownloads sharedDownloads] removeDone];
    [[VISiteIcons sharedIcons] clear];
    [_ntp reload];
  }
  content::BrowserContext* context = [self browserContext];
  if (context && (history || siteData)) {
    // (What the network keeps of the sites that were visited: which servers
    // their pages connected to, which speak HTTP/2, which take https only.)
    context->GetDefaultStoragePartition()->GetNetworkContext()
        ->ClearNetworkingHistoryBetween(base::Time(), base::Time::Max(),
                                        base::DoNothing());
  }
  if (!context || (!siteData && !cache)) {
    return;
  }
  // (Cookies and what sites keep, and the HTTP cache: the storage
  // partition's, but its cache, and the cache.)
  content::BrowsingDataRemover::DataType types = 0;
  if (siteData) {
    types |= content::BrowsingDataRemover::DATA_TYPE_ON_STORAGE_PARTITION &
             ~content::BrowsingDataRemover::DATA_TYPE_CACHE;
  }
  if (cache) {
    types |= content::BrowsingDataRemover::DATA_TYPE_CACHE;
    // (And the pages' fonts, unpacked: vi_main.cc.)
    const base::FilePath fonts =
        base::CommandLine::ForCurrentProcess()->GetSwitchValuePath(
            "kept-web-fonts");
    if (!fonts.empty()) {
      base::ThreadPool::PostTask(
          FROM_HERE, {base::MayBlock()},
          base::BindOnce(
              [](const base::FilePath& path) {
                base::DeletePathRecursively(path);
                base::CreateDirectory(path);
              },
              fonts));
    }
  }
  context->GetBrowsingDataRemover()->Remove(
      base::Time(), base::Time::Max(), types,
      content::BrowsingDataRemover::ORIGIN_TYPE_UNPROTECTED_WEB);
}

- (void)showNotice:(NSString*)text {
  _noticeText.text = text;
  [self.view bringSubviewToFront:_notice];
  [UIView animateWithDuration:0.2
                   animations:^{
                     self->_notice.alpha = 1;
                   }];
  static int serial = 0;
  int mine = ++serial;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   if (mine == serial) {
                     [UIView animateWithDuration:0.3
                                      animations:^{
                                        self->_notice.alpha = 0;
                                      }];
                   }
                 });
}

- (void)performCommand:(NSString*)name {
  if ([name isEqualToString:@"dismiss"]) {
    for (UIView* view in [self.view.subviews copy]) {
      if ([view isKindOfClass:[VIMenu class]]) {
        [view removeFromSuperview];
      }
    }
    VIClosePopup();
    [self hideTabSwitcher];
    [self hideFindBar];
    [self cancelEditing];
    if (self.presentedViewController) {
      [self dismissViewControllerAnimated:NO completion:nil];
    }
    return;
  }
  NSDictionary* commands = @{
    @"menu" : @"showMenu",
    @"tabs" : @"showTabSwitcher",
    @"newtab" : @"newTab",
    @"home" : @"goHome",
    @"back" : @"goBack",
    @"forward" : @"goForward",
    @"history" : @"showHistory",
    @"bookmarks" : @"showBookmarks",
    @"settings" : @"showSettings",
    @"find" : @"showFindBar",
    @"bookmark" : @"toggleBookmark",
    @"desktop" : @"toggleDesktopSite",
    @"adblock" : @"toggleAdBlockForSite",
    @"address" : @"focusAddressBar",
    @"recent" : @"showRecentTabs",
    @"cleardata" : @"showClearBrowsingData",
    @"about" : @"showAbout",
    @"log" : @"showLog",
    @"downloads" : @"showDownloads",
    @"extensions" : @"showExtensions",
  };
  if ([name isEqualToString:@"alone"]) {
    [self setPageAlone:!_alone];
    return;
  }
  if (VIPerformExtensionsCommand(name)) {
    return;
  }
  if ([name isEqualToString:@"close"]) {
    [self closeTab:_selected];
  } else if ([name hasPrefix:@"type:"]) {
    // (As if typed into the address bar; "enter" is the keyboard's Go.)
    [self focusAddressBar];
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_address.text = [name substringFromIndex:5];
      [self addressTyped];
    });
  } else if ([name hasPrefix:@"bar:"]) {
    // (As a tap on a button of the bar at the page's bottom, or on its cross.)
    VIInfoBar* bar = [_infoBars lastObject];
    NSString* which = [name substringFromIndex:4];
    if ([which isEqualToString:@"close"]) {
      void (^closed)(void) = bar.closed;
      [self hideInfoBar:bar];
      if (closed) {
        closed();
      }
    } else if (bar.tapped &&
               which.integerValue < static_cast<NSInteger>(bar.buttons.count)) {
      bar.tapped(which.integerValue);
    }
  } else if ([name hasPrefix:@"judge:"]) {
    // (What the address bar would make of a text, into the log.)
    NSString* text = [name substringFromIndex:6];
    LOG(WARNING) << "vi: "
                 << (LooksLikeAddress(text) ? "an address: " : "a search: ")
                 << URLForText(text).spec();
  } else if ([name isEqualToString:@"enter"]) {
    if (_editing) {
      [self textFieldShouldReturn:_address];
    }
  } else if ([name isEqualToString:@"keyboard"]) {
    // (The keyboard for the page's field that has the focus: a page's script
    // gives a field the focus, but only a finger the keyboard.)
    content::RenderWidgetHostView* rwhv =
        _selected.shell
            ? _selected.shell->web_contents()->GetRenderWidgetHostView()
            : nullptr;
    UIView* view = rwhv ? rwhv->GetNativeView().Get() : nil;
    [view becomeFirstResponder];
    [view reloadInputViews];
  } else if ([name hasPrefix:@"edit:"] && _selected.shell) {
    // (As the menu of a long press in a field.)
    content::WebContents* page = _selected.shell->web_contents();
    NSString* which = [name substringFromIndex:5];
    if ([which isEqualToString:@"cut"]) {
      page->Cut();
    } else if ([which isEqualToString:@"copy"]) {
      page->Copy();
    } else if ([which isEqualToString:@"paste"]) {
      page->Paste();
    } else if ([which isEqualToString:@"all"]) {
      page->SelectAll();
    }
  } else if ([name isEqualToString:@"fullscreen"]) {
    // (The window laid out as for a page's element gone fullscreen, and
    // back: the page itself is not told.)
    [self setFullscreen:!_fullscreen forShell:_selected.shell];
  } else if ([name isEqualToString:@"bottom"] ||
             [name isEqualToString:@"top"]) {
    // (The toolbar's place, as the settings set it.)
    [VIStore sharedStore].toolbarAtBottom = [name isEqualToString:@"bottom"];
    [self applyToolbarSettings];
  } else if ([name hasPrefix:@"size:"]) {
    // (A phone's look on an iPad: "size:320x460"; "size:" alone ends it.)
    NSArray* sides =
        [[name substringFromIndex:5] componentsSeparatedByString:@"x"];
    static CGSize whole;
    CGSize size = whole;
    if (sides.count == 2) {
      if (VIIsPad()) {
        whole = self.view.bounds.size;
      }
      size = CGSizeMake([[sides objectAtIndex:0] floatValue],
                        [[sides objectAtIndex:1] floatValue]);
    }
    VILookAsPhone(sides.count == 2);
    self.view.bounds = CGRectMake(0, 0, size.width, size.height);
    [self applyTheme];
    [self tabsChanged];
  } else if ([name isEqualToString:@"upright"] ||
             [name isEqualToString:@"free"]) {
    // (As a fullscreen page locks the interface's orientation, and lets go.)
    [self lockOrientations:[name isEqualToString:@"upright"]
                               ? UIInterfaceOrientationMaskPortrait
                               : 0
                  forShell:_selected.shell];
  } else if ([name isEqualToString:@"dark"] ||
             [name isEqualToString:@"light"]) {
    [VIStore sharedStore].darkTheme = [name isEqualToString:@"dark"];
    [self applyTheme];
  } else if ([name isEqualToString:@"flat"] ||
             [name isEqualToString:@"ios6"]) {
    [VIStore sharedStore].flatLook = [name isEqualToString:@"flat"];
    [self applyTheme];
  } else if ([name isEqualToString:@"addsite"]) {
    [_ntp askForSite:nil];
  } else if ([name hasPrefix:@"pin:"]) {
    [_ntp pinText:[name substringFromIndex:4]];
  } else if ([name hasPrefix:@"unpin:"]) {
    [[VIStore sharedStore] unpinSite:[name substringFromIndex:6]];
    [_ntp reload];
  } else if ([name hasPrefix:@"panel:"]) {
    [_ntp showPanel:[[name substringFromIndex:6] intValue]];
  } else if ([name hasPrefix:@"language:"]) {
    // ("language:" alone: the system's.)
    VISetChosenLanguage([name substringFromIndex:9]);
    [self applyLanguage];
  } else if ([name hasPrefix:@"list-scroll:"] ||
             [name hasPrefix:@"list-row:"]) {
    // A presented list's (the settings'...): scrolled to a point, or a row
    // of it chosen ("list-row:SECTION.ROW").
    UIViewController* top = self.presentedViewController;
    if ([top isKindOfClass:[UINavigationController class]]) {
      top = static_cast<UINavigationController*>(top).topViewController;
    }
    if (![top isKindOfClass:[UITableViewController class]]) {
      return;
    }
    UITableView* table = static_cast<UITableViewController*>(top).tableView;
    NSString* argument =
        [name substringFromIndex:[name rangeOfString:@":"].location + 1];
    if ([name hasPrefix:@"list-scroll:"]) {
      [table setContentOffset:CGPointMake(0, argument.floatValue)
                     animated:NO];
      return;
    }
    NSArray* parts = [argument componentsSeparatedByString:@"."];
    if (parts.count == 2) {
      NSIndexPath* path = [NSIndexPath
          indexPathForRow:[[parts objectAtIndex:1] integerValue]
                inSection:[[parts objectAtIndex:0] integerValue]];
      [table.delegate tableView:table didSelectRowAtIndexPath:path];
    }
  } else if (NSString* selector = [commands objectForKey:name]) {
    // (Every one of them takes no argument.)
    SEL command = NSSelectorFromString(selector);
    void (*send)(id, SEL) = reinterpret_cast<void (*)(id, SEL)>(
        [self methodForSelector:command]);
    send(self, command);
  }
}

// --- Fullscreen and the app's life ------------------------------------------

- (void)setFullscreen:(BOOL)fullscreen forShell:(content::Shell*)shell {
  if (_selected.shell != shell) {
    return;
  }
  [self stopWaitingForLock];
  if (_fullscreen == fullscreen && !_alone) {
    return;
  }
  if (_alone) {
    // (It has the screen already, and keeps it afterwards. While a page shows
    // something of its own there, that has its own way back.)
    _leaveAlone.hidden = fullscreen;
    if (!fullscreen && _turnedForLock) {
      [self lockOrientations:0 forShell:_lockShell];
    }
    return;
  }
  // On a phone held upright a player locks the interface to its video's way as
  // soon as it hears that it is fullscreen (YouTube's does, and Blink for a
  // video of its own). The page would get two new sizes one after the other,
  // and lay itself out for both, which takes an iPhone 4S half a second or more
  // each time. So the window waits a moment for the lock.
  if (fullscreen && _selected.wideVideo && !_orientationLock &&
      [UIDevice currentDevice].userInterfaceIdiom ==
          UIUserInterfaceIdiomPhone &&
      UIInterfaceOrientationIsPortrait(
          [UIApplication sharedApplication].statusBarOrientation)) {
    _fullscreenWaits = YES;
    [self performSelector:@selector(goFullscreenWithoutLock)
               withObject:nil
               afterDelay:kWaitForLock];
    return;
  }
  [self showFullscreen:fullscreen];
}

- (void)goFullscreenWithoutLock {
  if (_fullscreenWaits) {
    _fullscreenWaits = NO;
    [self showFullscreen:YES];
  }
}

- (void)stopWaitingForLock {
  if (_fullscreenWaits) {
    _fullscreenWaits = NO;
    [NSObject
        cancelPreviousPerformRequestsWithTarget:self
                                       selector:@selector(goFullscreenWithoutLock)
                                         object:nil];
  }
}

- (void)setPageAlone:(BOOL)alone {
  if (alone == _alone ||
      (alone && (_fullscreen || !_selected.shell || _selected.ntp))) {
    return;
  }
  [self cancelEditing];
  [self hideFindBar];
  [self stopWaitingForLock];
  _alone = alone;
  if (!alone) {
    if (_leaveAlone.hidden && _selected.shell) {
      // (A page that shows something of its own on the screen is told.)
      _selected.shell->web_contents()->ExitFullscreen(true);
    }
    [_leaveAlone removeFromSuperview];
    _leaveAlone = nil;
    [self showFullscreen:NO];
    return;
  }
  [self showFullscreen:YES];
  _leaveAlone = [UIButton buttonWithType:UIButtonTypeCustom];
  [_leaveAlone setImage:VIIconImage(VIIconLeaveFullscreen, 20,
                                    [UIColor whiteColor])
               forState:UIControlStateNormal];
  _leaveAlone.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
  _leaveAlone.layer.cornerRadius = 22;
  _leaveAlone.accessibilityLabel = L(@"Leave full screen");
  [_leaveAlone addTarget:self
                  action:@selector(leaveAloneTapped)
        forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:_leaveAlone];
  [self layoutLeaveAlone];
  // (Seen at first, then hardly in the way of the page.)
  [UIView animateWithDuration:0.6
                        delay:3
                      options:UIViewAnimationOptionAllowUserInteraction
                   animations:^{
                     self->_leaveAlone.alpha = 0.35;
                   }
                   completion:nil];
}

- (void)leaveAloneTapped {
  [self setPageAlone:NO];
}

// In the lower corner, over the keyboard if there is one.
- (void)layoutLeaveAlone {
  const CGSize size = self.view.bounds.size;
  _leaveAlone.frame = CGRectMake(size.width - 44 - 10,
                                 size.height - _keyboardHeight - 44 - 10, 44,
                                 44);
}

// The window with the page alone on the whole screen, or back as it was.
- (void)showFullscreen:(BOOL)fullscreen {
  if (_fullscreen == fullscreen) {
    return;
  }
  UIApplication* application = [UIApplication sharedApplication];
  if (fullscreen) {
    // Where the view is kept out from under the status bar (before iOS
    // 7, and from iOS 7 on for an app linked for an earlier SDK, as
    // Venetium is), UIKit does not give it the bar's strip when the bar
    // hides, nor take the strip back when the bar returns, until the
    // interface next turns: a page in fullscreen had a black strip above
    // it. The view takes the application's frame itself (the screen's
    // without the status bar, in the window's coordinates, whichever way
    // the interface is turned).
    _statusBarApart = self.view.window && !application.statusBarHidden &&
                      VIStatusBarInset(self.view) == 0;
  }
  _fullscreen = fullscreen;
  [application setStatusBarHidden:fullscreen
                    withAnimation:UIStatusBarAnimationFade];
  const BOOL turnsBack = !fullscreen && _turnedForLock;
  if (turnsBack) {
    // The page's lock ends with its fullscreen (the engine says so next). The
    // interface turns back first: one new size for the page here too.
    _pageKeepsSize = YES;
    [self lockOrientations:0 forShell:_lockShell];
  }
  if (_statusBarApart) {
    // (Its bounds and centre, not its frame: turned on its side, the view
    // has a transform, with which a frame is not to be set.)
    UIView* view = self.view;
    CGRect frame = [[UIScreen mainScreen] applicationFrame];
    CGRect unturned = CGRectApplyAffineTransform(
        frame, CGAffineTransformInvert(view.transform));
    view.bounds =
        CGRectMake(0, 0, unturned.size.width, unturned.size.height);
    view.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
  }
  if (turnsBack) {
    _pageKeepsSize = NO;
  }
  [self layout];
  [self showToolbarAnimated:NO];
}

- (void)didEnterBackground {
  // (Whatever ends the app from here on is not its start's doing.)
  [[VIStore sharedStore] endStart];
  [self saveTabsNow];
  if (_selected.shell) {
    _selected.shell->web_contents()->WasHidden();
  }
  // (The engine pauses what plays when it hears that the app is suspended: with a
  // download going on in the background it does not hear that yet.)
  for (VITab* tab in _tabs) {
    content::MediaSession* session =
        tab.shell ? content::MediaSession::GetIfExists(tab.shell->web_contents())
                  : nullptr;
    if (session) {
      session->Suspend(content::MediaSession::SuspendType::kSystem);
    }
  }
  _leftAt = CFAbsoluteTimeGetCurrent();
  [self writeWhatSitesKeep];
}

// Cookies are written half a minute after a site set them, and what its pages
// store 5 s after: too late for an app that iOS stops a moment after it was
// left, and then ends without a word. One who signed in and went to another
// app for the code would have been signed out at the next start.
- (void)writeWhatSitesKeep {
  content::BrowserContext* context = [self browserContext];
  if (!context) {
    return;
  }
  content::StoragePartition* partition = context->GetDefaultStoragePartition();
  partition->Flush();
  ++_writing;
  partition->GetCookieManagerForBrowserProcess()->FlushCookieStore(
      base::BindOnce(^{
        --self->_writing;
      }));
}

- (void)waitUntilWritten {
  // (The answer comes to this thread, whose tasks run meanwhile.)
  base::CurrentThread::ScopedAllowApplicationTasksInNativeNestedLoop allow;
  const CFAbsoluteTime begun = CFAbsoluteTimeGetCurrent();
  while (_writing > 0 && CFAbsoluteTimeGetCurrent() < begun + 2) {
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
  }
  // (Of what the pages store there is no word when it is written.)
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false);
  LOG(WARNING) << "vi: what sites keep is written"
               << (_writing > 0 ? ", or not all of it" : "") << ": "
               << static_cast<int>((CFAbsoluteTimeGetCurrent() - begun) * 1000)
               << " ms";
}

- (BOOL)isAudible {
  for (VITab* tab in _tabs) {
    if (tab.shell && tab.shell->web_contents()->IsCurrentlyAudible()) {
      return YES;
    }
  }
  return NO;
}

- (void)didBecomeActive {
  if (_selected.shell && !_selected.ntp) {
    _selected.shell->web_contents()->WasShown();
  }
  const CFTimeInterval away =
      _leftAt ? CFAbsoluteTimeGetCurrent() - _leftAt : 0;
  if (away > kVeryLongAway && [self browserContext]) {
    // Connections whose other end is gone without a word would each take the
    // next request, and 10 s until that is noticed. (The engine's own clock
    // stands still while the device sleeps: it takes them for new.)
    [self browserContext]
        ->GetDefaultStoragePartition()
        ->GetNetworkContext()
        ->CloseIdleConnections(base::DoNothing());
  }
  // Whoever the page came from has hung up meanwhile: a connection for what is
  // tapped next. (A second later: the engine has to hear of that first.)
  if (away > kLongAway) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
                     [self->_connectedAhead removeAllObjects];
                     if (self->_selected.shell && !self->_selected.ntp) {
                       [self connectAhead:self->_selected.shell->web_contents()
                                              ->GetLastCommittedURL()];
                     }
                   });
  }
  _leftAt = 0;
}

@end
