// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_update.h"

#include <fcntl.h>
#include <spawn.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>

#include "base/command_line.h"
#include "base/containers/span.h"
#include "base/files/file.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/logging.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/strcat.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/thread_pool.h"
#include "base/threading/sequence_bound.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/storage_partition.h"
#include "crypto/hash.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/base/network_change_notifier.h"
#include "net/base/url_util.h"
#include "net/http/http_response_headers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/cpp/simple_url_loader_stream_consumer.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "url/gurl.h"
#include "venetium_ios/installer/update_key.h"
#include "venetium_ios/installer/update_note.h"
#import "venetium_ios/shell/vi_browser.h"
#include "venetium_ios/shell/vi_crash_log.h"
#import "venetium_ios/shell/vi_downloads.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

NSString* const VIUpdateChanged = @"VIUpdateChanged";

namespace {

constexpr char kLatest[] =
    "https://api.github.com/repos/Computershik73/Venetium-iOS/releases/latest";
constexpr char kPages[] =
    "https://github.com/Computershik73/Venetium-iOS/releases/latest";
constexpr char kInstaller[] = "/usr/libexec/venetium/vi_install";
constexpr char kInstallersLog[] = "/var/log/venetium-update.log";

constexpr int64_t kMB = 1024 * 1024;
constexpr int64_t kLargest = 400 * kMB;
// Beside the package, its copy (the installer's) and what it unpacks to.
constexpr int64_t kSpareRoom = 20 * kMB;
constexpr NSTimeInterval kEvery = 24 * 3600;
// How long nothing is said of an update whose bar the user closed.
constexpr NSTimeInterval kPutOffFor = 3 * 24 * 3600;
// After the start: the page in front goes first.
constexpr int64_t kLookAfter = 25;
constexpr int64_t kTellAfter = 6;
constexpr int kTries = 6;
constexpr int64_t kWaits[kTries] = {2, 5, 15, 30, 60, 60};

NSString* const kVersionKey = @"VIUpdateVersion";
NSString* const kUrlKey = @"VIUpdateURL";
NSString* const kNoteKey = @"VIUpdateNote";
NSString* const kDigestKey = @"VIUpdateDigest";
NSString* const kSizeKey = @"VIUpdateSize";
NSString* const kPageKey = @"VIUpdatePage";
NSString* const kLookedKey = @"VIUpdateLookedAt";
NSString* const kInstallingKey = @"VIUpdateInstalling";
NSString* const kPutOffKey = @"VIUpdatePutOff";
NSString* const kPutOffAtKey = @"VIUpdatePutOffAt";

struct Release {
  std::string version;
  GURL url;
  // In lower case.
  std::string sha256;
  int64_t size = 0;
  std::string page;
  // Where the note is, then the note; empty if there is none, or none that holds.
  GURL note_url;
  std::string note;
};

// The build for TrollStore, which installs its updates (vi_main.cc has the
// same).
bool IsOfTrollStore() {
  return [[NSBundle mainBundle].bundleIdentifier hasSuffix:@".trollstore"];
}

bool IsNewer(const std::string& version, NSString* than) {
  return VICompareVersions(version.c_str(), than.UTF8String) > 0;
}

// Another place to look at, for trying it all out: --vi-update-url.
GURL ReleaseUrl() {
  const std::string other =
      base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
          "vi-update-url");
  return GURL(other.empty() ? kLatest : other);
}

bool MayFetchFrom(const GURL& url) {
  return url.SchemeIs("https") || (url.SchemeIs("http") && net::IsLocalhost(url));
}

