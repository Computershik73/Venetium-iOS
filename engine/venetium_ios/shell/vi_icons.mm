// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_icons.h"

#include <math.h>

#include <initializer_list>

#import "venetium_ios/shell/vi_store.h"

UIColor* VIRGB(int rgb) {
  return [UIColor colorWithRed:((rgb >> 16) & 0xff) / 255.0
                         green:((rgb >> 8) & 0xff) / 255.0
                          blue:(rgb & 0xff) / 255.0
                         alpha:1];
}

namespace {

UIBezierPath* Line(CGPoint a, CGPoint b) {
  UIBezierPath* path = [UIBezierPath bezierPath];
  [path moveToPoint:a];
  [path addLineToPoint:b];
  return path;
}

UIBezierPath* Polyline(const CGPoint* points, int count) {
  UIBezierPath* path = [UIBezierPath bezierPath];
  [path moveToPoint:points[0]];
  for (int i = 1; i < count; ++i) {
    [path addLineToPoint:points[i]];
  }
  return path;
}

UIBezierPath* Circle(CGFloat x, CGFloat y, CGFloat r) {
  return [UIBezierPath bezierPathWithOvalInRect:CGRectMake(x - r, y - r,
                                                           2 * r, 2 * r)];
}

// (Of a width of its own, not the 2 points of most.)
UIBezierPath* Wide(UIBezierPath* path, CGFloat width) {
  path.lineWidth = width;
  return path;
}

UIBezierPath* Star() {
  UIBezierPath* path = [UIBezierPath bezierPath];
  for (int i = 0; i < 10; ++i) {
    CGFloat r = i % 2 ? 4 : 10;
    CGFloat a = -M_PI / 2 + i * M_PI / 5;
    CGPoint p = CGPointMake(12 + r * cos(a), 12.8 + r * sin(a));
    if (i == 0) {
      [path moveToPoint:p];
    } else {
      [path addLineToPoint:p];
    }
  }
  [path closePath];
  return path;
}

// The icons of the flat look that are not the other's: thinner, with sharp
// ends. NO if |icon| is the same in both.
BOOL DrawFlat(VIIcon icon) {
  NSMutableArray* strokes = [NSMutableArray array];
  switch (icon) {
    case VIIconBack: {
      [strokes addObject:Line(CGPointMake(20, 12), CGPointMake(5.5, 12))];
      const CGPoint head[] = {{12, 4.7}, {4.7, 12}, {12, 19.3}};
      [strokes addObject:Polyline(head, 3)];
      break;
    }
    case VIIconForward: {
      [strokes addObject:Line(CGPointMake(4, 12), CGPointMake(18.5, 12))];
      const CGPoint head[] = {{12, 4.7}, {19.3, 12}, {12, 19.3}};
      [strokes addObject:Polyline(head, 3)];
      break;
    }
    case VIIconReload: {
      UIBezierPath* arc = [UIBezierPath bezierPath];
      [arc addArcWithCenter:CGPointMake(12, 12)
                     radius:7
                 startAngle:0.09 * M_PI
                   endAngle:1.74 * M_PI
                  clockwise:YES];
      [strokes addObject:arc];
      const CGPoint head[] = {{20, 4}, {20, 11}, {13, 11}};
      UIBezierPath* tip = Polyline(head, 3);
      [tip closePath];
      [tip fill];
      break;
    }
    case VIIconClose:
      [strokes addObject:Line(CGPointMake(5.5, 5.5), CGPointMake(18.5, 18.5))];
      [strokes addObject:Line(CGPointMake(18.5, 5.5), CGPointMake(5.5, 18.5))];
      break;
    case VIIconPlus:
      [strokes addObject:Line(CGPointMake(12, 4.5), CGPointMake(12, 19.5))];
      [strokes addObject:Line(CGPointMake(4.5, 12), CGPointMake(19.5, 12))];
      break;
    case VIIconSearch:
      [strokes addObject:Circle(9.5, 9.5, 5.5)];
      [strokes addObject:Line(CGPointMake(13.6, 13.6), CGPointMake(20, 20))];
      break;
    case VIIconMenu:
      for (CGFloat y : {6.0, 12.0, 18.0}) {
        [Circle(12, y, 2) fill];
      }
      break;
    default:
      return NO;
  }
  for (UIBezierPath* path in strokes) {
    path.lineWidth = 2;
    path.lineCapStyle = kCGLineCapButt;
    path.lineJoinStyle = kCGLineJoinMiter;
    [path stroke];
  }
  return YES;
}

// Strokes and fills of one icon, on the 24-point grid.
void Draw(VIIcon icon) {
  if (VIFlatLook() && DrawFlat(icon)) {
    return;
  }
  NSMutableArray* strokes = [NSMutableArray array];
  NSMutableArray* fills = [NSMutableArray array];
  switch (icon) {
    case VIIconBack: {
      [strokes
          addObject:Wide(Line(CGPointMake(20, 12), CGPointMake(5, 12)), 4)];
      CGPoint head[] = {{11.7, 4.2}, {4, 12}, {11.7, 19.8}};
      [strokes addObject:Wide(Polyline(head, 3), 4)];
      break;
    }
    case VIIconForward: {
      [strokes
          addObject:Wide(Line(CGPointMake(4, 12), CGPointMake(19, 12)), 4)];
      CGPoint head[] = {{12.3, 4.2}, {20, 12}, {12.3, 19.8}};
      [strokes addObject:Wide(Polyline(head, 3), 4)];
      break;
    }
    case VIIconReload: {
      UIBezierPath* arc = [UIBezierPath bezierPath];
      [arc addArcWithCenter:CGPointMake(11.6, 12.2)
                     radius:7.6
                 startAngle:M_PI / 9
                   endAngle:1.72 * M_PI
                  clockwise:YES];
      [strokes addObject:Wide(arc, 3.8)];
      CGPoint head[] = {{21.8, 2.2}, {21.8, 11}, {13, 11}};
      UIBezierPath* tip = Polyline(head, 3);
      [tip closePath];
      [fills addObject:tip];
      break;
    }
    case VIIconClose:
      [strokes
          addObject:Wide(Line(CGPointMake(5, 5), CGPointMake(19, 19)), 3.6)];
      [strokes
          addObject:Wide(Line(CGPointMake(19, 5), CGPointMake(5, 19)), 3.6)];
      break;
    case VIIconHome: {
      CGPoint roof[] = {{3.5, 11.5}, {12, 4}, {20.5, 11.5}};
      [strokes addObject:Polyline(roof, 3)];
      CGPoint body[] = {{6, 9.5}, {6, 20}, {18, 20}, {18, 9.5}};
      [strokes addObject:Polyline(body, 4)];
      CGPoint door[] = {{10, 20}, {10, 14}, {14, 14}, {14, 20}};
      [strokes addObject:Polyline(door, 4)];
      break;
    }
    case VIIconPlus:
      [fills
          addObject:[UIBezierPath bezierPathWithRect:CGRectMake(10, 3, 4, 18)]];
      [fills
          addObject:[UIBezierPath bezierPathWithRect:CGRectMake(3, 10, 18, 4)]];
      break;
    case VIIconLeaveFullscreen: {
      // (Four corners, each turned to the middle.)
      const CGPoint corners[][3] = {{{9, 3}, {9, 9}, {3, 9}},
                                    {{15, 3}, {15, 9}, {21, 9}},
                                    {{9, 21}, {9, 15}, {3, 15}},
                                    {{15, 21}, {15, 15}, {21, 15}}};
      for (const auto& corner : corners) {
        CGPoint line[] = {corner[0], corner[1], corner[2]};
        [strokes addObject:Wide(Polyline(line, 3), 2.6)];
      }
      break;
    }
    case VIIconPin:
      for (CGRect part : {CGRectMake(7, 2, 10, 3), CGRectMake(9, 5, 6, 6),
                          CGRectMake(5.5, 11, 13, 3),
                          CGRectMake(11, 14, 2, 8)}) {
        [fills addObject:[UIBezierPath bezierPathWithRect:part]];
      }
      break;
    case VIIconMenu:
      for (CGFloat y : {4.0, 10.5, 17.0}) {
        [fills addObject:[UIBezierPath
                             bezierPathWithRoundedRect:CGRectMake(4, y, 16, 3)
                                          cornerRadius:0.7]];
      }
      break;
    case VIIconLock: {
      [fills addObject:[UIBezierPath
                           bezierPathWithRoundedRect:CGRectMake(6, 11, 12, 9)
                                        cornerRadius:1.5]];
      UIBezierPath* shackle = [UIBezierPath bezierPath];
      [shackle moveToPoint:CGPointMake(8.5, 11)];
      [shackle addLineToPoint:CGPointMake(8.5, 8.5)];
      [shackle addArcWithCenter:CGPointMake(12, 8.5)
                         radius:3.5
                     startAngle:M_PI
                       endAngle:0
                      clockwise:YES];
      [shackle addLineToPoint:CGPointMake(15.5, 11)];
      [strokes addObject:shackle];
      break;
    }
    case VIIconInfo:
      [strokes addObject:Circle(12, 12, 8.5)];
      [fills addObject:Circle(12, 8, 1.3)];
      [strokes addObject:Line(CGPointMake(12, 11), CGPointMake(12, 16.5))];
      break;
    case VIIconSearch:
      [strokes addObject:Wide(Circle(9.6, 9.6, 6.2), 2.6)];
      [strokes
          addObject:Wide(Line(CGPointMake(15, 15), CGPointMake(20, 20)), 4)];
      break;
    case VIIconStar:
      [strokes addObject:Wide(Star(), 1.6)];
      break;
    case VIIconStarFilled:
      [fills addObject:Star()];
      [strokes addObject:Wide(Star(), 1.6)];
      break;
    case VIIconRecord:
      [fills addObject:Circle(12, 12, 7)];
      break;
    case VIIconDownload: {
      [strokes
          addObject:Wide(Line(CGPointMake(12, 3.5), CGPointMake(12, 13)), 3.6)];
      CGPoint head[] = {{5.5, 9.5}, {18.5, 9.5}, {12, 16.5}};
      UIBezierPath* tip = Polyline(head, 3);
      [tip closePath];
      [fills addObject:tip];
      [strokes
          addObject:Wide(Line(CGPointMake(5, 20.5), CGPointMake(19, 20.5)), 3)];
      break;
    }
    case VIIconFile: {
      // (A sheet with its corner folded.)
      CGPoint sheet[] = {{14, 3}, {5.5, 3}, {5.5, 21}, {18.5, 21}, {18.5, 7.5},
                         {14, 3}, {14, 7.5}, {18.5, 7.5}};
      [strokes addObject:Wide(Polyline(sheet, 8), 1.8)];
      break;
    }
    case VIIconFolder: {
      CGPoint folder[] = {{3, 19}, {3, 5.5}, {9.5, 5.5}, {11.5, 8},
                          {21, 8}, {21, 19}};
      UIBezierPath* body = Polyline(folder, 6);
      [body closePath];
      [fills addObject:body];
      [strokes addObject:Wide(body, 1.6)];
      break;
    }
    case VIIconPause:
      for (CGFloat x : {6.0, 14.0}) {
        [fills addObject:[UIBezierPath
                             bezierPathWithRoundedRect:CGRectMake(x, 5, 4, 14)
                                          cornerRadius:0.7]];
      }
      break;
    case VIIconGoOn: {
      CGPoint play[] = {{7.5, 5}, {18.5, 12}, {7.5, 19}};
      UIBezierPath* path = Polyline(play, 3);
      [path closePath];
      [fills addObject:path];
      break;
    }
    case VIIconKey: {
      // (Its ring, its shaft and two teeth.)
      [strokes addObject:Wide(Circle(7.5, 12, 4), 2.6)];
      [strokes
          addObject:Wide(Line(CGPointMake(12, 12), CGPointMake(21, 12)), 2.6)];
      [strokes
          addObject:Wide(Line(CGPointMake(20.5, 12), CGPointMake(20.5, 16)),
                         2.6)];
      [strokes
          addObject:Wide(Line(CGPointMake(16.5, 12), CGPointMake(16.5, 15)),
                         2.6)];
      break;
    }
    case VIIconUpdate: {
      // (An arrow up in a ring.)
      [strokes addObject:Wide(Circle(12, 12, 9.2), 2)];
      [strokes
          addObject:Wide(Line(CGPointMake(12, 17), CGPointMake(12, 9)), 2.6)];
      CGPoint head[] = {{8, 11}, {12, 7}, {16, 11}};
      [strokes addObject:Wide(Polyline(head, 3), 2.6)];
      break;
    }
    case VIIconExtension: {
      // (A tongue at its top and one at its right; a notch in its left side.)
      UIBezierPath* piece = [UIBezierPath bezierPath];
      [piece moveToPoint:CGPointMake(3.5, 8)];
      [piece addLineToPoint:CGPointMake(8.2, 8)];
      [piece addArcWithCenter:CGPointMake(10, 5.9)
                       radius:2.75
                   startAngle:0.72 * M_PI
                     endAngle:0.28 * M_PI
                    clockwise:YES];
      [piece addLineToPoint:CGPointMake(16.5, 8)];
      [piece addLineToPoint:CGPointMake(16.5, 12.4)];
      [piece addArcWithCenter:CGPointMake(18.6, 14.2)
                       radius:2.75
                   startAngle:1.22 * M_PI
                     endAngle:0.78 * M_PI
                    clockwise:YES];
      [piece addLineToPoint:CGPointMake(16.5, 21)];
      [piece addLineToPoint:CGPointMake(3.5, 21)];
      [piece addLineToPoint:CGPointMake(3.5, 16.6)];
      [piece addArcWithCenter:CGPointMake(4.7, 14.4)
                       radius:2.3
                   startAngle:0.62 * M_PI
                     endAngle:1.38 * M_PI
                    clockwise:NO];
      [piece closePath];
      [fills addObject:piece];
      break;
    }
    case VIIconGrid:
      for (CGFloat y : {5, 13}) {
        for (CGFloat x : {1, 9, 17}) {
          [fills addObject:[UIBezierPath
                               bezierPathWithRect:CGRectMake(x, y, 6.5, 6.5)]];
        }
      }
      break;
    case VIIconShare: {
      CGPoint box[] = {{8.5, 10}, {6, 10}, {6, 20}, {18, 20}, {18, 10}, {15.5, 10}};
      [strokes addObject:Polyline(box, 6)];
      [strokes addObject:Line(CGPointMake(12, 3.5), CGPointMake(12, 14))];
      CGPoint head[] = {{8.5, 7}, {12, 3.5}, {15.5, 7}};
      [strokes addObject:Polyline(head, 3)];
      break;
    }
    case VIIconUp: {
      CGPoint chevron[] = {{6, 15}, {12, 9}, {18, 15}};
      [strokes addObject:Polyline(chevron, 3)];
      break;
    }
    case VIIconDown: {
      CGPoint chevron[] = {{6, 9}, {12, 15}, {18, 9}};
      [strokes addObject:Polyline(chevron, 3)];
      break;
    }
    case VIIconGlobe:
      // (Two meridians and three parallels: the lands of Chrome's are lost at
      // 16 points on a screen of scale 1.)
      [strokes addObject:Wide(Circle(12, 12, 9.6), 1.8)];
      [strokes
          addObject:Wide([UIBezierPath
                             bezierPathWithOvalInRect:CGRectMake(7.6, 2.4, 8.8,
                                                                 19.2)],
                         1.4)];
      [strokes addObject:Wide(Line(CGPointMake(12, 2.4), CGPointMake(12, 21.6)),
                              1.4)];
      [strokes addObject:Wide(Line(CGPointMake(2.4, 12), CGPointMake(21.6, 12)),
                              1.4)];
      [strokes
          addObject:Wide(Line(CGPointMake(4.2, 7), CGPointMake(19.8, 7)), 1.4)];
      [strokes addObject:Wide(Line(CGPointMake(4.2, 17), CGPointMake(19.8, 17)),
                              1.4)];
      break;
    case VIIconClock: {
      [strokes addObject:Circle(12, 12, 8.5)];
      CGPoint hands[] = {{12, 7}, {12, 12}, {15.5, 14}};
      [strokes addObject:Polyline(hands, 3)];
      break;
    }
    case VIIconDesktop:
      [strokes addObject:[UIBezierPath
                             bezierPathWithRoundedRect:CGRectMake(3.5, 4.5, 17, 11.5)
                                          cornerRadius:1.5]];
      [strokes addObject:Line(CGPointMake(12, 16), CGPointMake(12, 20))];
      [strokes addObject:Line(CGPointMake(8, 20), CGPointMake(16, 20))];
      break;
    case VIIconSettings:
      [strokes addObject:Circle(12, 12, 3)];
      [strokes addObject:Circle(12, 12, 6.5)];
      for (int i = 0; i < 8; ++i) {
        CGFloat a = i * M_PI / 4;
        UIBezierPath* tooth =
            Line(CGPointMake(12 + 6.5 * cos(a), 12 + 6.5 * sin(a)),
                 CGPointMake(12 + 9.3 * cos(a), 12 + 9.3 * sin(a)));
        tooth.lineWidth = 3;
        [strokes addObject:tooth];
      }
      break;
    case VIIconShield:
      break;  // (Drawn below.)
    case VIIconTrash: {
      [strokes addObject:Line(CGPointMake(4, 6.5), CGPointMake(20, 6.5))];
      CGPoint handle[] = {{9.5, 6.5}, {9.5, 4}, {14.5, 4}, {14.5, 6.5}};
      [strokes addObject:Polyline(handle, 4)];
      CGPoint can[] = {{6, 6.5}, {7.2, 20}, {16.8, 20}, {18, 6.5}};
      [strokes addObject:Polyline(can, 4)];
      [strokes addObject:Line(CGPointMake(10, 10), CGPointMake(10, 16.5))];
      [strokes addObject:Line(CGPointMake(14, 10), CGPointMake(14, 16.5))];
      break;
    }
    case VIIconTabs: {
      // (A window with a tab on its top, and the clock of "recent".)
      CGPoint window[] = {{3.5, 7.5}, {3.5, 4.5}, {11, 4.5}, {11, 7.5},
                          {20.5, 7.5}, {20.5, 11}};
      [strokes addObject:Polyline(window, 6)];
      CGPoint side[] = {{3.5, 7.5}, {3.5, 19.5}, {11, 19.5}};
      [strokes addObject:Polyline(side, 3)];
      [strokes addObject:Circle(17, 16.5, 4.5)];
      CGPoint hands[] = {{17, 14}, {17, 16.5}, {18.8, 17.6}};
      [strokes addObject:Polyline(hands, 3)];
      break;
    }
    case VIIconCopy:
      [strokes addObject:[UIBezierPath
                             bezierPathWithRoundedRect:CGRectMake(8.5, 8.5, 11, 12)
                                          cornerRadius:1.5]];
      {
        CGPoint back[] = {{5, 16}, {5, 4.5}, {15.5, 4.5}};
        [strokes addObject:Polyline(back, 3)];
      }
      break;
  }
  if (icon == VIIconShield) {
    UIBezierPath* shield = [UIBezierPath bezierPath];
    [shield moveToPoint:CGPointMake(12, 3)];
    [shield addLineToPoint:CGPointMake(19, 6)];
    [shield addLineToPoint:CGPointMake(19, 11)];
    [shield addCurveToPoint:CGPointMake(12, 21)
              controlPoint1:CGPointMake(19, 15.5)
              controlPoint2:CGPointMake(16, 19.5)];
    [shield addCurveToPoint:CGPointMake(5, 11)
              controlPoint1:CGPointMake(8, 19.5)
              controlPoint2:CGPointMake(5, 15.5)];
    [shield addLineToPoint:CGPointMake(5, 6)];
    [shield closePath];
    [strokes addObject:shield];
  }
  for (UIBezierPath* path in fills) {
    [path fill];
  }
  for (UIBezierPath* path in strokes) {
    if (path.lineWidth == 1) {  // (UIBezierPath's own default.)
      path.lineWidth = 2;
    }
    path.lineCapStyle = kCGLineCapRound;
    path.lineJoinStyle = kCGLineJoinRound;
    [path stroke];
  }
}

}  // namespace

