// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_passwords.h"

#include <algorithm>
#include <string_view>
#include <utility>

#include "base/containers/span.h"
#include "base/logging.h"
#include "base/rand_util.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "url/origin.h"
#include "url/scheme_host_port.h"

namespace venetium {

namespace {

// How long after a sign-in was sent the page may take to go on, and after a name
// was typed the user to type the password.
constexpr base::TimeDelta kSentFor = base::Minutes(3);
constexpr base::TimeDelta kNameFor = base::Minutes(5);

// On another server of |site|'s domain, and no less safe a one.
bool IsOfSameDomain(const GURL& kept, const GURL& site) {
  return (site.SchemeIsCryptographic() || !kept.SchemeIsCryptographic()) &&
         net::registry_controlled_domains::SameDomainOrHost(
             kept, site,
             net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
}

// The same server, or one that was asked by http when it was kept and is by https
// now.
bool IsOwn(const GURL& kept, const GURL& site) {
  return kept == site || (kept.SchemeIs("http") && site.SchemeIs("https") &&
                          kept.host() == site.host() && !kept.has_port() &&
                          !site.has_port());
}

}  // namespace

Login::Login() = default;
Login::Login(const Login&) = default;
Login& Login::operator=(const Login&) = default;
Login::~Login() = default;

Passwords::Passwords() = default;
Passwords::~Passwords() = default;

Passwords& Passwords::Get() {
  static base::NoDestructor<Passwords> passwords;
  return *passwords;
}

// static
content::WebContents* Passwords::ContentsOf(const PasswordPage& page) {
  content::RenderFrameHost* frame =
      content::RenderFrameHost::FromFrameToken(page.frame);
  // (The browser knows the frame's site itself; what the page's thread says of
  // it only has to be the same.)
  if (!frame || frame->GetLastCommittedOrigin().GetURL() != page.site) {
    return nullptr;
  }
  return content::WebContents::FromRenderFrameHost(frame);
}

std::vector<Login> Passwords::For(const GURL& site, bool others) {
  std::vector<Login> own, other;
  for (const Login& login : client_->Logins()) {
    if (!login.realm.empty()) {
      continue;
    }
    if (IsOwn(login.site, site)) {
      own.push_back(login);
    } else if (others && IsOfSameDomain(login.site, site)) {
      other.push_back(login);
    }
  }
  auto later = [](const Login& a, const Login& b) { return a.used > b.used; };
  std::ranges::stable_sort(own, later);
  std::ranges::stable_sort(other, later);
  own.insert(own.end(), other.begin(), other.end());
  return own;
}

void Passwords::Seen(const PasswordPage& page, const std::u16string& username) {
  content::WebContents* contents = client_ ? ContentsOf(page) : nullptr;
  if (!contents || !client_->Fills()) {
    return;
  }
  // Not by itself into a frame of another site's page.
  content::RenderFrameHost* frame =
      content::RenderFrameHost::FromFrameToken(page.frame);
  if (frame->GetMainFrame()->GetLastCommittedOrigin() !=
      frame->GetLastCommittedOrigin()) {
    return;
  }
  std::vector<Login> logins = For(page.site, /*others=*/false);
  // (The name the page has already, or that was typed a step before.)
  std::u16string name = username;
  if (name.empty() && name_site_ == page.site &&
      base::TimeTicks::Now() - name_since_ < kNameFor) {
    name = name_;
  }
  if (!name.empty()) {
    std::erase_if(logins, [&](const Login& login) {
      return login.username != name;
    });
  }
  if (!logins.empty()) {
    page.Fill(logins[0].username, client_->PasswordOf(logins[0]),
              /*by_user=*/false);
  }
}

void Passwords::NameTyped(const PasswordPage& page,
                          const std::u16string& username) {
  if (ContentsOf(page)) {
    name_ = username;
    name_site_ = page.site;
    name_since_ = base::TimeTicks::Now();
  }
}

void Passwords::Sent(const PasswordPage& page,
                     const std::u16string& username,
                     const std::u16string& password,
                     const std::u16string& old_password,
                     bool worked) {
  content::WebContents* contents = client_ ? ContentsOf(page) : nullptr;
  if (!contents || password.empty()) {
    return;
  }
  Pending pending;
  pending.contents = contents->GetWeakPtr();
  pending.frame = content::RenderFrameHost::FromFrameToken(page.frame)
                      ->GetFrameTreeNodeId();
  pending.login.site = page.site;
  pending.login.username = username;
  pending.login.used = base::Time::Now();
  pending.password = password;
  pending.since = base::TimeTicks::Now();
  if (username.empty() && name_site_ == page.site &&
      pending.since - name_since_ < kNameFor) {
    pending.login.username = name_;
  }
  if (pending.login.username.empty() && !old_password.empty()) {
    // (A page that changes a password seldom says whose: whoever had the old one.)
    for (const Login& login : For(page.site, /*others=*/true)) {
      if (client_->PasswordOf(login) == old_password) {
        pending.login.site = login.site;
        pending.login.username = login.username;
        break;
      }
    }
  }
  LOG(WARNING) << "vi: a sign-in was sent"
               << (pending.login.username.empty() ? ", without a name" : "")
               << (worked ? ", and the page went on" : "");
  if (!made_up_.empty() && password == made_up_) {
    // (Nobody has it but this: it is not left to an answer, nor to a guess.)
    made_up_.clear();
    pending_.erase(contents);
    if (client_->Keep(pending.login, password)) {
      client_->KeptUnasked(contents, pending.login);
    }
    return;
  }
  if (worked) {
    pending_.erase(contents);
    Worked(contents, pending);
    return;
  }
  std::erase_if(pending_, [&](const auto& one) {
    return !one.second.contents || pending.since - one.second.since > kSentFor;
  });
  pending_[contents] = std::move(pending);
}

void Passwords::Loaded(const PasswordPage& page, bool has_login) {
  content::WebContents* contents = client_ ? ContentsOf(page) : nullptr;
  if (!contents) {
    return;
  }
  auto found = pending_.find(contents);
  if (found == pending_.end()) {
    return;
  }
  const Pending pending = found->second;
  if (pending.contents.get() != contents ||
      base::TimeTicks::Now() - pending.since > kSentFor) {
    pending_.erase(found);
    return;
  }
  content::RenderFrameHost* frame =
      content::RenderFrameHost::FromFrameToken(page.frame);
  if (!frame->IsInPrimaryMainFrame() &&
      frame->GetFrameTreeNodeId() != pending.frame) {
    return;
  }
  pending_.erase(found);
  if (has_login && page.site == pending.login.site &&
      pending.login.realm.empty()) {
    LOG(WARNING) << "vi: the page asks to sign in again: that was not it";
    return;
  }
  Worked(contents, pending);
}

void Passwords::Answered(content::WebContents* contents,
                         const Login& login,
                         const std::u16string& password) {
  if (!client_ || password.empty()) {
    return;
  }
  Pending pending;
  pending.contents = contents->GetWeakPtr();
  pending.login = login;
  pending.password = password;
  pending.since = base::TimeTicks::Now();
  pending_[contents] = std::move(pending);
}

void Passwords::AskedAgain(content::WebContents* contents) {
  pending_.erase(contents);
}

void Passwords::Worked(content::WebContents* contents, const Pending& pending) {
  Login login = pending.login;
  bool update = false;
  for (const Login& kept : client_->Logins()) {
    if (kept.realm == login.realm && IsOwn(kept.site, login.site) &&
        kept.username == login.username) {
      if (client_->PasswordOf(kept) == pending.password) {
        client_->WasUsed(kept);
        return;
      }
      login.site = kept.site;
      update = true;
      break;
    }
  }
  if (client_->Offers(pending.login.site)) {
    client_->Ask(contents, login, pending.password, update);
  }
}

void Passwords::Focused(const PasswordPage& page, Field field) {
  content::WebContents* contents = client_ ? ContentsOf(page) : nullptr;
  if (!contents) {
    return;
  }
  if (field == Field::kNone) {
    client_->AtHand(contents, page, {}, false);
    return;
  }
  client_->AtHand(contents, page,
                  field == Field::kOwn ? For(page.site, /*others=*/true)
                                       : std::vector<Login>(),
                  field == Field::kNew);
}

void Passwords::FillIn(const PasswordPage& page, const Login& login) {
  if (client_ && ContentsOf(page)) {
    page.Fill(login.username, client_->PasswordOf(login), /*by_user=*/true);
    client_->WasUsed(login);
  }
}

void Passwords::MakeOne(content::WebContents* contents,
                        const PasswordPage& page) {
  if (ContentsOf(page)) {
    made_up_ = MadeUp();
    page.FillNew(made_up_);
  }
}

// static
std::u16string Passwords::MadeUp() {
  // (Without l, I, 1, O and 0.)
  constexpr std::string_view kSmall = "abcdefghijkmnpqrstuvwxyz";
  constexpr std::string_view kCapitals = "ABCDEFGHJKLMNPQRSTUVWXYZ";
  constexpr std::string_view kFigures = "23456789";
  constexpr std::string_view kSigns = "-_.!";
  auto one_of = [](std::string_view letters) {
    return static_cast<char16_t>(
        letters[base::RandGenerator(letters.size())]);
  };
  std::u16string made = {one_of(kSmall), one_of(kCapitals), one_of(kFigures),
                         one_of(kSigns)};
  const std::string all =
      std::string(kSmall) + std::string(kCapitals) + std::string(kFigures);
  while (made.size() < 15) {
    made.push_back(one_of(all));
  }
  // (Shuffled by the system's random numbers, as they were drawn.)
  for (size_t i = made.size() - 1; i > 0; --i) {
    std::swap(made[i], made[base::RandGenerator(i + 1)]);
  }
  return made;
}

}  // namespace venetium