// The answer of releases/latest. Nothing in it is taken as it is.
std::optional<Release> ReadRelease(const std::string& json) {
  std::optional<base::DictValue> dict =
      base::JSONReader::ReadDict(json, base::JSON_PARSE_RFC);
  const std::string* tag = dict ? dict->FindString("tag_name") : nullptr;
  const base::ListValue* assets = dict ? dict->FindList("assets") : nullptr;
  if (!tag || !assets) {
    return std::nullopt;
  }
  Release release;
  release.version = tag->starts_with("v") ? tag->substr(1) : *tag;
  if (release.version.empty() || release.version.size() > 60 ||
      release.version.find_first_not_of("0123456789.") != std::string::npos) {
    return std::nullopt;
  }
  release.page = kPages;
  // (The 64-bit one, for iOS 11 and later, is another package.)
#if defined(__LP64__)
  const char* const kEnd =
      IsOfTrollStore() ? "_ios14-TrollStore.tipa" : "_ios11-arm64.deb";
#else
  constexpr char kEnd[] = "_iphoneos-arm.deb";
#endif
  const std::string name =
      base::StrCat({"ru.computershik.venetium_", release.version, kEnd});
  for (const base::Value& value : *assets) {
    const base::DictValue* asset = value.GetIfDict();
    const std::string* called = asset ? asset->FindString("name") : nullptr;
    const std::string* address =
        asset ? asset->FindString("browser_download_url") : nullptr;
    if (!called || !address) {
      continue;
    }
    const GURL url(*address);
    if (!url.is_valid() || !MayFetchFrom(url)) {
      continue;
    }
    if (*called == name + ".sig") {
      release.note_url = url;
    } else if (*called == name) {
      constexpr std::string_view kSha256 = "sha256:";
      const std::string* digest = asset->FindString("digest");
      if (digest && digest->starts_with(kSha256) &&
          digest->size() == kSha256.size() + 64) {
        release.sha256 =
            base::ToLowerASCII(digest->substr(kSha256.size()));
      }
      release.url = url;
      release.size =
          static_cast<int64_t>(asset->FindDouble("size").value_or(0));
    }
  }
  if (!release.url.is_valid() || release.size <= 0 ||
      release.size > kLargest) {
    return std::nullopt;
  }
  return release;
}

// Whether |release|'s note is signed, and of this package.
bool NoteHolds(const Release& release) {
  VIUpdateNote note;
  return VIReadUpdateNote(release.note.data(), release.note.size(),
                          kVIUpdateKey, &note) &&
         note.version == release.version &&
         note.size == static_cast<unsigned long long>(release.size) &&
         base::ToLowerASCII(base::HexEncode(note.sha256)) == release.sha256;
}

// The installer is there, and is root's. (On a system's partition that is mounted
// nosuid, as iOS 14's is with checkra1n, it would run as the browser does.)
bool HasInstaller() {
  if (IsOfTrollStore()) {
    // (There may be a jailbreak's package on the device too; it is not ours.)
    return false;
  }
  struct stat facts;
  struct statfs disk;
  return stat(kInstaller, &facts) == 0 && facts.st_uid == 0 &&
         (facts.st_mode & S_ISUID) && (facts.st_mode & S_IXOTH) &&
         statfs(kInstaller, &disk) == 0 && !(disk.f_flags & MNT_NOSUID);
}

NSString* Folder() {
  return [VIStore pathOfFile:@"update"];
}

base::FilePath PathIn(const char* name) {
  return base::FilePath(base::SysNSStringToUTF8(Folder())).Append(name);
}

// The package's file, on a thread that may wait for the disk.
class Package {
 public:
  // -> how much of it is there already, or -1.
  int64_t Open() {
    base::CreateDirectory(PathIn("package.part").DirName());
    file_.Initialize(PathIn("package.part"), base::File::FLAG_OPEN_ALWAYS |
                                                 base::File::FLAG_WRITE |
                                                 base::File::FLAG_READ);
    at_ = file_.IsValid() ? file_.GetLength() : -1;
    return at_;
  }

  void BeginAgain() {
    file_.SetLength(0);
    at_ = 0;
  }

  bool Write(std::string data) {
    if (!file_.IsValid() ||
        !file_.WriteAndCheck(at_, base::as_byte_span(data))) {
      return false;
    }
    at_ += static_cast<int64_t>(data.size());
    return true;
  }

  void Close() { file_.Close(); }

