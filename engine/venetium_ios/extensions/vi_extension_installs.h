// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Installing: a folder, a .zip or a .crx of the user's, and the Chrome Web Store's,
// with their newer versions.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_INSTALLS_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_INSTALLS_H_

#include <memory>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/callback.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/timer/timer.h"
#include "venetium_ios/extensions/vi_extensions.h"

namespace content {
class BrowserContext;
}  // namespace content

namespace extensions {
class Extension;
struct UpdateManifestResults;
}  // namespace extensions

namespace network {
class SimpleURLLoader;
}  // namespace network

class PrefService;

namespace venetium {

// What |extension| may do, in words.
std::vector<std::string> PermissionsInWords(
    const extensions::Extension& extension);
// The question before it is installed, or given more.
ExtensionQuestion QuestionOf(const extensions::Extension& extension,
                             bool more_rights);

class ExtensionInstalls {
 public:
  using Installed = Extensions::Installed;

  ExtensionInstalls(content::BrowserContext* context, PrefService* prefs);
  ~ExtensionInstalls();

  void FromPath(const base::FilePath& path, Installed done);
  void FromStore(const std::string& id,
                 base::RepeatingCallback<void(double)> progress,
                 Installed done);

  void Update(base::OnceCallback<void(int)> done);

 private:
  struct Fetch;
  struct Round;

  void FromFolder(const base::FilePath& path, Installed done);
  // |id| is what the file has to be of, or empty: any. The store's file has to
  // carry the store's signature too.
  void FromCrx(const base::FilePath& path,
               const std::string& id,
               bool of_store,
               bool is_update,
               bool delete_it,
               Installed done);
  void Get(const GURL& url,
           base::RepeatingCallback<void(double)> progress,
           base::OnceCallback<void(base::FilePath, std::string error)> done);

  void DailyUpdate();
  void GotUpdates(std::shared_ptr<Round> round,
                  std::optional<std::string> answer);
  void ParsedUpdates(std::shared_ptr<Round> round,
                     std::unique_ptr<extensions::UpdateManifestResults> results);

  const raw_ptr<content::BrowserContext> context_;
  const raw_ptr<PrefService> prefs_;
  base::RepeatingTimer timer_;
  std::vector<std::unique_ptr<Fetch>> fetches_;
  std::unique_ptr<network::SimpleURLLoader> check_;
  bool updating_ = false;
  base::WeakPtrFactory<ExtensionInstalls> weak_{this};
};

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSION_INSTALLS_H_
