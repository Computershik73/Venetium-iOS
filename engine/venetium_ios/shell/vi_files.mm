// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_files.h"

#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include <unistd.h>

#include "base/logging.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

// (UIAlertView and UIActionSheet are on every iOS from 5 to 10; what took their
// place is iOS 8's. The player and the menu of apps likewise.)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

// (What is asked of classes whose frameworks are not linked: MPMoviePlayer-
// ViewController, QLPreviewController.)
@interface NSObject (VIAskedByName)
- (instancetype)initWithContentURL:(NSURL*)url;
+ (BOOL)canPreviewItem:(id)item;
@end

namespace {

// /private/var and /var are one place.
NSString* Plain(NSString* path) {
  NSString* plain = path.stringByStandardizingPath;
  return [plain hasPrefix:@"/private/var/"]
             ? [plain substringFromIndex:@"/private".length]
             : plain;
}

BOOL IsFolder(NSString* path) {
  BOOL folder = NO;
  return [[NSFileManager defaultManager] fileExistsAtPath:path
                                              isDirectory:&folder] &&
         folder;
}

void Say(NSString* text) {
  [[VIBrowserController sharedController] showNotice:text];
}

// A framework of the system's that is needed seldom: loaded when it is, not with
// the app (each brings others with it).
Class ClassOf(NSString* name, NSString* framework) {
  Class found = NSClassFromString(name);
  if (!found) {
    dlopen([NSString stringWithFormat:@"/System/Library/Frameworks/"
                                      @"%1$@.framework/%1$@",
                                      framework]
               .fileSystemRepresentation,
           RTLD_LAZY);
    found = NSClassFromString(name);
  }
  return found;
}

BOOL IsOneOf(NSString* path, NSArray* extensions) {
  return [extensions containsObject:path.pathExtension.lowercaseString];
}

NSArray* Films() {
  return @[ @"mp4", @"m4v", @"mov", @"3gp", @"mp3", @"m4a", @"aac", @"wav",
            @"aif", @"aiff", @"caf" ];
}

// What the engine shows and iOS does not.
NSArray* Pages() {
  return @[ @"html", @"htm", @"xhtml", @"mht", @"mhtml", @"svg", @"webp",
            @"avif", @"webm", @"ogg", @"oga", @"ogv", @"opus", @"flac",
            @"json", @"xml" ];
}

// What nothing here shows: iOS's preview takes them, and says only their names.
NSArray* Packed() {
  return @[ @"zip", @"rar", @"7z", @"gz", @"tgz", @"tar", @"bz2", @"xz", @"zst",
            @"deb", @"ipa", @"apk", @"dmg", @"iso", @"exe", @"msi", @"bin",
            @"torrent", @"crdownload" ];
}

}  // namespace

NSString* VIFolderName(NSString* path) {
  NSString* plain = Plain(path);
  if ([plain isEqualToString:Plain([VIStore defaultDownloadFolder])]) {
    return L(@"Downloads");
  }
  NSString* home = @"/var/mobile/";
  return [plain hasPrefix:home] ? [plain substringFromIndex:home.length]
                                : plain;
}

// --- A folder, or a file, chosen --------------------------------------------

@interface VIFolderList : UITableViewController <UIAlertViewDelegate>
// |path|: nil for the usual places. |extensions|: files of these are what is
// chosen, not folders.
- (instancetype)initWithPath:(NSString*)path
                         now:(NSString*)now
                  extensions:(NSArray*)extensions
                      chosen:(void (^)(NSString* path))chosen;
@end

@implementation VIFolderList {
  NSString* _path;
  NSString* _now;
  NSArray* _extensions;
  void (^_chosen)(NSString*);
  // The controller below the first of these lists, where the choice leads back.
  __weak UIViewController* _back;
  // {name, path, folder}.
  NSArray* _items;
}

- (instancetype)initWithPath:(NSString*)path
                         now:(NSString*)now
                  extensions:(NSArray*)extensions
                      chosen:(void (^)(NSString* path))chosen {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    _path = [path copy];
    _now = [Plain(now) copy];
    _extensions = extensions;
    _chosen = [chosen copy];
    self.title = path ? path.lastPathComponent : L(@"Folder");
  }
  return self;
}

