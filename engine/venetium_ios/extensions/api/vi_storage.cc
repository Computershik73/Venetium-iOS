// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/api/vi_storage.h"

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/callback.h"
#include "base/values.h"
#include "components/value_store/value_store.h"
#include "components/value_store/value_store_factory.h"
#include "extensions/browser/api/storage/settings_storage_quota_enforcer.h"
#include "extensions/browser/api/storage/value_store_cache.h"
#include "extensions/browser/api/storage/value_store_util.h"
#include "extensions/common/api/storage.h"
#include "extensions/common/extension.h"

namespace venetium {

namespace {

using value_store::ValueStore;
namespace util = extensions::value_store_util;

// As LocalValueStoreCache, with sync's own (smaller) quota. (All of it, and its
// end, on the sequence of the stores.)
class SyncStorage : public extensions::ValueStoreCache {
 public:
  explicit SyncStorage(scoped_refptr<value_store::ValueStoreFactory> factory)
      : factory_(std::move(factory)) {}
  ~SyncStorage() override = default;

  void RunWithValueStoreForExtension(
      StorageCallback callback,
      scoped_refptr<const extensions::Extension> extension) override {
    std::unique_ptr<ValueStore>& store = stores_[extension->id()];
    if (!store) {
      const extensions::SettingsStorageQuotaEnforcer::Limits limits = {
          static_cast<size_t>(extensions::api::storage::sync::QUOTA_BYTES),
          static_cast<size_t>(
              extensions::api::storage::sync::QUOTA_BYTES_PER_ITEM),
          static_cast<size_t>(extensions::api::storage::sync::MAX_ITEMS)};
      store = std::make_unique<extensions::SettingsStorageQuotaEnforcer>(
          limits,
          util::CreateSettingsStore(
              extensions::settings_namespace::SYNC, util::ModelType::EXTENSION,
              extension->id(), factory_));
    }
    std::move(callback).Run(store.get());
  }

  void DeleteStorageSoon(const std::string& extension_id) override {
    stores_.erase(extension_id);
    util::DeleteValueStore(extensions::settings_namespace::SYNC,
                           util::ModelType::EXTENSION, extension_id, factory_);
  }

 private:
  const scoped_refptr<value_store::ValueStoreFactory> factory_;
  std::map<std::string, std::unique_ptr<ValueStore>> stores_;
};

class NothingStore : public ValueStore {
 public:
  size_t GetBytesInUse(const std::string& key) override { return 0; }
  size_t GetBytesInUse(const std::vector<std::string>& keys) override {
    return 0;
  }
  size_t GetBytesInUse() override { return 0; }
  ReadResult GetKeys() override { return Nothing(); }
  ReadResult Get(const std::string& key) override { return Nothing(); }
  ReadResult Get(const std::vector<std::string>& keys) override {
    return Nothing();
  }
  ReadResult Get() override { return Nothing(); }
  WriteResult Set(WriteOptions options,
                  const std::string& key,
                  const base::Value& value) override {
    return No();
  }
  WriteResult Set(WriteOptions options,
                  const base::DictValue& values) override {
    return No();
  }
  WriteResult Remove(const std::string& key) override { return No(); }
  WriteResult Remove(const std::vector<std::string>& keys) override {
    return No();
  }
  WriteResult Clear() override { return No(); }

 private:
  static ReadResult Nothing() {
    return ReadResult(base::DictValue(), Status());
  }
  static WriteResult No() {
    return WriteResult(Status(READ_ONLY, "This is a read-only store."));
  }
};

class ManagedStorage : public extensions::ValueStoreCache {
 public:
  void RunWithValueStoreForExtension(
      StorageCallback callback,
      scoped_refptr<const extensions::Extension> extension) override {
    std::move(callback).Run(&store_);
  }
  void DeleteStorageSoon(const std::string& extension_id) override {}

 private:
  NothingStore store_;
};

}  // namespace

void AddStorages(
    scoped_refptr<value_store::ValueStoreFactory> factory,
    std::map<extensions::settings_namespace::Namespace,
             raw_ptr<extensions::ValueStoreCache, CtnExperimental>>* storages) {
  (*storages)[extensions::settings_namespace::SYNC] =
      new SyncStorage(std::move(factory));
  (*storages)[extensions::settings_namespace::MANAGED] = new ManagedStorage();
}

}  // namespace venetium
