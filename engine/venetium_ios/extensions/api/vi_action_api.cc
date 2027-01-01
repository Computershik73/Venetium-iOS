// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.action, and browserAction and pageAction of the second manifest. (What
// is set stays until the browser is closed; a tab's own until it goes elsewhere.)

#include <algorithm>
#include <string>

#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "content/public/browser/web_contents.h"
#include "content/public/common/color_parser.h"
#include "extensions/browser/extension_action.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/browser/icon_util.h"
#include "extensions/common/extension.h"
#include "skia/ext/skia_utils_base.h"
#include "ui/gfx/image/image.h"
#include "ui/gfx/image/image_skia.h"
#include "venetium_ios/extensions/api/vi_api.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace venetium {

namespace {

using Action = ExtensionFunction::ResponseAction;
using extensions::ExtensionAction;

ExtensionAction* ActionOf(Call& call) {
  return extensions::ExtensionActionManager::Get(call.browser_context())
      ->GetExtensionAction(*call.extension());
}

// The tab that the first argument names, in itself or as a dictionary's tabId.
bool WhichTab(Call& call, int* tab) {
  *tab = ExtensionAction::kDefaultTabId;
  std::optional<int> id;
  if (!call.args().empty() && call.args()[0].is_int()) {
    id = call.args()[0].GetInt();
  } else {
    id = call.Dict(0).FindInt("tabId");
  }
  if (!id) {
    return true;
  }
  *tab = *id;
  return TabById(*id) != nullptr;
}

Action Changed(Call& call) {
  if (Interface()) {
    Interface()->ExtensionsChanged();
  }
  return call.Done();
}

#define VI_ACTION_AND_TAB()                     \
  ExtensionAction* const action = ActionOf(call); \
  int tab = 0;                                  \
  if (!action) {                                \
    return call.Fail("This extension has no action specified."); \
  }                                             \
  if (!WhichTab(call, &tab)) {                  \
    return call.Fail("No tab with id: " + base::NumberToString(tab) + "."); \
  }

Action SetTitle(Call& call) {
  VI_ACTION_AND_TAB()
  const std::string* const title = call.Dict(0).FindString("title");
  action->SetTitle(tab, title ? *title : std::string());
  return Changed(call);
}

Action GetTitle(Call& call) {
  VI_ACTION_AND_TAB()
  return call.Give(action->GetTitle(tab));
}

Action SetPopup(Call& call) {
  VI_ACTION_AND_TAB()
  const std::string* const popup = call.Dict(0).FindString("popup");
  GURL url;
  if (popup && !popup->empty()) {
    url = call.extension()->GetResourceURL(*popup);
    if (!call.extension()->origin().IsSameOriginWith(url)) {
      return call.Fail("Popup URL does not belong to the extension.");
    }
  }
  action->SetPopupUrl(tab, url);
  return Changed(call);
}

Action GetPopup(Call& call) {
  VI_ACTION_AND_TAB()
  return call.Give(action->GetPopupUrl(tab).spec());
}

Action SetBadgeText(Call& call) {
  VI_ACTION_AND_TAB()
  if (const std::string* text = call.Dict(0).FindString("text")) {
    action->SetBadgeText(tab, *text);
  } else {
    action->ClearBadgeText(tab);
  }
  return Changed(call);
}

Action GetBadgeText(Call& call) {
  VI_ACTION_AND_TAB()
  return call.Give(action->GetExplicitlySetBadgeText(tab));
}

bool ReadColor(const base::Value* value, SkColor* color) {
  if (!value) {
    return false;
  }
  if (value->is_string()) {
    return content::ParseCssColorString(value->GetString(), color);
  }
  if (!value->is_list() || value->GetList().size() != 4) {
    return false;
  }
  int parts[4];
  for (size_t i = 0; i < 4; ++i) {
    if (!value->GetList()[i].is_int()) {
      return false;
    }
    parts[i] = std::clamp(value->GetList()[i].GetInt(), 0, 255);
  }
  *color = SkColorSetARGB(parts[3], parts[0], parts[1], parts[2]);
  return true;
}

Action SetBadgeColor(Call& call) {
  VI_ACTION_AND_TAB()
  SkColor color = SK_ColorTRANSPARENT;
  if (!ReadColor(call.Dict(0).Find("color"), &color)) {
    return call.Fail("The color specification could not be parsed.");
  }
  action->SetBadgeBackgroundColor(tab, color);
  return Changed(call);
}

Action SetBadgeTextColor(Call& call) {
  VI_ACTION_AND_TAB()
  SkColor color = SK_ColorTRANSPARENT;
  if (!ReadColor(call.Dict(0).Find("color"), &color)) {
    return call.Fail("The color specification could not be parsed.");
  }
  action->SetBadgeTextColor(tab, color);
  return Changed(call);
}

base::ListValue ColorParts(SkColor color) {
  return base::ListValue()
      .Append(static_cast<int>(SkColorGetR(color)))
      .Append(static_cast<int>(SkColorGetG(color)))
      .Append(static_cast<int>(SkColorGetB(color)))
      .Append(static_cast<int>(SkColorGetA(color)));
}

Action GetBadgeColor(Call& call) {
  VI_ACTION_AND_TAB()
  return call.Give(ColorParts(action->GetBadgeBackgroundColor(tab)));
}

Action GetBadgeTextColor(Call& call) {
  VI_ACTION_AND_TAB()
  return call.Give(ColorParts(action->GetBadgeTextColor(tab)));
}

Action SetIcon(Call& call) {
  VI_ACTION_AND_TAB()
  const base::DictValue* const canvases = call.Dict(0).FindDict("imageData");
  if (!canvases) {
    return call.Done();  // (iconIndex: of old, and nothing.)
  }
  gfx::ImageSkia icon;
  if (extensions::ParseIconFromCanvasDictionary(*canvases, &icon) !=
          extensions::IconParseResult::kSuccess ||
      icon.isNull()) {
    return call.Fail("Icon invalid.");
  }
  action->SetIcon(tab, gfx::Image(icon));
  return Changed(call);
}

Action Enable(Call& call) {
  VI_ACTION_AND_TAB()
  action->SetIsVisible(tab, true);
  return Changed(call);
}

Action Disable(Call& call) {
  VI_ACTION_AND_TAB()
  action->SetIsVisible(tab, false);
  return Changed(call);
}

Action IsEnabled(Call& call) {
  VI_ACTION_AND_TAB()
  return call.Give(action->GetIsVisibleIgnoringDeclarative(tab));
}

Action GetUserSettings(Call& call) {
  base::DictValue settings;
  settings.Set("isOnToolbar", false);
  return call.Give(std::move(settings));
}

Action OpenPopup(Call& call) {
  ExtensionAction* const action = ActionOf(call);
  content::WebContents* const front =
      Interface() ? Interface()->SelectedTab() : nullptr;
  if (!action || !front || !action->HasPopup(TabId(front))) {
    return call.Fail("Extension does not have a popup on the active tab.");
  }
  Interface()->ShowExtensionPopup(call.extension_id());
  return call.Done();
}

#undef VI_ACTION_AND_TAB

}  // namespace

