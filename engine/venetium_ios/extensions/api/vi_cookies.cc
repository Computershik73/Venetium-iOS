// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/api/vi_cookies.h"

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/strcat.h"
#include "base/time/time.h"
#include "base/values.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_api_frame_id_map.h"
#include "extensions/common/extension.h"
#include "extensions/common/permissions/permissions_data.h"
#include "mojo/public/cpp/bindings/receiver.h"
#include "net/cookies/canonical_cookie.h"
#include "net/cookies/cookie_access_result.h"
#include "net/cookies/cookie_change_dispatcher.h"
#include "net/cookies/cookie_constants.h"
#include "net/cookies/cookie_options.h"
#include "net/cookies/cookie_partition_key.h"
#include "net/cookies/cookie_partition_key_collection.h"
#include "net/cookies/cookie_util.h"
#include "services/network/public/mojom/cookie_manager.mojom.h"
#include "third_party/blink/public/common/storage_key/storage_key.h"
#include "url/gurl.h"
#include "venetium_ios/extensions/api/vi_api.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace venetium {

namespace {

using Action = ExtensionFunction::ResponseAction;

constexpr char kStore[] = "0";

network::mojom::CookieManager* Manager(content::BrowserContext* context) {
  return context->GetDefaultStoragePartition()
      ->GetCookieManagerForBrowserProcess();
}

const char* SameSiteName(net::CookieSameSite same_site) {
  switch (same_site) {
    case net::CookieSameSite::NO_RESTRICTION:
      return "no_restriction";
    case net::CookieSameSite::LAX_MODE:
      return "lax";
    case net::CookieSameSite::STRICT_MODE:
      return "strict";
    case net::CookieSameSite::UNSPECIFIED:
      return "unspecified";
  }
  return "unspecified";
}

base::DictValue CookieValue(const net::CanonicalCookie& cookie) {
  base::DictValue value;
  value.Set("name", cookie.Name());
  value.Set("value", cookie.Value());
  value.Set("domain", cookie.Domain());
  value.Set("hostOnly", net::cookie_util::DomainIsHostOnly(cookie.Domain()));
  value.Set("path", cookie.Path());
  value.Set("secure", cookie.SecureAttribute());
  value.Set("httpOnly", cookie.IsHttpOnly());
  value.Set("sameSite", SameSiteName(cookie.SameSite()));
  value.Set("session", !cookie.IsPersistent());
  if (cookie.IsPersistent()) {
    value.Set("expirationDate",
              cookie.ExpiryDate().InSecondsFSinceUnixEpoch());
  }
  if (cookie.PartitionKey()) {
    base::DictValue key;
    base::expected<net::CookiePartitionKey::SerializedCookiePartitionKey,
                   std::string>
        text = net::CookiePartitionKey::Serialize(cookie.PartitionKey());
    if (text.has_value()) {
      key.Set("topLevelSite", text->TopLevelSite());
      value.Set("partitionKey", std::move(key));
    }
  }
  value.Set("storeId", kStore);
  return value;
}

GURL AddressOf(const net::CanonicalCookie& cookie) {
  return net::cookie_util::CookieOriginToURL(cookie.Domain(),
                                             cookie.SecureAttribute());
}

bool MayHave(const extensions::Extension* extension, const GURL& url) {
  return extension->permissions_data()->HasHostPermission(url);
}

bool ReadAddress(Call& call, GURL* url, std::string* error) {
  const std::string* const text = call.Dict(0).FindString("url");
  *url = GURL(text ? *text : std::string());
  if (!url->is_valid()) {
    *error = base::StrCat({"Invalid url: \"", text ? *text : "", "\"."});
    return false;
  }
  if (!MayHave(call.extension(), *url)) {
    *error = base::StrCat(
        {"No host permissions for cookies at url: \"", url->spec(), "\"."});
    return false;
  }
  return true;
}

// Without a partition's key only the cookies outside of all; with an empty one
// all of them.
net::CookiePartitionKeyCollection Partitions(const base::DictValue& details) {
  return details.FindDict("partitionKey")
             ? net::CookiePartitionKeyCollection::ContainsAll()
             : net::CookiePartitionKeyCollection();
}

bool IsOfPartition(const base::DictValue& details,
                   const net::CanonicalCookie& cookie) {
  const base::DictValue* const key = details.FindDict("partitionKey");
  if (!key) {
    return !cookie.PartitionKey();
  }
  const std::string* const site = key->FindString("topLevelSite");
  if (!site || site->empty()) {
    return true;
  }
  if (!cookie.PartitionKey()) {
    return false;
  }
  auto text = net::CookiePartitionKey::Serialize(cookie.PartitionKey());
  return text.has_value() && text->TopLevelSite() == *site;
}

Action Get(Call& call) {
  GURL url;
  std::string error;
  if (!ReadAddress(call, &url, &error)) {
    return call.Fail(error);
  }
  Manager(call.browser_context())
      ->GetCookieList(
          url, net::CookieOptions::MakeAllInclusive(),
          Partitions(call.Dict(0)),
          base::BindOnce(
              [](scoped_refptr<Call> call,
                 const net::CookieAccessResultList& cookies,
                 const net::CookieAccessResultList& excluded) {
                const std::string* const name =
                    call->Dict(0).FindString("name");
                for (const net::CookieWithAccessResult& one : cookies) {
                  if (name && one.cookie.Name() == *name &&
                      IsOfPartition(call->Dict(0), one.cookie)) {
                    call->Respond(
                        call->WithArguments(CookieValue(one.cookie)));
                    return;
                  }
                }
                call->Respond(call->WithArguments(base::Value()));
              },
              base::WrapRefCounted(&call)));
  return call.RespondLater();
}

bool IsWanted(Call& call, const net::CanonicalCookie& cookie) {
  const base::DictValue& wanted = call.Dict(0);
  if (!MayHave(call.extension(), AddressOf(cookie)) ||
      !IsOfPartition(wanted, cookie)) {
    return false;
  }
  if (const std::string* name = wanted.FindString("name");
      name && *name != cookie.Name()) {
    return false;
  }
  if (const std::string* path = wanted.FindString("path");
      path && *path != cookie.Path()) {
    return false;
  }
  if (std::optional<bool> secure = wanted.FindBool("secure");
      secure && *secure != cookie.SecureAttribute()) {
    return false;
  }
  if (std::optional<bool> session = wanted.FindBool("session");
      session && *session == cookie.IsPersistent()) {
    return false;
  }
  if (const std::string* domain = wanted.FindString("domain")) {
    // (It and all beneath it.)
    const std::string host =
        domain->starts_with('.') ? domain->substr(1) : *domain;
    const std::string its = cookie.DomainWithoutDot();
    if (its != host && !its.ends_with("." + host)) {
      return false;
    }
  }
  return true;
}

Action GetAll(Call& call) {
  const std::string* const text = call.Dict(0).FindString("url");
  if (text) {
    GURL url;
    std::string error;
    if (!ReadAddress(call, &url, &error)) {
      return call.Fail(error);
    }
    Manager(call.browser_context())
        ->GetCookieList(
            url, net::CookieOptions::MakeAllInclusive(),
            Partitions(call.Dict(0)),
            base::BindOnce(
                [](scoped_refptr<Call> call,
                   const net::CookieAccessResultList& cookies,
                   const net::CookieAccessResultList& excluded) {
                  base::ListValue found;
                  for (const net::CookieWithAccessResult& one : cookies) {
                    if (IsWanted(*call, one.cookie)) {
                      found.Append(CookieValue(one.cookie));
                    }
                  }
                  call->Respond(call->WithArguments(std::move(found)));
                },
                base::WrapRefCounted(&call)));
    return call.RespondLater();
  }
  Manager(call.browser_context())
      ->GetAllCookies(base::BindOnce(
          [](scoped_refptr<Call> call,
             const std::vector<net::CanonicalCookie>& cookies) {
            base::ListValue found;
            for (const net::CanonicalCookie& cookie : cookies) {
              if (IsWanted(*call, cookie)) {
                found.Append(CookieValue(cookie));
              }
            }
            call->Respond(call->WithArguments(std::move(found)));
          },
          base::WrapRefCounted(&call)));
  return call.RespondLater();
}

Action Set(Call& call) {
  GURL url;
  std::string error;
  if (!ReadAddress(call, &url, &error)) {
    return call.Fail(error);
  }
  const base::DictValue& how = call.Dict(0);
  auto text = [&](const char* key) {
    const std::string* const value = how.FindString(key);
    return value ? *value : std::string();
  };
  net::CookieSameSite same_site = net::CookieSameSite::UNSPECIFIED;
  const std::string wanted = text("sameSite");
  if (wanted == "no_restriction") {
    same_site = net::CookieSameSite::NO_RESTRICTION;
  } else if (wanted == "lax") {
    same_site = net::CookieSameSite::LAX_MODE;
  } else if (wanted == "strict") {
    same_site = net::CookieSameSite::STRICT_MODE;
  }
  base::Time expires;
  if (std::optional<double> seconds = how.FindDouble("expirationDate")) {
    expires = base::Time::FromSecondsSinceUnixEpoch(*seconds);
    if (expires.is_null()) {
      expires = base::Time::UnixEpoch();
    }
  }
  std::optional<net::CookiePartitionKey> partition;
  if (const base::DictValue* key = how.FindDict("partitionKey")) {
    const std::string* const site = key->FindString("topLevelSite");
    if (site && !site->empty()) {
      auto read = net::CookiePartitionKey::FromUntrustedInput(
          *site, key->FindBool("hasCrossSiteAncestor").value_or(false));
      if (!read.has_value()) {
        return call.Fail("Invalid value for CookiePartitionKey.topLevelSite.");
      }
      partition = std::move(read).value();
    }
  }
  net::CookieInclusionStatus status;
  std::unique_ptr<net::CanonicalCookie> cookie =
      net::CanonicalCookie::CreateSanitizedCookie(
          url, text("name"), text("value"), text("domain"), text("path"),
          base::Time(), expires, base::Time(),
          how.FindBool("secure").value_or(false),
          how.FindBool("httpOnly").value_or(false), same_site,
          net::COOKIE_PRIORITY_DEFAULT, std::move(partition), &status);
  if (!cookie || !cookie->IsCanonical()) {
    return call.Fail(base::StrCat(
        {"Failed to parse or set cookie named \"", text("name"), "\"."}));
  }
  const net::CanonicalCookie copy = *cookie;
  Manager(call.browser_context())
      ->SetCanonicalCookie(
          *cookie, url, net::CookieOptions::MakeAllInclusive(),
          base::BindOnce(
              [](scoped_refptr<Call> call, const net::CanonicalCookie& cookie,
                 net::CookieAccessResult result) {
                if (result.status.IsInclude()) {
                  call->Respond(call->WithArguments(CookieValue(cookie)));
                } else {
                  call->Respond(call->Failure(
                      base::StrCat({"Failed to parse or set cookie named \"",
                                    cookie.Name(), "\"."})));
                }
              },
              base::WrapRefCounted(&call), copy));
  return call.RespondLater();
}

Action Remove(Call& call) {
  GURL url;
  std::string error;
  if (!ReadAddress(call, &url, &error)) {
    return call.Fail(error);
  }
  Manager(call.browser_context())
      ->GetCookieList(
          url, net::CookieOptions::MakeAllInclusive(),
          Partitions(call.Dict(0)),
          base::BindOnce(
              [](scoped_refptr<Call> call, const GURL& url,
                 const net::CookieAccessResultList& cookies,
                 const net::CookieAccessResultList& excluded) {
                const std::string* const name =
                    call->Dict(0).FindString("name");
                content::BrowserContext* const context =
                    call->browser_context();
                if (!name || !context) {
                  call->Respond(call->NoArguments());
                  return;
                }
                for (const net::CookieWithAccessResult& one : cookies) {
                  if (one.cookie.Name() == *name &&
                      IsOfPartition(call->Dict(0), one.cookie)) {
                    Manager(context)->DeleteCanonicalCookie(one.cookie,
                                                            base::DoNothing());
                  }
                }
                base::DictValue gone;
                gone.Set("url", url.spec());
                gone.Set("name", *name);
                gone.Set("storeId", kStore);
                call->Respond(call->WithArguments(std::move(gone)));
              },
              base::WrapRefCounted(&call), url));
  return call.RespondLater();
}

Action GetAllStores(Call& call) {
  base::ListValue tabs;
  if (Interface()) {
    for (content::WebContents* tab : Interface()->Tabs()) {
      tabs.Append(TabId(tab));
    }
  }
  base::DictValue store;
  store.Set("id", kStore);
  store.Set("tabIds", std::move(tabs));
  return call.Give(base::ListValue().Append(std::move(store)));
}

// The partition that cookies of a frame are in: its tab's site, if it has any.
Action GetPartitionKey(Call& call) {
  const base::DictValue& details = call.Dict(0);
  content::RenderFrameHost* frame = nullptr;
  if (const std::string* document = details.FindString("documentId")) {
    frame = extensions::ExtensionApiFrameIdMap::Get()
                ->GetRenderFrameHostByDocumentId(
                    extensions::ExtensionApiFrameIdMap::DocumentIdFromString(
                        *document));
  } else if (content::WebContents* tab =
                 TabById(details.FindInt("tabId").value_or(-1))) {
    frame = extensions::ExtensionApiFrameIdMap::GetRenderFrameHostById(
        tab, details.FindInt("frameId").value_or(0));
  }
  if (!frame) {
    return call.Fail("Invalid `frameId` or `tabId`.");
  }
  if (!MayHave(call.extension(), frame->GetLastCommittedURL())) {
    return call.Fail("No host permissions for this frame.");
  }
  base::DictValue key;
  const std::optional<net::CookiePartitionKey> partition =
      frame->GetStorageKey().ToCookiePartitionKey();
  if (partition) {
    auto text = net::CookiePartitionKey::Serialize(partition);
    if (text.has_value()) {
      key.Set("topLevelSite", text->TopLevelSite());
      key.Set("hasCrossSiteAncestor", text->has_cross_site_ancestor());
    }
  }
  base::DictValue answer;
  answer.Set("partitionKey", std::move(key));
  return call.Give(std::move(answer));
}

class CookieWatcher : public network::mojom::CookieChangeListener {
 public:
  void Watch(content::BrowserContext* context) {
    if (receiver_.is_bound()) {
      return;
    }
    context_ = context;
    Manager(context)->AddGlobalChangeListener(
        receiver_.BindNewPipeAndPassRemote());
    receiver_.set_disconnect_handler(base::BindOnce(
        [](CookieWatcher* self) { self->receiver_.reset(); },
        base::Unretained(this)));
  }

