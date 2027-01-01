// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// content_shell's clients with //extensions in them. They are only made where
// there are extensions (AreExtensionsPossible()): elsewhere content_shell's own
// are, and nothing of this is touched.

#ifndef VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_CONTENT_H_
#define VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_CONTENT_H_

#include <memory>

namespace content {
class ShellContentBrowserClient;
class ShellContentClient;
class ShellContentRendererClient;
}  // namespace content

namespace venetium {

// Not with 256 MB of memory, nor with --disable-extensions.
bool AreExtensionsPossible();

std::unique_ptr<content::ShellContentClient> CreateExtensionsContentClient();
std::unique_ptr<content::ShellContentBrowserClient>
CreateExtensionsContentBrowserClient();
std::unique_ptr<content::ShellContentRendererClient>
CreateExtensionsContentRendererClient();

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_VI_EXTENSIONS_CONTENT_H_
