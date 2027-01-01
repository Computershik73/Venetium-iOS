// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.permissions, notifications, commands, search and extension.

#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/strings/strcat.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/uuid.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extension_util.h"
#include "extensions/browser/permissions/permissions_updater.h"
#include "extensions/common/extension.h"
#include "extensions/common/extensions_client.h"
#include "extensions/common/manifest_handlers/permissions_parser.h"
#include "extensions/common/permissions/api_permission.h"
#include "extensions/common/permissions/api_permission_set.h"
#include "extensions/common/permissions/manifest_permission_set.h"
#include "extensions/common/permissions/permission_message_provider.h"
#include "extensions/common/permissions/permission_set.h"
#include "extensions/common/permissions/permissions_data.h"
#include "extensions/common/permissions/permissions_info.h"
#include "extensions/common/url_pattern_set.h"
#include "net/base/url_util.h"
#include "venetium_ios/extensions/api/vi_api.h"
#include "venetium_ios/extensions/api/vi_notices.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace venetium {

namespace {

using Action = ExtensionFunction::ResponseAction;
using extensions::PermissionSet;

// --- permissions -----------------------------------------------------------

base::DictValue PermissionsValue(const PermissionSet& set) {
  base::ListValue names;
  for (const extensions::APIPermission* permission : set.apis()) {
    names.Append(permission->name());
  }
  base::ListValue origins;
  for (const URLPattern& pattern : set.effective_hosts()) {
    origins.Append(pattern.GetAsString());
  }
  base::DictValue value;
  value.Set("permissions", std::move(names));
  value.Set("origins", std::move(origins));
  return value;
}

// What the call names; null and |error| if there is no such permission.
std::unique_ptr<PermissionSet> Read(Call& call, std::string* error) {
  extensions::APIPermissionSet apis;
  if (const base::ListValue* names = call.Dict(0).FindList("permissions")) {
    for (const base::Value& one : *names) {
      const extensions::APIPermissionInfo* const info =
          one.is_string() ? extensions::PermissionsInfo::GetInstance()
                                ->GetByName(one.GetString())
                          : nullptr;
      if (!info) {
        *error = base::StrCat({"'", one.is_string() ? one.GetString() : "",
                               "' is not a recognized permission."});
        return nullptr;
      }
      apis.insert(info->id());
    }
  }
  extensions::URLPatternSet hosts;
  if (const base::ListValue* origins = call.Dict(0).FindList("origins")) {
    for (const base::Value& one : *origins) {
      URLPattern pattern(extensions::Extension::kValidHostPermissionSchemes &
                         ~URLPattern::SCHEME_CHROMEUI &
                         ~URLPattern::SCHEME_FILE);
      if (!one.is_string() || pattern.Parse(one.GetString()) !=
                                  URLPattern::ParseResult::kSuccess) {
        *error = base::StrCat({"Invalid value for origin pattern ",
                               one.is_string() ? one.GetString() : ""});
        return nullptr;
      }
      hosts.AddPattern(pattern);
    }
  }
  return std::make_unique<PermissionSet>(
      std::move(apis), extensions::ManifestPermissionSet(), std::move(hosts),
      extensions::URLPatternSet());
}

Action GetAll(Call& call) {
  return call.Give(PermissionsValue(
      call.extension()->permissions_data()->active_permissions()));
}

Action Contains(Call& call) {
  std::string error;
  std::unique_ptr<PermissionSet> wanted = Read(call, &error);
  if (!wanted) {
    return call.Fail(error);
  }
  const PermissionSet& has =
      call.extension()->permissions_data()->active_permissions();
  bool all = true;
  for (const extensions::APIPermission* permission : wanted->apis()) {
    all = all && has.HasAPIPermission(permission->id());
  }
  for (const URLPattern& pattern : wanted->explicit_hosts()) {
    all = all && has.effective_hosts().ContainsPattern(pattern);
  }
  return call.Give(all);
}

void Grant(scoped_refptr<Call> call,
           std::unique_ptr<PermissionSet> wanted,
           bool agreed) {
  if (!agreed || !call->browser_context()) {
    call->Respond(call->WithArguments(false));
    return;
  }
  extensions::PermissionsUpdater(call->browser_context())
      .GrantOptionalPermissions(
          *call->extension(), *wanted,
          base::BindOnce(
              [](scoped_refptr<Call> call) {
                call->Respond(call->WithArguments(true));
              },
              call));
}

Action Request(Call& call) {
  if (!call.user_gesture()) {
    return call.Fail(
        "This function must be called during a user gesture");
  }
  std::string error;
  std::unique_ptr<PermissionSet> wanted = Read(call, &error);
  if (!wanted) {
    return call.Fail(error);
  }
  const extensions::Extension& extension = *call.extension();
  const PermissionSet& optional =
      extensions::PermissionsParser::GetOptionalPermissions(&extension);
  const PermissionSet& required =
      extensions::PermissionsParser::GetRequiredPermissions(&extension);
  for (const extensions::APIPermission* permission : wanted->apis()) {
    if (!optional.HasAPIPermission(permission->id()) &&
        !required.HasAPIPermission(permission->id())) {
      return call.Fail(
          "Only permissions specified in the manifest may be requested.");
    }
  }
  for (const URLPattern& pattern : wanted->explicit_hosts()) {
    if (!optional.explicit_hosts().ContainsPattern(pattern) &&
        !required.effective_hosts().ContainsPattern(pattern)) {
      return call.Fail(
          "Only permissions specified in the manifest may be requested.");
    }
  }
  const PermissionSet& has = extension.permissions_data()->active_permissions();
  wanted = PermissionSet::CreateDifference(*wanted, has);
  if (wanted->IsEmpty()) {
    return call.Give(true);
  }
  // (What was granted once, or tells of nothing, needs no question.)
  const extensions::PermissionMessageProvider* const provider =
      extensions::PermissionMessageProvider::Get();
  const std::unique_ptr<const PermissionSet> granted =
      extensions::ExtensionPrefs::Get(call.browser_context())
          ->GetRuntimeGrantedPermissions(extension.id());
  const std::unique_ptr<const PermissionSet> known =
      granted ? PermissionSet::CreateUnion(*granted, has) : has.Clone();
  const extensions::PermissionMessages messages =
      provider->GetPermissionMessages(
          provider->GetAllPermissionIDs(*wanted, extension.GetType()));
  if (!Interface() || messages.empty() ||
      !provider->IsPrivilegeIncrease(*known, *wanted, extension.GetType())) {
    Grant(base::WrapRefCounted(&call), std::move(wanted), true);
    return call.did_respond() ? call.AlreadyResponded() : call.RespondLater();
  }
  ExtensionQuestion question;
  question.id = extension.id();
  question.name = extension.name();
  question.version = extension.VersionString();
  question.more_rights = true;
  for (const extensions::PermissionMessage& message : messages) {
    question.permissions.push_back(base::UTF16ToUTF8(message.message()));
  }
  Interface()->AskAboutExtension(
      question, base::BindOnce(&Grant, base::WrapRefCounted(&call),
                               std::move(wanted)));
  return call.did_respond() ? call.AlreadyResponded() : call.RespondLater();
}

Action Remove(Call& call) {
  std::string error;
  std::unique_ptr<PermissionSet> named = Read(call, &error);
  if (!named) {
    return call.Fail(error);
  }
  const PermissionSet& required =
      extensions::PermissionsParser::GetRequiredPermissions(call.extension());
  for (const extensions::APIPermission* permission : named->apis()) {
    if (required.HasAPIPermission(permission->id())) {
      return call.Fail("You cannot remove required permissions.");
    }
  }
  std::unique_ptr<PermissionSet> gone = PermissionSet::CreateIntersection(
      *named, call.extension()->permissions_data()->active_permissions(),
      extensions::URLPatternSet::IntersectionBehavior::kDetailed);
  if (gone->IsEmpty()) {
    return call.Give(false);
  }
  extensions::PermissionsUpdater(call.browser_context())
      .RevokeOptionalPermissions(
          *call.extension(), *gone,
          extensions::PermissionsUpdater::RemoveType::kSoft,
          base::BindOnce(
              [](scoped_refptr<Call> call) {
                call->Respond(call->WithArguments(true));
              },
              base::WrapRefCounted(&call)));
  return call.did_respond() ? call.AlreadyResponded() : call.RespondLater();
}

// --- notifications ---------------------------------------------------------

// An extension's, by their ids.
std::map<std::string, std::map<std::string, base::DictValue>>& Notices() {
  static base::NoDestructor<
      std::map<std::string, std::map<std::string, base::DictValue>>>
      notices;
  return *notices;
}

void Show(Call& call, const std::string& id) {
  const base::DictValue& options = Notices()[call.extension_id()][id];
  const std::string* const title = options.FindString("title");
  const std::string* const text = options.FindString("message");
  if (Interface()) {
    Interface()->ShowExtensionNotice(call.extension_id(), id,
                                     title ? *title : call.extension()->name(),
                                     text ? *text : std::string());
  }
}

Action NoticeCreate(Call& call) {
  // (The id may be left out.)
  const bool named = !call.args().empty() && call.args()[0].is_string();
  std::string id = named ? call.String(0) : std::string();
  const base::DictValue& options =
      call.args().size() > 1 ? call.Dict(1) : call.Dict(0);
  if (id.empty()) {
    id = base::Uuid::GenerateRandomV4().AsLowercaseString();
  }
  if (!options.FindString("title") || !options.FindString("message")) {
    return call.Fail(
        "Some of the required properties are missing: type, iconUrl, title and "
        "message.");
  }
  Notices()[call.extension_id()][id] = options.Clone();
  Show(call, id);
  return call.Give(id);
}

Action NoticeUpdate(Call& call) {
  auto& notices = Notices()[call.extension_id()];
  auto notice = notices.find(call.String(0));
  if (notice == notices.end()) {
    return call.Give(false);
  }
  notice->second.Merge(call.Dict(1).Clone());
  Show(call, notice->first);
  return call.Give(true);
}

Action NoticeClear(Call& call) {
  const std::string id = call.String(0);
  if (!Notices()[call.extension_id()].erase(id)) {
    return call.Give(false);
  }
  if (Interface()) {
    Interface()->ShowExtensionNotice(call.extension_id(), id, "", "");
  }
  TellExtensions(call.browser_context(), "notifications.onClosed",
                 base::ListValue().Append(id).Append(false),
                 call.extension_id());
  return call.Give(true);
}

Action NoticeGetAll(Call& call) {
  base::DictValue all;
  for (const auto& [id, options] : Notices()[call.extension_id()]) {
    all.SetByDottedPath(id, true);
  }
  return call.Give(std::move(all));
}

Action NoticeLevel(Call& call) {
  return call.Give("granted");
}

// --- the rest --------------------------------------------------------------

// (There are no keys to fire them with.)
Action CommandsGetAll(Call& call) {
  return call.Give(base::ListValue());
}

Action SearchQuery(Call& call) {
  const base::DictValue& query = call.Dict(0);
  const std::string* const text = query.FindString("text");
  if (!text || text->empty()) {
    return call.Fail("Empty text parameter.");
  }
  const GURL url = net::AppendQueryParameter(
      GURL("https://www.google.com/search"), "q", *text);
  content::WebContents* tab = nullptr;
  const std::string* const where = query.FindString("disposition");
  if (std::optional<int> id = query.FindInt("tabId")) {
    tab = TabById(*id);
    if (!tab) {
      return call.Fail("No such tab.");
    }
  } else if (Interface() && (!where || *where == "CURRENT_TAB")) {
    tab = Interface()->SelectedTab();
  }
  if (tab) {
    content::NavigationController::LoadURLParams params(url);
    params.transition_type = ui::PAGE_TRANSITION_FROM_API;
    tab->GetController().LoadURLWithParams(params);
  } else if (Interface()) {
    Interface()->OpenTab(url, true, -1);
  }
  return call.Done();
}

Action No(Call& call) {
  return call.Give(false);
}

Action Nothing(Call& call) {
  return call.Done();
}

}  // namespace

