// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Chrome's extensions in Venetium: what the interface (shell/vi_extensions_ui.mm,
// the menu, the store's bar) and the engine (this directory, over Chromium's
// //extensions) say to each other. The interface knows nothing else of //extensions,
// the engine nothing of UIKit.
//
// All of it is the main thread's.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_H_

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/callback.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkColor.h"
#include "url/gurl.h"

namespace content {
class BrowserContext;
class WebContents;
}  // namespace content

namespace venetium {

// Where an extension came from.
enum class ExtensionSource {
  kStore,      // the Chrome Web Store
  kFile,       // a .crx or .zip of the user's (developer mode)
  kDirectory,  // a folder of the user's, which stays where it is (developer mode)
};

struct ExtensionFacts {
  std::string id;
  std::string name;
  std::string version;
  std::string description;
  ExtensionSource source = ExtensionSource::kStore;
  bool enabled = true;
  // Why it is off though the user did not turn it off ("needs more rights"), in
  // the interface's language, or empty.
  std::string problem;
  // What it may do, a sentence each, in words (PermissionMessages).
  std::vector<std::string> permissions;
  // Its page of options, or an empty address.
  GURL options;
  // It is in the store under this address, or nothing.
  GURL store_page;
};

// An extension's button as it is on one tab now.
struct ExtensionButton {
  bool there = false;    // It has an action at all.
  bool enabled = false;  // It may be pressed on this tab.
  bool popup = false;    // A press opens a page of its own (not an event).
  std::string title;
  std::string badge;
  SkColor badge_color = SK_ColorTRANSPARENT;
  SkColor badge_text_color = SK_ColorWHITE;
  // It may read or change the page of this tab.
  bool works_here = false;
};

// A row that an extension added to the menu of a long press.
struct ExtensionMenuItem {
  std::string extension_id;
  std::string extension_name;
  std::string item_id;
  std::string title;
  bool enabled = true;
  bool checkable = false;
  bool checked = false;
  int depth = 0;  // Of a submenu: 1, 2...
};

// What was under the finger.
struct ExtensionMenuPlace {
  GURL page;
  GURL frame;
  GURL link;
  GURL image;
  std::string selection;
  bool editable = false;
};

// What is asked before an extension is installed, or given more rights.
struct ExtensionQuestion {
  std::string id;
  std::string name;
  std::string version;
  SkBitmap icon;
  std::vector<std::string> permissions;
  // It is there already, and wants more than it had.
  bool more_rights = false;
};

// The interface, as the engine sees it. Tabs are known by their WebContents.
class ExtensionsInterface {
 public:
  virtual ~ExtensionsInterface() = default;

  // The list, a button, a badge or a switch changed: what shows them is to be
  // asked for anew. (At most once in a turn of the loop.)
  virtual void ExtensionsChanged() = 0;

  // |answer| has to be run, with true if the user agrees.
  virtual void AskAboutExtension(const ExtensionQuestion& question,
                                 base::OnceCallback<void(bool)> answer) = 0;

  // Tabs, in the order that the user sees them in. There is one window.
  virtual std::vector<content::WebContents*> Tabs() = 0;
  virtual content::WebContents* SelectedTab() = 0;
  // (Null if there can be none.)
  virtual content::WebContents* OpenTab(const GURL& url,
                                        bool select,
                                        int index /* -1: at the end */) = 0;
  virtual void SelectTab(content::WebContents* tab) = 0;
  virtual void CloseTab(content::WebContents* tab) = 0;
  virtual bool MoveTab(content::WebContents* tab, int index) = 0;
  virtual std::string TitleOfTab(content::WebContents* tab) = 0;

  // chrome.action.openPopup(), and a page that an extension opens as a window
  // of its own.
  virtual void ShowExtensionPopup(const std::string& id) = 0;
  // chrome.notifications, shown in the browser's own bar. An empty |title| and
  // |text| take it away.
  virtual void ShowExtensionNotice(const std::string& id,
                                   const std::string& notice_id,
                                   const std::string& title,
                                   const std::string& text) = 0;
};

// The engine, as the interface sees it.
class Extensions {
 public:
  virtual ~Extensions() = default;

  // Null where there are none: 256 MB of memory, or --disable-extensions.
  static Extensions* Get();

  virtual void SetInterface(ExtensionsInterface* interface) = 0;

  virtual std::vector<ExtensionFacts> List() = 0;
  // |done| gets a null bitmap if it has none.
  virtual void Icon(const std::string& id,
                    int pixels,
                    base::OnceCallback<void(const SkBitmap&)> done) = 0;

  virtual void SetEnabled(const std::string& id, bool enabled) = 0;
  virtual void Uninstall(const std::string& id) = 0;
  // Loads it again from its folder (developer mode).
  virtual void Reload(const std::string& id) = 0;

  // The developer mode, kept over restarts. Off: folders' and files' extensions
  // are turned off, as Chrome does.
  virtual bool DeveloperMode() = 0;
  virtual void SetDeveloperMode(bool on) = 0;

  // |error| is empty if it was installed, in words otherwise; "" and an id.
  using Installed =
      base::OnceCallback<void(const std::string& id, const std::string& error)>;
  // A folder with a manifest.json, a .zip or a .crx. Needs the developer mode.
  virtual void InstallFrom(const base::FilePath& path, Installed done) = 0;
  // From the Chrome Web Store: fetched from Google's servers, its signature (the
  // publisher's and the store's) checked. |progress| from 0 to 1.
  virtual void InstallFromStore(
      const std::string& id,
      base::RepeatingCallback<void(double)> progress,
      Installed done) = 0;
  // The extension that |url| is the store's page of, or an empty string.
  virtual std::string IdOfStorePage(const GURL& url) = 0;
  virtual bool IsInstalled(const std::string& id) = 0;
  // Looks for newer versions now (it does by itself once a day).
  virtual void Update(base::OnceCallback<void(int updated)> done) = 0;

  virtual ExtensionButton Button(const std::string& id,
                                 content::WebContents* tab) = 0;
  // A press. Gives the tab's page to the extension (activeTab). If it has a popup,
  // the page of it, which the interface shows and owns; else null, and the
  // extension was told.
  virtual std::unique_ptr<content::WebContents> Press(
      const std::string& id,
      content::WebContents* tab) = 0;
  // A page of an extension's (its options), to be shown as a tab is.
  virtual std::unique_ptr<content::WebContents> OpenPage(
      const std::string& id,
      const GURL& url) = 0;

  virtual std::vector<ExtensionMenuItem> MenuFor(
      content::WebContents* tab,
      const ExtensionMenuPlace& place) = 0;
  virtual void MenuItemChosen(content::WebContents* tab,
                              const ExtensionMenuPlace& place,
                              const ExtensionMenuItem& item) = 0;

  // A notice (ShowExtensionNotice) was touched, or closed by the user.
  virtual void NoticeTapped(const std::string& id,
                            const std::string& notice_id) = 0;
  virtual void NoticeClosed(const std::string& id,
                            const std::string& notice_id) = 0;

  // The interface's tabs: that there is one, that it is in front, moved, gone.
  virtual void TabOpened(content::WebContents* tab) = 0;
  virtual void TabSelected(content::WebContents* tab) = 0;
  virtual void TabMoved(content::WebContents* tab, int from, int to) = 0;
  virtual void TabClosing(content::WebContents* tab) = 0;

  // What is not on the disk yet: the app goes to the background.
  virtual void Save() = 0;

  // The JavaScript heap of its background worker and pages in bytes, or 0 if
  // nothing of it runs.
  virtual uint64_t Memory(const std::string& id) = 0;
};

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_H_