BOOL VIMayLookFlat() {
  return kCFCoreFoundationVersionNumber >= 847.2;  // iOS 7.0
}

BOOL VIFlatLook() {
  return VIMayLookFlat() && [VIStore sharedStore].flatLook;
}

UIImage* VIIconImage(VIIcon icon, CGFloat size, UIColor* color) {
  return VIBarIconImage(icon, size, color, nil);
}

UIImage* VIBarIconImage(VIIcon icon,
                        CGFloat size,
                        UIColor* color,
                        UIColor* light) {
  static NSCache* cache = [[NSCache alloc] init];
  CGFloat r, g, b, a;
  if (![color getRed:&r green:&g blue:&b alpha:&a]) {
    r = g = b = 0;
    a = 1;
  }
  NSString* key =
      [NSString stringWithFormat:@"%d %.1f %.3f %.3f %.3f %.3f %d %d", (int)icon,
                                 size, r, g, b, a, light != nil, VIFlatLook()];
  if (UIImage* image = [cache objectForKey:key]) {
    return image;
  }
  // (With a light line it is as much higher at its top and its bottom, so that
  // the icon stays in the middle.)
  const CGFloat below = light ? 1 : 0;
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size + 2 * below), NO,
                                         0);
  CGContextRef context = UIGraphicsGetCurrentContext();
  CGContextTranslateCTM(context, 0, below);
  CGContextScaleCTM(context, size / 24, size / 24);
  if (light) {
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, 0, 24 / size);
    [light setStroke];
    [light setFill];
    Draw(icon);
    CGContextRestoreGState(context);
  }
  [color setStroke];
  [color setFill];
  Draw(icon);
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  [cache setObject:image forKey:key];
  return image;
}