void NoticeTapped(content::BrowserContext* context,
                  const std::string& extension_id,
                  const std::string& notice_id) {
  TellExtensions(context, "notifications.onClicked",
                 base::ListValue().Append(notice_id), extension_id);
}

void NoticeClosed(content::BrowserContext* context,
                  const std::string& extension_id,
                  const std::string& notice_id) {
  if (Notices()[extension_id].erase(notice_id)) {
    TellExtensions(context, "notifications.onClosed",
                   base::ListValue().Append(notice_id).Append(true),
                   extension_id);
  }
}

void RegisterOthers(ExtensionFunctionRegistry* registry) {
  Register<GetAll>(registry, "permissions.getAll");
  Register<Contains>(registry, "permissions.contains");
  Register<Request>(registry, "permissions.request");
  Register<Remove>(registry, "permissions.remove");
  // (A site is asked for by permissions.request(): there is no place in the bar
  // for "this extension would like to work here".)
  Register<Nothing>(registry, "permissions.addHostAccessRequest");
  Register<Nothing>(registry, "permissions.removeHostAccessRequest");
  Register<NoticeCreate>(registry, "notifications.create");
  Register<NoticeUpdate>(registry, "notifications.update");
  Register<NoticeClear>(registry, "notifications.clear");
  Register<NoticeGetAll>(registry, "notifications.getAll");
  Register<NoticeLevel>(registry, "notifications.getPermissionLevel");
  Register<CommandsGetAll>(registry, "commands.getAll");
  Register<SearchQuery>(registry, "search.query");
  Register<No>(registry, "extension.isAllowedIncognitoAccess");
  Register<No>(registry, "extension.isAllowedFileSchemeAccess");
  Register<Nothing>(registry, "extension.setUpdateUrlData");
}

}  // namespace venetium
