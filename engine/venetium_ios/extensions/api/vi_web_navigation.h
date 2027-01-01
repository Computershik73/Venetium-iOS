// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.webNavigation.

#ifndef VENETIUM_IOS_EXTENSIONS_API_VI_WEB_NAVIGATION_H_
#define VENETIUM_IOS_EXTENSIONS_API_VI_WEB_NAVIGATION_H_

namespace content {
class WebContents;
}  // namespace content

namespace venetium {

// Tells extensions of what is navigated in |tab|.
void WatchNavigations(content::WebContents* tab);

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_API_VI_WEB_NAVIGATION_H_
