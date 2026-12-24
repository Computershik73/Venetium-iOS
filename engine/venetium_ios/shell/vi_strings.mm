// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_strings.h"

#include <iterator>

#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/synchronization/lock.h"

namespace {

NSString* const kLanguageKey = @"VILanguage";

struct Language {
  NSString* code;  // the .lproj's
  NSString* name;
  NSString* tag;   // the pages' (Accept-Language)
};

const Language kLanguages[] = {
    {@"en", @"English", @"en-US"},
    {@"ru", @"Русский", @"ru-RU"},
    {@"uk", @"Українська", @"uk-UA"},
    {@"be", @"Беларуская", @"be-BY"},
    {@"kk", @"Қазақ тілі", @"kk-KZ"},
    {@"uz", @"Oʻzbekcha", @"uz-UZ"},
    {@"de", @"Deutsch", @"de-DE"},
    {@"fr", @"Français", @"fr-FR"},
    {@"es", @"Español", @"es-ES"},
    {@"it", @"Italiano", @"it-IT"},
    {@"pt", @"Português", @"pt-BR"},
    {@"pl", @"Polski", @"pl-PL"},
    {@"cs", @"Čeština", @"cs-CZ"},
    {@"ro", @"Română", @"ro-RO"},
    {@"hu", @"Magyar", @"hu-HU"},
    {@"bg", @"Български", @"bg-BG"},
    {@"el", @"Ελληνικά", @"el-GR"},
    {@"tr", @"Türkçe", @"tr-TR"},
    {@"nl", @"Nederlands", @"nl-NL"},
    {@"vi", @"Tiếng Việt", @"vi-VN"},
    {@"id", @"Bahasa Indonesia", @"id-ID"},
    {@"th", @"ไทย", @"th-TH"},
    {@"hi", @"हिन्दी", @"hi-IN"},
    {@"zh-Hans", @"简体中文", @"zh-CN"},
    {@"zh-Hant", @"繁體中文", @"zh-TW"},
    {@"ja", @"日本語", @"ja-JP"},
    {@"ko", @"한국어", @"ko-KR"},
    {@"ar", @"العربية", @"ar"},
    {@"fa", @"فارسی", @"fa-IR"},
    {@"he", @"עברית", @"he-IL"},
};

const Language* LanguageFor(NSString* code) {
  for (const Language& language : kLanguages) {
    if ([language.code caseInsensitiveCompare:code] == NSOrderedSame) {
      return &language;
    }
  }
  return nullptr;
}

// The system's languages, not an earlier choice of Venetium's (which is the
// app's AppleLanguages, VISetChosenLanguage): the global domain's.
NSArray* SystemLanguages() {
  NSArray* languages = [[[NSUserDefaults standardUserDefaults]
      persistentDomainForName:NSGlobalDomain] objectForKey:@"AppleLanguages"];
  if (![languages isKindOfClass:[NSArray class]] || !languages.count) {
    languages = [NSLocale preferredLanguages];
  }
  return languages ?: @[];
}

// A system language's (iOS 6's "zh-Hans", "pt-PT"; iOS 9's "ru-RU") code of
// Venetium's, if it has the language.
NSString* MatchLanguage(NSString* preferred) {
  NSString* code = [preferred stringByReplacingOccurrencesOfString:@"_"
                                                        withString:@"-"];
  if (const Language* exact = LanguageFor(code)) {
    return exact->code;
  }
  if ([code hasPrefix:@"zh"]) {
    for (NSString* traditional in @[ @"Hant", @"-TW", @"-HK", @"-MO" ]) {
      if ([code rangeOfString:traditional].location != NSNotFound) {
        return @"zh-Hant";
      }
    }
    return @"zh-Hans";
  }
  NSString* base = [[code componentsSeparatedByString:@"-"] objectAtIndex:0];
  if ([base isEqualToString:@"iw"]) {
    base = @"he";
  }
  const Language* language = LanguageFor(base);
  return language ? language->code : nil;
}

// The interface's language and its strings, found once (and again when the
// choice changes).
NSString* g_code;
NSBundle* g_bundle;

base::Lock& GetLock() {
  static base::NoDestructor<base::Lock> lock;
  return *lock;
}

NSString* ResolveLanguage() {
  NSString* chosen = VIChosenLanguage();
  if (chosen.length && LanguageFor(chosen)) {
    return LanguageFor(chosen)->code;
  }
  return VISystemLanguage();
}

NSBundle* LanguageBundle(NSString** code) {
  base::AutoLock hold(GetLock());
  if (!g_code) {
    g_code = ResolveLanguage();
    NSString* path = [[NSBundle mainBundle] pathForResource:g_code
                                                     ofType:@"lproj"];
    g_bundle = path ? [NSBundle bundleWithPath:path] : nil;
  }
  if (code) {
    *code = g_code;
  }
  return g_bundle;
}

}  // namespace

