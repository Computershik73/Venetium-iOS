// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/vi_extensions_prefs.h"

#include "base/memory/scoped_refptr.h"
#include "base/time/time.h"
#include "components/keyed_service/content/browser_context_dependency_manager.h"
#include "components/language/core/browser/pref_names.h"
#include "components/pref_registry/pref_registry_syncable.h"
#include "components/prefs/json_pref_store.h"
#include "components/prefs/pref_service.h"
#include "components/prefs/pref_service_factory.h"
#include "components/user_prefs/user_prefs.h"
#include "content/public/browser/browser_context.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/permissions_manager.h"
#include "venetium_ios/shell/vi_strings.h"

namespace venetium {

std::unique_ptr<PrefService> CreateExtensionsPrefs(
    content::BrowserContext* context) {
  auto registry = base::MakeRefCounted<user_prefs::PrefRegistrySyncable>();
  extensions::ExtensionPrefs::RegisterProfilePrefs(registry.get());
  extensions::PermissionsManager::RegisterProfilePrefs(registry.get());
  BrowserContextDependencyManager::GetInstance()
      ->RegisterProfilePrefsForServices(registry.get());
  registry->RegisterBooleanPref(kDeveloperModePref, false);
  registry->RegisterTimePref(kLastUpdatePref, base::Time());
  // (chrome.i18n.getAcceptLanguages().)
  registry->RegisterStringPref(language::prefs::kAcceptLanguages,
                               AcceptLanguages());

  PrefServiceFactory factory;
  factory.set_user_prefs(base::MakeRefCounted<JsonPrefStore>(
      context->GetPath().AppendASCII("Extensions Preferences")));
  std::unique_ptr<PrefService> prefs = factory.Create(registry);
  user_prefs::UserPrefs::Set(context, prefs.get());
  return prefs;
}

}  // namespace venetium
