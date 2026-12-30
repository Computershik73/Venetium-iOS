// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The application delegate, in place of content_shell's
// shell_application_ios.mm, which starts the engine from
// application:willFinishLaunchingWithOptions: (iOS 6) and shows its window
// through a UIScene (iOS 13). Here the engine starts from
// application:didFinishLaunchingWithOptions: (iOS 3), and the platform
// delegate shows the window itself (vi_platform_delegate.mm).

#include "content/shell/app/ios/shell_application_ios.h"

#import <UIKit/UIKit.h>

#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>

#include <memory>

#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/memory_pressure_listener.h"
#include "base/strings/sys_string_conversions.h"
#include "content/browser/gpu/gpu_process_host.h"
#include "content/gpu/in_process_gpu_thread.h"
#include "content/public/app/content_main.h"
#include "content/public/app/content_main_runner.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/app/shell_main_delegate.h"
#include "content/shell/browser/shell.h"
#include "partition_alloc/memory_reclaimer.h"
#include "services/viz/privileged/mojom/gl/gpu_service.mojom.h"
#include "url/gurl.h"
#import "venetium_ios/shell/vi_browser.h"
#include "venetium_ios/shell/vi_crash_log.h"
#import "venetium_ios/shell/vi_downloads.h"
#include "venetium_ios/shell/vi_memory_report.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_update.h"

static int g_argc = 0;
static const char** g_argv = nullptr;
// The engine's, never destroyed: when iOS closes the app (UIKit's exit()),
// a static unique_ptr's destructor tore the engine down under its running
// threads and crashed (ContentMainRunnerImpl's destructor), as Chrome
// leaves its own to the process's end.
static content::ContentMainRunner* g_main_runner = nullptr;
static content::ShellMainDelegate* g_main_delegate = nullptr;

// How long the app has left before it gives memory back: one who returns in a
// moment finds the page ready, and the app opened instead has the processor to
// itself for its start. And how long that may take: to collect all garbage of a
// heavy page's is two or three seconds' work for an old processor.
static constexpr int64_t kSecondsGone = 2;
static constexpr int64_t kSecondsToGiveBack = 5;

// The name of the first page's server is looked up while the engine starts (3 s
// on an iPhone 4). Through a VPN that has slept the first answer takes 2 to
// 3.7 s; iOS has it by the time the page is asked for.
static void LookUpFirstPage() {
  VIStore* store = [VIStore sharedStore];
  NSArray* tabs = [store savedTabs];
  const NSInteger selected = [store savedSelectedTab];
  if (selected < 0 || selected >= static_cast<NSInteger>(tabs.count)) {
    return;
  }
  NSString* url = [[tabs objectAtIndex:selected] objectForKey:@"url"];
  NSString* host = [NSURL URLWithString:url].host;
  if (!host.length) {
    return;
  }
  dispatch_async(
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // (As net/dns asks.)
        addrinfo hints = {};
        hints.ai_family = AF_UNSPEC;
        hints.ai_flags = AI_ADDRCONFIG;
        hints.ai_socktype = SOCK_STREAM;
        addrinfo* found = nullptr;
        if (!getaddrinfo(host.UTF8String, nullptr, &hints, &found)) {
          freeaddrinfo(found);
        }
      });
}

// On the main thread, in SECONDS.
static void RunLater(int64_t seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC),
                 dispatch_get_main_queue(), block);
}

static int ResidentMB() {
  task_basic_info_data_t basic = {};
  mach_msg_type_number_t count = TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_BASIC_INFO,
                reinterpret_cast<task_info_t>(&basic),
                &count) != KERN_SUCCESS) {
    return 0;
  }
  return basic.resident_size / (1024 * 1024);
}

@interface VenetiumAppDelegate : NSObject <UIApplicationDelegate>
@end

@implementation VenetiumAppDelegate {
  // The time in the background asked of iOS, and which of the app's leavings
  // it is for.
  UIBackgroundTaskIdentifier _extraTime;
  int _leavings;
  // What was done as the app left, and is to be undone as it comes back.
  BOOL _toldGPU;
  BOOL _gaveBack;
}

