// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/api/vi_web_navigation.h"

#include <memory>
#include <string>
#include <utility>

#include "base/time/time.h"
#include "base/values.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "content/public/common/referrer.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_api_frame_id_map.h"
#include "extensions/common/api/extension_types.h"
#include "net/base/net_errors.h"
#include "ui/base/page_transition_types.h"
#include "venetium_ios/extensions/api/vi_api.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"

namespace venetium {

namespace {

using Frames = extensions::ExtensionApiFrameIdMap;
namespace types = extensions::api::extension_types;

double Now() {
  return base::Time::Now().InMillisecondsFSinceUnixEpoch();
}

const char* TransitionName(ui::PageTransition transition) {
  return ui::PageTransitionGetCoreTransitionString(transition);
}

class NavigationWatcher
    : public content::WebContentsObserver,
      public content::WebContentsUserData<NavigationWatcher> {
 public:
  ~NavigationWatcher() override = default;

  // content::WebContentsObserver:
  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (!Listened("webNavigation.onBeforeNavigate") ||
        handle->IsSameDocument()) {
      return;
    }
    Tell("webNavigation.onBeforeNavigate", handle->GetURL(), OfHandle(handle));
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (!handle->HasCommitted() || handle->IsErrorPage()) {
      if (Listened("webNavigation.onErrorOccurred")) {
        base::DictValue details = OfHandle(handle);
        details.Set("error", net::ErrorToString(handle->GetNetErrorCode()));
        Tell("webNavigation.onErrorOccurred", handle->GetURL(),
             std::move(details));
      }
      if (!handle->HasCommitted()) {
        return;
      }
    }
    const char* name = "webNavigation.onCommitted";
    if (handle->IsSameDocument()) {
      const GURL& before = handle->GetPreviousPrimaryMainFrameURL();
      name = handle->IsInPrimaryMainFrame() &&
                     before.EqualsIgnoringRef(handle->GetURL()) &&
                     before != handle->GetURL()
                 ? "webNavigation.onReferenceFragmentUpdated"
                 : "webNavigation.onHistoryStateUpdated";
    }
    if (!Listened(name)) {
      return;
    }
    base::DictValue details = OfFrame(handle->GetRenderFrameHost());
    details.Set("transitionType", TransitionName(handle->GetPageTransition()));
    base::ListValue qualifiers;
    if (handle->GetPageTransition() & ui::PAGE_TRANSITION_CLIENT_REDIRECT) {
      qualifiers.Append("client_redirect");
    }
    if (handle->WasServerRedirect()) {
      qualifiers.Append("server_redirect");
    }
    if (handle->GetPageTransition() & ui::PAGE_TRANSITION_FORWARD_BACK) {
      qualifiers.Append("forward_back");
    }
    if (handle->GetPageTransition() & ui::PAGE_TRANSITION_FROM_ADDRESS_BAR) {
      qualifiers.Append("from_address_bar");
    }
    details.Set("transitionQualifiers", std::move(qualifiers));
    Tell(name, handle->GetURL(), std::move(details));
  }

  void DOMContentLoaded(content::RenderFrameHost* frame) override {
    if (Listened("webNavigation.onDOMContentLoaded") &&
        !frame->IsErrorDocument()) {
      Tell("webNavigation.onDOMContentLoaded", frame->GetLastCommittedURL(),
           OfFrame(frame));
    }
  }

  void DidFinishLoad(content::RenderFrameHost* frame, const GURL&) override {
    if (Listened("webNavigation.onCompleted") && !frame->IsErrorDocument()) {
      Tell("webNavigation.onCompleted", frame->GetLastCommittedURL(),
           OfFrame(frame));
    }
  }

  void DidFailLoad(content::RenderFrameHost* frame,
                   const GURL& url,
                   int error) override {
    if (Listened("webNavigation.onErrorOccurred")) {
      base::DictValue details = OfFrame(frame);
      details.Set("error", net::ErrorToString(error));
      Tell("webNavigation.onErrorOccurred", url, std::move(details));
    }
  }

  void DidOpenRequestedURL(content::WebContents* opened,
                           content::RenderFrameHost* source,
                           const GURL& url,
                           const content::Referrer& referrer,
                           WindowOpenDisposition disposition,
                           ui::PageTransition transition,
                           bool started_from_context_menu,
                           bool renderer_initiated) override {
    if (!Listened("webNavigation.onCreatedNavigationTarget")) {
      return;
    }
    base::DictValue details;
    details.Set("sourceTabId", TabId(web_contents()));
    details.Set("sourceProcessId", source->GetProcess()->GetDeprecatedID());
    details.Set("sourceFrameId", Frames::GetFrameId(source));
    details.Set("url", url.spec());
    details.Set("tabId", TabId(opened));
    details.Set("timeStamp", Now());
    Tell("webNavigation.onCreatedNavigationTarget", url, std::move(details));
  }

