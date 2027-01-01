// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Extensions (vi_extensions.h) over //extensions.

#include "venetium_ios/extensions/vi_extensions.h"

#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/utf_string_conversions.h"
#include "components/crx_file/id_util.h"
#include "components/prefs/pref_service.h"
#include "components/user_prefs/user_prefs.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/site_instance.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/extension_action.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/extension_util.h"
#include "extensions/browser/image_loader.h"
#include "extensions/browser/permissions/active_tab_permission_granter.h"
#include "extensions/browser/permissions/permissions_updater.h"
#include "extensions/browser/renderer_startup_helper.h"
#include "extensions/browser/uninstall_reason.h"
#include "extensions/browser/user_script_manager.h"
#include "extensions/browser/view_type_utils.h"
#include "extensions/common/extension.h"
#include "extensions/common/icons/extension_icon_set.h"
#include "extensions/common/features/feature_developer_mode_only.h"
#include "extensions/common/manifest.h"
#include "extensions/common/manifest_handlers/icons_handler.h"
#include "extensions/common/manifest_handlers/options_page_info.h"
#include "extensions/common/mojom/view_type.mojom.h"
#include "extensions/common/permissions/permissions_data.h"
#include "ui/gfx/geometry/size.h"
#include "ui/gfx/image/image.h"
#include "venetium_ios/extensions/api/vi_menus.h"
#include "venetium_ios/extensions/api/vi_notices.h"
#include "venetium_ios/extensions/vi_extension_installs.h"
#include "venetium_ios/extensions/vi_extension_system.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions_browser_client.h"
#include "venetium_ios/extensions/vi_extensions_content.h"
#include "venetium_ios/extensions/vi_extensions_prefs.h"
#include "venetium_ios/shell/vi_strings.h"

namespace venetium {

namespace {

using extensions::Extension;
using extensions::ExtensionAction;
using extensions::ExtensionPrefs;
using extensions::ExtensionRegistrar;
using extensions::ExtensionRegistry;
using extensions::Manifest;
namespace disable_reason = extensions::disable_reason;

// Of one that is a developer's, off while the developer mode is.
constexpr disable_reason::DisableReason kNoDeveloperMode =
    disable_reason::DISABLE_UNSUPPORTED_DEVELOPER_EXTENSION;

bool IsOfDeveloper(const Extension& extension) {
  return Manifest::IsUnpackedLocation(extension.location()) ||
         !extension.from_webstore();
}

class ExtensionsImpl : public Extensions {
 public:
  explicit ExtensionsImpl(content::BrowserContext* context)
      : context_(context),
        prefs_(user_prefs::UserPrefs::Get(context)),
        installs_(context, prefs_) {}

  void SetInterface(ExtensionsInterface* interface) override {
    ::venetium::SetInterface(interface);
  }

  std::vector<ExtensionFacts> List() override {
    std::vector<ExtensionFacts> list;
    const extensions::ExtensionSet all =
        Registry()->GenerateInstalledExtensionsSet();
    for (const scoped_refptr<const Extension>& extension : all) {
      ExtensionFacts facts;
      facts.id = extension->id();
      facts.name = extension->name();
      facts.version = extension->GetVersionForDisplay();
      facts.description = extension->description();
      facts.source = Manifest::IsUnpackedLocation(extension->location())
                         ? (extension->path().DirName() ==
                                    context_->GetPath().AppendASCII(
                                        kUnpackedDirectory)
                                ? ExtensionSource::kFile
                                : ExtensionSource::kDirectory)
                     : extension->from_webstore() ? ExtensionSource::kStore
                                                  : ExtensionSource::kFile;
      facts.enabled = Registrar()->IsExtensionEnabled(extension->id());
      facts.problem = ProblemOf(*extension);
      facts.permissions = PermissionsInWords(*extension);
      facts.options =
          extensions::OptionsPageInfo::GetOptionsPage(extension.get());
      if (extension->from_webstore()) {
        facts.store_page = GURL("https://chromewebstore.google.com/detail/" +
                                extension->id());
      }
      list.push_back(std::move(facts));
    }
    return list;
  }

