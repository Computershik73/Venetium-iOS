// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_site_icons.h"

#include <stdlib.h>
#include <sys/stat.h>

#include <algorithm>
#include <cstdlib>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/apple/scoped_cftyperef.h"
#include "base/compiler_specific.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/location.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "content/public/browser/web_contents.h"
#include "skia/ext/image_operations.h"
#include "skia/ext/skia_utils_ios.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "ui/gfx/codec/png_codec.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_look.h"

NSString* const VISiteIconsChanged = @"VISiteIconsChanged";

namespace {

// An icon is kept as large as this at the most, in pixels: 48 points of a
// screen of scale 2.
constexpr int kMostPixels = 96;
// A page's own icon is asked for in this size, where it can be had in any.
constexpr int kAskedPixels = 96;
// Larger ones than this are not taken in.
constexpr int kLargestPixels = 512;

// After so many days an icon, or that there is none, is looked at anew; and a
// picture. An icon that was only looked for where most have one is made as old
// as that at once: the page's own takes its place at the next visit.
constexpr NSTimeInterval kIconAge = 14 * 24 * 3600;
constexpr NSTimeInterval kPictureAge = 24 * 3600;

// A site: its host without "www.", "m." or "mobile.", which have the same
// icon. Nil for an address that is none of the web's.
NSString* SiteOf(NSString* url) {
  NSURL* parsed = [NSURL URLWithString:url];
  if (![[parsed.scheme lowercaseString] hasPrefix:@"http"]) {
    return nil;
  }
  NSString* host = [parsed.host lowercaseString];
  for (NSString* prefix in @[ @"www.", @"m.", @"mobile." ]) {
    if ([host hasPrefix:prefix] && host.length > prefix.length + 3) {
      host = [host substringFromIndex:prefix.length];
      break;
    }
  }
  // (It names a file.)
  if (!host.length || host.length > 200 ||
      [host rangeOfString:@"/"].location != NSNotFound ||
      [host hasPrefix:@"."]) {
    return nil;
  }
  return host;
}

NSString* Directory() {
  static NSString* directory = [] {
    const char* documents = getenv("VI_DOCUMENTS");
    NSString* path = documents ? [NSString stringWithUTF8String:documents]
                               : [NSSearchPathForDirectoriesInDomains(
                                     NSDocumentDirectory, NSUserDomainMask, YES)
                                     objectAtIndex:0];
    path = [path stringByAppendingPathComponent:@"sites"];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return path;
  }();
  return directory;
}

NSString* PathOf(NSString* site, NSString* type) {
  return [Directory()
      stringByAppendingPathComponent:[site stringByAppendingString:type]];
}

// So many sites are asked for their icons at a time.
constexpr int kRowsAtOnce = 3;

// How old a file is, in seconds; nullopt if there is none.
std::optional<NSTimeInterval> AgeOf(NSString* path) {
  struct stat info;
  if (stat(path.fileSystemRepresentation, &info) != 0) {
    return std::nullopt;
  }
  return [[NSDate date] timeIntervalSince1970] - info.st_mtime;
}

// (Files are written and deleted one after the other.)
base::SequencedTaskRunner* Files() {
  static base::NoDestructor<scoped_refptr<base::SequencedTaskRunner>> files(
      base::ThreadPool::CreateSequencedTaskRunner(
          {base::MayBlock(), base::TaskPriority::BEST_EFFORT}));
  return files->get();
}

// |age|: how old (s) it is to be from the start.
void WriteSoon(NSString* path,
               std::vector<uint8_t> bytes,
               NSTimeInterval age = 0) {
  Files()->PostTask(FROM_HERE,
                    base::BindOnce(
                        [](const base::FilePath& to, std::vector<uint8_t> what,
                           NSTimeInterval age) {
                          // (Whole or not at all.)
                          const base::FilePath beside = to.AddExtension("new");
                          if (base::WriteFile(beside, what)) {
                            const base::Time then =
                                base::Time::Now() - base::Seconds(age);
                            base::TouchFile(beside, then, then);
                            base::ReplaceFile(beside, to, nullptr);
                          }
                        },
                        base::FilePath(path.fileSystemRepresentation),
                        std::move(bytes), age));
}

UIImage* ImageOf(const SkBitmap& bitmap) {
  base::apple::ScopedCFTypeRef<CGColorSpaceRef> space(
      CGColorSpaceCreateDeviceRGB());
  return skia::SkBitmapToUIImageWithColorSpace(bitmap, 1, space.get());
}

// Of the pictures in one icon's file the smallest that is large enough, else
// the largest; no larger than kMostPixels.
SkBitmap Chosen(const std::vector<SkBitmap>& bitmaps) {
  const SkBitmap* best = nullptr;
  for (const SkBitmap& bitmap : bitmaps) {
    if (bitmap.drawsNothing() || bitmap.width() < 8 || bitmap.height() < 8) {
      continue;
    }
    if (!best || (best->width() < 48 ? bitmap.width() > best->width()
                                     : bitmap.width() >= 48 &&
                                           bitmap.width() < best->width())) {
      best = &bitmap;
    }
  }
  if (!best) {
    return SkBitmap();
  }
  if (std::max(best->width(), best->height()) <= kMostPixels) {
    return *best;
  }
  const float scale =
      static_cast<float>(kMostPixels) / std::max(best->width(), best->height());
  return skia::ImageOperations::Resize(
      *best, skia::ImageOperations::RESIZE_GOOD,
      std::max(1, static_cast<int>(best->width() * scale)),
      std::max(1, static_cast<int>(best->height() * scale)));
}

// An icon that is dark and has nothing behind it, made for a white page: on the
// dark theme's ground it could not be seen.
bool IsDarkOnNothing(UIImage* icon) {
  constexpr int kSide = 16;
  std::vector<uint8_t> pixels(kSide * kSide * 4);
  base::apple::ScopedCFTypeRef<CGColorSpaceRef> space(
      CGColorSpaceCreateDeviceRGB());
  base::apple::ScopedCFTypeRef<CGContextRef> context(CGBitmapContextCreate(
      pixels.data(), kSide, kSide, 8, kSide * 4, space.get(),
      static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedLast)));
  if (!context) {
    return false;
  }
  CGContextDrawImage(context.get(), CGRectMake(0, 0, kSide, kSide),
                     icon.CGImage);
  int seen = 0;
  int light = 0;
  for (size_t i = 0; i < pixels.size(); i += 4) {
    if (pixels[i + 3] >= 128) {
      ++seen;
      light += (2 * pixels[i] + 5 * pixels[i + 1] + pixels[i + 2]) / 8;
    }
  }
  return seen > 0 && seen < kSide * kSide * 9 / 10 && light < 70 * seen;
}

