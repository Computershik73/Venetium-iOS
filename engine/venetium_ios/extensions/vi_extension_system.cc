// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/vi_extension_system.h"

#include <utility>

#include "base/barrier_closure.h"
#include "base/command_line.h"
#include "base/files/file_enumerator.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "components/keyed_service/content/browser_context_dependency_manager.h"
#include "components/prefs/pref_service.h"
#include "components/user_prefs/user_prefs.h"
#include "components/value_store/value_store_factory_impl.h"
#include "content/public/browser/back_forward_cache.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/storage_partition.h"
#include "extensions/browser/api/storage/storage_frontend.h"
#include "extensions/browser/content_verifier/content_verifier.h"
#include "extensions/browser/crx_installer.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/extension_assets_manager.h"
#include "extensions/browser/extension_file_task_runner.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extension_prefs_factory.h"
#include "extensions/browser/extension_registry_factory.h"
#include "extensions/browser/extensions_browser_client.h"
#include "extensions/browser/management_policy.h"
#include "extensions/browser/null_app_sorting.h"
#include "extensions/browser/permissions/permissions_updater.h"
#include "extensions/browser/quota_service.h"
#include "extensions/browser/service_worker_manager.h"
#include "extensions/browser/state_store.h"
#include "extensions/browser/unpacked_installer.h"
#include "extensions/browser/user_script_manager.h"
#include "extensions/common/extension.h"
#include "extensions/common/extension_l10n_util.h"
#include "extensions/common/file_util.h"
#include "extensions/common/manifest.h"
#include "extensions/common/permissions/permission_message_provider.h"
#include "extensions/common/permissions/permission_set.h"
#include "extensions/common/permissions/permissions_data.h"
#include "venetium_ios/extensions/api/vi_cookies.h"
#include "venetium_ios/extensions/api/vi_menus.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions.h"
#include "venetium_ios/shell/vi_strings.h"

