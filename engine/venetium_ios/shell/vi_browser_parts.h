// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The parts of Venetium's interface over the browser (vi_browser.h): the
// menu, the tab switcher, and the lists and settings it presents.

#ifndef VENETIUM_IOS_SHELL_VI_BROWSER_PARTS_H_
#define VENETIUM_IOS_SHELL_VI_BROWSER_PARTS_H_

#import <UIKit/UIKit.h>

@class VIBrowserController;
@class VIPage;

// A box with a shadow, and an arrow out of its top (or its bottom) to what it
// belongs to, if it has one. What is in it is put into |inside|.
@interface VICard : UIView
@property(nonatomic, readonly, strong) UIView* inside;
// |box| in the view's superview; the arrow's point |at| there, over the box or
// under it (not a number: none).
- (void)placeBox:(CGRect)box arrowAt:(CGPoint)at;
@end

// The menu (vi_browser_menu.mm), as Chrome for iOS's on iOS 6: a card that points
// to the menu's button (down from it, or up from a toolbar at the bottom), a
// phone's with what its toolbar has no room for as icons in a first row, then
// the commands, scrolling where the screen is short. A tap beside it closes it.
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

// The new tab page (vi_new_tab_page.mm): the sites visited most, the tabs closed
// lately, the bookmarks and the history.
@interface VINewTabPage : UIView
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
// What it shows may have changed (or the theme, or the language).
- (void)reload;
// It is not shown: nothing is kept of what reload makes again.
- (void)giveBack;
// 0: the sites visited most, 1: the bookmarks, 2: the history.
- (void)showPanel:(int)panel;
// Asks for the address of a site to put on it (|wrong|: what was typed before
// that is none), and puts one there.
- (void)askForSite:(NSString*)wrong;
- (void)pinText:(NSString*)text;
@end

// The tabs over the toolbar of a window wide enough for them (vi_tab_strip.mm):
// kVITabStripHeight high.
@interface VITabStrip : UIView
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
// There are other tabs, or another is in front; and: what one says of itself
// has changed.
- (void)reload;
- (void)refresh;
@end

// The tab switcher of the others (vi_tab_stack.mm): the tabs as cards over each
// other, over the whole window.
@interface VITabStack : UIView
- (instancetype)initWithBrowser:(VIBrowserController*)browser;
// The tabs or their pictures changed.
- (void)reload;
@end

// The keys over the keyboard as an address is typed (vi_keyboard_row.mm), for
// |field|: what addresses are made of and a keyboard with a space bar has not at
// hand. |typed| is called after each.
UIView* VIKeyboardRow(UITextField* field, void (^typed)(void));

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
// The files downloaded, and those that come in (vi_downloads_ui.mm).
UIViewController* VIDownloadsListOf(VIBrowserController* browser);

// The status bar's height over |view|, which iOS 7 runs under it only for
// an app of its own SDK (vi_browser.mm).
CGFloat VIStatusBarInset(UIView* view);

// The lists' look (vi_browser_lists.mm): a table and its cells in the
// theme's colours, and a list in a navigation controller of the theme.
void VIPaintTable(UITableView* table);
// A cell of a list whose words keep their distance from its edges (VIListCell).
UITableViewCell* VINewCell(UITableViewCellStyle style);
void VIPaintCell(UITableViewCell* cell);
// A page's row: its site's icon, its title and its address. And the history as
// {title: a day, pages}, newest first.
void VIPaintPageCell(UITableViewCell* cell, VIPage* page);
NSArray* VIHistoryByDays();
UINavigationController* VIInNavigation(UIViewController* root);
// A navigation bar's Done (UIKit's own says it in the system's language,
// not always the interface's).
UIBarButtonItem* VIDoneItem(id target, SEL action);

#endif  // VENETIUM_IOS_SHELL_VI_BROWSER_PARTS_H_
