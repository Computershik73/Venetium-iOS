// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The password manager's part on a page (a frame's, on the page's thread): it
// sees where one signs in there (vi_password_forms.h), fills in what the browser
// has for the site, and tells the browser what was typed and sent, and whether
// the page then went on. What is to be kept is the browser's (vi_passwords.h).
//
// What is filled in as a page loads is shown, but the page's scripts do not have
// it before the user has touched the page: a script that got into the page would
// else have the password of everyone who only looks at it. (As Chrome does it.)

#ifndef VENETIUM_IOS_SHELL_VI_PASSWORD_AGENT_H_
#define VENETIUM_IOS_SHELL_VI_PASSWORD_AGENT_H_

#include <string>

#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "base/task/single_thread_task_runner.h"
#include "content/public/browser/global_routing_id.h"
#include "url/gurl.h"

namespace content {
class RenderFrame;
}

namespace venetium {

class PasswordAgent;

// The frame that speaks: the browser finds it by |frame|, and answers through
// the functions.
class PasswordPage {
 public:
  PasswordPage();
  PasswordPage(const PasswordPage&);
  PasswordPage& operator=(const PasswordPage&);
  ~PasswordPage();

  content::GlobalRenderFrameHostToken frame;
  // Scheme, server and port: what a password is kept for.
  GURL site;

  // (The browser's thread; on the page's a moment later, if it is still there.)
  // |by_user|: chosen by the user, for the field in focus, else for the page as it
  // loads: only into empty fields.
  void Fill(const std::u16string& username,
            const std::u16string& password,
            bool by_user) const;
  // A new password into the fields for one.
  void FillNew(const std::u16string& password) const;

 private:
  friend class PasswordAgent;
  base::WeakPtr<PasswordAgent> agent_;
  scoped_refptr<base::SingleThreadTaskRunner> thread_;
};

// (shell_content_renderer_client.cc's, for each frame.)
void CreatePasswordAgent(content::RenderFrame* frame);

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_PASSWORD_AGENT_H_
