// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Whether a thread that commits its transaction of Core Animation's (as the
// GPU's thread does for the storage of the window's frames, in ANGLE's
// WindowSurfaceEAGL.mm) lays out what the main thread has changed by then and
// not committed yet: layoutSubviews would run on the wrong thread.
//
//     ca_probe

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <pthread.h>
#include <stdio.h>

// QuartzCore's own, as a UIWindow has one.
@interface NSObject (VIContext)
+ (id)remoteContextWithOptions:(NSDictionary*)options;
+ (id)localContext;
- (void)setLayer:(CALayer*)layer;
@end

@interface VILayer : CALayer
@end

static int g_wrong = 0;

@implementation VILayer
- (void)layoutSublayers {
  g_wrong += !pthread_main_np();
  printf("    %s is laid out by the %s thread\n", self.name.UTF8String,
         pthread_main_np() ? "main" : "OTHER");
  [super layoutSublayers];
}
@end

static void* CommitNewContents(void* layer) {
  @autoreleasepool {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap =
        CGBitmapContextCreate(NULL, 16, 16, 8, 64, space,
                              (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
    CGImageRef image = CGBitmapContextCreateImage(bitmap);
    ((CALayer*)layer).contents = (id)image;
    [CATransaction flush];
    CGImageRelease(image);
    CGContextRelease(bitmap);
    CGColorSpaceRelease(space);
  }
  return NULL;
}

static void Probe(const char* what, id context) {
  printf("%s context: %s\n", what, context ? "yes" : "none");
  if (!context) {
    return;
  }
  VILayer* window = [VILayer layer];
  VILayer* view = [VILayer layer];
  CALayer* frames = [CALayer layer];
  window.name = @"the window";
  view.name = @"the page's view";
  window.frame = CGRectMake(0, 0, 100, 100);
  view.frame = window.frame;
  frames.frame = window.frame;
  [window addSublayer:view];
  [view addSublayer:frames];
  [context setLayer:window];
  printf("  the main thread commits its layers:\n");
  [CATransaction flush];

  view.frame = CGRectMake(0, 0, 200, 50);
  [view setNeedsLayout];
  [window setNeedsLayout];
  printf("  it changes them; another thread commits new contents:\n");
  pthread_t thread;
  pthread_create(&thread, NULL, CommitNewContents, frames);
  pthread_join(thread, NULL);
  printf("  the main thread commits:\n");
  [CATransaction flush];
  [context setLayer:nil];
  [CATransaction flush];
}

int main(void) {
  @autoreleasepool {
    Class context = NSClassFromString(@"CAContext");
    Probe("A local", [context respondsToSelector:@selector(localContext)]
                         ? [context localContext]
                         : nil);
    Probe("The render server's",
          [context respondsToSelector:@selector(remoteContextWithOptions:)]
              ? [context remoteContextWithOptions:@{}]
              : nil);
  }
  printf("%s\n", g_wrong ? "WRONG: laid out by a thread that only committed"
                         : "Each thread lays out its own changes only.");
  return g_wrong ? 1 : 0;
}
