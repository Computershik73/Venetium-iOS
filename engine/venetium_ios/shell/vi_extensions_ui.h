// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The interface of Chrome's extensions (extensions/vi_extensions.h): their list,
// their popups, the question before one is installed, the store's bar. Nothing of
// them is in the toolbar: the menu leads to the list, and has a row of its own for
// each one that the user pins there.

#ifndef VENETIUM_IOS_SHELL_VI_EXTENSIONS_UI_H_
#define VENETIUM_IOS_SHELL_VI_EXTENSIONS_UI_H_

#import <UIKit/UIKit.h>

namespace content {
struct ContextMenuParams;
class WebContents;
}

@class VITab;

// Whether this Venetium has extensions at all: the rows that lead to them are
// there only then.
BOOL VIHasExtensions();
// The engine's profile is there: the engine gets to know the interface.
void VIStartExtensions();

// --- From the browser -------------------------------------------------------

typedef NS_ENUM(NSInteger, VIExtensionsTabEvent) {
  VIExtensionsTabOpened,
  VIExtensionsTabSelected,
  VIExtensionsTabClosing,
};
void VITellExtensionsOfTab(VIExtensionsTabEvent event,
                           content::WebContents* contents);

// The tab in front shows another page, or none: the bar that offers to install
// an extension comes on its page in the Chrome Web Store, and goes with it.
void VIShowStoreBarFor(VITab* tab);

// What extensions have for the menu of a long press, by |add| (a command, and what
// it does). |view|: the page's.
void VIAddExtensionsCommands(content::WebContents* contents,
                             const content::ContextMenuParams& params,
                             UIView* view,
                             void (^add)(NSString* command,
                                         void (^action)(void)));

// A computer's test (performCommand:): whether |name| is one of these.
BOOL VIPerformExtensionsCommand(NSString* name);

// --- The menu's rows --------------------------------------------------------

@interface VIExtensionRow : NSObject
@property(nonatomic, readonly, copy) NSString* extensionId;
@property(nonatomic, readonly, copy) NSString* title;
@property(nonatomic, readonly, strong) UIImage* icon;
@property(nonatomic, readonly, assign) BOOL enabled;
// 0: it has no badge now.
@property(nonatomic, readonly, assign) CGFloat badgeWidth;
- (UIView*)badgeView;
@end

// Those pinned, as they are for the tab in front.
NSArray* VIPinnedExtensionRows();
// As a tap on its button in Chrome: its popup, or what it does by itself.
void VIPressExtension(NSString* name);
void VIClosePopup();

// --- The list ---------------------------------------------------------------

// |own|: presented by itself, with a way to close it; else within the settings.
UIViewController* VIExtensionsList(BOOL own);
// What there is to say of one, and to do with it.
UIViewController* VIExtensionPage(NSString* name, BOOL own);
// How many are on, for the settings' row.
NSString* VIExtensionsCountText();

#endif  // VENETIUM_IOS_SHELL_VI_EXTENSIONS_UI_H_
