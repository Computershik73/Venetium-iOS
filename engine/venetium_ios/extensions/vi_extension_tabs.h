// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The interface's tabs as extensions know them: numbers, their state as
// chrome.tabs gives it, and what of it an extension may see. There is one window.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_TABS_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_TABS_H_

#include <string>
#include <vector>

#include "base/values.h"

namespace content {
class BrowserContext;
class WebContents;
}  // namespace content

namespace extensions {
class Extension;
class ScriptExecutor;
}  // namespace extensions

namespace venetium {

class ExtensionsInterface;

inline constexpr int kTheWindow = 1;

// (Null until the interface is there.)
ExtensionsInterface* Interface();
void SetInterface(ExtensionsInterface* interface);

// Tells the interface that what it shows of the extensions has changed: once,
// however often it is called in one turn of the loop.
void TellChanged();

// What every WebContents has of //extensions; and a tab's number with it.
void PrepareContents(content::WebContents* contents);
void PrepareTab(content::WebContents* contents);

// -1 if it is no tab.
int TabId(const content::WebContents* contents);
content::WebContents* TabById(int id);
// In the order of the interface; -1 if it is none of them.
int TabIndex(content::WebContents* contents);
extensions::ScriptExecutor* ExecutorOf(content::WebContents* contents);

// chrome.tabs.Tab, as |extension| may see it (a null one: all of it).
base::DictValue TabValue(content::WebContents* contents,
                         const extensions::Extension* extension);
// chrome.windows.Window.
base::DictValue WindowValue(const extensions::Extension* extension,
                            bool with_tabs);

// The interface's news, to the extensions' events.
void TellTabCreated(content::WebContents* contents);
void TellTabActivated(content::WebContents* contents);
void TellTabMoved(content::WebContents* contents, int from, int to);
void TellTabRemoved(content::WebContents* contents);

// An event for all who listen, or for |extension_id| only.
void TellExtensions(content::BrowserContext* context,
                    const std::string& event,
                    base::ListValue args,
                    const std::string& extension_id = std::string());

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_TABS_H_
