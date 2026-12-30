// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_downloads.h"

#import <UIKit/UIKit.h>

#include <unistd.h>

#include <algorithm>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/power_monitor/power_monitor_device_source.h"
#include "base/strings/strcat.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "components/download/public/common/download_danger_type.h"
#include "components/download/public/common/download_interrupt_reasons.h"
#include "components/download/public/common/download_item.h"
#include "components/download/public/common/download_source.h"
#include "components/download/public/common/download_target_info.h"
#include "components/download/public/common/download_url_parameters.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/download_item_utils.h"
#include "content/public/browser/download_manager.h"
#include "content/public/browser/download_manager_delegate.h"
#include "content/public/browser/download_request_utils.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/storage_partition_config.h"
#include "content/public/browser/web_contents.h"
#include "content/public/common/referrer.h"
#include "content/shell/browser/shell.h"
#include "net/base/filename_util.h"
#include "net/base/network_change_notifier.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "url/gurl.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

NSString* const VIDownloadsChanged = @"VIDownloadsChanged";

namespace {

constexpr long long kMB = 1024 * 1024;
// Room that is left on the device beside a download.
constexpr long long kSpareRoom = 16 * kMB;
// A connection that broke is tried again so many times, each time later (s),
// from the beginning if something came meanwhile; and what counts as something.
constexpr int kTries = 6;
constexpr int64_t kWaits[kTries] = {2, 5, 15, 30, 60, 60};
constexpr long long kSomething = kMB / 4;
// Questions open at once: a page that asks for more is not heard.
constexpr size_t kMostAsked = 5;
// Of a name, in characters: a file system of iOS's takes 255 at most, and there
// is ".crdownload" to be added and a number.
constexpr NSUInteger kLongestName = 180;
// The list keeps so many.
constexpr NSUInteger kMostKept = 200;
constexpr NSTimeInterval kSaveEvery = 5;
// In the background: with nothing coming in for so long (s) the device had better
// sleep; and how often that is looked at.
constexpr NSTimeInterval kQuietFor = 180;
constexpr int64_t kLookEvery = 20;

// (What of theirs is not wanted yet, beside Venetium's own files.)
NSString* WaitingFolder() {
  return [VIStore pathOfFile:@"downloads"];
}

bool MakeFolder(NSString* path) {
  NSFileManager* files = [NSFileManager defaultManager];
  BOOL folder = NO;
  if (![files fileExistsAtPath:path isDirectory:&folder]) {
    folder = [files createDirectoryAtPath:path
              withIntermediateDirectories:YES
                               attributes:nil
                                    error:nil];
  }
  return folder && access(path.fileSystemRepresentation, W_OK) == 0;
}

long long RoomIn(NSString* folder) {
  NSDictionary* facts = [[NSFileManager defaultManager]
      attributesOfFileSystemForPath:folder
                              error:nil];
  NSNumber* room = [facts objectForKey:NSFileSystemFreeSize];
  return room ? room.longLongValue : -1;
}

// The file's name as the server, the page or the address gives it, and none that
// is there already. (On a thread that may wait for the disk.)
base::FilePath ChooseTarget(const base::FilePath& folder,
                            const GURL& url,
                            const std::string& disposition,
                            const std::string& suggested,
                            const std::string& mime_type,
                            const std::set<base::FilePath>& taken) {
  base::FilePath name = net::GenerateFileName(
      url, disposition, /*referrer_charset=*/std::string(), suggested,
      mime_type, "download");
  @autoreleasepool {
    NSString* text = base::SysUTF8ToNSString(name.value());
    if (text.length > kLongestName) {
      NSString* extension = text.pathExtension;
      if (extension.length > 12) {
        extension = @"";
      }
      // (Not in the middle of a character of two halves.)
      const NSRange kept =
          [text rangeOfComposedCharacterSequencesForRange:
                    NSMakeRange(0, kLongestName - 14 - extension.length)];
      text = [text substringWithRange:kept];
      name = base::FilePath(base::SysNSStringToUTF8(text));
      if (extension.length) {
        name = base::FilePath(base::StrCat(
            {name.value(), ".", base::SysNSStringToUTF8(extension)}));
      }
    }
  }
  base::FilePath target = folder.Append(name);
  for (int n = 1; n < 1000 && (base::PathExists(target) ||
                               taken.contains(target));
       ++n) {
    target = folder.Append(name).InsertBeforeExtensionASCII(
        base::StrCat({" (", base::NumberToString(n), ")"}));
  }
  return target;
}

// The network's doing, and it may be better in a while.
bool IsNetworks(int reason) {
  switch (reason) {
    case download::DOWNLOAD_INTERRUPT_REASON_NETWORK_FAILED:
    case download::DOWNLOAD_INTERRUPT_REASON_NETWORK_TIMEOUT:
    case download::DOWNLOAD_INTERRUPT_REASON_NETWORK_DISCONNECTED:
    case download::DOWNLOAD_INTERRUPT_REASON_NETWORK_SERVER_DOWN:
    case download::DOWNLOAD_INTERRUPT_REASON_SERVER_FAILED:
    case download::DOWNLOAD_INTERRUPT_REASON_SERVER_UNREACHABLE:
    case download::DOWNLOAD_INTERRUPT_REASON_SERVER_CONTENT_LENGTH_MISMATCH:
      return true;
    default:
      return false;
  }
}

NSString* ProblemText(int reason) {
  if (IsNetworks(reason)) {
    return L(@"Connection lost");
  }
  switch (reason) {
    case download::DOWNLOAD_INTERRUPT_REASON_NONE:
    case download::DOWNLOAD_INTERRUPT_REASON_CRASH:
    case download::DOWNLOAD_INTERRUPT_REASON_USER_SHUTDOWN:
      return L(@"Not finished");
    case download::DOWNLOAD_INTERRUPT_REASON_FILE_NO_SPACE:
      return L(@"Not enough space on the device");
    case download::DOWNLOAD_INTERRUPT_REASON_FILE_FAILED:
    case download::DOWNLOAD_INTERRUPT_REASON_FILE_ACCESS_DENIED:
    case download::DOWNLOAD_INTERRUPT_REASON_FILE_NAME_TOO_LONG:
    case download::DOWNLOAD_INTERRUPT_REASON_FILE_TOO_LARGE:
    case download::DOWNLOAD_INTERRUPT_REASON_FILE_TRANSIENT_ERROR:
      return L(@"Couldn’t write the file");
    case download::DOWNLOAD_INTERRUPT_REASON_SERVER_BAD_CONTENT:
      return L(@"File not found on the server");
    default:
      return L(@"The server refused the download");
  }
}

NSString* StringOf(NSDictionary* saved, NSString* key) {
  NSString* value = [saved objectForKey:key];
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

GURL UrlOf(NSString* text) {
  return GURL(base::SysNSStringToUTF8(text ?: @""));
}

NSString* HostOf(const GURL& url) {
  std::string host(url.host());
  if (host.rfind("www.", 0) == 0) {
    host = host.substr(4);
  }
  return base::SysUTF8ToNSString(host);
}

}  // namespace

// --- One of the list --------------------------------------------------------

@interface VIDownload () {
 @public
  // content's name for it, and content's own, while it has one.
  std::string guid;
  download::DownloadItem* item;
  // The addresses it was sent on by, from the first to the file's.
  NSArray* chain;
  NSString* referrer;
  NSString* tab;
  // Where what there is of it lies, and which version of the file it is.
  NSString* partial;
  NSString* etag;
  NSString* modified;
  // Why it broke off (content's DownloadInterruptReason).
  int reason;
  // How often in a row it was tried again, and what there was of it then.
  int tries;
  long long receivedAtTry;
  // Held because the app may not go on in the background.
  BOOL held;
  // Going on when the app ended.
  BOOL wasRunning;
}
@property(nonatomic, readwrite, assign) VIDownloadState state;
@property(nonatomic, readwrite, copy) NSString* path;
@property(nonatomic, readwrite, copy) NSString* mimeType;
@property(nonatomic, readwrite, assign) long long received;
@property(nonatomic, readwrite, assign) long long total;
@property(nonatomic, readwrite, assign) long long speed;
@property(nonatomic, readwrite, assign) NSInteger secondsLeft;
@property(nonatomic, readwrite, assign) BOOL triesAgain;
@property(nonatomic, readwrite, assign) NSTimeInterval time;
@end

@implementation VIDownload

@synthesize state = _state;
@synthesize path = _path;
@synthesize mimeType = _mimeType;
@synthesize received = _received;
@synthesize total = _total;
@synthesize speed = _speed;
@synthesize secondsLeft = _secondsLeft;
@synthesize triesAgain = _triesAgain;
@synthesize time = _time;

- (instancetype)init {
  if ((self = [super init])) {
    _total = -1;
    _secondsLeft = -1;
    _time = [NSDate timeIntervalSinceReferenceDate];
  }
  return self;
}

- (NSString*)name {
  return _path.lastPathComponent ?: @"";
}

- (NSString*)url {
  return [chain lastObject] ?: @"";
}

- (NSString*)site {
  NSString* host = HostOf(UrlOf(tab));
  return host.length ? host : HostOf(UrlOf(self.url));
}

- (NSString*)problem {
  return ProblemText(reason);
}

- (BOOL)isThere {
  return _state == VIDownloadDone &&
         [[NSFileManager defaultManager] fileExistsAtPath:_path];
}

- (instancetype)initWithSaved:(NSDictionary*)saved {
  if ((self = [self init])) {
    guid = base::SysNSStringToUTF8(StringOf(saved, @"guid") ?: @"");
    chain = [saved objectForKey:@"urls"];
    _path = [StringOf(saved, @"path") copy];
    if (guid.empty() || !_path.length || ![chain isKindOfClass:[NSArray class]] ||
        !chain.count) {
      return nil;
    }
    _mimeType = [StringOf(saved, @"mime") copy];
    referrer = StringOf(saved, @"referrer");
    tab = StringOf(saved, @"tab");
    partial = StringOf(saved, @"partial");
    etag = StringOf(saved, @"etag");
    modified = StringOf(saved, @"modified");
    _received = [[saved objectForKey:@"received"] longLongValue];
    _total = [[saved objectForKey:@"total"] longLongValue];
    _time = [[saved objectForKey:@"time"] doubleValue];
    reason = [[saved objectForKey:@"reason"] intValue];
    NSString* was = StringOf(saved, @"state");
    _state = [was isEqualToString:@"done"]     ? VIDownloadDone
             : [was isEqualToString:@"failed"] ? VIDownloadFailed
                                               : VIDownloadPaused;
    wasRunning = [was isEqualToString:@"running"];
  }
  return self;
}

- (NSDictionary*)saved {
  NSString* was = _state == VIDownloadDone     ? @"done"
                  : _state == VIDownloadFailed ? (_triesAgain ? @"running"
                                                              : @"failed")
                  : _state == VIDownloadRunning || held ? @"running"
                                                        : @"paused";
  NSMutableDictionary* saved = [NSMutableDictionary dictionaryWithDictionary:@{
    @"guid" : base::SysUTF8ToNSString(guid),
    @"urls" : chain,
    @"path" : _path,
    @"state" : was,
    @"received" : [NSNumber numberWithLongLong:_received],
    @"total" : [NSNumber numberWithLongLong:_total],
    @"time" : [NSNumber numberWithDouble:_time],
    @"reason" : [NSNumber numberWithInt:reason],
  }];
  [saved setValue:_mimeType forKey:@"mime"];
  [saved setValue:referrer forKey:@"referrer"];
  [saved setValue:tab forKey:@"tab"];
  [saved setValue:partial forKey:@"partial"];
  [saved setValue:etag forKey:@"etag"];
  [saved setValue:modified forKey:@"modified"];
  return saved;
}

@end

// --- content's side ---------------------------------------------------------

@interface VIDownloads ()
- (NSMutableArray*)list;
- (void)changed:(BOOL)now;
- (void)saveSoon;
- (void)isIdle;
- (void)done:(VIDownload*)download;
@end

namespace {

class Downloads : public content::DownloadManagerDelegate,
                  public content::DownloadManager::Observer,
                  public download::DownloadItem::Observer,
                  public net::NetworkChangeNotifier::NetworkChangeObserver {
 public:
  static Downloads& Get() {
    static base::NoDestructor<Downloads> downloads;
    return *downloads;
  }

  // (From within the making of |context|'s download manager.)
  void Attach(content::BrowserContext* context) {
    if (manager_) {
      return;
    }
    context_ = context;
    manager_ = context->GetDownloadManager();
    manager_->AddObserver(this);
    net::NetworkChangeNotifier::AddNetworkChangeObserver(this);
  }

  // content::DownloadManagerDelegate:
  void GetNextId(content::DownloadIdCallback callback) override {
    std::move(callback).Run(++last_id_);
  }

  void GetSaveDir(content::BrowserContext*,
                  base::FilePath* website_save_dir,
                  base::FilePath* download_save_dir) override {
    NSString* folder = WaitingFolder();
    MakeFolder(folder);
    *download_save_dir = *website_save_dir =
        base::FilePath(base::SysNSStringToUTF8(folder));
  }

  void CheckDownloadAllowed(
      const content::WebContents::Getter& web_contents_getter,
      const GURL& url,
      const std::string& request_method,
      std::optional<url::Origin> request_initiator,
      bool from_download_cross_origin_redirect,
      bool content_initiated,
      const std::string& mime_type,
      std::optional<ui::PageTransition> page_transition,
      content::CheckDownloadAllowedCallback answer) override {
    const bool allowed = asked_.size() < kMostAsked;
    if (!allowed) {
      LOG(WARNING) << "vi: one download too many is asked for";
    }
    std::move(answer).Run(allowed);
  }

  bool DetermineDownloadTarget(
      download::DownloadItem* item,
      download::DownloadTargetCallback* callback) override {
    VIDownload* download = Find(item);
    if (!download) {
      return false;
    }
    if (!item->GetTargetFilePath().empty()) {
      // (It goes on where it was.)
      const base::FilePath target = item->GetTargetFilePath();
      const base::FilePath partial = item->GetFullPath();
      Answer(std::move(*callback), target,
             partial.DirName() == target.DirName() ? partial
                                                   : PartialOf(target));
      return true;
    }
    asked_[download->guid] = std::move(*callback);
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&ChooseTarget, FolderNow(), item->GetURL(),
                       item->GetContentDisposition(),
                       item->GetSuggestedFilename(), item->GetMimeType(),
                       Taken()),
        base::BindOnce(&Downloads::TargetChosen, base::Unretained(this),
                       download->guid));
    return true;
  }

