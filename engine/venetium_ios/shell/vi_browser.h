// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Venetium's interface: that of Chrome for iOS as it was on iOS 6 (2012 and
// 2013). On an iPad the tabs are over the toolbar (vi_tab_strip.mm), which has
// Back, Forward, Reload, Home, the address and the menu; on a phone it has Back,
// the address, the menu and the number of tabs, which leads to them as a stack
// of cards (vi_tab_stack.mm), and the menu has the other buttons as icons. The
// address bar takes words too, which are a search; while one types there are
// suggestions from the bookmarks and the history under it, and on a phone it
// takes the whole toolbar.
//
// content_shell's windows (content::Shell, a WebContents each) are its tabs,
// all in one UIWindow. A tab the user has not looked at for a while has its
// page closed, keeping its address, title and picture, and opened again when
// it is chosen: in a 32-bit process a page is tens of MB of address space.
// One more window, blank and never shown, keeps content_shell from quitting
// when a page closes the last tab's. A tab of no page shows the new tab
// page (vi_new_tab_page.mm).

#ifndef VENETIUM_IOS_SHELL_VI_BROWSER_H_
#define VENETIUM_IOS_SHELL_VI_BROWSER_H_

#import <UIKit/UIKit.h>

class GURL;

namespace content {
class BrowserContext;
class Shell;
class WebContents;
}

@class VIInfoBar;

// What the tab switcher and the menu show of a tab.
@interface VITab : NSObject
@property(nonatomic, assign) content::Shell* shell;
// The address ("" for the new tab page) and title.
@property(nonatomic, copy) NSString* url;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, strong) UIImage* thumbnail;
// The new tab page shows (over the tab's page, if it has one).
@property(nonatomic, assign) BOOL ntp;
// Back from the page's first entry goes to the new tab page.
@property(nonatomic, assign) BOOL fromNTP;
@property(nonatomic, assign) BOOL loading;
@property(nonatomic, assign) BOOL canGoBack;
@property(nonatomic, assign) BOOL canGoForward;
@property(nonatomic, assign) BOOL secure;
// It came over a connection whose certificate is not in order.
@property(nonatomic, assign) BOOL badCertificate;
// The page has the camera or the microphone: a red dot says so wherever the tab
// is shown, and its page is not closed for others' sake.
@property(nonatomic, assign) BOOL capturing;
// The page's last video to say its size is wider than it is high.
@property(nonatomic, assign) BOOL wideVideo;
// A page opened it as a window, and the tab that page was in.
@property(nonatomic, assign) BOOL openedByPage;
@property(nonatomic, weak) VITab* opener;
@property(nonatomic, assign) double progress;
@property(nonatomic, assign) NSTimeInterval lastShown;
- (NSString*)displayTitle;
@end

@interface VIBrowserController : UIViewController

+ (VIBrowserController*)sharedController;

@property(nonatomic, readonly, strong) UIWindow* window;
@property(nonatomic, readonly, strong) NSArray* tabs;
@property(nonatomic, readonly, strong) VITab* selectedTab;

// --- From the platform delegate (vi_platform_delegate.mm) -------------------

// A window content_shell made: a tab (a page's popup, the one a tab asked
// for), or the blank one.
- (void)addShell:(content::Shell*)shell;
// A window that is gone (closed by the browser or by its page).
- (void)removeShell:(content::Shell*)shell;
// Its WebContents' view, URL, title, history or loading changed.
- (void)attachContentsOfShell:(content::Shell*)shell;
- (void)updateShell:(content::Shell*)shell;
- (void)setFullscreen:(BOOL)fullscreen forShell:(content::Shell*)shell;
// The page alone on the whole screen because the user wants it so (the menu's
// "Full screen"), whichever pages follow in the tab, until they leave it by the
// button that is over the page meanwhile.
- (void)setPageAlone:(BOOL)alone;
// Its page has the camera or the microphone, or has neither any more.
- (void)setCapturing:(BOOL)capturing forShell:(content::Shell*)shell;
// A fullscreen page's lock of the interface's orientation (a video's, or
// screen.orientation.lock()): the orientations it allows, a
// UIInterfaceOrientationMask, or 0 to follow the device again.
- (void)lockOrientations:(NSUInteger)orientations
                forShell:(content::Shell*)shell;
- (void)findReplyForShell:(content::Shell*)shell
                  matches:(int)matches
                   active:(int)active;
// What was to be its first page is a download: the tab goes, if it was opened for
// that, or has the new tab page again.
- (void)leaveEmptyPageOfShell:(content::Shell*)shell;

// The engine's profile: null before its first window is there.
- (content::BrowserContext*)browserContext;

// --- From the app (vi_application.mm) and the page's context menu -----------