  // network::mojom::CookieChangeListener:
  void OnCookieChange(const net::CookieChangeInfo& change) override {
    extensions::EventRouter* const router =
        extensions::EventRouter::Get(context_);
    if (!router || !router->HasEventListener("cookies.onChanged")) {
      return;
    }
    base::DictValue info;
    info.Set("removed", change.cause != net::CookieChangeCause::INSERTED);
    info.Set("cookie", CookieValue(change.cookie));
    const char* cause = "explicit";
    switch (change.cause) {
      case net::CookieChangeCause::OVERWRITE:
        cause = "overwrite";
        break;
      case net::CookieChangeCause::EXPIRED:
        cause = "expired";
        break;
      case net::CookieChangeCause::EVICTED:
        cause = "evicted";
        break;
      case net::CookieChangeCause::EXPIRED_OVERWRITE:
        cause = "expired_overwrite";
        break;
      default:
        break;
    }
    info.Set("cause", cause);
    auto event = std::make_unique<extensions::Event>(
        extensions::events::COOKIES_ON_CHANGED, "cookies.onChanged",
        base::ListValue().Append(std::move(info)), context_);
    // (Only for who may have this site's: the router looks.)
    event->event_url = AddressOf(change.cookie);
    router->BroadcastEvent(std::move(event));
  }

 private:
  raw_ptr<content::BrowserContext> context_ = nullptr;
  mojo::Receiver<network::mojom::CookieChangeListener> receiver_{this};
};

}  // namespace

void WatchCookies(content::BrowserContext* context) {
  static base::NoDestructor<CookieWatcher> watcher;
  watcher->Watch(context);
}

void RegisterCookies(ExtensionFunctionRegistry* registry) {
  Register<Get>(registry, "cookies.get");
  Register<GetAll>(registry, "cookies.getAll");
  Register<Set>(registry, "cookies.set");
  Register<Remove>(registry, "cookies.remove");
  Register<GetPartitionKey>(registry, "cookies.getPartitionKey");
  Register<GetAllStores>(registry, "cookies.getAllCookieStores");
}

}  // namespace venetium
