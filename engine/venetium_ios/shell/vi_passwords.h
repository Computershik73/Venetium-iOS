// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The password manager. A sign-in that a page sent and that worked (the page went
// on, and does not ask for it again) is offered to be kept, for the site it was
// for: its scheme, server and port. On that site it is filled in as a page loads
// (vi_password_agent.h); on another server of the same domain, and in a frame of
// another site's page, only where the user says so, over the keyboard. One of a
// page that came by https is never given to one that did not.
//
// This is the part that decides, which knows neither iOS nor where passwords are
// kept: that is PasswordClient's (vi_password_ui.mm over the keychain,
// vi_password_store.mm; a test's own on a PC). The browser's thread.

#ifndef VENETIUM_IOS_SHELL_VI_PASSWORDS_H_
#define VENETIUM_IOS_SHELL_VI_PASSWORDS_H_

#include <map>
#include <string>
#include <vector>

#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/time/time.h"
#include "content/public/browser/frame_tree_node_id.h"
#include "url/gurl.h"
#include "venetium_ios/shell/vi_password_agent.h"

namespace content {
class WebContents;
}

namespace venetium {

// A sign-in that is kept (its password asked for by itself).
struct Login {
  Login();
  Login(const Login&);
  Login& operator=(const Login&);
  ~Login();

  GURL site;
  // For a server's own question (HTTP's): what it calls itself. Else empty.
  std::string realm;
  std::u16string username;
  base::Time used;

  // The same sign-in, whenever it was used.
  bool Is(const Login& other) const {
    return site == other.site && realm == other.realm &&
           username == other.username;
  }
};

class PasswordClient {
 public:
  virtual ~PasswordClient() = default;

  // The settings' switches, and the sites never to be asked about.
  virtual bool Fills() = 0;
  virtual bool Offers(const GURL& site) = 0;

  virtual const std::vector<Login>& Logins() = 0;
  virtual std::u16string PasswordOf(const Login& login) = 0;
  virtual bool Keep(const Login& login, const std::u16string& password) = 0;
  virtual void WasUsed(const Login& login) = 0;

  // "Save the password?", or "Update it?": the answer goes to Keep.
  virtual void Ask(content::WebContents* contents,
                   const Login& login,
                   const std::u16string& password,
                   bool update) = 0;
  // A password that was made up here was sent: it is kept unasked, and said so.
  virtual void KeptUnasked(content::WebContents* contents,
                           const Login& login) = 0;

  // A field of a sign-in has the focus: what there is for it (over the
  // keyboard), and whether a new password can be made up for it. None of both:
  // it has lost it.
  virtual void AtHand(content::WebContents* contents,
                      const PasswordPage& page,
                      const std::vector<Login>& logins,
                      bool can_make_one) = 0;
};

class Passwords {
 public:
  static Passwords& Get();

  void SetClient(PasswordClient* client) { client_ = client; }

  // --- What the pages say -----------------------------------------------------

  // A sign-in is there; |username|: what its field has already.
  void Seen(const PasswordPage& page, const std::u16string& username);
  // The name of a sign-in in two steps, as the first of them ends.
  void NameTyped(const PasswordPage& page, const std::u16string& username);
  // One was sent; |old_password|: what it is to take the place of, if the page
  // asked for that. |worked|: the page went on without another one being loaded.
  void Sent(const PasswordPage& page,
            const std::u16string& username,
            const std::u16string& password,
            const std::u16string& old_password,
            bool worked);
  // A page has loaded, with a sign-in on it or not.
  void Loaded(const PasswordPage& page, bool has_login);
  // One of a sign-in's fields has the focus, for a password the site has or a new
  // one, or none has it any more.
  enum class Field { kNone, kOwn, kNew };
  void Focused(const PasswordPage& page, Field field);

  // A server's own question (HTTP's) was answered with |login|: kept or not as a
  // page's, once its page has loaded; or it was asked again.
  void Answered(content::WebContents* contents,
                const Login& login,
                const std::u16string& password);
  void AskedAgain(content::WebContents* contents);

  // --- What the user wants ------------------------------------------------------

  // |login| into the field in focus.
  void FillIn(const PasswordPage& page, const Login& login);
  // A new one made up, into the fields for it, and kept when it is sent.
  void MakeOne(content::WebContents* contents, const PasswordPage& page);

  // Those for |site|, the best first: its own, then (|others|) those of other
  // servers of its domain.
  std::vector<Login> For(const GURL& site, bool others);

  // 15 letters and figures, none that looks like another, with a capital, a small
  // one, a figure and a sign among them, as most sites want it.
  static std::u16string MadeUp();

 private:
  friend class base::NoDestructor<Passwords>;
  Passwords();
  ~Passwords();

  struct Pending {
    // (Of a tab that may be gone, and its address another's.)
    base::WeakPtr<content::WebContents> contents;
    // The frame it was sent from.
    content::FrameTreeNodeId frame;
    Login login;
    std::u16string password;
    base::TimeTicks since;
  };

  static content::WebContents* ContentsOf(const PasswordPage& page);
  void Worked(content::WebContents* contents, const Pending& pending);

  raw_ptr<PasswordClient> client_ = nullptr;
  // Sent, and not known yet to have worked; by tab.
  std::map<content::WebContents*, Pending> pending_;
  // The last name typed in a first step, and where.
  std::u16string name_;
  GURL name_site_;
  base::TimeTicks name_since_;
  // The password made up last.
  std::u16string made_up_;
};

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_PASSWORDS_H_