  void Icon(const std::string& id,
            int pixels,
            base::OnceCallback<void(const SkBitmap&)> done) override {
    const Extension* const extension = Find(id);
    if (!extension) {
      std::move(done).Run(SkBitmap());
      return;
    }
    // (What the extension drew for itself, or else its own.)
    if (ExtensionAction* action = ActionOf(*extension)) {
      const gfx::Image drawn =
          action->GetExplicitlySetIcon(ExtensionAction::kDefaultTabId);
      if (!drawn.IsEmpty()) {
        std::move(done).Run(drawn.AsBitmap());
        return;
      }
    }
    extensions::ImageLoader::Get(context_)->LoadImageAsync(
        extension,
        extensions::IconsInfo::GetIconResource(
            extension, pixels, ExtensionIconSet::Match::kBigger),
        gfx::Size(pixels, pixels),
        base::BindOnce(
            [](base::OnceCallback<void(const SkBitmap&)> done,
               const gfx::Image& image) {
              std::move(done).Run(image.IsEmpty() ? SkBitmap()
                                                  : image.AsBitmap());
            },
            std::move(done)));
  }

  void SetEnabled(const std::string& id, bool enabled) override {
    const Extension* const extension = Find(id);
    if (!extension) {
      return;
    }
    if (!enabled) {
      Registrar()->DisableExtension(id, {disable_reason::DISABLE_USER_ACTION});
      return;
    }
    if (IsOfDeveloper(*extension) && !DeveloperMode()) {
      Interface() ? Interface()->ExtensionsChanged() : void();
      return;
    }
    if (!Prefs()->GetDisableReasons(id).contains(
            disable_reason::DISABLE_PERMISSIONS_INCREASE)) {
      Registrar()->EnableExtension(id);
      return;
    }
    if (!Interface()) {
      return;
    }
    Interface()->AskAboutExtension(
        QuestionOf(*extension, true),
        base::BindOnce(
            [](base::WeakPtr<ExtensionsImpl> self, const std::string& id,
               bool agreed) {
              const Extension* const extension =
                  self ? self->Find(id) : nullptr;
              if (extension && agreed) {
                self->Registrar()->GrantPermissionsAndEnableExtension(
                    *extension);
              }
              if (Interface()) {
                Interface()->ExtensionsChanged();
              }
            },
            weak_.GetWeakPtr(), id));
  }

  void Uninstall(const std::string& id) override {
    if (Find(id)) {
      std::u16string error;
      Registrar()->UninstallExtension(
          id, extensions::UNINSTALL_REASON_USER_INITIATED, &error);
    }
  }

  void Reload(const std::string& id) override {
    if (Find(id)) {
      Registrar()->ReloadExtension(id);
    }
  }

  bool DeveloperMode() override {
    return prefs_->GetBoolean(kDeveloperModePref);
  }

  void SetDeveloperMode(bool on) override {
    if (on == DeveloperMode()) {
      return;
    }
    prefs_->SetBoolean(kDeveloperModePref, on);
    extensions::SetCurrentDeveloperMode(
        extensions::util::GetBrowserContextId(context_), on);
    extensions::RendererStartupHelperFactory::GetForBrowserContext(context_)
        ->OnDeveloperModeChanged(on);
    if (extensions::UserScriptManager* scripts =
            extensions::ExtensionSystem::Get(context_)
                ->user_script_manager()) {
      scripts->SetUserScriptSourceEnabledForExtensions(
          extensions::UserScript::Source::kDynamicUserScript, on);
    }
    const extensions::ExtensionSet all =
        Registry()->GenerateInstalledExtensionsSet();
    for (const scoped_refptr<const Extension>& extension : all) {
      if (!IsOfDeveloper(*extension)) {
        continue;
      }
      const std::string id = extension->id();
      if (!on) {
        if (Registrar()->IsExtensionEnabled(id)) {
          Registrar()->DisableExtension(id, {kNoDeveloperMode});
        }
      } else if (Prefs()->GetDisableReasons(id).contains(kNoDeveloperMode)) {
        Registrar()->EnableExtension(id);
      }
    }
    if (Interface()) {
      Interface()->ExtensionsChanged();
    }
  }

  void InstallFrom(const base::FilePath& path, Installed done) override {
    if (!DeveloperMode()) {
      std::move(done).Run(std::string(),
                          Localized("This needs the developer mode."));
      return;
    }
    installs_.FromPath(path, std::move(done));
  }

