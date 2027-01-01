// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.tabs and chrome.windows.

#include <optional>
#include <set>
#include <vector>

#include "base/functional/bind.h"
#include "base/strings/pattern.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/common/url_constants.h"
#include "extensions/browser/api/execute_code_function.h"
#include "extensions/browser/api/web_contents_capture_client.h"
#include "extensions/browser/extension_api_frame_id_map.h"
#include "extensions/browser/script_executor.h"
#include "extensions/common/api/extension_types.h"
#include "extensions/common/extension.h"
#include "extensions/common/mojom/host_id.mojom.h"
#include "extensions/common/permissions/permissions_data.h"
#include "extensions/common/url_pattern_set.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "url/url_constants.h"
#include "venetium_ios/extensions/api/vi_api.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace venetium {

namespace {

using Action = ExtensionFunction::ResponseAction;

bool IsTheWindow(int id) {
  return id == kTheWindow || id == -2 /* WINDOW_ID_CURRENT */;
}

// |address| as an extension writes it: of its own files if it is relative. Not
// valid where it may not lead.
GURL AddressFor(Call& call, const std::string& address, std::string* error) {
  GURL url(address);
  if (!url.is_valid() && call.extension()) {
    url = call.extension()->GetResourceURL(address);
  }
  if (!url.is_valid()) {
    *error = "Invalid url: \"" + address + "\".";
    return GURL();
  }
  if (url.SchemeIs(url::kJavaScriptScheme) ||
      url.SchemeIs(content::kViewSourceScheme)) {
    *error = "JavaScript URLs are not allowed in API based tab navigations. "
             "Use chrome.scripting.executeScript instead.";
    return GURL();
  }
  return url;
}

Action TabsGet(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  return tab ? call.Give(TabValue(tab, call.extension())) : call.Fail(error);
}

Action TabsGetCurrent(Call& call) {
  content::WebContents* const sender = call.GetSenderWebContents();
  if (!sender || TabIndex(sender) < 0) {
    return call.Done();
  }
  return call.Give(TabValue(sender, call.extension()));
}

Action TabsGetSelected(Call& call) {
  content::WebContents* const tab =
      Interface() ? Interface()->SelectedTab() : nullptr;
  return tab ? call.Give(TabValue(tab, call.extension()))
             : call.Fail("No selected tab");
}

Action TabsGetAllInWindow(Call& call) {
  base::ListValue tabs;
  if (Interface()) {
    for (content::WebContents* tab : Interface()->Tabs()) {
      tabs.Append(TabValue(tab, call.extension()));
    }
  }
  return call.Give(std::move(tabs));
}

Action TabsQuery(Call& call) {
  const base::DictValue& query = call.Dict(0);
  base::ListValue found;
  extensions::URLPatternSet patterns;
  const base::Value* const url = query.Find("url");
  if (url) {
    std::vector<std::string> wanted;
    if (url->is_string()) {
      wanted.push_back(url->GetString());
    } else if (url->is_list()) {
      for (const base::Value& one : url->GetList()) {
        if (one.is_string()) {
          wanted.push_back(one.GetString());
        }
      }
    }
    std::string error;
    if (!patterns.Populate(wanted, URLPattern::SCHEME_ALL, true, &error)) {
      return call.Fail(error);
    }
  }
  if (std::optional<int> window = query.FindInt("windowId");
      window && !IsTheWindow(*window)) {
    return call.Give(std::move(found));
  }
  const std::string* const type = query.FindString("windowType");
  if (type && *type != "normal") {
    return call.Give(std::move(found));
  }
  const std::string* const title = query.FindString("title");
  if (Interface()) {
    for (content::WebContents* tab : Interface()->Tabs()) {
      base::DictValue value = TabValue(tab, call.extension());
      bool is_it = true;
      for (const char* key : {"active", "highlighted", "pinned", "audible",
                              "discarded", "autoDiscardable", "frozen"}) {
        std::optional<bool> wanted = query.FindBool(key);
        is_it = is_it && (!wanted || value.FindBool(key) == wanted);
      }
      if (std::optional<bool> muted = query.FindBool("muted")) {
        is_it = is_it && tab->IsAudioMuted() == *muted;
      }
      if (std::optional<int> index = query.FindInt("index")) {
        is_it = is_it && value.FindInt("index") == index;
      }
      if (const std::string* status = query.FindString("status")) {
        is_it = is_it && *value.FindString("status") == *status;
      }
      if (std::optional<int> group = query.FindInt("groupId")) {
        is_it = is_it && *group == -1;
      }
      for (const char* key : {"currentWindow", "lastFocusedWindow"}) {
        is_it = is_it && query.FindBool(key).value_or(true);
      }
      // (An address that it may not see is none that it asked for.)
      const std::string* const address = value.FindString("url");
      if (url) {
        is_it = is_it && address && patterns.MatchesURL(GURL(*address));
      }
      if (title) {
        const std::string* const has = value.FindString("title");
        is_it = is_it && has && base::MatchPattern(*has, *title);
      }
      if (is_it) {
        found.Append(std::move(value));
      }
    }
  }
  return call.Give(std::move(found));
}

content::WebContents* Open(Call& call,
                           const base::DictValue& how,
                           std::string* error) {
  GURL url("about:blank");
  if (const std::string* address = how.FindString("url")) {
    url = AddressFor(call, *address, error);
    if (!url.is_valid()) {
      return nullptr;
    }
  }
  const bool select =
      how.FindBool("active").value_or(how.FindBool("selected").value_or(true));
  content::WebContents* const tab =
      Interface()
          ? Interface()->OpenTab(url, select, how.FindInt("index").value_or(-1))
          : nullptr;
  if (!tab) {
    *error = "Tabs cannot be created right now.";
    return nullptr;
  }
  PrepareTab(tab);  // (Its number is in the answer.)
  return tab;
}

Action TabsCreate(Call& call) {
  const base::DictValue& how = call.Dict(0);
  if (std::optional<int> window = how.FindInt("windowId");
      window && !IsTheWindow(*window)) {
    return call.Fail("No window with id: " + base::NumberToString(*window) +
                     ".");
  }
  std::string error;
  content::WebContents* const tab = Open(call, how, &error);
  return tab ? call.Give(TabValue(tab, call.extension())) : call.Fail(error);
}

Action TabsDuplicate(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  if (!tab) {
    return call.Fail(error);
  }
  content::WebContents* const copy = Interface()->OpenTab(
      tab->GetLastCommittedURL(), true, TabIndex(tab) + 1);
  if (copy) {
    PrepareTab(copy);
  }
  return copy ? call.Give(TabValue(copy, call.extension())) : call.Done();
}

Action TabsUpdate(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  if (!tab) {
    return call.Fail(error);
  }
  const base::DictValue& how = call.Dict(1);
  if (const std::string* address = how.FindString("url")) {
    const GURL url = AddressFor(call, *address, &error);
    if (!url.is_valid()) {
      return call.Fail(error);
    }
    content::NavigationController::LoadURLParams params(url);
    params.transition_type = ui::PAGE_TRANSITION_FROM_API;
    params.is_renderer_initiated = true;
    params.initiator_origin = call.extension()->origin();
    params.source_site_instance = content::SiteInstance::CreateForURL(
        tab->GetBrowserContext(), call.extension()->url());
    tab->GetController().LoadURLWithParams(params);
  }
  if (how.FindBool("active").value_or(false) ||
      how.FindBool("selected").value_or(false) ||
      how.FindBool("highlighted").value_or(false)) {
    Interface()->SelectTab(tab);
  }
  if (std::optional<bool> muted = how.FindBool("muted")) {
    tab->SetAudioMuted(*muted);
  }
  return call.Give(TabValue(tab, call.extension()));
}

// "One number or several."
std::vector<int> Numbers(const base::ListValue& args, size_t index) {
  std::vector<int> ids;
  if (index < args.size()) {
    if (args[index].is_int()) {
      ids.push_back(args[index].GetInt());
    } else if (args[index].is_list()) {
      for (const base::Value& one : args[index].GetList()) {
        if (one.is_int()) {
          ids.push_back(one.GetInt());
        }
      }
    }
  }
  return ids;
}

Action TabsMove(Call& call) {
  const std::vector<int> ids = Numbers(call.args(), 0);
  int index = call.Dict(1).FindInt("index").value_or(-1);
  base::ListValue moved;
  for (int id : ids) {
    content::WebContents* const tab = TabById(id);
    if (!tab) {
      return call.Fail("No tab with id: " + base::NumberToString(id) + ".");
    }
    Interface()->MoveTab(tab, index);
    moved.Append(TabValue(tab, call.extension()));
    if (index >= 0) {
      ++index;
    }
  }
  if (call.args().front().is_int() && moved.size() == 1) {
    return call.Give(moved.front().Clone());
  }
  return call.Give(std::move(moved));
}

Action TabsReload(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  if (!tab) {
    return call.Fail(error);
  }
  tab->GetController().Reload(
      call.Dict(1).FindBool("bypassCache").value_or(false)
          ? content::ReloadType::BYPASSING_CACHE
          : content::ReloadType::NORMAL,
      true);
  return call.Done();
}

Action TabsRemove(Call& call) {
  for (int id : Numbers(call.args(), 0)) {
    content::WebContents* const tab = TabById(id);
    if (!tab) {
      return call.Fail("No tab with id: " + base::NumberToString(id) + ".");
    }
    Interface()->CloseTab(tab);
  }
  return call.Done();
}

Action TabsHighlight(Call& call) {
  const base::Value* const tabs = call.Dict(0).Find("tabs");
  int index = -1;
  if (tabs && tabs->is_int()) {
    index = tabs->GetInt();
  } else if (tabs && tabs->is_list() && !tabs->GetList().empty() &&
             tabs->GetList().front().is_int()) {
    index = tabs->GetList().front().GetInt();
  }
  const std::vector<content::WebContents*> all =
      Interface() ? Interface()->Tabs() : std::vector<content::WebContents*>();
  if (index < 0 || index >= static_cast<int>(all.size())) {
    return call.Fail("No tab at index: " + base::NumberToString(index) + ".");
  }
  Interface()->SelectTab(all[index]);
  return call.Give(WindowValue(call.extension(), true));
}

Action TabsGoForward(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  if (!tab) {
    return call.Fail(error);
  }
  if (!tab->GetController().CanGoForward()) {
    return call.Fail("Cannot find a next page in history.");
  }
  tab->GetController().GoForward();
  return call.Done();
}

Action TabsGoBack(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  if (!tab) {
    return call.Fail(error);
  }
  if (!tab->GetController().CanGoBack()) {
    return call.Fail("Cannot find a next page in history.");
  }
  tab->GetController().GoBack();
  return call.Done();
}

// (Tabs are put away by the browser as it sees fit.)
Action TabsDiscard(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  return tab ? call.Give(TabValue(tab, call.extension())) : call.Fail(error);
}

Action TabsDetectLanguage(Call& call) {
  return call.Give("und");
}

Action TabsGetZoom(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  return tab ? call.Give(blink::ZoomLevelToZoomFactor(
                   content::HostZoomMap::GetZoomLevel(tab)))
             : call.Fail(error);
}

Action TabsSetZoom(Call& call) {
  std::string error;
  content::WebContents* const tab = call.Tab(0, &error);
  if (!tab) {
    return call.Fail(error);
  }
  double factor = 0;
  if (call.args().size() > 1 &&
      (call.args()[1].is_double() || call.args()[1].is_int())) {
    factor = call.args()[1].GetDouble();
  }
  content::HostZoomMap::SetZoomLevel(
      tab, factor > 0 ? blink::ZoomFactorToZoomLevel(factor) : 0);
  return call.Done();
}

Action TabsGetZoomSettings(Call& call) {
  base::DictValue settings;
  settings.Set("mode", "automatic");
  settings.Set("scope", "per-origin");
  settings.Set("defaultZoomFactor", 1.0);
  return call.Give(std::move(settings));
}

Action NoGroups(Call& call) {
  return call.Fail("Grouping is not supported by tabs in this browser.");
}

Action Nothing(Call& call) {
  return call.Done();
}

Action WindowsGet(Call& call) {
  // (get(windowId, queryOptions); getCurrent and getLastFocused(queryOptions).)
  const bool numbered = !call.args().empty() && call.args()[0].is_int();
  if (numbered && !IsTheWindow(call.Int(0, -1))) {
    return call.Fail("No window with id: " +
                     base::NumberToString(call.Int(0, -1)) + ".");
  }
  return call.Give(WindowValue(
      call.extension(),
      call.Dict(numbered ? 1 : 0).FindBool("populate").value_or(false)));
}

Action WindowsGetAll(Call& call) {
  return call.Give(base::ListValue().Append(
      WindowValue(call.extension(),
                  call.Dict(0).FindBool("populate").value_or(false))));
}

// A new window is new tabs in the one there is.
Action WindowsCreate(Call& call) {
  const base::DictValue& how = call.Dict(0);
  std::vector<std::string> urls;
  if (const base::Value* url = how.Find("url")) {
    if (url->is_string()) {
      urls.push_back(url->GetString());
    } else if (url->is_list()) {
      for (const base::Value& one : url->GetList()) {
        if (one.is_string()) {
          urls.push_back(one.GetString());
        }
      }
    }
  }
  const bool focused = how.FindBool("focused").value_or(true);
  for (const std::string& url : urls) {
    base::DictValue tab;
    tab.Set("url", url);
    tab.Set("active", focused && &url == &urls.front());
    std::string error;
    if (!Open(call, tab, &error)) {
      return call.Fail(error);
    }
  }
  return call.Give(WindowValue(call.extension(), true));
}

Action WindowsUpdate(Call& call) {
  return call.Give(WindowValue(call.extension(), false));
}

// tabs.executeScript, insertCSS and removeCSS of the second manifest.
class OldInjection : public extensions::ExecuteCodeFunction {
 public:
  enum class What { kScript, kStyle, kNoStyle };
  explicit OldInjection(What what) : what_(what) {}

