// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The sites' icons and pictures of their pages, for the new tab page, the tabs
// and the lists. One of each a site, in files beside the history (VI_DOCUMENTS,
// "sites"); they go with it when it is cleared. The engine fetches the icons
// and decodes them (content::WebContents::DownloadImage), not iOS: what a site
// sends is not for the decoders of 2012. Everything on the main thread.

#ifndef VENETIUM_IOS_SHELL_VI_SITE_ICONS_H_
#define VENETIUM_IOS_SHELL_VI_SITE_ICONS_H_

#import <UIKit/UIKit.h>

#include <vector>

class GURL;

namespace content {
class WebContents;
}

// Posted (on the main thread) when an icon or a picture came in.
extern NSString* const VISiteIconsChanged;

@interface VISiteIcons : NSObject

+ (VISiteIcons*)sharedIcons;

// The icon of |url|'s site, up to 96 pixels square, and the picture of the page
// of it that was left last, 3 to 2 (both nil where there is none).
- (UIImage*)iconOf:(NSString*)url;
- (UIImage*)pictureOf:(NSString*)url;
// The icon in |size| points; else |icon|'s own drawing (a globe).
- (UIImage*)iconOf:(NSString*)url size:(CGFloat)size;

// Whether there is no icon of its site yet, or an old one, and none was asked
// for lately.
- (BOOL)wantsIconOf:(NSString*)url;
// The same of a picture.
- (BOOL)wantsPictureOf:(NSString*)url;

// Has |contents|'s page fetch the first of |candidates| (the best first) that
// there is.
- (void)fetchIconOf:(NSString*)url
         candidates:(const std::vector<GURL>&)candidates
            through:(content::WebContents*)contents;
// For sites visited before there were icons here: asked where most have one, a
// few sites at a time. (Until the site is visited again: a page knows better.)
- (BOOL)wantsIconsOfSites:(NSArray*)urls;
- (void)fetchIconsOfSites:(NSArray*)urls through:(content::WebContents*)contents;

// |forNow|: until there is a better one.
- (void)keepPicture:(UIImage*)picture of:(NSString*)url forNowOnly:(BOOL)forNow;
// The pictures in memory (their files stay).
- (void)forgetPictures;

// With the history.
- (void)clear;

@end

#endif  // VENETIUM_IOS_SHELL_VI_SITE_ICONS_H_