namespace venetium {

namespace {

using extensions::Extension;
using extensions::ExtensionPrefs;
using extensions::ExtensionRegistrar;
using extensions::ExtensionRegistry;
using extensions::Manifest;

struct Installed {
  std::string id;
  base::FilePath path;
  extensions::mojom::ManifestLocation location;
  int flags;
};

// On a thread that may wait for the disk.
std::vector<scoped_refptr<Extension>> LoadAll(
    const base::FilePath& directory,
    const std::vector<Installed>& installed) {
  std::vector<scoped_refptr<Extension>> loaded;
  for (const Installed& one : installed) {
    std::u16string error;
    scoped_refptr<Extension> extension = extensions::file_util::LoadExtension(
        one.path, one.id, one.location, one.flags, &error);
    if (extension) {
      loaded.push_back(std::move(extension));
    } else {
      LOG(ERROR) << "vi: an extension could not be loaded: " << one.id << ": "
                 << error;
    }
    // (Older versions of it that an update left.)
    if (one.path.DirName().DirName() == directory) {
      base::FileEnumerator versions(one.path.DirName(), false,
                                    base::FileEnumerator::DIRECTORIES);
      for (base::FilePath version = versions.Next(); !version.empty();
           version = versions.Next()) {
        if (version != one.path) {
          base::DeletePathRecursively(version);
        }
      }
    }
  }
  return loaded;
}

// Those whose files are not there: closed between the one and the other. (A folder
// of the user's may come back.)
std::vector<Installed> WithoutFiles(const std::vector<Installed>& installed) {
  std::vector<Installed> gone;
  for (const Installed& one : installed) {
    if (!Manifest::IsUnpackedLocation(one.location) &&
        !base::PathExists(one.path)) {
      gone.push_back(one);
    }
  }
  return gone;
}

// The rules it gave declarativeNetRequest while it ran. (//extensions removes the
// folder only if it is empty, and it is not.)
void DeleteRules(content::BrowserContext* context, const std::string& id) {
  extensions::GetExtensionFileTaskRunner()->PostTask(
      FROM_HERE, base::GetDeletePathRecursivelyCallback(
                     context->GetPath()
                         .AppendASCII("DNR Extension Rules")
                         .AppendASCII(id)));
}

// Extensions only. A theme has nothing to change here; and a hosted app would give
// chrome.* to the pages of a site, which in a browser of one process only an
// address of chrome-extension:// may have.
class OnlyExtensions : public extensions::ManagementPolicy::Provider {
 public:
  std::string GetDebugPolicyProviderName() const override {
    return "OnlyExtensions";
  }
  bool UserMayLoad(const Extension* extension,
                   std::u16string* error) const override {
    if (extension->is_extension()) {
      return true;
    }
    if (error) {
      *error =
          base::UTF8ToUTF16(Localized("Themes and apps are not supported."));
    }
    return false;
  }
};

// (A page that waits to be gone back to would have the scripts of before.)
void ForgetPagesBehind() {
  if (Interface()) {
    for (content::WebContents* tab : Interface()->Tabs()) {
      tab->GetController().GetBackForwardCache().Flush();
    }
  }
}

}  // namespace

ExtensionSystemImpl::ExtensionSystemImpl(content::BrowserContext* context)
    : context_(context) {
  store_factory_ = base::MakeRefCounted<value_store::ValueStoreFactoryImpl>(
      context_->GetPath());
  using Store = extensions::StateStore;
  state_store_ = std::make_unique<Store>(context_, store_factory_,
                                         Store::BackendType::STATE, true);
  rules_store_ = std::make_unique<Store>(context_, store_factory_,
                                         Store::BackendType::RULES, false);
  scripts_store_ = std::make_unique<Store>(context_, store_factory_,
                                           Store::BackendType::SCRIPTS, false);
  static base::NoDestructor<OnlyExtensions> only_extensions;
  policy_ = std::make_unique<extensions::ManagementPolicy>();
  policy_->RegisterProvider(only_extensions.get());
}

ExtensionSystemImpl::~ExtensionSystemImpl() = default;

// static
ExtensionSystemImpl* ExtensionSystemImpl::Get(
    content::BrowserContext* context) {
  return static_cast<ExtensionSystemImpl*>(
      ExtensionSystemImplFactory::GetInstance()->GetForBrowserContext(context));
}

void ExtensionSystemImpl::Shutdown() {
  registry_observation_.Reset();
  scripts_.reset();
  workers_.reset();
}

void ExtensionSystemImpl::InitForRegularProfile(bool extensions_enabled) {
  Start();
}

void ExtensionSystemImpl::Start() {
  if (started_) {
    return;
  }
  started_ = true;
  // (Their names and texts, in the interface's language if they have it.)
  const std::string languages = AcceptLanguages();
  extension_l10n_util::SetProcessLocale(
      languages.substr(0, languages.find(',')));
  registry_observation_.Observe(ExtensionRegistry::Get(context_));
  const base::FilePath installed =
      context_->GetPath().AppendASCII(kInstalledDirectory);
  ExtensionRegistrar::Get(context_)->Init(
      this, true, base::CommandLine::ForCurrentProcess(), installed,
      context_->GetPath().AppendASCII(kUnpackedDirectory));
  workers_ = std::make_unique<extensions::ServiceWorkerManager>(context_);
  scripts_ = std::make_unique<extensions::UserScriptManager>(context_);
  quota_ = std::make_unique<extensions::QuotaService>();
  sorting_ = std::make_unique<extensions::NullAppSorting>();

  std::vector<Installed> all;
  ExtensionPrefs* const prefs = ExtensionPrefs::Get(context_);
  for (const extensions::ExtensionInfo& info :
       prefs->GetInstalledExtensionsInfo()) {
    all.push_back({info.extension_id, info.extension_path,
                   info.extension_location,
                   prefs->GetCreationFlags(info.extension_id)});
  }
  extensions::GetExtensionFileTaskRunner()->PostTaskAndReplyWithResult(
      FROM_HERE, base::BindOnce(&WithoutFiles, all),
      base::BindOnce(
          [](base::WeakPtr<ExtensionSystemImpl> self,
             std::vector<Installed> gone) {
            for (const Installed& one : gone) {
              if (self) {
                ExtensionPrefs::Get(self->context_)
                    ->OnExtensionUninstalled(one.id, one.location, false);
                DeleteRules(self->context_, one.id);
                self->SaveSoon();
              }
            }
          },
          weak_.GetWeakPtr()));
  extensions::GetExtensionFileTaskRunner()->PostTaskAndReplyWithResult(
      FROM_HERE, base::BindOnce(&LoadAll, installed, std::move(all)),
      base::BindOnce(&ExtensionSystemImpl::Loaded, weak_.GetWeakPtr()));
}

void ExtensionSystemImpl::Loaded(
    std::vector<scoped_refptr<Extension>> loaded) {
  for (scoped_refptr<Extension>& extension : loaded) {
    ExtensionRegistrar::Get(context_)->AddExtension(std::move(extension));
  }
  LOG(WARNING) << "vi: extensions: " << loaded.size() << " installed, "
               << ExtensionRegistry::Get(context_)->enabled_extensions().size()
               << " on";
  // (If none has scripts to read, nobody says that they are read.)
  if (!scripts_->HasPendingExtensionLoads()) {
    extensions::ExtensionsBrowserClient::Get()->SignalContentScriptsLoaded(
        context_);
  }
  ready_.Signal();
  TellChanged();
}

void ExtensionSystemImpl::SaveSoon() {
  if (saving_) {
    return;
  }
  saving_ = true;
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(
          [](base::WeakPtr<ExtensionSystemImpl> self) {
            if (self) {
              self->saving_ = false;
              user_prefs::UserPrefs::Get(self->context_)->CommitPendingWrite();
            }
          },
          weak_.GetWeakPtr()),
      base::Milliseconds(300));
}