// |icon| on a light plate, |size| points large.
UIImage* OnPlate(UIImage* icon, CGFloat size) {
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0);
  [VIRGB(0xe8e8e8) setFill];
  const CGRect plate = CGRectMake(0, 0, size, size);
  [[UIBezierPath bezierPathWithRoundedRect:plate cornerRadius:size / 6] fill];
  [icon drawInRect:CGRectInset(plate, round(size / 10), round(size / 10))];
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return image;
}

// Where in |picture|, a page's, the part for its tile begins, from 0 (its top)
// on, in the picture's widths: |part| is that part's height in them. It is the
// top unless there is next to nothing in it (a place for an advertisement that
// did not come, over the page's head); then the first part below that has
// something to show.
CGFloat BeginningOfPart(UIImage* picture, CGFloat part) {
  constexpr int kAcross = 48;
  const int down =
      static_cast<int>(kAcross * picture.size.height / picture.size.width);
  const int rows = static_cast<int>(kAcross * part);
  if (down <= rows || down > 16 * kAcross) {
    return 0;
  }
  std::vector<uint8_t> grey(kAcross * down);
  base::apple::ScopedCFTypeRef<CGColorSpaceRef> space(
      CGColorSpaceCreateDeviceGray());
  base::apple::ScopedCFTypeRef<CGContextRef> context(
      CGBitmapContextCreate(grey.data(), kAcross, down, 8, kAcross, space.get(),
                            static_cast<CGBitmapInfo>(kCGImageAlphaNone)));
  if (!context) {
    return 0;
  }
  CGContextSetInterpolationQuality(context.get(), kCGInterpolationMedium);
  CGContextDrawImage(context.get(), CGRectMake(0, 0, kAcross, down),
                     picture.CGImage);
  // How much there is in the rows above each: the differences between
  // neighbours that one would see.
  constexpr int kSeen = 12;
  std::vector<int> above(down + 1, 0);
  for (int y = 0; y < down; ++y) {
    int row = 0;
    for (int x = 1; x < kAcross; ++x) {
      const int here = grey[y * kAcross + x];
      row += std::abs(here - grey[y * kAcross + x - 1]) > kSeen;
      row += y > 0 && std::abs(here - grey[(y - 1) * kAcross + x]) > kSeen;
    }
    above[y + 1] = above[y] + row;
  }
  int most = 0;
  for (int y = 0; y + rows <= down; ++y) {
    most = std::max(most, above[y + rows] - above[y]);
  }
  if (above[rows] * 3 >= most) {
    return 0;
  }
  int y = 0;
  while (y + rows < down && (above[y + rows] - above[y]) * 5 < most * 4) {
    ++y;
  }
  return static_cast<CGFloat>(y) / kAcross;
}

}  // namespace

