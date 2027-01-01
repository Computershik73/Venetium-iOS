// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/extensions/vi_extension_installs.h"

#include <algorithm>
#include <optional>
#include <utility>

#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/logging.h"
#include "base/strings/escape.h"
#include "base/strings/strcat.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/thread_pool.h"
#include "base/version.h"
#include "components/crx_file/crx_verifier.h"
#include "components/crx_file/id_util.h"
#include "components/prefs/pref_service.h"
#include "components/version_info/version_info.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/storage_partition.h"
#include "extensions/browser/crx_file_info.h"
#include "extensions/browser/crx_installer.h"
#include "extensions/browser/extension_file_task_runner.h"
#include "extensions/browser/extension_install_prompt_client.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/install/crx_install_error.h"
#include "extensions/browser/unpacked_installer.h"
#include "extensions/browser/updater/safe_manifest_parser.h"
#include "extensions/browser/zipfile_installer.h"
#include "extensions/common/extension.h"
#include "extensions/common/file_util.h"
#include "extensions/common/manifest.h"
#include "extensions/common/permissions/permission_message.h"
#include "extensions/common/permissions/permissions_data.h"
#include "net/http/http_response_headers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "venetium_ios/extensions/vi_extension_system.h"
#include "venetium_ios/extensions/vi_extension_tabs.h"
#include "venetium_ios/extensions/vi_extensions_prefs.h"
#include "venetium_ios/shell/vi_strings.h"

namespace extensions {

// (Declared in //extensions, defined in //chrome's prompt.)
ExtensionInstallPromptClient::DoneCallbackPayload::DoneCallbackPayload(
    Result result)
    : DoneCallbackPayload(result, std::string()) {}

ExtensionInstallPromptClient::DoneCallbackPayload::DoneCallbackPayload(
    Result result,
    std::string justification)
    : result(result), justification(std::move(justification)) {}

}  // namespace extensions

namespace venetium {

namespace {

using extensions::Extension;
using extensions::ExtensionRegistry;
using extensions::Manifest;

constexpr char kStore[] = "https://clients2.google.com/service/update2/crx";
// No extension of the store is as large.
constexpr int64_t kMaxSize = 256 * 1024 * 1024;
// How many are asked of at once.
constexpr size_t kAtOnce = 20;

constexpr net::NetworkTrafficAnnotationTag kTraffic =
    net::DefineNetworkTrafficAnnotation("venetium_extensions", R"(
      semantics {
        sender: "Venetium's extensions"
        description: "Fetches an extension from the Chrome Web Store, or asks "
                     "for newer versions of those that are installed from it."
        trigger: "The user installs one; once a day."
        data: "The extensions' ids and versions, the browser's version."
        destination: GOOGLE_OWNED_SERVICE
      }
      policy {
        cookies_allowed: NO
        setting: "No extensions are installed by default."
        policy_exception_justification: "Not implemented."
      })");

GURL StoreAddress(const char* response, const std::string& what) {
  return GURL(base::StrCat(
      {kStore, "?response=", response,
       "&os=android&arch=arm&nacl_arch=arm&prod=chromiumcrx&prodchannel="
       "&prodversion=",
       version_info::GetVersionNumber(), "&lang=en-US&acceptformat=crx3",
       what}));
}

// Asks the user; the rest CrxInstaller tells by its callback.
class Prompt : public extensions::ExtensionInstallPromptClient {
 public:
  void OnInstallSuccess(scoped_refptr<const Extension> extension,
                        SkBitmap* icon) override {}
  void OnInstallFailure(const extensions::CrxInstallError& error) override {}
  void SetUseAppInstalledBubble(bool use_bubble) override {}
  void SetSkipPostInstallUI(bool skip_ui) override {}
  void ConfirmInstall(DoneCallback done, const Extension* extension) override {
    Ask(std::move(done), extension);
  }
  void ConfirmReEnable(DoneCallback done,
                       const Extension* extension,
                       content::BrowserContext* context) override {
    Ask(std::move(done), extension);
  }

