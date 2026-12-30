// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_info_bar.h"

#import <QuartzCore/QuartzCore.h>

#include <math.h>

#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_look.h"
#import "venetium_ios/shell/vi_strings.h"

namespace {

constexpr CGFloat kRow = 54;
constexpr CGFloat kButtonRow = 44;
constexpr CGFloat kButtonHeight = 32;
constexpr CGFloat kSide = 12;
constexpr CGFloat kIcon = 24;
constexpr CGFloat kClose = 40;
constexpr CGFloat kGap = 8;
constexpr CGFloat kProgress = 3;

// (From this width on the buttons are in the text's own row.)
BOOL IsWide(CGFloat width) {
  return width >= 600;
}

UIFont* ButtonFont() {
  return [UIFont boldSystemFontOfSize:14];
}

CGFloat ButtonWidth(NSString* title) {
  return MAX(74, ceil([title sizeWithFont:ButtonFont()].width) + 26);
}

}  // namespace

@implementation VIInfoBar {
  UIImageView* _ground;
  UIImageView* _iconView;
  UILabel* _textLabel;
  UILabel* _detailLabel;
  UIView* _progressTrack;
  UIView* _progressLine;
  UIButton* _close;
  NSMutableArray* _buttonViews;
}

@synthesize icon = _icon;
@synthesize text = _text;
@synthesize detail = _detail;
@synthesize wraps = _wraps;
@synthesize progress = _progress;
@synthesize buttons = _buttons;
@synthesize tapped = _tapped;
@synthesize touched = _touched;
@synthesize closed = _closed;

- (instancetype)initWithIcon:(VIIcon)icon {
  if ((self = [super initWithFrame:CGRectMake(0, 0, 320, kRow)])) {
    _icon = icon;
    _progress = NAN;
    _buttonViews = [NSMutableArray array];
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.3;
    self.layer.shadowRadius = 3;
    self.layer.shadowOffset = CGSizeMake(0, -1);
    _ground = [[UIImageView alloc] init];
    [self addSubview:_ground];
    _progressTrack = [[UIView alloc] init];
    [self addSubview:_progressTrack];
    _progressLine = [[UIView alloc] init];
    [_progressTrack addSubview:_progressLine];
    _iconView = [[UIImageView alloc] init];
    [self addSubview:_iconView];
    _textLabel = [[UILabel alloc] init];
    _textLabel.backgroundColor = [UIColor clearColor];
    _textLabel.font = [UIFont systemFontOfSize:15];
    [self addSubview:_textLabel];
    _detailLabel = [[UILabel alloc] init];
    _detailLabel.backgroundColor = [UIColor clearColor];
    _detailLabel.font = [UIFont systemFontOfSize:12];
    [self addSubview:_detailLabel];
    _close = [UIButton buttonWithType:UIButtonTypeCustom];
    [_close addTarget:self
                  action:@selector(closeTapped)
        forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_close];
    [self paint];
  }
  return self;
}

- (void)paint {
  VIPalette* palette = [VIPalette current];
  _ground.image = VIToolbarImage(YES);
  _iconView.image =
      VIBarIconImage(_icon, kIcon, palette.icon, palette.iconLight);
  _textLabel.textColor = palette.text;
  _detailLabel.textColor = palette.secondaryText;
  _progressTrack.backgroundColor = palette.barEdge;
  _progressLine.backgroundColor = palette.accent;
  [_close setImage:VIBarIconImage(VIIconClose, 14, palette.icon,
                                  palette.iconLight)
          forState:UIControlStateNormal];
  [_close setBackgroundImage:VIPressedImage()
                    forState:UIControlStateHighlighted];
  _close.accessibilityLabel = L(@"Close");
  for (NSUInteger i = 0; i < _buttonViews.count; ++i) {
    UIButton* button = [_buttonViews objectAtIndex:i];
    [button setBackgroundImage:VIButtonImage(i == 0, NO)
                      forState:UIControlStateNormal];
    [button setBackgroundImage:VIButtonImage(i == 0, YES)
                      forState:UIControlStateHighlighted];
    [button setTitleColor:i == 0 ? [UIColor whiteColor] : palette.text
                 forState:UIControlStateNormal];
  }
  [self setNeedsLayout];
}

- (void)setIcon:(VIIcon)icon {
  if (_icon != icon) {
    _icon = icon;
    VIPalette* palette = [VIPalette current];
    _iconView.image =
        VIBarIconImage(_icon, kIcon, palette.icon, palette.iconLight);
  }
}

- (void)setText:(NSString*)text {
  _text = [text copy];
  _textLabel.text = text;
}

- (void)setDetail:(NSString*)detail {
  const BOOL other = _wraps || (_detail.length > 0) != (detail.length > 0);
  _detail = [detail copy];
  _detailLabel.text = detail;
  if (other) {
    [self setNeedsLayout];
  }
}

- (void)setWraps:(BOOL)wraps {
  _wraps = wraps;
  [self setNeedsLayout];
}

- (void)setProgress:(double)progress {
  _progress = progress;
  [self layoutProgress];
}