  void InstallFromStore(const std::string& id,
                        base::RepeatingCallback<void(double)> progress,
                        Installed done) override {
    installs_.FromStore(id, std::move(progress), std::move(done));
  }

  // https://chromewebstore.google.com/detail/NAME/ID, and the store's older
  // address, chrome.google.com/webstore/detail/NAME/ID.
  std::string IdOfStorePage(const GURL& url) override {
    const bool is_store =
        url.SchemeIs("https") &&
        (url.GetHost() == "chromewebstore.google.com" ||
         (url.GetHost() == "chrome.google.com" &&
          url.GetPath().starts_with("/webstore/")));
    if (!is_store || url.GetPath().find("/detail/") == std::string::npos) {
      return std::string();
    }
    std::string path = url.GetPath();
    while (!path.empty()) {
      const size_t slash = path.rfind('/');
      const std::string part =
          slash == std::string::npos ? path : path.substr(slash + 1);
      if (crx_file::id_util::IdIsValid(part)) {
        return part;
      }
      if (part == "detail" || slash == std::string::npos) {
        break;
      }
      path.resize(slash);
    }
    return std::string();
  }

  bool IsInstalled(const std::string& id) override {
    return Find(id) != nullptr;
  }

  void Update(base::OnceCallback<void(int)> done) override {
    installs_.Update(std::move(done));
  }

  ExtensionButton Button(const std::string& id,
                         content::WebContents* tab) override {
    ExtensionButton button;
    const Extension* const extension =
        Registry()->enabled_extensions().GetByID(id);
    ExtensionAction* const action = extension ? ActionOf(*extension) : nullptr;
    if (!action) {
      return button;
    }
    const int tab_id =
        tab ? TabId(tab) : static_cast<int>(ExtensionAction::kDefaultTabId);
    button.there = true;
    button.enabled = action->GetIsVisible(tab_id);
    button.popup = action->HasPopup(tab_id);
    button.title = action->GetTitle(tab_id);
    button.badge = action->GetDisplayBadgeText(tab_id);
    button.badge_color = action->GetBadgeBackgroundColor(tab_id);
    button.badge_text_color = action->GetBadgeTextColor(tab_id);
    if (tab) {
      button.works_here = extension->permissions_data()->CanAccessPage(
                              tab->GetLastCommittedURL(), tab_id, nullptr) ||
                          extension->permissions_data()->CanRunContentScriptOnPage(
                              tab->GetLastCommittedURL(), tab_id, nullptr);
    }
    return button;
  }

  std::unique_ptr<content::WebContents> Press(
      const std::string& id,
      content::WebContents* tab) override {
    const Extension* const extension =
        Registry()->enabled_extensions().GetByID(id);
    ExtensionAction* const action = extension ? ActionOf(*extension) : nullptr;
    if (!action || !tab || !action->GetIsVisible(TabId(tab))) {
      return nullptr;
    }
    if (auto* granter =
            extensions::ActiveTabPermissionGranter::FromWebContents(tab)) {
      granter->GrantIfRequested(extension);
    }
    if (action->HasPopup(TabId(tab))) {
      return Page(*extension, action->GetPopupUrl(TabId(tab)),
                  extensions::mojom::ViewType::kExtensionPopup);
    }
    const char* const event =
        action->action_type() == extensions::ActionInfo::Type::kAction
            ? "action.onClicked"
        : action->action_type() == extensions::ActionInfo::Type::kBrowser
            ? "browserAction.onClicked"
            : "pageAction.onClicked";
    TellExtensions(context_, event,
                   base::ListValue().Append(TabValue(tab, extension)), id);
    return nullptr;
  }

  std::unique_ptr<content::WebContents> OpenPage(const std::string& id,
                                                 const GURL& url) override {
    const Extension* const extension =
        Registry()->enabled_extensions().GetByID(id);
    if (!extension || !extension->origin().IsSameOriginWith(url)) {
      return nullptr;
    }
    return Page(*extension, url, extensions::mojom::ViewType::kTabContents);
  }

  std::vector<ExtensionMenuItem> MenuFor(
      content::WebContents* tab,
      const ExtensionMenuPlace& place) override {
    return Menus::Get().For(context_, place);
  }

