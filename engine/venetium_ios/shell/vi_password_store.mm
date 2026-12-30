// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_password_store.h"

#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <algorithm>
#include <optional>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/logging.h"
#include "base/strings/strcat.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "net/base/url_util.h"
#include "url/url_constants.h"
#include "venetium_ios/shell/vi_password_csv.h"

namespace venetium {

namespace {

// (An item's own comment: when it was used last, in seconds of Unix.)
NSString* TimeText(base::Time time) {
  return base::SysUTF8ToNSString(
      base::NumberToString(static_cast<int64_t>(time.InSecondsFSinceUnixEpoch())));
}

// What makes an item the one of |login|.
NSMutableDictionary* ItemOf(const Login& login) {
  NSMutableDictionary* item = [NSMutableDictionary dictionary];
  auto set = [item](CFTypeRef key, id value) {
    [item setObject:value forKey:(__bridge id)key];
  };
  set(kSecClass, (__bridge id)kSecClassInternetPassword);
  set(kSecAttrServer, base::SysUTF8ToNSString(login.site.host()));
  set(kSecAttrPort, [NSNumber numberWithInt:login.site.EffectiveIntPort()]);
  set(kSecAttrProtocol, login.site.SchemeIs(url::kHttpsScheme)
                            ? (__bridge id)kSecAttrProtocolHTTPS
                            : (__bridge id)kSecAttrProtocolHTTP);
  set(kSecAttrAuthenticationType,
      login.realm.empty() ? (__bridge id)kSecAttrAuthenticationTypeHTMLForm
                          : (__bridge id)kSecAttrAuthenticationTypeHTTPBasic);
  set(kSecAttrSecurityDomain, base::SysUTF8ToNSString(login.realm));
  set(kSecAttrAccount, base::SysUTF16ToNSString(login.username));
  return item;
}

std::string TextOf(NSDictionary* item, CFTypeRef key) {
  id value = [item objectForKey:(__bridge id)key];
  return [value isKindOfClass:[NSString class]]
             ? base::SysNSStringToUTF8(value)
             : std::string();
}

std::optional<Login> LoginOf(NSDictionary* item) {
  const std::string host = TextOf(item, kSecAttrServer);
  const bool https = [[item objectForKey:(__bridge id)kSecAttrProtocol]
      isEqual:(__bridge id)kSecAttrProtocolHTTPS];
  const int port =
      [[item objectForKey:(__bridge id)kSecAttrPort] intValue];
  if (host.empty()) {
    return std::nullopt;
  }
  Login login;
  login.site = GURL(base::StrCat({https ? "https://" : "http://", host, ":",
                                  base::NumberToString(port), "/"}));
  login.realm = TextOf(item, kSecAttrSecurityDomain);
  login.username = base::UTF8ToUTF16(TextOf(item, kSecAttrAccount));
  int64_t used = 0;
  base::StringToInt64(TextOf(item, kSecAttrComment), &used);
  login.used = base::Time::FromSecondsSinceUnixEpoch(used);
  if (!login.site.is_valid()) {
    return std::nullopt;
  }
  return login;
}

}  // namespace

PasswordStore::PasswordStore() = default;
PasswordStore::~PasswordStore() = default;

PasswordStore& PasswordStore::Get() {
  static base::NoDestructor<PasswordStore> store;
  return *store;
}

const std::vector<Login>& PasswordStore::Logins() {
  Load();
  return logins_;
}

void PasswordStore::Load() {
  if (loaded_) {
    return;
  }
  NSDictionary* query = @{
    (__bridge id)kSecClass : (__bridge id)kSecClassInternetPassword,
    (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitAll,
    (__bridge id)kSecReturnAttributes : @YES,
  };
  CFTypeRef found = nullptr;
  const OSStatus status =
      SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
  // (While the device is locked there is no reading them: another time.)
  loaded_ = status == errSecSuccess || status == errSecItemNotFound;
  if (!loaded_) {
    LOG(WARNING) << "vi: the keychain does not give the passwords: " << status;
    return;
  }
  logins_.clear();
  for (NSDictionary* item in (NSArray*)CFBridgingRelease(found)) {
    if (std::optional<Login> login = LoginOf(item)) {
      logins_.push_back(*std::move(login));
    }
  }
}

std::u16string PasswordStore::PasswordOf(const Login& login) {
  NSMutableDictionary* query = ItemOf(login);
  [query setObject:@YES forKey:(__bridge id)kSecReturnData];
  CFTypeRef found = nullptr;
  const OSStatus status =
      SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
  if (status != errSecSuccess) {
    LOG(WARNING) << "vi: the keychain does not give a password: " << status;
    return std::u16string();
  }
  NSData* data = CFBridgingRelease(found);
  NSString* text = [[NSString alloc] initWithData:data
                                         encoding:NSUTF8StringEncoding];
  return base::SysNSStringToUTF16(text ?: @"");
}

bool PasswordStore::Keep(const Login& login, const std::u16string& password) {
  Load();
  NSMutableDictionary* item = ItemOf(login);
  NSDictionary* values = @{
    (__bridge id)kSecValueData :
        [base::SysUTF16ToNSString(password) dataUsingEncoding:NSUTF8StringEncoding],
    (__bridge id)kSecAttrComment : TimeText(login.used),
    (__bridge id)kSecAttrLabel : [@"Venetium: "
        stringByAppendingString:base::SysUTF8ToNSString(login.site.host())],
    (__bridge id)
    kSecAttrAccessible : (__bridge id)kSecAttrAccessibleWhenUnlocked,
  };
  OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)item,
                                  (__bridge CFDictionaryRef)values);
  if (status == errSecItemNotFound) {
    [item addEntriesFromDictionary:values];
    status = SecItemAdd((__bridge CFDictionaryRef)item, nullptr);
  }
  if (status != errSecSuccess) {
    LOG(WARNING) << "vi: the keychain does not take a password: " << status;
    return false;
  }
  std::erase_if(logins_, [&](const Login& one) { return one.Is(login); });
  logins_.push_back(login);
  return true;
}

