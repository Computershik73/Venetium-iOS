// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The device's files, as far as a browser has to do with them: a folder chosen
// (where downloads go), a file chosen (passwords to read in), and what becomes of
// a file that was downloaded: shown, given to another app, put among the
// photos. iOS 5 to 10 have no "Files" for any of it.

#ifndef VENETIUM_IOS_SHELL_VI_FILES_H_
#define VENETIUM_IOS_SHELL_VI_FILES_H_

#import <UIKit/UIKit.h>

// A folder of the device: the usual places first, then what is in each. Pushed
// onto |navigation|, and off it when one is chosen. |now|: the present choice.
void VIChooseFolder(UINavigationController* navigation,
                    NSString* now,
                    void (^chosen)(NSString* folder));

// The same for a file with one of |extensions| (without the dot), from the
// downloads' folder on.
void VIChooseFile(UINavigationController* navigation,
                  NSString* title,
                  NSArray* extensions,
                  void (^chosen)(NSString* path));

// A folder as one says it: "Downloads", or its path from /var/mobile on.
NSString* VIFolderName(NSString* path);

// |path| shown over |controller|: by iOS's own preview (pictures, PDF, Office's,
// texts), its player (films, music), or the engine in a new tab, which closes
// |controller|'s list (web pages, WebP, SVG, WebM). NO if none of them can.
BOOL VIShowFile(NSString* path, UIViewController* controller);

// What else can be done with it, as a sheet: Open in, Share, to the photos, in
// Filza or iFile, Copy link (of |url|), Delete (which calls |deleting|: the file
// is the caller's to delete).
void VIShowFileActions(NSString* path,
                       NSString* url,
                       UIViewController* controller,
                       UIView* view,
                       CGRect rect,
                       void (^deleting)(void));

// A sheet of |titles| over |controller|, the one at |destructive| (NSNotFound:
// none) in red; |chosen| gets the index of the one tapped, or nothing. On an iPad
// it points to |rect| of |view|.
void VIShowSheet(NSString* title,
                 NSArray* titles,
                 NSUInteger destructive,
                 UIView* view,
                 CGRect rect,
                 void (^chosen)(NSUInteger index));

// |image| to the device's photos, with a word of how it went.
void VISaveToPhotos(UIImage* image);

#endif  // VENETIUM_IOS_SHELL_VI_FILES_H_