  // content::DownloadManager::Observer:
  void OnDownloadCreated(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    item->AddObserver(this);
    if (VIDownload* known = Find(item)) {
      known->item = item;
      return;
    }
    VIDownload* download = [[VIDownload alloc] init];
    download->guid = item->GetGuid();
    download->item = item;
    download.state = VIDownloadAsked;
    Read(download, item);
    NSMutableArray* list = [[VIDownloads sharedDownloads] list];
    [list insertObject:download atIndex:0];
    while (list.count > kMostKept &&
           static_cast<VIDownload*>([list lastObject]).state ==
               VIDownloadDone) {
      [list removeLastObject];
    }
    LOG(WARNING) << "vi: a download from " << item->GetURL().host() << ", "
                 << item->GetMimeType() << ", " << item->GetTotalBytes()
                 << " bytes";
    // A tab that was opened for it, or had nothing before, is empty.
    if (content::WebContents* contents =
            content::DownloadItemUtils::GetWebContents(item)) {
      content::Shell* shell = content::Shell::FromWebContents(contents);
      content::NavigationEntry* entry =
          contents->GetController().GetLastCommittedEntry();
      if (shell && (!entry || entry->IsInitialEntry())) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [[VIBrowserController sharedController] leaveEmptyPageOfShell:shell];
        });
      }
    }
  }

  // download::DownloadItem::Observer:
  void OnDownloadUpdated(download::DownloadItem* item) override {
    VIDownload* download = Find(item);
    if (!download) {
      return;
    }
    const VIDownloadState before = download.state;
    Read(download, item);
    switch (item->GetState()) {
      case download::DownloadItem::IN_PROGRESS:
        if (!asked_.contains(download->guid)) {
          download.state =
              item->IsPaused() ? VIDownloadPaused : VIDownloadRunning;
          download.triesAgain = NO;
          if (download.received - download->receivedAtTry > kSomething) {
            download->tries = 0;
          }
        }
        break;
      case download::DownloadItem::COMPLETE:
        if (before != VIDownloadDone) {
          download.state = VIDownloadDone;
          download.time = [NSDate timeIntervalSinceReferenceDate];
          download.received = item->GetReceivedBytes();
          download.total = download.received;
          download->partial = nil;
          LOG(WARNING) << "vi: the download is done, " << download.received
                       << " bytes";
          [[VIDownloads sharedDownloads] done:download];
        }
        break;
      case download::DownloadItem::INTERRUPTED:
        if (before != VIDownloadFailed) {
          Failed(download, item->GetLastReason());
        }
        break;
      case download::DownloadItem::CANCELLED:
        // (By the page or by content: by the user it is out of the list already.)
        [[[VIDownloads sharedDownloads] list] removeObject:download];
        asked_.erase(download->guid);
        break;
      case download::DownloadItem::MAX_DOWNLOAD_STATE:
        break;
    }
    const BOOL other = before != download.state;
    [[VIDownloads sharedDownloads] changed:other];
    if (other) {
      [[VIDownloads sharedDownloads] saveSoon];
      [[VIDownloads sharedDownloads] isIdle];
    }
  }

  void OnDownloadDestroyed(download::DownloadItem* item) override {
    if (VIDownload* download = Find(item)) {
      download->item = nullptr;
    }
  }

  // net::NetworkChangeNotifier::NetworkChangeObserver:
  void OnNetworkChanged(
      net::NetworkChangeNotifier::ConnectionType type) override {
    if (type != net::NetworkChangeNotifier::CONNECTION_NONE) {
      TryBrokenAgain();
    }
  }

  // --- What the user, or the app, wants of one -------------------------------

  void Take(VIDownload* download) {
    auto asked = asked_.find(download->guid);
    download::DownloadItem* item = download->item;
    if (asked == asked_.end() || !item) {
      return;
    }
    NSString* folder = [VIStore sharedStore].downloadFolder;
    if (!MakeFolder(folder)) {
      LOG(WARNING) << "vi: the downloads' folder cannot be written to";
      folder = [VIStore defaultDownloadFolder];
      if (!MakeFolder(folder)) {
        Say(L(@"Can’t write to the download folder. Choose another one in "
              @"Settings."));
        Refuse(download);
        return;
      }
      Say(L(@"Can’t write to the chosen folder, so the file goes to "
            @"Downloads."));
    }
    const long long needed =
        download.total > 0 ? download.total - download.received : 0;
    const long long room = RoomIn(folder);
    if (room >= 0 && needed + kSpareRoom > room) {
      Say([NSString stringWithFormat:L(@"Not enough space: %1$@ needed, "
                                       @"%2$@ free"),
                                     VISizeText(needed + kSpareRoom),
                                     VISizeText(room)]);
      Refuse(download);
      return;
    }
    // (There may be another of its name since, or another folder was chosen.)
    base::FilePath target = PathOf(download.path);
    const base::FilePath chosen = PathOf(folder);
    std::set<base::FilePath> taken = Taken();
    taken.erase(target);
    if (target.DirName() != chosen || base::PathExists(target)) {
      target = ChooseTarget(chosen, GURL(), std::string(),
                            target.BaseName().value(), std::string(), taken);
      download.path = base::SysUTF8ToNSString(target.value());
    }
    download::DownloadTargetCallback answer = std::move(asked->second);
    asked_.erase(asked);
    download.state = VIDownloadRunning;
    Answer(std::move(answer), target, PartialOf(target));
    if (download->item && download->item->IsPaused()) {
      download->item->Resume(true);
    }
  }

  void Refuse(VIDownload* download) { Remove(download, false); }

  void Remove(VIDownload* download, bool file) {
    [[[VIDownloads sharedDownloads] list] removeObject:download];
    asked_.erase(download->guid);
    download.triesAgain = NO;
    const bool done = download.state == VIDownloadDone;
    if (download::DownloadItem* item = download->item) {
      // (What is not done is given up, and its file deleted.)
      item->RemoveObserver(this);
      download->item = nullptr;
      item->Remove();
    } else if (!done && download->partial.length) {
      [[NSFileManager defaultManager] removeItemAtPath:download->partial
                                                 error:nil];
    }
    if (done && file) {
      [[NSFileManager defaultManager] removeItemAtPath:download.path error:nil];
    }
  }

  void GoOn(VIDownload* download) {
    download->held = NO;
    download->receivedAtTry = download.received;
    download.triesAgain = NO;
    if (download::DownloadItem* item = download->item) {
      if (item->GetState() != download::DownloadItem::INTERRUPTED ||
          item->CanResume()) {
        item->Resume(true);
        return;
      }
    } else if (Revive(download)) {
      return;
    }
    // What the server did not give is asked for anew, from the first address on.
    const GURL url = UrlOf([download->chain objectAtIndex:0]);
    const GURL referrer = UrlOf(download->referrer);
    Remove(download, false);
    if (manager_ && url.SchemeIsHTTPOrHTTPS()) {
      auto parameters = std::make_unique<download::DownloadUrlParameters>(
          url, MISSING_TRAFFIC_ANNOTATION);
      parameters->set_referrer(referrer);
      parameters->set_download_source(download::DownloadSource::RETRY);
      manager_->DownloadUrl(std::move(parameters));
    }
  }

  void Start(content::WebContents* contents, const GURL& url) {
    std::unique_ptr<download::DownloadUrlParameters> parameters =
        content::DownloadRequestUtils::CreateDownloadForWebContentsMainFrame(
            contents, url, MISSING_TRAFFIC_ANNOTATION);
    const GURL page = contents->GetLastCommittedURL();
    const content::Referrer referrer = content::Referrer::SanitizeForRequest(
        url, content::Referrer(page.GetAsReferrer(),
                               network::mojom::ReferrerPolicy::kDefault));
    parameters->set_referrer(referrer.url);
    parameters->set_referrer_policy(
        content::Referrer::ReferrerPolicyForUrlRequest(referrer.policy));
    // (A picture of the page's is there already.)
    parameters->set_prefer_cache(true);
    parameters->set_content_initiated(false);
    parameters->set_download_source(download::DownloadSource::CONTEXT_MENU);
    contents->GetBrowserContext()->GetDownloadManager()->DownloadUrl(
        std::move(parameters));
  }

  // Those that the network broke off, tried again now.
  void TryBrokenAgain() {
    for (VIDownload* download in
         [[[VIDownloads sharedDownloads] list] copy]) {
      if (download.state == VIDownloadFailed && download->item &&
          IsNetworks(download->reason)) {
        download->tries = 0;
        GoOn(download);
      }
    }
  }

 private:
  friend class base::NoDestructor<Downloads>;
  Downloads() = default;
  ~Downloads() override = default;

  static base::FilePath PathOf(NSString* path) {
    return base::FilePath(base::SysNSStringToUTF8(path ?: @""));
  }

  static base::FilePath FolderNow() {
    return PathOf([VIStore sharedStore].downloadFolder);
  }

  static base::FilePath PartialOf(const base::FilePath& target) {
    return target.AddExtensionASCII("crdownload");
  }

  static void Say(NSString* text) {
    [[VIBrowserController sharedController] showNotice:text];
  }

  static void Answer(download::DownloadTargetCallback callback,
                     const base::FilePath& target,
                     const base::FilePath& partial) {
    download::DownloadTargetInfo info;
    info.target_path = target;
    info.intermediate_path = partial;
    info.danger_type = download::DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS;
    info.insecure_download_status =
        download::DownloadItem::InsecureDownloadStatus::SAFE;
    std::move(callback).Run(std::move(info));
  }

  static VIDownload* Named(const std::string& guid) {
    for (VIDownload* download in [[VIDownloads sharedDownloads] list]) {
      if (download->guid == guid) {
        return download;
      }
    }
    return nil;
  }

  static VIDownload* Find(download::DownloadItem* item) {
    return Named(item->GetGuid());
  }

  // The names of those that are not there yet.
  static std::set<base::FilePath> Taken() {
    std::set<base::FilePath> taken;
    for (VIDownload* download in [[VIDownloads sharedDownloads] list]) {
      if (download.state != VIDownloadDone && download.path.length) {
        taken.insert(PathOf(download.path));
      }
    }
    return taken;
  }

  static void Read(VIDownload* download, download::DownloadItem* item) {
    NSMutableArray* chain = [NSMutableArray array];
    for (const GURL& url : item->GetUrlChain()) {
      // (A data: address may be megabytes, and leads nowhere again.)
      [chain addObject:url.SchemeIsHTTPOrHTTPS()
                           ? base::SysUTF8ToNSString(url.spec())
                           : base::SysUTF8ToNSString(
                                 base::StrCat({url.scheme(), ":"}))];
    }
    if (!chain.count) {
      [chain addObject:@""];
    }
    download->chain = chain;
    download->referrer = base::SysUTF8ToNSString(item->GetReferrerUrl().spec());
    download->tab = base::SysUTF8ToNSString(item->GetTabUrl().spec());
    download->etag = base::SysUTF8ToNSString(item->GetETag());
    download->modified = base::SysUTF8ToNSString(item->GetLastModifiedTime());
    download.mimeType = base::SysUTF8ToNSString(item->GetMimeType());
    if (!item->GetTargetFilePath().empty()) {
      download.path =
          base::SysUTF8ToNSString(item->GetTargetFilePath().value());
    }
    if (!item->GetFullPath().empty()) {
      download->partial = base::SysUTF8ToNSString(item->GetFullPath().value());
    }
    download.received = item->GetReceivedBytes();
    download.total = item->GetTotalBytes() > 0 ? item->GetTotalBytes() : -1;
    download.speed = item->IsPaused() ? 0 : item->CurrentSpeed();
    base::TimeDelta left;
    download.secondsLeft =
        !item->IsPaused() && item->TimeRemaining(&left)
            ? static_cast<NSInteger>(std::min<int64_t>(left.InSeconds(), 1e8))
            : -1;
  }

  void TargetChosen(const std::string& guid, const base::FilePath& target) {
    VIDownload* download = Named(guid);
    if (!download || !download->item || !asked_.contains(guid)) {
      return;
    }
    download.path = base::SysUTF8ToNSString(target.value());
    // (What the user asked for in a menu is wanted.)
    const download::DownloadSource source =
        download->item->GetDownloadSource();
    if (source == download::DownloadSource::CONTEXT_MENU ||
        source == download::DownloadSource::RETRY ||
        ![VIStore sharedStore].asksBeforeDownload) {
      Take(download);
      if (download->item) {
        VIShowDownloadBar(download);
      }
      return;
    }
    download->item->Pause();
    download.state = VIDownloadAsked;
    VIShowDownloadBar(download);
    [[VIDownloads sharedDownloads] changed:YES];
  }

  void Failed(VIDownload* download, int reason) {
    download.state = VIDownloadFailed;
    download->reason = reason;
    download.speed = 0;
    download.secondsLeft = -1;
    LOG(WARNING) << "vi: the download broke off at " << download.received
                 << " of " << download.total << ": "
                 << download::DownloadInterruptReasonToString(
                        static_cast<download::DownloadInterruptReason>(reason));
    if (!IsNetworks(reason) || download->tries >= kTries) {
      return;
    }
    download.triesAgain = YES;
    const int now = ++download->tries;
    const int64_t wait = kWaits[now - 1];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, wait * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
                     if (download.triesAgain && download->tries == now &&
                         download.state == VIDownloadFailed && download->item) {
                       Downloads::Get().GoOn(download);
                     }
                   });
  }

  // One of the run before this, given back to content.
  bool Revive(VIDownload* download) {
    content::BrowserContext* context =
        [[VIBrowserController sharedController] browserContext];
    if (!context) {
      return false;
    }
    content::DownloadManager* manager = context->GetDownloadManager();
    std::vector<GURL> chain;
    for (NSString* url in download->chain) {
      chain.push_back(UrlOf(url));
    }
    if (!chain.back().SchemeIsHTTPOrHTTPS() || !download->partial.length) {
      return false;
    }
    auto text = [](NSString* value) {
      return base::SysNSStringToUTF8(value ?: @"");
    };
    download::DownloadItem* item = manager->CreateDownloadItem(
        download->guid, ++last_id_, PathOf(download->partial),
        PathOf(download.path), chain, UrlOf(download->referrer),
        content::StoragePartitionConfig::CreateDefault(context),
        UrlOf(download->tab), GURL(), std::nullopt, text(download.mimeType),
        text(download.mimeType), base::Time::Now(), base::Time(),
        text(download->etag), text(download->modified), download.received,
        std::max(download.total, 0LL), /*hash=*/std::string(),
        download::DownloadItem::INTERRUPTED,
        download::DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS,
        download::DOWNLOAD_INTERRUPT_REASON_CRASH, /*opened=*/false,
        base::Time(), /*transient=*/false, {});
    if (!item) {
      return false;
    }
    // (OnDownloadCreated has it.)
    item->Resume(true);
    return true;
  }

  content::BrowserContext* context_ = nullptr;
  content::DownloadManager* manager_ = nullptr;
  uint32_t last_id_ = download::DownloadItem::kInvalidId;
  // Those whose place content waits for: the question is open.
  std::map<std::string, download::DownloadTargetCallback> asked_;
};

}  // namespace