bool PasswordStore::Remove(const Login& login) {
  const OSStatus status =
      SecItemDelete((__bridge CFDictionaryRef)ItemOf(login));
  if (status != errSecSuccess && status != errSecItemNotFound) {
    LOG(WARNING) << "vi: the keychain does not let go of a password: "
                 << status;
    return false;
  }
  std::erase_if(logins_, [&](const Login& one) { return one.Is(login); });
  return true;
}

void PasswordStore::WasUsed(const Login& login) {
  const base::Time now = base::Time::Now();
  for (Login& one : logins_) {
    if (one.Is(login)) {
      // (Once an hour is enough to tell which was the last.)
      if (now - one.used < base::Hours(1)) {
        return;
      }
      one.used = now;
      SecItemUpdate(
          (__bridge CFDictionaryRef)ItemOf(login),
          (__bridge CFDictionaryRef) @{
            (__bridge id)kSecAttrComment : TimeText(now),
          });
      return;
    }
  }
}

int PasswordStore::ReadFile(const std::string& path) {
  std::string text;
  // (A hundred thousand of them are 10 MB.)
  if (!base::ReadFileToStringWithMaxSize(base::FilePath(path), &text,
                                         10 * 1024 * 1024)) {
    return -1;
  }
  std::optional<std::vector<CsvLogin>> read = ReadPasswordsCsv(text);
  if (!read) {
    return -1;
  }
  int kept = 0;
  for (const CsvLogin& one : *read) {
    Login login;
    login.site = one.site;
    login.username = one.username;
    // (Not before those that were used here.)
    login.used = base::Time::FromSecondsSinceUnixEpoch(1);
    kept += Keep(login, one.password);
  }
  return kept;
}

bool PasswordStore::WriteFile(const std::string& path) {
  Load();
  std::vector<CsvLogin> all;
  for (const Login& login : logins_) {
    if (login.realm.empty()) {
      all.push_back({login.site, login.username, PasswordOf(login)});
    }
  }
  return base::WriteFile(base::FilePath(path), WritePasswordsCsv(all));
}

}  // namespace venetium