 private:
  static void Ask(DoneCallback done, const Extension* extension) {
    // (Themes and apps are nothing to this browser. An app would be worse: its
    // rights belong to a site's own pages.)
    if (!Interface() || !extension->is_extension()) {
      std::move(done).Run(DoneCallbackPayload(Result::ABORTED));
      return;
    }
    Interface()->AskAboutExtension(
        QuestionOf(*extension, false),
        base::BindOnce(
            [](DoneCallback done, bool agreed) {
              std::move(done).Run(DoneCallbackPayload(
                  agreed ? Result::ACCEPTED : Result::USER_CANCELED));
            },
            std::move(done)));
  }
};

}  // namespace

std::vector<std::string> PermissionsInWords(const Extension& extension) {
  std::vector<std::string> words;
  for (const extensions::PermissionMessage& message :
       extension.permissions_data()->GetPermissionMessages()) {
    std::string line = base::UTF16ToUTF8(message.message());
    for (const std::u16string& more : message.submessages()) {
      line += "\n\xE2\x80\xA2 " + base::UTF16ToUTF8(more);
    }
    words.push_back(std::move(line));
  }
  return words;
}

ExtensionQuestion QuestionOf(const Extension& extension, bool more_rights) {
  ExtensionQuestion question;
  question.id = extension.id();
  question.name = extension.name();
  question.version = extension.VersionString();
  question.permissions = PermissionsInWords(extension);
  question.more_rights = more_rights;
  return question;
}

struct ExtensionInstalls::Fetch {
  std::unique_ptr<network::SimpleURLLoader> loader;
  int64_t size = 0;
};

// One looking for newer versions.
struct ExtensionInstalls::Round {
  std::vector<std::string> left;
  int waiting = 0;
  int updated = 0;
  bool asked_all = false;
  base::OnceCallback<void(int)> done;
};

ExtensionInstalls::ExtensionInstalls(content::BrowserContext* context,
                                     PrefService* prefs)
    : context_(context), prefs_(prefs) {
  // (The clock may have gone on while the browser was away: it is looked at
  // each quarter of an hour, and the first time not at the start.)
  timer_.Start(FROM_HERE, base::Minutes(15),
               base::BindRepeating(&ExtensionInstalls::DailyUpdate,
                                   base::Unretained(this)));
}

ExtensionInstalls::~ExtensionInstalls() = default;

void ExtensionInstalls::FromPath(const base::FilePath& path, Installed done) {
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock()},
      base::BindOnce(&base::DirectoryExists, path),
      base::BindOnce(
          [](base::WeakPtr<ExtensionInstalls> self, const base::FilePath& path,
             Installed done, bool is_folder) {
            if (!self) {
              return;
            }
            if (is_folder) {
              self->FromFolder(path, std::move(done));
              return;
            }
            if (!path.MatchesExtension(".zip")) {
              self->FromCrx(path, std::string(), false, false, false,
                            std::move(done));
              return;
            }
            extensions::ZipFileInstaller::Create(
                extensions::GetExtensionFileTaskRunner(),
                base::BindOnce(
                    [](base::WeakPtr<ExtensionInstalls> self, Installed done,
                       const base::FilePath& zip, const base::FilePath& folder,
                       const std::string& error) {
                      if (!self) {
                        return;
                      }
                      if (!error.empty()) {
                        std::move(done).Run(std::string(), error);
                        return;
                      }
                      self->FromFolder(folder, std::move(done));
                    },
                    self, std::move(done)))
                ->InstallZipFileToUnpackedExtensionsDir(
                    path, self->context_->GetPath().AppendASCII(
                              kUnpackedDirectory));
          },
          weak_.GetWeakPtr(), path, std::move(done)));
}

