// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_password_csv.h"

#include <utility>

#include "base/strings/strcat.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"

namespace venetium {

namespace {

// The lines, each its fields. (A field in quotes may have commas, line ends and,
// doubled, quotes in it.)
std::vector<std::vector<std::string>> Fields(std::string_view text,
                                             char separator) {
  std::vector<std::vector<std::string>> lines;
  std::vector<std::string> line;
  std::string field;
  bool quoted = false;
  auto end_field = [&] {
    line.push_back(std::move(field));
    field.clear();
  };
  auto end_line = [&] {
    end_field();
    if (line.size() > 1 || !line[0].empty()) {
      lines.push_back(std::move(line));
    }
    line.clear();
  };
  for (size_t i = 0; i < text.size(); ++i) {
    const char c = text[i];
    if (quoted) {
      if (c != '"') {
        field.push_back(c);
      } else if (i + 1 < text.size() && text[i + 1] == '"') {
        field.push_back('"');
        ++i;
      } else {
        quoted = false;
      }
    } else if (c == '"' && field.empty()) {
      quoted = true;
    } else if (c == separator) {
      end_field();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.size() && text[i + 1] == '\n') {
        ++i;
      }
      end_line();
    } else {
      field.push_back(c);
    }
  }
  if (!field.empty() || !line.empty()) {
    end_line();
  }
  return lines;
}

// Which column has one of |names|, or -1.
int ColumnOf(const std::vector<std::string>& header,
             const std::vector<std::string_view>& names) {
  for (std::string_view name : names) {
    for (size_t i = 0; i < header.size(); ++i) {
      if (base::EqualsCaseInsensitiveASCII(
              base::TrimWhitespaceASCII(header[i], base::TRIM_ALL), name)) {
        return static_cast<int>(i);
      }
    }
  }
  return -1;
}

std::string Quoted(const std::string& text) {
  if (text.find_first_of(",\"\r\n") == std::string::npos &&
      !text.starts_with(' ') && !text.ends_with(' ')) {
    return text;
  }
  std::string doubled;
  base::ReplaceChars(text, "\"", "\"\"", &doubled);
  return base::StrCat({"\"", doubled, "\""});
}

}  // namespace

std::optional<std::vector<CsvLogin>> ReadPasswordsCsv(std::string_view text) {
  if (text.starts_with("\xEF\xBB\xBF")) {
    text.remove_prefix(3);
  }
  // (Excel in a country that writes 1,5 puts semicolons between them.)
  const std::string_view first = text.substr(0, text.find('\n'));
  const char separator =
      first.find(',') == std::string_view::npos &&
              first.find(';') != std::string_view::npos
          ? ';'
          : ',';
  std::vector<std::vector<std::string>> lines = Fields(text, separator);
  if (lines.empty()) {
    return std::nullopt;
  }
  // (Chrome's, Edge's and Yandex's, Safari's; Firefox's; 1Password's and
  // Bitwarden's; KeePass's.)
  const int url = ColumnOf(lines[0], {"url", "website", "login_uri", "urls",
                                      "web site", "hostname"});
  const int username = ColumnOf(
      lines[0], {"username", "login", "login_username", "user name", "user",
                 "login name", "account"});
  const int password = ColumnOf(lines[0], {"password", "login_password"});
  if (url < 0 || password < 0) {
    return std::nullopt;
  }
  std::vector<CsvLogin> logins;
  for (size_t i = 1; i < lines.size(); ++i) {
    const std::vector<std::string>& line = lines[i];
    auto at = [&](int column) {
      return column >= 0 && static_cast<size_t>(column) < line.size()
                 ? line[column]
                 : std::string();
    };
    GURL site(at(url));
    if (!site.is_valid() || !site.SchemeIsHTTPOrHTTPS()) {
      // ("example.com": by https, as one would open it.)
      site = GURL(base::StrCat({"https://", at(url)}));
      if (!site.is_valid() || !site.has_host() ||
          at(url).find("://") != std::string::npos) {
        continue;
      }
    }
    if (at(password).empty() || !base::IsStringUTF8(at(password)) ||
        !base::IsStringUTF8(at(username))) {
      continue;
    }
    logins.push_back({site.GetWithEmptyPath(), base::UTF8ToUTF16(at(username)),
                      base::UTF8ToUTF16(at(password))});
  }
  return logins;
}

std::string WritePasswordsCsv(const std::vector<CsvLogin>& logins) {
  std::string text = "name,url,username,password,note\n";
  for (const CsvLogin& login : logins) {
    base::StrAppend(
        &text, {Quoted(std::string(login.site.host())), ",",
                Quoted(login.site.spec()), ",",
                Quoted(base::UTF16ToUTF8(login.username)), ",",
                Quoted(base::UTF16ToUTF8(login.password)), ",\n"});
  }
  return text;
}

}  // namespace venetium
