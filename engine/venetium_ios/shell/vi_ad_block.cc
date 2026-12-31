// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_ad_block.h"

#include <CoreFoundation/CoreFoundation.h>
#include <sys/stat.h>

#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/apple/bundle_locations.h"
#include "base/apple/foundation_util.h"
#include "base/apple/scoped_cftyperef.h"
#include "base/files/file.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/stringprintf.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/thread_pool.h"
#include "components/subresource_filter/content/renderer/web_document_subresource_filter_impl.h"
#include "components/subresource_filter/core/common/first_party_origin.h"
#include "components/subresource_filter/core/common/indexed_ruleset.h"
#include "components/subresource_filter/core/common/load_policy.h"
#include "components/subresource_filter/core/common/memory_mapped_ruleset.h"
#include "components/subresource_filter/core/mojom/subresource_filter.mojom.h"
#include "components/url_pattern_index/proto/rules.pb.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/renderer/render_frame.h"
#include "content/public/renderer/render_frame_observer.h"
#include "third_party/blink/public/platform/web_security_origin.h"
#include "third_party/blink/public/platform/web_url.h"
#include "third_party/blink/public/web/web_document_loader.h"
#include "third_party/blink/public/web/web_frame.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace venetium {

namespace {

using subresource_filter::MemoryMappedRuleset;

// The lists' tag for the subresource filter's histograms.
constexpr char kUmaTag[] = "Venetium";

subresource_filter::mojom::ActivationState Blocking() {
  subresource_filter::mojom::ActivationState state;
  state.activation_level = subresource_filter::mojom::ActivationLevel::kEnabled;
  return state;
}

std::string SiteOf(const GURL& url) {
  std::string host(url.host());
  if (host.rfind("www.", 0) == 0) {
    host = host.substr(4);
  }
  return host;
}

// The check reads all of the lists: 8 MB, at each start, while everything else
// waits for the flash and for the processor too. So a file is checked once. The
// one that passed is known by its inode, its size and when it last changed,
// which the kernel keeps and an installation renews.
const CFStringRef kCheckedKey = CFSTR("VIAdBlockListsChecked");

std::string FileIdentity(const base::File& file, int checksum) {
  struct stat info;
  if (!file.IsValid() || fstat(file.GetPlatformFile(), &info) != 0) {
    return std::string();
  }
  return base::StringPrintf(
      "%d %llu %lld %lld", checksum,
      static_cast<unsigned long long>(info.st_ino),
      static_cast<long long>(info.st_size),
      static_cast<long long>(info.st_ctimespec.tv_sec));
}

bool WasChecked(const std::string& identity) {
  base::apple::ScopedCFTypeRef<CFPropertyListRef> checked(
      CFPreferencesCopyAppValue(kCheckedKey,
                                kCFPreferencesCurrentApplication));
  CFStringRef string = base::apple::CFCast<CFStringRef>(checked.get());
  return !identity.empty() && string &&
         base::SysCFStringRefToUTF8(string) == identity;
}

void RememberChecked(const std::string& identity) {
  if (!identity.empty()) {
    CFPreferencesSetAppValue(kCheckedKey,
                             base::SysUTF8ToCFStringRef(identity).get(),
                             kCFPreferencesCurrentApplication);
  }
}

// Off the UI thread: the lists, mapped, if their file is there and its
// checksum (filters/version.txt: the lists' version, then the checksum) is
// right.
scoped_refptr<MemoryMappedRuleset> MapAndVerifyRuleset() {
  base::FilePath dir = base::apple::MainBundlePath().AppendASCII("filters");
  std::string version;
  if (!base::ReadFileToString(dir.AppendASCII("version.txt"), &version)) {
    LOG(WARNING) << "vi: ad block: no lists in " << dir.value();
    return nullptr;
  }
  std::vector<std::string> lines = base::SplitString(
      version, "\n", base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY);
  int checksum = 0;
  if (lines.size() < 2 || !base::StringToInt(lines[1], &checksum)) {
    LOG(WARNING) << "vi: ad block: no checksum in version.txt";
    return nullptr;
  }
  base::File file(dir.AppendASCII("filters.indexed"),
                  base::File::FLAG_OPEN | base::File::FLAG_READ);
  const std::string identity = FileIdentity(file, checksum);
  scoped_refptr<MemoryMappedRuleset> ruleset =
      MemoryMappedRuleset::CreateAndInitialize(std::move(file));
  if (ruleset && !WasChecked(identity)) {
    if (subresource_filter::IndexedRulesetMatcher::Verify(
            ruleset->data(), checksum, kUmaTag)) {
      RememberChecked(identity);
    } else {
      ruleset = nullptr;
    }
  }
  if (!ruleset) {
    LOG(ERROR) << "vi: ad block: the lists fail their check";
    return nullptr;
  }
  LOG(WARNING) << "vi: ad block: " << lines[0] << ", "
               << ruleset->data().size() / 1024 << " KB";
  return ruleset;
}

// A document's filter: Chrome's (WebDocumentSubresourceFilterImpl is final),
// which also counts what it blocks, and with --log-level=0 logs it, as
// Venetium for Windows 10 Mobile does.
class Filter : public blink::WebDocumentSubresourceFilter {
 public:
  Filter(url::Origin origin,
         subresource_filter::mojom::ActivationState state,
         scoped_refptr<const MemoryMappedRuleset> ruleset)
      : impl_(std::move(origin), state, std::move(ruleset),
              base::DoNothing()) {}