 private:
  ~OldInjection() override = default;

  InitResult Init() override {
    if (init_result_) {
      return *init_result_;
    }
    if (args().size() < 2 || !args()[1].is_dict()) {
      return set_init_result(VALIDATION_FAILURE);
    }
    content::WebContents* const tab =
        args()[0].is_int() ? TabById(args()[0].GetInt())
        : Interface()      ? Interface()->SelectedTab()
                           : nullptr;
    if (!tab) {
      return set_init_result_error("No such tab.");
    }
    tab_ = TabId(tab);
    std::optional<extensions::api::extension_types::InjectDetails> details =
        extensions::api::extension_types::InjectDetails::FromValue(
            args()[1].GetDict());
    if (!details) {
      return set_init_result(VALIDATION_FAILURE);
    }
    details_ = std::move(details);
    set_host_id(extensions::mojom::HostID(
        extensions::mojom::HostID::HostType::kExtensions, extension()->id()));
    return set_init_result(SUCCESS);
  }
  bool ShouldInsertCSS() const override { return what_ == What::kStyle; }
  bool ShouldRemoveCSS() const override { return what_ == What::kNoStyle; }
  bool CanExecuteScriptOnPage(std::string* error) override {
    content::WebContents* const tab = TabById(tab_);
    if (!tab) {
      *error = "No such tab.";
      return false;
    }
    content::RenderFrameHost* const frame =
        extensions::ExtensionApiFrameIdMap::GetRenderFrameHostById(
            tab, GetRootFrameId());
    if (!frame) {
      *error = "No such frame.";
      return false;
    }
    GURL url = frame->GetLastCommittedURL();
    if (url.SchemeIs(url::kAboutScheme) &&
        details_->match_about_blank.value_or(false)) {
      url = frame->GetLastCommittedOrigin().GetURL();
    }
    return !url.is_valid() ||
           extension()->permissions_data()->CanAccessPage(url, tab_, error);
  }
  extensions::ScriptExecutor* GetScriptExecutor(std::string* error) override {
    content::WebContents* const tab = TabById(tab_);
    return tab ? ExecutorOf(tab) : nullptr;
  }
  bool IsWebView() const override { return false; }
  int GetRootFrameId() const override {
    return details_->frame_id.value_or(
        extensions::ExtensionApiFrameIdMap::kTopFrameId);
  }
  const GURL& GetWebViewSrc() const override { return GURL::EmptyGURL(); }

