// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/vi_extension_tabs.h"

#include <memory>
#include <optional>
#include <utility>

#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/task/sequenced_task_runner.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/sessions/core/session_id.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/favicon_status.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "content/public/browser/render_frame_host.h"
#include "extensions/browser/api/declarative_net_request/web_contents_helper.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_action.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/browser/extension_event_histogram_value.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_web_contents_observer.h"
#include "extensions/browser/extensions_browser_client.h"
#include "extensions/browser/permissions/active_tab_permission_granter.h"
#include "extensions/browser/script_executor.h"
#include "extensions/browser/view_type_utils.h"
#include "extensions/common/extension.h"
#include "extensions/common/mojom/api_permission_id.mojom.h"
#include "extensions/common/mojom/context_type.mojom.h"
#include "extensions/common/mojom/frame.mojom.h"
#include "extensions/common/mojom/view_type.mojom.h"
#include "extensions/common/permissions/permissions_data.h"
#include "ui/gfx/geometry/rect.h"
#include "venetium_ios/extensions/api/vi_web_navigation.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace venetium {

namespace {

ExtensionsInterface* g_interface = nullptr;

bool MaySeeAddress(content::WebContents* contents,
                   const extensions::Extension* extension) {
  if (!extension) {
    return true;
  }
  const extensions::PermissionsData* permissions =
      extension->permissions_data();
  const int id = TabId(contents);
  return permissions->HasAPIPermissionForTab(
             id, extensions::mojom::APIPermissionID::kTab) ||
         permissions->HasHostPermission(contents->GetLastCommittedURL()) ||
         permissions->HasTabPermissionsForSecurityOrigin(
             id, contents->GetLastCommittedURL());
}

bool IsLoading(content::WebContents* contents) {
  return contents->ShouldShowLoadingUI() || contents->IsLoading();
}

// What changes in a tab, told as chrome.tabs.onUpdated.
class TabWatcher : public content::WebContentsObserver,
                   public content::WebContentsUserData<TabWatcher> {
 public:
  ~TabWatcher() override = default;

  extensions::ScriptExecutor* executor() { return &executor_; }

  // content::WebContentsObserver:
  void RenderFrameCreated(content::RenderFrameHost* frame) override {
    TellTabId(frame);
  }
  void DidStartLoading() override { Tell(false); }
  void DidStopLoading() override { Tell(false); }
  void TitleWasSet(content::NavigationEntry* entry) override {
    base::DictValue changed;
    changed.Set("title", web_contents()->GetTitle());
    Updated(std::move(changed), /*only_who_may_see=*/true);
  }
  void OnAudioStateChanged(bool audible) override {
    base::DictValue changed;
    changed.Set("audible", audible);
    Updated(std::move(changed), false);
  }
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted()) {
      if (handle->IsSameDocument()) {
        base::DictValue changed;
        changed.Set("url", web_contents()->GetLastCommittedURL().spec());
        Updated(std::move(changed), true);
      } else {
        ClearActions();
        Tell(true);
      }
    }
  }

 private:
  friend class content::WebContentsUserData<TabWatcher>;

  explicit TabWatcher(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<TabWatcher>(*contents),
        executor_(contents),
        blocking_(contents) {
    contents->ForEachRenderFrameHost(
        [this](content::RenderFrameHost* frame) { TellTabId(frame); });
  }

  // The pages' half has to know which tab it is, for what an extension was let
  // do in this one only (activeTab).
  void TellTabId(content::RenderFrameHost* frame) {
    if (!frame->IsRenderFrameLive()) {
      return;
    }
    if (auto* local_frame =
            extensions::ExtensionWebContentsObserver::GetForWebContents(
                web_contents())
                ->GetLocalFrame(frame)) {
      local_frame->SetTabId(TabId(web_contents()));
    }
  }

  // What an extension's button was given for the page that was here.
  void ClearActions() {
    content::BrowserContext* const context =
        web_contents()->GetBrowserContext();
    for (const scoped_refptr<const extensions::Extension>& extension :
         extensions::ExtensionRegistry::Get(context)->enabled_extensions()) {
      if (extensions::ExtensionAction* action =
              extensions::ExtensionActionManager::Get(context)
                  ->GetExtensionAction(*extension)) {
        action->ClearAllValuesForTab(TabId(web_contents()));
      }
    }
  }

  void Tell(bool committed) {
    const bool loading = IsLoading(web_contents());
    if (!committed && loading == loading_) {
      return;
    }
    loading_ = loading || committed;
    base::DictValue changed;
    changed.Set("status", loading_ ? "loading" : "complete");
    if (committed) {
      changed.Set("url", web_contents()->GetLastCommittedURL().spec());
    }
    Updated(std::move(changed), false);
  }

  void Updated(base::DictValue changed, bool only_who_may_see) {
    extensions::EventRouter* router =
        extensions::EventRouter::Get(web_contents()->GetBrowserContext());
    if (!router || TabIndex(web_contents()) < 0) {
      return;
    }
    base::ListValue args;
    args.Append(TabId(web_contents()));
    args.Append(base::DictValue());
    args.Append(base::DictValue());
    auto event = std::make_unique<extensions::Event>(
        extensions::events::TABS_ON_UPDATED, "tabs.onUpdated", std::move(args),
        web_contents()->GetBrowserContext());
    event->will_dispatch_callback = base::BindRepeating(
        [](base::WeakPtr<content::WebContents> contents, bool only_who_may_see,
           const base::DictValue& changed, content::BrowserContext*,
           extensions::mojom::ContextType,
           const extensions::Extension* extension, const base::DictValue*,
           std::optional<base::ListValue>& args_out,
           extensions::mojom::EventFilteringInfoPtr&, bool*) {
          if (!contents) {
            return false;
          }
          const bool sees = MaySeeAddress(contents.get(), extension);
          if (only_who_may_see && !sees) {
            return false;
          }
          base::DictValue told = changed.Clone();
          if (!sees) {
            told.Remove("url");
            told.Remove("title");
          }
          base::ListValue args;
          args.Append(TabId(contents.get()));
          args.Append(std::move(told));
          args.Append(TabValue(contents.get(), extension));
          args_out = std::move(args);
          return true;
        },
        web_contents()->GetWeakPtr(), only_who_may_see, std::move(changed));
    router->BroadcastEvent(std::move(event));
  }

  extensions::ScriptExecutor executor_;
  // declarativeNetRequest's, which follows the documents of the tab.
  extensions::declarative_net_request::WebContentsHelper blocking_;
  bool loading_ = false;

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(TabWatcher);

// (Every contents: popups and background pages too.)
class PageObserver : public extensions::ExtensionWebContentsObserver,
                     public content::WebContentsUserData<PageObserver> {
 public:
  ~PageObserver() override = default;

  static void Attach(content::WebContents* contents) {
    CreateForWebContents(contents);
    FromWebContents(contents)->Initialize();
  }

 private:
  friend class content::WebContentsUserData<PageObserver>;

  explicit PageObserver(content::WebContents* contents)
      : extensions::ExtensionWebContentsObserver(contents),
        content::WebContentsUserData<PageObserver>(*contents) {}

  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(PageObserver);

}  // namespace

// (For the browser client, which is asked for it by //extensions.)
extensions::ExtensionWebContentsObserver* PageObserverOf(
    content::WebContents* contents) {
  return PageObserver::FromWebContents(contents);
}

ExtensionsInterface* Interface() {
  return g_interface;
}

void SetInterface(ExtensionsInterface* interface) {
  g_interface = interface;
  if (interface) {
    for (content::WebContents* tab : interface->Tabs()) {
      PrepareTab(tab);
    }
    TellChanged();
  }
}

void TellChanged() {
  static bool told = false;
  if (told) {
    return;
  }
  told = true;
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce([] {
        told = false;
        if (g_interface) {
          g_interface->ExtensionsChanged();
        }
      }));
}

