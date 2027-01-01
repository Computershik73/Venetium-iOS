// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_store.h"

#include <stdlib.h>
#include <unistd.h>

#include <iterator>

namespace {

// The history keeps this many pages; "Recent tabs" this many tabs.
constexpr NSUInteger kHistoryLimit = 1000;
constexpr NSUInteger kRecentlyClosedLimit = 10;

NSString* const kSearchEngineKey = @"VISearchEngine";
NSString* const kDesktopByDefaultKey = @"VIDesktopByDefault";
NSString* const kDesktopSitesKey = @"VIDesktopSites";
NSString* const kPhoneSitesKey = @"VIPhoneSites";
NSString* const kDarkThemeKey = @"VIDarkTheme";
NSString* const kFlatLookKey = @"VIFlatLook";
NSString* const kAdBlockOffKey = @"VIAdBlockOff";
NSString* const kAdsAllowedHostsKey = @"VIAdsAllowedHosts";
NSString* const kCertExceptionsKey = @"VICertExceptions";
NSString* const kToolbarAtBottomKey = @"VIToolbarAtBottom";
NSString* const kHideToolbarOnScrollKey = @"VIHideToolbarOnScroll";
NSString* const kHomePageKey = @"VIHomePage";
NSString* const kPageZoomKey = @"VIPageZoom";
NSString* const kJavaScriptOffKey = @"VIJavaScriptOff";
NSString* const kImagesOffKey = @"VIImagesOff";
NSString* const kPopupsAllowedKey = @"VIPopupsAllowed";
NSString* const kHiddenTilesKey = @"VIHiddenTiles";
NSString* const kPinnedSitesKey = @"VIPinnedSites";
NSString* const kDownloadFolderKey = @"VIDownloadFolder";
NSString* const kDownloadsNotAskedKey = @"VIDownloadsNotAsked";
NSString* const kPasswordsNotOfferedKey = @"VIPasswordsNotOffered";
NSString* const kPasswordsNotFilledKey = @"VIPasswordsNotFilled";
NSString* const kSitesWithoutPasswordsKey = @"VISitesWithoutPasswords";
NSString* const kPinnedExtensionsKey = @"VIPinnedExtensions";
NSString* const kNoLookForUpdatesKey = @"VINoLookForUpdates";
NSString* const kUpdatesNotFetchedKey = @"VIUpdatesNotFetched";

struct SearchEngine {
  NSString* name;
  NSString* url;  // %@: the query
};

const SearchEngine kSearchEngines[] = {
    {@"Google", @"https://www.google.com/search?q=%@"},
    {@"Яндекс", @"https://yandex.ru/search/?text=%@"},
    {@"DuckDuckGo", @"https://duckduckgo.com/?q=%@"},
    {@"Bing", @"https://www.bing.com/search?q=%@"},
};

// Venetium's documents (vi_main.cc's), else the app's Documents.
NSString* DocumentsDirectory() {
  if (const char* documents = getenv("VI_DOCUMENTS")) {
    return [NSString stringWithUTF8String:documents];
  }
  return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                              NSUserDomainMask, YES)
      objectAtIndex:0];
}

NSString* DocumentPath(NSString* name) {
  return [DocumentsDirectory() stringByAppendingPathComponent:name];
}

BOOL Flag(NSString* key) {
  return [[NSUserDefaults standardUserDefaults] boolForKey:key];
}

void SetFlag(NSString* key, BOOL value) {
  [[NSUserDefaults standardUserDefaults] setBool:value forKey:key];
}

NSArray* PagesFromPlist(NSString* name) {
  NSArray* plist = [NSArray arrayWithContentsOfFile:DocumentPath(name)];
  NSMutableArray* pages = [NSMutableArray array];
  for (NSDictionary* item in plist) {
    if (![item isKindOfClass:[NSDictionary class]] ||
        ![[item objectForKey:@"url"] isKindOfClass:[NSString class]]) {
      continue;
    }
    VIPage* page = [[VIPage alloc] init];
    page.url = [item objectForKey:@"url"];
    page.title = [item objectForKey:@"title"] ?: @"";
    page.time = [[item objectForKey:@"time"] doubleValue];
    page.count = [[item objectForKey:@"count"] integerValue];
    [pages addObject:page];
  }
  return pages;
}

