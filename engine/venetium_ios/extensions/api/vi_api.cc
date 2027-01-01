// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/api/vi_api.h"

#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/strcat.h"
#include "content/public/browser/web_contents.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace venetium {

const base::DictValue& Call::Dict(size_t index) const {
  static const base::NoDestructor<base::DictValue> nothing;
  return index < args().size() && args()[index].is_dict()
             ? args()[index].GetDict()
             : *nothing;
}

int Call::Int(size_t index, int otherwise) const {
  return index < args().size() && args()[index].is_int() ? args()[index].GetInt()
                                                        : otherwise;
}

std::string Call::String(size_t index) const {
  return index < args().size() && args()[index].is_string()
             ? args()[index].GetString()
             : std::string();
}

content::WebContents* Call::Tab(size_t index, std::string* error) const {
  if (index < args().size() && args()[index].is_int()) {
    const int id = args()[index].GetInt();
    content::WebContents* const contents = TabById(id);
    if (!contents) {
      *error = base::StrCat(
          {"No tab with id: ", base::NumberToString(id), "."});
    }
    return contents;
  }
  content::WebContents* const contents =
      Interface() ? Interface()->SelectedTab() : nullptr;
  if (!contents) {
    *error = "No active tab";
  }
  return contents;
}

void ApiFunctions::RegisterExtensionFunctions(
    ExtensionFunctionRegistry* registry) {
  RegisterTabs(registry);
  RegisterActions(registry);
  RegisterMenus(registry);
  RegisterCookies(registry);
  RegisterNavigations(registry);
  RegisterOthers(registry);
}

}  // namespace venetium