void PrepareContents(content::WebContents* contents) {
  PageObserver::Attach(contents);
}

void PrepareTab(content::WebContents* contents) {
  if (TabWatcher::FromWebContents(contents)) {
    return;
  }
  PrepareContents(contents);
  extensions::SetViewType(contents, extensions::mojom::ViewType::kTabContents);
  sessions::SessionTabHelper::CreateForWebContents(
      contents, sessions::SessionTabHelper::DelegateLookup(base::BindRepeating(
                    [](content::WebContents*)
                        -> sessions::SessionTabHelperDelegate* {
                      return nullptr;
                    })));
  PageObserver::FromWebContents(contents)->ListenToWindowIdChangesFrom(
      sessions::SessionTabHelper::FromWebContents(contents));
  sessions::SessionTabHelper::FromWebContents(contents)->SetWindowID(
      SessionID::FromSerializedValue(kTheWindow));
  TabWatcher::CreateForWebContents(contents);
  extensions::ActiveTabPermissionGranter::CreateForWebContents(
      contents, TabId(contents), contents->GetBrowserContext());
  WatchNavigations(contents);
}

int TabId(const content::WebContents* contents) {
  return sessions::SessionTabHelper::IdForTab(contents).id();
}

content::WebContents* TabById(int id) {
  if (!g_interface || id < 0) {
    return nullptr;
  }
  for (content::WebContents* contents : g_interface->Tabs()) {
    if (TabId(contents) == id) {
      return contents;
    }
  }
  return nullptr;
}