void PagesToPlist(NSArray* pages, NSString* name) {
  NSMutableArray* plist = [NSMutableArray arrayWithCapacity:pages.count];
  for (VIPage* page in pages) {
    [plist addObject:@{
      @"url" : page.url,
      @"title" : page.title ?: @"",
      @"time" : [NSNumber numberWithDouble:page.time],
      @"count" : [NSNumber numberWithInteger:page.count],
    }];
  }
  [plist writeToFile:DocumentPath(name) atomically:YES];
}

NSString* HostOf(NSString* url) {
  NSString* host = [[NSURL URLWithString:url] host];
  if ([host hasPrefix:@"www."]) {
    host = [host substringFromIndex:4];
  }
  return host;
}

}  // namespace

@implementation VIPage

@synthesize url = _url;
@synthesize title = _title;
@synthesize time = _time;
@synthesize count = _count;

- (NSString*)displayTitle {
  return self.title.length ? self.title : self.url;
}

@end

@interface VIStore () {
  NSMutableArray* _history;
  NSMutableArray* _bookmarks;
  NSMutableArray* _recentlyClosed;
  BOOL _historySaveScheduled;
}
@end

@implementation VIStore

+ (VIStore*)sharedStore {
  static VIStore* store = [[VIStore alloc] init];
  return store;
}

- (instancetype)init {
  if ((self = [super init])) {
    _history = [PagesFromPlist(@"history.plist") mutableCopy];
    _bookmarks = [PagesFromPlist(@"bookmarks.plist") mutableCopy];
    _recentlyClosed = [PagesFromPlist(@"closed.plist") mutableCopy];
  }
  return self;
}

// --- Settings ---------------------------------------------------------------

+ (NSArray*)searchEngineNames {
  NSMutableArray* names = [NSMutableArray array];
  for (const SearchEngine& engine : kSearchEngines) {
    [names addObject:engine.name];
  }
  return names;
}

- (NSInteger)searchEngine {
  NSInteger index = [[NSUserDefaults standardUserDefaults]
      integerForKey:kSearchEngineKey];
  return index >= 0 && index < (NSInteger)std::size(kSearchEngines) ? index
                                                                     : 0;
}

- (void)setSearchEngine:(NSInteger)searchEngine {
  [[NSUserDefaults standardUserDefaults] setInteger:searchEngine
                                             forKey:kSearchEngineKey];
}

- (NSString*)searchURLForQuery:(NSString*)query {
  NSString* escaped = CFBridgingRelease(CFURLCreateStringByAddingPercentEscapes(
      kCFAllocatorDefault, (__bridge CFStringRef)query, nullptr,
      CFSTR("!*'();:@&=+$,/?%#[]"), kCFStringEncodingUTF8));
  return [NSString stringWithFormat:kSearchEngines[self.searchEngine].url,
                                    escaped];
}

// (The page the engine answers with has more in its address, and Google's is of
// one's own country: the same path and the same parameter are what counts.)
- (NSString*)searchQueryOfURL:(NSString*)url {
  NSURL* page = [NSURL URLWithString:url];
  NSURL* search = [NSURL URLWithString:[self searchURLForQuery:@"q"]];
  NSString* scheme = page.scheme;
  if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) {
    return nil;
  }
  NSString* host = HostOf(url);
  NSString* wanted = HostOf(search.absoluteString);
  // ("google." of any country, else the engine's own host.)
  const BOOL google = [wanted isEqualToString:@"google.com"];
  if (google ? ![host hasPrefix:@"google."] : ![host isEqualToString:wanted]) {
    return nil;
  }
  NSString* (^path)(NSURL*) = ^NSString*(NSURL* of) {
    NSString* text = of.path ?: @"";
    return [text hasSuffix:@"/"] ? [text substringToIndex:text.length - 1]
                                 : text;
  };
  if (![path(page) isEqualToString:path(search)]) {
    return nil;
  }
  NSString* name =
      [[search.query componentsSeparatedByString:@"="] objectAtIndex:0];
  // (A search of pictures, of news...: its address says more than its words.)
  NSString* query = nil;
  for (NSString* part in [page.query componentsSeparatedByString:@"&"]) {
    NSRange is = [part rangeOfString:@"="];
    if (is.location == NSNotFound) {
      continue;
    }
    NSString* key = [part substringToIndex:is.location];
    NSString* value = [part substringFromIndex:is.location + 1];
    if ([key isEqualToString:name]) {
      query = [[value stringByReplacingOccurrencesOfString:@"+" withString:@" "]
          stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
    } else if (([key isEqualToString:@"tbm"] || [key isEqualToString:@"udm"]) &&
               value.length) {
      return nil;
    }
  }
  return query.length ? query : nil;
}