  // The whole one gets its name, and its note beside it. 1: it is right; 0: it is
  // not, and is deleted; -1: it could not be read.
  int Finish(const std::string& sha256, const std::string& note) {
    file_.Close();
    const base::FilePath part = PathIn("package.part");
    {
      base::File file(part, base::File::FLAG_OPEN | base::File::FLAG_READ);
      std::array<uint8_t, crypto::hash::kSha256Size> digest;
      if (!file.IsValid() ||
          !crypto::hash::HashFile(crypto::hash::kSha256, &file, digest)) {
        return -1;
      }
      if (base::ToLowerASCII(base::HexEncode(digest)) != sha256) {
        file.Close();
        base::DeleteFile(part);
        return 0;
      }
    }
    return base::WriteFile(PathIn("package.sig"), note) &&
                   base::Move(part, PathIn("package.deb"))
               ? 1
               : -1;
  }

  void Delete() {
    file_.Close();
    base::DeletePathRecursively(PathIn("package.deb").DirName());
  }

 private:
  base::File file_;
  int64_t at_ = 0;
};

}  // namespace

@interface VIUpdate ()
@property(nonatomic, readwrite, assign) VIUpdateState state;
@property(nonatomic, readwrite, assign) long long received;
@property(nonatomic, readwrite, copy) NSString* problem;
- (void)found:(const Release*)release asked:(BOOL)asked;
- (void)fetched:(BOOL)right;
- (void)failed:(NSString*)problem;
- (void)changed;
@end

namespace {

// Asks GitHub, and fetches the package.
class Fetcher : public network::SimpleURLLoaderStreamConsumer {
 public:
  static Fetcher& Get() {
    static base::NoDestructor<Fetcher> fetcher;
    return *fetcher;
  }

  // --- The newest release, and its note ----------------------------------------

  bool Look(bool asked) {
    network::SharedURLLoaderFactory* factory = Factory();
    const GURL url = ReleaseUrl();
    if (!factory || check_ || !url.is_valid() || !MayFetchFrom(url)) {
      return false;
    }
    auto request = RequestFor(url);
    request->headers.SetHeader("Accept", "application/vnd.github+json");
    check_ = network::SimpleURLLoader::Create(std::move(request),
                                              MISSING_TRAFFIC_ANNOTATION);
    check_->SetTimeoutDuration(base::Seconds(60));
    check_->DownloadToString(
        factory,
        base::BindOnce(&Fetcher::Looked, base::Unretained(this), asked),
        512 * 1024);
    return true;
  }

  // --- The package -----------------------------------------------------------------

  void Fetch(const Release& release) {
    release_ = release;
    tries_ = 0;
    fetching_ = true;
    Open();
  }

  void Stop() {
    fetching_ = false;
    End();
    package_.AsyncCall(&Package::Close);
  }

  void Delete() {
    Stop();
    package_.AsyncCall(&Package::Delete);
  }

  // network::SimpleURLLoaderStreamConsumer:
  void OnDataReceived(std::string_view data,
                      base::OnceClosure resume) override {
    stalled_.Reset();
    if (had_ + static_cast<int64_t>(data.size()) > release_.size) {
      Stop();
      package_.AsyncCall(&Package::Delete);
      [[VIUpdate sharedUpdate] failed:L(@"The downloaded file is damaged")];
      return;
    }
    package_.AsyncCall(&Package::Write)
        .WithArgs(std::string(data))
        .Then(base::BindOnce(&Fetcher::Written, try_.GetWeakPtr(),
                             static_cast<int64_t>(data.size()),
                             std::move(resume)));
  }

  void OnComplete(bool success) override {
    const int error = loader_->NetError();
    const network::mojom::URLResponseHead* head = loader_->ResponseInfo();
    const int code =
        head && head->headers ? head->headers->response_code() : 0;
    if (had_ == release_.size) {
      End();
      Finish();
      return;
    }
    if (code == 416) {
      package_.AsyncCall(&Package::BeginAgain);
    }
    // (Not there, or not for us: asking again changes nothing.)
    Broken(base::StrCat({net::ErrorToString(error), ", ",
                         base::NumberToString(code)}),
           code == 403 || code == 404 || code == 410);
  }

  void OnRetry(base::OnceClosure start_retry) override {
    std::move(start_retry).Run();
  }