- (void)setBack:(UIViewController*)back {
  _back = back;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
  if (_path && !_extensions) {
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:L(@"Choose")
                                         style:UIBarButtonItemStyleDone
                                        target:self
                                        action:@selector(choose)];
    self.navigationItem.rightBarButtonItem.enabled = [self isWritable];
  }
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self reload];
}

- (BOOL)isWritable {
  return access(_path.fileSystemRepresentation, W_OK) == 0;
}

// The usual places: where downloads go by themselves, where file managers and
// other apps keep theirs, what a computer sees over USB, and everything.
- (NSArray*)places {
  NSMutableArray* places = [NSMutableArray array];
  NSArray* paths = @[
    [VIStore defaultDownloadFolder], @"/var/mobile/Documents",
    @"/var/mobile/Media", @"/var/mobile", @"/"
  ];
  NSArray* names = @[
    L(@"Downloads"), L(@"Documents"), L(@"USB storage"),
    L(@"Home folder"), L(@"Whole device")
  ];
  for (NSUInteger i = 0; i < paths.count; ++i) {
    NSString* path = [paths objectAtIndex:i];
    if (i == 0 || (IsFolder(path) &&
                   access(path.fileSystemRepresentation, R_OK) == 0)) {
      [places addObject:@{
        @"name" : [names objectAtIndex:i],
        @"path" : path,
        @"folder" : @YES
      }];
    }
  }
  return places;
}

