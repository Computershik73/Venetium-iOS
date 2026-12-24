// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// What the browser says it is: the user agent, the client hints that go with
// it (Sec-CH-UA…, navigator.userAgentData) and who sends them.
//
// Not content_shell's own: a test program's name ("content_shell", on a platform
// "Unknown") beside an agent no browser has (Chrome's engine on an iPad).
// Google's sign-in refused it as a browser that may not be secure, and
// YouTube's player asked to prove that one is not a bot. Venetium for
// Windows 10 Mobile, the same engine, says what is said here and gets both:
// Chrome's reduced agent for Android ("Linux; Android 10; K", which names no
// device by design), with hints that agree with it, by the name of Chromium.

#ifndef VENETIUM_IOS_SHELL_VI_IDENTITY_H_
#define VENETIUM_IOS_SHELL_VI_IDENTITY_H_

#include <string>

#include "third_party/blink/public/common/user_agent/user_agent_metadata.h"

namespace content {
class ClientHintsControllerDelegate;
}

namespace venetium {

// Chrome's for an Android phone; on an iPad for an Android tablet (without
// "Mobile"). --user-agent in the flags file goes before it.
std::string UserAgent();

// "Desktop site": Chrome's on a Mac.
std::string DesktopUserAgent();

// The hints that agree with |user_agent|.
blink::UserAgentMetadata UserAgentMetadata(const std::string& user_agent);

// Who puts them into a page's own request (without one only what the page
// loads had them) and remembers which a site asked for, until the app ends.
content::ClientHintsControllerDelegate* ClientHints();

}  // namespace venetium

#endif  // VENETIUM_IOS_SHELL_VI_IDENTITY_H_