 private:
  friend class base::NoDestructor<Fetcher>;
  Fetcher()
      : package_(base::ThreadPool::CreateSequencedTaskRunner(
            {base::MayBlock(), base::TaskPriority::USER_VISIBLE,
             base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN})) {}
  ~Fetcher() override = default;

  static network::SharedURLLoaderFactory* Factory() {
    content::BrowserContext* context =
        [[VIBrowserController sharedController] browserContext];
    return context ? context->GetDefaultStoragePartition()
                         ->GetURLLoaderFactoryForBrowserProcess()
                         .get()
                   : nullptr;
  }

  static std::unique_ptr<network::ResourceRequest> RequestFor(const GURL& url) {
    auto request = std::make_unique<network::ResourceRequest>();
    request->url = url;
    request->credentials_mode = network::mojom::CredentialsMode::kOmit;
    request->load_flags = net::LOAD_DISABLE_CACHE | net::LOAD_BYPASS_CACHE;
    return request;
  }

  void Looked(bool asked, std::optional<std::string> json) {
    const int error = check_->NetError();
    check_.reset();
    std::optional<Release> release = json ? ReadRelease(*json) : std::nullopt;
    if (!release) {
      LOG(WARNING) << "vi: update: "
                   << (json ? "no release with a package"
                            : net::ErrorToString(error));
      [[VIUpdate sharedUpdate] found:nullptr asked:asked];
      return;
    }
    LOG(WARNING) << "vi: update: the last one is " << release->version;
    network::SharedURLLoaderFactory* factory = Factory();
    if (!release->note_url.is_valid() || release->sha256.empty() ||
        !IsNewer(release->version, [VIUpdate ownVersion]) || !factory) {
      [[VIUpdate sharedUpdate] found:&*release asked:asked];
      return;
    }
    check_ = network::SimpleURLLoader::Create(RequestFor(release->note_url),
                                              MISSING_TRAFFIC_ANNOTATION);
    check_->SetTimeoutDuration(base::Seconds(60));
    check_->DownloadToString(
        factory,
        base::BindOnce(&Fetcher::HasNote, base::Unretained(this), asked,
                       *release),
        1024);
  }

  void HasNote(bool asked, Release release, std::optional<std::string> note) {
    check_.reset();
    release.note = note.value_or("");
    if (!NoteHolds(release)) {
      LOG(WARNING) << "vi: update: it is not signed by its makers";
      release.note.clear();
    }
    [[VIUpdate sharedUpdate] found:&release asked:asked];
  }

  void Open() {
    package_.AsyncCall(&Package::Open)
        .Then(base::BindOnce(&Fetcher::Opened, try_.GetWeakPtr()));
  }

  void Opened(int64_t had) {
    if (!fetching_) {
      return;
    }
    if (had < 0) {
      Broken("the file could not be made", true);
      return;
    }
    had_ = had;
    if (had_ > release_.size) {
      package_.AsyncCall(&Package::BeginAgain);
      had_ = 0;
    }
    [VIUpdate sharedUpdate].received = had_;
    if (had_ == release_.size) {
      Finish();
      return;
    }
    network::SharedURLLoaderFactory* factory = Factory();
    if (!factory) {
      Broken("no network", false);
      return;
    }
    had_at_try_ = had_;
    auto request = RequestFor(release_.url);
    if (had_ > 0) {
      request->headers.SetHeader(
          "Range", base::StrCat({"bytes=", base::NumberToString(had_), "-"}));
    }
    LOG(WARNING) << "vi: update: " << release_.version << " is fetched, "
                 << had_ << " of " << release_.size << " bytes are there";
    loader_ = network::SimpleURLLoader::Create(std::move(request),
                                               MISSING_TRAFFIC_ANNOTATION);
    loader_->SetOnRedirectCallback(base::BindRepeating(
        [](Fetcher* self, const GURL& before, const net::RedirectInfo& redirect,
           const network::mojom::URLResponseHead& head,
           std::vector<std::string>* removed) {
          if (!MayFetchFrom(redirect.new_url)) {
            self->Broken("sent to a place without https", true);
          }
        },
        base::Unretained(this)));
    loader_->SetOnResponseStartedCallback(base::BindOnce(
        [](Fetcher* self, const GURL& url,
           const network::mojom::URLResponseHead& head) {
          // (A server that does not know of parts sends all of it.)
          int64_t first = 0, last = 0, all = 0;
          const bool part =
              head.headers && head.headers->response_code() == 206 &&
              head.headers->GetContentRangeFor206(&first, &last, &all);
          if (self->had_ > 0 && (!part || first != self->had_)) {
            self->had_ = self->had_at_try_ = 0;
            self->package_.AsyncCall(&Package::BeginAgain);
          }
        },
        base::Unretained(this)));
    stalled_.Start(FROM_HERE, base::Seconds(60),
                   base::BindOnce(&Fetcher::Broken, base::Unretained(this),
                                  "nothing came for a minute", false));
    loader_->DownloadAsStream(factory, this);
  }

