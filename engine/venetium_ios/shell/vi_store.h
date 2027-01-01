// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// What Venetium's interface keeps between runs: its settings (the app's
// defaults), and in Venetium's files (VI_DOCUMENTS, vi_main.cc) the history,
// the bookmarks and the tabs as they were last. Everything on the main
// thread.

#ifndef VENETIUM_IOS_SHELL_VI_STORE_H_
#define VENETIUM_IOS_SHELL_VI_STORE_H_

#import <Foundation/Foundation.h>

// A page of the history or a bookmark.
@interface VIPage : NSObject
@property(nonatomic, copy) NSString* url;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, assign) NSTimeInterval time;
// Visits (the history's).
@property(nonatomic, assign) NSInteger count;
// The title, else the address.
- (NSString*)displayTitle;
@end

@interface VIStore : NSObject

+ (VIStore*)sharedStore;

// --- Settings ---------------------------------------------------------------

// The search engines one may choose, by name, and the one chosen.
+ (NSArray*)searchEngineNames;
@property(nonatomic, assign) NSInteger searchEngine;
// A search of the chosen engine for |query|; and what |url| is a search for, if
// it is such a page of the engine (else nil): the address bar shows that.
- (NSString*)searchURLForQuery:(NSString*)query;
- (NSString*)searchQueryOfURL:(NSString*)url;

// Desktop pages for every site ("Desktop site by default").
@property(nonatomic, assign) BOOL desktopByDefault;
// Whether a site (by its registrable domain) gets its desktop pages: the
// menu's "Desktop site", remembered per site, else the default.
- (BOOL)desktopForSite:(NSString*)site;
- (void)setDesktop:(BOOL)desktop forSite:(NSString*)site;

// The ad blocker (vi_ad_block.h): on for every site unless turned off for
// all ("Block ads" in the settings) or for one (the menu's).
@property(nonatomic, assign) BOOL adBlock;
- (BOOL)adBlockForHost:(NSString*)host;
- (void)setAdBlock:(BOOL)block forHost:(NSString*)host;
- (NSArray*)adsAllowedHosts;

// Sites (registrable domains) whose certificates' errors the user trusts
// always, every subdomain with them (the error page's "Always trust",
// vi_error_page.h). Any thread may read them.
- (NSArray*)certExceptions;
- (void)addCertException:(NSString*)site;
- (void)removeCertException:(NSString*)site;

// The black theme (an AMOLED screen's, as Venetium for Windows 10 Mobile
// has it).
@property(nonatomic, assign) BOOL darkTheme;
// The flat look of Chrome 40 for iOS, not that of iOS 6's (VIFlatLook()).
@property(nonatomic, assign) BOOL flatLook;

// The toolbar at the bottom of the screen ("Address bar at the bottom"), and
// sliding away while a page scrolls down ("Hide the toolbar when
// scrolling"), as Venetium for Windows 10 Mobile has them.
@property(nonatomic, assign) BOOL toolbarAtBottom;
@property(nonatomic, assign) BOOL hideToolbarOnScroll;

// The Home button's page: an address, or "" for the new tab page.
@property(nonatomic, copy) NSString* homePage;

// Pages' zoom in percent (Chrome's "Page zoom"), and the ones one may
// choose.
+ (NSArray*)pageZoomChoices;
@property(nonatomic, assign) NSInteger pageZoom;

// What pages may do (Chrome's site settings): run JavaScript, show images,
// open pop-ups without a tap (blocked by default, as Chrome's). Any thread
// may read them.
@property(nonatomic, assign) BOOL javascriptEnabled;
@property(nonatomic, assign) BOOL imagesEnabled;
@property(nonatomic, assign) BOOL blockPopups;

// Where downloads go, and the folder that is unless another is chosen; and
// whether one is asked about before it begins.
@property(nonatomic, copy) NSString* downloadFolder;
+ (NSString*)defaultDownloadFolder;
@property(nonatomic, assign) BOOL asksBeforeDownload;