- (BOOL)desktopByDefault {
  return [[NSUserDefaults standardUserDefaults]
      boolForKey:kDesktopByDefaultKey];
}

- (void)setDesktopByDefault:(BOOL)desktopByDefault {
  [[NSUserDefaults standardUserDefaults] setBool:desktopByDefault
                                          forKey:kDesktopByDefaultKey];
}

// A site's own choice is kept in one of two lists, the desktop's or the
// phone's: whichever the default is not.
- (BOOL)desktopForSite:(NSString*)site {
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  if (self.desktopByDefault) {
    return ![[defaults arrayForKey:kPhoneSitesKey] containsObject:site];
  }
  return [[defaults arrayForKey:kDesktopSitesKey] containsObject:site];
}

- (void)setDesktop:(BOOL)desktop forSite:(NSString*)site {
  if (!site.length) {
    return;
  }
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  for (NSString* key in @[ kDesktopSitesKey, kPhoneSitesKey ]) {
    NSMutableArray* sites =
        [[defaults arrayForKey:key] mutableCopy] ?: [NSMutableArray array];
    [sites removeObject:site];
    BOOL listed = [key isEqualToString:kDesktopSitesKey] ? desktop : !desktop;
    if (listed) {
      [sites addObject:site];
    }
    [defaults setObject:sites forKey:key];
  }
  // (Up to .13 by hosts, where one of m.youtube.com could not be turned off:
  // none of those is carried over.)
  [defaults removeObjectForKey:@"VIDesktopHosts"];
  [defaults removeObjectForKey:@"VIPhoneHosts"];
}

- (BOOL)adBlock {
  return ![[NSUserDefaults standardUserDefaults] boolForKey:kAdBlockOffKey];
}

- (void)setAdBlock:(BOOL)adBlock {
  [[NSUserDefaults standardUserDefaults] setBool:!adBlock
                                          forKey:kAdBlockOffKey];
}

- (NSArray*)adsAllowedHosts {
  return [[NSUserDefaults standardUserDefaults]
             arrayForKey:kAdsAllowedHostsKey]
             ?: @[];
}

- (BOOL)adBlockForHost:(NSString*)host {
  return self.adBlock && ![[self adsAllowedHosts] containsObject:host];
}

- (void)setAdBlock:(BOOL)block forHost:(NSString*)host {
  if (!host.length) {
    return;
  }
  NSMutableArray* hosts = [[self adsAllowedHosts] mutableCopy];
  [hosts removeObject:host];
  if (!block) {
    [hosts addObject:host];
  }
  [[NSUserDefaults standardUserDefaults] setObject:hosts
                                            forKey:kAdsAllowedHostsKey];
}

- (NSArray*)certExceptions {
  return [[NSUserDefaults standardUserDefaults]
             arrayForKey:kCertExceptionsKey]
             ?: @[];
}

- (void)addCertException:(NSString*)site {
  if (!site.length || [[self certExceptions] containsObject:site]) {
    return;
  }
  [[NSUserDefaults standardUserDefaults]
      setObject:[[self certExceptions] arrayByAddingObject:site]
         forKey:kCertExceptionsKey];
}

- (void)removeCertException:(NSString*)site {
  NSMutableArray* sites = [[self certExceptions] mutableCopy];
  [sites removeObject:site];
  [[NSUserDefaults standardUserDefaults] setObject:sites
                                            forKey:kCertExceptionsKey];
}

