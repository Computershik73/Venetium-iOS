// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/api/vi_management.h"

#include <memory>
#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/task/sequenced_task_runner.h"
#include "extensions/browser/api/management/management_api.h"
#include "extensions/browser/api/management/management_api_delegate.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/common/api/management.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest_handlers/icons_handler.h"
#include "extensions/common/manifest_handlers/manifest_url_handlers.h"

namespace venetium {
namespace {

using extensions::Extension;
using extensions::ExtensionId;

// An extension sees what else is installed (with the "management" right, in the
// question's words "Manage your extensions") and may turn another off. To turn one
// on or to uninstall one is the user's, in the list: the call is answered as if
// the user had said no.
class Management : public extensions::ManagementAPIDelegate {
 public:
  bool LaunchAppFunctionDelegate(const Extension*,
                                 content::BrowserContext*) const override {
    return false;
  }
  GURL GetFullLaunchURL(const Extension*) const override { return GURL(); }
  extensions::LaunchType GetLaunchType(const extensions::ExtensionPrefs*,
                                       const Extension*) const override {
    return extensions::LaunchType::kDefault;
  }
  std::unique_ptr<extensions::InstallPromptDelegate> SetEnabledFunctionDelegate(
      content::WebContents*,
      content::BrowserContext*,
      const Extension*,
      base::OnceCallback<void(bool)> callback) const override {
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(callback), false));
    return std::make_unique<extensions::InstallPromptDelegate>();
  }
  void EnableExtension(content::BrowserContext*,
                       const ExtensionId&) const override {}
  void DisableExtension(
      content::BrowserContext* context,
      const Extension* source,
      const ExtensionId& id,
      extensions::disable_reason::DisableReason reason) const override {
    extensions::ExtensionRegistrar::Get(context)->DisableExtensionWithSource(
        source, id, reason);
  }
  std::unique_ptr<extensions::UninstallDialogDelegate> UninstallFunctionDelegate(
      extensions::ManagementUninstallFunctionBase* function,
      const Extension*,
      bool) const override {
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE,
        base::BindOnce(&extensions::ManagementUninstallFunctionBase::
                           OnExtensionUninstallDialogClosed,
                       base::WrapRefCounted(function), false,
                       std::u16string()));
    return std::make_unique<extensions::UninstallDialogDelegate>();
  }
  bool UninstallExtension(content::BrowserContext*,
                          const std::string&,
                          extensions::UninstallReason,
                          std::u16string*) const override {
    return false;
  }
  bool CreateAppShortcutFunctionDelegate(
      extensions::ManagementCreateAppShortcutFunction*,
      const Extension*,
      std::string*) const override {
    return false;
  }
  void SetLaunchType(content::BrowserContext*,
                     const ExtensionId&,
                     extensions::LaunchType) const override {}
  std::unique_ptr<extensions::AppForLinkDelegate>
  GenerateAppForLinkFunctionDelegate(
      extensions::ManagementGenerateAppForLinkFunction*,
      content::BrowserContext*,
      const std::string&,
      const GURL&) const override {
    return nullptr;
  }
  bool CanContextInstallWebApps(content::BrowserContext*) const override {
    return false;
  }
  void InstallOrLaunchReplacementWebApp(
      content::BrowserContext*,
      const GURL&,
      InstallOrLaunchWebAppCallback callback) const override {
    std::move(callback).Run(InstallOrLaunchWebAppResult::kInvalidWebApp);
  }
  // (Chrome's chrome://extension-icon is not here.)
  GURL GetIconURL(const Extension* extension,
                  int size,
                  ExtensionIconSet::Match match,
                  bool) const override {
    return extensions::IconsInfo::GetIconURL(extension, size, match);
  }
  GURL GetEffectiveUpdateURL(const Extension& extension,
                             content::BrowserContext*) const override {
    return extensions::ManifestURL::GetUpdateURL(&extension);
  }
  void ShowMv2DeprecationReEnableDialog(
      content::BrowserContext*,
      content::WebContents*,
      const Extension&,
      base::OnceCallback<void(bool)> done) const override {
    std::move(done).Run(false);
  }
};

}  // namespace

extensions::ManagementAPIDelegate* CreateManagementDelegate() {
  return new Management();
}

}  // namespace venetium
