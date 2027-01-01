// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The preferences that //extensions keeps what is installed in: a file of their
// own in the profile.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_PREFS_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_PREFS_H_

#include <memory>

class PrefService;

namespace content {
class BrowserContext;
}  // namespace content

namespace venetium {

inline constexpr char kDeveloperModePref[] = "extensions.ui.developer_mode";
// When newer versions were last looked for.
inline constexpr char kLastUpdatePref[] = "extensions.venetium.last_update";

// Before the context's keyed services are made.
std::unique_ptr<PrefService> CreateExtensionsPrefs(
    content::BrowserContext* context);

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_PREFS_H_