UIImage* VITabCountImage(NSUInteger count, UIColor* color, UIColor* light) {
  constexpr CGFloat kSize = 26;
  NSString* text =
      count >= 100 ? @":D"
                   : [NSString stringWithFormat:@"%lu", (unsigned long)count];
  UIFont* font = [UIFont boldSystemFontOfSize:count >= 10 ? 10 : 12];
  const BOOL flat = VIFlatLook();
  void (^draw)(UIColor*) = ^(UIColor* paint) {
    [paint setStroke];
    [paint setFill];
    if (flat) {
      UIBezierPath* box =
          [UIBezierPath bezierPathWithRoundedRect:CGRectMake(4, 4, 18, 18)
                                     cornerRadius:1.5];
      box.lineWidth = 2;
      [box stroke];
      const CGSize size = [text sizeWithFont:font];
      [text drawAtPoint:CGPointMake(round(13 - size.width / 2),
                                    round(13 - size.height / 2))
               withFont:font];
      return;
    }
    UIBezierPath* front =
        [UIBezierPath bezierPathWithRoundedRect:CGRectMake(7, 7, 16, 16)
                                   cornerRadius:2.5];
    front.lineWidth = 2;
    [front stroke];
    UIBezierPath* behind = [UIBezierPath bezierPath];
    [behind moveToPoint:CGPointMake(3, 18)];
    [behind addLineToPoint:CGPointMake(3, 5.5)];
    [behind addArcWithCenter:CGPointMake(5.5, 5.5)
                      radius:2.5
                  startAngle:M_PI
                    endAngle:1.5 * M_PI
                   clockwise:YES];
    [behind addLineToPoint:CGPointMake(18, 3)];
    behind.lineWidth = 2;
    [behind stroke];
    const CGSize size = [text sizeWithFont:font];
    [text drawAtPoint:CGPointMake(round(15 - size.width / 2),
                                  round(15 - size.height / 2))
             withFont:font];
  };
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(kSize, kSize), NO, 0);
  if (light) {
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, 0, 1);
    draw(light);
    CGContextRestoreGState(context);
  }
  draw(color);
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return image;
}