  void MenuItemChosen(content::WebContents* tab,
                      const ExtensionMenuPlace& place,
                      const ExtensionMenuItem& item) override {
    Menus::Get().Chosen(tab, place, item);
  }

  void NoticeTapped(const std::string& id,
                    const std::string& notice_id) override {
    ::venetium::NoticeTapped(context_, id, notice_id);
  }
  void NoticeClosed(const std::string& id,
                    const std::string& notice_id) override {
    ::venetium::NoticeClosed(context_, id, notice_id);
  }

  void TabOpened(content::WebContents* tab) override {
    if (tab->GetBrowserContext() == context_) {
      PrepareTab(tab);
      TellTabCreated(tab);
    }
  }
  void TabSelected(content::WebContents* tab) override {
    if (TabId(tab) >= 0) {
      TellTabActivated(tab);
    }
  }
  void TabMoved(content::WebContents* tab, int from, int to) override {
    if (TabId(tab) >= 0) {
      TellTabMoved(tab, from, to);
    }
  }
  void TabClosing(content::WebContents* tab) override {
    const int id = TabId(tab);
    if (id < 0) {
      return;
    }
    TellTabRemoved(tab);
    // (What was set for it alone.)
    const extensions::ExtensionSet& enabled = Registry()->enabled_extensions();
    for (const scoped_refptr<const Extension>& extension : enabled) {
      if (ExtensionAction* action = ActionOf(*extension)) {
        action->ClearAllValuesForTab(id);
      }
    }
  }

  // (V8 is one for the pages of all: it cannot say whose heap is whose.)
  uint64_t Memory(const std::string& id) override { return 0; }

 private:
  ExtensionRegistry* Registry() { return ExtensionRegistry::Get(context_); }
  ExtensionRegistrar* Registrar() { return ExtensionRegistrar::Get(context_); }
  ExtensionPrefs* Prefs() { return ExtensionPrefs::Get(context_); }

  const Extension* Find(const std::string& id) {
    return Registry()->GetInstalledExtension(id);
  }

  ExtensionAction* ActionOf(const Extension& extension) {
    return extensions::ExtensionActionManager::Get(context_)
        ->GetExtensionAction(extension);
  }

  std::string ProblemOf(const Extension& extension) {
    const extensions::DisableReasonSet reasons =
        Prefs()->GetDisableReasons(extension.id());
    if (reasons.contains(disable_reason::DISABLE_PERMISSIONS_INCREASE)) {
      return Localized("Its new version needs more rights");
    }
    if (reasons.contains(kNoDeveloperMode)) {
      return Localized("Works in the developer mode only");
    }
    if (reasons.contains(disable_reason::DISABLE_CORRUPTED)) {
      return Localized("Its files are damaged");
    }
    if (reasons.contains(disable_reason::DISABLE_UNSUPPORTED_REQUIREMENT)) {
      return Localized("This device cannot do what it needs");
    }
    return std::string();
  }

  std::unique_ptr<content::WebContents> Page(
      const Extension& extension,
      const GURL& url,
      extensions::mojom::ViewType type) {
    content::WebContents::CreateParams params(
        context_, content::SiteInstance::CreateForURL(context_, url));
    std::unique_ptr<content::WebContents> page =
        content::WebContents::Create(params);
    PrepareContents(page.get());
    extensions::SetViewType(page.get(), type);
    content::NavigationController::LoadURLParams load(url);
    load.transition_type = ui::PAGE_TRANSITION_AUTO_TOPLEVEL;
    page->GetController().LoadURLWithParams(load);
    return page;
  }

  const raw_ptr<content::BrowserContext> context_;
  const raw_ptr<PrefService> prefs_;
  ExtensionInstalls installs_;
  base::WeakPtrFactory<ExtensionsImpl> weak_{this};
};

}  // namespace

// static
Extensions* Extensions::Get() {
  if (!AreExtensionsPossible()) {
    return nullptr;
  }
  auto* const client = static_cast<ExtensionsBrowserClientImpl*>(
      extensions::ExtensionsBrowserClient::Get());
  if (!client || !client->context()) {
    return nullptr;
  }
  static base::NoDestructor<ExtensionsImpl> extensions(client->context());
  return extensions.get();
}

}  // namespace venetium