int TabIndex(content::WebContents* contents) {
  if (!g_interface) {
    return -1;
  }
  int index = 0;
  for (content::WebContents* one : g_interface->Tabs()) {
    if (one == contents) {
      return index;
    }
    ++index;
  }
  return -1;
}

extensions::ScriptExecutor* ExecutorOf(content::WebContents* contents) {
  TabWatcher* watcher = TabWatcher::FromWebContents(contents);
  return watcher ? watcher->executor() : nullptr;
}

base::DictValue TabValue(content::WebContents* contents,
                         const extensions::Extension* extension) {
  base::DictValue tab;
  const bool active = g_interface && g_interface->SelectedTab() == contents;
  tab.Set("id", TabId(contents));
  tab.Set("index", TabIndex(contents));
  tab.Set("windowId", kTheWindow);
  tab.Set("groupId", -1);
  tab.Set("splitViewId", -1);
  tab.Set("highlighted", active);
  tab.Set("active", active);
  tab.Set("selected", active);
  tab.Set("pinned", false);
  tab.Set("frozen", false);
  tab.Set("discarded", contents->WasDiscarded());
  tab.Set("autoDiscardable", true);
  tab.Set("incognito", false);
  tab.Set("audible", contents->IsCurrentlyAudible());
  base::DictValue muted;
  muted.Set("muted", contents->IsAudioMuted());
  tab.Set("mutedInfo", std::move(muted));
  tab.Set("status", IsLoading(contents) ? "loading" : "complete");
  tab.Set("lastAccessed",
          contents->GetLastActiveTime().InMillisecondsFSinceUnixEpoch());
  const gfx::Size size = contents->GetContainerBounds().size();
  tab.Set("width", size.width());
  tab.Set("height", size.height());
  if (MaySeeAddress(contents, extension)) {
    tab.Set("url", contents->GetLastCommittedURL().spec());
    tab.Set("title", contents->GetTitle());
    content::NavigationEntry* const pending =
        contents->GetController().GetPendingEntry();
    if (pending && pending != contents->GetController().GetVisibleEntry()) {
      tab.Set("pendingUrl", pending->GetVirtualURL().spec());
    }
    content::NavigationEntry* const entry =
        contents->GetController().GetVisibleEntry();
    if (entry && entry->GetFavicon().valid &&
        entry->GetFavicon().url.is_valid()) {
      tab.Set("favIconUrl", entry->GetFavicon().url.spec());
    }
  }
  return tab;
}

