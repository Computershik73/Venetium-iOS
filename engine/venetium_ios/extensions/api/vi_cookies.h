// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.cookies.

#ifndef VENETIUM_IOS_EXTENSIONS_API_VI_COOKIES_H_
#define VENETIUM_IOS_EXTENSIONS_API_VI_COOKIES_H_

namespace content {
class BrowserContext;
}  // namespace content

namespace venetium {

// Tells extensions of cookies that change (cookies.onChanged), from the first
// that may know of them on.
void WatchCookies(content::BrowserContext* context);

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_API_VI_COOKIES_H_