@implementation VISiteIcons {
  NSCache* _icons;
  NSCache* _pictures;
  // Sites without one, as far as their files say; asked again in the next run.
  NSMutableSet* _withoutIcon;
  NSMutableSet* _withoutPicture;
  // Sites whose pages were asked in this run, and those looked at without one.
  NSMutableSet* _asked;
  NSMutableSet* _guessed;
  // Of fetchIconsOfSites: those of its fetches that are under way.
  NSMutableSet* _rows;
}

+ (VISiteIcons*)sharedIcons {
  static VISiteIcons* icons = [[VISiteIcons alloc] init];
  return icons;
}

- (instancetype)init {
  if ((self = [super init])) {
    _icons = [[NSCache alloc] init];
    _icons.countLimit = 60;
    _pictures = [[NSCache alloc] init];
    _pictures.countLimit = 12;
    _withoutIcon = [NSMutableSet set];
    _withoutPicture = [NSMutableSet set];
    _asked = [NSMutableSet set];
    _guessed = [NSMutableSet set];
    _rows = [NSMutableSet set];
  }
  return self;
}

- (UIImage*)imageOf:(NSString*)url
               type:(NSString*)type
              cache:(NSCache*)cache
            without:(NSMutableSet*)without {
  NSString* site = SiteOf(url);
  if (!site || [without containsObject:site]) {
    return nil;
  }
  UIImage* image = [cache objectForKey:site];
  if (!image) {
    // (Written here by ourselves; an empty file: the site has none.)
    image = [UIImage imageWithContentsOfFile:PathOf(site, type)];
    if (image) {
      [cache setObject:image forKey:site];
    } else {
      [without addObject:site];
    }
  }
  return image;
}

- (UIImage*)iconOf:(NSString*)url {
  return [self imageOf:url type:@".png" cache:_icons without:_withoutIcon];
}

- (UIImage*)pictureOf:(NSString*)url {
  return [self imageOf:url
                  type:@".jpg"
                 cache:_pictures
               without:_withoutPicture];
}

- (UIImage*)iconOf:(NSString*)url size:(CGFloat)size {
  UIImage* icon = [self iconOf:url];
  if (!icon) {
    return VIIconImage(VIIconGlobe, size, [VIPalette current].fieldIcon);
  }
  const BOOL dark = [VIPalette current].dark;
  NSString* key = [NSString
      stringWithFormat:@"%@ %.0f%@", SiteOf(url), size, dark ? @" dark" : @""];
  UIImage* sized = [_icons objectForKey:key];
  if (!sized) {
    sized = dark && IsDarkOnNothing(icon) ? OnPlate(icon, size)
                                          : VIImageOfSize(icon, size);
    [_icons setObject:sized forKey:key];
  }
  return sized;
}