- (BOOL)flatLook {
  return [[NSUserDefaults standardUserDefaults] boolForKey:kFlatLookKey];
}

- (void)setFlatLook:(BOOL)flatLook {
  [[NSUserDefaults standardUserDefaults] setBool:flatLook forKey:kFlatLookKey];
}

- (BOOL)darkTheme {
  return [[NSUserDefaults standardUserDefaults] boolForKey:kDarkThemeKey];
}

- (void)setDarkTheme:(BOOL)darkTheme {
  [[NSUserDefaults standardUserDefaults] setBool:darkTheme
                                          forKey:kDarkThemeKey];
}

- (BOOL)toolbarAtBottom {
  return [[NSUserDefaults standardUserDefaults]
      boolForKey:kToolbarAtBottomKey];
}

- (void)setToolbarAtBottom:(BOOL)toolbarAtBottom {
  [[NSUserDefaults standardUserDefaults] setBool:toolbarAtBottom
                                          forKey:kToolbarAtBottomKey];
}

- (BOOL)hideToolbarOnScroll {
  return [[NSUserDefaults standardUserDefaults]
      boolForKey:kHideToolbarOnScrollKey];
}

- (void)setHideToolbarOnScroll:(BOOL)hideToolbarOnScroll {
  [[NSUserDefaults standardUserDefaults] setBool:hideToolbarOnScroll
                                          forKey:kHideToolbarOnScrollKey];
}

- (NSString*)homePage {
  return [[NSUserDefaults standardUserDefaults] stringForKey:kHomePageKey]
             ?: @"";
}

- (void)setHomePage:(NSString*)homePage {
  NSString* trimmed = [homePage
      stringByTrimmingCharactersInSet:[NSCharacterSet
                                          whitespaceAndNewlineCharacterSet]];
  [[NSUserDefaults standardUserDefaults] setObject:trimmed ?: @""
                                            forKey:kHomePageKey];
}

+ (NSArray*)pageZoomChoices {
  return @[ @50, @67, @75, @80, @90, @100, @110, @125, @150, @175, @200 ];
}

- (NSInteger)pageZoom {
  NSInteger zoom = [[NSUserDefaults standardUserDefaults]
      integerForKey:kPageZoomKey];
  return zoom >= 25 && zoom <= 500 ? zoom : 100;
}

- (void)setPageZoom:(NSInteger)pageZoom {
  [[NSUserDefaults standardUserDefaults] setInteger:pageZoom
                                             forKey:kPageZoomKey];
}

- (BOOL)javascriptEnabled {
  return ![[NSUserDefaults standardUserDefaults] boolForKey:kJavaScriptOffKey];
}

- (void)setJavascriptEnabled:(BOOL)javascriptEnabled {
  [[NSUserDefaults standardUserDefaults] setBool:!javascriptEnabled
                                          forKey:kJavaScriptOffKey];
}

- (BOOL)imagesEnabled {
  return ![[NSUserDefaults standardUserDefaults] boolForKey:kImagesOffKey];
}

- (void)setImagesEnabled:(BOOL)imagesEnabled {
  [[NSUserDefaults standardUserDefaults] setBool:!imagesEnabled
                                          forKey:kImagesOffKey];
}

- (BOOL)blockPopups {
  return ![[NSUserDefaults standardUserDefaults] boolForKey:kPopupsAllowedKey];
}

- (void)setBlockPopups:(BOOL)blockPopups {
  [[NSUserDefaults standardUserDefaults] setBool:!blockPopups
                                          forKey:kPopupsAllowedKey];
}

// (/var/mobile/Media is what a computer sees of a device over USB, and its
// Downloads is there on every iOS. An app of its own, not in /Applications, may
// write among its documents only.)
+ (NSString*)defaultDownloadFolder {
  static NSString* const kMedia = @"/var/mobile/Media";
  static const BOOL everywhere = access(kMedia.fileSystemRepresentation,
                                        W_OK) == 0;
  return everywhere ? [kMedia stringByAppendingPathComponent:@"Downloads"]
                    : DocumentPath(@"Downloads");
}

