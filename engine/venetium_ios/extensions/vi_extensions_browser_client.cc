// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/api/vi_management.h"
#include "venetium_ios/extensions/vi_extensions_browser_client.h"

#include <utility>

#include "base/command_line.h"
#include "base/logging.h"
#include "base/memory/ptr_util.h"
#include "base/no_destructor.h"
#include "base/version.h"
#include "components/value_store/value_store_factory.h"
#include "components/version_info/version_info.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/media_stream_request.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "extensions/browser/api/core_extensions_browser_api_provider.h"
#include "extensions/browser/api/extensions_api_client.h"
#include "extensions/browser/api/messaging/messaging_delegate.h"
#include "extensions/browser/api/runtime/runtime_api_delegate.h"
#include "extensions/browser/api/storage/settings_namespace.h"
#include "extensions/browser/api/storage/value_store_cache.h"
#include "extensions/browser/blocklist.h"
#include "extensions/browser/display_info_provider_base.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_action.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/browser/extension_error.h"
#include "extensions/browser/extension_host_delegate.h"
#include "extensions/browser/extension_management_client.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/forced_extensions/install_stage_tracker.h"
#include "extensions/browser/install_tracker.h"
#include "extensions/browser/kiosk/kiosk_delegate.h"
#include "extensions/browser/safe_browsing_delegate.h"
#include "extensions/browser/scoped_extension_keep_alive.h"
#include "extensions/browser/shared_module_service.h"
#include "extensions/browser/updater/null_extension_cache.h"
#include "extensions/browser/url_request_util.h"
#include "extensions/common/api/runtime.h"
#include "extensions/common/extension.h"
#include "extensions/common/extension_l10n_util.h"
#include "extensions/common/manifest_handlers/options_page_info.h"
#include "extensions/common/url_pattern_set.h"
#include "net/http/http_response_headers.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/mojom/url_loader.mojom.h"
#include "third_party/blink/public/mojom/mediastream/media_stream.mojom.h"
#include "venetium_ios/extensions/api/vi_api.h"
#include "venetium_ios/extensions/api/vi_storage.h"
#include "venetium_ios/extensions/vi_extension_system.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace extensions {

// (Its constructor is this class's only; //chrome's own factory is for a
// Profile.)
class SharedModuleServiceFactory {
 public:
  static std::unique_ptr<SharedModuleService> Create(
      content::BrowserContext* context) {
    return base::WrapUnique(new SharedModuleService(context));
  }
};

}  // namespace extensions

namespace venetium {

extensions::ExtensionWebContentsObserver* PageObserverOf(
    content::WebContents* contents);

namespace {

using extensions::Extension;

// Nobody manages this browser but its user.
class NoManagement : public extensions::ExtensionManagementClient {
 public:
  using Mode = extensions::ManagedInstallationMode;

