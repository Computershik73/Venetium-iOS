// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_password_agent.h"

#include <optional>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/location.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/renderer/render_frame.h"
#include "content/public/renderer/render_frame_observer.h"
#include "content/public/renderer/render_thread.h"
#include "third_party/blink/public/platform/web_security_origin.h"
#include "third_party/blink/public/platform/web_string.h"
#include "third_party/blink/public/web/web_autofill_client.h"
#include "third_party/blink/public/web/web_autofill_state.h"
#include "third_party/blink/public/web/web_document.h"
#include "third_party/blink/public/web/web_element.h"
#include "third_party/blink/public/web/web_form_control_element.h"
#include "third_party/blink/public/web/web_form_element.h"
#include "third_party/blink/public/web/web_input_element.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "url/origin.h"
#include "venetium_ios/shell/vi_password_forms.h"
#include "venetium_ios/shell/vi_passwords.h"

namespace venetium {

namespace {

using blink::WebAutofillState;
using blink::WebElement;
using blink::WebFormControlElement;
using blink::WebFormElement;
using blink::WebInputElement;
using blink::WebString;

// A page's fields come and go in bursts: they are looked at once in so long; and
// a page that has loaded may make its sign-in only then.
constexpr base::TimeDelta kLookAfter = base::Milliseconds(300);
constexpr base::TimeDelta kSettled = base::Milliseconds(700);

// (The browser's own thread in the same process.)
template <typename... Args>
void Tell(void (Passwords::*what)(Args...), auto&&... args) {
  content::GetUIThreadTaskRunner({})->PostTask(
      FROM_HERE, base::BindOnce(what, base::Unretained(&Passwords::Get()),
                                std::forward<decltype(args)>(args)...));
}

}  // namespace

class PasswordAgent : public content::RenderFrameObserver,
                      public blink::WebAutofillClient {
 public:
  explicit PasswordAgent(content::RenderFrame* frame)
      : content::RenderFrameObserver(frame) {
    frame->GetWebFrame()->SetAutofillClient(this);
  }

  // --- For the browser ----------------------------------------------------------

  void Fill(const std::u16string& username,
            const std::u16string& password,
            bool by_user) {
    std::optional<PasswordForm> form = FormToFill(by_user);
    if (!form) {
      return;
    }
    const WebString name = WebString::FromUtf16(username);
    WebInputElement& name_field = form->username;
    const bool names = !name_field.IsNull() && IsShown(name_field) &&
                       !name_field.IsReadOnly() && !username.empty();
    if (!by_user) {
      // (Not over what the user, or the page, has put there.)
      if (form->password.IsNull() || !form->password.Value().IsEmpty() ||
          (!name_field.IsNull() && !name_field.Value().IsEmpty() &&
           name_field.Value() != name)) {
        return;
      }
    }
    if (names && name_field.Value() != name) {
      Give(name_field, name, by_user);
    }
    if (!form->password.IsNull() && !password.empty()) {
      Give(form->password, WebString::FromUtf16(password), by_user);
      // (What is filled in and sent is known already: it is not offered again.)
      typed_.username = username;
      typed_.password = password;
      typed_.old_password.clear();
      typed_.field = form->password;
      sent_ = false;
    }
  }

  void FillNew(const std::u16string& password) {
    std::optional<PasswordForm> form = FormToFill(true);
    if (!form || form->new_password.IsNull()) {
      return;
    }
    for (WebInputElement* field :
         {&form->new_password, &form->new_password_again}) {
      if (!field->IsNull()) {
        field->SetAutofillValue(WebString::FromUtf16(password));
        // (Its letters shown: the user has not seen it yet.)
        field->SetShouldRevealPassword(true);
      }
    }
    Note(*form);
  }

  // --- content::RenderFrameObserver -------------------------------------------

  void OnDestruct() override { delete this; }

  void DidCommitProvisionalLoad(ui::PageTransition transition) override {
    // (Another document in the frame.)
    look_.Stop();
    settle_.Stop();
    Forget();
  }

  void DidDispatchDOMContentLoadedEvent() override { Look(); }

  void DidFinishLoad() override {
    LookSoon();
    settle_.Start(FROM_HERE, kSettled, this, &PasswordAgent::Settled);
  }

  void WillSubmitForm(const WebFormElement& form) override {
    Refresh();
    for (const PasswordForm& one : forms_) {
      if (one.form == form) {
        Note(one);
        Send(false);
        SayName(one);
        return;
      }
    }
  }

  void DidStartNavigation(
      const GURL& url,
      std::optional<blink::WebNavigationType> navigation_type) override {
    // (By the page's script, after it asked the server itself.)
    if (asked_server_) {
      Send(false);
    }
    for (const PasswordForm& one : forms_) {
      SayName(one);
    }
  }

  void DidFinishSameDocumentNavigation() override {
    asked_server_ = true;
    LookSoon();
  }

  void WillDetach(blink::DetachReason detach_reason) override {
    // (The window in the page that one signed in through is closed.)
    if (asked_server_) {
      Send(true);
    }
    // (The last moment at which there is a frame.)
    look_.Stop();
    settle_.Stop();
    Forget();
    if (frame()) {
      frame()->SetAutofillClient(nullptr);
    }
  }

  void FocusedElementChanged(const WebElement& element) override {
    const WebInputElement field = element.IsNull()
                                      ? WebInputElement()
                                      : element.DynamicTo<WebInputElement>();
    Passwords::Field kind = Passwords::Field::kNone;
    if (!field.IsNull() && field.IsTextField()) {
      const PasswordForm* form = FormOf(field);
      if (!form) {
        Refresh();
        form = FormOf(field);
      }
      if (form) {
        kind = form->IsNew() && field != form->password &&
                       (field != form->username || form->password.IsNull())
                   ? Passwords::Field::kNew
                   : Passwords::Field::kOwn;
        focused_field_ = field;
      }
    }
    if (kind == Passwords::Field::kNone) {
      focused_field_ = WebInputElement();
      if (!focused_) {
        return;
      }
    }
    focused_ = kind != Passwords::Field::kNone;
    if (std::optional<PasswordPage> page = Page()) {
      Tell(&Passwords::Focused, *page, kind);
    }
  }

  // --- blink::WebAutofillClient -------------------------------------------------

  void TextFieldValueChanged(const WebFormControlElement& element) override {
    const WebInputElement field = element.DynamicTo<WebInputElement>();
    if (field.IsNull()) {
      return;
    }
    const PasswordForm* form = FormOf(field);
    if (!form) {
      LookSoon();
      return;
    }
    if (form->HasPassword()) {
      Note(*form);
    }
  }

  void UserGestureObserved() override {
    touched_ = true;
    for (WebInputElement& field : held_back_) {
      if (field.IsConnected() && !field.SuggestedValue().IsEmpty()) {
        field.SetAutofillValue(field.SuggestedValue());
      }
    }
    held_back_.clear();
  }

  void AjaxSucceeded() override {
    if (!typed_.password.empty() && !sent_) {
      asked_server_ = true;
      LookSoon();
    }
  }

  void DidChangeFormRelatedElementDynamically(
      const WebElement& element,
      blink::WebFormRelatedChangeType change) override {
    LookSoon();
  }

 private:
  // The last thing typed (or filled) into a sign-in, and its password's field.
  struct Typed {
    std::u16string username;
    std::u16string password;
    // The one it takes the place of, where the page asks for that.
    std::u16string old_password;
    WebInputElement field;
  };

  ~PasswordAgent() override = default;

  // Everything that was the document's.
  void Forget() {
    forms_.clear();
    held_back_.clear();
    typed_ = Typed();
    focused_field_ = WebInputElement();
    sent_ = asked_server_ = touched_ = focused_ = false;
    said_name_.clear();
    seen_.clear();
  }

  blink::WebLocalFrame* frame() const {
    return render_frame() ? render_frame()->GetWebFrame() : nullptr;
  }

  // Nothing for a page that is nobody's: a file, a data: address, a sandbox.
  std::optional<PasswordPage> Page() {
    if (!frame()) {
      return std::nullopt;
    }
    const url::Origin origin = frame()->GetDocument().GetSecurityOrigin();
    const GURL site = origin.GetURL();
    if (origin.opaque() || !site.SchemeIsHTTPOrHTTPS()) {
      return std::nullopt;
    }
    PasswordPage page;
    page.frame = content::GlobalRenderFrameHostToken(
        content::RenderThread::Get()->GetClientId(),
        frame()->GetLocalFrameToken());
    page.site = site;
    page.agent_ = weak_.GetWeakPtr();
    page.thread_ = base::SingleThreadTaskRunner::GetCurrentDefault();
    return page;
  }

  void LookSoon() {
    if (!look_.IsRunning()) {
      look_.Start(FROM_HERE, kLookAfter, this, &PasswordAgent::Look);
    }
  }

  void Refresh() {
    forms_ = frame() ? FindPasswordForms(frame()->GetDocument())
                     : std::vector<PasswordForm>();
  }

  const PasswordForm* FormOf(const WebInputElement& field) const {
    for (const PasswordForm& form : forms_) {
      if (form.Has(field)) {
        return &form;
      }
    }
    return nullptr;
  }

  bool HasLogin() const {
    for (const PasswordForm& form : forms_) {
      if (form.HasPassword()) {
        return true;
      }
    }
    return false;
  }

  void Look() {
    look_.Stop();
    // (The first of two steps, if the page has put the second in its place.)
    for (const PasswordForm& form : forms_) {
      SayName(form);
    }
    Refresh();
    // What was typed is gone from the page, after it had asked the server: it
    // worked.
    if (asked_server_ && !typed_.password.empty() && !sent_ &&
        !IsShown(typed_.field)) {
      Send(true);
    }
    // (Told of once for each: a page's fields change all the time.)
    std::vector<int> now;
    const PasswordForm* first = nullptr;
    for (const PasswordForm& form : forms_) {
      const WebInputElement& field =
          form.password.IsNull() ? form.username : form.password;
      if (field.IsNull()) {
        continue;
      }
      now.push_back(field.GetDomNodeId());
      if (!first) {
        first = &form;
      }
    }
    if (first && now != seen_) {
      if (std::optional<PasswordPage> page = Page()) {
        Tell(&Passwords::Seen, *page,
             first->username.IsNull() ? std::u16string()
                                      : first->username.Value().Utf16());
      }
    }
    seen_ = std::move(now);
  }

  // The page has loaded, and has had a moment to make its sign-in.
  void Settled() {
    Look();
    if (std::optional<PasswordPage> page = Page()) {
      Tell(&Passwords::Loaded, *page, HasLogin());
    }
  }

  // What is in |form| now.
  void Note(const PasswordForm& form) {
    const WebInputElement& field =
        !form.new_password.IsNull() && !form.new_password.Value().IsEmpty()
            ? form.new_password
            : form.password;
    if (field.IsNull() || field.Value().IsEmpty()) {
      return;
    }
    typed_.password = field.Value().Utf16();
    typed_.username = form.username.IsNull() ? std::u16string()
                                             : form.username.Value().Utf16();
    typed_.old_password = field == form.password || form.password.IsNull()
                              ? std::u16string()
                              : form.password.Value().Utf16();
    typed_.field = field;
    sent_ = false;
  }

  void Send(bool worked) {
    if (typed_.password.empty() || sent_) {
      return;
    }
    sent_ = true;
    asked_server_ = false;
    if (std::optional<PasswordPage> page = Page()) {
      Tell(&Passwords::Sent, *page, typed_.username, typed_.password,
           typed_.old_password, worked);
    }
  }

  // The first of two steps ends: its name is wanted in the second.
  void SayName(const PasswordForm& form) {
    if (form.HasPassword() || form.username.IsNull()) {
      return;
    }
    const std::u16string name = form.username.Value().Utf16();
    if (!name.empty() && name != said_name_) {
      said_name_ = name;
      if (std::optional<PasswordPage> page = Page()) {
        Tell(&Passwords::NameTyped, *page, name);
      }
    }
  }

  std::optional<PasswordForm> FormToFill(bool by_user) {
    Refresh();
    if (by_user) {
      const PasswordForm* form = FormOf(focused_field_);
      return form ? std::optional<PasswordForm>(*form) : std::nullopt;
    }
    for (const PasswordForm& form : forms_) {
      if (!form.password.IsNull() && !form.IsNew()) {
        return form;
      }
    }
    return std::nullopt;
  }

  void Give(WebInputElement& field, const WebString& value, bool by_user) {
    if (by_user || touched_) {
      field.SetAutofillValue(value);
      return;
    }
    field.SetSuggestedValue(value);
    field.SetAutofillState(WebAutofillState::kAutofilled);
    held_back_.push_back(field);
  }

  base::OneShotTimer look_;
  base::OneShotTimer settle_;
  std::vector<PasswordForm> forms_;
  // The fields of those that the browser was told of.
  std::vector<int> seen_;
  // Shown, but not the page's yet.
  std::vector<WebInputElement> held_back_;
  bool touched_ = false;
  Typed typed_;
  bool sent_ = false;
  // Since something was typed the page has spoken to its server, or gone to
  // another of its own addresses.
  bool asked_server_ = false;
  std::u16string said_name_;
  bool focused_ = false;
  WebInputElement focused_field_;
  base::WeakPtrFactory<PasswordAgent> weak_{this};
};

PasswordPage::PasswordPage() = default;
PasswordPage::PasswordPage(const PasswordPage&) = default;
PasswordPage& PasswordPage::operator=(const PasswordPage&) = default;
PasswordPage::~PasswordPage() = default;

void PasswordPage::Fill(const std::u16string& username,
                        const std::u16string& password,
                        bool by_user) const {
  if (thread_) {
    thread_->PostTask(FROM_HERE,
                      base::BindOnce(&PasswordAgent::Fill, agent_, username,
                                     password, by_user));
  }
}

void PasswordPage::FillNew(const std::u16string& password) const {
  if (thread_) {
    thread_->PostTask(
        FROM_HERE, base::BindOnce(&PasswordAgent::FillNew, agent_, password));
  }
}

void CreatePasswordAgent(content::RenderFrame* frame) {
  new PasswordAgent(frame);  // (It goes with the frame.)
}

}  // namespace venetium