- (NSString*)downloadFolder {
  NSString* folder =
      [[NSUserDefaults standardUserDefaults] stringForKey:kDownloadFolderKey];
  return folder.length ? folder : [VIStore defaultDownloadFolder];
}

- (void)setDownloadFolder:(NSString*)downloadFolder {
  if ([downloadFolder isEqualToString:[VIStore defaultDownloadFolder]]) {
    downloadFolder = nil;
  }
  [[NSUserDefaults standardUserDefaults] setObject:downloadFolder
                                            forKey:kDownloadFolderKey];
}

- (BOOL)asksBeforeDownload {
  return !Flag(kDownloadsNotAskedKey);
}

- (void)setAsksBeforeDownload:(BOOL)asksBeforeDownload {
  SetFlag(kDownloadsNotAskedKey, !asksBeforeDownload);
}

- (BOOL)offersToSavePasswords {
  return !Flag(kPasswordsNotOfferedKey);
}

- (void)setOffersToSavePasswords:(BOOL)offersToSavePasswords {
  SetFlag(kPasswordsNotOfferedKey, !offersToSavePasswords);
}

- (BOOL)fillsInPasswords {
  return !Flag(kPasswordsNotFilledKey);
}

- (void)setFillsInPasswords:(BOOL)fillsInPasswords {
  SetFlag(kPasswordsNotFilledKey, !fillsInPasswords);
}

- (NSArray*)sitesWithoutPasswords {
  return [[NSUserDefaults standardUserDefaults]
             arrayForKey:kSitesWithoutPasswordsKey]
             ?: @[];
}

- (void)setSavesPasswords:(BOOL)saves forSite:(NSString*)site {
  if (!site.length) {
    return;
  }
  NSMutableArray* sites = [[self sitesWithoutPasswords] mutableCopy];
  [sites removeObject:site];
  if (!saves) {
    [sites addObject:site];
  }
  [[NSUserDefaults standardUserDefaults] setObject:sites
                                            forKey:kSitesWithoutPasswordsKey];
}

- (NSArray*)pinnedExtensions {
  return [[NSUserDefaults standardUserDefaults]
             arrayForKey:kPinnedExtensionsKey]
             ?: @[];
}

- (void)setExtension:(NSString*)name pinned:(BOOL)pinned {
  NSMutableArray* names = [[self pinnedExtensions] mutableCopy];
  [names removeObject:name];
  if (pinned) {
    [names addObject:name];
  }
  [[NSUserDefaults standardUserDefaults] setObject:names
                                            forKey:kPinnedExtensionsKey];
}

- (BOOL)looksForUpdates {
  return !Flag(kNoLookForUpdatesKey);
}

- (void)setLooksForUpdates:(BOOL)looksForUpdates {
  SetFlag(kNoLookForUpdatesKey, !looksForUpdates);
}

- (BOOL)fetchesUpdates {
  return !Flag(kUpdatesNotFetchedKey);
}

- (void)setFetchesUpdates:(BOOL)fetchesUpdates {
  SetFlag(kUpdatesNotFetchedKey, !fetchesUpdates);
}

+ (NSString*)pathOfFile:(NSString*)name {
  return DocumentPath(name);
}

- (NSString*)logPath {
  return DocumentPath(@"venetium.log");
}

- (NSString*)logTail:(NSUInteger)bytes {
  constexpr NSUInteger kBeginning = 8 * 1024;
  NSFileHandle* file =
      [NSFileHandle fileHandleForReadingAtPath:[self logPath]];
  if (!file) {
    return @"";
  }
  // (Cut in a letter: Latin-1 reads any bytes.)
  NSString* (^textOf)(NSData*) = ^NSString*(NSData* data) {
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
               ?: [[NSString alloc] initWithData:data
                                        encoding:NSISOLatin1StringEncoding]
               ?: @"";
  };
  const unsigned long long size = [file seekToEndOfFile];
  const BOOL cut = size > bytes + kBeginning;
  NSString* beginning = @"";
  if (cut) {
    // (Whole lines of both.)
    [file seekToFileOffset:0];
    beginning = textOf([file readDataOfLength:kBeginning]);
    NSRange line = [beginning rangeOfString:@"\n" options:NSBackwardsSearch];
    if (line.location != NSNotFound) {
      beginning = [beginning substringToIndex:line.location];
    }
    beginning = [beginning stringByAppendingString:@"\n...\n"];
  }
  [file seekToFileOffset:cut ? size - bytes : 0];
  NSString* text = textOf([file readDataToEndOfFile]);
  [file closeFile];
  if (cut) {
    NSRange line = [text rangeOfString:@"\n"];
    if (line.location != NSNotFound) {
      text = [text substringFromIndex:line.location + 1];
    }
  }
  return [beginning stringByAppendingString:text];
}