namespace venetium {

content::DownloadManagerDelegate* GetDownloadManagerDelegate(
    content::BrowserContext* context) {
  Downloads::Get().Attach(context);
  return &Downloads::Get();
}

void StartDownload(content::WebContents* contents, const GURL& url) {
  Downloads::Get().Start(contents, url);
}

}  // namespace venetium

// --- The list ---------------------------------------------------------------

@implementation VIDownloads {
  NSMutableArray* _list;
  BOOL _saysSoon;
  BOOL _savesSoon;
  NSTimeInterval _savedAt;
  // Time in the background asked of iOS for them.
  UIBackgroundTaskIdentifier _extraTime;
  BOOL _behind;
  NSMutableArray* _whenIdle;
  // What had come in when it was last looked at in the background, and since when
  // it is no more than that.
  long long _hadThen;
  NSTimeInterval _quietSince;
}

+ (VIDownloads*)sharedDownloads {
  static VIDownloads* downloads = [[VIDownloads alloc] init];
  return downloads;
}

- (instancetype)init {
  if ((self = [super init])) {
    _extraTime = UIBackgroundTaskInvalid;
    _whenIdle = [NSMutableArray array];
    _list = [NSMutableArray array];
    NSMutableSet* kept = [NSMutableSet set];
    for (NSDictionary* saved in [NSArray
             arrayWithContentsOfFile:[VIStore pathOfFile:@"downloads.plist"]]) {
      if (![saved isKindOfClass:[NSDictionary class]]) {
        continue;
      }
      if (VIDownload* download = [[VIDownload alloc] initWithSaved:saved]) {
        [_list addObject:download];
        if (download->partial.length) {
          [kept addObject:download->partial.lastPathComponent];
        }
      }
    }
    // (What nobody had answered for when the app ended.)
    NSFileManager* files = [NSFileManager defaultManager];
    for (NSString* name in [files contentsOfDirectoryAtPath:WaitingFolder()
                                                      error:nil]) {
      if (![kept containsObject:name]) {
        [files removeItemAtPath:[WaitingFolder()
                                    stringByAppendingPathComponent:name]
                          error:nil];
      }
    }
    // Those that were coming in go on, once the page in front has had its time.
    // (After a run that ended at its start not by themselves, as one of them may
    // be why: the bar has a button for the last one, the list for the others.)
    const BOOL byThemselves = ![[VIStore sharedStore] lastRunEndedAtStart];
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC),
        dispatch_get_main_queue(), ^{
          BOOL shown = NO;
          for (VIDownload* download in [self->_list copy]) {
            if (!download->wasRunning || download->item ||
                download.state != VIDownloadPaused) {
              continue;
            }
            download->wasRunning = NO;
            if (byThemselves) {
              LOG(WARNING) << "vi: a download of the last run goes on, at "
                           << download.received << " of " << download.total;
              [self goOn:download];
            } else if (!shown) {
              shown = YES;
              VIShowDownloadBar(download);
            }
          }
        });
  }
  return self;
}

