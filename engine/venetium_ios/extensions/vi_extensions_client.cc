// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/vi_extensions_client.h"

#include <algorithm>
#include <memory>
#include <set>

#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "content/public/common/url_constants.h"
#include "extensions/common/alias.h"
#include "extensions/common/core_extensions_api_provider.h"
#include "extensions/common/extension.h"
#include "extensions/common/extension_urls.h"
#include "extensions/common/extensions_api_provider.h"
#include "extensions/common/manifest_constants.h"
#include "extensions/common/permissions/api_permission.h"
#include "extensions/common/permissions/permission_message_util.h"
#include "extensions/common/permissions/permission_set.h"
#include "extensions/common/permissions/permissions_info.h"
#include "extensions/common/url_pattern_set.h"
#include "venetium_ios/extensions/api/api_features.h"
#include "venetium_ios/extensions/api/generated_schemas.h"
#include "venetium_ios/extensions/api/manifest_features.h"
#include "venetium_ios/extensions/api/permission_features.h"
#include "venetium_ios/shell/vi_strings.h"

namespace venetium {

namespace {

using extensions::APIPermissionInfo;
using extensions::mojom::APIPermissionID;

// (Flags: what may not be asked for later, only in the manifest.)
constexpr APIPermissionInfo::InitInfo kPermissions[] = {
    {APIPermissionID::kContextMenus, "contextMenus"},
    {APIPermissionID::kCookie, "cookies"},
    {APIPermissionID::kNotifications, "notifications"},
    {APIPermissionID::kScripting, "scripting"},
    {APIPermissionID::kSearch, "search"},
    {APIPermissionID::kTab, "tabs"},
    {APIPermissionID::kWebNavigation, "webNavigation"},
};

constexpr extensions::Alias kAliases[] = {
    extensions::Alias("windows", "tabs")};

class ApiProvider : public extensions::ExtensionsAPIProvider {
 public:
  void AddAPIFeatures(extensions::FeatureProvider* provider) override {
    extensions::AddVenetiumAPIFeatures(provider);
  }
  void AddManifestFeatures(extensions::FeatureProvider* provider) override {
    extensions::AddVenetiumManifestFeatures(provider);
  }
  void AddPermissionFeatures(extensions::FeatureProvider* provider) override {
    extensions::AddVenetiumPermissionFeatures(provider);
  }
  void AddBehaviorFeatures(extensions::FeatureProvider* provider) override {}
  // (For a test's native handler only.)
  void AddAPIJSONSources(
      extensions::JSONFeatureProviderSource* json_source) override {}
  bool IsAPISchemaGenerated(const std::string& name) override {
    return extensions::api::VenetiumGeneratedSchemas::IsGenerated(name);
  }
  std::string_view GetAPISchema(const std::string& name) override {
    return extensions::api::VenetiumGeneratedSchemas::Get(name);
  }
  void RegisterPermissions(extensions::PermissionsInfo* info) override {
    info->RegisterPermissions(base::span(kPermissions), base::span(kAliases));
  }
  void RegisterManifestHandlers(
      extensions::ManifestHandlerRegistry* registry) override {}
};

// (Marks a text for tools/build-l10n.py; it is looked up by Localized().)
constexpr const char* Words(const char* text) {
  return text;
}

struct Sentence {
  const char* text;
  std::vector<APIPermissionID> any_of;
};

// In the order of their weight.
const std::vector<Sentence>& Sentences() {
  static const base::NoDestructor<std::vector<Sentence>> sentences({
      {Words("Read and change all your data on all websites"),
       {APIPermissionID::kFullAccess, APIPermissionID::kHostsAll,
        APIPermissionID::kDebugger}},
      {Words("Read all your data on all websites"),
       {APIPermissionID::kHostsAllReadOnly}},
      {Words("Read your browsing history"),
       {APIPermissionID::kTab, APIPermissionID::kWebNavigation,
        APIPermissionID::kDeclarativeNetRequestFeedback,
        APIPermissionID::kHistory, APIPermissionID::kProcesses}},
      {Words("Block content on any page"),
       {APIPermissionID::kDeclarativeNetRequest,
        APIPermissionID::kDeclarativeWebRequest}},
      {Words("Know where you are"), {APIPermissionID::kGeolocation}},
      {Words("Read data you copy and paste"), {APIPermissionID::kClipboardRead}},
      {Words("Change data you copy and paste"), {APIPermissionID::kClipboardWrite}},
      {Words("Show notifications"), {APIPermissionID::kNotifications}},
      {Words("Manage your extensions"), {APIPermissionID::kManagement}},
  });
  return *sentences;
}

bool Has(const extensions::PermissionIDSet& all, APIPermissionID id) {
  return all.ContainsID(id);
}

}  // namespace

PermissionSentences::PermissionSentences() = default;
PermissionSentences::~PermissionSentences() = default;

extensions::PermissionMessages PermissionSentences::GetPermissionMessages(
    const extensions::PermissionIDSet& permissions) const {
  extensions::PermissionMessages messages;
  const bool everywhere = Has(permissions, APIPermissionID::kFullAccess) ||
                          Has(permissions, APIPermissionID::kHostsAll) ||
                          Has(permissions, APIPermissionID::kDebugger);
  for (const Sentence& sentence : Sentences()) {
    extensions::PermissionIDSet of_it;
    for (APIPermissionID id : sentence.any_of) {
      of_it.InsertAll(permissions.GetAllPermissionsWithID(id));
    }
    if (of_it.empty()) {
      continue;
    }
    // (Who reads every page knows the history.)
    if (everywhere && (Has(of_it, APIPermissionID::kTab) ||
                       Has(of_it, APIPermissionID::kWebNavigation) ||
                       Has(of_it, APIPermissionID::kHostsAllReadOnly) ||
                       Has(of_it, APIPermissionID::kDeclarativeNetRequest) ||
                       Has(of_it,
                           APIPermissionID::kDeclarativeNetRequestFeedback))) {
      continue;
    }
    messages.emplace_back(base::UTF8ToUTF16(Localized(sentence.text)), of_it);
  }
  if (!everywhere) {
    std::vector<std::u16string> hosts;
    extensions::PermissionIDSet of_them;
    for (APIPermissionID id :
         {APIPermissionID::kHostReadWrite, APIPermissionID::kHostReadOnly}) {
      extensions::PermissionIDSet some =
          permissions.GetAllPermissionsWithID(id);
      for (const std::u16string& host :
           some.GetAllPermissionParameters()) {
        hosts.push_back(host);
      }
      of_them.InsertAll(some);
    }
    if (!hosts.empty()) {
      messages.emplace_back(
          base::UTF8ToUTF16(Localized("Read and change your data on:")) + u" " +
              base::JoinString(hosts, u", "),
          of_them, hosts);
    }
  }
  return messages;
}

extensions::PermissionIDSet PermissionSentences::GetAllPermissionIDs(
    const extensions::PermissionSet& permissions,
    extensions::Manifest::Type extension_type) const {
  extensions::PermissionIDSet ids;
  for (const extensions::APIPermission* permission : permissions.apis()) {
    ids.InsertAll(permission->GetPermissions());
  }
  for (const extensions::ManifestPermission* permission :
       permissions.manifest_permissions()) {
    ids.InsertAll(permission->GetPermissions());
  }
  if (permissions.ShouldWarnAllHosts()) {
    ids.insert(APIPermissionID::kHostsAll);
    return ids;
  }
  extensions::URLPatternSet hosts;
  extensions::ExtensionsClient::Get()->FilterHostPermissions(
      permissions.effective_hosts(), &hosts, &ids);
  for (const std::string& host :
       permission_message_util::GetDistinctHosts(
           hosts, /*include_rcd=*/true, /*exclude_file_scheme=*/true)) {
    ids.insert(APIPermissionID::kHostReadWrite, base::UTF8ToUTF16(host));
  }
  return ids;
}

// More is what would be told of in a sentence that was not there before, or a
// host that was not among those.
bool PermissionSentences::IsPrivilegeIncrease(
    const extensions::PermissionSet& granted_permissions,
    const extensions::PermissionSet& requested_permissions,
    extensions::Manifest::Type extension_type) const {
  const extensions::PermissionIDSet had =
      GetAllPermissionIDs(granted_permissions, extension_type);
  const extensions::PermissionIDSet wants =
      GetAllPermissionIDs(requested_permissions, extension_type);
  const bool had_everywhere = Has(had, APIPermissionID::kFullAccess) ||
                              Has(had, APIPermissionID::kHostsAll) ||
                              Has(had, APIPermissionID::kDebugger);
  if (!had_everywhere &&
      !permission_message_util::GetDistinctHosts(
           extensions::URLPatternSet::CreateDifference(
               requested_permissions.effective_hosts(),
               granted_permissions.effective_hosts()),
           true, true)
           .empty()) {
    const std::set<std::string> old_hosts =
        permission_message_util::GetDistinctHosts(
            granted_permissions.effective_hosts(), true, true);
    for (const std::string& host :
         permission_message_util::GetDistinctHosts(
             requested_permissions.effective_hosts(), true, true)) {
      if (!old_hosts.contains(host)) {
        return true;
      }
    }
  }
  std::set<std::u16string> said;
  for (const extensions::PermissionMessage& message :
       GetPermissionMessages(had)) {
    said.insert(message.message());
  }
  for (const extensions::PermissionMessage& message :
       GetPermissionMessages(wants)) {
    if (!message.submessages().empty() || said.contains(message.message())) {
      continue;
    }
    // (All of it is less than every page.)
    if (had_everywhere &&
        (message.permissions().ContainsID(APIPermissionID::kTab) ||
         message.permissions().ContainsID(APIPermissionID::kWebNavigation) ||
         message.permissions().ContainsID(
             APIPermissionID::kDeclarativeNetRequest) ||
         message.permissions().ContainsID(
             APIPermissionID::kHostsAllReadOnly))) {
      continue;
    }
    return true;
  }
  return false;
}

ExtensionsClientImpl::ExtensionsClientImpl() {
  AddAPIProvider(std::make_unique<extensions::CoreExtensionsAPIProvider>());
  AddAPIProvider(std::make_unique<ApiProvider>());
}

ExtensionsClientImpl::~ExtensionsClientImpl() = default;

// static
void ExtensionsClientImpl::Create() {
  static base::NoDestructor<ExtensionsClientImpl> client;
  extensions::ExtensionsClient::Set(client.get());
}

void ExtensionsClientImpl::Initialize() {
  InitializeWebStoreUrls(nullptr);
}

void ExtensionsClientImpl::InitializeWebStoreUrls(base::CommandLine*) {
  webstore_base_url_ = GURL(extension_urls::kChromeWebstoreBaseURL);
  new_webstore_base_url_ = GURL(extension_urls::kNewChromeWebstoreBaseURL);
  webstore_update_url_ = GURL(extension_urls::GetDefaultWebstoreUpdateUrl());
}

const extensions::PermissionMessageProvider&
ExtensionsClientImpl::GetPermissionMessageProvider() const {
  return sentences_;
}

const std::string ExtensionsClientImpl::GetProductName() {
  return "Venetium";
}

void ExtensionsClientImpl::FilterHostPermissions(
    const extensions::URLPatternSet& hosts,
    extensions::URLPatternSet* new_hosts,
    extensions::PermissionIDSet* permissions) const {
  for (const URLPattern& host : hosts) {
    if (host.scheme() != content::kChromeUIScheme) {
      new_hosts->AddPattern(host);
    }
  }
}

void ExtensionsClientImpl::SetScriptingAllowlist(
    const ScriptingAllowlist& allowlist) {
  scripting_allowlist_ = allowlist;
}

const extensions::ExtensionsClient::ScriptingAllowlist&
ExtensionsClientImpl::GetScriptingAllowlist() const {
  return scripting_allowlist_;
}

extensions::URLPatternSet ExtensionsClientImpl::GetPermittedChromeSchemeHosts(
    const extensions::Extension* extension,
    const extensions::APIPermissionSet& api_permissions) const {
  return extensions::URLPatternSet();
}

// The store's pages are no extension's to change, as in Chrome: one could have
// another installed.
bool ExtensionsClientImpl::IsScriptableURL(const GURL& url,
                                           std::string* error) const {
  if (extension_urls::IsWebstoreDomain(url)) {
    if (error) {
      *error = extensions::manifest_errors::kCannotScriptGallery;
    }
    return false;
  }
  return true;
}

const GURL& ExtensionsClientImpl::GetWebstoreBaseURL() const {
  return webstore_base_url_;
}

const GURL& ExtensionsClientImpl::GetNewWebstoreBaseURL() const {
  return new_webstore_base_url_;
}

const GURL& ExtensionsClientImpl::GetWebstoreUpdateURL() const {
  return webstore_update_url_;
}

bool ExtensionsClientImpl::IsBlocklistUpdateURL(const GURL& url) const {
  return false;
}

}  // namespace venetium
