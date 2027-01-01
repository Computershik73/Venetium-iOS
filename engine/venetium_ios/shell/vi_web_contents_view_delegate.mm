// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The page's context menu (a long press on a link or on text), in place of
// content_shell's shell_web_contents_view_delegate_ios.mm, whose menu is a
// UIContextMenuInteraction (iOS 13). Here it is the interface's own
// (VIContextMenu), as the menu of the toolbar is.

#include "content/shell/browser/shell_web_contents_view_delegate.h"

#import <UIKit/UIKit.h>

#include <vector>

#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/browser/shell_web_contents_view_delegate_creator.h"
#include "content/shell/common/shell_switches.h"

#include "content/public/browser/render_frame_host.h"
#include "skia/ext/skia_utils_ios.h"
#include "third_party/blink/public/common/context_menu_data/context_menu_data.h"
#include "third_party/blink/public/common/context_menu_data/edit_flags.h"
#include "third_party/blink/public/mojom/context_menu/context_menu.mojom.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "ui/gfx/geometry/size.h"

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_downloads.h"
#import "venetium_ios/shell/vi_extensions_ui.h"
#import "venetium_ios/shell/vi_files.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

// A picture of a page's among the device's photos: as the engine decodes it (iOS
// knows no WebP before 14, and no AVIF), and so in one of the kinds iOS has.
void SaveImageToPhotos(content::WebContents* contents,
                       const content::GlobalRenderFrameHostId& frame,
                       const GURL& url) {
  contents->DownloadImageInFrame(
      frame, url, /*is_favicon=*/false, /*preferred_size=*/gfx::Size(),
      /*max_bitmap_size=*/0, /*bypass_cache=*/false,
      base::BindOnce([](int id, int http_status, const GURL& image_url,
                        const std::vector<SkBitmap>& bitmaps,
                        const std::vector<gfx::Size>& sizes) {
        UIImage* image = nil;
        if (!bitmaps.empty() && !bitmaps[0].drawsNothing()) {
          CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
          image = skia::SkBitmapToUIImageWithColorSpace(bitmaps[0], 1, space);
          CGColorSpaceRelease(space);
        }
        VISaveToPhotos(image);
      }));
}

}  // namespace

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
    if (link.SchemeIsHTTPOrHTTPS()) {
      add(L(@"Download link"), ^{
        if (web_contents) {
          venetium::StartDownload(web_contents.get(), link);
        }
      });
    }
  }
  if (params.media_type == blink::mojom::ContextMenuDataMediaType::kImage &&
      params.has_image_contents && params.src_url.is_valid()) {
    const GURL image = params.src_url;
    const base::WeakPtr<WebContents> web_contents =
        web_contents_->GetWeakPtr();
    const GlobalRenderFrameHostId frame = render_frame_host.GetGlobalId();
    if (image.SchemeIsHTTPOrHTTPS()) {
      if (!title) {
        title = base::SysUTF8ToNSString(image.spec());
      }
      add(L(@"Open image in new tab"), ^{
        [[VIBrowserController sharedController] openInNewTab:image];
      });
      add(L(@"Download image"), ^{
        if (web_contents) {
          venetium::StartDownload(web_contents.get(), image);
        }
      });
    }
    add(L(@"Save image to Photos"), ^{
      if (web_contents) {
        SaveImageToPhotos(web_contents.get(), frame, image);
      }
    });
  }
  // (In a field what iOS's own menu has, which does not come up over a page.)
  const int edits = params.is_editable ? params.edit_flags : blink::kCanDoNone;
  const base::WeakPtr<WebContents> edited = web_contents_->GetWeakPtr();
  if (!params.selection_text.empty()) {
    if (edits & blink::kCanCut) {
      add(L(@"Cut"), ^{
        if (edited) {
          edited->Cut();
        }
      });
    }
    NSString* text = base::SysUTF16ToNSString(params.selection_text);
    add(L(@"Copy"), ^{
      [UIPasteboard generalPasteboard].string = text;
    });
  }
  if ((edits & blink::kCanPaste) &&
      [UIPasteboard generalPasteboard].string.length) {
    add(L(@"Paste"), ^{
      if (edited) {
        edited->Paste();
      }
    });
  }
  if (edits & blink::kCanSelectAll) {
    add(L(@"Select all"), ^{
      if (edited) {
        edited->SelectAll();
      }
    });
  }
  VIAddExtensionsCommands(web_contents_, params, view, add);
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