- (NSMutableArray*)list {
  return _list;
}

- (NSArray*)downloads {
  return [_list copy];
}

// (|now|: more than its bytes has changed.)
- (void)changed:(BOOL)now {
  if (now) {
    [[NSNotificationCenter defaultCenter] postNotificationName:VIDownloadsChanged
                                                        object:nil];
    return;
  }
  if ([NSDate timeIntervalSinceReferenceDate] - _savedAt > kSaveEvery) {
    [self saveSoon];
  }
  if (_saysSoon) {
    return;
  }
  _saysSoon = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4),
                 dispatch_get_main_queue(), ^{
                   self->_saysSoon = NO;
                   [self changed:YES];
                 });
}

- (void)saveSoon {
  if (_savesSoon) {
    return;
  }
  _savesSoon = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2),
                 dispatch_get_main_queue(), ^{
                   self->_savesSoon = NO;
                   [self save];
                 });
}

- (void)save {
  _savedAt = [NSDate timeIntervalSinceReferenceDate];
  NSMutableArray* saved = [NSMutableArray array];
  for (VIDownload* download in _list) {
    // (One that is asked about is not one of the list's yet; and what a page
    // made itself is gone with the page.)
    const BOOL done = download.state == VIDownloadDone;
    if (download.path.length && download.state != VIDownloadAsked &&
        (done || [download.url hasPrefix:@"http"])) {
      [saved addObject:[download saved]];
    }
  }
  [saved writeToFile:[VIStore pathOfFile:@"downloads.plist"] atomically:YES];
}