  const What what_;
  int tab_ = -1;
};

template <OldInjection::What what>
scoped_refptr<ExtensionFunction> NewInjection() {
  return base::MakeRefCounted<OldInjection>(what);
}

class Capture : public extensions::WebContentsCaptureClient,
                public ExtensionFunction {
 private:
  ~Capture() override = default;

  ResponseAction Run() override {
    content::WebContents* const tab =
        Interface() ? Interface()->SelectedTab() : nullptr;
    if (!tab) {
      return RespondNow(Error("No active web contents to capture"));
    }
    std::string error;
    if (!extension()->permissions_data()->CanCaptureVisiblePage(
            tab->GetLastCommittedURL(), TabId(tab), &error,
            extensions::CaptureRequirement::kActiveTabOrAllUrls)) {
      return RespondNow(Error(std::move(error)));
    }
    std::optional<extensions::api::extension_types::ImageDetails> details;
    if (args().size() > 1 && args()[1].is_dict()) {
      details = extensions::api::extension_types::ImageDetails::FromValue(
          args()[1].GetDict());
    }
    const CaptureResult result =
        CaptureAsync(tab, details ? &*details : nullptr,
                     base::BindOnce(&Capture::CopyFromSurfaceComplete, this));
    if (result != OK) {
      return RespondNow(Error("Failed to capture tab"));
    }
    return did_respond() ? AlreadyResponded() : RespondLater();
  }

  ScreenshotAccess GetScreenshotAccess(
      content::WebContents* contents) const override {
    return ScreenshotAccess::kEnabled;
  }
  bool ClientAllowsTransparency() override { return false; }
  void OnCaptureFailure(CaptureResult result) override {
    Respond(Error("Failed to capture tab"));
  }
  void OnCaptureSuccess(const SkBitmap& bitmap) override {
    std::optional<std::string> image = EncodeBitmap(bitmap);
    if (image) {
      Respond(WithArguments(std::move(*image)));
    } else {
      OnCaptureFailure(FAILURE_REASON_ENCODING_FAILED);
    }
  }
};

scoped_refptr<ExtensionFunction> NewCapture() {
  return base::MakeRefCounted<Capture>();
}

}  // namespace

