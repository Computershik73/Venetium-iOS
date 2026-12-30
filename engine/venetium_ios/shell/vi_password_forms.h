// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Where one signs in on a page: which of its fields is the name's and which the
// password's, and whether the password is one the site has or a new one. By what
// the page says of its fields (autocomplete), else by their order and their
// names. The page's thread.

#ifndef VENETIUM_IOS_SHELL_VI_PASSWORD_FORMS_H_
#define VENETIUM_IOS_SHELL_VI_PASSWORD_FORMS_H_

#include <vector>

#include "third_party/blink/public/web/web_form_element.h"
#include "third_party/blink/public/web/web_input_element.h"

namespace blink {
class WebDocument;
}

namespace venetium {

struct PasswordForm {
  PasswordForm();
  PasswordForm(const PasswordForm&);
  PasswordForm& operator=(const PasswordForm&);
  ~PasswordForm();

  // Null where the fields stand by themselves on the page.
  blink::WebFormElement form;
  // Each is null where there is none. |username| alone: the first of two steps.
  blink::WebInputElement username;
  blink::WebInputElement password;
  blink::WebInputElement new_password;
  blink::WebInputElement new_password_again;

  bool HasPassword() const {
    return !password.IsNull() || !new_password.IsNull();
  }
  // A registration, or a change of the password.
  bool IsNew() const { return !new_password.IsNull(); }
  bool Has(const blink::WebInputElement& field) const;
};

// Those of |document| that can be seen, in its order.
std::vector<PasswordForm> FindPasswordForms(const blink::WebDocument& document);

// Whether |field| is on the page and can be typed into.
bool IsShown(const blink::WebInputElement& field);

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_PASSWORD_FORMS_H_