void ExtensionSystemImpl::CheckRights(const Extension* extension) {
  extensions::PermissionsUpdater(context_).InitializePermissions(extension);
  if (Manifest::IsUnpackedLocation(extension->location())) {
    return;  // (The user's own.)
  }
  ExtensionPrefs* const prefs = ExtensionPrefs::Get(context_);
  const std::unique_ptr<const extensions::PermissionSet> granted =
      prefs->GetGrantedPermissions(extension->id());
  const std::unique_ptr<const extensions::PermissionSet> later =
      prefs->GetRuntimeGrantedPermissions(extension->id());
  const std::unique_ptr<const extensions::PermissionSet> all =
      extensions::PermissionSet::CreateUnion(*granted, *later);
  if (extensions::PermissionMessageProvider::Get()->IsPrivilegeIncrease(
          *all, extension->permissions_data()->active_permissions(),
          extension->GetType())) {
    prefs->AddDisableReason(
        extension->id(),
        extensions::disable_reason::DISABLE_PERMISSIONS_INCREASE);
    return;
  }
  extensions::PermissionsUpdater(context_).GrantActivePermissions(extension);
  prefs->RemoveDisableReason(
      extension->id(),
      extensions::disable_reason::DISABLE_PERMISSIONS_INCREASE);
}

void ExtensionSystemImpl::PreAddExtension(const Extension* extension,
                                          const Extension* old_extension) {
  CheckRights(extension);
}

void ExtensionSystemImpl::OnAddNewOrUpdatedExtension(
    const Extension* extension) {}

void ExtensionSystemImpl::PostActivateExtension(
    scoped_refptr<const Extension> extension) {}

void ExtensionSystemImpl::PostDeactivateExtension(
    scoped_refptr<const Extension> extension) {}

void ExtensionSystemImpl::PreUninstallExtension(
    scoped_refptr<const Extension> extension) {}

void ExtensionSystemImpl::PostUninstallExtension(
    scoped_refptr<const Extension> extension,
    base::OnceClosure done) {
  DeleteRules(context_, extension->id());
  // A folder of the user's stays; what was unpacked here goes.
  const bool unpacked = Manifest::IsUnpackedLocation(extension->location());
  const base::FilePath ours =
      context_->GetPath().AppendASCII(kUnpackedDirectory);
  if (!unpacked || extension->path().DirName() == ours) {
    extensions::GetExtensionFileTaskRunner()->PostTask(
        FROM_HERE,
        base::BindOnce(
            [](const std::string& id, const base::FilePath& directory,
               const base::FilePath& gone, const base::FilePath& profile) {
              extensions::ExtensionsBrowserClient::Get()
                  ->GetAssetsManager()
                  ->UninstallExtension(id, std::string(), directory, gone,
                                       profile);
            },
            extension->id(),
            unpacked ? ours
                     : context_->GetPath().AppendASCII(kInstalledDirectory),
            unpacked ? extension->path() : extension->path().DirName(),
            context_->GetPath()));
  }
  base::RepeatingClosure both = base::BarrierClosure(
      2, done ? std::move(done) : base::DoNothing());
  context_->GetDefaultStoragePartition()->ClearDataForOrigin(
      ~content::StoragePartition::REMOVE_DATA_MASK_SHADER_CACHE,
      extension->url(), both);
  if (extensions::StorageFrontend* storage =
          extensions::StorageFrontend::Get(context_)) {
    storage->DeleteStorageSoon(extension->id(), both);
  } else {
    both.Run();
  }
}