- (BOOL)hasEngineFile:(NSString*)name {
  return [[NSFileManager defaultManager]
      fileExistsAtPath:DocumentPath(name)];
}

- (void)setEngineFile:(NSString*)name present:(BOOL)present {
  if (present) {
    [[NSData data] writeToFile:DocumentPath(name) atomically:YES];
  } else {
    [[NSFileManager defaultManager] removeItemAtPath:DocumentPath(name)
                                               error:nil];
  }
}

- (NSString*)engineFlags {
  return [NSString stringWithContentsOfFile:DocumentPath(@"flags")
                                   encoding:NSUTF8StringEncoding
                                      error:nil]
             ?: @"";
}

- (void)setEngineFlags:(NSString*)flags {
  NSString* trimmed = [flags
      stringByTrimmingCharactersInSet:[NSCharacterSet
                                          whitespaceAndNewlineCharacterSet]];
  if (!trimmed.length) {
    [self setEngineFile:@"flags" present:NO];
    return;
  }
  [[trimmed stringByAppendingString:@"\n"]
      writeToFile:DocumentPath(@"flags")
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
}

// --- History ----------------------------------------------------------------

- (VIPage*)historyPageFor:(NSString*)url {
  for (VIPage* page in _history) {
    if ([page.url isEqualToString:url]) {
      return page;
    }
  }
  return nil;
}

// (Written a second after the last change: a page's navigations and title
// come one after another.)
- (void)saveHistorySoon {
  if (_historySaveScheduled) {
    return;
  }
  _historySaveScheduled = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   self->_historySaveScheduled = NO;
                   PagesToPlist(self->_history, @"history.plist");
                 });
}

- (void)addVisit:(NSString*)url title:(NSString*)title {
  if (!url.length) {
    return;
  }
  VIPage* page = [self historyPageFor:url];
  if (page) {
    [_history removeObject:page];
  } else {
    page = [[VIPage alloc] init];
    page.url = url;
    page.title = @"";
  }
  if (title.length) {
    page.title = title;
  }
  page.count += 1;
  page.time = [NSDate timeIntervalSinceReferenceDate];
  [_history insertObject:page atIndex:0];
  while (_history.count > kHistoryLimit) {
    [_history removeLastObject];
  }
  [self saveHistorySoon];
}

- (void)setTitle:(NSString*)title forURL:(NSString*)url {
  VIPage* page = [self historyPageFor:url];
  if (page && title.length && ![page.title isEqualToString:title]) {
    page.title = title;
    [self saveHistorySoon];
  }
}

- (NSArray*)history {
  return [_history copy];
}

- (void)removeFromHistory:(NSString*)url {
  VIPage* page = [self historyPageFor:url];
  if (page) {
    [_history removeObject:page];
    [self saveHistorySoon];
  }
}

- (void)clearHistory {
  [[NSUserDefaults standardUserDefaults] removeObjectForKey:kHiddenTilesKey];
  [_history removeAllObjects];
  [self saveHistorySoon];
}

- (void)hideFromMostVisited:(NSString*)url {
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  NSString* host = HostOf(url);
  NSMutableArray* hidden = [[defaults arrayForKey:kHiddenTilesKey] mutableCopy]
                               ?: [NSMutableArray array];
  if (host.length && ![hidden containsObject:host]) {
    [hidden addObject:host];
    [defaults setObject:hidden forKey:kHiddenTilesKey];
  }
}

