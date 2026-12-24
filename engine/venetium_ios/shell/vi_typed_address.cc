// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_typed_address.h"

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/logging.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/browser/shell.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/base/url_util.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "url/gurl.h"
#include "url/url_constants.h"

namespace venetium {

namespace {

// Some servers drop what comes for https, and do not refuse it. After so long
// without an answer the server is asked by http too, whether it has a page
// there. (Chrome gives https up after 3 s; but through a VPN on an iPhone 4 the
// name took up to 3.7 s and the first answer up to 3.6 s more.)
constexpr base::TimeDelta kWait = base::Seconds(5);

GURL& Typed() {
  static base::NoDestructor<GURL> typed;
  return *typed;
}

GURL WithScheme(const GURL& url, const char* scheme) {
  GURL::Replacements replacements;
  replacements.SetSchemeStr(scheme);
  return url.ReplaceComponents(replacements);
}

// Whether http may be answered where https failed so.
bool MayAnswerByHttp(int error) {
  switch (error) {
    case net::ERR_ABORTED:
    case net::ERR_NAME_NOT_RESOLVED:
    case net::ERR_NAME_RESOLUTION_FAILED:
    case net::ERR_INTERNET_DISCONNECTED:
    case net::ERR_NETWORK_CHANGED:
    case net::ERR_BLOCKED_BY_CLIENT:
      return false;
    default:
      return error != net::OK;
  }
}

class TypedAddressThrottle : public content::NavigationThrottle {
 public:
  TypedAddressThrottle(content::NavigationThrottleRegistry& registry,
                       const GURL& http)
      : content::NavigationThrottle(registry), http_(http) {}
  ~TypedAddressThrottle() override = default;

  ThrottleCheckResult WillStartRequest() override {
    timer_.Start(FROM_HERE, kWait,
                 base::BindOnce(&TypedAddressThrottle::LookForPageByHttp,
                                base::Unretained(this)));
    return PROCEED;
  }

  ThrottleCheckResult WillRedirectRequest() override {
    // (It has answered.)
    only_https_ = true;
    StopLooking();
    return PROCEED;
  }

  ThrottleCheckResult WillFailRequest() override {
    StopLooking();
    if (only_https_ ||
        !MayAnswerByHttp(navigation_handle()->GetNetErrorCode())) {
      return PROCEED;
    }
    GoByHttp(/*stop=*/false);
    return CANCEL_AND_IGNORE;
  }

  ThrottleCheckResult WillProcessResponse() override {
    StopLooking();
    return PROCEED;
  }

  const char* GetNameForLogging() override { return "TypedAddressThrottle"; }

 private:
  void LookForPageByHttp() {
    auto request = std::make_unique<network::ResourceRequest>();
    request->url = http_;
    request->credentials_mode = network::mojom::CredentialsMode::kOmit;
    request->load_flags = net::LOAD_DISABLE_CACHE;
    loader_ = network::SimpleURLLoader::Create(std::move(request),
                                               MISSING_TRAFFIC_ANNOTATION);
    // (Both callbacks may delete the loader, and go with it.)
    loader_->SetOnRedirectCallback(base::BindRepeating(
        &TypedAddressThrottle::OnRedirect, base::Unretained(this)));
    loader_->SetOnResponseStartedCallback(base::BindOnce(
        &TypedAddressThrottle::OnPageByHttp, base::Unretained(this)));
    loader_->DownloadHeadersOnly(
        navigation_handle()
            ->GetWebContents()
            ->GetBrowserContext()
            ->GetDefaultStoragePartition()
            ->GetURLLoaderFactoryForBrowserProcess()
            .get(),
        base::DoNothing());
  }

  void OnRedirect(const GURL& before,
                  const net::RedirectInfo& redirect,
                  const network::mojom::URLResponseHead& head,
                  std::vector<std::string>* removed_headers) {
    if (redirect.new_url.SchemeIs(url::kHttpsScheme)) {
      // (It only sends one on to https, which is slow then.)
      only_https_ = true;
      StopLooking();
    }
  }

  void OnPageByHttp(const GURL& url,
                    const network::mojom::URLResponseHead& head) {
    StopLooking();
    GoByHttp(/*stop=*/true);
  }

  void StopLooking() {
    timer_.Stop();
    loader_.reset();
  }

  void GoByHttp(bool stop) {
    const int error = navigation_handle()->GetNetErrorCode();
    LOG(WARNING) << "vi: " << http_.host() << ": no answer by https"
                 << (error == net::OK ? "" : " (" + net::ErrorToString(error) + ")")
                 << ", by http then";
    // (Not from within the navigation, which this ends.)
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE,
        base::BindOnce(
            [](base::WeakPtr<content::WebContents> contents, const GURL& http,
               bool stop) {
              content::Shell* shell =
                  contents ? content::Shell::FromWebContents(contents.get())
                           : nullptr;
              if (!shell) {
                return;
              }
              if (stop) {
                contents->Stop();
              }
              shell->LoadURL(http);
            },
            navigation_handle()->GetWebContents()->GetWeakPtr(), http_, stop));
  }

  const GURL http_;
  // It has answered by https, or sends one there: http is no way out.
  bool only_https_ = false;
  base::OneShotTimer timer_;
  std::unique_ptr<network::SimpleURLLoader> loader_;
};

}  // namespace

GURL HttpsFirst(const GURL& http) {
  if (!http.is_valid() || !http.SchemeIs(url::kHttpScheme) || http.has_port() ||
      http.HostIsIPAddress() || net::IsHostnameNonUnique(http.host())) {
    return http;
  }
  return WithScheme(http, url::kHttpsScheme);
}

void SetTypedAddress(const GURL& https) {
  Typed() = https;
}

void AddTypedAddressThrottle(content::NavigationThrottleRegistry& registry) {
  content::NavigationHandle& handle = registry.GetNavigationHandle();
  if (!handle.IsInPrimaryMainFrame() || handle.IsSameDocument() ||
      Typed().is_empty() || handle.GetURL() != Typed()) {
    return;
  }
  // (This one time: a reload, or a link to it, is not typed.)
  const GURL typed = std::exchange(Typed(), GURL());
  if (typed.SchemeIs(url::kHttpsScheme)) {
    registry.AddThrottle(std::make_unique<TypedAddressThrottle>(
        registry, WithScheme(typed, url::kHttpScheme)));
  }
}

}  // namespace venetium
