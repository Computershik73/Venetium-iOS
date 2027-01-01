// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// What both halves of //extensions, the browser's and the pages', ask of their
// embedder: which chrome.* there are, what a permission is called.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_CLIENT_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_CLIENT_H_

#include <string>
#include <vector>

#include "extensions/common/extensions_client.h"
#include "extensions/common/permissions/permission_message_provider.h"
#include "url/gurl.h"

namespace venetium {

// The sentences are English here and in the interface's language when asked for
// (vi_strings.h).
class PermissionSentences : public extensions::PermissionMessageProvider {
 public:
  PermissionSentences();
  ~PermissionSentences() override;

  extensions::PermissionMessages GetPermissionMessages(
      const extensions::PermissionIDSet& permissions) const override;
  bool IsPrivilegeIncrease(
      const extensions::PermissionSet& granted_permissions,
      const extensions::PermissionSet& requested_permissions,
      extensions::Manifest::Type extension_type) const override;
  extensions::PermissionIDSet GetAllPermissionIDs(
      const extensions::PermissionSet& permissions,
      extensions::Manifest::Type extension_type) const override;
};

class ExtensionsClientImpl : public extensions::ExtensionsClient {
 public:
  ExtensionsClientImpl();
  ~ExtensionsClientImpl() override;

  // Once, before anything of //extensions.
  static void Create();

  // extensions::ExtensionsClient:
  void Initialize() override;
  void InitializeWebStoreUrls(base::CommandLine* command_line) override;
  const extensions::PermissionMessageProvider& GetPermissionMessageProvider()
      const override;
  const std::string GetProductName() override;
  void FilterHostPermissions(
      const extensions::URLPatternSet& hosts,
      extensions::URLPatternSet* new_hosts,
      extensions::PermissionIDSet* permissions) const override;
  void SetScriptingAllowlist(const ScriptingAllowlist& allowlist) override;
  const ScriptingAllowlist& GetScriptingAllowlist() const override;
  extensions::URLPatternSet GetPermittedChromeSchemeHosts(
      const extensions::Extension* extension,
      const extensions::APIPermissionSet& api_permissions) const override;
  bool IsScriptableURL(const GURL& url, std::string* error) const override;
  const GURL& GetWebstoreBaseURL() const override;
  const GURL& GetNewWebstoreBaseURL() const override;
  const GURL& GetWebstoreUpdateURL() const override;
  bool IsBlocklistUpdateURL(const GURL& url) const override;

 private:
  const PermissionSentences sentences_;
  ScriptingAllowlist scripting_allowlist_;
  GURL webstore_base_url_;
  GURL new_webstore_base_url_;
  GURL webstore_update_url_;
};

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_CLIENT_H_