- (void)take:(VIDownload*)download {
  // (iOS 8 and later ask the user before an app may say that a download is done
  // while one is elsewhere.)
  Class settings = NSClassFromString(@"UIUserNotificationSettings");
  UIApplication* application = [UIApplication sharedApplication];
  if (settings && [application respondsToSelector:@selector
                               (registerUserNotificationSettings:)]) {
    [application
        registerUserNotificationSettings:
            [settings settingsForTypes:(1 << 2) | (1 << 1)  // Alert, sound.
                            categories:nil]];
  }
  Downloads::Get().Take(download);
  [self changed:YES];
  [self saveSoon];
}

- (void)refuse:(VIDownload*)download {
  Downloads::Get().Refuse(download);
  [self changed:YES];
}

- (void)pause:(VIDownload*)download {
  download.triesAgain = NO;
  if (download->item && download.state == VIDownloadRunning) {
    download->item->Pause();
  } else if (download.state == VIDownloadFailed) {
    [self changed:YES];
  }
  [self saveSoon];
}

- (void)goOn:(VIDownload*)download {
  if (download.state != VIDownloadPaused && download.state != VIDownloadFailed) {
    return;
  }
  download->tries = 0;
  Downloads::Get().GoOn(download);
  [self changed:YES];
  [self saveSoon];
}