@interface VIPalette ()
@property(nonatomic, readwrite) BOOL dark;
@property(nonatomic, readwrite, strong) UIColor* frame;
@property(nonatomic, readwrite, strong) UIColor* frameBottom;
@property(nonatomic, readwrite, strong) UIColor* tabLine;
@property(nonatomic, readwrite, strong) UIColor* tabTop;
@property(nonatomic, readwrite, strong) UIColor* tabBottom;
@property(nonatomic, readwrite, strong) UIColor* backTabLine;
@property(nonatomic, readwrite, strong) UIColor* backTabTop;
@property(nonatomic, readwrite, strong) UIColor* backTabBottom;
@property(nonatomic, readwrite, strong) UIColor* backTabEdge;
@property(nonatomic, readwrite, strong) UIColor* barLine;
@property(nonatomic, readwrite, strong) UIColor* barTop;
@property(nonatomic, readwrite, strong) UIColor* barBottom;
@property(nonatomic, readwrite, strong) UIColor* barEdge;
@property(nonatomic, readwrite, strong) UIColor* field;
@property(nonatomic, readwrite, strong) UIColor* fieldBottom;
@property(nonatomic, readwrite, strong) UIColor* fieldEdgeTop;
@property(nonatomic, readwrite, strong) UIColor* fieldEdge;
@property(nonatomic, readwrite, strong) UIColor* icon;
@property(nonatomic, readwrite, strong) UIColor* disabledIcon;
@property(nonatomic, readwrite, strong) UIColor* iconLight;
@property(nonatomic, readwrite, strong) UIColor* fieldIcon;
@property(nonatomic, readwrite, strong) UIColor* lock;
@property(nonatomic, readwrite, strong) UIColor* text;
@property(nonatomic, readwrite, strong) UIColor* secondaryText;
@property(nonatomic, readwrite, strong) UIColor* placeholder;
@property(nonatomic, readwrite, strong) UIColor* accent;
@property(nonatomic, readwrite, strong) UIColor* divider;
@property(nonatomic, readwrite, strong) UIColor* page;
@property(nonatomic, readwrite, strong) UIColor* tileEdge;
@property(nonatomic, readwrite, strong) UIColor* tile;
@property(nonatomic, readwrite, strong) UIColor* tileBottom;
@property(nonatomic, readwrite, strong) UIColor* pageBar;
@property(nonatomic, readwrite, strong) UIColor* pageBarEdge;
@property(nonatomic, readwrite, strong) UIColor* chosen;
@property(nonatomic, readwrite, strong) UIColor* link;
@property(nonatomic, readwrite, strong) UIColor* ground;
@property(nonatomic, readwrite, strong) UIColor* menu;
@property(nonatomic, readwrite, strong) UIColor* menuEdge;
@property(nonatomic, readwrite, strong) UIColor* highlight;
@end

