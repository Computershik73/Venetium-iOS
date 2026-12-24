// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The parts of Venetium's interface over the browser (vi_browser.h): the
// menu, the tab switcher, and the lists and settings it presents.

#ifndef VENETIUM_IOS_SHELL_VI_BROWSER_PARTS_H_
#define VENETIUM_IOS_SHELL_VI_BROWSER_PARTS_H_

#import <UIKit/UIKit.h>

@class VIBrowserController;

// Chrome for Android's menu (vi_browser_menu.mm): a card from the menu
// button (down from it, or up from a toolbar at the bottom), its first row
// Forward, the bookmark star, Share and Reload as icons, then the commands,
// scrolling where the screen is short. A tap beside it closes it.
@interface VIMenu : UIView
+ (void)showInView:(UIView*)view
            anchor:(CGRect)anchor
           browser:(VIBrowserController*)browser;
@end

// The page's own menu, of a long press on a link or on text (Chrome for
// Android's, vi_browser_menu.mm): a card beside the finger, with a title (the
// link's address) over the commands, or none. One at a time; a tap beside it
// closes it, and so does the interface turning.
//
// (Not a UIActionSheet, as it was: on an iPad that is a popover, whose views
// UIKit lays out when it likes, with the finger that called it still down on
// the page.)
@interface VIContextMenu : UIView
// |point| is in |view|, and the card keeps to |area| of it. |chosen| gets the
// index of the command tapped.
+ (void)showInView:(UIView*)view
             point:(CGPoint)point
              area:(CGRect)area
             title:(NSString*)title
          commands:(NSArray*)commands
            chosen:(void (^)(NSUInteger index))chosen;
@end

// The tab switcher (vi_tab_grid.mm): the tabs as a grid of cards, each its
// page's picture, title and a close button, under a bar with a new tab
// button and the number of tabs. Over the whole window.
@interface VITabGrid : UIView
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
// The tabs or their pictures changed.
- (void)reload;
@end

// The lists (vi_browser_lists.mm) and the settings (vi_settings.mm), each
// in a navigation controller to be presented.
UIViewController* VIHistoryList(VIBrowserController* browser);
UIViewController* VIBookmarksList(VIBrowserController* browser);
// The tabs closed lately (Chrome's "Recent tabs").
UIViewController* VIRecentTabsList(VIBrowserController* browser);
UIViewController* VISettings(VIBrowserController* browser);
// Chrome's "Clear browsing data": what to clear, then Clear.
UIViewController* VIClearBrowsingData(VIBrowserController* browser);
// About Venetium: the port, its developer and where it comes from, as
// Venetium for Windows 10 Mobile's.
UIViewController* VIAbout(VIBrowserController* browser);
// Venetium's log, to read or share.
UIViewController* VILog(VIBrowserController* browser);

// The status bar's height over |view|, which iOS 7 runs under it only for
// an app of its own SDK (vi_browser.mm).
CGFloat VIStatusBarInset(UIView* view);

// The lists' look (vi_browser_lists.mm): a table and its cells in the
// theme's colours, and a list in a navigation controller of the theme.
void VIPaintTable(UITableView* table);
void VIPaintCell(UITableViewCell* cell);
UINavigationController* VIInNavigation(UIViewController* root);
// A navigation bar's Done (UIKit's own says it in the system's language,
// not always the interface's).
UIBarButtonItem* VIDoneItem(id target, SEL action);

#endif  // VENETIUM_IOS_SHELL_VI_BROWSER_PARTS_H_