void ExtensionInstalls::FromFolder(const base::FilePath& path,
                                   Installed done) {
  // Loaded once without being installed, for the question.
  extensions::GetExtensionFileTaskRunner()->PostTaskAndReplyWithResult(
      FROM_HERE,
      base::BindOnce(
          [](const base::FilePath& path) {
            std::u16string error;
            scoped_refptr<Extension> extension =
                extensions::file_util::LoadExtension(
                    path, extensions::mojom::ManifestLocation::kUnpacked,
                    Extension::FOLLOW_SYMLINKS_ANYWHERE, &error);
            return std::make_pair(extension, error);
          },
          path),
      base::BindOnce(
          [](base::WeakPtr<ExtensionInstalls> self, const base::FilePath& path,
             Installed done,
             std::pair<scoped_refptr<Extension>, std::u16string> loaded) {
            if (!self) {
              return;
            }
            const scoped_refptr<Extension>& extension = loaded.first;
            if (!extension) {
              std::move(done).Run(std::string(),
                                  base::UTF16ToUTF8(loaded.second));
              return;
            }
            if (!extension->is_extension()) {
              std::move(done).Run(
                  std::string(),
                  Localized("Themes and apps are not supported."));
              return;
            }
            if (!Interface()) {
              std::move(done).Run(std::string(), Localized("Cancelled."));
              return;
            }
            Interface()->AskAboutExtension(
                QuestionOf(*extension, false),
                base::BindOnce(
                    [](base::WeakPtr<ExtensionInstalls> self,
                       const base::FilePath& path, Installed done,
                       bool agreed) {
                      if (!self || !agreed) {
                        std::move(done).Run(std::string(),
                                            Localized("Cancelled."));
                        return;
                      }
                      scoped_refptr<extensions::UnpackedInstaller> installer =
                          extensions::UnpackedInstaller::Create(
                              self->context_);
                      installer->set_be_noisy_on_failure(false);
                      installer->set_require_modern_manifest_version(false);
                      // (file:// is the whole of a jailbroken device.)
                      installer->set_allow_file_access(false);
                      installer->set_completion_callback(base::BindOnce(
                          [](Installed done, const Extension* extension,
                             const base::FilePath&,
                             const std::u16string& error) {
                            std::move(done).Run(
                                extension ? extension->id() : std::string(),
                                base::UTF16ToUTF8(error));
                          },
                          std::move(done)));
                      installer->Load(path);
                    },
                    self, path, std::move(done)));
          },
          weak_.GetWeakPtr(), path, std::move(done)));
}

void ExtensionInstalls::FromCrx(const base::FilePath& path,
                                const std::string& id,
                                bool of_store,
                                bool is_update,
                                bool delete_it,
                                Installed done) {
  scoped_refptr<extensions::CrxInstaller> installer =
      is_update ? extensions::CrxInstaller::CreateSilent(context_)
                : extensions::CrxInstaller::Create(
                      context_, std::make_unique<Prompt>());
  installer->set_install_source(extensions::mojom::ManifestLocation::kInternal);
  installer->set_delete_source(delete_it);
  installer->set_is_gallery_install(of_store);
  installer->set_is_update(is_update);
  installer->set_install_immediately(true);
  installer->set_allow_silent_install(false);
  if (!id.empty()) {
    installer->set_expected_id(id);
  }
  if (!of_store) {
    installer->set_off_store_install_allow_reason(
        extensions::CrxInstaller::OffStoreInstallAllowedFromSettingsPage);
  }
  if (is_update) {
    installer->set_creation_flags(
        extensions::ExtensionPrefs::Get(context_)->GetCreationFlags(id));
  }
  // (The installer is kept by what it does; the callback knows it by its
  // context's registry only.)
  installer->AddInstallerCallback(base::BindOnce(
      [](scoped_refptr<extensions::CrxInstaller> installer, Installed done,
         const std::optional<extensions::CrxInstallError>& error) {
        if (!error) {
          std::move(done).Run(
              installer->extension() ? installer->extension()->id()
                                     : std::string(),
              std::string());
          return;
        }
        const std::string text = base::UTF16ToUTF8(error->message());
        LOG(WARNING) << "vi: an extension was not installed: " << text;
        std::move(done).Run(
            std::string(),
            text.empty() ? std::string(Localized("Cancelled.")) : text);
      },
      installer, std::move(done)));
  extensions::CRXFileInfo file(
      path, of_store ? crx_file::VerifierFormat::CRX3_WITH_PUBLISHER_PROOF
                     : crx_file::VerifierFormat::CRX3);
  file.extension_id = id;
  installer->InstallCrxFile(file);
}