  LoadPolicy GetLoadPolicy(const blink::WebURL& url,
                           network::mojom::RequestDestination destination,
                           subresource_filter::ScopedRule* out_rule) override {
    LoadPolicy policy = impl_.GetLoadPolicy(url, destination, out_rule);
    if (policy == kDisallow) {
      LOG(INFO) << "vi: ad block: blocked " << GURL(url).spec();
    }
    return policy;
  }
  LoadPolicy GetLoadPolicyForWebSocketConnect(
      const blink::WebURL& url) override {
    return impl_.GetLoadPolicyForWebSocketConnect(url);
  }
  LoadPolicy GetLoadPolicyForWebTransportConnect(
      const blink::WebURL& url) override {
    return impl_.GetLoadPolicyForWebTransportConnect(url);
  }
  void GetDomainSelectors(
      std::vector<std::string_view>& out_selectors) override {
    impl_.GetDomainSelectors(out_selectors);
  }
  bool MaybeHasStyleRule(uint32_t hash) override {
    return impl_.MaybeHasStyleRule(hash);
  }
  void GetSelectorsByClass(
      std::string_view class_name,
      uint32_t hash,
      std::vector<std::string_view>& out_selectors) override {
    impl_.GetSelectorsByClass(class_name, hash, out_selectors);
  }
  void GetSelectorsById(std::string_view id_name,
                        uint32_t hash,
                        std::vector<std::string_view>& out_selectors) override {
    impl_.GetSelectorsById(id_name, hash, out_selectors);
  }
  bool IsDryRun() override { return impl_.IsDryRun(); }
  uint64_t GetRulesetId() const override { return impl_.GetRulesetId(); }
  void ReportDisallowedLoad() override {
    AdBlock::Get()->CountBlocked();
    impl_.ReportDisallowedLoad();
  }
  bool ShouldLogToConsole() override { return impl_.ShouldLogToConsole(); }

 private:
  subresource_filter::WebDocumentSubresourceFilterImpl impl_;
};

// Each new document of a frame (as Chrome's SubresourceFilterAgent: before
// its subresources load), with the document's origin for the lists'
// third-party rules.
class Agent : public content::RenderFrameObserver {
 public:
  explicit Agent(content::RenderFrame* render_frame)
      : content::RenderFrameObserver(render_frame) {}

  void DidCreateNewDocument() override {
    blink::WebLocalFrame* frame = render_frame()->GetWebFrame();
    blink::WebDocumentLoader* loader = frame->GetDocumentLoader();
    if (!loader) {
      return;
    }
    url::Origin top = frame->Top()->GetSecurityOrigin();
    if (!AdBlock::Get()->BlocksOn(top.GetURL())) {
      return;
    }
    scoped_refptr<const MemoryMappedRuleset> ruleset =
        AdBlock::Get()->RulesetForRenderer();
    if (!ruleset) {
      return;
    }
    // The lists' exceptions for a document ($document, $genericblock), as
    // Chrome's activation throttle asks them.
    GURL url(loader->GetUrl());
    url::Origin parent = frame->Parent()
                             ? url::Origin(frame->Parent()->GetSecurityOrigin())
                             : url::Origin();
    subresource_filter::IndexedRulesetMatcher matcher(ruleset->data());
    if (matcher.ShouldDisableFilteringForDocument(
            url, parent, url_pattern_index::proto::ACTIVATION_TYPE_DOCUMENT)) {
      return;
    }
    subresource_filter::mojom::ActivationState state = Blocking();
    state.generic_blocking_rules_disabled =
        matcher.ShouldDisableFilteringForDocument(
            url, parent,
            url_pattern_index::proto::ACTIVATION_TYPE_GENERICBLOCK);
    loader->SetSubresourceFilter(
        new Filter(frame->GetSecurityOrigin(), state, std::move(ruleset)));
  }