- (NSArray*)pinnedSites {
  NSMutableArray* pages = [NSMutableArray array];
  for (NSDictionary* item in
       [[NSUserDefaults standardUserDefaults] arrayForKey:kPinnedSitesKey]) {
    if (![item isKindOfClass:[NSDictionary class]] ||
        ![[item objectForKey:@"url"] isKindOfClass:[NSString class]]) {
      continue;
    }
    VIPage* page = [[VIPage alloc] init];
    page.url = [item objectForKey:@"url"];
    page.title = [item objectForKey:@"title"] ?: @"";
    if (!page.title.length) {
      // (Added by its address: its name is known once it was visited.)
      page.title = [self historyPageFor:page.url].title;
    }
    if (!page.title.length) {
      page.title = HostOf(page.url) ?: page.url;
    }
    [pages addObject:page];
  }
  return pages;
}

- (BOOL)isPinned:(NSString*)url {
  for (VIPage* page in [self pinnedSites]) {
    if ([page.url isEqualToString:url]) {
      return YES;
    }
  }
  return NO;
}

- (void)pinSite:(NSString*)url title:(NSString*)title {
  if (!url.length || [self isPinned:url]) {
    return;
  }
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  NSMutableArray* sites = [[defaults arrayForKey:kPinnedSitesKey] mutableCopy]
                              ?: [NSMutableArray array];
  [sites addObject:@{@"url" : url, @"title" : title ?: @""}];
  [defaults setObject:sites forKey:kPinnedSitesKey];
}

- (void)unpinSite:(NSString*)url {
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  NSMutableArray* sites = [NSMutableArray array];
  for (NSDictionary* item in [defaults arrayForKey:kPinnedSitesKey]) {
    if (![item isKindOfClass:[NSDictionary class]] ||
        ![[item objectForKey:@"url"] isEqual:url]) {
      [sites addObject:item];
    }
  }
  [defaults setObject:sites forKey:kPinnedSitesKey];
}

- (NSArray*)mostVisited:(NSUInteger)limit {
  NSArray* pinned = [self pinnedSites];
  NSMutableSet* pinnedHosts = [NSMutableSet set];
  for (VIPage* page in pinned) {
    if (NSString* host = HostOf(page.url)) {
      [pinnedHosts addObject:host];
    }
  }
  NSArray* hidden =
      [[NSUserDefaults standardUserDefaults] arrayForKey:kHiddenTilesKey];
  NSMutableDictionary* bySite = [NSMutableDictionary dictionary];
  for (VIPage* page in _history) {
    if (![page.url hasPrefix:@"http"]) {
      continue;
    }
    NSString* host = HostOf(page.url);
    if (!host.length || [hidden containsObject:host] ||
        [pinnedHosts containsObject:host]) {
      continue;
    }
    VIPage* best = [bySite objectForKey:host];
    if (!best || page.count > best.count) {
      [bySite setObject:page forKey:host];
    }
  }
  NSArray* sorted = [[bySite allValues]
      sortedArrayUsingComparator:^NSComparisonResult(VIPage* a, VIPage* b) {
        if (a.count != b.count) {
          return a.count > b.count ? NSOrderedAscending : NSOrderedDescending;
        }
        return a.time > b.time ? NSOrderedAscending : NSOrderedDescending;
      }];
  NSArray* all = [pinned arrayByAddingObjectsFromArray:sorted];
  return [all subarrayWithRange:NSMakeRange(0, MIN(limit, all.count))];
}

// --- Bookmarks --------------------------------------------------------------

- (BOOL)isBookmarked:(NSString*)url {
  for (VIPage* page in _bookmarks) {
    if ([page.url isEqualToString:url]) {
      return YES;
    }
  }
  return NO;
}

- (void)addBookmark:(NSString*)url title:(NSString*)title {
  if (!url.length || [self isBookmarked:url]) {
    return;
  }
  VIPage* page = [[VIPage alloc] init];
  page.url = url;
  page.title = title ?: @"";
  page.time = [NSDate timeIntervalSinceReferenceDate];
  [_bookmarks insertObject:page atIndex:0];
  PagesToPlist(_bookmarks, @"bookmarks.plist");
}

