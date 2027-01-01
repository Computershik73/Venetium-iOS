// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.contextMenus: the rows that extensions add to the menu of a long press.

#ifndef VENETIUM_IOS_EXTENSIONS_API_VI_MENUS_H_
#define VENETIUM_IOS_EXTENSIONS_API_VI_MENUS_H_

#include <map>
#include <string>
#include <vector>

#include "base/memory/weak_ptr.h"
#include "base/values.h"
#include "extensions/common/url_pattern_set.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace content {
class BrowserContext;
class WebContents;
}  // namespace content

namespace extensions {
class Extension;
}  // namespace extensions

namespace venetium {

class Menus {
 public:
  static Menus& Get();

  // An item's id is a string, or a number where the extension gave none.
  // Each says what was wrong, or nothing.
  std::string Create(content::BrowserContext* context,
                     const extensions::Extension& extension,
                     const base::DictValue& how);
  std::string Update(content::BrowserContext* context,
                     const extensions::Extension& extension,
                     const base::Value& id,
                     const base::DictValue& how);
  std::string Remove(content::BrowserContext* context,
                     const extensions::Extension& extension,
                     const base::Value& id);
  void RemoveAll(content::BrowserContext* context,
                 const std::string& extension_id);

  // A worker adds its items once, when it is installed: they are kept.
  void Load(content::BrowserContext* context,
            const extensions::Extension& extension);
  void Forget(const std::string& extension_id);

  std::vector<ExtensionMenuItem> For(content::BrowserContext* context,
                                     const ExtensionMenuPlace& place);
  void Chosen(content::WebContents* tab,
              const ExtensionMenuPlace& place,
              const ExtensionMenuItem& item);

 private:
  struct Item {
    Item();
    Item(Item&&);
    Item& operator=(Item&&);
    ~Item();

    base::Value id;
    base::Value parent;
    // As the extension gave it.
    base::DictValue how;
    extensions::URLPatternSet documents;
    extensions::URLPatternSet targets;
    bool checked = false;
  };

  Item* Find(const std::string& extension_id, const base::Value& id);
  static std::string Read(const extensions::Extension& extension, Item* item);
  void Keep(content::BrowserContext* context, const std::string& extension_id);
  void Loaded(const std::string& extension_id,
              std::optional<base::Value> value);
  void Add(const std::string& extension_id,
           const std::string& name,
           const std::vector<Item>& items,
           const base::Value& parent,
           int depth,
           const ExtensionMenuPlace& place,
           std::vector<ExtensionMenuItem>* rows);

  std::map<std::string, std::vector<Item>> items_;
  base::WeakPtrFactory<Menus> weak_{this};
};

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_API_VI_MENUS_H_