void ExtensionSystemImpl::LoadExtensionForReload(
    const std::string& extension_id,
    const base::FilePath& path) {
  LoadExtensionForReloadWithQuietFailure(extension_id, path);
}

void ExtensionSystemImpl::LoadExtensionForReloadWithQuietFailure(
    const std::string& extension_id,
    const base::FilePath& path) {
  ExtensionPrefs* const prefs = ExtensionPrefs::Get(context_);
  std::optional<extensions::ExtensionInfo> info =
      prefs->GetInstalledExtensionInfo(extension_id);
  if (info && !Manifest::IsUnpackedLocation(info->extension_location)) {
    std::vector<Installed> one;
    one.push_back({extension_id, info->extension_path, info->extension_location,
                   prefs->GetCreationFlags(extension_id)});
    extensions::GetExtensionFileTaskRunner()->PostTaskAndReplyWithResult(
        FROM_HERE, base::BindOnce(&LoadAll, base::FilePath(), std::move(one)),
        base::BindOnce(
            [](base::WeakPtr<ExtensionSystemImpl> self,
               std::vector<scoped_refptr<Extension>> loaded) {
              if (self && !loaded.empty()) {
                ExtensionRegistrar::Get(self->context_)
                    ->AddExtension(std::move(loaded.front()));
              }
            },
            weak_.GetWeakPtr()));
    return;
  }
  scoped_refptr<extensions::UnpackedInstaller> installer =
      extensions::UnpackedInstaller::Create(context_);
  installer->set_be_noisy_on_failure(false);
  installer->set_completion_callback(base::BindOnce(
      [](base::WeakPtr<ExtensionSystemImpl> self, const Extension* extension,
         const base::FilePath& path, const std::u16string& error) {
        if (self && !error.empty()) {
          LOG(ERROR) << "vi: an extension could not be loaded again: "
                     << error;
          ExtensionRegistrar::Get(self->context_)
              ->OnUnpackedExtensionReloadFailed(path);
        }
      },
      weak_.GetWeakPtr()));
  installer->Load(path);
}

void ExtensionSystemImpl::ShowExtensionDisabledError(const Extension* extension,
                                                     bool is_remote_install) {
  TellChanged();
}

bool ExtensionSystemImpl::CanEnableExtension(const Extension* extension) {
  return true;
}

bool ExtensionSystemImpl::CanDisableExtension(const Extension* extension) {
  return true;
}

void ExtensionSystemImpl::GrantActivePermissions(const Extension* extension) {
  extensions::PermissionsUpdater(context_).GrantActivePermissions(extension);
}

void ExtensionSystemImpl::UpdateExternalExtensionAlert() {}

// (A newer version is taken at once: a tab open with the older one's page is
// rare here, and nothing would tell the user to start the browser again.)
void ExtensionSystemImpl::OnExtensionInstalled(
    const Extension* extension,
    const syncer::StringOrdinal& page_ordinal,
    int install_flags,
    base::DictValue ruleset_install_prefs) {
  ExtensionPrefs* const prefs = ExtensionPrefs::Get(context_);
  if (!ExtensionRegistry::Get(context_)->GetInstalledExtension(
          extension->id())) {
    const extensions::DisableReasonSet reasons =
        prefs->GetDisableReasons(extension->id());
    for (extensions::disable_reason::DisableReason reason : reasons) {
      prefs->RemoveDisableReason(extension->id(), reason);
    }
  }
  ExtensionRegistrar::Get(context_)->AddNewOrUpdatedExtension(
      extension, install_flags, page_ordinal, std::string(),
      std::move(ruleset_install_prefs));
}

void ExtensionSystemImpl::OnExtensionLoaded(content::BrowserContext* context,
                                            const Extension* extension) {
  ForgetPagesBehind();
  Menus::Get().Load(context_, *extension);
  if (extension->permissions_data()->HasAPIPermission("cookies")) {
    WatchCookies(context_);
  }
  SaveSoon();
  TellChanged();
}