- (void)reload {
  if (!_path) {
    _items = [self places];
    [self.tableView reloadData];
    return;
  }
  NSMutableArray* folders = [NSMutableArray array];
  NSMutableArray* files = [NSMutableArray array];
  NSArray* names = [[[NSFileManager defaultManager]
      contentsOfDirectoryAtPath:_path
                          error:nil]
      sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
  for (NSString* name in names) {
    if ([name hasPrefix:@"."]) {
      continue;
    }
    NSString* path = [_path stringByAppendingPathComponent:name];
    const BOOL folder = IsFolder(path);
    if (folder) {
      [folders addObject:@{@"name" : name, @"path" : path, @"folder" : @YES}];
    } else if (_extensions && IsOneOf(path, _extensions)) {
      [files addObject:@{@"name" : name, @"path" : path, @"folder" : @NO}];
    }
  }
  _items = [files arrayByAddingObjectsFromArray:folders];
  [self.tableView reloadData];
}

- (BOOL)makesFolders {
  return _path && !_extensions && [self isWritable];
}

- (void)finishWith:(NSString*)path {
  void (^chosen)(NSString*) = _chosen;
  UINavigationController* navigation = self.navigationController;
  if (_back && [navigation.viewControllers containsObject:_back]) {
    [navigation popToViewController:_back animated:YES];
  }
  chosen(path);
}

- (void)choose {
  [self finishWith:_path];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return [self makesFolders] ? 2 : 1;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return section == 0 ? _items.count : 1;
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  return section == 0 && _path ? Plain(_path) : nil;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  if (section != 0) {
    return nil;
  }
  if (!_path) {
    return _extensions ? nil
                       : L(@"A computer connected over USB sees the files "
                           @"in Downloads and in USB storage.");
  }
  if (!_items.count) {
    return _extensions ? L(@"No suitable files here.")
                       : L(@"No folders here.");
  }
  return !_extensions && ![self isWritable]
             ? L(@"Venetium can’t write here. Choose another folder.")
             : nil;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  VIPalette* palette = [VIPalette current];
  UITableViewCell* cell =
      [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                             reuseIdentifier:nil];
  cell.textLabel.font = [UIFont systemFontOfSize:16];
  VIPaintCell(cell);
  if (path.section == 1) {
    cell.textLabel.text = L(@"New folder");
    cell.textLabel.textColor = palette.accent;
    cell.imageView.image = VIIconImage(VIIconPlus, 20, palette.accent);
    return cell;
  }
  NSDictionary* item = [_items objectAtIndex:path.row];
  const BOOL folder = [[item objectForKey:@"folder"] boolValue];
  cell.textLabel.text = [item objectForKey:@"name"];
  cell.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
  cell.imageView.image =
      VIIconImage(folder ? VIIconFolder : VIIconFile, 22, palette.fieldIcon);
  if (_now.length &&
      [Plain([item objectForKey:@"path"]) isEqualToString:_now]) {
    cell.accessoryType = UITableViewCellAccessoryCheckmark;
  } else if (folder) {
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
  }
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (path.section == 1) {
    UIAlertView* alert =
        [[UIAlertView alloc] initWithTitle:L(@"New folder")
                                   message:nil
                                  delegate:self
                         cancelButtonTitle:L(@"Cancel")
                         otherButtonTitles:L(@"Create"), nil];
    alert.alertViewStyle = UIAlertViewStylePlainTextInput;
    [alert show];
    return;
  }
  NSDictionary* item = [_items objectAtIndex:path.row];
  NSString* chosen = [item objectForKey:@"path"];
  if (![[item objectForKey:@"folder"] boolValue]) {
    [self finishWith:chosen];
    return;
  }
  if (!IsFolder(chosen)) {
    // (The downloads' usual folder before the first of them.)
    [[NSFileManager defaultManager] createDirectoryAtPath:chosen
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
  }
  VIFolderList* next = [[VIFolderList alloc] initWithPath:chosen
                                                      now:_now
                                               extensions:_extensions
                                                   chosen:_chosen];
  [next setBack:_back];
  if (!_path) {
    next.title = [item objectForKey:@"name"];
  }
  [self.navigationController pushViewController:next animated:YES];
}

- (void)alertView:(UIAlertView*)alert
    didDismissWithButtonIndex:(NSInteger)button {
  if (button == alert.cancelButtonIndex) {
    return;
  }
  NSString* name = [[alert textFieldAtIndex:0].text
      stringByTrimmingCharactersInSet:[NSCharacterSet
                                          whitespaceAndNewlineCharacterSet]];
  name = [name stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
  if (!name.length || [name hasPrefix:@"."]) {
    return;
  }
  NSString* path = [_path stringByAppendingPathComponent:name];
  if (![[NSFileManager defaultManager] createDirectoryAtPath:path
                                 withIntermediateDirectories:NO
                                                  attributes:nil
                                                       error:nil] &&
      !IsFolder(path)) {
    Say(L(@"Couldn’t create the folder"));
    return;
  }
  [self reload];
}

@end

void VIChooseFolder(UINavigationController* navigation,
                    NSString* now,
                    void (^chosen)(NSString* folder)) {
  VIFolderList* list = [[VIFolderList alloc] initWithPath:nil
                                                      now:now
                                               extensions:nil
                                                   chosen:chosen];
  [list setBack:navigation.topViewController];
  [navigation pushViewController:list animated:YES];
}

void VIChooseFile(UINavigationController* navigation,
                  NSString* title,
                  NSArray* extensions,
                  void (^chosen)(NSString* path)) {
  VIFolderList* list = [[VIFolderList alloc] initWithPath:nil
                                                      now:nil
                                               extensions:extensions
                                                   chosen:chosen];
  list.title = title;
  [list setBack:navigation.topViewController];
  [navigation pushViewController:list animated:YES];
}

// --- A sheet ----------------------------------------------------------------

@interface VISheet : NSObject <UIActionSheetDelegate>
@end

@implementation VISheet {
  void (^_chosen)(NSUInteger);
}

// (A sheet does not hold its delegate.)
static VISheet* g_sheet;

- (void)showIn:(UIView*)view
          rect:(CGRect)rect
         title:(NSString*)title
        titles:(NSArray*)titles
   destructive:(NSUInteger)destructive
        chosen:(void (^)(NSUInteger))chosen {
  g_sheet = self;
  _chosen = [chosen copy];
  UIActionSheet* sheet = [[UIActionSheet alloc] initWithTitle:title
                                                     delegate:self
                                            cancelButtonTitle:nil
                                       destructiveButtonTitle:nil
                                            otherButtonTitles:nil];
  for (NSString* one in titles) {
    [sheet addButtonWithTitle:one];
  }
  if (destructive != NSNotFound) {
    sheet.destructiveButtonIndex = destructive;
  }
  sheet.cancelButtonIndex = [sheet addButtonWithTitle:L(@"Cancel")];
  if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad) {
    [sheet showFromRect:rect inView:view animated:YES];
  } else {
    [sheet showInView:view.window ?: view];
  }
}

// (Once it is gone: what is chosen may show something itself.)
- (void)actionSheet:(UIActionSheet*)sheet
    didDismissWithButtonIndex:(NSInteger)button {
  void (^chosen)(NSUInteger) = _chosen;
  _chosen = nil;
  const BOOL cancelled = button < 0 || button == sheet.cancelButtonIndex;
  if (g_sheet == self) {
    g_sheet = nil;
  }
  if (!cancelled && chosen) {
    chosen(button);
  }
}

@end

void VIShowSheet(NSString* title,
                 NSArray* titles,
                 NSUInteger destructive,
                 UIView* view,
                 CGRect rect,
                 void (^chosen)(NSUInteger index)) {
  [[[VISheet alloc] init] showIn:view
                            rect:rect
                           title:title
                          titles:titles
                     destructive:destructive
                          chosen:chosen];
}

// --- A file shown -----------------------------------------------------------

// What iOS's preview shows, and the menu of apps that take a file.
@interface VIPreview : NSObject <UIDocumentInteractionControllerDelegate>
@property(nonatomic, strong) NSURL* file;
@property(nonatomic, strong) UIDocumentInteractionController* interaction;
@property(nonatomic, strong) UIPopoverController* popover;
+ (VIPreview*)shared;
@end

@implementation VIPreview

@synthesize file = _file;
@synthesize interaction = _interaction;
@synthesize popover = _popover;

+ (VIPreview*)shared {
  static VIPreview* preview = [[VIPreview alloc] init];
  return preview;
}

// (QLPreviewControllerDataSource's.)
- (NSInteger)numberOfPreviewItemsInPreviewController:(id)controller {
  return 1;
}

- (id)previewController:(id)controller previewItemAtIndex:(NSInteger)index {
  return _file;
}

@end

BOOL VIShowFile(NSString* path, UIViewController* controller) {
  NSURL* url = [NSURL fileURLWithPath:path];
  if (IsOneOf(path, Packed())) {
    return NO;
  }
  // (MediaPlayer's goes up to iOS 12: from 13 on making one ends the app.)
  Class screen = IsOneOf(path, Films()) &&
                         kCFCoreFoundationVersionNumber >= 1240.1 /* iOS 9.0 */
                     ? ClassOf(@"AVPlayerViewController", @"AVKit")
                     : nil;
  if (screen) {
    AVPlayer* player = [AVPlayer playerWithURL:url];
    UIViewController* view = [[screen alloc] init];
    [view setValue:player forKey:@"player"];
    [controller presentViewController:view
                             animated:YES
                           completion:^{
                             [player play];
                           }];
    return YES;
  }
  if (IsOneOf(path, Films())) {
    Class player =
        ClassOf(@"MPMoviePlayerViewController", @"MediaPlayer");
    if (player) {
      id view = [[player alloc] initWithContentURL:url];
      [controller presentViewController:view animated:YES completion:nil];
      return YES;
    }
  }
  if (!IsOneOf(path, Pages())) {
    Class preview = ClassOf(@"QLPreviewController", @"QuickLook");
    if ([preview respondsToSelector:@selector(canPreviewItem:)] &&
        [preview canPreviewItem:url]) {
      UIViewController* view = [[preview alloc] init];
      [VIPreview shared].file = url;
      [view setValue:[VIPreview shared] forKey:@"dataSource"];
      [controller presentViewController:view animated:YES completion:nil];
      return YES;
    }
    return NO;
  }
  VIBrowserController* browser = [VIBrowserController sharedController];
  void (^open)(void) = ^{
    [browser openInNewTabAndSelect:url.absoluteString];
  };
  if (browser.presentedViewController) {
    [browser dismissViewControllerAnimated:YES completion:open];
  } else {
    open();
  }
  return YES;
}

namespace {

void OpenInAnotherApp(NSString* path, UIView* view, CGRect rect) {
  VIPreview* preview = [VIPreview shared];
  preview.interaction = [UIDocumentInteractionController
      interactionControllerWithURL:[NSURL fileURLWithPath:path]];
  preview.interaction.delegate = preview;
  if (![preview.interaction presentOpenInMenuFromRect:rect
                                               inView:view
                                             animated:YES]) {
    Say(L(@"No app on this device can open this file"));
  }
}

void Share(NSString* path,
           UIViewController* controller,
           UIView* view,
           CGRect rect) {
  Class activityClass = NSClassFromString(@"UIActivityViewController");
  UIViewController* activity = [[activityClass alloc]
      initWithActivityItems:@[ [NSURL fileURLWithPath:path] ]
      applicationActivities:nil];
  if ([UIDevice currentDevice].userInterfaceIdiom != UIUserInterfaceIdiomPad) {
    [controller presentViewController:activity animated:YES completion:nil];
  } else if ([activity respondsToSelector:@selector
                       (popoverPresentationController)]) {
    activity.modalPresentationStyle = UIModalPresentationPopover;
    activity.popoverPresentationController.sourceView = view;
    activity.popoverPresentationController.sourceRect = rect;
    [controller presentViewController:activity animated:YES completion:nil];
  } else {
    [VIPreview shared].popover =
        [[UIPopoverController alloc] initWithContentViewController:activity];
    [[VIPreview shared].popover
        presentPopoverFromRect:rect
                        inView:view
      permittedArrowDirections:UIPopoverArrowDirectionAny
                      animated:YES];
  }
}

}  // namespace

// --- Among the photos -------------------------------------------------------

@interface VIPhotoSaver : NSObject
@end

@implementation VIPhotoSaver

+ (void)saved:(id)what
    didFinishSavingWithError:(NSError*)error
                 contextInfo:(void*)context {
  if (error) {
    LOG(WARNING) << "vi: the photos took it not: " << error.code;
  }
  Say(error ? L(@"Couldn’t save to Photos")
            : L(@"Saved to Photos"));
}

@end

void VISaveToPhotos(UIImage* image) {
  if (!image) {
    Say(L(@"Couldn’t save to Photos"));
    return;
  }
  UIImageWriteToSavedPhotosAlbum(
      image, [VIPhotoSaver class],
      @selector(saved:didFinishSavingWithError:contextInfo:), nullptr);
}

void VIShowFileActions(NSString* path,
                       NSString* url,
                       UIViewController* controller,
                       UIView* view,
                       CGRect rect,
                       void (^deleting)(void)) {
  NSMutableArray* titles = [NSMutableArray array];
  NSMutableArray* actions = [NSMutableArray array];
  void (^add)(NSString*, void (^)(void)) =
      ^(NSString* title, void (^action)(void)) {
        [titles addObject:title];
        [actions addObject:[action copy]];
      };
  UIApplication* application = [UIApplication sharedApplication];
  if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
    add(L(@"Open in…"), ^{
      OpenInAnotherApp(path, view, rect);
    });
    if (NSClassFromString(@"UIActivityViewController")) {
      add(L(@"Share"), ^{
        Share(path, controller, view, rect);
      });
    }
    if (IsOneOf(path, @[ @"jpg", @"jpeg", @"png", @"gif", @"bmp", @"tif",
                         @"tiff" ])) {
      add(L(@"Save to Photos"), ^{
        VISaveToPhotos([UIImage imageWithContentsOfFile:path]);
      });
    } else if (IsOneOf(path, @[ @"mp4", @"mov", @"m4v", @"3gp" ]) &&
               UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(path)) {
      add(L(@"Save to Photos"), ^{
        UISaveVideoAtPathToSavedPhotosAlbum(
            path, [VIPhotoSaver class],
            @selector(saved:didFinishSavingWithError:contextInfo:), nullptr);
      });
    }
    // (A jailbroken device's file managers: they install packages, unpack
    // archives.)
    NSString* escaped = [path
        stringByAddingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
    NSDictionary* managers = @{
      @"Filza" : [@"filza://view" stringByAppendingString:escaped ?: @""],
      @"iFile" : [@"ifile://" stringByAppendingString:escaped ?: @""],
    };
    for (NSString* name in @[ @"Filza", @"iFile" ]) {
      NSURL* address = [NSURL URLWithString:[managers objectForKey:name]];
      if (address && [application canOpenURL:address]) {
        add([NSString stringWithFormat:L(@"Show in %@"), name], ^{
          [application openURL:address];
        });
      }
    }
  }
  if ([url hasPrefix:@"http"]) {
    add(L(@"Copy link"), ^{
      [UIPasteboard generalPasteboard].string = url;
    });
  }
  const NSUInteger last = titles.count;
  add(L(@"Delete"), deleting);
  VIShowSheet(path.lastPathComponent, titles, last, view, rect,
              ^(NSUInteger index) {
                void (^action)(void) = [actions objectAtIndex:index];
                action();
              });
}

#pragma clang diagnostic pop
