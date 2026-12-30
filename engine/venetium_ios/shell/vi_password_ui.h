// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// How the password manager (vi_passwords.h) looks: the bar that offers to keep a
// password, the key over the keyboard, a server's own question for a name and a
// password, and the settings' list.

#ifndef VENETIUM_IOS_SHELL_VI_PASSWORD_UI_H_
#define VENETIUM_IOS_SHELL_VI_PASSWORD_UI_H_

#include <memory>

#include "content/public/browser/login_delegate.h"

namespace content {
class WebContents;
}

namespace net {
class AuthChallengeInfo;
}

namespace venetium {

// Once, before the first page (vi_platform_delegate.mm).
void StartPasswords();

// The question of a server, or of a proxy, that wants to know who asks: a router,
// a printer (shell_content_browser_client.cc). |first|: it has not asked before.
std::unique_ptr<content::LoginDelegate> AskToSignIn(
    const net::AuthChallengeInfo& challenge,
    content::WebContents* contents,
    bool first,
    content::LoginDelegate::LoginAuthRequiredCallback answer);

}  // namespace venetium

#if defined(__OBJC__)
#import <UIKit/UIKit.h>

// The settings' "Passwords".
UIViewController* VIPasswords();
#endif

#endif  // VENETIUM_IOS_SHELL_VI_PASSWORD_UI_H_