NSString* VILocalized(NSString* text) {
  NSBundle* bundle = LanguageBundle(nullptr);
  return bundle ? [bundle localizedStringForKey:text value:text table:nil]
                : text;
}

NSArray* VILanguages() {
  NSMutableArray* languages = [NSMutableArray array];
  for (const Language& language : kLanguages) {
    [languages addObject:@[ language.code, language.name ]];
  }
  return languages;
}

NSString* VIChosenLanguage() {
  NSString* chosen =
      [[NSUserDefaults standardUserDefaults] stringForKey:kLanguageKey];
  return chosen ?: @"";
}

void VISetChosenLanguage(NSString* code) {
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  if (code.length) {
    [defaults setObject:code forKey:kLanguageKey];
    // (UIKit's own words, Done and Copy, and the engine's locale, from the
    // next start: the app's languages, the chosen one first.)
    NSMutableArray* languages = [NSMutableArray arrayWithObject:code];
    for (NSString* language in SystemLanguages()) {
      if (![languages containsObject:language]) {
        [languages addObject:language];
      }
    }
    [defaults setObject:languages forKey:@"AppleLanguages"];
  } else {
    [defaults removeObjectForKey:kLanguageKey];
    [defaults removeObjectForKey:@"AppleLanguages"];
  }
  [defaults synchronize];
  base::AutoLock hold(GetLock());
  g_code = nil;
  g_bundle = nil;
}

NSString* VICurrentLanguage() {
  NSString* code = nil;
  LanguageBundle(&code);
  return code;
}

NSString* VISystemLanguage() {
  for (NSString* preferred in SystemLanguages()) {
    if (NSString* code = MatchLanguage(preferred)) {
      return code;
    }
  }
  return @"en";
}

NSString* VILanguageName(NSString* code) {
  const Language* language = LanguageFor(code);
  return language ? language->name : code;
}

BOOL VILanguageIsRightToLeft() {
  NSString* code = VICurrentLanguage();
  return [code isEqualToString:@"ar"] || [code isEqualToString:@"fa"] ||
         [code isEqualToString:@"he"];
}

namespace venetium {

std::string Localized(const char* text) {
  return base::SysNSStringToUTF8(
      VILocalized([NSString stringWithUTF8String:text]));
}

std::string AcceptLanguages() {
  NSMutableArray* tags = [NSMutableArray array];
  auto add = ^(NSString* tag) {
    if (!tag.length) {
      return;
    }
    for (NSString* each in @[
           tag, [[tag componentsSeparatedByString:@"-"] objectAtIndex:0]
         ]) {
      if (![tags containsObject:each]) {
        [tags addObject:each];
      }
    }
  };
  add(LanguageFor(VICurrentLanguage())->tag);
  // The system's own language: the first of its list only (before iOS 9 the
  // list has every language, the user's first).
  NSArray* system = SystemLanguages();
  if (system.count) {
    NSString* tag = [[system objectAtIndex:0]
        stringByReplacingOccurrencesOfString:@"_"
                                  withString:@"-"];
    // (iOS 6 names Chinese by its script; pages know it by region.)
    if (NSString* code = MatchLanguage(tag)) {
      if ([code hasPrefix:@"zh"]) {
        tag = LanguageFor(code)->tag;
      }
    }
    add(tag);
  }
  add(@"en-US");
  return base::SysNSStringToUTF8([tags componentsJoinedByString:@","]);
}

}  // namespace venetium
