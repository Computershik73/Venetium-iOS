// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.storage.sync and chrome.storage.managed: the first is kept here (there is
// no account to send it to), the second always empty (there is nobody who manages).

#ifndef VENETIUM_IOS_EXTENSIONS_API_VI_STORAGE_H_
#define VENETIUM_IOS_EXTENSIONS_API_VI_STORAGE_H_

#include <map>

#include "base/memory/raw_ptr.h"
#include "base/memory/scoped_refptr.h"
#include "extensions/browser/api/storage/settings_namespace.h"

namespace extensions {
class ValueStoreCache;
}  // namespace extensions

namespace value_store {
class ValueStoreFactory;
}  // namespace value_store

namespace venetium {

void AddStorages(
    scoped_refptr<value_store::ValueStoreFactory> factory,
    std::map<extensions::settings_namespace::Namespace,
             raw_ptr<extensions::ValueStoreCache, CtnExperimental>>* storages);

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_API_VI_STORAGE_H_