- (void)setButtons:(NSArray*)buttons {
  if ([buttons isEqualToArray:_buttons]) {
    return;
  }
  _buttons = [buttons copy];
  for (UIView* view in _buttonViews) {
    [view removeFromSuperview];
  }
  [_buttonViews removeAllObjects];
  for (NSString* title in _buttons) {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.titleLabel.font = ButtonFont();
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumFontSize = 11;
    [button setTitle:title forState:UIControlStateNormal];
    button.tag = _buttonViews.count;
    [button addTarget:self
                  action:@selector(buttonTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:button];
    [_buttonViews addObject:button];
  }
  [self paint];
}

// The buttons are in the text's row where they leave it room: on a wide bar, and
// a single one beside a text of one line.
- (BOOL)hasButtonRowForWidth:(CGFloat)width {
  return _buttons.count > (_wraps ? 0 : 1) && !IsWide(width);
}

- (CGFloat)buttonsWidth {
  CGFloat width = 0;
  for (NSString* title in _buttons) {
    width += ButtonWidth(title) + kGap;
  }
  return width;
}

- (CGFloat)textWidthForWidth:(CGFloat)width {
  const CGFloat beside =
      [self hasButtonRowForWidth:width] ? 0 : [self buttonsWidth];
  return MAX(40, width - 2 * kSide - kIcon - 10 - kClose + kSide - beside);
}

// (As many lines as are needed, up to four.)
- (CGFloat)textHeightForWidth:(CGFloat)width {
  if (!_wraps) {
    return 20;
  }
  const CGSize size =
      [_text sizeWithFont:_textLabel.font
          constrainedToSize:CGSizeMake([self textWidthForWidth:width], 80)
              lineBreakMode:NSLineBreakByWordWrapping];
  return MAX(20, ceil(size.height));
}

- (CGFloat)detailHeightForWidth:(CGFloat)width {
  if (!_detail.length) {
    return 0;
  }
  if (!_wraps) {
    return 16;
  }
  const CGSize size =
      [_detail sizeWithFont:_detailLabel.font
          constrainedToSize:CGSizeMake([self textWidthForWidth:width], 48)
              lineBreakMode:NSLineBreakByWordWrapping];
  return MAX(16, ceil(size.height));
}

- (CGFloat)heightForWidth:(CGFloat)width {
  const CGFloat text = [self textHeightForWidth:width] +
                       [self detailHeightForWidth:width] + 16;
  return MAX(kRow, text) + ([self hasButtonRowForWidth:width] ? kButtonRow : 0);
}

- (void)layoutProgress {
  const BOOL shown = !isnan(_progress);
  _progressTrack.hidden = !shown;
  if (shown) {
    const CGFloat width = self.bounds.size.width;
    _progressTrack.frame = CGRectMake(0, 0, width, kProgress);
    _progressLine.frame =
        CGRectMake(0, 0, width * MAX(0, MIN(1, _progress)), kProgress);
  }
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  self.layer.shadowPath = [UIBezierPath bezierPathWithRect:self.bounds].CGPath;
  _ground.frame = self.bounds;
  [self layoutProgress];
  const BOOL below = [self hasButtonRowForWidth:size.width];
  const CGFloat row = size.height - (below ? kButtonRow : 0);
  _iconView.frame =
      CGRectMake(kSide, floor((row - _iconView.image.size.height) / 2), kIcon,
                 _iconView.image.size.height);
  _close.frame =
      CGRectMake(size.width - kClose, floor((row - 44) / 2), kClose, 44);
  CGFloat end = size.width - kClose;
  if (below) {
    // (As wide as each other.)
    const NSUInteger count = _buttonViews.count;
    const CGFloat width =
        floor((size.width - 2 * kSide - (count - 1) * kGap) / count);
    CGFloat x = size.width - kSide - width;
    for (UIButton* button in _buttonViews) {
      button.frame = CGRectMake(x, row - 2, width, kButtonHeight);
      x -= width + kGap;
    }
  } else {
    for (NSUInteger i = 0; i < _buttonViews.count; ++i) {
      const CGFloat width = ButtonWidth([_buttons objectAtIndex:i]);
      end -= width;
      [[_buttonViews objectAtIndex:i]
          setFrame:CGRectMake(end, floor((row - kButtonHeight) / 2), width,
                              kButtonHeight)];
      end -= kGap;
    }
  }
  const CGFloat left = kSide + kIcon + 10;
  const CGFloat width = [self textWidthForWidth:size.width];
  const CGFloat height = [self textHeightForWidth:size.width];
  const CGFloat below_it = [self detailHeightForWidth:size.width];
  const CGFloat all = height + below_it;
  const CGFloat top = floor((row - all) / 2);
  _textLabel.numberOfLines = _wraps ? 0 : 1;
  _textLabel.lineBreakMode =
      _wraps ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingMiddle;
  _textLabel.frame = CGRectMake(left, top, width, height);
  _detailLabel.numberOfLines = _wraps ? 0 : 1;
  _detailLabel.frame = CGRectMake(left, top + height, width, below_it);
}

- (void)buttonTapped:(UIButton*)button {
  if (_tapped) {
    // (It may let go of the bar.)
    void (^tapped)(NSUInteger) = _tapped;
    tapped(button.tag);
  }
}

- (void)closeTapped {
  void (^closed)(void) = _closed;
  [[VIBrowserController sharedController] hideInfoBar:self];
  if (closed) {
    closed();
  }
}

// (Not through to the page.)
- (void)touchesBegan:(NSSet*)touches withEvent:(UIEvent*)event {
}

- (void)touchesEnded:(NSSet*)touches withEvent:(UIEvent*)event {
  if (_touched) {
    void (^touched)(void) = _touched;
    touched();
  }
}

@end