- (void)remove:(VIDownload*)download withFile:(BOOL)file {
  Downloads::Get().Remove(download, file);
  [self changed:YES];
  [self saveSoon];
  [self isIdle];
}

- (void)removeDone {
  for (VIDownload* download in [_list copy]) {
    if (download.state == VIDownloadDone) {
      Downloads::Get().Remove(download, false);
    }
  }
  [self changed:YES];
  [self saveSoon];
}

- (BOOL)isBusy {
  for (VIDownload* download in _list) {
    if (download.state == VIDownloadRunning || download.triesAgain) {
      return YES;
    }
  }
  return NO;
}

- (void)whenIdle:(void (^)(void))then {
  [_whenIdle addObject:[then copy]];
  [self isIdle];
}

// Nothing comes in any more: the time in the background is given back.
- (void)isIdle {
  if ([self isBusy]) {
    return;
  }
  NSArray* waiting = [_whenIdle copy];
  [_whenIdle removeAllObjects];
  for (void (^then)(void) in waiting) {
    then();
  }
  [self endExtraTime];
}

- (void)done:(VIDownload*)download {
  if (_behind) {
    [self tell:[NSString stringWithFormat:L(@"Downloaded: %@"),
                                          download.name]];
  }
}

- (void)tell:(NSString*)text {
  UILocalNotification* note = [[UILocalNotification alloc] init];
  note.alertBody = text;
  note.soundName = UILocalNotificationDefaultSoundName;
  [[UIApplication sharedApplication] presentLocalNotificationNow:note];
}

