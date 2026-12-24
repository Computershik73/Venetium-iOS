// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// An address typed without a scheme: by https first, as Chrome asks, and by
// http if a server does not answer that. Asked by http first, nearly every
// site only sends one on to https: a connection, a request and an answer for
// nothing, and the next connection begun after them (1 to 3.5 s through a VPN
// on an iPhone 4).

#ifndef VENETIUM_IOS_SHELL_VI_TYPED_ADDRESS_H_
#define VENETIUM_IOS_SHELL_VI_TYPED_ADDRESS_H_

class GURL;

namespace content {
class NavigationThrottleRegistry;
}  // namespace content

namespace venetium {

// |http|, made of an address without a scheme, by https: or as it is, if it is
// of one's own network, or has a port.
GURL HttpsFirst(const GURL& http);

// |https| is about to be gone to, for an address without a scheme: http it is
// if that fails, or is not answered for 5 s and http is, with a page.
void SetTypedAddress(const GURL& https);

// (ShellContentBrowserClient's CreateThrottlesForNavigation.)
void AddTypedAddressThrottle(content::NavigationThrottleRegistry& registry);

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_TYPED_ADDRESS_H_
