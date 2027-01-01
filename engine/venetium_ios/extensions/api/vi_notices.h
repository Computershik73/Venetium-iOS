// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.notifications: what became of one that is shown.

#ifndef VENETIUM_IOS_EXTENSIONS_API_VI_NOTICES_H_
#define VENETIUM_IOS_EXTENSIONS_API_VI_NOTICES_H_

#include <string>

namespace content {
class BrowserContext;
}  // namespace content

namespace venetium {

void NoticeTapped(content::BrowserContext* context,
                  const std::string& extension_id,
                  const std::string& notice_id);
void NoticeClosed(content::BrowserContext* context,
                  const std::string& extension_id,
                  const std::string& notice_id);

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_API_VI_NOTICES_H_