  bool UpdatesFromWebstore(const Extension& extension) override {
    return extension.from_webstore();
  }
  bool IsInstallationExplicitlyAllowed(const std::string& id) override {
    return true;
  }
  bool IsForceInstalledInLowTrustEnvironment(
      const Extension& extension) override {
    return false;
  }
  const extensions::URLPatternSet& GetPolicyBlockedHosts(
      const Extension* extension) override {
    return extensions::URLPatternSet::Empty();
  }
  const extensions::URLPatternSet& GetPolicyAllowedHosts(
      const Extension* extension) override {
    return extensions::URLPatternSet::Empty();
  }
  bool UsesDefaultPolicyHostRestrictions(const Extension* extension) override {
    return true;
  }
  bool BlocklistedByDefault() const override { return false; }
  GURL GetEffectiveUpdateURL(const Extension& extension) override {
    return GURL();
  }
  bool IsExemptFromMV2DeprecationByPolicy(
      int manifest_version,
      const std::string& extension_id,
      extensions::Manifest::Type type) override {
    return true;
  }
  bool IsAllowedManifestVersion(int manifest_version,
                                const std::string& extension_id,
                                extensions::Manifest::Type type) override {
    return true;
  }
  bool IsAllowedManifestVersion(const Extension* extension) override {
    return true;
  }
  bool IsAllowedManifestType(extensions::Manifest::Type type,
                             const std::string& extension_id) const override {
    return type == extensions::Manifest::Type::kExtension;
  }
  Mode GetInstallationMode(const Extension* extension) override {
    return Mode::kAllowed;
  }
  Mode GetInstallationMode(const std::string& extension_id,
                           const std::string& update_url) override {
    return Mode::kAllowed;
  }
  bool IsInstallationExplicitlyBlocked(const std::string& id) override {
    return false;
  }
  const std::string BlockedInstallMessage(const std::string& id) override {
    return std::string();
  }
  bool IsPermissionSetAllowed(const Extension* extension,
                              const extensions::PermissionSet& set) override {
    return true;
  }
  bool IsPermissionSetAllowed(const std::string& extension_id,
                              const std::string& update_url,
                              const extensions::PermissionSet& set) override {
    return true;
  }
};

class NoKiosk : public extensions::KioskDelegate {
 public:
  bool IsAutoLaunchedKioskApp(const std::string& id) const override {
    return false;
  }
};

class KeepAlive : public extensions::ScopedBrowserContextKeepAlive {};

// Messages: who sent one from a tab, and the tab that one is for. (There are no
// programs beside the browser to speak with: native messaging says so.)
class Messaging : public extensions::MessagingDelegate {
 public:
  PolicyPermission IsNativeMessagingHostAllowed(
      content::BrowserContext* browser_context,
      const std::string& native_host_name) override {
    return PolicyPermission::DISALLOW;
  }
  std::optional<base::DictValue> MaybeGetTabInfo(
      content::WebContents* contents) override {
    if (!contents || TabId(contents) < 0) {
      return std::nullopt;
    }
    return TabValue(contents, nullptr);
  }
  content::WebContents* GetWebContentsByTabId(
      content::BrowserContext* browser_context,
      int tab_id) override {
    return TabById(tab_id);
  }
  std::unique_ptr<extensions::MessagePort> CreateReceiverForNativeApp(
      content::BrowserContext* browser_context,
      base::WeakPtr<extensions::MessagePort::ChannelDelegate> channel_delegate,
      content::RenderFrameHost* source,
      const std::string& extension_id,
      const extensions::PortId& receiver_port_id,
      const std::string& native_app_name,
      bool allow_user_level,
      std::string* error_out) override {
    *error_out = "Specified native messaging host not found.";
    return nullptr;
  }
  void QueryIncognitoConnectability(
      content::BrowserContext* context,
      const Extension* extension,
      content::WebContents* contents,
      const GURL& url,
      base::OnceCallback<void(bool)> callback) override {
    std::move(callback).Run(false);
  }
};

class Display : public extensions::DisplayInfoProviderBase {
 private:
  void UpdateDisplayUnitInfoForPlatform(
      const std::vector<display::Display>& displays,
      DisplayUnitInfoList& units) const override {}
};

class ApiClient : public extensions::ExtensionsAPIClient {
 public:
  void AddAdditionalValueStoreCaches(
      content::BrowserContext* context,
      const scoped_refptr<value_store::ValueStoreFactory>& factory,
      extensions::SettingsChangedCallback observer,
      std::map<extensions::settings_namespace::Namespace,
               raw_ptr<extensions::ValueStoreCache, CtnExperimental>>* caches)
      override {
    AddStorages(factory, caches);
  }

  std::unique_ptr<extensions::DisplayInfoProvider> CreateDisplayInfoProvider()
      const override {
    return std::make_unique<Display>();
  }

  extensions::ManagementAPIDelegate* CreateManagementAPIDelegate()
      const override {
    return CreateManagementDelegate();
  }

  extensions::MessagingDelegate* GetMessagingDelegate() override {
    return &messaging_;
  }

  void AttachWebContentsHelpers(
      content::WebContents* contents) const override {
    PrepareContents(contents);
  }

  // (How many requests declarativeNetRequest stopped, as the badge.)
  void UpdateActionCount(content::BrowserContext* context,
                         const std::string& extension_id,
                         int tab_id,
                         int action_count,
                         bool clear_badge_text) override {
    if (extensions::ExtensionAction* action = Action(context, extension_id)) {
      action->SetDNRActionCount(tab_id, action_count);
      if (clear_badge_text) {
        action->ClearBadgeText(tab_id);
      }
      TellChanged();
    }
  }
  void ClearActionCount(content::BrowserContext* context,
                        const Extension& extension) override {
    if (extensions::ExtensionAction* action =
            Action(context, extension.id())) {
      action->ClearDNRActionCountForAllTabs();
      TellChanged();
    }
  }

 private:
  static extensions::ExtensionAction* Action(content::BrowserContext* context,
                                             const std::string& id) {
    const Extension* const extension =
        extensions::ExtensionRegistry::Get(context)
            ->enabled_extensions()
            .GetByID(id);
    return extension ? extensions::ExtensionActionManager::Get(context)
                           ->GetExtensionAction(*extension)
                     : nullptr;
  }

