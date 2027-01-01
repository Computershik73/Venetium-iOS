// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The browser's half of content's clients: patterned on Chrome's own
// (chrome_content_browser_client*.cc).

#include <memory>
#include <optional>
#include <string>
#include <utility>

#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/system/sys_info.h"
#include "base/task/sequenced_task_runner.h"
#include "components/keyed_service/content/browser_context_dependency_manager.h"
#include "components/prefs/pref_service.h"
#include "components/services/unzip/content/unzip_service.h"
#include "components/services/unzip/in_process_unzipper.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/child_process_host.h"
#include "content/public/browser/child_process_security_policy.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/security_principal.h"
#include "content/public/browser/service_worker_version_base_info.h"
#include "content/public/browser/site_instance.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/browser/shell_browser_context.h"
#include "content/shell/browser/shell_browser_main_parts.h"
#include "content/shell/browser/shell_content_browser_client.h"
#include "content/shell/common/shell_content_client.h"
#include "extensions/browser/api/web_request/web_request_api.h"
#include "extensions/browser/browser_context_keyed_service_factories.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_navigation_throttle.h"
#include "extensions/browser/extension_protocols.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/extension_util.h"
#include "extensions/browser/extension_web_contents_observer.h"
#include "extensions/browser/extension_webkit_preferences.h"
#include "extensions/browser/load_error_reporter.h"
#include "extensions/browser/process_map.h"
#include "extensions/browser/renderer_startup_helper.h"
#include "extensions/browser/service_worker/service_worker_host.h"
#include "extensions/browser/service_worker/service_worker_task_queue.h"
#include "extensions/browser/url_loader_factory_manager.h"
#include "extensions/common/constants.h"
#include "extensions/common/extension.h"
#include "extensions/common/features/feature_developer_mode_only.h"
#include "extensions/common/manifest_handlers/background_info.h"
#include "extensions/common/mojom/event_router.mojom.h"
#include "extensions/common/mojom/frame.mojom.h"
#include "extensions/common/mojom/renderer_host.mojom.h"
#include "extensions/common/mojom/service_worker_host.mojom.h"
#include "extensions/common/switches.h"
#include "services/network/public/cpp/url_loader_factory_builder.h"
#include "services/network/public/mojom/web_transport.mojom.h"
#include "third_party/blink/public/common/associated_interfaces/associated_interface_registry.h"
#include "venetium_ios/extensions/vi_extension_system.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions_browser_client.h"
#include "venetium_ios/extensions/vi_extensions_client.h"
#include "venetium_ios/extensions/vi_extensions_content.h"
#include "venetium_ios/extensions/vi_extensions_prefs.h"

namespace venetium {

namespace {

using extensions::BackgroundInfo;
using extensions::Extension;
using extensions::ExtensionRegistry;
using extensions::WebRequestAPI;

// //extensions' two clients, once, as soon as either half needs them.
void EnsureExtensionsClient() {
  static const bool made = [] {
    ExtensionsClientImpl::Create();
    return true;
  }();
  (void)made;
}

ExtensionsBrowserClientImpl* BrowserClient() {
  static ExtensionsBrowserClientImpl* const client =
      ExtensionsBrowserClientImpl::Create();
  return client;
}

// (content_shell's off-the-record context has none of the services.)
bool HasExtensions(content::BrowserContext* context) {
  return context && context == BrowserClient()->context();
}

WebRequestAPI* WebRequests(content::BrowserContext* context) {
  return HasExtensions(context)
             ? extensions::BrowserContextKeyedAPIFactory<WebRequestAPI>::Get(
                   context)
             : nullptr;
}

// The extension that |scope| is the background worker of.
const Extension* ExtensionOfWorker(const GURL& scope,
                                   content::BrowserContext* context) {
  if (!scope.SchemeIs(extensions::kExtensionScheme) ||
      !HasExtensions(context)) {
    return nullptr;
  }
  const Extension* const extension =
      ExtensionRegistry::Get(context)
          ->enabled_extensions()
          .GetExtensionOrAppByURL(scope);
  return extension && scope == extension->url() &&
                 BackgroundInfo::IsServiceWorkerBased(extension)
             ? extension
             : nullptr;
}

class ExtensionsContentClient : public content::ShellContentClient {
 public:
  // content::ContentClient:
  void AddAdditionalSchemes(Schemes* schemes) override {
    content::ShellContentClient::AddAdditionalSchemes(schemes);
    const char* const scheme = extensions::kExtensionScheme;
    schemes->standard_schemes.push_back(scheme);
    schemes->extension_schemes.push_back(scheme);
    schemes->savable_schemes.push_back(scheme);
    schemes->secure_schemes.push_back(scheme);
    schemes->service_worker_schemes.push_back(scheme);
    schemes->cors_enabled_schemes.push_back(scheme);
    schemes->csp_bypassing_schemes.push_back(scheme);
  }
};

class ExtensionsMainParts : public content::ShellBrowserMainParts {
 public:
  void PostMainMessageLoopRun() override {
    BrowserClient()->StartTearDown();
    content::ShellBrowserMainParts::PostMainMessageLoopRun();
    prefs_.reset();
  }