void RegisterTabs(ExtensionFunctionRegistry* registry) {
  Register<TabsGet>(registry, "tabs.get");
  Register<TabsGetCurrent>(registry, "tabs.getCurrent");
  Register<TabsGetSelected>(registry, "tabs.getSelected");
  Register<TabsGetAllInWindow>(registry, "tabs.getAllInWindow");
  Register<TabsQuery>(registry, "tabs.query");
  Register<TabsCreate>(registry, "tabs.create");
  Register<TabsDuplicate>(registry, "tabs.duplicate");
  Register<TabsUpdate>(registry, "tabs.update");
  Register<TabsMove>(registry, "tabs.move");
  Register<TabsReload>(registry, "tabs.reload");
  Register<TabsRemove>(registry, "tabs.remove");
  Register<TabsHighlight>(registry, "tabs.highlight");
  Register<TabsGoForward>(registry, "tabs.goForward");
  Register<TabsGoBack>(registry, "tabs.goBack");
  Register<TabsDiscard>(registry, "tabs.discard");
  Register<TabsDetectLanguage>(registry, "tabs.detectLanguage");
  Register<TabsGetZoom>(registry, "tabs.getZoom");
  Register<TabsSetZoom>(registry, "tabs.setZoom");
  Register<TabsGetZoomSettings>(registry, "tabs.getZoomSettings");
  Register<Nothing>(registry, "tabs.setZoomSettings");
  Register<NoGroups>(registry, "tabs.group");
  Register<NoGroups>(registry, "tabs.ungroup");
  Register<WindowsGet>(registry, "windows.get");
  Register<WindowsGet>(registry, "windows.getCurrent");
  Register<WindowsGet>(registry, "windows.getLastFocused");
  Register<WindowsGetAll>(registry, "windows.getAll");
  Register<WindowsCreate>(registry, "windows.create");
  Register<WindowsUpdate>(registry, "windows.update");
  Register<Nothing>(registry, "windows.remove");
  using Entry = ExtensionFunctionRegistry::FactoryEntry;
  registry->Register(Entry(&NewInjection<OldInjection::What::kScript>,
                           "tabs.executeScript",
                           extensions::functions::TABS_EXECUTESCRIPT));
  registry->Register(Entry(&NewInjection<OldInjection::What::kStyle>,
                           "tabs.insertCSS",
                           extensions::functions::TABS_INSERTCSS));
  registry->Register(Entry(&NewInjection<OldInjection::What::kNoStyle>,
                           "tabs.removeCSS",
                           extensions::functions::TABS_REMOVECSS));
  registry->Register(Entry(&NewCapture, "tabs.captureVisibleTab",
                           extensions::functions::TABS_CAPTUREVISIBLETAB));
}

}  // namespace venetium
