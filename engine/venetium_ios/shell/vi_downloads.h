// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Downloads: what a page (or its menu) gives to be kept as a file. content's
// download manager fetches them; here is what content_shell has only for tests:
// where they go (the settings' folder), whether the user wants one at all, what
// becomes of one whose connection breaks or whose app is left or ends, and the
// list of them, kept over restarts.
//
// One that is asked about is held from its first bytes on, not fetched in the
// meantime: a device's room and its data plan are the user's. Until it is wanted
// it lies in a folder of Venetium's own, then as "NAME.crdownload" where the file
// is to be, and has its name when it is whole.
//
// The main thread's. How it looks: vi_downloads_ui.mm.

#ifndef VENETIUM_IOS_SHELL_VI_DOWNLOADS_H_
#define VENETIUM_IOS_SHELL_VI_DOWNLOADS_H_

class GURL;

namespace content {
class BrowserContext;
class DownloadManagerDelegate;
class WebContents;
}  // namespace content

namespace venetium {

// (shell_browser_context.cc's.)
content::DownloadManagerDelegate* GetDownloadManagerDelegate(
    content::BrowserContext* context);

// |url| as a file, asked for by the page's menu: without another question.
void StartDownload(content::WebContents* contents, const GURL& url);

}  // namespace venetium

#if defined(__OBJC__)
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, VIDownloadState) {
  VIDownloadAsked,
  VIDownloadRunning,
  VIDownloadPaused,
  // It broke off, and may be tried again.
  VIDownloadFailed,
  VIDownloadDone,
};

// One of the list.
@interface VIDownload : NSObject
@property(nonatomic, readonly, assign) VIDownloadState state;
// The file's name and where it is, or is to be.
@property(nonatomic, readonly, copy) NSString* name;
@property(nonatomic, readonly, copy) NSString* path;
@property(nonatomic, readonly, copy) NSString* mimeType;
@property(nonatomic, readonly, copy) NSString* url;
// The page's site it came from (else the file's).
@property(nonatomic, readonly, copy) NSString* site;
// In bytes; the whole is -1 where the server does not say.
@property(nonatomic, readonly, assign) long long received;
@property(nonatomic, readonly, assign) long long total;
// Bytes a second, and seconds left (-1: not known).
@property(nonatomic, readonly, assign) long long speed;
@property(nonatomic, readonly, assign) NSInteger secondsLeft;
// Why it broke off, in words; and that it is tried again without being asked.
@property(nonatomic, readonly, copy) NSString* problem;
@property(nonatomic, readonly, assign) BOOL triesAgain;
// When it began, or was done.
@property(nonatomic, readonly, assign) NSTimeInterval time;
// A done one's file is still there.
- (BOOL)isThere;
@end

// Posted when the list or one of it has changed, at most a few times a second
// (its object: nil).
extern NSString* const VIDownloadsChanged;

@interface VIDownloads : NSObject

+ (VIDownloads*)sharedDownloads;

// Newest first.
@property(nonatomic, readonly, strong) NSArray* downloads;

// The answer to the question about one: to the settings' folder, or not at all.
- (void)take:(VIDownload*)download;
- (void)refuse:(VIDownload*)download;

- (void)pause:(VIDownload*)download;
// Of one that is paused, or broke off.
- (void)goOn:(VIDownload*)download;
// Out of the list; one that is not done is given up, and what there is of it goes.
// A done one's file goes only if |file| says so.
- (void)remove:(VIDownload*)download withFile:(BOOL)file;
// The done ones, out of the list. (Their files stay.)
- (void)removeDone;

// Some come in now.
- (BOOL)isBusy;
// |then| when none comes in any more (the app is to end in the background).
- (void)whenIdle:(void (^)(void))then;

// The app's life (vi_application.mm). In the background they go on for as long
// as iOS lets them, unless |allowed| says that the app had better be stopped.
- (void)didEnterBackground;
- (void)stopInBackground;
- (void)didBecomeActive;

@end

// A size in the interface's language ("12.3 MB").
NSString* VISizeText(long long bytes);

// The question about a download, its progress and its end, in a bar at the
// page's bottom (vi_downloads_ui.mm).
void VIShowDownloadBar(VIDownload* download);

#endif  // defined(__OBJC__)

#endif  // VENETIUM_IOS_SHELL_VI_DOWNLOADS_H_