// The password manager (vi_passwords.h): whether one is offered to be saved, and
// filled in where its page has loaded; and the sites whose passwords are never
// to be saved.
@property(nonatomic, assign) BOOL offersToSavePasswords;
@property(nonatomic, assign) BOOL fillsInPasswords;
- (NSArray*)sitesWithoutPasswords;
- (void)setSavesPasswords:(BOOL)saves forSite:(NSString*)site;

// The extensions that the menu has a row of its own for, by their ids, in the order
// they were pinned.
- (NSArray*)pinnedExtensions;
- (void)setExtension:(NSString*)name pinned:(BOOL)pinned;

// A newer Venetium (vi_update.h): looked for once a day, and fetched over Wi-Fi
// without a question.
@property(nonatomic, assign) BOOL looksForUpdates;
@property(nonatomic, assign) BOOL fetchesUpdates;

// The path of a file of Venetium's own (vi_main.cc's VI_DOCUMENTS).
+ (NSString*)pathOfFile:(NSString*)name;

// Venetium's log (venetium.log): its path, and its last |bytes|, after the
// beginning of a longer one (how the last run ended is there).
- (NSString*)logPath;
- (NSString*)logTail:(NSUInteger)bytes;

// The engine's own files in Venetium's documents, which vi_main.cc reads at
// start: "jitless", "nogpu", and "flags" (more switches, one a line).
- (BOOL)hasEngineFile:(NSString*)name;
- (void)setEngineFile:(NSString*)name present:(BOOL)present;
- (NSString*)engineFlags;
- (void)setEngineFlags:(NSString*)flags;

// --- History ----------------------------------------------------------------

// A page visited: to the top of the history.
- (void)addVisit:(NSString*)url title:(NSString*)title;
- (void)setTitle:(NSString*)title forURL:(NSString*)url;
// Newest first.
- (NSArray*)history;
- (void)removeFromHistory:(NSString*)url;
- (void)clearHistory;
// The sites that the user put on the new tab page, in the order they came. (They
// stay when the history is cleared, as bookmarks do.)
- (NSArray*)pinnedSites;
- (BOOL)isPinned:(NSString*)url;
- (void)pinSite:(NSString*)url title:(NSString*)title;
- (void)unpinSite:(NSString*)url;
// The new tab page's tiles: those sites, then the pages visited most, one a site;
// and one that is to be among the latter no more, with every page of its site.
- (NSArray*)mostVisited:(NSUInteger)limit;
- (void)hideFromMostVisited:(NSString*)url;

// --- Bookmarks --------------------------------------------------------------

- (BOOL)isBookmarked:(NSString*)url;
- (void)addBookmark:(NSString*)url title:(NSString*)title;
- (void)removeBookmark:(NSString*)url;
// Newest first.
- (NSArray*)bookmarks;

// Pages of the bookmarks and the history whose address or title has
// |text|: bookmarks first.
- (NSArray*)pagesMatching:(NSString*)text limit:(NSUInteger)limit;

// --- Tabs -------------------------------------------------------------------

// The tabs, each {url, title} (an empty url: a new tab page), and which was
// selected.
- (void)saveTabs:(NSArray*)tabs selected:(NSInteger)selected;
- (NSArray*)savedTabs;
- (NSInteger)savedSelectedTab;

// Whether the run before this one ended in its first minute in front (a
// crash, or iOS ending the app for memory): what a page that ends the app
// as it loads does to every run that opens it again. Asked before
// beginStart, which marks this run's start (a file, "starting"); endStart
// takes the mark away: after that minute, or in the background.
- (BOOL)lastRunEndedAtStart;
- (void)beginStart;
- (void)endStart;

// Tabs closed lately (the menu's "Recent tabs"), newest first, as pages.
- (void)addRecentlyClosed:(NSString*)url title:(NSString*)title;
- (void)removeRecentlyClosed:(NSString*)url;
- (NSArray*)recentlyClosed;
- (void)clearRecentlyClosed;

@end

#endif  // VENETIUM_IOS_SHELL_VI_STORE_H_