void RegisterActions(ExtensionFunctionRegistry* registry) {
  Register<SetTitle>(registry, "action.setTitle");
  Register<GetTitle>(registry, "action.getTitle");
  Register<SetIcon>(registry, "action.setIcon");
  Register<SetPopup>(registry, "action.setPopup");
  Register<GetPopup>(registry, "action.getPopup");
  Register<SetBadgeText>(registry, "action.setBadgeText");
  Register<GetBadgeText>(registry, "action.getBadgeText");
  Register<SetBadgeColor>(registry, "action.setBadgeBackgroundColor");
  Register<GetBadgeColor>(registry, "action.getBadgeBackgroundColor");
  Register<SetBadgeTextColor>(registry, "action.setBadgeTextColor");
  Register<GetBadgeTextColor>(registry, "action.getBadgeTextColor");
  Register<Enable>(registry, "action.enable");
  Register<Disable>(registry, "action.disable");
  Register<IsEnabled>(registry, "action.isEnabled");
  Register<GetUserSettings>(registry, "action.getUserSettings");
  Register<OpenPopup>(registry, "action.openPopup");

  Register<SetTitle>(registry, "browserAction.setTitle");
  Register<GetTitle>(registry, "browserAction.getTitle");
  Register<SetIcon>(registry, "browserAction.setIcon");
  Register<SetPopup>(registry, "browserAction.setPopup");
  Register<GetPopup>(registry, "browserAction.getPopup");
  Register<SetBadgeText>(registry, "browserAction.setBadgeText");
  Register<GetBadgeText>(registry, "browserAction.getBadgeText");
  Register<SetBadgeColor>(registry, "browserAction.setBadgeBackgroundColor");
  Register<GetBadgeColor>(registry, "browserAction.getBadgeBackgroundColor");
  Register<Enable>(registry, "browserAction.enable");
  Register<Disable>(registry, "browserAction.disable");
  Register<OpenPopup>(registry, "browserAction.openPopup");

  Register<SetTitle>(registry, "pageAction.setTitle");
  Register<GetTitle>(registry, "pageAction.getTitle");
  Register<SetIcon>(registry, "pageAction.setIcon");
  Register<SetPopup>(registry, "pageAction.setPopup");
  Register<GetPopup>(registry, "pageAction.getPopup");
  Register<Enable>(registry, "pageAction.show");
  Register<Disable>(registry, "pageAction.hide");
}

}  // namespace venetium