  void Written(int64_t size, base::OnceClosure resume, bool written) {
    if (!written) {
      Stop();
      [[VIUpdate sharedUpdate] failed:L(@"Not enough space on the device")];
      return;
    }
    had_ += size;
    [VIUpdate sharedUpdate].received = had_;
    [[VIUpdate sharedUpdate] changed];
    std::move(resume).Run();
  }

  // The try at hand ends; what there is of the package stays.
  void End() {
    try_.InvalidateWeakPtrs();
    stalled_.Stop();
    again_.Stop();
    loader_.reset();
  }

  void Broken(const std::string& why, bool final) {
    LOG(WARNING) << "vi: update: " << why << ", at " << had_ << " of "
                 << release_.size;
    End();
    // (One that brought something on is no failure: the next is made soon.)
    tries_ = had_ - had_at_try_ >= kMB / 4 ? 1 : tries_ + 1;
    if (final || tries_ >= kTries) {
      Stop();
      [[VIUpdate sharedUpdate] failed:L(@"Couldn’t download the update")];
      return;
    }
    again_.Start(FROM_HERE, base::Seconds(kWaits[tries_ - 1]),
                 base::BindOnce(&Fetcher::Open, base::Unretained(this)));
  }

  void Finish() {
    fetching_ = false;
    package_.AsyncCall(&Package::Finish)
        .WithArgs(release_.sha256, release_.note)
        .Then(base::BindOnce([](int result) {
          LOG(WARNING) << "vi: update: the package is "
                       << (result == 1   ? "right"
                           : result == 0 ? "wrong"
                                         : "not to be read");
          [[VIUpdate sharedUpdate] fetched:result == 1];
        }));
  }

  Release release_;
  bool fetching_ = false;
  int64_t had_ = 0;
  int64_t had_at_try_ = 0;
  int tries_ = 0;
  std::unique_ptr<network::SimpleURLLoader> check_;
  std::unique_ptr<network::SimpleURLLoader> loader_;
  base::SequenceBound<Package> package_;
  base::OneShotTimer stalled_;
  base::OneShotTimer again_;
  base::WeakPtrFactory<Fetcher> try_{this};
};

// The installer's one line, or what kept it from saying one. (On a thread that
// may wait.)
std::string RunInstaller() {
  int ends[2];
  if (pipe(ends) != 0) {
    return "error: no pipe";
  }
  posix_spawn_file_actions_t files;
  posix_spawn_file_actions_init(&files);
  posix_spawn_file_actions_adddup2(&files, ends[1], STDOUT_FILENO);
  posix_spawnattr_t attributes;
  posix_spawnattr_init(&attributes);
  // (None of the browser's files goes along.)
  posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
  const char* const arguments[] = {kInstaller, nullptr};
  char* const nothing[] = {nullptr};
  pid_t child = 0;
  const int error =
      posix_spawn(&child, kInstaller, &files, &attributes,
                  const_cast<char* const*>(arguments), nothing);
  posix_spawn_file_actions_destroy(&files);
  posix_spawnattr_destroy(&attributes);
  close(ends[1]);
  std::string line = error ? base::StrCat({"error: ", strerror(error)}) : "";
  while (!error && line.find('\n') == std::string::npos && line.size() < 200) {
    fd_set readable;
    FD_ZERO(&readable);
    FD_SET(ends[0], &readable);
    // (It copies 55 MB and reads them twice.)
    timeval wait = {180, 0};
    char piece[64];
    ssize_t got = -1;
    if (select(ends[0] + 1, &readable, nullptr, nullptr, &wait) > 0) {
      got = read(ends[0], piece, sizeof(piece));
    }
    if (got <= 0) {
      line = "error: no answer\n";
      break;
    }
    line.append(piece, static_cast<size_t>(got));
  }
  close(ends[0]);
  return line.substr(0, line.find('\n'));
}

}  // namespace