- (BOOL)application:(UIApplication*)application
    didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
  _extraTime = UIBackgroundTaskInvalid;
  LookUpFirstPage();
  g_main_delegate = new content::ShellMainDelegate();
  content::ContentMainParams params(g_main_delegate);
  params.argc = g_argc;
  params.argv = g_argv;
  g_main_runner = content::ContentMainRunner::Create().release();
  content::RunContentProcess(std::move(params), g_main_runner);
  return YES;
}

// venetium://open?url=ADDRESS (percent-encoded): the address in the selected
// tab, from another app. Any app, and any page in Safari, can open such a link:
// so it is of the web, or nothing. (An address may be a script too, which runs
// in the page that is open, whoever's it is: up to .14 it did.)
- (BOOL)application:(UIApplication*)application
              openURL:(NSURL*)url
    sourceApplication:(NSString*)sourceApplication
           annotation:(id)annotation {
  NSString* prefix = @"venetium://open?url=";
  NSString* text = url.absoluteString;
  if (![text hasPrefix:prefix]) {
    return NO;
  }
  NSString* address = [[text substringFromIndex:prefix.length]
      stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
  GURL gurl(base::SysNSStringToUTF8(address ?: @""));
  if (!gurl.is_valid() || !gurl.SchemeIsHTTPOrHTTPS()) {
    return NO;
  }
  // (After the start's tasks: the window may not be there yet.)
  content::GetUIThreadTaskRunner({})->PostTask(
      FROM_HERE, base::BindOnce(
                     [](const GURL& gurl) {
                       [[VIBrowserController sharedController] openURL:gurl];
                     },
                     gurl));
  return YES;
}

// In the background the selected tab's page is hidden, as a tab behind
// another: it draws nothing, and its video-only media pauses. (Then the GPU
// thread parks, content/gpu/in_process_gpu_thread_ios.mm: iOS stops an app
// that gives OpenGL ES work in the background.) The tabs are saved.
//
// On a device of 256 MB (an iPad 1) the app then ends, as iOS would close it:
// there the system is short of memory with a page open, pages in the app's
// code again and again, and UIKit's suspension did not end within the 10 s
// SpringBoard allows (0x8badf00d); suspended, it was the first app iOS ended
// for memory anyway. The tabs open again at the next start.
- (void)applicationDidEnterBackground:(UIApplication*)application {
  LOG(WARNING) << "vi: the app goes to the background";
  VISetInFront(false);
  [[VIBrowserController sharedController] didEnterBackground];
  VIDownloads* downloads = [VIDownloads sharedDownloads];
  [downloads didEnterBackground];
  if ([NSProcessInfo processInfo].physicalMemory <= 384ull * 1024 * 1024) {
    [[VIBrowserController sharedController] waitUntilWritten];
    // (At once, or when no download comes in any more, or may.)
    [downloads whenIdle:^{
      if ([UIApplication sharedApplication].applicationState ==
          UIApplicationStateBackground) {
        LOG(WARNING) << "vi: 256 MB: the app ends in the background";
        _exit(0);
      }
    }];
  }
  [self giveMemoryBack:application];
  // (What giveMemoryBack does with a GPU thread that is still at work.)
  if ([downloads isBusy]) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if ([UIApplication sharedApplication].applicationState ==
              UIApplicationStateBackground &&
          !content::MayRunInBackground()) {
        LOG(WARNING) << "vi: the GPU thread is busy: the downloads are held";
        [downloads stopInBackground];
      }
    });
  }
}

