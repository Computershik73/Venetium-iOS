// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#ifndef VENETIUM_IOS_EXTENSIONS_API_VI_MANAGEMENT_H_
#define VENETIUM_IOS_EXTENSIONS_API_VI_MANAGEMENT_H_

namespace extensions {
class ManagementAPIDelegate;
}

namespace venetium {

// For ExtensionsAPIClient::CreateManagementAPIDelegate(): the caller's.
extensions::ManagementAPIDelegate* CreateManagementDelegate();

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_API_VI_MANAGEMENT_H_
