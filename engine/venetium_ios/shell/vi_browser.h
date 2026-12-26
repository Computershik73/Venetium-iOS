// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Venetium's interface: Chrome for Android's on a phone, as Venetium for
// Windows 10 Mobile lays Chrome out. A toolbar of Home, the address bar,
// a new tab, the number of tabs (the tab switcher, a grid of cards) and the
// menu (a row of icons, then the commands); the address bar takes the whole
// toolbar while one types, with suggestions from the bookmarks and the
// history under it. iOS has no Back key of a phone's: Back is the
// toolbar's first button, and an iPad's room has Forward and Reload too.
//
// content_shell's windows (content::Shell, a WebContents each) are its tabs,
// all in one UIWindow. A tab the user has not looked at for a while has its
// page closed, keeping its address, title and picture, and opened again when
// it is chosen: in a 32-bit process a page is tens of MB of address space.
// One more window, blank and never shown, keeps content_shell from quitting
// when a page closes the last tab's. A tab of no page shows the new tab
// page: the search box and the sites visited most (native, as Chrome for
// Android's).

#ifndef VENETIUM_IOS_SHELL_VI_BROWSER_H_
#define VENETIUM_IOS_SHELL_VI_BROWSER_H_

#import <UIKit/UIKit.h>

class GURL;

namespace content {
class Shell;
}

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
// The page's last video to say its size is wider than it is high.
@property(nonatomic, assign) BOOL wideVideo;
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
// A fullscreen page's lock of the interface's orientation (a video's, or
// screen.orientation.lock()): the orientations it allows, a
// UIInterfaceOrientationMask, or 0 to follow the device again.
- (void)lockOrientations:(NSUInteger)orientations
                forShell:(content::Shell*)shell;
- (void)findReplyForShell:(content::Shell*)shell
                  matches:(int)matches
                   active:(int)active;

// --- From the app (vi_application.mm) and the page's context menu -----------

// An address from outside (venetium://open?url=): the selected tab's.
- (void)openURL:(const GURL&)url;
// "Open in new tab": a tab after the selected one, its page loaded when it
// is chosen.
- (void)openInNewTab:(const GURL&)url;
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
- (void)showTabSwitcher;
- (void)showHistory;
- (void)showBookmarks;
- (void)showSettings;
- (void)showRecentTabs;
- (void)showClearBrowsingData;
- (void)showAbout;
- (void)showLog;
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

// A computer's test (venetium://ui?do=NAME over SSH, vi_application.mm): a
// command of the toolbar or the menu by its name (menu, tabs, newtab, home,
// back, forward, history, bookmarks, settings, find, bookmark, desktop,
// adblock, address, recent, cleardata, about, log, close, dismiss), and
// settings: bottom and top (the toolbar's place), language:CODE (language:
// alone for the system's).
- (void)performCommand:(NSString*)name;

@end

#endif  // VENETIUM_IOS_SHELL_VI_BROWSER_H_