- (void)removeBookmark:(NSString*)url {
  NSIndexSet* gone = [_bookmarks
      indexesOfObjectsPassingTest:^BOOL(VIPage* page, NSUInteger, BOOL*) {
        return [page.url isEqualToString:url];
      }];
  [_bookmarks removeObjectsAtIndexes:gone];
  PagesToPlist(_bookmarks, @"bookmarks.plist");
}

- (NSArray*)bookmarks {
  return [_bookmarks copy];
}

- (NSArray*)pagesMatching:(NSString*)text limit:(NSUInteger)limit {
  NSMutableArray* found = [NSMutableArray array];
  NSMutableSet* urls = [NSMutableSet set];
  NSArray* byCount = [_history
      sortedArrayUsingComparator:^NSComparisonResult(VIPage* a, VIPage* b) {
        if (a.count != b.count) {
          return a.count > b.count ? NSOrderedAscending : NSOrderedDescending;
        }
        return a.time > b.time ? NSOrderedAscending : NSOrderedDescending;
      }];
  for (NSArray* pages in @[ _bookmarks, byCount ]) {
    for (VIPage* page in pages) {
      if (found.count >= limit) {
        return found;
      }
      if ([urls containsObject:page.url]) {
        continue;
      }
      if ([page.url rangeOfString:text options:NSCaseInsensitiveSearch]
                  .location != NSNotFound ||
          [page.title rangeOfString:text options:NSCaseInsensitiveSearch]
                  .location != NSNotFound) {
        [found addObject:page];
        [urls addObject:page.url];
      }
    }
  }
  return found;
}

// --- Tabs -------------------------------------------------------------------

- (void)saveTabs:(NSArray*)tabs selected:(NSInteger)selected {
  [@{
    @"tabs" : tabs,
    @"selected" : [NSNumber numberWithInteger:selected],
  } writeToFile:DocumentPath(@"tabs.plist")
      atomically:YES];
}

- (NSArray*)savedTabs {
  NSDictionary* saved =
      [NSDictionary dictionaryWithContentsOfFile:DocumentPath(@"tabs.plist")];
  NSMutableArray* tabs = [NSMutableArray array];
  for (NSDictionary* tab in [saved objectForKey:@"tabs"]) {
    if ([tab isKindOfClass:[NSDictionary class]] &&
        [[tab objectForKey:@"url"] isKindOfClass:[NSString class]]) {
      [tabs addObject:tab];
    }
  }
  return tabs;
}

- (NSInteger)savedSelectedTab {
  NSDictionary* saved =
      [NSDictionary dictionaryWithContentsOfFile:DocumentPath(@"tabs.plist")];
  return [[saved objectForKey:@"selected"] integerValue];
}

- (BOOL)lastRunEndedAtStart {
  return [self hasEngineFile:@"starting"];
}

- (void)beginStart {
  [self setEngineFile:@"starting" present:YES];
}

- (void)endStart {
  [self setEngineFile:@"starting" present:NO];
}

- (void)addRecentlyClosed:(NSString*)url title:(NSString*)title {
  if (!url.length || [url isEqualToString:@"about:blank"]) {
    return;
  }
  [self removeRecentlyClosed:url];
  VIPage* page = [[VIPage alloc] init];
  page.url = url;
  page.title = title ?: @"";
  page.time = [NSDate timeIntervalSinceReferenceDate];
  [_recentlyClosed insertObject:page atIndex:0];
  while (_recentlyClosed.count > kRecentlyClosedLimit) {
    [_recentlyClosed removeLastObject];
  }
  PagesToPlist(_recentlyClosed, @"closed.plist");
}

- (void)removeRecentlyClosed:(NSString*)url {
  NSIndexSet* gone = [_recentlyClosed
      indexesOfObjectsPassingTest:^BOOL(VIPage* page, NSUInteger, BOOL*) {
        return [page.url isEqualToString:url];
      }];
  if (gone.count) {
    [_recentlyClosed removeObjectsAtIndexes:gone];
    PagesToPlist(_recentlyClosed, @"closed.plist");
  }
}

- (NSArray*)recentlyClosed {
  return [_recentlyClosed copy];
}

- (void)clearRecentlyClosed {
  [_recentlyClosed removeAllObjects];
  PagesToPlist(_recentlyClosed, @"closed.plist");
}

@end
