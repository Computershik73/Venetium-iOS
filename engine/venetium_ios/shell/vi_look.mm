// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_look.h"

#include <dlfcn.h>

#import "venetium_ios/shell/vi_icons.h"

namespace {

using DrawBlock = void (^)(CGContextRef context, VIPalette* palette);

// |name|'s image for the theme, drawn when it is asked for first.
UIImage* Drawn(NSString* name, CGSize size, UIEdgeInsets caps, DrawBlock draw) {
  static NSMutableDictionary* images = [[NSMutableDictionary alloc] init];
  VIPalette* palette = [VIPalette current];
  NSString* key = palette.dark ? [name stringByAppendingString:@" dark"] : name;
  if (VIFlatLook()) {
    key = [key stringByAppendingString:@" flat"];
  }
  if (UIImage* image = [images objectForKey:key]) {
    return image;
  }
  UIGraphicsBeginImageContextWithOptions(size, NO, 0);
  draw(UIGraphicsGetCurrentContext(), palette);
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  if (!UIEdgeInsetsEqualToEdgeInsets(caps, UIEdgeInsetsZero)) {
    image = [image resizableImageWithCapInsets:caps];
  }
  [images setObject:image forKey:key];
  return image;
}

void FillGradient(CGContextRef context,
                  CGRect rect,
                  UIColor* top,
                  UIColor* bottom) {
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGFloat components[8];
  [top getRed:&components[0]
        green:&components[1]
         blue:&components[2]
        alpha:&components[3]];
  [bottom getRed:&components[4]
           green:&components[5]
            blue:&components[6]
           alpha:&components[7]];
  CGGradientRef gradient =
      CGGradientCreateWithColorComponents(space, components, nullptr, 2);
  CGContextSaveGState(context);
  CGContextClipToRect(context, rect);
  CGContextDrawLinearGradient(
      context, gradient, CGPointMake(0, CGRectGetMinY(rect)),
      CGPointMake(0, CGRectGetMaxY(rect)),
      kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
  CGContextRestoreGState(context);
  CGGradientRelease(gradient);
  CGColorSpaceRelease(space);
}

void Fill(UIColor* color, CGRect rect) {
  [color setFill];
  UIRectFillUsingBlendMode(rect, kCGBlendModeNormal);
}

// A tab's outline, |width| wide, its top at 0 and its feet at |height|.
UIBezierPath* TabPath(CGFloat width, CGFloat height) {
  UIBezierPath* path = [UIBezierPath bezierPath];
  if (VIFlatLook()) {
    // (Straight sides, the upper corners hardly rounded.)
    [path moveToPoint:CGPointMake(0, height)];
    [path addLineToPoint:CGPointMake(14.2, 1.6)];
    [path addQuadCurveToPoint:CGPointMake(17, 0)
                 controlPoint:CGPointMake(15, 0)];
    [path addLineToPoint:CGPointMake(width - 17, 0)];
    [path addQuadCurveToPoint:CGPointMake(width - 14.2, 1.6)
                 controlPoint:CGPointMake(width - 15, 0)];
    [path addLineToPoint:CGPointMake(width, height)];
    return path;
  }
  [path moveToPoint:CGPointMake(0, height)];
  [path addCurveToPoint:CGPointMake(3.2, height - 3)
          controlPoint1:CGPointMake(1.7, height)
          controlPoint2:CGPointMake(2.4, height - 1)];
  [path addLineToPoint:CGPointMake(11.4, 6.4)];
  [path addCurveToPoint:CGPointMake(kVITabSlant, 0)
          controlPoint1:CGPointMake(13.2, 1.9)
          controlPoint2:CGPointMake(15.4, 0)];
  [path addLineToPoint:CGPointMake(width - kVITabSlant, 0)];
  [path addCurveToPoint:CGPointMake(width - 11.4, 6.4)
          controlPoint1:CGPointMake(width - 15.4, 0)
          controlPoint2:CGPointMake(width - 13.2, 1.9)];
  [path addLineToPoint:CGPointMake(width - 3.2, height - 3)];
  [path addCurveToPoint:CGPointMake(width, height)
          controlPoint1:CGPointMake(width - 2.4, height - 1)
          controlPoint2:CGPointMake(width - 1.7, height)];
  return path;
}

// (A box of the field's kind: its edge darker above than below, then what is
// inside.)
void DrawBox(CGContextRef context,
             CGRect rect,
             CGFloat radius,
             UIColor* edgeTop,
             UIColor* edgeBottom,
             UIColor* top,
             UIColor* bottom) {
  const CGFloat line = VIHairline();
  CGContextSaveGState(context);
  [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius] addClip];
  FillGradient(context, rect, edgeTop, edgeBottom);
  CGContextRestoreGState(context);
  const CGRect inside = CGRectInset(rect, line, line);
  CGContextSaveGState(context);
  [[UIBezierPath bezierPathWithRoundedRect:inside
                              cornerRadius:radius - line] addClip];
  FillGradient(context, inside, top, bottom);
  CGContextRestoreGState(context);
}

}  // namespace