- (BOOL)wantsIconOf:(NSString*)url {
  NSString* site = SiteOf(url);
  if (!site || [_asked containsObject:site]) {
    return NO;
  }
  const std::optional<NSTimeInterval> age = AgeOf(PathOf(site, @".png"));
  return !age || *age > kIconAge;
}

- (BOOL)wantsPictureOf:(NSString*)url {
  NSString* site = SiteOf(url);
  if (!site) {
    return NO;
  }
  const std::optional<NSTimeInterval> age = AgeOf(PathOf(site, @".jpg"));
  return !age || *age > kPictureAge;
}

- (void)changed {
  [[NSNotificationCenter defaultCenter] postNotificationName:VISiteIconsChanged
                                                      object:self];
}

- (void)keepIcon:(const SkBitmap&)bitmap
          ofSite:(NSString*)site
           guess:(BOOL)guess {
  UIImage* image = ImageOf(bitmap);
  std::optional<std::vector<uint8_t>> png =
      gfx::PNGCodec::EncodeBGRASkBitmap(bitmap, /*discard_transparency=*/false);
  if (!image || !png) {
    return;
  }
  // (Those of other sizes too.)
  [_icons removeAllObjects];
  [_icons setObject:image forKey:site];
  [_withoutIcon removeObject:site];
  WriteSoon(PathOf(site, @".png"), std::move(*png), guess ? kIconAge : 0);
  [self changed];
}

- (void)fetchIconOf:(NSString*)url
         candidates:(const std::vector<GURL>&)candidates
            through:(content::WebContents*)contents {
  NSString* site = SiteOf(url);
  if (site && contents) {
    [_asked addObject:site];
    [self fetchIconOfSite:site
               candidates:candidates
                       at:0
                    guess:NO
                  through:contents->GetWeakPtr()
                     then:nil];
  }
}

- (void)fetchIconOfSite:(NSString*)site
             candidates:(std::vector<GURL>)candidates
                     at:(size_t)index
                  guess:(BOOL)guess
                through:(base::WeakPtr<content::WebContents>)contents
                   then:(void (^)(void))then {
  if (!contents || index >= candidates.size()) {
    // (None of them: so says an empty file, for the time an icon is kept. A
    // page that went away meanwhile says nothing.)
    if (contents && !candidates.empty() && ![self hasIconOfSite:site]) {
      WriteSoon(PathOf(site, @".png"), {}, guess ? kIconAge : 0);
    }
    if (then) {
      then();
    }
    return;
  }
  const GURL url = candidates[index];
  __weak VISiteIcons* weakSelf = self;
  contents->DownloadImage(url, /*is_favicon=*/true,
                          gfx::Size(kAskedPixels, kAskedPixels), kLargestPixels,
                          /*bypass_cache=*/false,
                          base::BindOnce(^(int, int, const GURL&,
                                           const std::vector<SkBitmap>& bitmaps,
                                           const std::vector<gfx::Size>&) {
                            VISiteIcons* icons = weakSelf;
                            const SkBitmap chosen = Chosen(bitmaps);
                            if (!chosen.drawsNothing()) {
                              [icons keepIcon:chosen ofSite:site guess:guess];
                              if (then) {
                                then();
                              }
                              return;
                            }
                            [icons fetchIconOfSite:site
                                        candidates:candidates
                                                at:index + 1
                                             guess:guess
                                           through:contents
                                              then:then];
                          }));
}

- (BOOL)hasIconOfSite:(NSString*)site {
  return [_icons objectForKey:site] != nil ||
         (![_withoutIcon containsObject:site] &&
          AgeOf(PathOf(site, @".png")).has_value());
}