 private:
  friend class content::WebContentsUserData<NavigationWatcher>;

  explicit NavigationWatcher(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<NavigationWatcher>(*contents) {}

  bool Listened(const char* name) {
    extensions::EventRouter* const router =
        extensions::EventRouter::Get(web_contents()->GetBrowserContext());
    return router && router->HasEventListener(name);
  }

  base::DictValue OfHandle(content::NavigationHandle* handle) {
    base::DictValue details;
    details.Set("tabId", TabId(web_contents()));
    details.Set("url", handle->GetURL().spec());
    details.Set("processId", -1);
    details.Set("frameId", Frames::GetFrameId(handle));
    details.Set("parentFrameId", Frames::GetParentFrameId(handle));
    details.Set("frameType", types::ToString(Frames::GetFrameType(handle)));
    details.Set("documentLifecycle",
                types::ToString(Frames::GetDocumentLifecycle(handle)));
    details.Set("timeStamp", Now());
    return details;
  }

  base::DictValue OfFrame(content::RenderFrameHost* frame);

  void Tell(const char* name, const GURL& url, base::DictValue details) {
    auto event = std::make_unique<extensions::Event>(
        extensions::events::FOR_TEST, name,
        base::ListValue().Append(std::move(details)),
        web_contents()->GetBrowserContext());
    event->filter_info = extensions::mojom::EventFilteringInfo::New();
    event->filter_info->url = url;
    extensions::EventRouter::Get(web_contents()->GetBrowserContext())
        ->BroadcastEvent(std::move(event));
  }

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(NavigationWatcher);

base::DictValue FrameValue(content::WebContents* tab,
                           content::RenderFrameHost* frame) {
  base::DictValue value;
  value.Set("tabId", TabId(tab));
  value.Set("url", frame->GetLastCommittedURL().spec());
  value.Set("processId", frame->GetProcess()->GetDeprecatedID());
  value.Set("frameId", Frames::GetFrameId(frame));
  value.Set("parentFrameId", Frames::GetParentFrameId(frame));
  value.Set("documentId", Frames::GetDocumentId(frame).ToString());
  if (content::RenderFrameHost* parent = frame->GetParent()) {
    value.Set("parentDocumentId", Frames::GetDocumentId(parent).ToString());
  }
  value.Set("frameType", types::ToString(Frames::GetFrameType(frame)));
  value.Set("documentLifecycle",
            types::ToString(Frames::GetDocumentLifecycle(frame)));
  return value;
}

base::DictValue NavigationWatcher::OfFrame(content::RenderFrameHost* frame) {
  base::DictValue details = FrameValue(web_contents(), frame);
  details.Set("timeStamp", Now());
  return details;
}

using Action = ExtensionFunction::ResponseAction;

Action GetFrame(Call& call) {
  const base::DictValue& details = call.Dict(0);
  content::RenderFrameHost* frame = nullptr;
  if (const std::string* document = details.FindString("documentId")) {
    frame = Frames::Get()->GetRenderFrameHostByDocumentId(
        Frames::DocumentIdFromString(*document));
  } else if (content::WebContents* tab =
                 TabById(details.FindInt("tabId").value_or(-1))) {
    frame = Frames::GetRenderFrameHostById(
        tab, details.FindInt("frameId").value_or(0));
  }
  content::WebContents* const tab =
      frame ? content::WebContents::FromRenderFrameHost(frame) : nullptr;
  if (!tab || TabIndex(tab) < 0) {
    return call.Give(base::Value());
  }
  base::DictValue value = FrameValue(tab, frame);
  value.Set("errorOccurred", frame->IsErrorDocument());
  return call.Give(std::move(value));
}

Action GetAllFrames(Call& call) {
  content::WebContents* const tab =
      TabById(call.Dict(0).FindInt("tabId").value_or(-1));
  if (!tab) {
    return call.Give(base::Value());
  }
  base::ListValue frames;
  tab->GetPrimaryMainFrame()->ForEachRenderFrameHost(
      [&](content::RenderFrameHost* frame) {
        if (frame->IsActive()) {
          base::DictValue value = FrameValue(tab, frame);
          value.Set("errorOccurred", frame->IsErrorDocument());
          frames.Append(std::move(value));
        }
      });
  return call.Give(std::move(frames));
}

}  // namespace

void WatchNavigations(content::WebContents* tab) {
  NavigationWatcher::CreateForWebContents(tab);
}

void RegisterNavigations(ExtensionFunctionRegistry* registry) {
  Register<GetFrame>(registry, "webNavigation.getFrame");
  Register<GetAllFrames>(registry, "webNavigation.getAllFrames");
}

}  // namespace venetium