namespace {
BOOL g_as_phone = NO;
}  // namespace

BOOL VIIsPad() {
  return !g_as_phone &&
         [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

void VILookAsPhone(BOOL phone) {
  g_as_phone = phone;
}

// (Its own word for it, where there is one to ask: iOS 7 and later keep the
// look of iOS 6 for an app linked for an SDK before 7, as Venetium is.)
@interface UISwitch (VIOnOff) <VIOnOff>
@end

// Chrome 40's: a thin bar with a round handle over it, in the accent's colour when
// it is on.
@interface VIFlatSwitch : UIControl <VIOnOff>
@end

@implementation VIFlatSwitch {
  UIView* _track;
  UIView* _knob;
}

@synthesize on = _on;

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:CGRectMake(0, 0, 44, 32)])) {
    _track = [[UIView alloc] initWithFrame:CGRectMake(4, 9, 36, 14)];
    _track.layer.cornerRadius = 7;
    _knob = [[UIView alloc] initWithFrame:CGRectMake(0, 6, 20, 20)];
    _knob.layer.cornerRadius = 10;
    _knob.layer.shadowOpacity = 0.35;
    _knob.layer.shadowRadius = 1;
    _knob.layer.shadowOffset = CGSizeMake(0, 1);
    _knob.layer.shadowPath =
        [UIBezierPath bezierPathWithOvalInRect:_knob.bounds].CGPath;
    for (UIView* view in @[ _track, _knob ]) {
      view.userInteractionEnabled = NO;
      [self addSubview:view];
    }
    self.isAccessibilityElement = YES;
    [self addTarget:self
                  action:@selector(tapped)
        forControlEvents:UIControlEventTouchUpInside];
    [self show];
  }
  return self;
}

- (void)show {
  VIPalette* palette = [VIPalette current];
  UIColor* knob = _on ? palette.accent
                      : [UIColor colorWithWhite:palette.dark ? 0.74 : 0.98
                                          alpha:1];
  _track.backgroundColor =
      _on ? [palette.accent colorWithAlphaComponent:0.5]
          : [UIColor colorWithWhite:palette.dark ? 1 : 0 alpha:0.26];
  _knob.backgroundColor = knob;
  _knob.center = CGPointMake(_on ? 32 : 12, 16);
}

- (void)setOn:(BOOL)on {
  _on = on;
  [self show];
}

- (void)setEnabled:(BOOL)enabled {
  [super setEnabled:enabled];
  self.alpha = enabled ? 1 : 0.45;
}

