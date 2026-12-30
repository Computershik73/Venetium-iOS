// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The password manager (shell/vi_passwords.h) without iOS, for tests on a PC in
// content_shell for Linux (content_shell_vi_passwords in its args): a store in
// memory, filled from --vi-logins=SITE|NAME|PASSWORD,... and every question said
// in the log ("passwords: ...") and answered with yes. --vi-login=N: when a field
// has the focus, the N-th of what is at hand is taken, or "new" a new one made up.

#include <string>
#include <vector>

#include "base/command_line.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/utf_string_conversions.h"
#include "venetium_ios/shell/vi_passwords.h"

namespace venetium {

namespace {

class TestClient : public PasswordClient {
 public:
  TestClient() {
    for (const std::string& one : base::SplitString(
             base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
                 "vi-logins"),
             ",", base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
      const std::vector<std::string> parts = base::SplitString(
          one, "|", base::KEEP_WHITESPACE, base::SPLIT_WANT_ALL);
      if (parts.size() == 3) {
        Login login;
        login.site = GURL(parts[0]).GetWithEmptyPath();
        login.username = base::UTF8ToUTF16(parts[1]);
        login.used = base::Time::FromSecondsSinceUnixEpoch(100 + logins_.size());
        logins_.push_back(login);
        passwords_.push_back(base::UTF8ToUTF16(parts[2]));
      }
    }
  }

  bool Fills() override { return true; }
  bool Offers(const GURL& site) override { return true; }
  const std::vector<Login>& Logins() override { return logins_; }

  std::u16string PasswordOf(const Login& login) override {
    for (size_t i = 0; i < logins_.size(); ++i) {
      if (logins_[i].Is(login)) {
        return passwords_[i];
      }
    }
    return std::u16string();
  }

  bool Keep(const Login& login, const std::u16string& password) override {
    for (size_t i = 0; i < logins_.size(); ++i) {
      if (logins_[i].Is(login)) {
        passwords_[i] = password;
        return true;
      }
    }
    logins_.push_back(login);
    passwords_.push_back(password);
    return true;
  }

  void WasUsed(const Login& login) override {
    LOG(WARNING) << "passwords: used " << Words(login);
  }

  void Ask(content::WebContents* contents,
           const Login& login,
           const std::u16string& password,
           bool update) override {
    LOG(WARNING) << "passwords: " << (update ? "update " : "save ")
                 << Words(login) << " " << base::UTF16ToUTF8(password);
    Keep(login, password);
  }

  void KeptUnasked(content::WebContents* contents,
                   const Login& login) override {
    LOG(WARNING) << "passwords: kept unasked " << Words(login) << " "
                 << (PasswordOf(login).size());
  }

  void AtHand(content::WebContents* contents,
              const PasswordPage& page,
              const std::vector<Login>& logins,
              bool can_make_one) override {
    std::string all;
    for (const Login& login : logins) {
      all += " " + Words(login);
    }
    LOG(WARNING) << "passwords: at hand" << (can_make_one ? " a new one" : "")
                 << all;
    const std::string take =
        base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII("vi-login");
    size_t which = 0;
    if (take == "new" && can_make_one) {
      Passwords::Get().MakeOne(contents, page);
    } else if (base::StringToSizeT(take, &which) && which < logins.size()) {
      Passwords::Get().FillIn(page, logins[which]);
    }
  }

 private:
  static std::string Words(const Login& login) {
    return login.site.spec() + "|" + base::UTF16ToUTF8(login.username);
  }

  std::vector<Login> logins_;
  std::vector<std::u16string> passwords_;
};

}  // namespace

void StartPasswordsForTests() {
  static base::NoDestructor<TestClient> client;
  Passwords::Get().SetClient(client.get());
}

}  // namespace venetium
