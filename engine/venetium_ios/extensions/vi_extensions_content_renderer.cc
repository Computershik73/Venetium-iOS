// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The pages' half of content's clients: patterned on Chrome's own
// (chrome_content_renderer_client.cc, chrome_extensions_renderer_client.cc).

#include <memory>
#include <optional>
#include <string>
#include <utility>

#include "base/no_destructor.h"
#include "chrome/renderer/extensions/api/extension_hooks_delegate.h"
#include "chrome/renderer/extensions/api/tabs_hooks_delegate.h"
#include "content/public/common/isolated_world_ids.h"
#include "content/public/renderer/render_frame.h"
#include "content/public/renderer/render_frame_observer.h"
#include "content/shell/renderer/shell_content_renderer_client.h"
#include "extensions/common/constants.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest_handlers/web_accessible_resources_info.h"
#include "extensions/grit/extensions_renderer_generated_resources.h"
#include "extensions/renderer/api/core_extensions_renderer_api_provider.h"
#include "extensions/renderer/bindings/api_bindings_system.h"
#include "extensions/renderer/dispatcher.h"
#include "extensions/renderer/extensions_renderer_api_provider.h"
#include "extensions/renderer/extensions_renderer_client.h"
#include "extensions/renderer/lazy_background_page_native_handler.h"
#include "extensions/renderer/module_system.h"
#include "extensions/renderer/native_extension_bindings_system.h"
#include "extensions/renderer/renderer_extension_registry.h"
#include "extensions/renderer/resource_bundle_source_map.h"
#include "extensions/renderer/script_context.h"
#include "services/service_manager/public/cpp/binder_registry.h"
#include "venetium_ios/extensions/vi_extensions_content.h"

namespace venetium {

namespace {

// chrome.* that is in Chrome's own code and not in //extensions.
class ApiProvider : public extensions::ExtensionsRendererAPIProvider {
 public:
  void RegisterNativeHandlers(
      extensions::ModuleSystem* module_system,
      extensions::NativeExtensionBindingsSystem* bindings_system,
      extensions::V8SchemaRegistry* v8_schema_registry,
      extensions::ScriptContext* context) const override {
    module_system->RegisterNativeHandler(
        "lazy_background_page",
        std::make_unique<extensions::LazyBackgroundPageNativeHandler>(context));
  }
  void AddBindingsSystemHooks(
      extensions::Dispatcher* dispatcher,
      extensions::NativeExtensionBindingsSystem* bindings_system)
      const override {
    extensions::APIBindingsSystem* const bindings =
        bindings_system->api_system();
    bindings->RegisterHooksDelegate(
        "extension", std::make_unique<extensions::ExtensionHooksDelegate>(
                         bindings_system->messaging_service()));
    bindings->RegisterHooksDelegate(
        "tabs", std::make_unique<extensions::TabsHooksDelegate>(
                    bindings_system->messaging_service()));
  }
  void PopulateSourceMap(
      extensions::ResourceBundleSourceMap* source_map) const override {
    source_map->RegisterSource(
        "action", IDR_EXTENSIONS_RENDERER_GENERATED_ACTION_CUSTOM_BINDINGS_JS);
    source_map->RegisterSource(
        "browserAction",
        IDR_EXTENSIONS_RENDERER_GENERATED_BROWSER_ACTION_CUSTOM_BINDINGS_JS);
    source_map->RegisterSource(
        "pageAction",
        IDR_EXTENSIONS_RENDERER_GENERATED_PAGE_ACTION_CUSTOM_BINDINGS_JS);
  }
  void EnableCustomElementAllowlist() const override {}
  void RequireWebViewModules(
      extensions::ScriptContext* context) const override {}
};

class RendererClient : public extensions::ExtensionsRendererClient {
 public:
  RendererClient() {
    AddAPIProvider(
        std::make_unique<extensions::CoreExtensionsRendererAPIProvider>());
    AddAPIProvider(std::make_unique<ApiProvider>());
  }

  bool IsIncognitoProcess() const override { return false; }
  int GetLowestIsolatedWorldId() const override {
    return content::ISOLATED_WORLD_ID_CONTENT_END + 2;
  }
};

RendererClient& Client() {
  static base::NoDestructor<RendererClient> client;
  return *client;
}

// Binds what //extensions offers of a frame.
class FrameInterfaces : public content::RenderFrameObserver {
 public:
  explicit FrameInterfaces(content::RenderFrame* frame)
      : content::RenderFrameObserver(frame) {}

  service_manager::BinderRegistry* registry() { return &registry_; }

  // content::RenderFrameObserver:
  void OnInterfaceRequestForFrame(
      const std::string& name,
      mojo::ScopedMessagePipeHandle* pipe) override {
    registry_.TryBindInterface(name, pipe);
  }
  void OnDestruct() override { delete this; }

