// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// //extensions' system over Venetium's one browser context: what is installed,
// loaded at the start; what happens as an extension comes, goes, or wants more.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_SYSTEM_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_SYSTEM_H_

#include <memory>
#include <string>
#include <vector>

#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/one_shot_event.h"
#include "base/scoped_observation.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_registry_observer.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/extension_system_provider.h"

namespace venetium {

// The directories of the extensions, in the profile's.
inline constexpr char kInstalledDirectory[] = "Extensions";
inline constexpr char kUnpackedDirectory[] = "Unpacked Extensions";

class ExtensionSystemImpl : public extensions::ExtensionSystem,
                            public extensions::ExtensionRegistrar::Delegate,
                            public extensions::ExtensionRegistryObserver {
 public:
  explicit ExtensionSystemImpl(content::BrowserContext* context);
  ~ExtensionSystemImpl() override;

  static ExtensionSystemImpl* Get(content::BrowserContext* context);

  // Loads what is installed. (Files are read elsewhere: ready() is later.)
  void Start();

  // KeyedService:
  void Shutdown() override;

  // extensions::ExtensionSystem:
  void InitForRegularProfile(bool extensions_enabled) override;
  extensions::ExtensionService* extension_service() override;
  extensions::ManagementPolicy* management_policy() override;
  extensions::ServiceWorkerManager* service_worker_manager() override;
  extensions::UserScriptManager* user_script_manager() override;
  extensions::StateStore* state_store() override;
  extensions::StateStore* rules_store() override;
  extensions::StateStore* dynamic_user_scripts_store() override;
  scoped_refptr<value_store::ValueStoreFactory> store_factory() override;
  extensions::QuotaService* quota_service() override;
  extensions::AppSorting* app_sorting() override;
  const base::OneShotEvent& ready() const override;
  bool is_ready() const override;
  extensions::ContentVerifier* content_verifier() override;
  void InstallUpdate(const std::string& extension_id,
                     const std::string& public_key,
                     const base::FilePath& unpacked_dir,
                     bool install_immediately,
                     InstallUpdateCallback done) override;
  void PerformActionBasedOnOmahaAttributes(
      const std::string& extension_id,
      const base::DictValue& attributes) override;

 private:
  using Extension = extensions::Extension;

  void Loaded(std::vector<scoped_refptr<Extension>> loaded);
  // Writes the preferences in a moment, and not in the 10 s that they wait for by
  // themselves: iOS closes an app without a word, and one removed or turned off
  // would be there again.
  void SaveSoon();
  // Whether |extension| wants more than the user agreed to: it is off then.
  void CheckRights(const Extension* extension);

  // extensions::ExtensionRegistrar::Delegate:
  void PreAddExtension(const Extension* extension,
                       const Extension* old_extension) override;
  void OnAddNewOrUpdatedExtension(const Extension* extension) override;
  void PostActivateExtension(
      scoped_refptr<const Extension> extension) override;
  void PostDeactivateExtension(
      scoped_refptr<const Extension> extension) override;
  void PreUninstallExtension(scoped_refptr<const Extension> extension) override;
  void PostUninstallExtension(scoped_refptr<const Extension> extension,
                              base::OnceClosure done) override;
  void LoadExtensionForReload(const std::string& extension_id,
                              const base::FilePath& path) override;
  void LoadExtensionForReloadWithQuietFailure(
      const std::string& extension_id,
      const base::FilePath& path) override;
  void ShowExtensionDisabledError(const Extension* extension,
                                  bool is_remote_install) override;
  bool CanEnableExtension(const Extension* extension) override;
  bool CanDisableExtension(const Extension* extension) override;
  void GrantActivePermissions(const Extension* extension) override;
  void UpdateExternalExtensionAlert() override;
  void OnExtensionInstalled(const Extension* extension,
                            const syncer::StringOrdinal& page_ordinal,
                            int install_flags,
                            base::DictValue ruleset_install_prefs) override;

  // extensions::ExtensionRegistryObserver:
  void OnExtensionLoaded(content::BrowserContext* context,
                         const Extension* extension) override;
  void OnExtensionUnloaded(
      content::BrowserContext* context,
      const Extension* extension,
      extensions::UnloadedExtensionReason reason) override;
  void OnExtensionInstalled(content::BrowserContext* context,
                            const Extension* extension,
                            bool is_update) override;
  void OnExtensionUninstalled(content::BrowserContext* context,
                              const Extension* extension,
                              extensions::UninstallReason reason) override;

  const raw_ptr<content::BrowserContext> context_;
  bool started_ = false;
  bool saving_ = false;
  scoped_refptr<value_store::ValueStoreFactory> store_factory_;
  std::unique_ptr<extensions::StateStore> state_store_;
  std::unique_ptr<extensions::StateStore> rules_store_;
  std::unique_ptr<extensions::StateStore> scripts_store_;
  std::unique_ptr<extensions::ManagementPolicy> policy_;
  std::unique_ptr<extensions::ServiceWorkerManager> workers_;
  std::unique_ptr<extensions::UserScriptManager> scripts_;
  std::unique_ptr<extensions::QuotaService> quota_;
  std::unique_ptr<extensions::AppSorting> sorting_;
  base::OneShotEvent ready_;
  base::ScopedObservation<extensions::ExtensionRegistry,
                          extensions::ExtensionRegistryObserver>
      registry_observation_{this};
  base::WeakPtrFactory<ExtensionSystemImpl> weak_{this};
};

class ExtensionSystemImplFactory : public extensions::ExtensionSystemProvider {
 public:
  static ExtensionSystemImplFactory* GetInstance();

  // extensions::ExtensionSystemProvider:
  extensions::ExtensionSystem* GetForBrowserContext(
      content::BrowserContext* context) override;

 private:
  friend base::NoDestructor<ExtensionSystemImplFactory>;

  ExtensionSystemImplFactory();
  ~ExtensionSystemImplFactory() override;

  // BrowserContextKeyedServiceFactory:
  std::unique_ptr<KeyedService> BuildServiceInstanceForBrowserContext(
      content::BrowserContext* context) const override;
  content::BrowserContext* GetBrowserContextToUse(
      content::BrowserContext* context) const override;
};

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_SYSTEM_H_
