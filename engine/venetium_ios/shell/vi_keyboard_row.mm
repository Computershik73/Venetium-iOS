// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The keys over the keyboard in the address bar, as Chrome for iOS had them on
// iOS 6. UIKit's keyboard for addresses has no space bar, and what is typed
// here is as often a search: so it is the usual keyboard, and what an address
// needs is in a row over it.

#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

constexpr CGFloat kPhoneHeight = 44;
constexpr CGFloat kPadHeight = 56;

// The ending of the addresses of whoever reads the interface's language, beside
// ".com"; none for those of many countries.
NSString* EndingOfLanguage() {
  NSDictionary* endings = @{
    @"be" : @".by",
    @"bg" : @".bg",
    @"cs" : @".cz",
    @"de" : @".de",
    @"el" : @".gr",
    @"es" : @".es",
    @"fa" : @".ir",
    @"fr" : @".fr",
    @"he" : @".il",
    @"hi" : @".in",
    @"hu" : @".hu",
    @"id" : @".id",
    @"it" : @".it",
    @"ja" : @".jp",
    @"kk" : @".kz",
    @"ko" : @".kr",
    @"nl" : @".nl",
    @"pl" : @".pl",
    @"pt" : @".br",
    @"ro" : @".ro",
    @"ru" : @".ru",
    @"th" : @".th",
    @"tr" : @".tr",
    @"uk" : @".ua",
    @"uz" : @".uz",
    @"vi" : @".vn",
    @"zh-Hans" : @".cn",
    @"zh-Hant" : @".tw",
  };
  return [endings objectForKey:VICurrentLanguage()];
}

UIImage* Key(BOOL dark, BOOL pressed) {
  constexpr CGFloat kHeight = 36;
  UIGraphicsBeginImageContextWithOptions(CGSizeMake(15, kHeight), NO, 0);
  // (Its foot, then its face.)
  const BOOL flat = VISystemIsFlat();
  const CGFloat radius = 5;
  const CGFloat foot = flat ? VIHairline() * 2 : 1.5;
  [[UIColor colorWithWhite:0 alpha:flat ? 0.35 : 0.55] setFill];
  [[UIBezierPath
      bezierPathWithRoundedRect:CGRectMake(0, foot, 15, kHeight - foot)
                   cornerRadius:radius] fill];
  UIBezierPath* face = [UIBezierPath
      bezierPathWithRoundedRect:CGRectMake(0, 0, 15, kHeight - foot)
                   cornerRadius:radius];
  [face addClip];
  if (flat) {
    [VIRGB(dark ? (pressed ? 0x3a3a3a : 0x5a5a5a)
                : (pressed ? 0xadb4be : 0xffffff)) setFill];
    UIRectFill(CGRectMake(0, 0, 15, kHeight));
  } else {
    UIColor* top = VIRGB(pressed ? 0xc4c5ca : 0xfafafb);
    UIColor* bottom = VIRGB(pressed ? 0xb3b4ba : 0xdbdbe0);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    NSArray* colors =
        @[ (__bridge id)top.CGColor, (__bridge id)bottom.CGColor ];
    CGGradientRef gradient =
        CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, nullptr);
    CGContextDrawLinearGradient(UIGraphicsGetCurrentContext(), gradient,
                                CGPointZero, CGPointMake(0, kHeight), 0);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(space);
  }
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return [image
      resizableImageWithCapInsets:UIEdgeInsetsMake(17, 7, kHeight - 18, 7)];
}

}  // namespace

// (It may make the keyboard's sound.)
@interface VIKeyRow : UIView <UIInputViewAudioFeedback>
@end

@implementation VIKeyRow {
  __weak UITextField* _field;
  void (^_typed)(void);
  NSMutableArray* _keys;
  BOOL _dark;
}

- (instancetype)initWithField:(UITextField*)field typed:(void (^)(void))typed {
  const CGFloat height = VIIsPad() ? kPadHeight : kPhoneHeight;
  if ((self = [super initWithFrame:CGRectMake(0, 0, 320, height)])) {
    _field = field;
    _typed = [typed copy];
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    // As the keyboard below it (the field's keyboardAppearance).
    _dark = field.keyboardAppearance == UIKeyboardAppearanceAlert;
    self.backgroundColor = VISystemIsFlat() ? VIRGB(_dark ? 0x2b2b2b : 0xd1d5db)
                           : _dark ? [UIColor colorWithWhite:0.07 alpha:0.92]
                                   : VIRGB(0x9b9da7);
    UIView* line =
        [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, VIHairline())];
    line.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    line.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    [self addSubview:line];
    NSMutableArray* texts =
        [NSMutableArray arrayWithObjects:@":", @".", @"-", @"/", nil];
    if (NSString* ending = EndingOfLanguage()) {
      [texts addObject:ending];
    }
    [texts addObject:@".com"];
    _keys = [NSMutableArray array];
    UIImage* usual = Key(_dark, NO);
    UIImage* pressed = Key(_dark, YES);
    UIColor* color =
        _dark && VISystemIsFlat() ? [UIColor whiteColor] : [UIColor blackColor];
    for (NSString* text in texts) {
      UIButton* key = [UIButton buttonWithType:UIButtonTypeCustom];
      [key setTitle:text forState:UIControlStateNormal];
      [key setTitleColor:color forState:UIControlStateNormal];
      key.titleLabel.font = VISystemIsFlat() ? [UIFont systemFontOfSize:17]
                                             : [UIFont boldSystemFontOfSize:16];
      [key setBackgroundImage:usual forState:UIControlStateNormal];
      [key setBackgroundImage:pressed forState:UIControlStateHighlighted];
      [key addTarget:self
                    action:@selector(keyDown)
          forControlEvents:UIControlEventTouchDown];
      [key addTarget:self
                    action:@selector(keyTapped:)
          forControlEvents:UIControlEventTouchUpInside];
      [self addSubview:key];
      [_keys addObject:key];
    }
  }
  return self;
}

- (BOOL)enableInputClicksWhenVisible {
  return YES;
}

- (void)keyDown {
  [[UIDevice currentDevice] playInputClick];
}

- (void)keyTapped:(UIButton*)key {
  [_field insertText:[key titleForState:UIControlStateNormal]];
  if (_typed) {
    _typed();
  }
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  const CGFloat gap = VIIsPad() ? 16 : 9;
  const NSUInteger count = _keys.count;
  const CGFloat width =
      MIN(VIIsPad() ? 60 : 44, floor((size.width - gap * (count + 1)) / count));
  CGFloat x = floor((size.width - count * width - (count - 1) * gap) / 2);
  for (UIButton* key in _keys) {
    key.frame = CGRectMake(x, floor((size.height - 36) / 2), width, 36);
    x += width + gap;
  }
}

@end

UIView* VIKeyboardRow(UITextField* field, void (^typed)(void)) {
  return [[VIKeyRow alloc] initWithField:field typed:typed];
}