 private:
  service_manager::BinderRegistry registry_;
};

class ExtensionsContentRendererClient
    : public content::ShellContentRendererClient {
 public:
  using Base = content::ShellContentRendererClient;

  void RenderThreadStarted() override {
    Base::RenderThreadStarted();
    // (ExtensionsClient the browser's half has made: it is one process.)
    extensions::ExtensionsRendererClient::Set(&Client());
    Client().RenderThreadStarted();
  }
  void RenderFrameCreated(content::RenderFrame* frame) override {
    Base::RenderFrameCreated(frame);
    Client().RenderFrameCreated(frame, (new FrameInterfaces(frame))->registry());
  }
  void WebViewCreated(blink::WebView* view,
                      bool was_created_by_renderer,
                      const url::Origin* outermost_origin) override {
    Base::WebViewCreated(view, was_created_by_renderer, outermost_origin);
    Client().WebViewCreated(view, outermost_origin);
  }
  void RunScriptsAtDocumentStart(content::RenderFrame* frame) override {
    Base::RunScriptsAtDocumentStart(frame);
    Client().RunScriptsAtDocumentStart(frame);
  }
  void RunScriptsAtDocumentEnd(content::RenderFrame* frame) override {
    Base::RunScriptsAtDocumentEnd(frame);
    Client().RunScriptsAtDocumentEnd(frame);
  }
  void RunScriptsAtDocumentIdle(content::RenderFrame* frame) override {
    Base::RunScriptsAtDocumentIdle(frame);
    Client().RunScriptsAtDocumentIdle(frame);
  }
  void WillSendRequest(blink::WebLocalFrame* frame,
                       ui::PageTransition transition_type,
                       const blink::WebURL& upstream_url,
                       const blink::WebURL& target_url,
                       const net::SiteForCookies& site_for_cookies,
                       const url::Origin* initiator_origin,
                       GURL* new_url) override {
    Client().WillSendRequest(frame, transition_type, upstream_url, target_url,
                             site_for_cookies, initiator_origin, new_url);
    if (new_url->is_empty()) {
      Base::WillSendRequest(frame, transition_type, upstream_url, target_url,
                            site_for_cookies, initiator_origin, new_url);
    }
  }
  // (By the context that is running, not by the process.)
  bool AllowPopup() override {
    return Client().AllowPopup() || Base::AllowPopup();
  }

  bool IsSafeRedirectTarget(
      const GURL& from,
      const GURL& to,
      const std::optional<url::Origin>& initiator) override {
    if (to.SchemeIs(extensions::kExtensionScheme)) {
      scoped_refptr<const extensions::Extension> extension =
          extensions::RendererExtensionRegistry::Get()
              ->GetRefCountedExtensionOrAppByURL(to, /*include_guid=*/true);
      return extension &&
             (extensions::WebAccessibleResourcesInfo::
                  IsResourceWebAccessibleRedirect(extension.get(), to,
                                                  initiator, from) ||
              extension->guid() == from.GetHost());
    }
    return Base::IsSafeRedirectTarget(from, to, initiator);
  }

  // --- the background workers, each on its own thread ------------------------

  // (The scripts that an extension's bindings are made of are V8's "extensions",
  // which a worker has none of otherwise. A site's worker gets none here either.)
  bool AllowScriptExtensionForServiceWorker(
      const url::Origin& script_origin) override {
    return script_origin.scheme() == extensions::kExtensionScheme ||
           Base::AllowScriptExtensionForServiceWorker(script_origin);
  }
  void DidInitializeServiceWorkerContextOnWorkerThread(
      blink::WebServiceWorkerContextProxy* proxy,
      const GURL& scope,
      const GURL& script_url) override {
    Client().dispatcher()->DidInitializeServiceWorkerContextOnWorkerThread(
        proxy, scope, script_url);
  }
  void WillEvaluateServiceWorkerOnWorkerThread(
      blink::WebServiceWorkerContextProxy* proxy,
      v8::Local<v8::Context> context,
      int64_t version,
      const GURL& scope,
      const GURL& script_url,
      const blink::ServiceWorkerToken& token) override {
    Client().dispatcher()->WillEvaluateServiceWorkerOnWorkerThread(
        proxy, context, version, scope, script_url, token);
  }
  void DidStartServiceWorkerContextOnWorkerThread(
      int64_t version,
      const GURL& scope,
      const GURL& script_url,
      const blink::ServiceWorkerToken& token) override {
    Client().dispatcher()->DidStartServiceWorkerContextOnWorkerThread(
        version, scope, script_url, token);
  }
  void WillDestroyServiceWorkerContextOnWorkerThread(
      v8::Local<v8::Context> context,
      int64_t version,
      const GURL& scope,
      const GURL& script_url,
      const blink::ServiceWorkerToken& token) override {
    Client().dispatcher()->WillDestroyServiceWorkerContextOnWorkerThread(
        context, version, scope, script_url, token);
  }
  bool ShouldNotifyServiceWorkerOnWebSocketActivity(
      v8::Local<v8::Context> context) override {
    return extensions::Dispatcher::ShouldNotifyServiceWorkerOnWebSocketActivity(
        context);
  }
};

}  // namespace

std::unique_ptr<content::ShellContentRendererClient>
CreateExtensionsContentRendererClient() {
  return std::make_unique<ExtensionsContentRendererClient>();
}

}  // namespace venetium