  Messaging messaging_;
};

class HostDelegate : public extensions::ExtensionHostDelegate {
 public:
  void OnExtensionHostCreated(content::WebContents* contents) override {
    PrepareContents(contents);
  }
  void CreateTab(std::unique_ptr<content::WebContents> contents,
                 const GURL& target_url,
                 const std::string& extension_id,
                 WindowOpenDisposition disposition,
                 const blink::mojom::WindowFeatures& window_features,
                 bool user_gesture) override {
    // (A tab is made by the interface: the contents that were made for it have
    // not gone anywhere yet.)
    if (Interface() && target_url.is_valid()) {
      Interface()->OpenTab(target_url, true, -1);
    }
  }
  void ProcessMediaAccessRequest(content::WebContents* contents,
                                 const content::MediaStreamRequest& request,
                                 content::MediaResponseCallback callback,
                                 const Extension* extension) override {
    std::move(callback).Run(
        blink::mojom::StreamDevicesSet(),
        blink::mojom::MediaStreamRequestResult::PERMISSION_DENIED, nullptr);
  }
  bool CheckMediaAccessPermission(content::RenderFrameHost* frame,
                                  const url::Origin& security_origin,
                                  blink::mojom::MediaStreamType type,
                                  const Extension* extension) override {
    return false;
  }
  content::PictureInPictureResult EnterPictureInPicture(
      content::WebContents* contents) override {
    return content::PictureInPictureResult::kNotSupported;
  }
  void ExitPictureInPicture() override {}
};

class RuntimeDelegate : public extensions::RuntimeAPIDelegate {
 public:
  explicit RuntimeDelegate(content::BrowserContext* context)
      : context_(context) {}

  void AddUpdateObserver(extensions::UpdateObserver* observer) override {}
  void RemoveUpdateObserver(extensions::UpdateObserver* observer) override {}
  void ReloadExtension(const std::string& extension_id) override {
    extensions::ExtensionRegistrar::Get(context_)->ReloadExtension(
        extension_id);
  }
  bool CheckForUpdates(const std::string& extension_id,
                       UpdateCheckCallback callback) override {
    // (Once a day it is done by itself.)
    std::move(callback).Run(UpdateCheckResult(
        extensions::api::runtime::RequestUpdateCheckStatus::kThrottled,
        std::string()));
    return true;
  }
  void OpenURL(const GURL& uninstall_url) override {
    if (Interface() && uninstall_url.SchemeIsHTTPOrHTTPS()) {
      Interface()->OpenTab(uninstall_url, true, -1);
    }
  }
  bool GetPlatformInfo(extensions::api::runtime::PlatformInfo* info) override {
    // (What pages are told: vi_identity.cc says Android.)
    info->os = extensions::api::runtime::PlatformOs::kAndroid;
#if defined(ARCH_CPU_64_BITS)
    info->arch = extensions::api::runtime::PlatformArch::kArm64;
#else
    info->arch = extensions::api::runtime::PlatformArch::kArm;
#endif
    return true;
  }
  bool RestartDevice(std::string* error_message) override {
    *error_message = "Function available only for ChromeOS kiosk mode.";
    return false;
  }
  void OpenOptionsPage(const Extension* extension,
                       content::BrowserContext* browser_context,
                       base::OnceCallback<void(bool)> callback) override {
    const GURL page = extensions::OptionsPageInfo::GetOptionsPage(extension);
    std::move(callback).Run(page.is_valid() && Interface() &&
                            Interface()->OpenTab(page, true, -1));
  }

