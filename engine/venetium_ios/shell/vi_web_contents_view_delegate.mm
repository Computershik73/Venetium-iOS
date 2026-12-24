// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The page's context menu (a long press on a link or on text), in place of
// content_shell's shell_web_contents_view_delegate_ios.mm, whose menu is a
// UIContextMenuInteraction (iOS 13). Here it is the interface's own
// (VIContextMenu), as the menu of the toolbar is.

#include "content/shell/browser/shell_web_contents_view_delegate.h"

#import <UIKit/UIKit.h>

#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/browser/shell_web_contents_view_delegate_creator.h"
#include "content/shell/common/shell_switches.h"

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_strings.h"

namespace content {

class ShellWebContentsUIButtonHolder {};

std::unique_ptr<WebContentsViewDelegate> CreateShellWebContentsViewDelegate(
    WebContents* web_contents) {
  return std::make_unique<ShellWebContentsViewDelegate>(web_contents);
}

ShellWebContentsViewDelegate::ShellWebContentsViewDelegate(
    WebContents* web_contents)
    : web_contents_(web_contents) {
  DCHECK(web_contents_);
}

ShellWebContentsViewDelegate::~ShellWebContentsViewDelegate() = default;

void ShellWebContentsViewDelegate::ShowContextMenu(
    RenderFrameHost& render_frame_host,
    const ContextMenuParams& params) {
  if (switches::IsRunWebTestsSwitchPresent()) {
    return;
  }
  RenderWidgetHostView* rwhv = web_contents_->GetRenderWidgetHostView();
  UIView* view = rwhv ? rwhv->GetNativeView().Get() : nil;
  if (!view) {
    return;
  }

  // The commands' titles, and what each does.
  NSMutableArray* commands = [NSMutableArray array];
  NSMutableArray* actions = [NSMutableArray array];
  void (^add)(NSString*, void (^)(void)) =
      ^(NSString* command, void (^action)(void)) {
        [commands addObject:command];
        [actions addObject:[action copy]];
      };
  NSString* title = nil;
  const GURL link = params.link_url;
  if (link.is_valid()) {
    NSString* address = base::SysUTF8ToNSString(link.spec());
    // (Two lines of it show, and a data: address may be a megabyte.)
    title = address.length > 200 ? [address substringToIndex:200] : address;
    const base::WeakPtr<WebContents> web_contents =
        web_contents_->GetWeakPtr();
    add(L(@"Open in new tab"), ^{
      [[VIBrowserController sharedController] openInNewTab:link];
    });
    add(L(@"Open"), ^{
      if (web_contents) {
        web_contents->GetController().LoadURL(
            link, Referrer(), ui::PAGE_TRANSITION_LINK, std::string());
      }
    });
    add(L(@"Copy link"), ^{
      [UIPasteboard generalPasteboard].string = address;
    });
  }
  if (!params.selection_text.empty()) {
    NSString* text = base::SysUTF16ToNSString(params.selection_text);
    add(L(@"Copy"), ^{
      [UIPasteboard generalPasteboard].string = text;
    });
  }
  [[VIBrowserController sharedController]
      showContextMenuAt:CGPointMake(params.x, params.y)
                 ofView:view
                  title:title
               commands:commands
                 chosen:^(NSUInteger index) {
                   void (^action)(void) = [actions objectAtIndex:index];
                   action();
                 }];
}

}  // namespace content