 protected:
  void InitializeBrowserContexts() override {
    EnsureExtensionsClient();
    // (May be asked for from anywhere; what of it a page may have
    // //extensions decides, by web_accessible_resources.)
    content::ChildProcessSecurityPolicy::GetInstance()
        ->RegisterWebSafeIsolatedScheme(extensions::kExtensionScheme);
    // (Everything is in one process: so is the unzipper, whose service
    // content_shell's utility process does not have.)
    unzip::SetUnzipperLaunchOverrideForTesting(
        base::BindRepeating(&unzip::LaunchInProcessUnzipper));
    BrowserClient();
    extensions::LoadErrorReporter::Init(/*enable_noisy_errors=*/false);
    extensions::EnsureBrowserContextKeyedServiceFactoriesBuilt();
    ExtensionSystemImplFactory::GetInstance();

    auto* const context = new content::ShellBrowserContext(
        false, /*delay_services_creation=*/true);
    set_browser_context(context);
    BrowserClient()->SetContext(context);
    prefs_ = CreateExtensionsPrefs(context);
    extensions::SetCurrentDeveloperMode(
        extensions::util::GetBrowserContextId(context),
        prefs_->GetBoolean(kDeveloperModePref));
    BrowserContextDependencyManager::GetInstance()
        ->CreateBrowserContextServices(context);

    set_off_the_record_browser_context(new content::ShellBrowserContext(true));
    context->GetOriginTrialsControllerDelegate();
    off_the_record_browser_context()->GetOriginTrialsControllerDelegate();

    ExtensionSystemImpl::Get(context)->Start();
  }

 private:
  std::unique_ptr<PrefService> prefs_;
};

// The first pages (the tabs of the last time) wait for what the extensions put
// into them, or block: but not for long.
class WaitForExtensions : public content::NavigationThrottle {
 public:
  explicit WaitForExtensions(content::NavigationThrottleRegistry& registry)
      : content::NavigationThrottle(registry) {}

  ThrottleCheckResult WillStartRequest() override {
    if (BrowserClient()->AreScriptsLoaded()) {
      return PROCEED;
    }
    Look();
    return DEFER;
  }
  const char* GetNameForLogging() override { return "WaitForExtensions"; }

 private:
  void Look() {
    if (BrowserClient()->AreScriptsLoaded() ||
        base::TimeTicks::Now() - began_ > base::Seconds(3)) {
      Resume();
      return;
    }
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE,
        base::BindOnce(&WaitForExtensions::Look, weak_.GetWeakPtr()),
        base::Milliseconds(20));
  }

