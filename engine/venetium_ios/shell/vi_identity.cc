// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_identity.h"

#include <sys/utsname.h>

#include <memory>
#include <string_view>

#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/strings/strcat.h"
#include "base/version_info/version_info.h"
#include "components/client_hints/browser/in_memory_client_hints_controller_delegate.h"
#include "components/embedder_support/user_agent_utils.h"
#include "content/public/browser/network_service_instance.h"
#include "services/network/public/cpp/network_quality_tracker.h"
#include "url/gurl.h"

// (Names a class within NetworkQualityTracker without including it.)
#include "content/public/browser/network_quality_observer_factory.h"

namespace venetium {

namespace {

bool IsTablet() {
  utsname name;
  return uname(&name) == 0 &&
         std::string_view(name.machine).starts_with("iPad");
}

// Reduced user agents carry only the major version: "150.0.0.0".
std::string Agent(std::string_view system, std::string_view mobile) {
  return base::StrCat({"Mozilla/5.0 (", system,
                       ") AppleWebKit/537.36 (KHTML, like Gecko) Chrome/",
                       version_info::GetMajorVersionNumber(), ".0.0.0 ", mobile,
                       "Safari/537.36"});
}

}  // namespace

std::string UserAgent() {
  if (const auto custom = embedder_support::GetUserAgentFromCommandLine()) {
    return *custom;
  }
  return Agent("Linux; Android 10; K", IsTablet() ? "" : "Mobile ");
}

std::string DesktopUserAgent() {
  return Agent("Macintosh; Intel Mac OS X 10_15_7", "");
}

blink::UserAgentMetadata UserAgentMetadata(const std::string& user_agent) {
  auto says = [&user_agent](std::string_view word) {
    return user_agent.find(word) != std::string::npos;
  };
  blink::UserAgentMetadata metadata;
  // (Chromium and the made-up brand Chromium puts beside it.)
  metadata.brand_version_list =
      embedder_support::GetUserAgentBrandMajorVersionList();
  metadata.brand_full_version_list =
      embedder_support::GetUserAgentBrandFullVersionList();
  metadata.full_version = std::string(version_info::GetVersionNumber());
  metadata.mobile = says("Mobile");
  if (says("Android")) {
    // (Chrome for Android tells no architecture; the model is the "K" above.)
    metadata.platform = "Android";
    metadata.platform_version = "10.0.0";
  } else if (says("Macintosh")) {
    metadata.platform = "macOS";
    metadata.platform_version = "10.15.7";
    metadata.architecture = "x86";
    metadata.bitness = "64";
  } else if (says("Windows")) {
    metadata.platform = "Windows";
    metadata.platform_version = "10.0.0";
    metadata.architecture = "x86";
    metadata.bitness = "64";
  } else if (says("iPhone") || says("iPad")) {
    metadata.platform = "iOS";
  } else {
    metadata.platform = "Linux";
  }
  metadata.form_factors =
      embedder_support::GetFormFactorsClientHint(metadata, metadata.mobile);
  return metadata;
}

content::ClientHintsControllerDelegate* ClientHints() {
  static base::NoDestructor<network::NetworkQualityTracker> network(
      base::BindRepeating(&content::GetNetworkService));
  static base::NoDestructor<std::unique_ptr<
      network::NetworkQualityTracker::RTTAndThroughputEstimatesObserver>>
      pages(content::CreateNetworkQualityObserver(network.get()));
  static base::NoDestructor<client_hints::InMemoryClientHintsControllerDelegate>
      hints(network.get(),
            base::BindRepeating([](const GURL&) { return true; }),
            UserAgentMetadata(UserAgent()));
  return hints.get();
}

}  // namespace venetium
