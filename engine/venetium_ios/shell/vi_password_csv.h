// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Files of passwords, as browsers write them for each other: CSV (RFC 4180)
// whose first line names the columns.

#ifndef VENETIUM_IOS_SHELL_VI_PASSWORD_CSV_H_
#define VENETIUM_IOS_SHELL_VI_PASSWORD_CSV_H_

#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "url/gurl.h"

namespace venetium {

struct CsvLogin {
  // Scheme, server and port.
  GURL site;
  std::u16string username;
  std::u16string password;
};

// Nothing if it has no column for addresses or none for passwords. Lines without
// an address of the web or without a password are left out.
std::optional<std::vector<CsvLogin>> ReadPasswordsCsv(std::string_view text);

// As Chrome's: name,url,username,password,note.
std::string WritePasswordsCsv(const std::vector<CsvLogin>& logins);

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_PASSWORD_CSV_H_