// --- The app's life ---------------------------------------------------------

- (void)didEnterBackground {
  _behind = YES;
  [self save];
  if (![self isBusy] || _extraTime != UIBackgroundTaskInvalid) {
    return;
  }
  // (Told that the app is suspended, the network's part closes what comes in.)
  base::PowerMonitorDeviceSource::HoldSuspension(true);
  UIApplication* application = [UIApplication sharedApplication];
  _extraTime = [application beginBackgroundTaskWithExpirationHandler:^{
    LOG(WARNING) << "vi: iOS wants the app to stop: the downloads are held";
    [self tell:L(@"Download paused. It will continue when you open Venetium.")];
    [self stopInBackground];
  }];
  const NSTimeInterval left = application.backgroundTimeRemaining;
  LOG(WARNING) << "vi: downloads go on in the background, "
               << (left > 1e6 ? "for as long as they take"
                              : base::NumberToString(static_cast<int>(left)) +
                                    " s at most");
  _hadThen = -1;
  [self lookInBackground:_extraTime];
}

// (iOS sets no end to it: a server that does not say anything any more, and does
// not close either, would keep the device awake all night.)
- (void)lookInBackground:(UIBackgroundTaskIdentifier)task {
  if (task != _extraTime || _extraTime == UIBackgroundTaskInvalid) {
    return;
  }
  long long had = 0;
  for (VIDownload* download in _list) {
    if (download.state == VIDownloadRunning) {
      had += download.received;
    }
  }
  const NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  if (had != _hadThen) {
    _hadThen = had;
    _quietSince = now;
  } else if (now - _quietSince > kQuietFor) {
    LOG(WARNING) << "vi: nothing comes in any more: the downloads are held";
    [self tell:L(@"Download paused. It will continue when you open Venetium.")];
    [self stopInBackground];
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kLookEvery * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   [self lookInBackground:task];
                 });
}