@implementation VIUpdate {
  std::optional<Release> _release;
  BOOL _toldThisTime;
}

@synthesize state = _state;
@synthesize received = _received;
@synthesize problem = _problem;

+ (VIUpdate*)sharedUpdate {
  static VIUpdate* update = [[VIUpdate alloc] init];
  return update;
}

+ (NSString*)ownVersion {
  return [[NSBundle mainBundle].infoDictionary
             objectForKey:@"CFBundleShortVersionString"]
             ?: @"0";
}

- (NSString*)version {
  return _release ? base::SysUTF8ToNSString(_release->version) : nil;
}

- (long long)size {
  return _release ? _release->size : 0;
}

- (NSString*)page {
  return base::SysUTF8ToNSString(_release ? _release->page : kPages);
}

- (BOOL)installs {
  return _release && !_release->note.empty() && HasInstaller();
}

- (NSTimeInterval)lookedAt {
  return [[NSUserDefaults standardUserDefaults] doubleForKey:kLookedKey];
}

- (void)changed {
  [[NSNotificationCenter defaultCenter] postNotificationName:VIUpdateChanged
                                                      object:nil];
}

- (void)become:(VIUpdateState)state {
  _state = state;
  [self changed];
}

// --- What is kept over a restart --------------------------------------------

- (void)keep {
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  auto set = [defaults](NSString* key, const std::string& value) {
    if (value.empty()) {
      [defaults removeObjectForKey:key];
    } else {
      [defaults setObject:base::SysUTF8ToNSString(value) forKey:key];
    }
  };
  const Release none;
  const Release& release = _release ? *_release : none;
  set(kVersionKey, release.version);
  set(kUrlKey, release.url.spec());
  set(kNoteKey, release.note);
  set(kDigestKey, release.sha256);
  set(kSizeKey, release.size ? base::NumberToString(release.size) : "");
  set(kPageKey, release.page);
}

- (void)load {
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  auto get = [defaults](NSString* key) {
    return base::SysNSStringToUTF8([defaults stringForKey:key] ?: @"");
  };
  Release release;
  release.version = get(kVersionKey);
  release.url = GURL(get(kUrlKey));
  release.note = get(kNoteKey);
  release.sha256 = get(kDigestKey);
  release.page = get(kPageKey);
  base::StringToInt64(get(kSizeKey), &release.size);
  if (release.version.empty()) {
    return;
  }
  if (!IsNewer(release.version, [VIUpdate ownVersion]) || release.size <= 0 ||
      (!release.note.empty() && !NoteHolds(release))) {
    [self forget];
    return;
  }
  _release = release;
  const BOOL whole = !release.note.empty() &&
                     [[NSFileManager defaultManager]
                         fileExistsAtPath:[Folder()
                                              stringByAppendingPathComponent:
                                                  @"package.deb"]];
  _state = whole ? VIUpdateReady : VIUpdateThere;
}

- (void)forget {
  _release.reset();
  _state = VIUpdateNone;
  _received = 0;
  Fetcher::Get().Delete();
  [self keep];
}

// --- The app's life ---------------------------------------------------------