// When memory runs short, iOS ends the apps in the background that hold the
// most of it first, and a page it ended is loaded anew. So the app gives back
// what it can have again.
- (void)giveMemoryBack:(UIApplication*)application {
  // The GPU's: the glyphs' and shapes' textures, the caches in between. (The
  // page's own go as it hears that it is hidden; the GPU's thread parks only a
  // moment later, content/gpu/in_process_gpu_thread_ios.mm.)
  if (content::GpuProcessHost* host = content::GpuProcessHost::Get(
          content::GPU_PROCESS_KIND_SANDBOXED, /*force_create=*/false)) {
    host->gpu_service()->OnBackgrounded();
    _toldGPU = YES;
  }
  // (Time that is left from before, if the app came to the front and went again
  // without becoming active: iOS closes an app that never says it has done.)
  [self endExtraTime];
  const int leaving = ++_leavings;
  // The heaps', in time asked of iOS, which else stops the process as soon as
  // this returns. (Not with a sound playing: it would play on for as long.)
  if ([[VIBrowserController sharedController] isAudible]) {
    return;
  }
  _extraTime = [application beginBackgroundTaskWithExpirationHandler:^{
    [self endExtraTime];
  }];
  if (_extraTime == UIBackgroundTaskInvalid) {
    return;
  }
  // The GPU's thread is told to park as this returns, and waited for. One that
  // is still in the middle of something then iOS had better stop there at once,
  // as it did without the extra time: what it gave OpenGL ES next would be the
  // app's end.
  dispatch_async(dispatch_get_main_queue(), ^{
    if (leaving == self->_leavings && !content::MayRunInBackground()) {
      LOG(WARNING) << "vi: the GPU thread is busy: no more in the background";
      [self endExtraTime];
    }
  });
  RunLater(kSecondsGone, ^{
    // (Without the time the app was stopped, and this is it coming back.)
    if (leaving != self->_leavings ||
        self->_extraTime == UIBackgroundTaskInvalid) {
      return;
    }
    const int before = ResidentMB();
    // (The page's thread knows that nothing of it is on the screen: V8 collects
    // all garbage in one go only then.)
    self->_gaveBack = YES;
    base::MemoryPressureListener::NotifyMemoryPressure(
        base::MEMORY_PRESSURE_LEVEL_CRITICAL);
    RunLater(kSecondsToGiveBack, ^{
      if (leaving != self->_leavings ||
          self->_extraTime == UIBackgroundTaskInvalid) {
        return;
      }
      // (Pages that the collections left empty.)
      partition_alloc::MemoryReclaimer::Instance()->ReclaimAll();
      LOG(WARNING) << "vi: in the background with " << ResidentMB()
                   << " MB resident, of " << before;
      [self endExtraTime];
    });
  });
}

- (void)endExtraTime {
  if (_extraTime != UIBackgroundTaskInvalid) {
    [[UIApplication sharedApplication] endBackgroundTask:_extraTime];
    _extraTime = UIBackgroundTaskInvalid;
  }
}

// iOS closes the app (UIKit's exit() comes after this): the tabs are saved,
// and the process ends at once. exit()'s static destructors tore down an
// engine whose threads still ran, and every close left a crash report.
- (void)applicationWillTerminate:(UIApplication*)application {
  LOG(WARNING) << "vi: iOS closes the app";
  VISetInFront(false);
  [[VIBrowserController sharedController] didEnterBackground];
  [[VIDownloads sharedDownloads] stopInBackground];
  [[VIBrowserController sharedController] waitUntilWritten];
  _exit(0);
}

// (Once the GPU thread is back too, after
// UIApplicationWillEnterForegroundNotification.)
- (void)applicationDidBecomeActive:(UIApplication*)application {
  VISetInFront(true);
  ++_leavings;
  [self endExtraTime];
  if (_toldGPU) {
    // (The allocator gives nothing back on its own until it hears this.)
    _toldGPU = NO;
    if (content::GpuProcessHost* host = content::GpuProcessHost::Get(
            content::GPU_PROCESS_KIND_SANDBOXED, /*force_create=*/false)) {
      host->gpu_service()->OnForegrounded();
    }
  }
  if (_gaveBack) {
    _gaveBack = NO;
    VISayMemoryPressure();
  }
  [[VIBrowserController sharedController] didBecomeActive];
  [[VIDownloads sharedDownloads] didBecomeActive];
  [[VIUpdate sharedUpdate] didBecomeActive];
}

@end

int RunShellApplication(int argc, const char** argv) {
  g_argc = argc;
  g_argv = argv;
  @autoreleasepool {
    return UIApplicationMain(argc, const_cast<char**>(argv), nil,
                             NSStringFromClass([VenetiumAppDelegate class]));
  }
}