// An address from outside (venetium://open?url=): the selected tab's.
- (void)openURL:(const GURL&)url;
// "Open in new tab": a tab after the selected one, its page loaded when it
// is chosen.
- (void)openInNewTab:(const GURL&)url;
// A tab for an extension (vi_extensions_ui.mm), its page loaded at once: at
// |index| among the tabs (-1: after the one in front), in front if |select|. Nil
// if there can be none.
- (VITab*)openTab:(const GURL&)url select:(BOOL)select at:(NSInteger)index;
- (void)moveTab:(VITab*)tab to:(NSUInteger)index;
- (VITab*)tabOfContents:(content::WebContents*)contents;
// Where the menu's button is in the controller's view.
- (CGRect)menuButtonFrame;
// The page's menu (VIContextMenu) at |point| of |view|, the page's.
- (void)showContextMenuAt:(CGPoint)point
                   ofView:(UIView*)view
                    title:(NSString*)title
                 commands:(NSArray*)commands
                   chosen:(void (^)(NSUInteger index))chosen;
- (void)didEnterBackground;
// The app is about to end: what sites keep, whose writing didEnterBackground
// begins, is written first (2 s at most).
- (void)waitUntilWritten;
- (void)didBecomeActive;
// Whether a tab's page plays sound.
- (BOOL)isAudible;
// Address space or memory runs short: the tabs behind close their pages.
- (void)discardBackgroundTabs;
// What the page in front holds leaves no room for more: it is closed, as Safari
// does, before the whole app would end; at the second time in a minute for
// good, and its tab is an empty one. loadAfterMemory, when there is room again,
// loads it.
- (void)closeForMemory;
- (void)loadAfterMemory;

// --- From the menu, the tab switcher and the lists --------------------------

- (void)newTab;
- (void)selectTab:(VITab*)tab;
- (void)closeTab:(VITab*)tab;
- (void)closeAllTabs;
- (void)goBack;
- (void)goForward;
- (void)reloadOrStop;
- (void)goHome;
// Text from the address bar or a list: an address, else a search.
- (void)navigateToText:(NSString*)text;
// The web address that |text| is, typed by the user; nil if it is none.
- (NSString*)addressFromText:(NSString*)text;
- (void)toggleBookmark;
- (BOOL)isBookmarked;
- (void)toggleDesktopSite;
- (BOOL)isDesktopSite;
// The ad blocker on the selected tab's site ("Block ads" in the menu), and
// the settings given to it (vi_ad_block.h).
- (void)toggleAdBlockForSite;
- (BOOL)isAdBlockOn;
- (void)applyAdBlockSettings;
- (void)showFindBar;
- (void)share:(UIView*)from;
// Icons for those of the sites |urls| that have none yet (the new tab page's).
- (void)fetchIconsOfSites:(NSArray*)urls;
- (void)showTabSwitcher;
- (void)showHistory;
- (void)showBookmarks;
- (void)showSettings;
- (void)showRecentTabs;
- (void)showClearBrowsingData;
- (void)showAbout;
- (void)showLog;
- (void)showDownloads;
- (void)showExtensions;
- (void)showExtension:(NSString*)name;
// A page of "Recent tabs" in a new tab, which is selected.
- (void)openRecentTab:(NSString*)url;
// An address (or a search) in a new tab, which is selected (the links of
// About Venetium).
- (void)openInNewTabAndSelect:(NSString*)text;
// The black theme on or off: the interface in its new colours.
- (void)applyTheme;
// The settings changed: the toolbar's place and sliding, JavaScript and
// images, the pages' zoom, the interface's language.
- (void)applyToolbarSettings;
- (void)applySiteSettings;
- (void)applyPageZoom;
- (void)applyLanguage;
// Cookies, site data and the cache (BrowsingDataRemover).
- (void)clearSiteDataAndCache;
// "Clear browsing data": the history (and "Recent tabs"), cookies and site
// data, the cache.
- (void)clearHistory:(BOOL)history siteData:(BOOL)siteData cache:(BOOL)cache;
// A short notice at the bottom (as a snackbar).
- (void)showNotice:(NSString*)text;
// A bar over the page's bottom that stays (vi_info_bar.h): the last one shown is
// in front, those before it behind it until it goes. layoutInfoBar: it needs
// another height.
- (void)showInfoBar:(VIInfoBar*)bar;
- (void)hideInfoBar:(VIInfoBar*)bar;
- (void)layoutInfoBar;

// A computer's test (venetium://ui?do=NAME over SSH, vi_application.mm): a
// command of the toolbar or the menu by its name (menu, tabs, newtab, home,
// back, forward, history, bookmarks, settings, find, bookmark, desktop,
// adblock, address, recent, cleardata, about, log, downloads, close, dismiss),
// extensions (their list), extension:ID (what there is to say of one),
// extension-popup:ID, extension-pin:ID, extension-answer:yes (or no: the question before one is
// installed),
// bar:N (the N-th button of the bar at the page's bottom, or bar:close), and
// settings: bottom and top (the toolbar's place), dark and light, language:CODE
// (language: alone for the system's); type:WORDS and enter (the address bar),
// judge:WORDS (whether it takes them for an address, into the log);
// panel:N (the new tab page's); size:WxH (a phone's look on an iPad); upright
// and free (the interface's orientation locked, and not).
- (void)performCommand:(NSString*)name;

@end

#endif  // VENETIUM_IOS_SHELL_VI_BROWSER_H_