void ExtensionInstalls::Get(
    const GURL& url,
    base::RepeatingCallback<void(double)> progress,
    base::OnceCallback<void(base::FilePath, std::string)> done) {
  auto request = std::make_unique<network::ResourceRequest>();
  request->url = url;
  request->credentials_mode = network::mojom::CredentialsMode::kOmit;
  auto fetch = std::make_unique<Fetch>();
  Fetch* const raw = fetch.get();
  raw->loader = network::SimpleURLLoader::Create(std::move(request), kTraffic);
  raw->loader->SetRetryOptions(
      2, network::SimpleURLLoader::RETRY_ON_NETWORK_CHANGE);
  raw->loader->SetOnResponseStartedCallback(base::BindOnce(
      [](Fetch* fetch, const GURL&,
         const network::mojom::URLResponseHead& head) {
        fetch->size = head.content_length;
      },
      base::Unretained(raw)));
  raw->loader->SetOnDownloadProgressCallback(base::BindRepeating(
      [](Fetch* fetch, base::RepeatingCallback<void(double)> progress,
         uint64_t current) {
        if (fetch->size > 0 && progress) {
          progress.Run(std::min(
              1.0, static_cast<double>(current) / fetch->size));
        }
      },
      base::Unretained(raw), progress));
  fetches_.push_back(std::move(fetch));
  raw->loader->DownloadToTempFile(
      context_->GetDefaultStoragePartition()
          ->GetURLLoaderFactoryForBrowserProcess()
          .get(),
      base::BindOnce(
          [](base::WeakPtr<ExtensionInstalls> self, Fetch* fetch,
             base::OnceCallback<void(base::FilePath, std::string)> done,
             base::FilePath path) {
            if (!self) {
              return;
            }
            const network::mojom::URLResponseHead* const head =
                fetch->loader->ResponseInfo();
            const int code =
                head && head->headers ? head->headers->response_code() : 0;
            std::erase_if(self->fetches_, [&](const auto& one) {
              return one.get() == fetch;
            });
            if (!path.empty() && code == 200) {
              std::move(done).Run(path, std::string());
            } else if (code == 204 || code == 404) {
              std::move(done).Run(
                  base::FilePath(),
                  Localized("The store has no version of this extension for "
                            "this browser."));
            } else {
              std::move(done).Run(
                  base::FilePath(),
                  Localized("The Chrome Web Store could not be reached."));
            }
          },
          weak_.GetWeakPtr(), base::Unretained(raw), std::move(done)),
      kMaxSize);
}

void ExtensionInstalls::FromStore(
    const std::string& id,
    base::RepeatingCallback<void(double)> progress,
    Installed done) {
  if (!crx_file::id_util::IdIsValid(id)) {
    std::move(done).Run(std::string(),
                        Localized("This is no extension of the store."));
    return;
  }
  Get(StoreAddress("redirect",
                   base::StrCat({"&x=id%3D", id,
                                 "%26installsource%3Dondemand%26uc"})),
      progress,
      base::BindOnce(
          [](base::WeakPtr<ExtensionInstalls> self, const std::string& id,
             Installed done, base::FilePath path, std::string error) {
            if (!error.empty() || !self) {
              std::move(done).Run(std::string(), error);
              return;
            }
            self->FromCrx(path, id, true, false, true, std::move(done));
          },
          weak_.GetWeakPtr(), id, std::move(done)));
}

void ExtensionInstalls::DailyUpdate() {
  if (base::Time::Now() - prefs_->GetTime(kLastUpdatePref) < base::Days(1) &&
      prefs_->GetTime(kLastUpdatePref) <= base::Time::Now()) {
    return;
  }
  Update(base::DoNothing());
}