  const base::TimeTicks began_ = base::TimeTicks::Now();
  base::WeakPtrFactory<WaitForExtensions> weak_{this};
};

class ExtensionsContentBrowserClient
    : public content::ShellContentBrowserClient {
 public:
  using Base = content::ShellContentBrowserClient;

  std::unique_ptr<content::BrowserMainParts> CreateBrowserMainParts(
      bool is_integration_test) override {
    auto parts = std::make_unique<ExtensionsMainParts>();
    set_browser_main_parts(parts.get());
    return parts;
  }

  bool IsHandledURL(const GURL& url) override {
    return url.SchemeIs(extensions::kExtensionScheme) ||
           Base::IsHandledURL(url);
  }

  void OnWebContentsCreated(content::WebContents* contents) override {
    Base::OnWebContentsCreated(contents);
    if (HasExtensions(contents->GetBrowserContext())) {
      PrepareContents(contents);
    }
  }

  void SiteInstanceGotProcessAndSite(
      content::SiteInstance* instance) override {
    Base::SiteInstanceGotProcessAndSite(instance);
    content::BrowserContext* const context =
        instance->GetProcess()->GetBrowserContext();
    const content::SecurityPrincipal& principal =
        instance->GetSecurityPrincipal();
    if (!HasExtensions(context) ||
        !principal.SchemeIs(extensions::kExtensionScheme) ||
        principal.IsSandboxed()) {
      return;
    }
    if (const Extension* extension =
            ExtensionRegistry::Get(context)->enabled_extensions().GetByID(
                principal.GetHost())) {
      extensions::ProcessMap::Get(context)->Insert(
          extension->id(), instance->GetProcess()->GetID());
    }
  }

  void OverrideWebPreferences(
      content::WebContents* contents,
      content::SiteInstance& main_frame_site,
      blink::web_pref::WebPreferences* prefs) override {
    Base::OverrideWebPreferences(contents, main_frame_site, prefs);
    ForExtension(contents, main_frame_site, prefs);
  }
  bool OverrideWebPreferencesAfterNavigation(
      content::WebContents* contents,
      content::SiteInstance& main_frame_site,
      blink::web_pref::WebPreferences* prefs) override {
    const bool changed = Base::OverrideWebPreferencesAfterNavigation(
        contents, main_frame_site, prefs);
    return ForExtension(contents, main_frame_site, prefs) || changed;
  }

  // (A frame of a site in an extension's own page has the site's cookies, as in
  // Chrome.)
  bool ShouldIgnoreSameSiteCookieRestrictionsWhenTopLevel(
      const url::Origin& top_frame_origin,
      bool is_embedded_origin_secure) override {
    return (is_embedded_origin_secure &&
            top_frame_origin.scheme() == extensions::kExtensionScheme) ||
           Base::ShouldIgnoreSameSiteCookieRestrictionsWhenTopLevel(
               top_frame_origin, is_embedded_origin_secure);
  }

  // --- what the pages' half says to this one ---------------------------------

  void ExposeInterfacesToRenderer(
      service_manager::BinderRegistry* registry,
      blink::AssociatedInterfaceRegistry* associated_registry,
      content::RenderProcessHost* host) override {
    Base::ExposeInterfacesToRenderer(registry, associated_registry, host);
    associated_registry->AddInterface<extensions::mojom::RendererHost>(
        base::BindRepeating(&extensions::RendererStartupHelper::BindForRenderer,
                            host->GetID()));
  }
  void RegisterAssociatedInterfaceBindersForRenderFrameHost(
      content::RenderFrameHost& frame,
      blink::AssociatedInterfaceRegistry& registry) override {
    Base::RegisterAssociatedInterfaceBindersForRenderFrameHost(frame, registry);
    const content::ChildProcessId process = frame.GetProcess()->GetID();
    registry.AddInterface<extensions::mojom::RendererHost>(base::BindRepeating(
        &extensions::RendererStartupHelper::BindForRenderer, process));
    registry.AddInterface<extensions::mojom::EventRouter>(base::BindRepeating(
        &extensions::EventRouter::BindForRenderer, process));
    registry.AddInterface<extensions::mojom::LocalFrameHost>(
        base::BindRepeating(
            [](content::RenderFrameHost* frame,
               mojo::PendingAssociatedReceiver<
                   extensions::mojom::LocalFrameHost> receiver) {
              extensions::ExtensionWebContentsObserver::BindLocalFrameHost(
                  std::move(receiver), frame);
            },
            &frame));
  }
  void RegisterAssociatedInterfaceBindersForServiceWorker(
      const content::ServiceWorkerVersionBaseInfo& info,
      blink::AssociatedInterfaceRegistry& registry) override {
    Base::RegisterAssociatedInterfaceBindersForServiceWorker(info, registry);
    registry.AddInterface<extensions::mojom::RendererHost>(base::BindRepeating(
        &extensions::RendererStartupHelper::BindForRenderer, info.process_id));
    registry.AddInterface<extensions::mojom::ServiceWorkerHost>(
        base::BindRepeating(&extensions::ServiceWorkerHost::BindReceiver,
                            info.process_id));
    registry.AddInterface<extensions::mojom::EventRouter>(base::BindRepeating(
        &extensions::EventRouter::BindForRenderer, info.process_id));
  }

  // --- chrome-extension:// ---------------------------------------------------

  mojo::PendingRemote<network::mojom::URLLoaderFactory>
  CreateNonNetworkNavigationURLLoaderFactory(
      const std::string& scheme,
      content::FrameTreeNodeId frame_tree_node_id) override {
    content::WebContents* const contents =
        content::WebContents::FromFrameTreeNodeId(frame_tree_node_id);
    if (scheme == extensions::kExtensionScheme) {
      return contents && HasExtensions(contents->GetBrowserContext())
                 ? extensions::CreateExtensionNavigationURLLoaderFactory(
                       contents->GetBrowserContext(), false)
                 : mojo::PendingRemote<network::mojom::URLLoaderFactory>();
    }
    return Base::CreateNonNetworkNavigationURLLoaderFactory(scheme,
                                                            frame_tree_node_id);
  }
  void RegisterNonNetworkWorkerMainResourceURLLoaderFactories(
      content::BrowserContext* context,
      const std::optional<url::Origin>& initiator,
      network::mojom::RequestDestination destination,
      NonNetworkURLLoaderFactoryMap* factories) override {
    Base::RegisterNonNetworkWorkerMainResourceURLLoaderFactories(
        context, initiator, destination, factories);
    if (HasExtensions(context)) {
      factories->emplace(
          extensions::kExtensionScheme,
          extensions::CreateExtensionWorkerMainResourceURLLoaderFactory(
              context, initiator));
    }
  }
  void RegisterNonNetworkServiceWorkerUpdateURLLoaderFactories(
      content::BrowserContext* context,
      NonNetworkURLLoaderFactoryMap* factories) override {
    Base::RegisterNonNetworkServiceWorkerUpdateURLLoaderFactories(context,
                                                                  factories);
    if (HasExtensions(context)) {
      factories->emplace(
          extensions::kExtensionScheme,
          extensions::CreateExtensionServiceWorkerScriptURLLoaderFactory(
              context));
    }
  }
  void RegisterNonNetworkSubresourceURLLoaderFactories(
      int process_id,
      int frame_id,
      const std::optional<url::Origin>& initiator,
      NonNetworkURLLoaderFactoryMap* factories) override {
    Base::RegisterNonNetworkSubresourceURLLoaderFactories(process_id, frame_id,
                                                          initiator, factories);
    content::RenderProcessHost* const host =
        content::RenderProcessHost::FromID(process_id);
    if (host && HasExtensions(host->GetBrowserContext())) {
      factories->emplace(extensions::kExtensionScheme,
                         extensions::CreateExtensionURLLoaderFactory(
                             host->GetID(), frame_id));
    }
  }
  void OverrideURLLoaderFactoryParams(
      content::BrowserContext* context,
      const url::Origin& origin,
      bool is_for_isolated_world,
      bool is_for_service_worker,
      network::mojom::URLLoaderFactoryParams* params) override {
    Base::OverrideURLLoaderFactoryParams(context, origin, is_for_isolated_world,
                                         is_for_service_worker, params);
    if (HasExtensions(context)) {
      extensions::URLLoaderFactoryManager::OverrideURLLoaderFactoryParams(
          context, origin, is_for_isolated_world, is_for_service_worker,
          params);
    }
  }
  void CreateThrottlesForNavigation(
      content::NavigationThrottleRegistry& registry) override {
    content::NavigationHandle& handle = registry.GetNavigationHandle();
    if (HasExtensions(handle.GetWebContents()->GetBrowserContext())) {
      if (!BrowserClient()->AreScriptsLoaded() &&
          handle.GetURL().SchemeIsHTTPOrHTTPS()) {
        registry.AddThrottle(std::make_unique<WaitForExtensions>(registry));
      }
      registry.AddThrottle(
          std::make_unique<extensions::ExtensionNavigationThrottle>(registry));
    }
    Base::CreateThrottlesForNavigation(registry);
  }

  // --- the background workers ------------------------------------------------

  content::AllowServiceWorkerResult AllowServiceWorker(
      const GURL& scope,
      const net::SiteForCookies& site_for_cookies,
      const std::optional<url::Origin>& top_frame_origin,
      const blink::StorageKey& storage_key,
      const GURL& script_url,
      content::BrowserContext* context) override {
    if (scope.SchemeIs(extensions::kExtensionScheme) &&
        !script_url.is_empty()) {
      const Extension* const extension = ExtensionOfWorker(scope, context);
      if (extension &&
          script_url !=
              BackgroundInfo::GetBackgroundServiceWorkerScriptURL(extension)) {
        return content::AllowServiceWorkerResult::No();
      }
    }
    return Base::AllowServiceWorker(scope, site_for_cookies, top_frame_origin,
                                    storage_key, script_url, context);
  }
  // (An extension's is renewed with the extension.)
  bool ShouldTryToUpdateServiceWorkerRegistration(
      const GURL& scope,
      content::BrowserContext* context) override {
    return !ExtensionOfWorker(scope, context) &&
           Base::ShouldTryToUpdateServiceWorkerRegistration(scope, context);
  }
  bool MayDeleteServiceWorkerRegistration(
      const GURL& scope,
      content::BrowserContext* context) override {
    if (const Extension* extension = ExtensionOfWorker(scope, context)) {
      const base::Version registered =
          extensions::ServiceWorkerTaskQueue::Get(context)
              ->RetrieveRegisteredServiceWorkerVersion(extension->id());
      return !registered.IsValid() || registered != extension->version();
    }
    return Base::MayDeleteServiceWorkerRegistration(scope, context);
  }

  // --- webRequest and declarativeNetRequest ----------------------------------

  void WillCreateURLLoaderFactory(
      content::BrowserContext* context,
      content::RenderFrameHost* frame,
      int render_process_id,
      URLLoaderFactoryType type,
      const url::Origin& request_initiator,
      const net::IsolationInfo& isolation_info,
      std::optional<int64_t> navigation_id,
      ukm::SourceIdObj ukm_source_id,
      network::URLLoaderFactoryBuilder& factory_builder,
      mojo::PendingRemote<network::mojom::TrustedURLLoaderHeaderClient>*
          header_client,
      bool* bypass_redirect_checks,
      bool* disable_secure_dns,
      network::mojom::URLLoaderFactoryOverridePtr* factory_override,
      scoped_refptr<base::SequencedTaskRunner> navigation_response_task_runner)
      override {
    Base::WillCreateURLLoaderFactory(
        context, frame, render_process_id, type, request_initiator,
        isolation_info, navigation_id, ukm_source_id, factory_builder,
        header_client, bypass_redirect_checks, disable_secure_dns,
        factory_override, navigation_response_task_runner);
    if (WebRequestAPI* api = WebRequests(context)) {
      const bool proxied = api->MaybeProxyURLLoaderFactory(
          context, frame, render_process_id, type, std::move(navigation_id),
          ukm_source_id, factory_builder, header_client,
          navigation_response_task_runner, request_initiator);
      if (bypass_redirect_checks && proxied) {
        *bypass_redirect_checks = true;
      }
    }
  }
  bool HasWebRequestAPIProxy(content::BrowserContext* context) override {
    WebRequestAPI* const api = WebRequests(context);
    return api && api->MayHaveProxies();
  }
  bool WillInterceptWebSocket(content::RenderFrameHost* frame) override {
    WebRequestAPI* const api =
        frame ? WebRequests(frame->GetBrowserContext()) : nullptr;
    return api && api->MayHaveProxiesForFrame(frame);
  }
  void CreateWebSocket(
      content::RenderFrameHost* frame,
      WebSocketFactory factory,
      const GURL& url,
      const net::SiteForCookies& site_for_cookies,
      const std::optional<std::string>& user_agent,
      mojo::PendingRemote<network::mojom::WebSocketHandshakeClient> client)
      override {
    if (WebRequestAPI* api =
            frame ? WebRequests(frame->GetBrowserContext()) : nullptr) {
      api->ProxyWebSocket(frame, std::move(factory), url, site_for_cookies,
                          user_agent, std::move(client));
    }
  }
  void WillCreateWebTransport(
      int process_id,
      int frame_routing_id,
      const GURL& url,
      const url::Origin& initiator_origin,
      mojo::PendingRemote<network::mojom::WebTransportHandshakeClient> client,
      WillCreateWebTransportCallback callback) override {
    content::RenderProcessHost* const host =
        content::RenderProcessHost::FromID(process_id);
    WebRequestAPI* const api =
        host ? WebRequests(host->GetBrowserContext()) : nullptr;
    if (!api) {
      std::move(callback).Run(std::move(client), std::nullopt);
      return;
    }
    api->ProxyWebTransport(*host, frame_routing_id, url, initiator_origin,
                           std::move(client), std::move(callback));
  }

 private:
  static bool ForExtension(content::WebContents* contents,
                           content::SiteInstance& site,
                           blink::web_pref::WebPreferences* prefs) {
    const content::SecurityPrincipal& principal = site.GetSecurityPrincipal();
    if (!HasExtensions(contents->GetBrowserContext()) ||
        !principal.SchemeIs(extensions::kExtensionScheme)) {
      return false;
    }
    extension_webkit_preferences::SetPreferences(
        ExtensionRegistry::Get(contents->GetBrowserContext())
            ->enabled_extensions()
            .GetByID(principal.GetHost()),
        prefs);
    return true;
  }
};

}  // namespace

bool AreExtensionsPossible() {
  static const bool possible =
      base::SysInfo::AmountOfTotalPhysicalMemory().InMiB() > 384 &&
      !base::CommandLine::ForCurrentProcess()->HasSwitch(
          extensions::switches::kDisableExtensions);
  return possible;
}

std::unique_ptr<content::ShellContentClient> CreateExtensionsContentClient() {
  return std::make_unique<ExtensionsContentClient>();
}

std::unique_ptr<content::ShellContentBrowserClient>
CreateExtensionsContentBrowserClient() {
  return std::make_unique<ExtensionsContentBrowserClient>();
}

}  // namespace venetium