void ExtensionSystemImpl::OnExtensionUnloaded(
    content::BrowserContext* context,
    const Extension* extension,
    extensions::UnloadedExtensionReason reason) {
  ForgetPagesBehind();
  Menus::Get().Forget(extension->id());
  SaveSoon();
  TellChanged();
}

void ExtensionSystemImpl::OnExtensionInstalled(content::BrowserContext* context,
                                               const Extension* extension,
                                               bool is_update) {
  SaveSoon();
  TellChanged();
}

void ExtensionSystemImpl::OnExtensionUninstalled(
    content::BrowserContext* context,
    const Extension* extension,
    extensions::UninstallReason reason) {
  SaveSoon();
  TellChanged();
}

extensions::ExtensionService* ExtensionSystemImpl::extension_service() {
  return nullptr;
}

extensions::ManagementPolicy* ExtensionSystemImpl::management_policy() {
  return policy_.get();
}

extensions::ServiceWorkerManager*
ExtensionSystemImpl::service_worker_manager() {
  return workers_.get();
}

extensions::UserScriptManager* ExtensionSystemImpl::user_script_manager() {
  return scripts_.get();
}

extensions::StateStore* ExtensionSystemImpl::state_store() {
  return state_store_.get();
}

extensions::StateStore* ExtensionSystemImpl::rules_store() {
  return rules_store_.get();
}

extensions::StateStore* ExtensionSystemImpl::dynamic_user_scripts_store() {
  return scripts_store_.get();
}

scoped_refptr<value_store::ValueStoreFactory>
ExtensionSystemImpl::store_factory() {
  return store_factory_;
}

extensions::QuotaService* ExtensionSystemImpl::quota_service() {
  return quota_.get();
}

extensions::AppSorting* ExtensionSystemImpl::app_sorting() {
  return sorting_.get();
}

const base::OneShotEvent& ExtensionSystemImpl::ready() const {
  return ready_;
}

bool ExtensionSystemImpl::is_ready() const {
  return ready_.is_signaled();
}

// (None: the signature is checked when it is installed, and who can change its
// files afterwards can change the browser.)
extensions::ContentVerifier* ExtensionSystemImpl::content_verifier() {
  return nullptr;
}

void ExtensionSystemImpl::InstallUpdate(const std::string& extension_id,
                                        const std::string& public_key,
                                        const base::FilePath& unpacked_dir,
                                        bool install_immediately,
                                        InstallUpdateCallback done) {
  scoped_refptr<extensions::CrxInstaller> installer =
      extensions::CrxInstaller::CreateSilent(context_);
  installer->set_delete_source(true);
  installer->AddInstallerCallback(std::move(done));
  installer->set_install_immediately(install_immediately);
  installer->UpdateExtensionFromUnpackedCrx(extension_id, public_key,
                                            unpacked_dir);
}

void ExtensionSystemImpl::PerformActionBasedOnOmahaAttributes(
    const std::string& extension_id,
    const base::DictValue& attributes) {}

// static
ExtensionSystemImplFactory* ExtensionSystemImplFactory::GetInstance() {
  static base::NoDestructor<ExtensionSystemImplFactory> factory;
  return factory.get();
}

ExtensionSystemImplFactory::ExtensionSystemImplFactory()
    : extensions::ExtensionSystemProvider(
          "VenetiumExtensionSystem",
          BrowserContextDependencyManager::GetInstance()) {
  DependsOn(extensions::ExtensionPrefsFactory::GetInstance());
  DependsOn(extensions::ExtensionRegistryFactory::GetInstance());
}

ExtensionSystemImplFactory::~ExtensionSystemImplFactory() = default;

extensions::ExtensionSystem* ExtensionSystemImplFactory::GetForBrowserContext(
    content::BrowserContext* context) {
  return static_cast<ExtensionSystemImpl*>(
      GetServiceForBrowserContext(context, true));
}

std::unique_ptr<KeyedService>
ExtensionSystemImplFactory::BuildServiceInstanceForBrowserContext(
    content::BrowserContext* context) const {
  return std::make_unique<ExtensionSystemImpl>(context);
}

content::BrowserContext* ExtensionSystemImplFactory::GetBrowserContextToUse(
    content::BrowserContext* context) const {
  return extensions::ExtensionsBrowserClient::Get()
      ->GetContextRedirectedToOriginal(context);
}

}  // namespace venetium
