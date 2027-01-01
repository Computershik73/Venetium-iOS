// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/api/vi_menus.h"

#include <algorithm>
#include <set>
#include <utility>

#include "base/functional/bind.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/strcat.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/permissions/active_tab_permission_granter.h"
#include "extensions/browser/state_store.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest_handlers/background_info.h"
#include "extensions/common/permissions/permissions_data.h"
#include "extensions/common/url_pattern.h"
#include "venetium_ios/extensions/api/vi_api.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"

namespace venetium {

namespace {

constexpr char kKept[] = "context_menus";

std::string Text(const base::Value& id) {
  return id.is_string() ? id.GetString()
         : id.is_int()  ? base::NumberToString(id.GetInt())
                        : std::string();
}

bool ReadPatterns(const base::DictValue& how,
                  const char* key,
                  int schemes,
                  extensions::URLPatternSet* set,
                  std::string* error) {
  const base::ListValue* const list = how.FindList(key);
  if (!list) {
    return true;
  }
  set->ClearPatterns();
  for (const base::Value& one : *list) {
    URLPattern pattern(schemes);
    if (!one.is_string() ||
        pattern.Parse(one.GetString()) != URLPattern::ParseResult::kSuccess) {
      *error = base::StrCat({"Invalid url pattern '",
                             one.is_string() ? one.GetString() : "", "'"});
      return false;
    }
    set->AddPattern(pattern);
  }
  return true;
}

// The places an item is for ("contexts"; "page" if it names none).
bool IsFor(const base::DictValue& how, const ExtensionMenuPlace& place) {
  const bool selected = !place.selection.empty();
  auto is = [&](const std::string& context) {
    if (context == "all") {
      return true;
    }
    if (context == "page") {
      return !selected && !place.link.is_valid() && !place.image.is_valid() &&
             !place.editable;
    }
    if (context == "frame") {
      return place.frame.is_valid() && place.frame != place.page;
    }
    return (context == "link" && place.link.is_valid()) ||
           (context == "image" && place.image.is_valid()) ||
           (context == "selection" && selected) ||
           (context == "editable" && place.editable);
  };
  const base::ListValue* const contexts = how.FindList("contexts");
  if (!contexts) {
    return is("page");
  }
  return std::ranges::any_of(*contexts, [&](const base::Value& one) {
    return one.is_string() && is(one.GetString());
  });
}

}  // namespace

Menus::Item::Item() = default;
Menus::Item::Item(Item&&) = default;
Menus::Item& Menus::Item::operator=(Item&&) = default;
Menus::Item::~Item() = default;

// static
Menus& Menus::Get() {
  static base::NoDestructor<Menus> menus;
  return *menus;
}

Menus::Item* Menus::Find(const std::string& extension_id,
                         const base::Value& id) {
  for (Item& item : items_[extension_id]) {
    if (item.id == id) {
      return &item;
    }
  }
  return nullptr;
}

// static
std::string Menus::Read(const extensions::Extension& extension, Item* item) {
  std::string error;
  const int schemes = URLPattern::SCHEME_ALL;
  if (!ReadPatterns(item->how, "documentUrlPatterns", schemes,
                    &item->documents, &error) ||
      !ReadPatterns(item->how, "targetUrlPatterns", schemes, &item->targets,
                    &error)) {
    return error;
  }
  const std::string* const type = item->how.FindString("type");
  const std::string* const title = item->how.FindString("title");
  if ((!type || *type != "separator") && (!title || title->empty())) {
    return "Extensions using event pages or Service Workers must pass a title "
           "for items that are no separators";
  }
  item->checked = item->how.FindBool("checked").value_or(false);
  return std::string();
}

std::string Menus::Create(content::BrowserContext* context,
                          const extensions::Extension& extension,
                          const base::DictValue& how) {
  Item item;
  item.how = how.Clone();
  item.how.Remove("onclick");
  if (const base::Value* id = how.Find("id")) {
    item.id = id->Clone();
  } else if (std::optional<int> id = how.FindInt("generatedId")) {
    item.id = base::Value(*id);
  }
  if (item.id.is_none()) {
    return "Extensions using event pages or Service Workers must pass an id "
           "parameter to chrome.contextMenus.create";
  }
  if (Find(extension.id(), item.id)) {
    return base::StrCat(
        {"Cannot create item with duplicate id ", Text(item.id)});
  }
  if (const base::Value* parent = how.Find("parentId")) {
    if (!Find(extension.id(), *parent)) {
      return base::StrCat(
          {"Cannot find menu item with id ", Text(*parent)});
    }
    item.parent = parent->Clone();
  }
  const std::string error = Read(extension, &item);
  if (!error.empty()) {
    return error;
  }
  items_[extension.id()].push_back(std::move(item));
  Keep(context, extension.id());
  return std::string();
}

std::string Menus::Update(content::BrowserContext* context,
                          const extensions::Extension& extension,
                          const base::Value& id,
                          const base::DictValue& how) {
  Item* const item = Find(extension.id(), id);
  if (!item) {
    return base::StrCat({"Cannot find menu item with id ", Text(id)});
  }
  base::DictValue before = item->how.Clone();
  for (const auto [key, value] : how) {
    if (key != "onclick" && key != "id" && key != "generatedId") {
      item->how.Set(key, value.Clone());
    }
  }
  const std::string error = Read(extension, item);
  if (!error.empty()) {
    item->how = std::move(before);
    return error;
  }
  if (const base::Value* parent = how.Find("parentId")) {
    item->parent = parent->Clone();
  }
  Keep(context, extension.id());
  return std::string();
}

std::string Menus::Remove(content::BrowserContext* context,
                          const extensions::Extension& extension,
                          const base::Value& id) {
  if (!Find(extension.id(), id)) {
    return base::StrCat({"Cannot find menu item with id ", Text(id)});
  }
  std::vector<Item>& items = items_[extension.id()];
  // (And all beneath it.)
  std::vector<base::Value> gone;
  gone.push_back(id.Clone());
  for (size_t i = 0; i < gone.size(); ++i) {
    for (const Item& item : items) {
      if (item.parent == gone[i]) {
        gone.push_back(item.id.Clone());
      }
    }
  }
  std::erase_if(items, [&](const Item& item) {
    return std::ranges::any_of(
        gone, [&](const base::Value& one) { return item.id == one; });
  });
  Keep(context, extension.id());
  return std::string();
}

void Menus::RemoveAll(content::BrowserContext* context,
                      const std::string& extension_id) {
  items_.erase(extension_id);
  Keep(context, extension_id);
}

void Menus::Keep(content::BrowserContext* context,
                 const std::string& extension_id) {
  extensions::StateStore* const store =
      extensions::ExtensionSystem::Get(context)->state_store();
  if (!store) {
    return;
  }
  base::ListValue kept;
  for (const Item& item : items_[extension_id]) {
    // (One with a number is a page's of this run only.)
    if (item.id.is_string()) {
      base::DictValue how = item.how.Clone();
      how.Set("checked", item.checked);
      kept.Append(std::move(how));
    }
  }
  store->SetExtensionValue(extension_id, kKept, base::Value(std::move(kept)));
}

void Menus::Load(content::BrowserContext* context,
                 const extensions::Extension& extension) {
  if (!extensions::BackgroundInfo::HasLazyContext(&extension) ||
      !extension.permissions_data()->HasAPIPermission("contextMenus")) {
    return;
  }
  extensions::StateStore* const store =
      extensions::ExtensionSystem::Get(context)->state_store();
  if (store) {
    store->GetExtensionValue(
        extension.id(), kKept,
        base::BindOnce(&Menus::Loaded, weak_.GetWeakPtr(), extension.id()));
  }
}

void Menus::Loaded(const std::string& extension_id,
                   std::optional<base::Value> value) {
  if (!value || !value->is_list()) {
    return;
  }
  for (const base::Value& one : value->GetList()) {
    const base::Value* const id =
        one.is_dict() ? one.GetDict().Find("id") : nullptr;
    if (!id || Find(extension_id, *id)) {
      continue;
    }
    Item item;
    item.how = one.GetDict().Clone();
    item.id = id->Clone();
    if (const base::Value* parent = item.how.Find("parentId")) {
      item.parent = parent->Clone();
    }
    std::string error;
    ReadPatterns(item.how, "documentUrlPatterns", URLPattern::SCHEME_ALL,
                 &item.documents, &error);
    ReadPatterns(item.how, "targetUrlPatterns", URLPattern::SCHEME_ALL,
                 &item.targets, &error);
    item.checked = item.how.FindBool("checked").value_or(false);
    items_[extension_id].push_back(std::move(item));
  }
}

void Menus::Forget(const std::string& extension_id) {
  items_.erase(extension_id);
}

void Menus::Add(const std::string& extension_id,
                const std::string& name,
                const std::vector<Item>& items,
                const base::Value& parent,
                int depth,
                const ExtensionMenuPlace& place,
                std::vector<ExtensionMenuItem>* rows) {
  for (const Item& item : items) {
    if (item.parent != parent || depth > 6) {
      continue;
    }
    const std::string* const type = item.how.FindString("type");
    if ((type && *type == "separator") ||
        !item.how.FindBool("visible").value_or(true) ||
        !IsFor(item.how, place) ||
        (!item.documents.is_empty() &&
         !item.documents.MatchesURL(place.page) &&
         !item.documents.MatchesURL(place.frame))) {
      continue;
    }
    if (!item.targets.is_empty() && !item.targets.MatchesURL(place.link) &&
        !item.targets.MatchesURL(place.image)) {
      continue;
    }
    ExtensionMenuItem row;
    row.extension_id = extension_id;
    row.extension_name = name;
    // (A number is told from a string by its first letter.)
    row.item_id = (item.id.is_int() ? "#" : "=") + Text(item.id);
    row.title = *item.how.FindString("title");
    std::string selection = place.selection.substr(0, 60);
    base::ReplaceSubstringsAfterOffset(&row.title, 0, "%s", selection);
    row.enabled = item.how.FindBool("enabled").value_or(true);
    row.checkable = type && (*type == "checkbox" || *type == "radio");
    row.checked = item.checked;
    row.depth = depth;
    rows->push_back(std::move(row));
    Add(extension_id, name, items, item.id, depth + 1, place, rows);
  }
}

std::vector<ExtensionMenuItem> Menus::For(content::BrowserContext* context,
                                          const ExtensionMenuPlace& place) {
  std::vector<ExtensionMenuItem> rows;
  const extensions::ExtensionSet& enabled =
      extensions::ExtensionRegistry::Get(context)->enabled_extensions();
  for (const auto& [id, items] : items_) {
    if (const extensions::Extension* extension = enabled.GetByID(id)) {
      Add(id, extension->name(), items, base::Value(), 0, place, &rows);
    }
  }
  return rows;
}

void Menus::Chosen(content::WebContents* tab,
                   const ExtensionMenuPlace& place,
                   const ExtensionMenuItem& row) {
  content::BrowserContext* const context = tab->GetBrowserContext();
  const extensions::Extension* const extension =
      extensions::ExtensionRegistry::Get(context)->enabled_extensions().GetByID(
          row.extension_id);
  if (!extension || row.item_id.empty()) {
    return;
  }
  base::Value id;
  int number = 0;
  const std::string text = row.item_id.substr(1);
  if (row.item_id[0] == '#' && base::StringToInt(text, &number)) {
    id = base::Value(number);
  } else {
    id = base::Value(text);
  }
  Item* const item = Find(row.extension_id, id);
  if (!item) {
    return;
  }
  base::DictValue info;
  info.Set("menuItemId", id.Clone());
  if (!item->parent.is_none()) {
    info.Set("parentMenuItemId", item->parent.Clone());
  }
  const std::string* const type = item->how.FindString("type");
  if (type && (*type == "checkbox" || *type == "radio")) {
    info.Set("wasChecked", item->checked);
    if (*type == "checkbox") {
      item->checked = !item->checked;
    } else {
      // (One of those beside it.)
      for (Item& other : items_[row.extension_id]) {
        const std::string* const its = other.how.FindString("type");
        if (its && *its == "radio" && other.parent == item->parent) {
          other.checked = false;
        }
      }
      item->checked = true;
    }
    info.Set("checked", item->checked);
    Keep(context, row.extension_id);
  }
  info.Set("editable", place.editable);
  info.Set("pageUrl", place.page.spec());
  if (place.frame.is_valid() && place.frame != place.page) {
    info.Set("frameUrl", place.frame.spec());
  }
  info.Set("frameId", 0);
  if (place.link.is_valid()) {
    info.Set("linkUrl", place.link.spec());
  }
  if (place.image.is_valid()) {
    info.Set("mediaType", "image");
    info.Set("srcUrl", place.image.spec());
  }
  if (!place.selection.empty()) {
    info.Set("selectionText", place.selection);
  }
  // (To choose it is to let it have this page.)
  if (auto* granter =
          extensions::ActiveTabPermissionGranter::FromWebContents(tab)) {
    granter->GrantIfRequested(extension);
  }
  TellExtensions(context, "contextMenus.onClicked",
                 base::ListValue()
                     .Append(std::move(info))
                     .Append(TabValue(tab, extension)),
                 row.extension_id);
}

namespace {

using Action = ExtensionFunction::ResponseAction;

Action Answer(Call& call, const std::string& error) {
  return error.empty() ? call.Done() : call.Fail(error);
}

Action MenuCreate(Call& call) {
  return Answer(call, Menus::Get().Create(call.browser_context(),
                                          *call.extension(), call.Dict(0)));
}

Action MenuUpdate(Call& call) {
  return Answer(
      call, call.args().empty()
                ? std::string("No id")
                : Menus::Get().Update(call.browser_context(), *call.extension(),
                                      call.args()[0], call.Dict(1)));
}

Action MenuRemove(Call& call) {
  return Answer(
      call, call.args().empty()
                ? std::string("No id")
                : Menus::Get().Remove(call.browser_context(), *call.extension(),
                                      call.args()[0]));
}

Action MenuRemoveAll(Call& call) {
  Menus::Get().RemoveAll(call.browser_context(), call.extension_id());
  return call.Done();
}

}  // namespace

void RegisterMenus(ExtensionFunctionRegistry* registry) {
  Register<MenuCreate>(registry, "contextMenus.create");
  Register<MenuUpdate>(registry, "contextMenus.update");
  Register<MenuRemove>(registry, "contextMenus.remove");
  Register<MenuRemoveAll>(registry, "contextMenus.removeAll");
}

}  // namespace venetium