- (void)start {
  // What became of the last installation.
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  NSString* installing = [defaults stringForKey:kInstallingKey];
  [defaults removeObjectForKey:kInstallingKey];
  [self load];
  if (installing) {
    NSString* log = [NSString
        stringWithContentsOfFile:base::SysUTF8ToNSString(kInstallersLog)
                        encoding:NSUTF8StringEncoding
                           error:nil];
    if (log.length > 1500) {
      log = [log substringFromIndex:log.length - 1500];
    }
    LOG(WARNING) << "vi: update: the installer's words:\n"
                 << base::SysNSStringToUTF8(log ?: @"(none)");
    NSString* own = [VIUpdate ownVersion];
    if ([own isEqualToString:installing]) {
      [self after:3
               do:^{
                 [[VIBrowserController sharedController]
                     showNotice:[NSString
                                    stringWithFormat:
                                        L(@"Venetium was updated to %@"), own]];
               }];
    } else {
      _problem = L(@"Couldn’t install the update");
    }
  }
  [self after:kTellAfter
           do:^{
             [self tell];
           }];
  [self after:kLookAfter
           do:^{
             [self lookIfDue];
           }];
}

- (void)after:(int64_t)seconds do:(void (^)(void))what {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC),
                 dispatch_get_main_queue(), what);
}

- (void)didBecomeActive {
  [self after:10
           do:^{
             [self lookIfDue];
           }];
}

- (void)lookIfDue {
  const NSTimeInterval since =
      [NSDate timeIntervalSinceReferenceDate] - self.lookedAt;
  // (A clock that was put back would keep it from ever looking.)
  if ([VIStore sharedStore].looksForUpdates &&
      (since >= kEvery || since < 0) &&
      [UIApplication sharedApplication].applicationState !=
          UIApplicationStateBackground) {
    [self lookAsked:NO];
  }
}

// --- Looking ----------------------------------------------------------------

- (void)look {
  [self lookAsked:YES];
}

- (void)lookAsked:(BOOL)asked {
  if (_state == VIUpdateLooking || _state == VIUpdateFetching ||
      _state == VIUpdateInstalling || !Fetcher::Get().Look(asked)) {
    return;
  }
  _problem = nil;
  [self become:VIUpdateLooking];
}

- (void)found:(const Release*)release asked:(BOOL)asked {
  // (What there was before is there still.)
  VIUpdateState before = VIUpdateNone;
  if (_release) {
    before = [[NSFileManager defaultManager]
                 fileExistsAtPath:[Folder() stringByAppendingPathComponent:
                                                @"package.deb"]]
                 ? VIUpdateReady
                 : VIUpdateThere;
  }
  if (!release) {
    _problem = asked ? L(@"Couldn’t reach GitHub") : nil;
    [self become:before];
    // (Without a network just now, not only on the next day.)
    if (!asked) {
      [self after:3600
               do:^{
                 [self lookIfDue];
               }];
    }
    return;
  }
  [[NSUserDefaults standardUserDefaults]
      setDouble:[NSDate timeIntervalSinceReferenceDate]
         forKey:kLookedKey];
  if (!IsNewer(release->version, [VIUpdate ownVersion])) {
    if (_release) {
      [self forget];
    }
    [self become:VIUpdateNone];
    return;
  }
  if (!_release || _release->version != release->version ||
      _release->sha256 != release->sha256 || _release->note != release->note) {
    if (_release) {
      [self forget];
    }
    _release = *release;
    [self keep];
    before = VIUpdateThere;
    _toldThisTime = NO;
  }
  [self become:before];
  if (before == VIUpdateThere && !asked && self.installs &&
      [VIStore sharedStore].fetchesUpdates &&
      net::NetworkChangeNotifier::GetConnectionType() ==
          net::NetworkChangeNotifier::CONNECTION_WIFI) {
    [self fetch];
    return;
  }
  [self tell];
}

// The bar, once in a run for each version. (Not over a list: the settings say it
// themselves.)
- (void)tell {
  if (_toldThisTime || !_release ||
      (_state != VIUpdateThere && _state != VIUpdateReady)) {
    return;
  }
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  if ([self.version isEqualToString:[defaults stringForKey:kPutOffKey]]) {
    const NSTimeInterval since = [NSDate timeIntervalSinceReferenceDate] -
                                 [defaults doubleForKey:kPutOffAtKey];
    if (since >= 0 && since < kPutOffFor) {
      return;
    }
  }
  _toldThisTime = YES;
  VIShowUpdateBar();
}