void ExtensionInstalls::Update(base::OnceCallback<void(int)> done) {
  if (updating_) {
    std::move(done).Run(0);
    return;
  }
  auto round = std::make_shared<Round>();
  const extensions::ExtensionSet all =
      ExtensionRegistry::Get(context_)->GenerateInstalledExtensionsSet();
  for (const scoped_refptr<const Extension>& extension : all) {
    if (extension->from_webstore() &&
        !Manifest::IsUnpackedLocation(extension->location())) {
      round->left.push_back(base::StrCat(
          {"&x=id%3D", extension->id(), "%26v%3D",
           base::EscapeQueryParamValue(extension->VersionString(), false),
           "%26uc"}));
    }
  }
  prefs_->SetTime(kLastUpdatePref, base::Time::Now());
  if (round->left.empty()) {
    std::move(done).Run(0);
    return;
  }
  updating_ = true;
  round->done = std::move(done);
  GotUpdates(round, std::nullopt);
}

// Reads |answer| to the question before, if there was one, and asks the next.
void ExtensionInstalls::GotUpdates(std::shared_ptr<Round> round,
                                   std::optional<std::string> answer) {
  if (answer) {
    extensions::ParseUpdateManifest(
        *answer,
        base::BindOnce(
            [](base::WeakPtr<ExtensionInstalls> self,
               std::shared_ptr<Round> round,
               std::unique_ptr<extensions::UpdateManifestResults> results,
               const std::optional<extensions::ManifestParseFailure>&) {
              if (self) {
                self->ParsedUpdates(round, std::move(results));
              }
            },
            weak_.GetWeakPtr(), round));
    return;
  }
  if (round->left.empty()) {
    round->asked_all = true;
    if (!round->waiting) {
      updating_ = false;
      std::move(round->done).Run(round->updated);
    }
    return;
  }
  std::string what;
  for (size_t i = 0; i < kAtOnce && !round->left.empty(); ++i) {
    what += round->left.back();
    round->left.pop_back();
  }
  auto request = std::make_unique<network::ResourceRequest>();
  request->url = StoreAddress("updatecheck", what);
  request->credentials_mode = network::mojom::CredentialsMode::kOmit;
  check_ = network::SimpleURLLoader::Create(std::move(request), kTraffic);
  check_->DownloadToString(
      context_->GetDefaultStoragePartition()
          ->GetURLLoaderFactoryForBrowserProcess()
          .get(),
      base::BindOnce(
          [](base::WeakPtr<ExtensionInstalls> self,
             std::shared_ptr<Round> round, std::optional<std::string> body) {
            if (self) {
              self->GotUpdates(round, body ? std::move(body)
                                           : std::optional<std::string>(""));
            }
          },
          weak_.GetWeakPtr(), round),
      1024 * 1024);
}

void ExtensionInstalls::ParsedUpdates(
    std::shared_ptr<Round> round,
    std::unique_ptr<extensions::UpdateManifestResults> results) {
  if (results) {
    for (const extensions::UpdateManifestResult& result :
         results->update_list) {
      const Extension* const extension =
          ExtensionRegistry::Get(context_)->GetInstalledExtension(
              result.extension_id);
      const base::Version version(result.version);
      if (!extension || result.parse_error || !version.IsValid() ||
          !result.crx_url.SchemeIsHTTPOrHTTPS() ||
          version.CompareTo(extension->version()) <= 0) {
        continue;
      }
      ++round->waiting;
      auto one_done = base::BindOnce(
          [](base::WeakPtr<ExtensionInstalls> self,
             std::shared_ptr<Round> round, const std::string& id,
             const std::string& error) {
            --round->waiting;
            if (error.empty()) {
              ++round->updated;
            }
            if (self && round->asked_all && !round->waiting) {
              self->updating_ = false;
              std::move(round->done).Run(round->updated);
            }
          },
          weak_.GetWeakPtr(), round);
      Get(result.crx_url, base::DoNothing(),
          base::BindOnce(
              [](base::WeakPtr<ExtensionInstalls> self, const std::string& id,
                 Installed done, base::FilePath path, std::string error) {
                if (!self || !error.empty()) {
                  std::move(done).Run(std::string(), "not fetched");
                  return;
                }
                self->FromCrx(path, id, true, true, true, std::move(done));
              },
              weak_.GetWeakPtr(), result.extension_id, std::move(one_done)));
    }
  }
  GotUpdates(round, std::nullopt);
}

}  // namespace venetium
