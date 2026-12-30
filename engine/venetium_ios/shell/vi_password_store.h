// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Where passwords are kept: iOS's keychain, whose items are encrypted with the
// device's own key, and readable only while it is unlocked. Each is an internet
// password there (kSecClassInternetPassword) of the app's access group. A
// computer's backup has them only if it is encrypted itself.
//
// What they are for (sites and names, without the passwords) is read once and
// kept; a password only when it is wanted. The main thread's.

#ifndef VENETIUM_IOS_SHELL_VI_PASSWORD_STORE_H_
#define VENETIUM_IOS_SHELL_VI_PASSWORD_STORE_H_

#include <string>
#include <vector>

#include "venetium_ios/shell/vi_passwords.h"

namespace venetium {

class PasswordStore {
 public:
  static PasswordStore& Get();

  const std::vector<Login>& Logins();
  std::u16string PasswordOf(const Login& login);
  // A new one, or another password for one that is there. False: the keychain
  // does not take it.
  bool Keep(const Login& login, const std::u16string& password);
  bool Remove(const Login& login);
  void WasUsed(const Login& login);

  // Another device's file of passwords, as Chrome, Edge, Yandex Browser and
  // Firefox write it (CSV: a first line of names, "url", "username", "password"
  // among them); and one of ours, as Chrome's. -1: it is no such file; else how
  // many of it were kept.
  int ReadFile(const std::string& path);
  bool WriteFile(const std::string& path);

 private:
  friend class base::NoDestructor<PasswordStore>;
  PasswordStore();
  ~PasswordStore();

  void Load();

  bool loaded_ = false;
  std::vector<Login> logins_;
};

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_PASSWORD_STORE_H_