 private:
  const raw_ptr<content::BrowserContext> context_;
};

}  // namespace

ExtensionsBrowserClientImpl::ExtensionsBrowserClientImpl()
    : api_client_(std::make_unique<ApiClient>()),
      cache_(std::make_unique<extensions::NullExtensionCache>()),
      kiosk_(std::make_unique<NoKiosk>()),
      safe_browsing_(std::make_unique<extensions::SafeBrowsingDelegate>()),
      management_(std::make_unique<NoManagement>()) {
  AddAPIProvider(
      std::make_unique<extensions::CoreExtensionsBrowserAPIProvider>());
  AddAPIProvider(std::make_unique<ApiFunctions>());
}

ExtensionsBrowserClientImpl::~ExtensionsBrowserClientImpl() = default;

// static
ExtensionsBrowserClientImpl* ExtensionsBrowserClientImpl::Create() {
  static base::NoDestructor<ExtensionsBrowserClientImpl> client;
  extensions::ExtensionsBrowserClient::Set(client.get());
  client->Init();
  return client.get();
}

void ExtensionsBrowserClientImpl::SetContext(
    content::BrowserContext* context) {
  context_ = context;
}

void ExtensionsBrowserClientImpl::Init() {}

void ExtensionsBrowserClientImpl::StartTearDown() {
  ending_ = true;
  // (They look at the services of the context, which goes next.)
  if (modules_) {
    modules_->Shutdown();
  }
  if (installs_) {
    installs_->Shutdown();
  }
  modules_.reset();
  installs_.reset();
  stages_.reset();
  blocklist_.reset();
}

bool ExtensionsBrowserClientImpl::IsShuttingDown() {
  return ending_;
}

bool ExtensionsBrowserClientImpl::AreExtensionsDisabled(
    const base::CommandLine& command_line,
    content::BrowserContext* context) {
  return false;
}

bool ExtensionsBrowserClientImpl::IsValidContext(void* context) {
  return context && context == context_;
}

bool ExtensionsBrowserClientImpl::IsSameContext(
    content::BrowserContext* first,
    content::BrowserContext* second) {
  return first == second;
}

bool ExtensionsBrowserClientImpl::HasOffTheRecordContext(
    content::BrowserContext* context) {
  return false;
}

content::BrowserContext* ExtensionsBrowserClientImpl::GetOffTheRecordContext(
    content::BrowserContext* context) {
  return nullptr;
}

content::BrowserContext* ExtensionsBrowserClientImpl::GetOriginalContext(
    content::BrowserContext* context) {
  return context_ ? context_.get() : context;
}

// (content_shell's second context, which Venetium shows nothing of, has none of
// the services.)
content::BrowserContext*
ExtensionsBrowserClientImpl::GetContextRedirectedToOriginal(
    content::BrowserContext* context) {
  return GetContextOwnInstance(context);
}

content::BrowserContext*
ExtensionsBrowserClientImpl::GetContextRedirectedToOriginalWithoutAshInternals(
    content::BrowserContext* context) {
  return GetContextOwnInstance(context);
}

content::BrowserContext* ExtensionsBrowserClientImpl::GetContextOwnInstance(
    content::BrowserContext* context) {
  return context && context == context_ ? context : nullptr;
}

content::BrowserContext* ExtensionsBrowserClientImpl::GetContextForOriginalOnly(
    content::BrowserContext* context) {
  return GetContextOwnInstance(context);
}

bool ExtensionsBrowserClientImpl::AreExtensionsDisabledForContext(
    content::BrowserContext* context) {
  return context != context_;
}

bool ExtensionsBrowserClientImpl::IsGuestSession(
    content::BrowserContext* context) const {
  return false;
}

bool ExtensionsBrowserClientImpl::IsExtensionIncognitoEnabled(
    const extensions::ExtensionId& extension_id,
    content::BrowserContext* context) const {
  return false;
}

bool ExtensionsBrowserClientImpl::IsExtensionIncognitoEnabled(
    const Extension* extension,
    content::BrowserContext* context) const {
  return false;
}

bool ExtensionsBrowserClientImpl::CanExtensionCrossIncognito(
    const Extension* extension,
    content::BrowserContext* context) const {
  return false;
}

base::FilePath ExtensionsBrowserClientImpl::GetBundleResourcePath(
    const network::ResourceRequest& request,
    const base::FilePath& extension_resources_path,
    int* resource_id) const {
  *resource_id = 0;
  return base::FilePath();
}

void ExtensionsBrowserClientImpl::LoadResourceFromResourceBundle(
    const network::ResourceRequest& request,
    mojo::PendingReceiver<network::mojom::URLLoader> loader,
    const base::FilePath& resource_relative_path,
    int resource_id,
    scoped_refptr<net::HttpResponseHeaders> headers,
    mojo::PendingRemote<network::mojom::URLLoaderClient> client) {
  NOTREACHED();
}

bool ExtensionsBrowserClientImpl::AllowCrossRendererResourceLoad(
    const network::ResourceRequest& request,
    network::mojom::RequestDestination destination,
    ui::PageTransition page_transition,
    content::ChildProcessId child_id,
    bool is_incognito,
    const Extension* extension,
    const extensions::ExtensionSet& extensions,
    const extensions::ProcessMap& process_map,
    const GURL& upstream_url) {
  bool allowed = false;
  return extensions::url_request_util::AllowCrossRendererResourceLoad(
             request, destination, page_transition, child_id, is_incognito,
             extension, extensions, process_map, upstream_url, &allowed) &&
         allowed;
}

void ExtensionsBrowserClientImpl::GetEarlyExtensionPrefsObservers(
    content::BrowserContext* context,
    std::vector<extensions::EarlyExtensionPrefsObserver*>* observers) const {}

extensions::ProcessManagerDelegate*
ExtensionsBrowserClientImpl::GetProcessManagerDelegate() const {
  return const_cast<ExtensionsBrowserClientImpl*>(this);
}

mojo::PendingRemote<network::mojom::URLLoaderFactory>
ExtensionsBrowserClientImpl::GetControlledFrameEmbedderURLLoader(
    const url::Origin& app_origin,
    content::FrameTreeNodeId frame_tree_node_id,
    content::BrowserContext* browser_context) {
  return mojo::PendingRemote<network::mojom::URLLoaderFactory>();
}

std::unique_ptr<extensions::ExtensionHostDelegate>
ExtensionsBrowserClientImpl::CreateExtensionHostDelegate() {
  return std::make_unique<HostDelegate>();
}

// (runtime.onInstalled's "chrome_update" and the workers' registration anew.)
bool ExtensionsBrowserClientImpl::DidVersionUpdate(
    content::BrowserContext* context) {
  return false;
}

void ExtensionsBrowserClientImpl::PermitExternalProtocolHandler() {}

bool ExtensionsBrowserClientImpl::IsInDemoMode() {
  return false;
}

bool ExtensionsBrowserClientImpl::IsScreensaverInDemoMode(
    const std::string& app_id) {
  return false;
}

bool ExtensionsBrowserClientImpl::IsRunningInForcedAppMode() {
  return false;
}

bool ExtensionsBrowserClientImpl::IsAppModeForcedForApp(
    const extensions::ExtensionId& id) {
  return false;
}

bool ExtensionsBrowserClientImpl::IsLoggedInAsPublicAccount() {
  return false;
}

extensions::ExtensionSystemProvider*
ExtensionsBrowserClientImpl::GetExtensionSystemFactory() {
  return ExtensionSystemImplFactory::GetInstance();
}

void ExtensionsBrowserClientImpl::RegisterBrowserInterfaceBindersForFrame(
    mojo::BinderMapWithContext<content::RenderFrameHost*>* binder_map,
    content::RenderFrameHost* render_frame_host,
    const Extension* extension) const {}

std::unique_ptr<extensions::RuntimeAPIDelegate>
ExtensionsBrowserClientImpl::CreateRuntimeAPIDelegate(
    content::BrowserContext* context) const {
  return std::make_unique<RuntimeDelegate>(context);
}

const extensions::ComponentExtensionResourceManager*
ExtensionsBrowserClientImpl::GetComponentExtensionResourceManager() {
  return nullptr;
}

void ExtensionsBrowserClientImpl::BroadcastEventToRenderers(
    extensions::events::HistogramValue histogram_value,
    const std::string& event_name,
    base::ListValue args,
    bool dispatch_to_off_the_record_profiles) {
  if (context_) {
    TellExtensions(context_, event_name, std::move(args));
  }
}

extensions::ExtensionCache* ExtensionsBrowserClientImpl::GetExtensionCache() {
  return cache_.get();
}

bool ExtensionsBrowserClientImpl::IsBackgroundUpdateAllowed() {
  return true;
}

bool ExtensionsBrowserClientImpl::IsMinBrowserVersionSupported(
    const std::string& min_version) {
  const base::Version wanted(min_version);
  return !wanted.IsValid() ||
         version_info::GetVersion().CompareTo(wanted) >= 0;
}

void ExtensionsBrowserClientImpl::CreateExtensionWebContentsObserver(
    content::WebContents* web_contents) {
  PrepareContents(web_contents);
}

extensions::ExtensionWebContentsObserver*
ExtensionsBrowserClientImpl::GetExtensionWebContentsObserver(
    content::WebContents* web_contents) {
  return PageObserverOf(web_contents);
}

void ExtensionsBrowserClientImpl::ReportError(
    content::BrowserContext* context,
    std::unique_ptr<extensions::ExtensionError> error) {
  LOG(WARNING) << "vi: an extension's error: " << error->extension_id() << ": "
               << error->message();
}

void ExtensionsBrowserClientImpl::GetTabAndWindowIdForWebContents(
    content::WebContents* web_contents,
    int* tab_id,
    int* window_id) {
  *tab_id = TabId(web_contents);
  *window_id = *tab_id >= 0 ? kTheWindow : -1;
}

extensions::KioskDelegate* ExtensionsBrowserClientImpl::GetKioskDelegate() {
  return kiosk_.get();
}

extensions::SafeBrowsingDelegate*
ExtensionsBrowserClientImpl::GetSafeBrowsingDelegate() {
  return safe_browsing_.get();
}

std::string ExtensionsBrowserClientImpl::GetApplicationLocale() {
  return extension_l10n_util::CurrentLocaleOrDefault();
}

bool ExtensionsBrowserClientImpl::IsExtensionEnabled(
    const extensions::ExtensionId& extension_id,
    content::BrowserContext* context) const {
  return context == context_ &&
         extensions::ExtensionRegistrar::Get(context)->IsExtensionEnabled(
             extension_id);
}

void ExtensionsBrowserClientImpl::SignalContentScriptsLoaded(
    content::BrowserContext* context) {
  scripts_loaded_ = true;
}

bool ExtensionsBrowserClientImpl::IsValidTabId(
    content::BrowserContext* browser_context,
    int tab_id,
    bool include_incognito,
    content::WebContents** web_contents) const {
  content::WebContents* const tab = TabById(tab_id);
  if (web_contents) {
    *web_contents = tab;
  }
  return tab != nullptr;
}

extensions::ScriptExecutor*
ExtensionsBrowserClientImpl::GetScriptExecutorForTab(
    content::WebContents& web_contents) {
  return ExecutorOf(&web_contents);
}

std::unique_ptr<extensions::ScopedBrowserContextKeepAlive>
ExtensionsBrowserClientImpl::CreateUpdaterKeepAlive(
    content::BrowserContext* context) {
  return std::make_unique<KeepAlive>();
}

std::unique_ptr<extensions::ScopedBrowserContextKeepAlive>
ExtensionsBrowserClientImpl::CreateCrxInstallerKeepAlive(
    content::BrowserContext* context) {
  return std::make_unique<KeepAlive>();
}

extensions::ExtensionManagementClient*
ExtensionsBrowserClientImpl::GetExtensionManagementClient(
    content::BrowserContext* context) {
  return management_.get();
}

extensions::Blocklist* ExtensionsBrowserClientImpl::GetBlocklist(
    content::BrowserContext* context) {
  if (!blocklist_) {
    blocklist_ = std::make_unique<extensions::Blocklist>(context);
  }
  return blocklist_.get();
}

extensions::InstallStageTracker*
ExtensionsBrowserClientImpl::GetInstallStageTracker(
    content::BrowserContext* context) {
  if (!stages_) {
    stages_ = std::make_unique<extensions::InstallStageTracker>(context);
  }
  return stages_.get();
}

extensions::InstallTracker* ExtensionsBrowserClientImpl::GetInstallTracker(
    content::BrowserContext* context) {
  if (!installs_) {
    installs_ = std::make_unique<extensions::InstallTracker>(
        context, extensions::ExtensionPrefs::Get(context));
  }
  return installs_.get();
}

extensions::SharedModuleService*
ExtensionsBrowserClientImpl::GetSharedModuleService(
    content::BrowserContext* context) {
  if (!modules_) {
    modules_ = extensions::SharedModuleServiceFactory::Create(context);
  }
  return modules_.get();
}

base::FilePath ExtensionsBrowserClientImpl::GetUserDataDir() {
  return context_ ? context_->GetPath() : base::FilePath();
}

void ExtensionsBrowserClientImpl::CanInstallExtensionByPolicy(
    content::BrowserContext* context,
    const extensions::ExtensionId& extension_id,
    const base::Version& extension_version,
    base::OnceCallback<void(bool, std::u16string)> callback) {
  std::move(callback).Run(true, std::u16string());
}

bool ExtensionsBrowserClientImpl::AreBackgroundPagesAllowedForContext(
    content::BrowserContext* context) const {
  return context == context_;
}

bool ExtensionsBrowserClientImpl::IsExtensionBackgroundPageAllowed(
    content::BrowserContext* context,
    const Extension& extension) const {
  return context == context_;
}

bool ExtensionsBrowserClientImpl::DeferCreatingStartupBackgroundHosts(
    content::BrowserContext* context) const {
  return false;
}

}  // namespace venetium