  void OnDestruct() override { delete this; }
};

// A frame whose own address the lists match (an ad's iframe): not loaded,
// and its element collapsed.
class Throttle : public content::NavigationThrottle {
 public:
  using content::NavigationThrottle::NavigationThrottle;

  ThrottleCheckResult WillStartRequest() override { return Check(); }
  ThrottleCheckResult WillRedirectRequest() override { return Check(); }
  const char* GetNameForLogging() override { return "VenetiumAdBlock"; }

 private:
  ThrottleCheckResult Check() {
    content::NavigationHandle* handle = navigation_handle();
    content::RenderFrameHost* parent = handle->GetParentFrame();
    if (!parent ||
        !AdBlock::Get()->BlocksOn(
            parent->GetMainFrame()->GetLastCommittedURL())) {
      return PROCEED;
    }
    base::span<const uint8_t> data = AdBlock::Get()->RulesetData();
    if (data.empty()) {
      return PROCEED;
    }
    subresource_filter::IndexedRulesetMatcher matcher(data);
    if (matcher.GetLoadPolicyForResourceLoad(
            handle->GetURL(),
            subresource_filter::FirstPartyOrigin(
                parent->GetLastCommittedOrigin()),
            url_pattern_index::proto::ELEMENT_TYPE_SUBDOCUMENT,
            /*disable_generic_rules=*/false,
            /*out_rule=*/nullptr) != subresource_filter::LoadPolicy::DISALLOW) {
      return PROCEED;
    }
    AdBlock::Get()->CountBlocked();
    LOG(INFO) << "vi: ad block: blocked frame " << handle->GetURL().spec();
    return BLOCK_REQUEST_AND_COLLAPSE;
  }
};

}  // namespace

// static
AdBlock* AdBlock::Get() {
  static base::NoDestructor<AdBlock> instance;
  return instance.get();
}

AdBlock::AdBlock() = default;
AdBlock::~AdBlock() = default;

void AdBlock::Load() {
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&MapAndVerifyRuleset),
      base::BindOnce(&AdBlock::Loaded, base::Unretained(this)));
}

void AdBlock::Loaded(scoped_refptr<MemoryMappedRuleset> ruleset) {
  // (--vi-no-ad-block: is it the ad block that breaks a site?)
  if (!ruleset ||
      base::CommandLine::ForCurrentProcess()->HasSwitch("vi-no-ad-block")) {
    return;
  }
  base::AutoLock hold(lock_);
  ruleset_ = ruleset.release();
}

void AdBlock::SetEnabled(bool enabled) {
  base::AutoLock hold(lock_);
  enabled_ = enabled;
}

void AdBlock::SetAllowedSites(std::set<std::string> sites) {
  base::AutoLock hold(lock_);
  allowed_sites_ = std::move(sites);
}

bool AdBlock::BlocksOn(const GURL& top_url) {
  if (!top_url.SchemeIsHTTPOrHTTPS()) {
    return false;
  }
  base::AutoLock hold(lock_);
  return enabled_ && ruleset_ && !allowed_sites_.contains(SiteOf(top_url));
}

scoped_refptr<const MemoryMappedRuleset> AdBlock::RulesetForRenderer() {
  base::AutoLock hold(lock_);
  return scoped_refptr<const MemoryMappedRuleset>(ruleset_);
}

base::span<const uint8_t> AdBlock::RulesetData() {
  base::AutoLock hold(lock_);
  return ruleset_ ? ruleset_->data() : base::span<const uint8_t>();
}

int AdBlock::blocked_count() {
  base::AutoLock hold(lock_);
  return blocked_count_;
}

void AdBlock::CountBlocked() {
  base::AutoLock hold(lock_);
  ++blocked_count_;
}

void CreateAdBlockAgent(content::RenderFrame* render_frame) {
  new Agent(render_frame);
}

void AddAdBlockThrottle(content::NavigationThrottleRegistry& registry) {
  if (registry.GetNavigationHandle().IsInMainFrame()) {
    return;
  }
  registry.AddThrottle(std::make_unique<Throttle>(registry));
}

}  // namespace venetium
