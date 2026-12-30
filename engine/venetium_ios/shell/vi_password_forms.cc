// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_password_forms.h"

#include <initializer_list>
#include <string>
#include <string_view>

#include "base/strings/strcat.h"
#include "base/strings/string_util.h"
#include "third_party/blink/public/mojom/forms/form_control_type.mojom-shared.h"
#include "third_party/blink/public/platform/web_string.h"
#include "third_party/blink/public/platform/web_url.h"
#include "third_party/blink/public/web/web_document.h"
#include "third_party/blink/public/web/web_form_control_element.h"
#include "url/gurl.h"

namespace venetium {

namespace {

using blink::WebFormControlElement;
using blink::WebFormElement;
using blink::WebInputElement;
using blink::WebString;
using FieldType = blink::mojom::FormControlType;

std::string Attribute(const blink::WebElement& element, const char* name) {
  return base::ToLowerASCII(
      element.GetAttribute(WebString::FromUtf8(name)).Utf8());
}

bool HasOneOf(std::string_view text,
              std::initializer_list<std::string_view> words) {
  for (std::string_view word : words) {
    if (text.find(word) != std::string_view::npos) {
      return true;
    }
  }
  return false;
}

// What a page calls a field.
std::string NamesOf(const blink::WebElement& element) {
  return base::StrCat({Attribute(element, "name"), " ",
                       Attribute(element, "id")});
}

bool IsPassword(const WebInputElement& field) {
  // (Also one whose letters the page is showing just now.)
  return field.FormControlTypeForAutofill() == FieldType::kInputPassword;
}

// A code sent to a phone, a card's number: in a password's field, and none.
bool IsOtherSecret(const std::string& autocomplete, const std::string& names) {
  return HasOneOf(autocomplete, {"one-time-code", "cc-"}) ||
         (autocomplete.empty() &&
          HasOneOf(names, {"otp", "captcha", "cvv", "cvc", "csc", "one-time",
                           "onetime", "smscode", "sms_code", "sms-code"}));
}

bool MayBeName(const WebInputElement& field) {
  switch (field.FormControlType()) {
    case FieldType::kInputText:
    case FieldType::kInputEmail:
    case FieldType::kInputTelephone:
    case FieldType::kInputNumber:
    case FieldType::kInputUrl:
      break;
    default:
      return false;
  }
  const std::string autocomplete = Attribute(field, "autocomplete");
  return !HasOneOf(autocomplete, {"one-time-code", "cc-"}) &&
         !HasOneOf(NamesOf(field), {"captcha", "search", "otp"});
}

bool SoundsLikeName(const WebInputElement& field) {
  return field.FormControlType() == FieldType::kInputEmail ||
         HasOneOf(NamesOf(field),
                  {"user", "login", "email", "e-mail", "phone", "identifier",
                   "account", "nick", "member"});
}

bool SoundsNew(const std::string& names) {
  return HasOneOf(names, {"new", "create", "register", "signup", "sign-up",
                          "sign_up", "confirm", "repeat", "retype", "again",
                          "verify", "passwd2", "password2", "pass2"});
}

bool SoundsLikeRegistration(const WebFormElement& form) {
  if (form.IsNull()) {
    return false;
  }
  const std::string all = base::StrCat(
      {NamesOf(form), " ", Attribute(form, "class"), " ",
       base::ToLowerASCII(form.Action().Utf8())});
  return HasOneOf(all, {"register", "registration", "signup", "sign-up",
                        "sign_up", "createaccount", "create-account",
                        "create_account"}) &&
         !HasOneOf(all, {"login", "signin", "sign-in", "sign_in", "logon"});
}

struct Secret {
  WebInputElement field;
  bool is_current;
  bool is_new;
};

// The sign-in among |fields|, one form's or those without one, if there is any.
// |where|: the page's path, and the form's names and address.
bool ReadForm(const WebFormElement& form,
              const std::vector<WebFormControlElement>& fields,
              const std::string& where,
              PasswordForm* found) {
  std::vector<Secret> secrets;
  // The name: as the page says; else the field before the first password; else
  // one that is not shown, but has what the step before asked for.
  WebInputElement said, before, first, hidden;
  for (const WebFormControlElement& control : fields) {
    const WebInputElement field = control.DynamicTo<WebInputElement>();
    if (field.IsNull() || !field.IsTextField() || !field.IsEnabled()) {
      continue;
    }
    const std::string autocomplete = Attribute(field, "autocomplete");
    if (IsPassword(field)) {
      if (IsOtherSecret(autocomplete, NamesOf(field)) || !IsShown(field)) {
        continue;
      }
      secrets.push_back({field, HasOneOf(autocomplete, {"current-password"}),
                         HasOneOf(autocomplete, {"new-password"})});
      continue;
    }
    if (!MayBeName(field)) {
      continue;
    }
    const bool shown = IsShown(field);
    if (!shown) {
      if (!field.Value().IsEmpty() &&
          (HasOneOf(autocomplete, {"username"}) || SoundsLikeName(field))) {
        hidden = field;
      }
      continue;
    }
    if (HasOneOf(autocomplete, {"username"})) {
      if (said.IsNull()) {
        said = field;
      }
    } else if (secrets.empty()) {
      before = field;
    }
    if (first.IsNull()) {
      first = field;
    }
  }

  found->form = form;
  found->username = !said.IsNull()     ? said
                    : !before.IsNull() ? before
                    : !hidden.IsNull() ? hidden
                                       : WebInputElement();
  if (secrets.empty()) {
    // The first of two steps: a name, and what comes next is not there yet.
    found->username = !said.IsNull() ? said : first;
    return !said.IsNull() ||
           (!first.IsNull() && SoundsLikeName(first) &&
            HasOneOf(base::StrCat({where, " ", NamesOf(first)}),
                     {"login", "signin", "sign-in", "sign_in", "auth", "logon",
                      "identifier", "passp"}));
  }

  // Which is the site's, which a new one, which that once more.
  bool told = false;
  for (const Secret& secret : secrets) {
    if (secret.is_current && found->password.IsNull()) {
      found->password = secret.field;
      told = true;
    } else if (secret.is_new) {
      told = true;
      if (found->new_password.IsNull()) {
        found->new_password = secret.field;
      } else if (found->new_password_again.IsNull()) {
        found->new_password_again = secret.field;
      }
    }
  }
  if (told) {
    return true;
  }
  if (secrets.size() == 1) {
    if (SoundsLikeRegistration(form)) {
      found->new_password = secrets[0].field;
    } else {
      found->password = secrets[0].field;
    }
    return true;
  }
  if (secrets.size() == 2) {
    // A new one twice, or the old and a new one. (Asked for twice, they sound the
    // same or have the same in them.)
    const bool twice =
        SoundsNew(NamesOf(secrets[0].field)) ||
        HasOneOf(NamesOf(secrets[1].field),
                 {"confirm", "repeat", "retype", "again", "verify", "2"}) ||
        SoundsLikeRegistration(form) ||
        (!secrets[0].field.Value().IsEmpty() &&
         secrets[0].field.Value() == secrets[1].field.Value());
    if (twice) {
      found->new_password = secrets[0].field;
      found->new_password_again = secrets[1].field;
    } else {
      found->password = secrets[0].field;
      found->new_password = secrets[1].field;
    }
    return true;
  }
  found->password = secrets[0].field;
  found->new_password = secrets[1].field;
  found->new_password_again = secrets[2].field;
  return true;
}

}  // namespace

PasswordForm::PasswordForm() = default;
PasswordForm::PasswordForm(const PasswordForm&) = default;
PasswordForm& PasswordForm::operator=(const PasswordForm&) = default;
PasswordForm::~PasswordForm() = default;

bool PasswordForm::Has(const WebInputElement& field) const {
  return !field.IsNull() &&
         (field == username || field == password || field == new_password ||
          field == new_password_again);
}

bool IsShown(const WebInputElement& field) {
  return field.IsConnected() && field.IsFocusable();
}

std::vector<PasswordForm> FindPasswordForms(
    const blink::WebDocument& document) {
  std::vector<PasswordForm> found;
  if (document.IsNull()) {
    return found;
  }
  const GURL url = document.Url();
  const std::string path = base::ToLowerASCII(url.path());
  for (const WebFormElement& form : document.GetTopLevelForms()) {
    PasswordForm one;
    if (ReadForm(form, form.GetFormControlElements(),
                 base::StrCat({path, " ", NamesOf(form), " ",
                               base::ToLowerASCII(form.Action().Utf8())}),
                 &one)) {
      found.push_back(one);
    }
  }
  PasswordForm loose;
  if (ReadForm(WebFormElement(), document.UnassociatedFormControls(), path,
               &loose)) {
    found.push_back(loose);
  }
  return found;
}

}  // namespace venetium