- (NSString*)firstToGuess:(NSArray*)urls {
  for (NSString* url in urls) {
    NSString* site = SiteOf(url);
    if (site && ![_asked containsObject:site] && ![_rows containsObject:site] &&
        ![_guessed containsObject:site]) {
      const std::optional<NSTimeInterval> age = AgeOf(PathOf(site, @".png"));
      if (!age || *age > 2 * kIconAge) {
        return url;
      }
    }
  }
  return nil;
}

- (BOOL)wantsIconsOfSites:(NSArray*)urls {
  return [self firstToGuess:urls] != nil;
}

- (void)fetchIconsOfSites:(NSArray*)urls
                  through:(content::WebContents*)contents {
  while (contents && _rows.count < kRowsAtOnce) {
    NSString* url = [self firstToGuess:urls];
    if (!url) {
      return;
    }
    NSString* site = SiteOf(url);
    [_rows addObject:site];
    // (Where iOS looks for a home screen's icon, and where browsers have looked
    // since 1999. By https: the few that have it by http only do without.)
    const GURL page(base::SysNSStringToUTF8(url));
    GURL::Replacements https;
    https.SetSchemeStr("https");
    const GURL root = page.ReplaceComponents(https).GetWithEmptyPath();
    base::WeakPtr<content::WebContents> weak = contents->GetWeakPtr();
    void (^goOn)(void) = ^{
      if ([self->_rows containsObject:site]) {
        [self->_rows removeObject:site];
        [self->_guessed addObject:site];
        [self fetchIconsOfSites:urls through:weak.get()];
      }
    };
    // (No answer comes from a page that was frozen meanwhile.)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), goOn);
    [self fetchIconOfSite:site
               candidates:{root.Resolve("/apple-touch-icon.png"),
                           root.Resolve("/favicon.ico")}
                       at:0
                    guess:YES
                  through:weak
                     then:goOn];
  }
}

- (void)forgetPictures {
  [_pictures removeAllObjects];
}

- (void)keepPicture:(UIImage*)picture
                 of:(NSString*)url
         forNowOnly:(BOOL)forNow {
  NSString* site = SiteOf(url);
  const CGSize size = picture.size;
  if (!site || size.width < 100 || size.height < 60) {
    return;
  }
  // The page's top, 3 to 2, or what is below it if that is empty.
  const CGFloat width = MIN(size.width * picture.scale, 440);
  const CGSize kept = CGSizeMake(width, round(width * 2 / 3));
  const CGFloat top = round(width * BeginningOfPart(picture, 2.0 / 3));
  UIGraphicsBeginImageContextWithOptions(kept, YES, 1);
  [[UIColor whiteColor] setFill];
  UIRectFill(CGRectMake(0, 0, kept.width, kept.height));
  [picture
      drawInRect:CGRectMake(0, -top, width, size.height * width / size.width)];
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  NSData* jpeg = UIImageJPEGRepresentation(image, 0.7);
  if (!jpeg) {
    return;
  }
  [_pictures setObject:image forKey:site];
  [_withoutPicture removeObject:site];
  const uint8_t* bytes = static_cast<const uint8_t*>(jpeg.bytes);
  WriteSoon(PathOf(site, @".jpg"),
            std::vector<uint8_t>(bytes, UNSAFE_TODO(bytes + jpeg.length)),
            forNow ? kPictureAge : 0);
  [self changed];
}

- (void)clear {
  [_icons removeAllObjects];
  [_pictures removeAllObjects];
  [_withoutIcon removeAllObjects];
  [_withoutPicture removeAllObjects];
  [_asked removeAllObjects];
  [_guessed removeAllObjects];
  // (Now, and once more after what is still to be written.)
  void (^remove)(void) = ^{
    NSFileManager* files = [[NSFileManager alloc] init];
    for (NSString* name in [files contentsOfDirectoryAtPath:Directory()
                                                      error:nil]) {
      [files removeItemAtPath:[Directory() stringByAppendingPathComponent:name]
                        error:nil];
    }
  };
  remove();
  Files()->PostTask(FROM_HERE, base::BindOnce(remove));
  [self changed];
}

@end