- (void)putOff {
  if (!_release ||
      (_state != VIUpdateThere && _state != VIUpdateReady)) {
    return;
  }
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  [defaults setObject:self.version forKey:kPutOffKey];
  [defaults setDouble:[NSDate timeIntervalSinceReferenceDate]
               forKey:kPutOffAtKey];
}

// --- Fetching ---------------------------------------------------------------

- (void)fetch {
  if (!_release || _state != VIUpdateThere) {
    return;
  }
  if (IsOfTrollStore() && _release->url.SchemeIs("https")) {
    // (TrollStore fetches it, asks the user and installs it.)
    NSURL* link = [NSURL
        URLWithString:base::SysUTF8ToNSString(base::StrCat(
                          {"apple-magnifier://install?url=",
                           _release->url.spec()}))];
    if (link && [[UIApplication sharedApplication] openURL:link]) {
      return;
    }
  }
  if (!self.installs) {
    // (As any other file: the user has it installed elsewhere.)
    [[VIBrowserController sharedController]
        openInNewTabAndSelect:base::SysUTF8ToNSString(_release->url.spec())];
    return;
  }
  NSDictionary* facts = [[NSFileManager defaultManager]
      attributesOfFileSystemForPath:Folder().stringByDeletingLastPathComponent
                              error:nil];
  NSNumber* room = [facts objectForKey:NSFileSystemFreeSize];
  // (The installer makes a copy of it.)
  const long long needed = 2 * _release->size + kSpareRoom;
  if (room && room.longLongValue < needed) {
    [self failed:[NSString
                     stringWithFormat:L(@"Not enough space: %1$@ needed, "
                                        @"%2$@ free"),
                                      VISizeText(needed),
                                      VISizeText(room.longLongValue)]];
    return;
  }
  _problem = nil;
  _received = 0;
  [self become:VIUpdateFetching];
  Fetcher::Get().Fetch(*_release);
}

- (void)fetched:(BOOL)right {
  if (!right) {
    [self failed:L(@"The downloaded file is damaged")];
    return;
  }
  [self become:VIUpdateReady];
  _toldThisTime = NO;
  [self tell];
}

- (void)failed:(NSString*)problem {
  _problem = [problem copy];
  [self become:_release ? VIUpdateThere : VIUpdateNone];
}

// --- Installing -------------------------------------------------------------

- (void)install {
  if (_state != VIUpdateReady || !self.installs) {
    return;
  }
  _problem = nil;
  [self become:VIUpdateInstalling];
  LOG(WARNING) << "vi: update: the installer is called";
  dispatch_async(
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSString* line = base::SysUTF8ToNSString(RunInstaller());
        dispatch_async(dispatch_get_main_queue(), ^{
          [self installerSays:line];
        });
      });
}

- (void)installerSays:(NSString*)line {
  LOG(WARNING) << "vi: update: the installer says " << base::SysNSStringToUTF8(line);
  if (![line isEqualToString:@"ready"]) {
    _problem = [line isEqualToString:@"error: no room"]
                   ? L(@"Not enough space on the device")
                   : L(@"Couldn’t install the update");
    // (One that is not what was signed is of no use any more.)
    if ([line hasPrefix:@"error: not"] || [line hasSuffix:@"no such package"]) {
      Fetcher::Get().Delete();
      [self become:VIUpdateThere];
    } else {
      [self become:VIUpdateReady];
    }
    return;
  }
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  [defaults setObject:self.version forKey:kInstallingKey];
  [defaults synchronize];
  // It waits for the end of this process.
  VIBrowserController* browser = [VIBrowserController sharedController];
  [[VIDownloads sharedDownloads] stopInBackground];
  [browser didEnterBackground];
  [browser waitUntilWritten];
  VISetInFront(false);
  LOG(WARNING) << "vi: update: the app ends, to be updated";
  _exit(0);
}

@end