- (void)tapped {
  _on = !_on;
  [UIView animateWithDuration:0.15
                   animations:^{
                     [self show];
                   }];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (UIAccessibilityTraits)accessibilityTraits {
  return UIAccessibilityTraitButton;
}

- (NSString*)accessibilityValue {
  return _on ? @"1" : @"0";
}

- (BOOL)accessibilityActivate {
  [self tapped];
  return YES;
}

@end

UIControl<VIOnOff>* VINewSwitch() {
  if (VIFlatLook() && !VISystemIsFlat()) {
    return [[VIFlatSwitch alloc] initWithFrame:CGRectZero];
  }
  return [[UISwitch alloc] init];
}

BOOL VISystemIsFlat() {
#if defined(__LP64__)
  // (Linked for a later iOS, it is never shown as iOS 6's are. And an iPhone XS with
  // iOS 16 was taken for one that does: a black list with white rows.)
  return YES;
#else
  static const BOOL flat = [] {
    BOOL (*legacy)
    () = reinterpret_cast<BOOL (*)()>(
        dlsym(RTLD_DEFAULT, "_UIApplicationUsesLegacyUI"));
    return kCFCoreFoundationVersionNumber >= 847.2 && legacy && !legacy();
  }();
  return flat;
#endif
}

CGFloat VIHairline() {
  return 1 / [UIScreen mainScreen].scale;
}

UIImage* VIToolbarImage(BOOL atBottom) {
  const CGFloat height = kVIToolbarHeight;
  return Drawn(atBottom ? @"toolbar below" : @"toolbar", CGSizeMake(3, height),
               UIEdgeInsetsMake(height / 2, 1, height / 2 - 1, 1),
               ^(CGContextRef context, VIPalette* palette) {
                 const CGFloat line = VIHairline();
                 FillGradient(context, CGRectMake(0, 0, 3, height),
                              palette.barTop, palette.barBottom);
                 if (atBottom) {
                   Fill(palette.barEdge, CGRectMake(0, 0, 3, line));
                   Fill(palette.barLine, CGRectMake(0, line, 3, line));
                 } else {
                   Fill(palette.barLine, CGRectMake(0, 0, 3, line));
                   Fill(palette.barEdge, CGRectMake(0, height - line, 3, line));
                 }
               });
}

UIImage* VITabStripImage() {
  const CGFloat height = kVITabStripHeight;
  return Drawn(@"strip", CGSizeMake(3, height),
               UIEdgeInsetsMake(height / 2, 1, height / 2 - 1, 1),
               ^(CGContextRef context, VIPalette* palette) {
                 // (Black for its upper third, where the status bar ends.)
                 Fill(palette.frame, CGRectMake(0, 0, 3, height));
                 FillGradient(context,
                              CGRectMake(0, height / 3, 3, height * 2 / 3),
                              palette.frame, palette.frameBottom);
               });
}

UIImage* VITabImage(BOOL front) {
  const CGFloat height = kVITabStripHeight - 2;
  const CGFloat width = 2 * kVITabSlant + 9;
  const CGFloat whole = height + (front ? 1 : 0);
  return Drawn(
      front ? @"tab" : @"tab behind", CGSizeMake(width, whole),
      UIEdgeInsetsMake(whole / 2, width / 2, whole / 2 - 1, width / 2 - 1),
      ^(CGContextRef context, VIPalette* palette) {
        const CGFloat line = VIHairline();
        UIBezierPath* path = TabPath(width, height);
        // (Its edge against the tab behind it.)
        [[UIColor colorWithWhite:0 alpha:VIFlatLook() ? 0.22 : 0.45] setStroke];
        path.lineWidth = 2 * line;
        [path stroke];
        CGContextSaveGState(context);
        [path addClip];
        FillGradient(context, CGRectMake(0, 0, width, height),
                     front ? palette.tabTop : palette.backTabTop,
                     front ? palette.tabBottom : palette.backTabBottom);
        [(front ? palette.tabLine : palette.backTabLine) setStroke];
        [path stroke];
        CGContextRestoreGState(context);
        if (front) {
          Fill(palette.tabBottom,
               CGRectMake(1, height - line, width - 2, whole - height + line));
        } else {
          Fill(palette.backTabEdge,
               CGRectMake(1, height - line, width - 2, line));
        }
      });
}

UIImage* VITabFadeImage(BOOL front) {
  const CGFloat height = kVITabStripHeight - 2;
  const CGFloat width = 24;
  return Drawn(
      front ? @"fade" : @"fade behind", CGSizeMake(width, height - 4),
      UIEdgeInsetsZero, ^(CGContextRef context, VIPalette* palette) {
        // (The tab's own ground from 2 points below its top on.)
        FillGradient(context, CGRectMake(0, -2, width, height),
                     front ? palette.tabTop : palette.backTabTop,
                     front ? palette.tabBottom : palette.backTabBottom);
        CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
        const CGFloat components[] = {0, 0, 0, 1};
        CGGradientRef alpha =
            CGGradientCreateWithColorComponents(space, components, nullptr, 2);
        CGContextSetBlendMode(context, kCGBlendModeDestinationIn);
        CGContextDrawLinearGradient(context, alpha, CGPointZero,
                                    CGPointMake(width, 0), 0);
        CGGradientRelease(alpha);
        CGColorSpaceRelease(space);
      });
}

UIImage* VINewTabImage(BOOL pressed) {
  return Drawn(pressed ? @"new tab pressed" : @"new tab", CGSizeMake(34, 22),
               UIEdgeInsetsZero, ^(CGContextRef context, VIPalette* palette) {
                 UIBezierPath* path = [UIBezierPath bezierPath];
                 if (VIFlatLook()) {
                   [path moveToPoint:CGPointMake(2, 2)];
                   [path addLineToPoint:CGPointMake(24, 2)];
                   [path addLineToPoint:CGPointMake(32, 20)];
                   [path addLineToPoint:CGPointMake(10, 20)];
                   [path closePath];
                   [(pressed ? palette.backTabEdge : palette.backTabTop) setFill];
                   [path fill];
                   return;
                 }
                 [path moveToPoint:CGPointMake(3, 1)];
                 [path addLineToPoint:CGPointMake(21, 1)];
                 [path addCurveToPoint:CGPointMake(25.5, 4)
                         controlPoint1:CGPointMake(23.5, 1)
                         controlPoint2:CGPointMake(24.8, 2)];
                 [path addLineToPoint:CGPointMake(31.5, 18.5)];
                 [path addCurveToPoint:CGPointMake(29.5, 21)
                         controlPoint1:CGPointMake(32.2, 20.2)
                         controlPoint2:CGPointMake(31.5, 21)];
                 [path addLineToPoint:CGPointMake(14.5, 21)];
                 [path addCurveToPoint:CGPointMake(1.5, 3)
                         controlPoint1:CGPointMake(7, 21)
                         controlPoint2:CGPointMake(4, 11)];
                 [path addCurveToPoint:CGPointMake(3, 1)
                         controlPoint1:CGPointMake(1.1, 1.7)
                         controlPoint2:CGPointMake(1.7, 1)];
                 CGContextSaveGState(context);
                 [path addClip];
                 FillGradient(
                     context, CGRectMake(0, 0, 34, 22),
                     pressed ? palette.backTabBottom : palette.backTabTop,
                     pressed ? palette.backTabEdge : palette.backTabBottom);
                 [palette.backTabLine setStroke];
                 path.lineWidth = 2 * VIHairline();
                 if (!pressed) {
                   [path stroke];
                 }
                 CGContextRestoreGState(context);
               });
}

UIImage* VIFieldImage() {
  const CGFloat height = kVIFieldHeight;
  return Drawn(
      @"field", CGSizeMake(13, height),
      UIEdgeInsetsMake(height / 2, 6, height / 2 - 1, 6),
      ^(CGContextRef context, VIPalette* palette) {
        const CGFloat line = VIHairline();
        if (VIFlatLook()) {
          DrawBox(context, CGRectMake(0, 0, 13, height), 2, palette.fieldEdgeTop,
                  palette.fieldEdge, palette.field, palette.fieldBottom);
          return;
        }
        // (Light falls on the bar below the box.)
        [[palette.iconLight colorWithAlphaComponent:palette.dark ? 0 : 0.35]
            setFill];
        [[UIBezierPath
            bezierPathWithRoundedRect:CGRectMake(0, line, 13, height - line)
                         cornerRadius:4] fill];
        DrawBox(context, CGRectMake(0, 0, 13, height - line), 4,
                palette.fieldEdgeTop, palette.fieldEdge, palette.field,
                palette.fieldBottom);
        // The upper edge's shadow.
        Fill([UIColor colorWithWhite:0 alpha:palette.dark ? 0.3 : 0.09],
             CGRectMake(3, line, 7, line));
      });
}

UIImage* VIPressedImage() {
  const CGFloat height = kVIFieldHeight;
  return Drawn(@"pressed", CGSizeMake(13, height),
               UIEdgeInsetsMake(height / 2, 6, height / 2 - 1, 6),
               ^(CGContextRef context, VIPalette* palette) {
                 const BOOL dark = palette.dark;
                 if (VIFlatLook()) {
                   [[UIColor colorWithWhite:dark ? 1 : 0 alpha:0.12] setFill];
                   [[UIBezierPath
                       bezierPathWithRoundedRect:CGRectMake(0, 0, 13, height)
                                    cornerRadius:2] fill];
                   return;
                 }
                 DrawBox(context, CGRectMake(0, 0, 13, height), 4,
                         VIRGB(dark ? 0x101010 : 0x707070),
                         VIRGB(dark ? 0x4e4e4e : 0x969696),
                         VIRGB(dark ? 0x1c1c1c : 0xd2d2d2),
                         VIRGB(dark ? 0x2a2a2a : 0xc2c2c2));
               });
}

UIImage* VIButtonImage(BOOL wanted, BOOL pressed) {
  constexpr CGFloat kHeight = 32;
  NSString* name = [NSString stringWithFormat:@"button %d %d", wanted, pressed];
  return Drawn(
      name, CGSizeMake(13, kHeight), UIEdgeInsetsMake(15, 6, 16, 6),
      ^(CGContextRef context, VIPalette* palette) {
        const CGRect box = CGRectMake(0, 0, 13, kHeight);
        if (VIFlatLook()) {
          UIColor* color = wanted ? VIRGB(pressed ? 0x3367d6 : 0x4285f4)
                           : palette.dark ? VIRGB(pressed ? 0x5c5c5c : 0x6a6a6a)
                                          : VIRGB(pressed ? 0xcfcfcf : 0xe2e2e2);
          [color setFill];
          [[UIBezierPath bezierPathWithRoundedRect:box cornerRadius:2] fill];
          return;
        }
        if (wanted) {
          DrawBox(context, box, 4, VIRGB(pressed ? 0x2a5f9e : 0x3f7ec9),
                  VIRGB(0x2a5f9e), VIRGB(pressed ? 0x2f68ac : 0x5a99e3),
                  VIRGB(pressed ? 0x3673bb : 0x3a7ccb));
        } else if (palette.dark) {
          DrawBox(context, box, 4, VIRGB(0x6a6a6a), VIRGB(0x4a4a4a),
                  VIRGB(pressed ? 0x2c2c2c : 0x505050),
                  VIRGB(pressed ? 0x343434 : 0x3e3e3e));
        } else {
          DrawBox(context, box, 4, VIRGB(0xa7a7a7), VIRGB(0x8f8f8f),
                  VIRGB(pressed ? 0xcdcdcd : 0xfdfdfd),
                  VIRGB(pressed ? 0xd8d8d8 : 0xe6e6e6));
        }
      });
}

UIImage* VITileImage() {
  // (It stretches in both ways: the gradient is that of a tile 60 points high
  // or higher, its middle one line of it.)
  return Drawn(@"tile", CGSizeMake(3, 60),
               UIEdgeInsetsMake(30, 1, 29, 1),
               ^(CGContextRef context, VIPalette* palette) {
                 const CGFloat line = VIHairline();
                 const CGRect all = CGRectMake(0, 0, 3, 60);
                 FillGradient(context, all, palette.tile, palette.tileBottom);
                 UIColor* edge = palette.tileEdge;
                 Fill(edge, CGRectMake(0, 0, 3, line));
                 Fill(edge, CGRectMake(0, 60 - line, 3, line));
                 Fill(edge, CGRectMake(0, line, line, 60 - 2 * line));
                 Fill(edge, CGRectMake(3 - line, line, line, 60 - 2 * line));
               });
}

UIImage* VICardHeadImage() {
  return Drawn(@"card head", CGSizeMake(3, 32), UIEdgeInsetsMake(16, 1, 15, 1),
               ^(CGContextRef context, VIPalette* palette) {
                 if (VIFlatLook()) {
                   Fill(palette.page, CGRectMake(0, 0, 3, 32));
                   return;
                 }
                 FillGradient(context, CGRectMake(0, 0, 3, 32),
                              VIRGB(palette.dark ? 0x2c2c2c : 0xf6f6f6),
                              VIRGB(palette.dark ? 0x232323 : 0xededed));
                 Fill(palette.divider,
                      CGRectMake(0, 32 - VIHairline(), 3, VIHairline()));
               });
}

UIImage* VIStackImage() {
  return Drawn(@"stack", CGSizeMake(3, 260), UIEdgeInsetsMake(259, 1, 0, 1),
               ^(CGContextRef context, VIPalette* palette) {
                 if (VIFlatLook()) {
                   Fill(VIRGB(palette.dark ? 0x121212 : 0x1f2024),
                        CGRectMake(0, 0, 3, 260));
                   return;
                 }
                 FillGradient(context, CGRectMake(0, 0, 3, 260),
                              VIRGB(palette.dark ? 0x1c1c1c : 0x373737),
                              VIRGB(palette.dark ? 0x0c0c0c : 0x222222));
               });
}

UIImage* VICardImage() {
  return Drawn(
      @"card", CGSizeMake(17, 48), UIEdgeInsetsMake(40, 8, 7, 8),
      ^(CGContextRef context, VIPalette* palette) {
        const CGRect all = CGRectMake(0, 0, 17, 60);
        if (VIFlatLook()) {
          [palette.tabTop setFill];
          [[UIBezierPath bezierPathWithRoundedRect:all cornerRadius:2] fill];
          return;
        }
        UIBezierPath* path = [UIBezierPath bezierPathWithRoundedRect:all
                                                        cornerRadius:5];
        CGContextSaveGState(context);
        [path addClip];
        FillGradient(context, CGRectMake(0, 0, 17, kVICardTitleHeight),
                     palette.backTabLine, palette.backTabBottom);
        Fill(palette.backTabBottom, CGRectMake(0, kVICardTitleHeight, 17, 48));
        [palette.tabLine setStroke];
        path.lineWidth = 2 * VIHairline();
        [path stroke];
        CGContextRestoreGState(context);
      });
}

UIImage* VICardTitleImage() {
  const CGFloat height = kVICardTitleHeight - 3;
  return Drawn(
      @"card title", CGSizeMake(34, height), UIEdgeInsetsMake(14, 28, 14, 4),
      ^(CGContextRef context, VIPalette* palette) {
        if (VIFlatLook()) {
          // (A band over the whole card: VITabCard.)
          Fill(palette.tabTop, CGRectMake(0, 0, 34, height));
          return;
        }
        // The page's picture ends along its left side, which slants, and its
        // foot.
        UIBezierPath* path = [UIBezierPath bezierPath];
        [path moveToPoint:CGPointMake(0, 0)];
        [path addCurveToPoint:CGPointMake(8, 5)
                controlPoint1:CGPointMake(4.5, 0)
                controlPoint2:CGPointMake(6.5, 1.5)];
        [path addLineToPoint:CGPointMake(15.5, height - 5)];
        [path addCurveToPoint:CGPointMake(22, height - 1)
                controlPoint1:CGPointMake(16.8, height - 2)
                controlPoint2:CGPointMake(18.5, height - 1)];
        [path addLineToPoint:CGPointMake(34, height - 1)];
        [[UIColor colorWithWhite:0 alpha:0.4] setStroke];
        path.lineWidth = 2 * VIHairline();
        [path stroke];
        [path addLineToPoint:CGPointMake(34, 0)];
        [path closePath];
        CGContextSaveGState(context);
        [path addClip];
        // (As the card's frame there, of which it is a piece: 3 points down.)
        FillGradient(context, CGRectMake(0, -3, 34, kVICardTitleHeight),
                     palette.backTabLine, palette.backTabBottom);
        CGContextRestoreGState(context);
      });
}

UIImage* VICardShadowImage() {
  return Drawn(@"card shadow", CGSizeMake(1, 12), UIEdgeInsetsZero,
               ^(CGContextRef context, VIPalette* palette) {
                 FillGradient(context, CGRectMake(0, 0, 1, 12),
                              [UIColor colorWithRed:0 green:0 blue:0 alpha:0],
                              [UIColor colorWithRed:0
                                              green:0
                                               blue:0
                                              alpha:0.35]);
               });
}

UIImage* VIColorImage(UIColor* color) {
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(1, 1), NO, 0);
  [color setFill];
  UIRectFill(CGRectMake(0, 0, 1, 1));
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return [image resizableImageWithCapInsets:UIEdgeInsetsZero];
}

UIImage* VIImageOfSize(UIImage* image, CGFloat size) {
  if (!image) {
    return nil;
  }
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0);
  CGContextSetInterpolationQuality(UIGraphicsGetCurrentContext(),
                                   kCGInterpolationHigh);
  [image drawInRect:CGRectMake(0, 0, size, size)];
  UIImage* drawn = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return drawn;
}