base::DictValue WindowValue(const extensions::Extension* extension,
                            bool with_tabs) {
  base::DictValue window;
  window.Set("id", kTheWindow);
  window.Set("focused", true);
  window.Set("incognito", false);
  window.Set("alwaysOnTop", false);
  window.Set("type", "normal");
  window.Set("state", "maximized");
  window.Set("top", 0);
  window.Set("left", 0);
  if (g_interface) {
    if (content::WebContents* selected = g_interface->SelectedTab()) {
      const gfx::Size size = selected->GetContainerBounds().size();
      window.Set("width", size.width());
      window.Set("height", size.height());
    }
    if (with_tabs) {
      base::ListValue tabs;
      for (content::WebContents* contents : g_interface->Tabs()) {
        tabs.Append(TabValue(contents, extension));
      }
      window.Set("tabs", std::move(tabs));
    }
  }
  return window;
}

void TellExtensions(content::BrowserContext* context,
                    const std::string& name,
                    base::ListValue args,
                    const std::string& extension_id) {
  extensions::EventRouter* router = extensions::EventRouter::Get(context);
  if (!router) {
    return;
  }
  auto event = std::make_unique<extensions::Event>(
      extensions::events::FOR_TEST, name, std::move(args), context);
  if (extension_id.empty()) {
    router->BroadcastEvent(std::move(event));
  } else {
    router->DispatchEventToExtension(extension_id, std::move(event));
  }
}

void TellTabCreated(content::WebContents* contents) {
  extensions::EventRouter* router =
      extensions::EventRouter::Get(contents->GetBrowserContext());
  if (!router) {
    return;
  }
  base::ListValue args;
  args.Append(base::DictValue());
  auto event = std::make_unique<extensions::Event>(
      extensions::events::TABS_ON_CREATED, "tabs.onCreated", std::move(args),
      contents->GetBrowserContext());
  event->will_dispatch_callback = base::BindRepeating(
      [](base::WeakPtr<content::WebContents> contents,
         content::BrowserContext*, extensions::mojom::ContextType,
         const extensions::Extension* extension, const base::DictValue*,
         std::optional<base::ListValue>& args_out,
         extensions::mojom::EventFilteringInfoPtr&, bool*) {
        if (!contents) {
          return false;
        }
        base::ListValue args;
        args.Append(TabValue(contents.get(), extension));
        args_out = std::move(args);
        return true;
      },
      contents->GetWeakPtr());
  router->BroadcastEvent(std::move(event));
}

void TellTabActivated(content::WebContents* contents) {
  base::DictValue info;
  info.Set("tabId", TabId(contents));
  info.Set("windowId", kTheWindow);
  TellExtensions(contents->GetBrowserContext(), "tabs.onActivated",
                 base::ListValue().Append(std::move(info)));
  base::DictValue highlighted;
  highlighted.Set("windowId", kTheWindow);
  highlighted.Set("tabIds", base::ListValue().Append(TabId(contents)));
  TellExtensions(contents->GetBrowserContext(), "tabs.onHighlighted",
                 base::ListValue().Append(std::move(highlighted)));
}

void TellTabMoved(content::WebContents* contents, int from, int to) {
  base::DictValue info;
  info.Set("windowId", kTheWindow);
  info.Set("fromIndex", from);
  info.Set("toIndex", to);
  TellExtensions(
      contents->GetBrowserContext(), "tabs.onMoved",
      base::ListValue().Append(TabId(contents)).Append(std::move(info)));
}

void TellTabRemoved(content::WebContents* contents) {
  base::DictValue info;
  info.Set("windowId", kTheWindow);
  info.Set("isWindowClosing", false);
  TellExtensions(
      contents->GetBrowserContext(), "tabs.onRemoved",
      base::ListValue().Append(TabId(contents)).Append(std::move(info)));
}

}  // namespace venetium
