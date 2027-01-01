// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// What the browser's half of //extensions asks of its embedder.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_BROWSER_CLIENT_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_BROWSER_CLIENT_H_

#include <memory>
#include <string>
#include <vector>

#include "base/memory/raw_ptr.h"
#include "extensions/browser/extensions_browser_client.h"
#include "extensions/browser/process_manager_delegate.h"

namespace extensions {
class ExtensionsAPIClient;
}  // namespace extensions

namespace venetium {

class ExtensionsBrowserClientImpl : public extensions::ExtensionsBrowserClient,
                                    public extensions::ProcessManagerDelegate {
 public:
  ExtensionsBrowserClientImpl();
  ~ExtensionsBrowserClientImpl() override;

  // Once, before there is a browser context.
  static ExtensionsBrowserClientImpl* Create();

  // The one context that has extensions.
  void SetContext(content::BrowserContext* context);
  content::BrowserContext* context() { return context_; }

  // No page is navigated to before the scripts of the extensions are there.
  bool AreScriptsLoaded() const { return scripts_loaded_; }

  // extensions::ExtensionsBrowserClient:
  void Init() override;
  void StartTearDown() override;
  bool IsShuttingDown() override;
  bool AreExtensionsDisabled(const base::CommandLine& command_line,
                             content::BrowserContext* context) override;
  bool IsValidContext(void* context) override;
  bool IsSameContext(content::BrowserContext* first,
                     content::BrowserContext* second) override;
  bool HasOffTheRecordContext(content::BrowserContext* context) override;
  content::BrowserContext* GetOffTheRecordContext(
      content::BrowserContext* context) override;
  content::BrowserContext* GetOriginalContext(
      content::BrowserContext* context) override;
  content::BrowserContext* GetContextRedirectedToOriginal(
      content::BrowserContext* context) override;
  content::BrowserContext* GetContextRedirectedToOriginalWithoutAshInternals(
      content::BrowserContext* context) override;
  content::BrowserContext* GetContextOwnInstance(
      content::BrowserContext* context) override;
  content::BrowserContext* GetContextForOriginalOnly(
      content::BrowserContext* context) override;
  bool AreExtensionsDisabledForContext(
      content::BrowserContext* context) override;
  bool IsGuestSession(content::BrowserContext* context) const override;
  bool IsExtensionIncognitoEnabled(
      const extensions::ExtensionId& extension_id,
      content::BrowserContext* context) const override;
  bool IsExtensionIncognitoEnabled(
      const extensions::Extension* extension,
      content::BrowserContext* context) const override;
  bool CanExtensionCrossIncognito(
      const extensions::Extension* extension,
      content::BrowserContext* context) const override;
  base::FilePath GetBundleResourcePath(
      const network::ResourceRequest& request,
      const base::FilePath& extension_resources_path,
      int* resource_id) const override;
  void LoadResourceFromResourceBundle(
      const network::ResourceRequest& request,
      mojo::PendingReceiver<network::mojom::URLLoader> loader,
      const base::FilePath& resource_relative_path,
      int resource_id,
      scoped_refptr<net::HttpResponseHeaders> headers,
      mojo::PendingRemote<network::mojom::URLLoaderClient> client) override;
  bool AllowCrossRendererResourceLoad(
      const network::ResourceRequest& request,
      network::mojom::RequestDestination destination,
      ui::PageTransition page_transition,
      content::ChildProcessId child_id,
      bool is_incognito,
      const extensions::Extension* extension,
      const extensions::ExtensionSet& extensions,
      const extensions::ProcessMap& process_map,
      const GURL& upstream_url) override;
  void GetEarlyExtensionPrefsObservers(
      content::BrowserContext* context,
      std::vector<extensions::EarlyExtensionPrefsObserver*>* observers)
      const override;
  extensions::ProcessManagerDelegate* GetProcessManagerDelegate()
      const override;
  mojo::PendingRemote<network::mojom::URLLoaderFactory>
  GetControlledFrameEmbedderURLLoader(
      const url::Origin& app_origin,
      content::FrameTreeNodeId frame_tree_node_id,
      content::BrowserContext* browser_context) override;
  std::unique_ptr<extensions::ExtensionHostDelegate>
  CreateExtensionHostDelegate() override;
  bool DidVersionUpdate(content::BrowserContext* context) override;
  void PermitExternalProtocolHandler() override;
  bool IsInDemoMode() override;
  bool IsScreensaverInDemoMode(const std::string& app_id) override;
  bool IsRunningInForcedAppMode() override;
  bool IsAppModeForcedForApp(const extensions::ExtensionId& id) override;
  bool IsLoggedInAsPublicAccount() override;
  extensions::ExtensionSystemProvider* GetExtensionSystemFactory() override;
  void RegisterBrowserInterfaceBindersForFrame(
      mojo::BinderMapWithContext<content::RenderFrameHost*>* binder_map,
      content::RenderFrameHost* render_frame_host,
      const extensions::Extension* extension) const override;
  std::unique_ptr<extensions::RuntimeAPIDelegate> CreateRuntimeAPIDelegate(
      content::BrowserContext* context) const override;
  const extensions::ComponentExtensionResourceManager*
  GetComponentExtensionResourceManager() override;
  void BroadcastEventToRenderers(
      extensions::events::HistogramValue histogram_value,
      const std::string& event_name,
      base::ListValue args,
      bool dispatch_to_off_the_record_profiles) override;
  extensions::ExtensionCache* GetExtensionCache() override;
  bool IsBackgroundUpdateAllowed() override;
  bool IsMinBrowserVersionSupported(const std::string& min_version) override;
  void CreateExtensionWebContentsObserver(
      content::WebContents* web_contents) override;
  extensions::ExtensionWebContentsObserver* GetExtensionWebContentsObserver(
      content::WebContents* web_contents) override;
  void ReportError(content::BrowserContext* context,
                   std::unique_ptr<extensions::ExtensionError> error) override;
  void GetTabAndWindowIdForWebContents(content::WebContents* web_contents,
                                       int* tab_id,
                                       int* window_id) override;
  extensions::KioskDelegate* GetKioskDelegate() override;
  extensions::SafeBrowsingDelegate* GetSafeBrowsingDelegate() override;
  std::string GetApplicationLocale() override;
  bool IsExtensionEnabled(const extensions::ExtensionId& extension_id,
                          content::BrowserContext* context) const override;
  void SignalContentScriptsLoaded(content::BrowserContext* context) override;
  bool IsValidTabId(content::BrowserContext* browser_context,
                    int tab_id,
                    bool include_incognito,
                    content::WebContents** web_contents) const override;
  extensions::ScriptExecutor* GetScriptExecutorForTab(
      content::WebContents& web_contents) override;
  std::unique_ptr<extensions::ScopedBrowserContextKeepAlive>
  CreateUpdaterKeepAlive(content::BrowserContext* context) override;
  std::unique_ptr<extensions::ScopedBrowserContextKeepAlive>
  CreateCrxInstallerKeepAlive(content::BrowserContext* context) override;
  extensions::ExtensionManagementClient* GetExtensionManagementClient(
      content::BrowserContext* context) override;
  extensions::Blocklist* GetBlocklist(
      content::BrowserContext* context) override;
  extensions::InstallStageTracker* GetInstallStageTracker(
      content::BrowserContext* context) override;
  extensions::InstallTracker* GetInstallTracker(
      content::BrowserContext* context) override;
  extensions::SharedModuleService* GetSharedModuleService(
      content::BrowserContext* context) override;
  base::FilePath GetUserDataDir() override;
  void CanInstallExtensionByPolicy(
      content::BrowserContext* context,
      const extensions::ExtensionId& extension_id,
      const base::Version& extension_version,
      base::OnceCallback<void(bool, std::u16string)> callback) override;

  // extensions::ProcessManagerDelegate:
  bool AreBackgroundPagesAllowedForContext(
      content::BrowserContext* context) const override;
  bool IsExtensionBackgroundPageAllowed(
      content::BrowserContext* context,
      const extensions::Extension& extension) const override;
  bool DeferCreatingStartupBackgroundHosts(
      content::BrowserContext* context) const override;

 private:
  raw_ptr<content::BrowserContext> context_ = nullptr;
  bool scripts_loaded_ = false;
  bool ending_ = false;
  std::unique_ptr<extensions::ExtensionsAPIClient> api_client_;
  std::unique_ptr<extensions::ExtensionCache> cache_;
  std::unique_ptr<extensions::KioskDelegate> kiosk_;
  std::unique_ptr<extensions::SafeBrowsingDelegate> safe_browsing_;
  std::unique_ptr<extensions::ExtensionManagementClient> management_;
  std::unique_ptr<extensions::Blocklist> blocklist_;
  std::unique_ptr<extensions::InstallStageTracker> stages_;
  std::unique_ptr<extensions::InstallTracker> installs_;
  std::unique_ptr<extensions::SharedModuleService> modules_;
};

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_BROWSER_CLIENT_H_