@implementation VIPalette

+ (VIPalette*)current {
  static VIPalette* light = [VIPalette paletteDark:NO flat:NO];
  static VIPalette* dark = [VIPalette paletteDark:YES flat:NO];
  static VIPalette* flatLight = [VIPalette paletteDark:NO flat:YES];
  static VIPalette* flatDark = [VIPalette paletteDark:YES flat:YES];
  if (VIFlatLook()) {
    return [VIStore sharedStore].darkTheme ? flatDark : flatLight;
  }
  return [VIStore sharedStore].darkTheme ? dark : light;
}

+ (VIPalette*)paletteDark:(BOOL)dark flat:(BOOL)flat {
  VIPalette* p = [[VIPalette alloc] init];
  p.dark = dark;
  if (flat && dark) {
    p.frame = VIRGB(0x000000);
    p.frameBottom = VIRGB(0x000000);
    p.tabLine = p.tabTop = p.tabBottom = VIRGB(0x505050);
    p.backTabLine = p.backTabTop = p.backTabBottom = VIRGB(0x3d3d3d);
    p.backTabEdge = VIRGB(0x2c2c2c);
    p.barLine = p.barTop = p.barBottom = VIRGB(0x505050);
    p.barEdge = VIRGB(0x323232);
    p.field = p.fieldBottom = VIRGB(0x747474);
    p.fieldEdgeTop = p.fieldEdge = VIRGB(0x6a6a6a);
    p.icon = VIRGB(0xf1f1f1);
    p.disabledIcon = VIRGB(0x868686);
    p.iconLight = nil;
    p.fieldIcon = VIRGB(0xdcdcdc);
    p.lock = VIRGB(0x9be29b);
    p.text = VIRGB(0xf1f1f1);
    p.secondaryText = VIRGB(0xb4b4b4);
    p.placeholder = VIRGB(0xbdbdbd);
    p.accent = VIRGB(0x4fb7f0);
    p.divider = VIRGB(0x444444);
    p.page = VIRGB(0x232323);
    p.tileEdge = VIRGB(0x3d3d3d);
    p.tile = p.tileBottom = VIRGB(0x2e2e2e);
    p.pageBar = VIRGB(0x232323);
    p.pageBarEdge = VIRGB(0x3a3a3a);
    p.chosen = VIRGB(0x232323);
    p.link = VIRGB(0x4fb7f0);
    p.ground = VIRGB(0x1b1b1b);
    p.menu = VIRGB(0x323232);
    p.menuEdge = VIRGB(0x1b1b1b);
    p.highlight = VIRGB(0x4a4a4a);
  } else if (flat) {
    p.frame = VIRGB(0x000000);
    p.frameBottom = VIRGB(0x000000);
    p.tabLine = p.tabTop = p.tabBottom = VIRGB(0xf2f2f2);
    p.backTabLine = p.backTabTop = p.backTabBottom = VIRGB(0xcfcfcf);
    p.backTabEdge = VIRGB(0xb4b4b4);
    p.barLine = p.barTop = p.barBottom = VIRGB(0xf2f2f2);
    p.barEdge = VIRGB(0xd4d4d4);
    p.field = p.fieldBottom = VIRGB(0xffffff);
    p.fieldEdgeTop = VIRGB(0xe4e4e4);
    p.fieldEdge = VIRGB(0xcccccc);
    p.icon = VIRGB(0x5a5a5a);
    p.disabledIcon = VIRGB(0xc8c8c8);
    p.iconLight = nil;
    p.fieldIcon = VIRGB(0x757575);
    p.lock = VIRGB(0x0f9d58);
    p.text = VIRGB(0x333333);
    p.secondaryText = VIRGB(0x757575);
    p.placeholder = VIRGB(0xb0b0b0);
    p.accent = VIRGB(0x4285f4);
    p.divider = VIRGB(0xe3e3e3);
    p.page = VIRGB(0xffffff);
    p.tileEdge = VIRGB(0xe0e0e0);
    p.tile = p.tileBottom = VIRGB(0xffffff);
    p.pageBar = VIRGB(0xffffff);
    p.pageBarEdge = VIRGB(0xdcdcdc);
    p.chosen = VIRGB(0xffffff);
    p.link = VIRGB(0x4285f4);
    p.ground = VIRGB(0xffffff);
    p.menu = VIRGB(0xffffff);
    p.menuEdge = VIRGB(0xd0d0d0);
    p.highlight = VIRGB(0xe4e4e4);
  } else if (dark) {
    p.frame = VIRGB(0x000000);
    p.frameBottom = VIRGB(0x1a1a1a);
    p.tabLine = VIRGB(0x606060);
    p.tabTop = VIRGB(0x4c4c4c);
    p.tabBottom = VIRGB(0x3a3a3a);
    p.backTabLine = VIRGB(0x434343);
    p.backTabTop = VIRGB(0x303030);
    p.backTabBottom = VIRGB(0x232323);
    p.backTabEdge = VIRGB(0x000000);
    p.barLine = VIRGB(0x545454);
    p.barTop = VIRGB(0x3a3a3a);
    p.barBottom = VIRGB(0x262626);
    p.barEdge = VIRGB(0x000000);
    p.field = VIRGB(0x1c1c1c);
    p.fieldBottom = VIRGB(0x212121);
    p.fieldEdgeTop = VIRGB(0x0c0c0c);
    p.fieldEdge = VIRGB(0x565656);
    p.icon = VIRGB(0xd2d2d2);
    p.disabledIcon = VIRGB(0x646464);
    p.iconLight = [UIColor colorWithWhite:0 alpha:0.6];
    p.fieldIcon = VIRGB(0x9c9c9c);
    p.lock = VIRGB(0x6dbb63);
    p.text = VIRGB(0xe9e9e9);
    p.secondaryText = VIRGB(0x9c9c9c);
    p.placeholder = VIRGB(0x7c7c7c);
    p.accent = VIRGB(0x6fa8ea);
    p.divider = VIRGB(0x3c3c3c);
    p.page = VIRGB(0x141414);
    p.tileEdge = VIRGB(0x3d3d3d);
    p.tile = VIRGB(0x262626);
    p.tileBottom = VIRGB(0x1d1d1d);
    p.pageBar = VIRGB(0x202020);
    p.pageBarEdge = VIRGB(0x000000);
    p.chosen = VIRGB(0x2c435c);
    p.link = VIRGB(0x7fb0ea);
    p.ground = VIRGB(0x000000);
    p.menu = VIRGB(0x202124);
    p.menuEdge = VIRGB(0x4a4a4a);
    p.highlight = VIRGB(0x33465c);
  } else {
    p.frame = VIRGB(0x000000);
    p.frameBottom = VIRGB(0x2b2b2b);
    p.tabLine = VIRGB(0xfdfdfd);
    p.tabTop = VIRGB(0xf7f7f7);
    p.tabBottom = VIRGB(0xe4e4e4);
    p.backTabLine = VIRGB(0xf6f6f6);
    p.backTabTop = VIRGB(0xe0e0e0);
    p.backTabBottom = VIRGB(0xcacaca);
    p.backTabEdge = VIRGB(0x979797);
    p.barLine = VIRGB(0xffffff);
    p.barTop = VIRGB(0xe4e4e4);
    p.barBottom = VIRGB(0xcfcfcf);
    p.barEdge = VIRGB(0x8a8a8a);
    p.field = VIRGB(0xfdfdfd);
    p.fieldBottom = VIRGB(0xf7f7f7);
    p.fieldEdgeTop = VIRGB(0x919191);
    p.fieldEdge = VIRGB(0xa7a7a7);
    p.icon = VIRGB(0x666666);
    p.disabledIcon = VIRGB(0xb7b7b7);
    p.iconLight = [UIColor colorWithWhite:1 alpha:0.75];
    p.fieldIcon = VIRGB(0x848484);
    p.lock = VIRGB(0x3f9b35);
    p.text = VIRGB(0x222222);
    p.secondaryText = VIRGB(0x777777);
    p.placeholder = VIRGB(0xb0b0b0);
    p.accent = VIRGB(0x3b82d6);
    p.divider = VIRGB(0xd4d4d4);
    p.page = VIRGB(0xffffff);
    p.tileEdge = VIRGB(0xd9d9d9);
    p.tile = VIRGB(0xfefefe);
    p.tileBottom = VIRGB(0xf4f4f4);
    p.pageBar = VIRGB(0xf1f1f1);
    p.pageBarEdge = VIRGB(0xa2a2a2);
    p.chosen = VIRGB(0xcbddf0);
    p.link = VIRGB(0x3a78c3);
    p.ground = VIRGB(0xffffff);
    p.menu = VIRGB(0xffffff);
    p.menuEdge = VIRGB(0xa5a5a5);
    p.highlight = VIRGB(0xd5e3f4);
  }
  return p;
}

@end