- (void)stopInBackground {
  for (VIDownload* download in _list) {
    if (download.state == VIDownloadRunning && download->item) {
      download->item->Pause();
      download->held = YES;
    } else if (download.triesAgain) {
      download.triesAgain = NO;
      download->held = YES;
    }
  }
  [self save];
  [self isIdle];
  [self endExtraTime];
}

- (void)endExtraTime {
  base::PowerMonitorDeviceSource::HoldSuspension(false);
  if (_extraTime != UIBackgroundTaskInvalid) {
    const UIBackgroundTaskIdentifier task = _extraTime;
    _extraTime = UIBackgroundTaskInvalid;
    // (After the other threads have closed the connections, which would not
    // outlive the app's sleep.)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2),
                   dispatch_get_main_queue(), ^{
                     [[UIApplication sharedApplication] endBackgroundTask:task];
                   });
  }
}

- (void)didBecomeActive {
  if (!_behind) {
    return;
  }
  _behind = NO;
  [self endExtraTime];
  for (VIDownload* download in [_list copy]) {
    if (download->held) {
      download->held = NO;
      [self goOn:download];
    }
  }
  // (Their connections did not outlive a longer sleep.)
  Downloads::Get().TryBrokenAgain();
}

@end

// --- A size, in words -------------------------------------------------------

NSString* VISizeText(long long bytes) {
  static NSNumberFormatter* format;
  static NSString* language;
  if (!format || ![language isEqualToString:VICurrentLanguage()]) {
    language = [VICurrentLanguage() copy];
    format = [[NSNumberFormatter alloc] init];
    format.locale = [[NSLocale alloc] initWithLocaleIdentifier:language];
    format.numberStyle = NSNumberFormatterDecimalStyle;
    format.usesGroupingSeparator = NO;
  }
  double value = std::max(bytes, 0LL) / 1024.0;
  int unit = 0;
  while (unit < 2 && value >= 1000) {
    value /= 1024;
    ++unit;
  }
  format.maximumFractionDigits = unit == 0 || value >= 100 ? 0
                                 : unit == 2 && value < 10 ? 2
                                                           : 1;
  if (unit == 0) {
    value = bytes > 0 ? std::max(value, 1.0) : 0;
  }
  NSString* number = [format stringFromNumber:[NSNumber numberWithDouble:value]];
  return [NSString stringWithFormat:unit == 0   ? L(@"%@ KB")
                                    : unit == 1 ? L(@"%@ MB")
                                                : L(@"%@ GB"),
                                    number];
}
