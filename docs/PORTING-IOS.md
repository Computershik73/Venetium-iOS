# Porting Venetium to iOS 5 and later

Venetium is Chromium 150 (Blink and V8, not WebKit) for old ARM devices: the
desktop [Venetium](https://github.com/hamed7ir/venetium) for 32-bit ARM
Windows tablets, [venetium-w10m](https://github.com/Computershik73/venetium-w10m) for Windows 10 Mobile.
This is the same engine for iPhones and iPads from iOS 5 on: 32-bit (armv7)
devices from the iPhone 3GS and iPad 1 to the iPhone 5c on iOS 5 to 10, and
64-bit (arm64) ones from the iPhone 5s.

Apple requires WebKit of every browser in the App Store; a jailbroken device
(or TrollStore) runs anything. Every browser engine an old iOS has is the
WebKit it shipped with, frozen at that version.

## What comes from where

**[Blinker Fluid](https://github.com/Nodesclock/Blinker-Fluid)** (Chromium
M149, Blink + V8, arm64, iOS 14+; its legacy package iOS 12+): that Blink on
iOS can run without BrowserEngineKit (iOS 17.4+), in one process, and how.
Upstream Chromium's iOS Blink port launches the renderer, GPU and network
services as BrowserEngineKit process extensions and hands layers between
them through BELayerHierarchy. Blinker Fluid
- runs everything in the browser process (`--single-process`, no extension
  bundles),
- makes `CALayerFrameSinkProvider` (the web content's `UIView`) a plain
  `UIView` instead of a `BELayerHierarchyHostingView`, and has the GPU
  thread attach its `CALayer` to that view directly, in process,
- weak-links BrowserEngineKit and the other frameworks newer than its oldest
  iOS, uses plain `kevent64` instead of BrowserEngineCore's,
- reserves smaller PartitionAlloc pools where the address space is tight
  (`BLINKER_LEGACY_IOS_ADDRESS_SPACE`),
- builds its iOS 12 package with Xcode, for arm64, with ANGLE on Metal.

Of that, iOS 5 has nothing past the first idea: no arm64 on most of its
devices, no Metal, no thread-local variables in dyld, no
`os_unfair_lock`/`os_log`/`clock_gettime`. The engine here is built the way
Blinker Fluid is (Chromium's own `use_blink` iOS port, one process), with the
rest made for iOS 5 (below).

**[venetium-w10m](https://github.com/Computershik73/venetium-w10m)**: Chromium 150.0.7871.222 (the same release); the engine as
a library under a native shell; the patch series workflow; 32-bit ARM V8;
later its ad blocker and Chrome-for-Android interface.

**[Troubadour](https://github.com/Computershik73/Troubadour)** (youtube-ios): building for iOS 5 to the
current iOS from WSL 2 with theos; its SDK fixes and the traps of old dyld,
ldid and dpkg, which the shell app reuses.

## The toolchain

Everything runs in WSL 2. Chromium's own clang (LLVM 23, Linux) compiles;
theos' cctools-port **ld64-609** links (Xcode linked armv7 with ld64, with
branch islands for Thumb's 16 MB calls).

### Two SDKs

- **Compiled against iPhoneOS26.2.sdk** (`VI_SDK`, from
  github.com/xybp888/iOS-SDKs): the headers Chromium 150 is written for
  (BrowserEngineKit's, Metal's of iOS 17, `sys/fileport.h`...). Its `.tbd`
  stubs still list armv7, but they are regenerated: they lost Apple's `$ld$`
  directives.
- **Linked against iPhoneOS16.5.sdk** (theos'; `VI_LINK_SDK` is a copy of it
  in links, with the frameworks only 26.2 has added): Apple's own stubs,
  whose `$ld$add$os5.x$` and `$ld$hide$os5.x$` directives put a symbol where
  iOS 5 has it: `NSObject` in CoreFoundation (libobjc from iOS 6),
  `NSURLConnection` and its kin in Foundation (CFNetwork later), and no
  `__atomic_*` in libSystem (compiler-rt's instead). Linked against 26.2's,
  dyld on iOS 5 would refuse the program for any of them.
- What 26.2's headers have and 16.5's stubs lack (APIs of iOS 17 and later)
  is weak by availability; `-undefined dynamic_lookup` lets the link through
  and dyld looks it up at run time, finding nothing on an old iOS.
  `tools/check-imports.py` checks that every such import is weak.
- Every framework iOS 5 does not have (Metal, VideoToolbox, LocalAuthentication,
  BrowserEngineKit...) is a weak link (`-weak_framework`, by
  `linker_driver.py`'s `weak_frameworks_except`): dyld leaves it out instead
  of refusing to start.

### Compiled for iOS 9, linked for iOS 5

clang refuses `thread_local` below iOS 9 on 32-bit ARM ("thread-local storage
is not supported for the current target") even with `-femulated-tls`, and
Chromium is full of `thread_local`. So:

- code is compiled for `armv7-apple-ios9.0` with `-femulated-tls`
  (`ios_deployment_target = "9.0"`, `ios_emulated_tls = true`): a
  thread_local is a slot behind `__emutls_get_address` (a pthread key). The
  objects' destructors run from another key (compat/tlv_atexit.c, dyld's
  `_tlv_atexit` of iOS 9), which libpthread usually calls after emutls's in
  each round of a thread's end: emutls is built to free its memory in the
  last round only (tools/build-clang-builtins.sh), else the destructors ran
  on freed memory, and a worker thread's end crashed now and then;
- binaries are linked for `armv7-apple-ios5.0` (`ios_link_deployment_target`):
  `LC_VERSION_MIN_IPHONEOS 5.0`, and an executable starts from
  `crt1.3.1.o` (`LC_UNIXTHREAD`; iOS 5 has no `LC_MAIN`);
- the Objective-C runtime is iOS 5's (`-fobjc-runtime=ios-5.0`): no
  `objc_alloc` (iOS 8) for `+alloc`, no iOS 6 property setters;
- dispatch objects are not Objective-C objects before iOS 6
  (`OS_OBJECT_USE_OBJC=0`): ARC must not retain them;
- `-faligned-allocation`: the build's libc++ has aligned `new`, the system's
  libc++abi has it from iOS 11.

The price: what came in iOS 6 to 9 is not flagged by the compiler (it
believes iOS 9 is the oldest) and is a strong reference, which dyld refuses
to start the program over. What came after 9 is a weak reference, called
without asking. A method of iOS 6 to 9 on a class iOS 5 has is worse: no
import shows it, and on iOS 5 it is an "unrecognized selector".

So every framework is linked weak (`-weak_framework`, by
`linker_driver.py`'s `weak_frameworks_except`): a framework iOS 5 lacks is
left out, and a symbol it lacks is NULL, a class nil (a subclass of it is
ignored by the runtime). A NULL constant is read through a NULL address, so
the constants the engine reads on iOS 5's paths are defined in compat with
the system's values, and the functions there call the system's where it has
them. libSystem stays a plain link: what it lacks is in compat. Found by:

- `tools/check-imports.py BINARY`: the imports, by library; with
  `--sdk "$VI_SDK"`, when each came, by the SDK's headers (a strong import
  newer than iOS 5 is a failure: dyld would stop);
- `tools/lint-ios5.py`: the Objective-C files compiled again for iOS 5, only
  for clang's `-Wunguarded-availability` (thread_local defined away): every
  use of an API newer than iOS 5 and up to 9, by file and line;
- `tools/lint-ios5.py --log BUILD-LOG`: the same warnings of the build itself
  (APIs newer than 9), from its log;
- `tools/weak-uses.sh`: for each weak import newer than iOS 5 that is data
  or a function, where the sources name it.

and handled one by one, below.

The lists still have to be read, and three places were missed: ones only a
page gets to, which no start and no everyday site ran into. A user's crash
reports showed the first (an iPad 4 on iOS 6.1.3: SIGSEGV at address 0 in
`GameControllerDataFetcherMacImpl::RegisterOnMainThread`, four times, three
of them ten seconds apart as each start opened the page again). The
GameController framework is iOS 7's; where it is missing, the names of its
notifications are NULL, and registering for them read address 0 as soon as
a page asked for the gamepads: a game's page (PICO-8's player asks in every
frame), but also any page with a counter's script that asks to tell one
browser from another (Yandex Metrika's does). Reading the list again for
that kind (a constant read or a function called without asking, where only
a page leads) found three more: the cameras' list, a MIME type's extensions
and VideoToolbox's HEVC, in the table below (patch 0075). None of the three
was seen to crash; each reads a NULL constant or calls a NULL function the
same way. The fix is not run on a device yet.

`@available(iOS N, *)` with N up to 9 is no check at all: clang folds it to
true for anything at or below the deployment target. Below iOS 10, ask the
runtime: `respondsToSelector:`, `NSClassFromString`, a function's address.

### libclang_rt.ios.a

The Linux clang package has no Darwin runtime; every Apple link names
`lib/clang/23/lib/darwin/libclang_rt.ios.a`. `tools/build-clang-builtins.sh`
compiles compiler-rt's builtins at the clang's revision into it (armv7 and
arm64), among them `__emutls_get_address` and `__isPlatformVersionAtLeast`
(`@available`), which iOS 5's libSystem lacks.

### Rust

Chromium compiles Rust's std itself. rustc's own `armv7s-apple-ios` is for
the A6 (hardware division, VFPv4); the A4 and A5 have neither.
`build/rust/targets/armv7-apple-ios.json` is armv7s-apple-ios with the
Cortex-A8, VFPv3 and NEON, and without native thread-locals (std keeps them
in pthread keys). GN passes it by path (`rust_abi_target_spec`).

### The compatibility layer (engine/venetium_ios/compat)

What iOS 5 lacks and the engine's code calls, defined in the engine itself,
hidden: every reference in the engine binds to it (two-level namespace)
instead of to a system library that does not have it. Each calls the
system's own where it exists (`dlsym`, which does not see hidden symbols)
and otherwise does the same with what iOS 5 has:

| | iOS | instead |
|---|---|---|
| `_tlv_atexit` (thread_local destructors) | 9 | a pthread key's destructor |
| `clock_gettime` | 10 | `gettimeofday`, `mach_absolute_time`; CPU time by `thread_info`, `getrusage` |
| `os_unfair_lock_*` | 10 | a lock of our own in the same 32 bits: a waiter looks on for some 10 microseconds, then sleeps on a semaphore; given up, it is handed to who has waited longest. On iOS 10 it is the system's own, asked only for what that iOS knows: PartitionAlloc's "adaptive spin" is iOS 13's, and libplatform ends the process for an option it does not know (every start on iOS 10, up to .23) |
| `aligned_alloc` | 13 | `posix_memalign` |
| `CCRandomGenerateBytes` | 8 | `arc4random_buf` |
| `pthread_set_qos_class_self_np` | 8 | the kernel's importance of a thread (`THREAD_PRECEDENCE_POLICY`); on 8 and 9 the system's, but utility for background: the lock above does not lend a thread its waiters' class |
| `abort_report_np` | 11 | `fprintf` and `abort` |
| `openat`, `fstatat`, `unlinkat`, `mkdirat`, `readlinkat`, `fdopendir` | 8 | the directory's path (`F_GETPATH`) joined to the name |
| `CFRunLoopTimerSetTolerance` | 7 | nothing |
| `qos_class_self`, `pthread_override_qos_class_*_np` | 8 | the class set; the thread waited for gets the waiter's importance until the wait ends |
| `__exp10`, `__sincos_stret` (clang's, for iOS 7+) | 7 | `pow`, `sin` and `cos` |
| `__memcpy_chk` and kin (`_FORTIFY_SOURCE`) | ? | a size check, `memcpy` |
| `__ulock_wait`, `__ulock_wake` (libc++'s atomic wait) | 10 | a short sleep |
| `change_fdguard_np`, `guarded_close_np` | ? | unguarded descriptors |
| `dirfd` | ? | the `DIR`'s descriptor |
| `mach_vm_map` (V8) | ? | `vm_map` |
| `vm_kernel_page_size` | 7 | `vm_page_size` |
| `os_log` (ANGLE, TFLite), `os_release` | 10, 8 | a log nothing is written to |
| `NSFontAttributeName`, `NSURLIsExcludedFromBackupKey`, `kCGColorSpaceSRGB` | 6, 5.1, 9 | the same values |
| `CTFontManagerCreateFontDescriptorFromData` (web fonts) | 7 (8: iOS 7's descriptor crashes CoreGraphics when its traits are read) | `CGFontCreateWithDataProvider`, registered |
| `CTFontCreateForStringWithLanguage` | 7 | `CTFontCreateForString` |
| `SecTrustCopyCertificateChain`, `SecTrustGetTrustResult`, `SecTrustSetOCSPResponse` | 15, 7, 7 | `SecTrustGetCertificateAtIndex`, `SecTrustEvaluate`, nothing |
| `UIAccessibilityConvertFrameToScreenCoordinates` | 7 | `convertRect:` |
| subscripting (`objectAtIndexedSubscript:`...) | 6 | added to the classes, as arclite did |
| `-[NSProcessInfo operatingSystemVersion]` | 8 | SystemVersion.plist |
| `-[UITouch force]`, `majorRadius` | 9, 8 | no pressure, a finger's width |
| `-[UIImage initWithData:scale:]` | 6 | `initWithCGImage:scale:orientation:` |
| `-[UIApplication beginBackgroundTaskWithName:...]` | 7 | without the name |
| `-[NSString sizeWithAttributes:]` and kin | 7 | `sizeWithFont:` |
| `-[UIDevice identifierForVendor]` | 6 | nil |

The methods are added at start-up to classes that lack them
(`compat/foundation_uikit.m`, built without ARC), as arclite added
subscripting.

`base/logging.cc` skips `os_log` (iOS 10) where the runtime is older than
compiled for (`IOS_LEGACY_RUNTIME`).

The engine's own calls of what came later, asked first (patches):

| where | needs | before, instead |
|---|---|---|
| `CADisplayLink` (viz's begin frames) | 10 (`targetTimestamp`, `preferredFramesPerSecond`) | `timestamp + duration * frameInterval`, `frameInterval` |
| touches (`UIEvent.modifierFlags`) | 13.4 | no modifiers |
| the keyboard's frame (the notification's screen; a window's `coordinateSpace`, which is `UIFocusItemContainer`'s) | 16.1, 12 | measured in the root view, on every iOS (patch 0070) |
| `<select>` (`UIContextMenuInteraction`) | 14 | a table, presented modally |
| `<input type=date>` (popover, `UIStackView`, styles) | 8, 9, 13.4 | a form sheet or the whole screen, frames |
| `<input type=file>` (`UTType`, document picker) | 14 | a photo of the library, as JPEG |
| a MIME type's extensions (`UTType`'s tag classes: a file input's `accept`, a download's name) | 14 | mime_util.cc's own table |
| the gamepads (GameController's notifications; a controller's `productCategory`, `haptics`, menu and home buttons) | 7; 13, 14 | no gamepads before iOS 14 |
| the cameras (`AVCaptureDeviceDiscoverySession` and its device types; `-[AVCaptureDevice isSuspended]`; the formats, `activeFormat`; VideoToolbox's rotation of a picture) | 10; 14; 7; 16 | a session's presets (media/capture/video/ios/camera_before_ios_14.h) |
| the microphone's list (`availableInputs`) | 7 | the default device, where `isInputAvailable` (`inputIsAvailable` on iOS 5) says there is one |
| `AVAudioSession` (routes, ports, options) | 6, 7, 10 | iOS 5's "current hardware" properties |
| location (`requestWhenInUseAuthorization`) | 8 | starting the updates asks |
| `NSURL.dataRepresentation` (about: URLs) | 9 | `absoluteString` |
| base's message pump (kqueue `EVFILT_MACHPORT` on a port, not a port set) | 9 | woken by `EVFILT_USER`; each watched port in a set of its own |
| base's message pump (`KEVENT_FLAG_IMMEDIATE`, which iOS 6's kernel takes for a wait) | 7 | a zero timeout |
| base's message pump of the threads that only run tasks (a CFRunLoop on iOS: one or two system calls for each task) | - | a semaphore, on every iOS (`base::MessagePumpSemaphore`) |
| the screen's bounds (`UIScreen.bounds`, portrait's before iOS 8, and after it for an app of an older SDK) | 8 | turned by the interface's orientation where they are not |
| where a finger that moves is (`-[UITouch locationInView:nil]`, in the window, which turns with the interface only from iOS 8 on, and not for an app of an older SDK) | 8 | turned the way the page's view is (patch 0125) |
| memory pressure events (`DISPATCH_SOURCE_TYPE_MEMORYPRESSURE`) | 8 | none |
| Skia's sRGB by name, variation axes attribute | 9, 11 | the device's RGB, `CTFontCopyVariationAxes` |
| V8's `OS::ArmUsingHardFloat` (Linux's only) | | soft-float calls, Apple's ARM ABI |
| `base::Time` explode (a 32-bit `time_t`) | | ICU's, as other 32-bit systems |
| HEVC in VideoToolbox (`CMVideoFormatDescriptionCreateFromHEVCParameterSets`; the decoder named HEVC on every iOS, which is what tells a page that HEVC plays) | 11 | no HEVC: a site that has both sends H.264 |
| `VTIsHardwareDecodeSupported` (the GPU process asks it at start) | 11 | H.264 where VideoToolbox's sessions are and the app is not sandboxed (to 1080p) |
| VideoToolbox's decompression sessions | 8 (private before: iOS 6 has them) | the same functions; an app's sandbox denies the decoder (`iokit-open AppleVXD390UserClient`) |
| `CMVideoFormatDescriptionCreateFromH264ParameterSets` | 7 | the parameter sets as the format's avcC atom |
| `CVBufferCopyAttachment` | 15 | `CVBufferGetAttachment`, retained |
| CoreVideo's and CoreMedia's color keys of BT.2020, P3, HDR, sRGB | 9 to 13 | the tables without them (a key iOS 9's is not weak to a compiler for iOS 9: its address is checked past an empty asm) |
| IOSurface (the public framework) | 11 | the private one's functions (compat/iosurface.c), its keys by value |
| Dawn's texture cache of an IOSurface shared image | | none (no Dawn without Metal) |
| CoreVideo's color primaries keys (FFmpeg's frames copied to IOSurfaces) | 9 | no copy (`--disable-gpu-memory-buffer-video-frames`) |
| a page's view taking the scroll view's gesture recognizers away (the next site's view set `scrollEnabled`) | 6 (iOS 5's scroll view holds its pan recognizer without a reference) | the scroll view keeps them (patch 0068) |

Linked for iOS 5, Venetium is an app of iOS 5's SDK to every later UIKit
(`LC_VERSION_MIN_IPHONEOS`: version 5.0, sdk 5.1), which keeps such an
app's world as it was: (With sdk 5.0, up to .24, an iPad's Retina screen was one
of a point to a pixel to it, UIScreen's `scale` 1: UIKit's own parts were sharp
all the same, and the pages drawn with a quarter of the pixels and enlarged. The
first such iPad came with 5.1. Reported by Arthur Fontana, issue 10; seen and
mended on an iPad 4 with iOS 10.3.4.) iOS 7 keeps its window out from under the status
bar; iOS 8 and later keep the screen's bounds and the keyboard's frame in
portrait's coordinates however the interface is turned. So "is this iOS
8?", asked by a method iOS 8 brought, is the wrong question for what an
old app gets, and what follows the answer may need a later iOS still:
the keyboard's frame was converted through `UIScreen.coordinateSpace`
(iOS 8) to the window's `coordinateSpace`, a property UIView has only
from iOS 12 (through `UIFocusItemContainer`, whose members clang's
availability warnings do not cover), and the keyboard ended the app on
iOS 8 to 11: the first tap in a page's text field, or in the address
bar. The frame is measured in the root view on every iOS, and the
screen's bounds are turned where they are taller than wide in a
landscape interface.

A finger was right where it touched a page first, which its view tells, and
wrong from then on: moves are measured in the window (so that a page does not
jump under a finger when the toolbar leaves), and that stays as in portrait.
In landscape a page scrolled when the finger went across it, not along, up to
.11; a user's film of a touch test showed it.

Upstream keeps a list of the fingers on a page and checks it: a finger that
ends without being in it, or begins while it is, ends the browser. UIKit does
not promise either to be told once and in order, with a menu or an alert that
comes up under a finger still down on the page, which is what a long press is.
A finger UIKit has lost is now cancelled for the page as the next one begins,
and one that is not in the list is passed over (patch 0126). For the same
reason UIKit may speak to a page's view whose page is gone, and asks for the
selected text as of a text field only where a field is edited.

The menu of a long press was a UIActionSheet up to .12, on an iPad a popover of
UIKit's. A user reported that a long press on text ended the browser and left
no report of it (iOS writes none once their folder is full, see [On the
device](#on-the-device)); the engine's part of it, with checks on, did not fail
on a PC. The menu is the interface's own now (VIContextMenu), as the toolbar's
is. Which of these it was is not known.

The same holds for a button inside a view with a tap recognizer: UIKit
lets the button have the tap from iOS 6 on, but only for an app linked
for iOS 6 or later. The tab switcher's cards (a tap selects the tab)
took the taps of their close buttons, which did nothing on any iOS; the
card's recognizer now refuses a touch on a control
(shell/vi_tab_stack.mm).

A page's view is the first responder whenever the page has the focus,
a text field or not, and UIKit shows a first responder's accessory view
without the keyboard too: the form toolbar (previous, next, Done) stayed
at the bottom of the screen over the address bar put there. It is the
accessory view only while a field is edited (patch 0076). Neither fix
is run on a device yet.

iOS 5's `dlsym` calls malloc. A function of compat looked its system
counterpart up at its first call, and the first contended lock of
PartitionAlloc's (`os_unfair_lock_lock_with_options`) did so inside malloc:
dlsym's malloc came back to the same lock, which called dlsym again, until a
thread's stack ran out (iPad 1, at start). A function is now marked looked up
before dlsym, and the locks' are looked up by the image's initializer, while
there is one thread.

### ld64-609

- `-no_warn_duplicate_libraries` is Xcode 15's: not passed on a Linux host.
- It refuses empty archives (the 8 bytes `!<arch>\n` GN writes for a target
  with nothing to archive): `linker_driver.py` leaves them out.

## The browser

`//venetium_ios:venetium` is content_shell (Chromium's minimal browser on
the content layer) as one executable, `Venetium`:

- one process: `--single-process --in-process-gpu` (shell/vi_main.cc);
- the GPU: no Metal before iOS 8 (none on 32-bit devices), on which ANGLE
  draws on iOS; ANGLE draws on the device's OpenGL ES 2.0 instead, through
  an EAGL back end of its GL renderer (`renderer/gl/eagl/`, after its CGL
  one: one EAGLContext, ANGLE's contexts virtualized on it; a window surface
  is the renderbuffer of the web view's CAEAGLLayer, presented with
  `presentRenderbuffer:`, without a depth or stencil buffer). Chromium picks it
  where `MTLCreateSystemDefaultDevice` gives nothing (`--use-angle=gles`):
  the display compositor (SkiaRenderer, Skia's Ganesh on GL) draws into that
  layer, without the IOSurfaces of the overlay presenter or CALayer overlays,
  which ANGLE's GL back end has none of; the pages' tiles are rasterized on
  the GPU (`--enable-gpu-rasterization`), video frames composited there.
  A frame redraws only what changed: the layer has retained backing, and
  ANGLE's EAGL window surface then has `eglPostSubBufferNV` (presenting the
  whole renderbuffer, the rest of it kept from the frames before), which
  viz's partial swap draws only the damage for.
  Pixels go to a texture in pieces of 1 MB, not in the 120 KB ones which
  macOS's drivers want (`uploadTextureDataInChunks`); a picture of many
  megabytes is not given in one, as the driver keeps a copy of what it was
  given until the GPU has it.
  Textures, not IOSurfaces, for tiles, video frames and canvases (switches
  in shell/vi_main.cc), ES 2.0 contexts where Chromium asks for 3.0
  (`FallbackToSWIfGLES3NotSupported` off), and Skia's shaders through ANGLE's
  translator: a passthrough program counts a fragment shader's samplers as
  the vertex shader's too, which has no texture units on an SGX under iOS 6.
  Skia's callbacks for finished GPU work need fence syncs to be asked
  whether the work is done, and OpenGL ES 2.0 through ANGLE had none: a
  submit then finishes the work (glFinish) and calls them all, but a check
  that came before one (the raster decoder's, of a canvas's queries, with
  a flush of the compositor's still to be submitted) asked a fence and
  ended the process ("Testing sync without sync support", on vkvideo.ru
  with a video playing). The check does what the submit does (patch 0071).
  A playing video asks for such a callback with each of its frames, so the
  GPU's thread waited for the GPU each time: 36 % of what it did while
  YouTube played 1920x1080, and with 60 frames a second there is no time for
  that. iOS 6 and later have fences in ES 2.0 too, by a name ANGLE did not
  look for (GL_APPLE_sync): it makes GL_NV_fence of them, a video's frame
  goes back to the decoder a frame later, and nothing waits. iOS 5 has none
  and goes on as before.
  In the background (which an app that gives OpenGL ES work is stopped in:
  `gpus_ReturnNotPermittedKillClient`) the pages are hidden (shell/
  vi_application.mm) and the GPU thread parks, its work finished, until the
  app is in the foreground again (content/gpu/in_process_gpu_thread_ios.mm).
  It parks 300 ms after the app has left: by then it has deleted the tiles
  and pictures that the hidden page let go of;
- H.264 in hardware: Chromium's VideoToolbox decoder, whose decompression
  sessions iOS 6 has (private before iOS 8), the format of an avcC atom
  before iOS 7; its frames, NV12 IOSurfaces, are textures without a copy
  (ANGLE's IOSurface pbuffers on EAGL: `texImageIOSurface:` into an R8 and an
  RG8 plane), and without a color space written on each, which only Apple's
  own compositor would read (a sixth of the GPU thread's time with
  1920x1080). The decoder writes into the same ten or so surfaces in turn, and
  the textures of each stay, as in CoreVideo's own cache of textures: made
  anew for each frame, they had the kernel map 3 MB for the GPU and unmap them
  30 or 60 times a second, a third of what the GPU's thread did
  (media/gpu/mac/video_toolbox_frame_converter.cc; the log says how many
  surfaces a video goes round; `--vi-new-video-images` for the old way). Only
  unsandboxed, as installed from the .deb (below); the .ipa's sandbox denies
  the decoder, and FFmpeg decodes there;
- while only a video changes, viz asks for the screen's frames at the video's
  rate (30 of 60 for 30 a second), which halves the work around each of its
  frames. A display link before iOS 10 fires at each 1st, 2nd, 3rd… frame of
  the screen, and from iOS 10 to 14 rounds what it is asked for to such a
  rate: a film of 24 frames a second got 20 and lost every sixth. A rate that
  does not divide 60 gets all 60 now;
- VideoToolbox's frames say that their transfer function is BT.709's, which
  Chromium on Apple's systems takes for a power of 1.961, as macOS does: the
  shader then takes six powers a pixel to come to sRGB, more than all the rest
  a PowerVR SGX does for a frame. Here it is taken for sRGB's, as Chromium
  takes it everywhere else (and the primaries of older videos for BT.709's):
  the shader only turns YUV into RGB;
- where FFmpeg decodes on a processor that hardly keeps up (an A4; an A5 above
  640x360), frames which no other is made from go without the deblocking
  filter (a tenth of the time), as in other players on such devices;
- the decoders of sound (Opus, and FFmpeg's AAC, whose transform has no
  assembly for these processors) do single floats by NEON (`+neonfp`): the A4
  takes ten cycles for each by VFP, and there are 3.4 million a second in a
  stereo Opus stream. An A5 takes the same time either way, about 2.5 % of a
  core; Opus's fixed-point version is no faster;
- sound goes out at 48 kHz, the rate of nearly every video's (Opus has no
  other), which iOS has to be asked for: these devices run at 44.1, and
  Chromium converted all of it, 8 % of a core of an A5's and the most any
  function of the engine's took while YouTube played
  (media/audio/ios/audio_session_manager_ios.mm);
- what is still converted (music at 44.1 kHz) goes by a loop of its own on
  32-bit ARM (`ResampleFrames`, media/base/sinc_resampler.cc): the common one
  waited two thirds of its time, for sums that each went on from the last one
  and for doubles on their way between the VFP and the core. Chromium's test
  of its quality finds the same errors to a hundredth of a decibel;
- installed from the .deb, the app is in /Applications, unsandboxed (as a
  jailbroken device's apps from Cydia), its own files (log, snapshots,
  nogpu, jitless, nolowend) in ~mobile/Library/Venetium; from the .ipa, in
  its sandbox, its Documents (shell/vi_main.cc). The last run's log is kept
  as venetium.previous.log, the two before as venetium.previous-2.log and
  -3.log: after a crash, what led to it;
- when iOS closes the app (UIKit's exit()), the tabs are saved and the
  process ends at once (`_exit`): exit()'s static destructors tore down an
  engine whose threads still ran, and each close left a crash report;
- a run marks its start (`starting` in Venetium's files, gone after a
  minute in front, or in the background). A start that finds the mark of
  the run before (it ended in that minute: a crash, or iOS ending the app
  for memory) puts an empty tab in front of the others instead of opening
  the selected tab's page again, and says so. A page that ends the app as
  it loads would else end every run that opens it again, and Venetium
  could not be started at all (shell/vi_browser.mm's restoreTabs). Not run
  on a device yet;
- cookies and the HTTP cache are kept (the profile's Network/Cookies and
  Cache, 80 MB), which content_shell holds in memory only: YouTube's page
  shows its player some 3 s sooner from the cache;
- a page's media plays with its sound before the page is touched
  (`--autoplay-policy=no-user-gesture-required`): content_shell keeps no
  record of the sites one watches media on, as Chrome does, and YouTube's
  player, unmuting itself, was paused instead;
- no lock on a file outlives what it locks for: iOS stops an app suspended in
  the background with a lock on a file outside an app's container
  (0xdead10cc), which all of an /Applications app's are. LevelDB's LOCK files
  only in the process's lock table (as on Fuchsia), SQLite's locking NORMAL
  with a rollback journal (not WAL, whose -shm stays locked), the quota
  database without its transaction of 30 s (each statement commits itself),
  and the locks that OpenGL ES's driver holds on the files of its shader cache
  for as long as it runs are let go of when the app leaves the screen
  (`UnlockDriverShaderCache`, content/gpu/in_process_gpu_thread_ios.mm).
  But for iOS 7, where this has been tried, a file stands in place of the
  cache's directory, so that there is no cache (shell/vi_main.cc);
- a 32-bit process's address space runs out before an iPad 2's memory does
  (some 760 MB below the shared cache, 120 of them the binary). How much
  there is depends on the iOS: the shared region starts at 0x30000000 on
  iOS 6, 0x2C000000 on iOS 7 and 0x20000000 on iOS 8 (a user's A6 device),
  and on an iPhone 4 with iOS 7 the process's map ends where the region
  does, at 0x40000000: 704 MB for everything, 435 of them free when the
  first page starts to load. That A6 device with iOS 8 (1 GB of memory) had
  the 512 MB below its shared region taken a few seconds after the start,
  and then got regions above it; whether a device of 512 MB with iOS 8
  has that room too is not known (the log's line "address space to ..."
  at the start tells of a device). Users' logs have that line since: an
  iPad 4 (A6X, 1 GB) with iOS 6.1.3 and a 1 GB iPhone both have a map to
  0x80000000, about 1400 MB of it free at the start, three times an
  iPhone 4's; an iPhone 4S (512 MB) with iOS 8.4.1 has one to 0x60000000,
  711 MB free at the start, its largest gap the 512 MB below the shared
  region. So:
  - iOS 6's fonts open only when used. CoreText opens every font file the
    system has, about 150 MB that stay mapped, in four cases:
    - listing the families, which Skia's CoreText font manager did when it
      was made, so it now lists them only when asked;
    - looking for a family the system has not, as for a page's "Segoe UI";
      Skia now checks UIKit's list of families first, which costs nothing;
    - looking for a font for a character no font of the cascade list has, as
      for an emoji newer than the system; Skia now checks the list's own
      character sets first, which open no font;
    - making a web font at a size (`CTFontCreateCopyWithAttributes`) when
      the page has another by the same PostScript name, as the parts of a
      font by alphabet have: CoreText looks for the name in the system. Before
      iOS 8 Skia now makes it from the web font's CGFont, which looks for
      nothing. And on iOS 5 and 6 a web font is no longer registered under
      its name to be a CTFont (a variable one still is), which kept it in
      memory until the app ended.

    (third_party/skia's SkFontMgr_mac_ct.cpp, SkScalerContext_mac_ct.cpp and
    SkTypeface_mac_ct.cpp.) sports.ru, an iPad 2: 137 MB less of the address
    space and half of the processor's time (29.3 and 16.3 s). It had been
    the end of the app a few heavy sites later (rutube.ru, lenta.ru,
    sports.ru, vk.com in one tab): 160 MB of memory free, but no 12 MB of
    addresses in one piece;
  - A glyph a font has not is no question for iOS 6's CoreText. HarfBuzz
    makes one picture of a flag's two letters or of a keycap's parts by Apple
    Color Emoji's `morx` table, gives the parts it is about to drop the
    number 0xFFFF, and asks how wide they are before it drops them. CoreText
    looked past the end of the font's `sbix` table for a picture of that
    number, and the app ended. Skia now answers itself (zero) for numbers
    the font does not have (SkScalerContext_mac_ct.cpp);
  - The buffers have smaller limits:
    - media buffered ahead: Android Go's limits, 30 MB of video and 4 MB of
      sound;
    - the tiles' memory: 48 MB on 512 MB, which is 16 screens of an iPad
      2's; 96 MB on 1 GB, whose screens have up to four times the pixels
      (with 48 MB an iPad 4's log had "tile memory limits exceeded, some
      content may not draw" 484 times in three minutes; not run on such a
      device since); 144 MB on 2 GB and more; 16 MB on 256 MB;
    - the GPU's cache of decoded images: half the tiles' memory.
  - A VideoToolbox frame's IOSurface is exported as shared memory only when
    its handle crosses mojo.
  - A region of shared memory is mapped once for all who ask for it. The
    browser's side and the page's side of each data pipe, picture and buffer
    had a mapping of their own, as in processes of their own, so the memory
    was there once and its addresses were taken twice (base/memory/
    shared_memory_mapper.cc): 85 MB on lenta.ru and 62 on gazeta.ru, now 45
    and 33 (the 32-bit Linux shell). A region that only reads is mapped
    apart. Data pipes are of 256 KB, not 512: up to 80 of them at a time had
    1 MB in them in all. And the check of a region's permissions maps its last
    page, not all of it: it wanted a second gap of the region's size, for a
    photograph of 12 megapixels 48 MB, and where there was none the app ended
    (once on an iPad 2: a page of large JPEGs after four heavy sites).
  - A picture whose pixels find no gap is left out of the page, as one that
    does not decode is, until the cache of pictures is emptied the next time.
    Chromium frees what it can, tries once more and then ends the process:
    elsewhere one page's, here the whole app (base/memory/
    discardable_memory_allocator.cc, cc's caches of decoded pictures, Skia's).
    What scripts ask for, an ArrayBuffer or a canvas, fails with an error by
    itself. (Both seen in the 32-bit Linux shell with mappings of 16 MB and
    more refused.)
  - Every 2 s the address space's free room and the device's free memory
    are measured. The room is the gaps between the regions and what is
    left after the last one, up to the map's end, which no call tells:
    it is found once, as the lowest address above the last region where
    a page cannot be mapped (a fixed mapping past the end is an invalid
    address). Without it the A6 device above was told of critical memory
    pressure every 5 s, with room left above its shared region. When
    either runs low, memory pressure is sent, as iOS's memory warning
    would be (iOS 5 to 7 tell Chromium of none):
    - moderate without a 16 MB gap or with less than 15% of the device's
      memory left: V8 starts to collect (the pages' dropped ArrayBuffers
      among the rest, a few MB each of YouTube's video);
    - critical without one of 6 MB or below 8%: Blink's and the GPU's
      caches let go too, and the tabs behind close their pages. (24 and 12
      MB until .19, when small gaps were found only by chance, below);
    - on 1 GB and more also by what iOS counts as the app's own: moderate from
      45% of the memory, critical from 52%. iOS ends an app at 57 to 68% there
      (585 MB on an iPad 4, by what others measured), however much is left;
    - none again, after 10 s without cause.

    What is left is iOS's own count (`kern.memorystatus_level`), which its
    warnings and its ending of apps go by. It was the process's memory in RAM
    against a third of the device's, but over half of that are the code's
    own pages, which iOS can drop: every page was "low on memory", and V8
    collected again and again. And the walk over the map's regions, 3000 of a
    heavy page's, took the kernel 330 ms on an iPad 2, a sixth of a core all
    the time: it is made once, and then a call each tells the address space
    in use and whether there is such a gap.

    It is said again after 10 s (critical: 5 s) only of what got worse,
    the level, 8 MB more in RAM or 8 MB less of room; of what stays as it
    is, after 60 s (20 s): a heavy page steady above a threshold gains
    nothing from a collection every 10 s, which on one slow core is the
    page's own time. (Blink dropped its fonts too at each such word, and had
    every page make its styles and its layout anew for it, a second and more
    on an A4 or A5: an iPhone 4 was told 29 times in seven minutes. The fonts
    stay now, what no page uses goes with V8's collection:
    `FontGlobalContext::OnReleaseMemory`.)

    UIKit's memory warning is critical memory pressure too.
    (shell/vi_platform_delegate.mm.)
  - PartitionAlloc's reservations go where the kernel's first fit puts them,
    not at random addresses (patch 0067). Its 32-bit bases are random from
    0.5 to 1.5 GB, and V8's and Oilpan's pages ask it too (gin's page
    allocator): in iOS's 1 GB they scattered the 2 MB super pages and V8's
    pages over the 250 MB below the shared cache, with gaps of 2 to 8 MB
    between them. A few minutes into Speedometer 3.0 no 9 MB were left in one
    piece, of 150 MB free, and Blink's buffer for a large script's text had
    no room. (Chromium does the same on 32-bit Windows.) Packed from the
    bottom, they leave the top in one piece: 128 MB after bing.com where it
    was 30, and the iPhone 4 runs Speedometer 3.0's ten iterations (55
    minutes).
  - The kernel is asked for an aligned place, not for any place and then
    again (`AllocAlignedPages` in page_allocator.cc, patch 0170). A super page
    is 2 MB at a multiple of 2 MB, and mmap() knows no alignment: it gave the
    first gap that was long enough, and where that did not fit PartitionAlloc
    looked once more behind it and then wanted nearly 4 MB in one piece. An
    iPad 2 after five to eight heavy sites, or 17 minutes of films in 1080p60,
    ended so with 58 to 85 MB of addresses free. vm_map() takes a mask: the
    kernel goes through all gaps for one in which the pages fit at such an
    address. Super pages get the lowest of all, whatever was hinted.
  - 16 MB are kept from everybody (`partition_alloc::ReserveAddressSpace`,
    which Chromium has for 32-bit Windows; `WatchReserve` in shell/
    vi_platform_delegate.mm). When PartitionAlloc finds nothing else it has its
    super pages from them, one by one and as they are mapped: set free for a
    moment they were everybody's, and small mappings broke them up (patch 0176).
    The shell is told by a semaphore, as that is under the allocator's locks:
    all caches let go, the tabs behind close. If no new reserve is to be had
    within 3 s, or less than 8 MB of this one are left, the page in front is
    what takes the addresses. It is closed, what it had is collected, and it is
    loaded again with a word about it, as Safari does, and the app goes on
    (`closeForMemory`). The second time in a minute it is closed for good, and
    its tab is an empty one.
  - The reserve is for those whom a refusal ends the process for (patch 0174). A
    page asks for an ArrayBuffer with `TryAlloc` and gets a RangeError where
    there is no room; one that asked until then had taken the reserve too, and
    the next string anybody made was the end. Until there is a new reserve who
    can be refused is.
  - The text of a large object (`JSON.stringify()`) is grown to twice its length
    each time, in one piece. On an iPad 2 a page asked for one of 8 MB after 22
    minutes, when no gap was that large any more, and the browser ended with .20.
    The page gets the exception of a text that is too long now ("RangeError:
    Invalid string length", patch 0183).
  - Super pages with nothing in them go back to the system when addresses are
    short, and after a page was closed for them (patch 0175,
    `MemoryReclaimer::GiveBackSuperPages`). PartitionAlloc never does that: what
    was a super page once stays its partition's, so a page that had filled 440
    MB with small ArrayBuffers left them to the next one as room for small
    ArrayBuffers. Every slot span of such a page is decommitted; they are taken
    out of their buckets' lists, the extents are made anew, and the end of the
    page is forgotten as a place for short spans (patch 0130). In the Linux
    build it ran every 5 ms beside ten sites, 11,000 and 18,000 times, and
    beside four threads at work.
  - A large block PartitionAlloc cannot map no longer ends the process
    (patch 0065). PartitionAlloc maps a block of 1 MB or more as one
    reservation aligned to 2 MB, and its malloc terminates on failure. The
    system's frameworks ask malloc for such blocks: iOS 7's CoreText reads
    the 24 MB of its colour emoji into one at an emoji's first glyph, which
    ended Speedometer 3.0 on an iPhone 4. Such a block is asked of
    PartitionAlloc first, then of the system's own zone (aligned to a page
    only), and failing both is null, as a system's malloc's would be: the
    caller fails its own way. libmalloc's free and realloc find the system's
    zone for its blocks. C++'s new still terminates on null.
  - iOS 7's colour emoji (AppleColorEmoji@2x.ttf, 24 MB) are read 3 s after
    the start, while the address space has room
    (shell/vi_platform_delegate.mm): late in a long run no 24 MB were left in
    one piece for them, and CoreText wrote through malloc's null. Not iOS 5's
    and 6's, which map the font's file only for an emoji (an emoji theme's
    was 32 MB on an iPhone 4S), and not where less than 256 MB are free by
    then: there a page without emoji keeps the room.
  - The graphics libraries' malloc zones are one zone that allocates from
    PartitionAlloc (shell/vi_main.cc). libGFXShared, GPUSupport and the
    driver (an SGX 535's two) each make a zone of their own, and a zone's
    first region of small blocks is 8 MB of address space, its first of
    tiny ones 1 MB (twice that with two cores): on an iPhone 4 four zones
    held 1 MB between them and reserved 37. Their calls of
    `malloc_create_zone`, `malloc_set_zone_name` and `malloc_destroy_zone`
    go through pointers in each library's data, which are set, as dyld
    loads the library, to functions that give one zone for all: it keeps
    nothing itself, and its blocks are the default zone's (aligned to 16
    bytes, as the system's zones' are). libGFXShared makes its zone as it
    is loaded, before main(), and keeps it. SQLite, which makes a zone of
    its own on one core ("Sqlite_Heap", another 9 MB for 200 KB), uses the
    default zone there as on two (patch 0073). Together: malloc's regions
    take 18 MB instead of 55 on an iPhone 4. `nozone` in Venetium's files
    leaves the libraries their zones.
  - The two zones that are there before main() make no blocks of their own any
    more either: the system's default zone, in which CoreFoundation goes on
    making its objects though it is the default no longer, and libGFXShared's
    (shell/vi_system_memory.cc). On an iPad 2 they held 38 MB of addresses for
    3 MB. As the first thing in main() their functions are replaced by such
    that ask PartitionAlloc, and the pages of their regions without a block are
    given back. The blocks from before stay for good, freed or not, for the
    system's code must not see a region that is not whole. (Blocks above 127 KB
    are the system's as before: it maps each by itself.) Tweaks of a jailbroken
    device may have begun threads before main(): all others are stopped for that
    moment, and nothing is changed while one of them is in malloc. A zone has to
    know the blocks it makes now: the Objective-C runtime and SQLite ask the zone
    itself for a block's size, not malloc_size(), and libobjc divides by the
    answer (the first build of .20 said 0 and ended within its first second).
  - What is done to iOS's own code at the start may not suit every version of it,
    and few were there to try. So a file `zones` is written before it and removed
    when the app is up: where it is found at the next start, that one leaves iOS's
    libraries alone, the one after tries once more, and after a second failure
    all of that build do without (`IsToBeTried` in shell/vi_system_memory.cc;
    the log says so in the line "... MB free at start").
  - JavaScriptCore reserves no 16 MB for compiled code. iOS 5's and 6's text
    fields are WebKit's, and set it up as the address bar is first used; the
    room for its compiler is given only to apps that may run what they write, as
    this one. Its mmap() for it is refused, as every other app's is, and it does
    without a compiler, which no script ever asks for here.
  - Threads have stacks of 512 KB, not of 1 MB (patch 0171), some forty of them;
    Chromium's have the same on 32-bit Windows. Workers' and the one the graphics
    driver compiles on keep 1 MB, and V8 keeps to 400 KB on others'. The page's
    has 1.5 MB (patch 0178): scripts may have 864 KB of it, and what they call
    comes on top (a style worked out takes some 130 KB).
  - Neither the zones nor the stacks are touched where a process has 2 GB of
    addresses, as on an iPad 4 (`HasManyAddresses` in base/ios/device_memory.h):
    there they last longer than the memory does.
  - iOS maps the file of each font it opens whole and for good. The fonts for
    Chinese, Japanese and Korean, opened for some character that no other font
    has, were 43 MB on an iPad 2. Of the largest only one weight is opened now,
    and bold text made from it (patch 0172); the log says which character it was
    ("vi: the font ... for U+..."). A script that asks for fonts by their names,
    to tell one device from another, opens them too: on pikabu.ru and others
    STHeiti-Light.ttc, 27 MB, with Avenir and Palatino.
  - What all of this gives on an iPad 2 with iOS 6.1.3: 536 MB are free at the
    start, where it was 470 to 490, and in one piece. Nine heavy sites in a row,
    at the fifth to eighth of which .19 ended, leave 120 to 190 MB. YouTube in
    1080p60 settles at 217 MB after some minutes, where 17 minutes had ended the
    app.
  - The thread pool is a phone's (patch 0072): Chrome for Android's 6
    threads that stay, not a desktop's 16. V8 took the
    pool's size for the number of cores to split a garbage collection
    among (16 helpers on an A4's one core); it is told the cores.
  - Chromium's low-end mode (`--enable-low-end-device-mode`, which iOS never
    detects): V8's young generation is small, Skia's caches are halved (48 MB
    of resources, 2 MB of glyph textures), the raster's staging buffers are a
    quarter, and trivial 3D transforms make no layers. (V8 "optimizes for
    size" on 256 MB only: see [Speed and memory](#speed-and-memory).) Not its
    16-bit tiles
    (`--disable-rgba-4444-textures`): the tiles' memory is capped anyway, and
    they band gradients.
  - No back-forward cache (`--disable-back-forward-cache`): a page left would
    stay alive for Back, up to six a tab.
  - `nolowend` in Venetium's files leaves out these three switches, to
    compare.
  - On a device of 256 MB (iPad 1, iPhone 3GS, iPod touch 4) the GPU's
    memory is the system's, wired, and the app has some 100 MB before iOS
    ends it (an iPad 1: 247 MB, 67 wired, 50 other processes'). There:
    the tiles get 16 MB and 16 bits a pixel (low-end mode's RGBA4444), the
    decoded images' cache 8 MB, Skia's GPU resources 16 MB (patch 0069), one
    tab keeps its page, memory pressure is moderate from 28% of the memory
    and critical from 34%, and the app ends in the background, its tabs
    saved (suspended, it was the first app iOS ended for memory, and with a
    page open UIKit's suspension overran SpringBoard's 10 s: 0x8badf00d).
    Light pages (bing.com, Wikipedia, lenta.ru) load; rutube.ru's ended the
    app for memory.
- `flags` in Venetium's files: more switches, one a line, for trying them on a
  device (as chrome://flags would);
- frames drawn in software with `Documents/nogpu` (`--disable-gpu`): shown by
  OpenGL ES without a copy: `viz::SoftwareOutputDeviceIOS` has Skia draw a
  frame's damage into an IOSurface-backed CVPixelBuffer, which
  CVOpenGLESTextureCache (iOS 5) makes a texture of without an upload, drawn
  into the web view's CAEAGLLayer (one quad) and presented from the display
  compositor's thread; CGImages as the layer's contents where OpenGL ES
  fails;
- the web view (`CALayerFrameSinkProvider`) is a plain `UIView`: its
  upstream base, `BELayerHierarchyHostingView`, is BrowserEngineKit's;
- content_shell's three iOS files need iOS 8 to 13 (UIStackView, constraint
  anchors, UIAlertController, UIScene, UIContextMenuInteraction); shell/ has
  them for iOS 5 (frames and autoresizing, menus of its own), put in their
  place by `content_shell_ios_ui_dir`;
- Venetium's interface (shell/vi_browser.h) is that of Chrome for iOS as it was
  on iOS 6 (2012 and 2013), drawn natively in UIKit for iOS 5. (Up to .19 it was
  Chrome for Android's on a phone, as venetium-w10m lays Chrome out.) Chrome's
  own interface is its browser layer (//chrome, Views, and for iOS one that needs
  a system of today), which neither builds here nor fits a 32-bit address space
  beside the engine.
  - Its shapes, sizes and colours were measured on screenshots of that Chrome
    published then. shell/vi_look.mm draws them once for each theme, as images
    that stretch (the toolbar, a tab, the address's field, a tile, a card), so a
    bar that slides or a tab that grows costs no drawing; shell/vi_icons.mm has
    the icons and the palette, with a dark one made of the same shapes.
  - An iPad has its tabs over the toolbar (shell/vi_tab_strip.mm): each with its
    site's icon, its title and a button that closes it. They grow narrower as
    there are more, then the strip scrolls. The toolbar has Back, Forward,
    Reload, Home, the address (with the star of the bookmarks) and the menu.
    With the toolbar at the bottom there is no strip, but the button of a phone.
  - A phone has Back, the address, the menu and the number of its tabs, which
    leads to them as cards that lie over each other (shell/vi_tab_stack.mm):
    each with its page's picture (`CopyFromSurface`) and its title; a card is
    closed by its button or thrown out sideways. Forward, the star, Home, Share
    and Reload are icons in the menu's first row.
  - The address bar shows a page's address with its server darker than the rest,
    and a green lock; of a page of the search engine what was searched for, as
    Chrome did from 2013 on (`searchQueryOfURL` in vi_store.mm).
  - What is typed there is an address or a search (`LooksLikeAddress` in
    vi_browser.mm). An address is one with a scheme, or one word whose server has
    an ending that there is (the registry list says so: "node.js" has none), a
    port, four numbers, or a name of the network at home. Everything else is a
    search with the chosen engine, Google's unless the settings say another.
    UIKit's keyboard for addresses has no space bar, and up to .19 it was that
    one, so nobody could type two words. It is the usual keyboard now, with a row
    of keys over it (`:` `.` `-` `/` `.com` and the ending of the interface's
    language, shell/vi_keyboard_row.mm), as Chrome had.
  - While one types, a phone's address bar takes the whole toolbar, with Cancel
    beside it; an iPad's stays where it is. The suggestions, from the bookmarks
    and the history, are under it with their sites' icons, and what was typed is
    bold in their addresses. The page is dark behind them, and a tap there ends
    it.
  - The menu is a card with an arrow to its button: New tab, Bookmarks, Recent
    tabs (the tabs closed lately, reopened as tabs), History, Share (an iPad's),
    Find in page, Desktop site (remembered per site), Block ads, Clear browsing
    data, Settings and About Venetium. It scrolls where the screen is short.
  - A site is its registrable domain to "Desktop site", not a host. YouTube
    sends a desktop's browser from m.youtube.com to www.youtube.com: a choice
    kept for the host could be turned on on the one and not off on the other,
    and a phone was left with the desktop's page. Turned off, the site is
    asked for by its phones' address again (`PhonesAddress` in vi_browser.mm).
  - The toolbar can be at the bottom ("Address bar at the bottom", as
    venetium-w10m's): it rises over the keyboard while one types in it,
    with the suggestions above it, and the menu opens upwards.
  - "Hide the toolbar when scrolling" (venetium-w10m's) slides it away
    while a page scrolls down and back when it scrolls up or loads another
    page. It goes with the finger, as Chrome's does on Android and by the same
    means, Chromium's browser controls: the page's compositor moves them ahead
    of the page (`Shell::SetControlsHeights` tells it their height), each of
    its frames says how much of them is to show, and RenderWidgetHostViewIOS
    passes that on to its scroll view's delegate, the browser. The page's view
    keeps the size it has without a toolbar. It is moved with one at the top,
    past the screen's end, and one at the bottom lies over it; the compositor
    draws the part that is covered too, so there is something to see when the
    toolbar has gone. The page is laid out in its new room once the toolbar is
    still. Up to .16 the view changed its height instead, which means new
    buffers for the screen and a new layout in the middle of a scroll. Two
    things Chromium leaves to the browser there:
    - a page's compositor begins with the controls hidden. The browser's word
      that they show was then a change to draw, for a page with nothing to draw
      yet, and it took every beat of the screen until its first picture: a tenth
      of an iPhone 4's time while a page loads, and all the time in an empty
      tab. It begins with them shown now, as LayerTreeHost and Blink do;
    - at a page's end the page's thread and its compositor each move the page up
      for the room the controls leave, and what the one had not told the other
      yet came on top: the last lines stayed out of sight. The compositor keeps
      the page where it was (`LayerTreeHostImpl::ActivateSyncTree`).
  - The new tab page (shell/vi_new_tab_page.mm) has the sites visited most as
    tiles, each with the picture of its page (3 to 2, from its top), or its icon
    until the site has been visited, and under them the tabs closed lately. The
    picture is taken once a day: 5 s after the page is first drawn, again 4 s
    after it has loaded, once more 12 s later if nobody has touched it (some have
    only grey boxes to show until then), and whenever the page is left before. The bar at its bottom leads to the
    bookmarks and to the history. A long press on a tile opens it in a new tab or
    takes it off. While a page is shown the tiles and their pictures are not kept
    in memory.
    Of a phone's page a tile has room for the first third. Where that is an empty
    place, for an advertisement that did not come, the part below it is taken
    (`BeginningOfPart` in shell/vi_site_icons.mm).
  - The sites' icons (shell/vi_site_icons.mm) are fetched and decoded by the
    engine (`WebContents::DownloadImage`), not by iOS: what a site sends is not
    for the decoders of 2012, which know neither WebP nor SVG. Of those a page
    names (`DidUpdateFaviconURL`) the one for a home screen is taken first, as it
    is large, a second after the page has loaded, and kept for two weeks. A site
    that was visited before there were icons is asked at the two addresses where
    most have one, by content_shell's blank window (a page's own rules may forbid
    it another site's icon; and a page hidden for 5 minutes is frozen, so the
    blank one is woken for it), until it is visited again. Icons and pictures are
    files in `sites` beside the history and go with it when it is cleared.
  - Native lists stand in for Chrome's pages (chrome://history...): the
    history, the bookmarks, the recent tabs and the settings
    (shell/vi_settings.mm), in Chrome's sections and with venetium-w10m's
    settings:
    - Basics: the search engine, the home page (the Home button's: the new
      tab page, this page or an address) and the language;
    - Appearance: the address bar at the bottom, hiding the toolbar when
      scrolling, the black theme and the pages' zoom (HostZoomMap's
      default);
    - Site settings: blocking ads and trackers, blocking pop-ups opened
      without a tap (`CanCreateWindow`), JavaScript and images (the pages'
      WebPreferences, `OverrideWebPreferences`), and the desktop site by
      default (patch 0064 has the hooks);
    - Privacy: Chrome's "Clear browsing data" (the history, cookies and
      site data, the cache: BrowsingDataRemover) and the certificate
      exceptions;
    - Engine: JIT, hardware graphics, the engine's switches, and the log
      (its end, to read or share, for venetium-w10m's "Copy logs");
    - About Venetium, as venetium-w10m's About: the port's and the engine's
      versions, who ported it (4pda, Telegram, donations), and what it is
      based on (Venetium by hamed7ir, venetium-w10m) with the credits.
  - The interface speaks 30 languages (shell/vi_strings.h): the system's,
    the first of its preferred languages Venetium has, unless Settings
    chooses one. The strings are English in the code (`L(@"...")`, the error
    pages' `T("...")`); app/l10n has their translations as .strings text,
    which tools/build-l10n.py checks and compiles into the app's .lproj
    folders (binary plists, as Xcode makes them). A language chosen by hand
    is also the app's AppleLanguages, for UIKit's own words and the engine's
    locale from the next start. Pages are told of the language too: the
    requests' Accept-Language (`GetShellLanguage`, and the network
    context's at once when it changes) and navigator.languages (the
    renderer's preferences), and `Intl`'s own, which was en-US on every
    device: ICU knows no language on iOS. The error pages are written right to
    left in Arabic, Persian and Hebrew.
  - The time zone of pages is the device's. ICU, which finds it by the link
    at /etc/localtime, does not look on iOS, and the link is
    /var/db/timezone/localtime there: `Intl` had no zone, and dates none but
    UTC's offset at the start. Where an old iOS has old rules for the
    zone (Moscow is at UTC+4 to iOS 5 to 7, as it was until October 2014),
    the zone is one that agrees with the device's clock: one of the same
    country if it has such (Europe/Samara for a clock set to Moscow by the old
    rules, `createZoneOfCountry`), else `Etc/GMT-4`, which no phone or computer
    names as its own (third_party/icu's putil.cpp, timezone.cpp).
  - What the browser says it is (shell/vi_identity.h): Chrome's reduced user
    agent for Android, a tablet's on an iPad, as venetium-w10m's, and what goes
    with it: client hints of the same (Sec-CH-UA…, on a page's own request
    too, which wants a ClientHintsControllerDelegate; the brand is
    Chromium), navigator.platform, `chrome.loadTimes` and `chrome.csi`.
    content_shell names itself in the hints, on a platform "Unknown", beside an
    agent of Chrome's on an iPad, which no browser has: Google's sign-in said
    that the browser may not be secure. It takes this one, as a phone and as
    a tablet (iPad 2). YouTube asks a visitor who is not signed in to
    prove that they are not a bot all the same (through a VPN: not known
    whether that is why), and plays its videos once they are. `--user-agent=`
    in the flags file goes before all of it, and the hints follow it.
  - Each tab is a content_shell window. Only two keep their page open on a
    device of 512 MB (three on one of more): the others close theirs, oldest
    first, and open it again when chosen.
    On critical memory pressure every tab behind closes its page. One blank
    window stays hidden, so that closing the last tab never quits
    content_shell. The tabs, history and bookmarks are kept in Venetium's
    files (`tabs.plist`, `history.plist`, `bookmarks.plist`);
  - a page's popup opens as a tab (one opened without a tap is blocked, as
    Chrome blocks it); a long press on a link has Open in new tab, Open and
    Copy link, and one on text Copy;
  - A page's element gone fullscreen has the window to itself: the
    toolbar and the status bar hide. Where UIKit keeps the view out from
    under the status bar (before iOS 7, and for an app of an older SDK
    after), it gives the view the bar's strip only when the interface
    next turns, so the view takes the application's frame itself, and
    gives it back the same way (a black strip stayed above the page).
    A tab left in fullscreen leaves it.
  - A fullscreen page can hold the interface's orientation, on a phone
    (shell/vi_platform_delegate.mm's ScreenOrientationDelegate, which
    Chromium has for Android only): `screen.orientation.lock()`, and
    Blink's own lock for a video it shows fullscreen
    (`VideoFullscreenOrientationLock`, Chrome for Android's), so a wide
    video turns the interface to landscape. The interface is turned by
    setting the device's orientation (UIDevice's own setter) with only
    the locked orientations supported; when the lock ends it turns to
    how the device is held then, which gravity tells (UIKit's
    accelerometer: UIKit itself says nothing of a device turned to the
    orientation it was set to).
  - An element gone fullscreen had no height, up to .17: a video that fills
    it, or is it, left the screen black. The style of such an element
    (css/fullscreen.css) gives it the upper part of a screen that folds, and
    Chromium's view for iOS takes the view itself for the fold
    (`ComputeDisplayFeature`): a screen of two parts, the upper one of no
    height. None of these devices folds (patch 0164). Players that set the
    video's own size in pixels had it all the same.
  - A page is laid out for one new size as it goes fullscreen on a phone held
    upright, not for two: it asks for its lock as soon as it hears that it is
    fullscreen, so the window waits up to 0.3 s for that, turns, and only then
    gives the page its size, and the toolbar's leaving with it
    (`_fullscreenWaits`, `_pageKeepsSize` in shell/vi_browser.mm). On the way
    back the interface turns first.
  - Launch images (app/Resources/Default-*.png, made by
    tools/make-icons.py, named by Info.plist's UILaunchImages): iOS runs
    an app at a screen's own size only if it has a launch image of that
    size, and otherwise as on the screen before: 320 by 480 points
    between black bars on an iPhone 5, a magnified iPhone 5 on an iPhone
    6, a magnified iPad on an iPad Pro. There is one for 4, 4.7 and 5.5
    inches and the iPad Pro's 10.5 and 12.9; the first screens need none.
    Not seen on such a device yet.
- error pages as Chrome's (venetium-w10m's are Chrome's own), not
  content_shell's line of text (shell/vi_error_page.h). Each has an icon,
  what went wrong per error, what to try, the error's code and Reload.
  - A certificate's error gives Chrome's warning, "Your connection is not
    private", with Back to safety. Its Advanced part goes on to the site
    until Venetium starts again, or trusts the site always: its registrable
    domain with every subdomain. Settings lists those exceptions, and a
    swipe removes one. HSTS or pinning still refuses, as in Chrome.
  - The pages are made by the renderer
    (ShellContentRendererClient::PrepareErrorPage). The browser decides
    (ShellContentBrowserClient::AllowCertificateError, which content_shell
    otherwise leaves to refuse; patch 0063).
  - A page's button says what it wants on the console ("venetium:..."). The
    tab's observer takes such a message from an error page of a main frame
    only, and an exception only for the address that page failed to load.
  - The lock in the address bar is for a page loaded without a certificate
    error only. It is not shown while another address loads, nor on an
    error page.
- certificates verified by Chromium's own verifier with the Chrome Root
  Store, as Chrome on Windows, macOS and Linux (`chrome_root_store_only` in
  args/ios-armv7.gn; patch 0066), not by iOS's (SecTrust). iOS 5 to 8 know
  none of today's roots: on an iPhone 4 (iOS 7.1.2) github.com and Let's
  Encrypt's sites failed with ERR_CERT_AUTHORITY_INVALID, and now load with
  the lock. iOS's trust store is the Chrome Root Store alone (a user's own
  roots are not read), and Chromium's EV metadata is used. The roots and the
  verifier add some 470 KB to the binary. badssl.com's expired and
  self-signed hosts still give the warning, and an exception still passes
  them;
- scrolling answers on a slow device. Two causes left swipes unanswered on an
  iPad 2, which venetium-w10m's phones do not have:
  - LCD text. Chromium takes iOS for a platform with LCD text, and on a
    screen of scale 1 Blink then keeps a page's scrolling boxes off the
    compositor to keep it. Such a box scrolls on the page's main thread,
    which a page's JavaScript keeps busy for seconds on such a device; a
    phone's scale of 2 or more composites them anyway. `--disable-lcd-text`
    (iOS draws no LCD text) has the compositor scroll them. In DevTools'
    layer tree, a box of a test page goes from a `RepaintsOnScroll` region
    to a scrolling layer of its own.
  - A touch over a page's blocking touch listener (lenta.ru has 11 such
    regions) waits for the page's main thread. Chromium gives up on that
    wait only on Android; Venetium's iOS does too (patch 0062): after
    200 ms, or 1 s on a page for phones, the swipe scrolls anyway.
    That second was still long on an iPhone 4, where a page like habr.com has
    tasks of 1 to 9 s while it loads. On an A4 to A6 the start of a touch, and
    its first move, that find the page's thread busy wait less for it, and the
    swipe then goes on as over a page in a fling: the page is told of it later
    and cannot refuse it (patches 0148 and 0155). How long is learnt from the
    page: 100 ms at first, 25 ms once it has let two touches go, 400 ms once it
    has kept one for itself, or would have. A page that is slow at the touch
    itself has 100 ms more: rutube.ru's listener asks for the sizes of things,
    for which all of the page was laid out anew, 3 to 5 s while it loaded.
    `--vi-busy-touch=MS` is the most that a touch waits, 0 for none.
  - Where the compositor cannot tell what is under the finger it asks the page's
    thread, and waited for that without a limit: a scroll on rutube.ru began
    after 4.8 s. It waits 50 ms now and then moves what it takes for the most
    likely, the box or the page that the topmost layer there scrolls with
    (patch 0159).
- a scroll costs less on one processor. Scrolling habr.com at rest kept an
  iPhone 4's processor busy to the full, and its graphics chip to a third, so
  what counts there is the work around each picture. Most of it was in vain
  (patches 0149 to 0152):
  - every task given to the main thread woke it with `CFRunLoopWakeUp`, which
    sends a message with the run loop's lock held. The main thread is ahead of
    whoever wakes it, runs at that very message, and into the lock: two more
    turns of the kernel's. The waking took a third of the compositor thread's
    time in a scroll, those turns half of that. The pump has a port of its own
    to be woken by now (MessagePumpCFRunLoopBase);
  - at each step the page's scroll view was moved by the page's offset and the
    page's view within it moved back: nothing to see, but a transaction of Core
    Animation's and a layout of the views each time, a third of the main
    thread's time. Both stay now, and the offset is not told at all;
  - the compositor went through the page's layers at each move of the finger for
    a scrollbar under it, as a mouse would have it;
  - the toolbar's leaving (see [the browser](#the-browser)).

  With that, a page at rest scrolls there at some 55 pictures a second. Now the
  frames took all of the processor's time, and what draws the parts of the page
  that come into sight, in the thread pool, had none left: up to nine of ten
  pictures of a scroll had parts missing. Two rules for the time of a scroll:
  - `SetScrolling` (base/threading/platform_thread_apple.mm, before iOS 8): the
    pool's threads come before the device's other programs, though after the
    frames, and the page's scripts come after both, until the page stands still
    again;
  - cc/scheduler/scheduler.cc, with one processor: a picture with missing parts
    is followed by a beat of the screen without one, which is for the drawing.
    So a page moves at 60 or at 30 pictures a second, as what it shows allows.

  The page's compositor goes on with the pictures of a page whose size has
  changed (as the toolbar leaves or comes back) before the page's thread has
  laid it out anew: a busy one may take seconds, and the page stood still for
  so long under the finger.

  A page's moving parts must not hold a scroll up either:
  - each step of an animation is a new tree of all of the page's layers for the
    compositor. The placeholders that pulse on habr.com while a comment's or an
    advertisement's place is filled had it go through them 7 to 10 times a second,
    a fifth of the time of a scroll. What only pulses, and images that move, go on
    once a second while the page scrolls;
  - cc draws no picture at all while a layer that an animation moves has parts
    missing, or a layer newly shown has. While a page scrolls such a picture is
    shown, and at rest it is waited for a quarter of a second at most.

  What then still stopped a scroll, for 2 to 4 s at a time, was the graphics
  driver, which compiles a program when it is first drawn with (see
  [the graphics chip's programs](#the-graphics-chips-programs)).

  The log tells how a scroll went if it went badly: how long, how many pictures,
  how many of them with parts still missing, and the longest time from the finger
  to the picture (`--vi-scrolls` for all of them, for what box moves under the
  finger, and for the parts of the screen that need a picture of their own
  first; `base/ios/scroll_meter.h`). A page that does not follow the finger for
  half a second is told of at once, with what the scheduler waited for; with
  `--vi-scrolls=stall` so is what every thread is at.
- the same on two processors. rutube.ru moved at 7 to 16 pictures a second for
  the owner of an iPad 2 with .17, and touches waited 1 to 2 s there. In ten
  scrolls of that page, four of them while it loads, it is 54 to 56 a second now,
  with no picture later than 0.26 s after the finger; before it was 11, the
  latest 1.6 s. What had held it up:
  - glass. The page's header blurs what is behind it (`backdrop-filter`), for
    which the screen is copied and blurred for each picture: 26 ms of the thread
    that draws everything on the average, up to 79. iOS itself has no glass on an
    A4 or an A5, where iOS 7's bars are plain. There CSS has no such property
    here either (patch 0158): `@supports` says so, and pages have a plain colour
    for that. `--vi-backdrop-filter=1` gives it back. (Nor on an A6 since patch
    0178: an iPad 4 has four times an iPad 2's pixels. An iPhone 5 and 5c, with a quarter
    of them and iOS's own glass, have it again since 0202: without it YouTube's bar at the
    bottom is one that one sees through);
  - tiles that are not drawn yet. A frame that has one waits for it on the
    graphics chip's thread, and for all that was asked for before it: 224 ms
    behind 35 tiles, which the page at rest had asked for ahead. Chromium keeps
    such tiles out of a frame only in the middle of a scroll. On these devices it
    does always now (`WaitsForGpuWork` in cc/tiles/tile_manager.cc, patch 0160);
  - what a tile is drawn into. Skia kept 16 surfaces, a page has more tiles than
    that, and the driver takes 5 to 20 ms to look at a framebuffer it has not
    seen. It keeps 64 now. And textures went to the driver in pieces of 120 KB,
    which is for the Macs' drivers only, each a wait for the chip here (0160);
  - letters, which were nearly all of the work of preparing a tile (see
    [letters](#letters)).
- a built-in ad and tracker blocker, as venetium-w10m's (shell/vi_ad_block.h):
  - The lists are EasyList and EasyPrivacy, their network rules only.
    Chromium's ruleset_converter and subresource_indexing_tool, built for
    the build machine, make one indexed ruleset of 8 MB
    (tools/build-filters.sh). It is in Venetium.app/filters with its
    checksum, which is checked at start.
  - Element hiding (the lists' `##` rules) is left out: Blink parses
    thousands of selectors for each document. On lenta.ru that costs
    PartitionAlloc 86 MB instead of 52, 188 MB resident instead of 140, and
    the YouTube stress test's largest gap fell to 4 MB.
  - Chrome's subresource filter wants Chrome's profile (Safe Browsing's
    database, content settings, prefs) on its browser side. Its own parts
    do without:
    - in the renderer, each new document of a frame gets
      `WebDocumentSubresourceFilterImpl`, which Blink asks about every
      subresource, with the lists' `$document` and `$genericblock`
      exceptions;
    - in the browser, a navigation throttle (ShellContentBrowserClient's)
      blocks a frame whose own address the lists match, and collapses its
      element.
  - The ruleset is mapped once in the process. The renderer's filters alone
    count references to it, and the throttle reads its bytes.
  - It is on for every site. The menu's "Block ads" turns it off for the
    site open, and Settings turns it off for all.
  - On lenta.ru it blocks 63 loads at the first visit (Rambler's ad server,
    Yandex's ads, counters). On a YouTube video it blocks 61 (doubleclick,
    pagead, stats), and the video plays.
- a page that asks which videos the browser plays (`isTypeSupported` with a
  size, `mediaCapabilities`) is told what the device's decoder keeps up with
  (`media::IsVideoWithinDeviceLimits`, media/base/supported_types.cc): on an A4
  H.264 up to 720p at 30 frames a second, on a telephone's A5 (800 MHz) up to
  1080p at 30 and 720p at 60, on others up to 1080p at 60, which an iPad 2 plays
  nearly without loss. YouTube leaves out of its menu what is answered with no.
  An iPhone 4S had been given 1080p at 60, and half a minute later the process
  ran out of address space.
  Upright videos (YouTube's Shorts) go to the same decoder since .18, which takes
  them: it had been given pictures of up to 1920x1088 only, and one of 1080x1920
  or of 720x1280 was decoded by the processor, for 30 to 45 % of a core. And a
  page is told that no upright video higher than 1280 is played where the screen
  is an iPhone's or an iPod's of 32 bits, or an iPad's of 768x1024: an iPad 2
  shows one of 1080x1920 with 538x956 pixels, and its pictures are 3 MB each
  (patch 0162).
- on an A4 a picture's planes are textures of luminance, and of luminance with
  alpha for the colours. Its graphics (an SGX 535) have no textures of two
  channels (`GL_EXT_texture_rg`), which Chromium takes for the colours, with
  nothing in their place: every video was a black rectangle there up to .13.
  (RGB from VideoToolbox works too, but it is 2.7 times the memory: a video goes
  round 14 or 15 surfaces.)
- the keyboard over a page's field. Upstream tells BrowserEngineKit (iOS 17.4)
  what kind of field it is; before that UIKit asks the view itself, which said
  nothing up to .23: the usual keyboard for a number or an e-mail address, a
  capital letter at the beginning of a user name and a password, and passwords
  learned as words. The view answers now (`UITextInputTraits`, patch 0188). It
  offers no corrections and no suggestions: UIKit puts them in by the text and the
  positions around the cursor, which this view does not know, so tapping one did
  nothing. A long press in a field has Cut, Copy, Paste and Select all;
- a `<select>` opens a context menu, as upstream, from iOS 14 (with the
  private `_presentMenuAtLocation:`); before, its options are a table
  presented modally (`VIWebMenuTableController` in web_menu_runner_ios.mm),
  groups as sections;
- calls (getUserMedia(), WebRTC). content_shell refuses every page the camera
  and the microphone ("Not supported"), so on a video call one heard and saw
  the others and was neither seen nor heard. Now:
  - who may have them: the user is asked for the site of the tab, a question at
    a time (content's shell_media_access.h, shell/vi_capture.h), then iOS asks
    for the app (the microphone from iOS 7 on, the camera from 8). A site that
    was let have them may until the browser ends, one that was not is not asked
    for again until its page is loaded again; nothing is kept on the disk. A page
    in a tab behind is asked for when that tab is shown. A red dot is at the
    address and on the tab while a page has either, its tab is not closed for
    others' sake, and no picture of it is kept for the home page. Speech
    recognition, which content_shell lets every page have, would have opened the
    microphone without the question, and is refused (it wants a key of Google's
    that this browser has not);
  - the camera: a session's preset, turned the way the interface is by the
    camera's own hardware, its NV12 copied once into the I420 of shared memory.
    An A4 gives 352x288 at 15 a second at most, an A5 640x480 at 20, an A6
    640x480 at 30: they are encoded in software;
  - the microphone: iOS's voice unit (`kAudioUnitSubType_VoiceProcessingIO`),
    which takes out of it what the speaker plays, and the noise, with none of the
    app's time (`--vi-voice-unit=0`: WebRTC's own canceller, at 16 kHz on an A4
    and A5);
  - what is sent is VP8 (libvpx with its NEON). Neither AV1 nor, on an A4 and A5,
    VP9 is offered: a server that is offered them may choose them, and they take
    a processor several times as much;
  - the screen stays on while a page has the camera or the microphone;
- where the device is (`navigator.geolocation`). content_shell tells every site,
  and here each one that was told ended the app: the engine asked a location of
  Core Location's for its ellipsoidal altitude, which it has from iOS 15 on (patch
  0187). With that mended every site would have known silently, so the user is
  asked, as for the camera: for the site of the tab, a question at a time, kept
  until the browser ends, a no until the page is loaded again
  (content's shell_location_access.h, patch 0189). iOS asks for the app besides;
- the screen stays on while a video plays, too (and where a page asks for it,
  `navigator.wakeLock`): Chromium for iOS has only a stub for that
  (`PowerSaveBlocker`), so iOS turned it off in the middle of a film a minute or
  more after the last touch, and stopped the app with it;
- what a page may ask of a browser that this one has not. In one process, what
  Chromium answers by ending the page's process ends the app:
  - passkeys: a page that wants one (`navigator.credentials.create()`; Yandex's
    sign-in does after the code that it sends) has the engine look for security
    keys, with a service that Chromium has not written for iOS: a null pointer,
    and the app closed as one signed in. The service has no devices now, and the
    page is told at once that there is no passkey to be had, as if the user had
    closed the question (shell_without_passkeys.h). Bluetooth, which it would
    look for a phone with, stays off;
  - a page to be opened ahead of its time (`speculationrules`, "prerender"): on a
    device of little memory the port refused it with an answer its caller does not
    know, and ends the process at (since 150.7871.222.9);
  - any message of a page's that the browser does not expect
    (`--disable-kill-after-bad-ipc`, as in Venetium for Windows 10 Mobile).
  - a part that content_shell does not have (the number on an app's icon,
    `navigator.setAppBadge()`, which mail and chats set) ended nothing, but the
    refusal closed the pipe through which a page asks the browser for everything
    else, too: no clipboard, no permissions, no camera after it. Only the one
    request goes unanswered now ("vi: No binder found for ..." in the log).

  work/linux32/asks.sh of the development tree asks for some 190 such things one
  after another, in the engine built for the PC, and says which end it;
- downloads (shell/vi_downloads.h). content fetches them; content_shell has a
  delegate for that only for tests. The browser's own:
  - asks before anything of a file is fetched: content waits for the answer to
    "where to" (`DetermineDownloadTarget`), and the download is paused at its
    first bytes meanwhile. Until then it lies in Venetium's folder, then as
    `NAME.crdownload` where the file is to be;
  - puts them where the settings say, at first `/var/mobile/Media/Downloads`,
    which a computer sees over USB and other apps know; any folder that the app
    may write to can be chosen (iOS 5 to 10 have no "Files": vi_files.h). Where
    it may not (an .ipa in its sandbox), the app's own Documents;
  - tries again after a break, six times with 2 to 60 s in between and from the
    first again once 256 KB came (content does not, on iOS), at once when the
    network is back, and after a start of the app. What there is of the file stays:
    `If-Range` with the server's version of it, or, where a server names none, the
    last KB fetched twice and compared
    (`AllowDownloadResumptionWithoutStrongValidators`);
  - goes on in the background. iOS gives an app that is left 3 to 10 minutes at
    the most; `unboundedTaskCompletion` in Info.plist (`UIBackgroundModes`), for
    an app in /Applications, as long as it takes (an iPhone 4 on iOS 7.1.2 says
    so, and does). Chromium takes an app that is left for one that sleeps, and
    closes its connections at once: every download broke off there and began
    again from where it was. That word is held back while one comes in
    (`PowerMonitorDeviceSource::HoldSuspension`, patch 0184). With nothing coming in
    for three minutes the app lets itself be stopped after all: a server that falls
    silent would keep the device awake all night. What plays is paused as the app is
    left, as before;
- passwords. Chromium's password manager is a part of Chrome (its sync, its
  preferences, its interface), so this is one of its own, in three pieces:
  - on the page (vi_password_agent.h, over Blink's `WebAutofillClient`): what is a
    sign-in, a new password, a change of one (vi_password_forms.h); what was
    sent, by a form or by a script; and whether the page then went on. What is
    filled in as a page loads is shown but not given to the page's scripts before
    the user touches the page, as in Chrome;
  - what decides (vi_passwords.h, which knows nothing of iOS). A sign-in is offered
    to be kept only once it worked: the page went on, and does not ask for it
    again. It is filled in by itself only on the scheme, server and port it was
    kept for, not in a frame of another site's page, and never on http what was
    kept on https; on another server of the same domain, by the key over the
    keyboard;
  - the keychain and the interface (vi_password_store.h, vi_password_ui.h).

  A server's own question (HTTP's: routers, printers) content_shell answers with
  "cancelled"; it is asked now, and kept the same way. The development tree has a
  server with 27 kinds of signing in that the engine built for the PC goes through,
  with a client that keeps passwords in memory (tests/passwords_for_tests.cc,
  `content_shell_vi_passwords`);
- its own updates (shell/vi_update.h, installer/). To install a package one has to
  be root, which the browser is not, so the package has a program that is
  (`/usr/libexec/venetium/vi_install`, setuid). Any app of the device can start it,
  so it does one thing only and believes nobody:
  - it takes no arguments, clears its surroundings, and looks in one place: the
    package that the browser fetched and the note beside it (installer/
    update_note.h), which names a version, a size and a SHA-256 and is signed with
    this project's key (Ed25519). The key's public half is in the program;
    `tools/sign-update.py` writes the note with the other one;
  - it copies the package to where only root may write, and what is checked is that
    copy, which is what dpkg then gets. An older version than the installed one is
    refused, too: it may have a fault that is known by now;
  - when all is well it says so, the browser saves its tabs and ends (for its old
    engine and the new one there is seldom room), dpkg installs, and the browser is
    opened again, by SpringBoard's own service: `uiopen` on iOS 7 says that it did
    and does not. /var/log/venetium-update.log tells of it, and the next log of
    Venetium has that;
  - it is linked for an address nobody knows before, unlike the browser
    (`ios_position_dependent`), so what it shares with it, BoringSSL's Ed25519, is
    compiled once more in a toolchain of its own (installer/BUILD.gn).

  The browser asks GitHub for the newest release once a day, half a minute after a
  start, fetches the package over Wi-Fi in pieces that survive a break, compares it
  with GitHub's own SHA-256 and with the note, and says so in a bar at the page's
  bottom; it installs at a tap. A release without a note, or one signed by somebody
  else, it offers as an ordinary download;
- app/ packages it with theos (Info.plist, ldid's signature, .deb and .ipa).

The lite tarball lacks what an iOS checkout has: `//ios/web` (WebKit's iOS
layer, which autofill reached; it now takes only its feature list),
`third_party/test_fonts` (fetched from GCS, as DEPS does) and test data lists
(stand-ins, see setup-tree.sh).

### Web fonts on iOS 8 and 9

iOS 8's CoreText draws only some letters of a web font (a user's iPhone 5: Google Sans,
a variable font, at accounts.google.com: E F H L N T U A i l o were there, the others
not), and on some sites the app ends. With `--disable-remote-fonts` it did not. There
web fonts are Fontations' (0200, `WebFontsByFontations()` in web_font_typeface_factory.cc),
which Chromium has for colour fonts anyway; `--vi-fontations` in `flags` has it so on any iOS.
Seen with that switch on an iPad 4 with iOS 10.3.4: variable and static fonts, weights,
icons, letters from other fonts, all as by CoreText. Which of CoreText's faults it was is
not known: no log and no device with iOS 8 was at hand.

### For TrollStore

`make tipa VI_ARCH=arm64` (app/Makefile) makes a `.tipa` of the 64-bit engine for iOS 14.0
to 16.6.1, 16.7 RC and 17.0 without a jailbreak. It is an `.ipa` by another name: the
extension says what it is for and keeps nobody from anything. What differs:

- Its bundle identifier ends in `.trollstore` (`tools/info-plist.py`), so that it and a
  jailbreak's package can be on one device, each with its own data. The program asks its
  own identifier where it must know (`IsOfTrollStore()`).
- Its entitlements (`app/entitlements-trollstore.plist`) have no `dynamic-codesigning`: with
  it an app does not start on an A12 or later with iOS 15 or later. They keep
  `get-task-allow`, for which iOS 16 and later wants the developer mode.
- V8's JIT needs a process that is debugged (`CS_DEBUGGED`). `AskToRunItsOwnCode()` in
  `vi_main.cc` has a child be traced by the app, then attach to the app and let go of it,
  as TrollStore's "Open with JIT" does; at last it waits 0.8 s for that one. Where none
  helps V8 interprets, and the settings say what to do.
- Its files are in its container's Documents. Updates are the release's
  `_ios14-TrollStore.tipa`, handed to TrollStore by `apple-magnifier://install?url=`; the
  `.deb`'s installer is never used, though it may be on the device.

Tried on an iPhone 6s with iOS 14.8 jailbroken by checkra1n: it installs, starts, updates
in place, draws, plays a film. **Not shown there:** the JIT without a jailbreak. That
kernel runs written code anyway and never sets `CS_DEBUGGED`, not for TrollStore's own
"Open with JIT" either. Nor has any chip but the A9 been tried, nor an iOS after 14.
Without the JIT, on the same phone: fib(30) 166 ms for 28, a sieve 606 for 44, no
WebAssembly; habr.com loads in 2.9 s.

### An A12 and later

V8's built code (the embedded builtins) is made on the PC by a program that runs a
simulator of arm64, and for a simulator `v8_control_flow_integrity` is on by default
(but where `target_os` is "mac"); the engine for iOS is compiled without it. So the built
code signed the return addresses it put on the stack (`pacibsp`), and the engine read them
as they were: 0x1875150107a901fc for 0x107a901fc. Up to an A11 the instruction does
nothing, and all was well on an iPhone 6s. On an A12 and later V8 ended at the first look
at its own stack, which is at the first form sent or error thrown: with every site. Found in
a report from an iPhone XS with iOS 16.6. `args/ios-arm64.gn` has it off now for both;
to see: no `hint #27` in `_Builtins_*`.

The same phone ended at its start before that: Chromium makes a directory for temporary
files and stops if it cannot, and iOS's place took none. Another is named then
(`SetUpTemporaryDirectory`).

### Extensions

Chrome's extensions are Chromium's own //extensions (0199 compiles it for iOS, 0204 to 0206
fit it to one process and to content_shell); what Chrome has in //chrome for them is
written anew in `engine/venetium_ios/extensions`, for its parts are tied to Chrome's
profile and tab strip. The interface (`shell/vi_extensions_ui.mm`) and the engine know of
each other what `vi_extensions.h` says. The args: `enable_desktop_android_extensions`
on, `enable_extensions` and `enable_guest_view` off.

- Nothing is in the toolbar. The menu has a row, and one more for each extension that is
  pinned; a popup is a sheet on an iPhone and a popover on an iPad.
- From the store: on the page of an extension at chromewebstore.google.com the browser
  shows a bar of its own, asks with the rights in words, and fetches the .crx from
  Google, whose signature it checks. The store's pages get no `chrome.*` for that.
- From a folder, a .zip or a .crx: with the developer mode only.
- In one process a renderer's word is no proof of anything: `chrome.*` is bound only to
  addresses of `chrome-extension://` and to content scripts. Seen from a page
  (`work/arm64/www/spy.html`): no `chrome.runtime`, no manifest, no worker; a file the
  manifest calls web-accessible, as in Chrome.
- Not on devices with 256 MB. Not there: history, bookmarks, downloads, native messaging,
  themes, apps. `management` shows an extension the others and lets it turn one off; to
  turn on or to uninstall is the user's.
- The preferences are written 0.3 s after a change and when the app goes to the
  background, not in the 10 s of Chromium's: iOS closes an app without a word. The app
  ended 3 s after an extension was removed, and its files were gone while the
  preferences still had it. What is without files at the start is now forgotten.

Seen on an iPhone 6s (iOS 14.8): one from a folder with everything an extension has, and
uBlock Origin Lite from the store.

## Speed and memory

(What was slow, how the causes were found, what each change gave and what did not
help is in [SPEED.md](SPEED.md); here is how it is now.)

An iPad 2 (two Cortex-A9 of 1 GHz, 512 MB, iOS 6.1.3) is the measure: a
stack sampler that runs beside the app there told what to change, YouTube's
mobile site and a long article of Wikipedia's were the pages. What was
measured on it is said so below; the rest is reasoned from the code.

What it came to there (150.7871.222.8, from before this chapter, and .9): how
long the processor is busy with a page, its time on both cores, the memory
written at the end (what iOS cannot drop), and the least of the device's memory
left meanwhile. "60" is when the measuring stopped.

| Page | .8 | .9 |
|---|---|---|
| rutube.ru | 60 s, 87 s, 299 MB, 11% | 26 s, 36 s, 168 MB, 39% |
| lenta.ru after it | 60 s, 72 s, 135 MB, 10% | 9 s, 10 s, 175 MB, 39% |
| sports.ru, then vk.com | - | 11 s, 16 s, 180 MB, 43%; 15 s, 16 s, 202 MB, 28% |

At rest rutube.ru takes 14 % of a core instead of both, sports.ru 0.5 %. Its
first video plays. YouTube's of 360 and 480 lines take 65 to 75 % of one of
the two cores, those of 1080 lines 130 %; clips of 480 and 720 lines (30
frames a second) 46 to 60 % with no frame dropped, 105 to 147 % with something
drawn over them all the time. Scrolling takes 16.7 ms a frame, none of them
long.

YouTube counts the frames a video lost and tells its server every 10 to 40 s
(`df=` in `api/stats/qoe`, which the blocker stops, so the log has it): of 1080
lines at 30 a second 1 to 20 % were lost, of 720 lines at 60 a second 1 to
28 %. That was before the fences of iOS 6 and later were used (above, "The
browser"); since, with 60 a second, 5 to 12 %. 150.7871.222.10 keeps the
decoder's surfaces' textures and lets frames go before scripts, which no
device has shown yet. For trying more: `--vi-pending-swaps=2` (viz may draw a
frame while the GPU's thread still works on the one before) and
`--vi-all-beats` (60 beats of the screen a second also for a video of 30).
One more wait is known and not explained: 12 % of the GPU thread's samples
while 1080 lines played, and 15 % with 60 frames a second, are in a `usleep`
of QuartzCore's, which the driver calls from a frame's flush to get the layer's
next buffer; it asks again and again, which costs the processor too.
`--vi-fresh-layer` gives a layer that keeps nothing between frames (no
retained backing, each frame drawn whole), to see whether the keeping is why.

Once the app has been in the background, iOS 6 keeps nothing between frames any
more, whatever the layer says: of a page with a video in it all but the video
was black, or grey, until it was scrolled, as only the video's part was drawn. So
from the first time on each frame is a whole one (patch 0161). Six whole frames
after the return, or new storage for the layer, were not enough.

The page's own drawing is the larger part of a video's cost: of 1080 lines the
GPU's thread takes 59 % of a core, 20 ms a frame. iOS 6 since .11 and iOS 7
since .14 leave the video out of it, others with `--vi-video-layer`, none with
`--vi-video-layer=off`: the decoder's surface is the contents of a layer of its
own, which iOS puts on the screen
(`viz::OverlayProcessorVideoLayer` chooses the video, `SkiaOutputDeviceGL` and
`VideoLayerIOS` show it). With nothing over the video the layer is above the
page's, otherwise beneath it, and the page has a hole there with the controls
or subtitles over it. While only the video changes, nothing is drawn or
presented with OpenGL ES at all. Only a video that stands still on the screen
for four frames gets the layer: the two layers' frames reach the screen each in
its own way, and in a page that scrolls they would come apart. What had to be
arranged between them:

- the page has its hole whether the layer is above or beneath, so that the layer
  can change its place alone. It is made when the layer's picture has been on the
  screen for 40 ms;
- the page's layer is not opaque for as long as the video's has a picture. Up to
  .17 it became so only when the video's went beneath, at YouTube's controls for
  one, and then the hole was black for one picture of the screen: a frame, it
  seems, keeps the way in which it is to be put over what is beneath it from when
  OpenGL ES gave it to its layer (patch 0154);
- the layer goes away 150 ms after the page's frame that has the video again, and
  lies beneath the page meanwhile;
- the decoder gets a surface back 40 ms after the layer had the next one.

The log tells what became of each video
and what is over it. `--vi-video-layer=above` and `=beneath` allow only one of
the two places; `--vi-wrapped-surfaces` gives the layer QuartzCore's own object
for a surface, should an old iOS not take the surface itself.

With it the iPad 2's user saw 720 lines at 60 a second without a fault. Of 1080
lines at 60 every few seconds the video stopped for a moment; then, with
`--vi-video-cache=1024`, it did not stop any more, and every fifth frame was
lost. The decoder is at its limit there: its thread took 48 % of a core with 1080
lines at 30, 16 ms a picture, though the hardware decodes, and what is slower
than the clock only by a little falls behind all the same. .11 has against that:

- **Surfaces that the processors' caches do not hold** (`IOSurfaceCacheMode`,
  on A4 and A5). More than half of the thread's time was in two calls into the
  driver, which had to empty the caches of a surface's 3 MB, it seems: a surface
  that no processor ever reads. `--vi-video-cache=0` leaves the choice to the
  system.
- **VideoToolbox on a thread of its own.** On iOS 6 its call returns with the
  finished picture, whatever it is asked for, and all the rest that a picture
  takes (parsing, messages, its image: 4 ms) was done on the same thread: the
  hardware waited for that, and that for the hardware. `--vi-decoder-thread=0`
  is as before.
- **Priorities.** Before iOS 8 the kernel lowers a thread by how much it ran
  lately, by 10 or more for one that has a third of a core, so the 4 that a
  video's threads were above a page's said little: they are 12 above now, the
  decoder 6, and its priority stays.
- **Two frames on their way to viz** instead of one. Viz tells of a frame when
  it has drawn it; if that came after the next beat of the screen, that beat's
  frame was not even sent. `--vi-video-acks=1` is as before.
- **Pictures that nobody needs are left out** when the decoder is behind
  (`media::LateVideo`). H.264 says of each picture whether others refer to it;
  none does to those between the others, often half of all. A decoder too slow by
  a twentieth used to decode everything, late, until the player had nothing to
  show and stopped for a fifth of a second to gather some. Now a few pictures
  are not decoded, and most others are in time. In a test that plays a video
  in simulated time, with the engine's own renderer and decoders of all speeds,
  one at 95 % of the video's speed shows 90 % of the pictures and never stops;
  before it was 86 % and a stop every few seconds. At 80 % it is 76 % instead of
  64 %. The same holds for FFmpeg on iOS 5. `--vi-late-video=0` decodes them all.

With .11 the iPad 2's user saw about every twentieth frame lost instead of every
fifth. Which of these gave how much is not measured, nor what the rest is due
to. (Apple names 30 pictures of 1080 lines a second as that iPad's most.) The
log tells what became of the frames, if more than one of a hundred were lost:
how many the decoder left out, how many came late, for how many beats of the
screen there was none, how long pictures take to decode, and why a video stopped.

`--trace-startup=viz,media,gpu` with `--trace-startup-duration=`, `-format=json`
and `-file=` writes Chromium's own trace of a video's frames.

### The compiler

- **A profile** (clang's PGO: `tools/pgo-profile.sh`). There is none for iOS
  on 32-bit ARM. Google's for Chrome on 32-bit Android fits the code, but
  half of its functions have other names there: `size_t` is `unsigned int`
  on Android and `unsigned long` on Darwin, which C++ writes into every
  name. The names are translated to those of our objects' functions; what ran
  there and is in none of ours (being inlined into all its callers) gets each
  name it can have here (`tools/pgo-merge.py`). What is still missing comes
  from the profile of Chrome on Linux for the same revision. What runs is then
  compiled for speed, what never does for size, and the cold parts of a
  function are split off it.

  Neither profile was taken where a page streams video, plays sound, draws
  with WebGL, speaks QUIC or shows a server's certificate. On iOS all that
  runs, and in software: the records that say it never does are left out
  (`USED` in the script), so 49,000 functions are compiled as without a
  profile, not for size. And of what does run, clang's code generator would
  optimize only the busiest 95 % for speed, and nothing the profile does not
  know (all that is iOS's own): it is told to save size in what never runs
  only, at the price of 0.7 % more code.
- **Our own counters** beside them. Of a function whose control flow is not
  the one it had in the profile's build, by an `#ifdef` or a change of ours,
  clang takes nothing: among them were V8's marking and copying of objects,
  the allocator and the scheduler. Such files are compiled once with
  `-fprofile-generate`, a program made of them is run, and its counters
  (`tools/pgo-runtime.c` writes them, in the app upon a SIGWINCH) go into the
  profile, scaled to what the same function had there (`tools/pgo-add.py`,
  which also keeps them small, in `engine/venetium_ios/pgo`).
  For V8 it was run on the build machine (see
  [below](#without-a-device)): 10 to 12 % fewer instructions for a garbage
  collection, 5 % for JSON, 1.4 % for a page's first scripts.
- **V8's builtins** have V8's own profile (`v8_enable_builtins_optimization`),
  which V8 keeps for 32-bit ARM too.
- **ThinLTO** (`ios_thin_lto`): functions inlined from one file into another.
  Apple's armv7 linker port has no LTO, and lld links no 32-bit ARM Mach-O.
  But ThinLTO, done as distributed builds do it, needs a linker for one
  decision only: which definition of each symbol counts, and which functions
  each file should import from which others. `build/toolchain/apple/
  thin_link.py` runs in the link's place:
  1. it finds the objects ld64 would load from the archives, by ld64's
     rules;
  2. lld, as an ELF linker, reads their bitcode and writes an index for
     each file (`--thinlto-index-only`; bitcode is bitcode: nothing in the
     decision is ELF's or Mach-O's);
  3. clang makes each file's machine code from the bitcode and the index,
     with a ninja of its own, so only what changed is made again;
  4. ld64 links that.

  C, Objective-C, assembly and Rust are compiled as before. A third of the
  size Chromium lets a function have to be imported, and as much where the
  profile has the call as hot, runs the same instructions in 4 % less code.
  And where the profile has a call as hot, clang puts functions of up to 600
  instructions in its place: here of up to 160, which an A5's 32 KB of
  instruction cache hold better (see [below](#without-a-device)).
- **The order of the functions** (`tools/order-file.sh`): what runs lies
  together, so fewer pages of the 115 MB of code are in memory: those that
  samples taken on the iPad 2 were in lay on 13.4 MB of pages, and lie on 5.4.
  Within that a caller lies beside what it calls (lld's cdsort by the
  profile's calls, `tools/callorder.py`; ld64 has nothing like it), which takes
  another 5 % off the pages in use at a time. A Thumb call reaches 16 MB, and
  further by hops the linker puts between: 1.7 million of them before, 0.7 now,
  4 MB less code. The app reads the first 12 MB ahead as it starts, in one go
  (`ReadHotCodeAhead` in shell/vi_main.cc).
- **A fixed address** (`ios_position_dependent`): the executable's constant
  data need no relocation at start (3 MB of pages that stayed in memory,
  dirty, for good), and the code finds its data without a register for it.
  The executable's own address is then not random; the libraries', the
  heap's and the stacks' are.
- **Assembly**: BoringSSL's for 32-bit ARM, which it has for Linux only,
  made for Mach-O by its own scripts (`tools/gen-boringssl-asm.sh`). On the
  iPad 2: AES-128-GCM 31 MB a second (3.5 in C), ChaCha20-Poly1305 101 (34),
  SHA-256 62 (28), a TLS key exchange's X25519 1745 a second (793).
- **thread_local** without a call into the system's library for each access
  (compat/emutls.c): 31 ns instead of 59.
- **Matrices**: the compositor copies `gfx::Transform` for each layer in each
  frame, 132 bytes, of which all but 20 mean nothing where the matrix is a
  scale and a translation, as nearly all are. The compiler has memcpy copy
  them all: 6 % of the compositor's thread on YouTube's page. Now a copy is
  what is there, and other small structures are copied in place in cc and viz
  (`inline_small_copies`; everywhere it would be 350 KB of code).

### V8

- What a page's scripts cost first is to be read and compiled. The scanner
  takes the characters of names and strings by the run, eight at a time
  (NEON). A Cortex-A8 or A9 has no instruction to divide with, and libc++'s
  tables divide once for each access, as they grow by prime numbers: V8's
  temporary ones begin with a power of two, and stay with them. The jumps in
  a regular expression's bytecode are kept in an array, not a tree. The hash
  of a string multiplies 64 by 64 bits with `UMAAL`. The assembler looks
  first for what most operands are. With all that, the first run of six large
  scripts (terser, svgo, babel, acorn, ajv, lodash) takes 3.6 % fewer
  instructions, up to 8 % for one with many regular expressions.
- V8's code of a page's scripts is kept on the disk when the page has come to
  rest, with all the functions compiled by then (`V8LateCodeCache` in Blink's
  bindings/core/v8). Chromium keeps a script's code as soon as the script has
  run, from the second visit on; and what the bundles of today do as they run is
  hand their functions over: of a script of 500 KB 27 KB of code were kept, and
  some 7000 functions of rutube.ru's compiled at every visit, a sixth of the
  work of the page's thread while the page loads. Now they are kept at the first
  visit, if the server lets the script be kept for 12 hours or more: 5 s after
  the page has loaded, script by script as the thread has nothing else to do,
  and again when a quarter more have been compiled. (What Chromium keeps is kept
  as well, for pages left before that.) Five libraries of 0.1 to 1 MB, each
  loaded and used once, took a simulated Cortex-A9 21 % fewer cycles the second
  time, with Chromium's way alone 4 %; to make the code to be kept took 8 % of
  the first time's, the same either way. (`--v=1` tells how many functions, and
  how long it took. Not run on a device yet.)
- V8's collector asks for an object's memory some objects ahead: a third of
  its marking was waits for it (`PrefetchingMarkingWorklist`).
- V8's compilers take over later. By the instructions that run, its own
  thresholds are the best here too; but an A5 loses half a cycle an
  instruction to fetching code, and what each compiler makes is several times
  larger than what the one before it made. With the processor's caches
  modelled ([below](#without-a-device)), the first run of such scripts takes
  7.5 % fewer cycles with the optimizing compilers after 1500 calls of a
  function (V8 has 400, on Android 1000), and another 1 % with Sparkplug
  after 60, not 8 (`kInvocationsBeforeSparkplug`); loads that do the same ten
  or twenty times lose 2 %. The generated code takes a third to a half less
  memory, V8's heap 5 to 12 % less.
- Regular expressions are compiled at the 17th use, not at the second
  (`--regexp-tier-up-ticks`). Compiling one takes the simulated Cortex-A9 70 to
  150 thousand cycles, and the machine code saves 100 to 3000 of them a use: at
  best it pays from the 20th use on, for a simple expression from the 600th. Of
  the 1240 that nine sites used, a quarter was used two to nine times. A tenth
  site, rutube.ru, makes 5700, one for every address it knows, and tries them all
  when the address changes: half a second and 7 MB, the second time.
- What has not run for three minutes is given back also where Sparkplug compiled
  it (`--flush-baseline-code`); V8 by itself keeps such a function's machine code
  and bytecode for good. rutube.ru had 3.3 MB less of both after four minutes.
  Where the device is short of memory one minute is enough (`GCTracer::
  NotifyMarkingStart`): most functions run while the page loads and never again.
  In desktop Chrome, 100 s after rutube.ru and vk.com were opened, 5 MB of each
  heap less than with three minutes, and scrolling on took 8 functions more to
  be compiled again.
- `error.stack` names the line of each function that is at work, and V8 finds
  these out when first asked: it reads and compiles each such function once more,
  and for a script's top level all of the script. habr.com's scripts ask for it
  as they start, which took 2.6 s of an iPhone 4's time. The lines of the top
  level and of functions longer than 8 KB are kept from the start now, and it
  takes 0.5 s there: the first `error.stack` in a script of 2 MB 0.4 ms, not 163
  (the Linux build).
- The first use of `Intl` in a run makes a list of ICU's languages, 0.66 s on an
  iPhone 4. Most of that was one name, `en-US-u-va-posix`, for which ICU first
  makes a table of all keys and types there are; it is put in by hand
  (`Intl::BuildLocaleSet`), which leaves 0.34 s. The lists are the same as before.
- On one processor V8's collector does its work alone: helpers could only take
  turns with the thread that waits for them.

### Locks and threads

- `os_unfair_lock` (compat/libsystem.c), which iOS 5 to 9 have not and
  every allocation takes: a waiter looks on for some 10 microseconds, then
  sleeps on a semaphore, and a lock given up is handed to who has waited
  longest. With `OSSpinLock` in its place a waiter slept a millisecond at a
  time: two to four threads that fight over one waited 0.15 to 1.3 ms on
  average on the iPad 2, and now 0.04 to 0.4.
- The threads that only run tasks (all but the main one, and those that
  listen to files or the system) sleep on a semaphore
  (`base::MessagePumpSemaphore`), not in a CFRunLoop, which made one or two
  system calls for each task: a sixth to a quarter of the processor's time
  while a page drew frames.
- The threads' classes (quality of service, from iOS 8 on) are the kernel's
  importance of a thread before it (compat/libsystem.c): the pool's
  background work took turns with the page as an equal. The page's thread
  keeps the task's own priority; what it waits for (a job's helper, V8's
  collector) gets it for as long as it does.
- What shows frames goes before a page's scripts. Chromium gives both the
  same class, and the kernel lets equals take turns of 10 ms: on two cores
  with a site's scripts on one, a video's frame could wait at each of its four
  threads (decoder, compositor, viz, GPU), and it has 17 or 33 ms in all. The
  threads of that class are now 4 above the page's (and the interface's stays
  above them), from iOS 8 on by a lower place of the page's thread within the
  class (`SetCurrentThreadLessUrgentBy`, base/threading/
  platform_thread_apple.mm), and VideoToolbox's decoder is among them: it was
  4 below the page's. `--vi-thread-importance=-4,-12,-20,0` in `flags` is the
  way before (user-initiated, utility, background, user-interactive).
- The clock is asked for thousands of times a second: its 24 MHz are
  converted by a constant, not by three 64-bit divisions in a library.

- What the user waits for goes before a busy page's own tasks. All pages, of all
  tabs and sites, share one thread here, and what the browser tells a page came
  at the end of that thread's queue: behind 150 tasks of 20 ms, a new page began
  2.5 s after its first bytes were there, and an element was fullscreen 3 s after
  the tap (the 32-bit Linux build; on a telephone's A5 the same tasks take many
  times as long). Chromium marks the messages that bring a new page as urgent
  and puts the queue first while one is in it, but only in a process of a page's
  own: here nothing listened (`SetUrgentMessageObserver`). Now it does, and the
  page's new size, its end and a tab's start count as urgent too
  (`IsUrgentInterface` in ipc/ipc_mojo_bootstrap.cc; the order of messages stays
  as it was). Both take 0.03 s then. And the frame in which a page learns that it
  is fullscreen does not rest after a long one (`DoNotRestAfterLongFrames`).
- Nor does it wait for the page that is left. That one's script ran on when the
  next page's answer was there, on an iPhone 4 for another 5.5 to 5.9 s when one
  went from a page of ria.ru to habr.com; Chromium's sites have processes of
  their own. A script that is still at work 0.2 s after the answer is ended now,
  as the developer tools end one, if it is the left page's (`WebLeftPage` in
  Blink's public/web, content/shell/browser/shell.cc); its handlers of `pagehide`
  and `unload` run as ever, and Back loads that page again. V8 looks for such a
  request at each call, but in a loop only after some thousand rounds, once the
  function's budget is used up: `PrepareOuterScriptForInterrupt()`
  (v8/include/v8-outer-script.h) takes it from all the functions that are at
  work, so that a loop is ended too whose time goes to the scripts it calls. With
  19 kinds of scripts at work the next page began 0.22 to 0.55 s after its
  answer (the 32-bit Linux build), and habr.com on the iPhone 4 after 0.2 and
  0.7 s.
- So does a video. It starts by a dozen small steps, a piece of it taken in, an
  event that the player's script answers with the next request, and YouTube
  starts it while it still makes the page around it: each step stood behind all
  that was in the queue by then. A video's own tasks go before the page's other
  ones now (`PrioritisationType::kMedia`), and for 10 s after a tap, or after a
  video began to load, what the network brings and what the engine's own parts
  answer (`PrioritizeLoading`, platform/scheduler/public/waited_for.h). Behind
  tasks of 2 s it began after 2.05 s, and after 0.07 now (the 32-bit Linux
  build, work as YouTube's player does it). On an iPhone 4 that was 2.6 to
  3.2 s, and is 1.0 to 1.2 now, no longer than with nothing else to do; beside
  an endless row of tasks of 100 ms 1.9 to 2.2 s, now 1.0 to 1.2, and the first
  megabyte was in after 5.3 to 6.0 s, now 2.0 to 2.3.

### Memory

- Nothing keeps what a page has left: no back-forward cache, no strong
  references in the memory cache; a page left is collected before the next
  one needs its room.
- No reference counts for `raw_ptr` (`enable_backup_ref_ptr_support`): in
  one process they protect nothing from the renderer. (The checks of bounds
  and of the stack stay.)
- No histograms (some two thousand, which nobody reads), none of the trace
  events that Chromium counts as optional, no class names for heap snapshots
  (every Persistent handle kept the place it was made at).
- V8 saves memory when there is little of it, not always. Low-end mode's
  `--optimize-for-size` has it collect and compact for every 8 MB a page
  allocates, also while it loads: 27 % of the processor's time in the 35 s
  an iPad 2 took for a long article. It gets a young generation of 2 MB (4
  on 1 GB), and is told to save while less than 25 % of the device's memory
  is left, by iOS's own count (`kern.memorystatus_level`: SysInfo's numbers
  are made up in low-end mode, base/ios/device_memory.h has the real ones).
- Memory pressure goes by the same count (see [the browser](#the-browser)):
  moderate below 15 %, critical below 8 %. With a heavy page it comes every few
  minutes, so what costs more to make again than it holds stays: the fonts, and
  what the servers gave for the next connection to them (TLS sessions, QUIC's
  configurations: some KB each, against a key exchange and a round trip).
- What is decoded for the screen is dropped at 24 MB, and a picture of more than
  8 megapixels goes to the GPU with half as many at most (where it is uploaded,
  `GpuImageDecodeCache::set_most_pixels`: decoded smaller, as an Android phone
  with little memory does it, it had the wrong size in WebGL, in
  `createImageBitmap()` and in the crossfades of backgrounds). Two pages' last
  frames are kept, not five.
- A photograph of which a page shows a part is scaled down like a whole one.
  Chromium uploads all pixels of a picture that is cut (`object-fit: cover`,
  `background-size: cover`), because of what a part's edge would take from
  beyond, where a sprite's next image begins; in a photograph, the picture goes
  on there. Of the pictures on 15 front pages a quarter are cut; rutube.ru's
  took 95 MB so, and take 11.
- JPEGs shown at a quarter of their size or less are made small by their decoder.
  Chromium decodes them whole, into planes of 1.5 bytes a pixel, and then scales
  those. A front page of rutube.ru has some hundred avatars of 1 to 10 megapixels,
  shown in 40x40: 200 megapixels in all. An A5 takes 50 million instructions for
  one of 1920x1920 and 5.5 MB of memory, and for a progressive one 184 million and
  11 MB more; by eighths of its size (libjpeg-turbo's averages of 8x8 pixels) 30
  million, and 20 for a progressive one, of which the first scan is enough
  (`jpeg_use_only_dc_scan`), with next to no memory. Chromium does not do so with
  JPEGs that end within a block, whose rest may hold anything; here the last whole
  pixels are repeated there (`RepeatLastWholePixels`). The color planes of other
  pictures scaled down stay halved, as in those shown whole: half of the memory.
- The scripts' text is compressed when the page is idle, not only in the
  background. It is also when memory is short, and then the compressed text, of up
  to some megabytes, may find no room itself: that ended the app (rutube.ru after
  vc.ru on an iPad 2, 1.6 MB with 85 MB of addresses left in small pieces). The text
  stays as it is then (patch 0169).
- PartitionAlloc gives empty pages back, and what the threads' caches hold,
  every few seconds, but at first a minute after the start: a heavy first page
  held twice what it needed until then (in desktop Chrome, rutube.ru 62 MB, then
  33). Here it begins after 8 s.
- PartitionAlloc takes the address space by 2 MB and never gives it back, and a
  run of pages once cut for one size of objects stays that size's (which is a
  protection, and stays). Of the 1 GB that iOS leaves a process on a device of
  512 MB that is the scarcer half. So the ends of the 2 MB that were too short
  for the next run are kept and serve shorter ones, and objects of more than
  32 KB come in two sizes for each power of two, not in four to eight. By the
  32-bit Linux build, lenta.ru holds 114 MB of addresses instead of 122, habr.com
  109 instead of 117; on a device it is not measured yet. SIGUSR1 logs what each
  partition holds ("vi: partition ...").
- When the app leaves the screen it gives back what it can have again, as iOS
  ends the apps first that hold the most: the hidden page's textures, Skia's
  caches, and then, 2 s later and in 5 s of a background task, the garbage of the
  page's heaps and the allocators' empty pages (`giveMemoryBack:`, shell/
  vi_application.mm). Not while a page plays sound.
- Pictures are kept as they came (JPEG, WebP), on the disk: Blink writes them
  there once they have been drawn, and those nothing has drawn after half a
  minute. A front page of 226 of them, most out of sight, kept 14 MB in memory
  for just the half minute in which it loads and an iPad 2 has the least left;
  where those in memory are more than 1/128 of the device's, they wait 4 s
  (`ParkableImageManager::much_waits`).
- An SVG picture, most often an icon, is to Blink a document of its own, with a
  page, a frame, styles and a scheduler's queues: 100 to 200 KB for a few
  hundred bytes of SVG, and an article of Wikipedia's has 25 of them. One in
  which nothing moves or loads lets its document go three seconds after
  something new was drawn of it (feature `SvgImagesRest`): its size stays, and
  what was drawn, for each size and colour scheme; for another one the document
  is made anew (`SVGImage::RestIfUnused`, `EndRest`).
- Blink's heap keeps the results of layout and the shaped text on pages of
  their own (`LayoutResultSpace`, `InlineItemSpace`). Among the document's
  other small objects they left, when the next layout replaced them, pages
  with a few live objects each: 45 of the 110 MB that a long article's heap
  took (desktop Chrome's memory-infra shows it: the same objects in the same
  heap). The container of a line, 2 KB for every layout of every block of
  text, is used again (`LogicalLineContainer::Take`). So are, instead of
  becoming garbage, what a frame's paint knows of transforms and clips and the
  list of its layers (`GeometryMapperTransformCache`, `OldPendingLayerMatcher`):
  up to 9 MB while lenta.ru's main page loads. An element without a border
  image or a mask no longer gets four copies of the description of none.
- A collection leaves holes between what lives, and of the 28 MB that
  rutube.ru's main page has in Blink's heap half were holes. Upstream fills the
  largest first, which is quick and leaves every page a little in use; here the
  smallest that is of any use (256 bytes) goes first, and the large ones stay
  whole until their page is empty (`FreeList::Allocate` in v8/src/heap/cppgc).
  By the allocations of nine sites, recorded in the 32-bit Linux build and
  played back in either order, 3 to 9 % less memory stays in use (rutube.ru
  22.9 to 20.7 MB), and a long article gains nothing.
- While a collection's pages are still being swept, upstream gives an allocation
  an empty page before it looks for holes in those of its own kind, and the heap
  grows although half of it is holes. On 32-bit processors the holes come first
  (`SweepForNormalAllocation` in v8/src/heap/cppgc/sweeper.cc): 247 to 218 pages
  of 128 KB on rutube.ru, 239 to 203 on sports.ru, 147 to 123 on lenta.ru, 588
  to 562 for the long article (the 32-bit Linux build, one to three visits each).
  The page's own thread does more of the sweeping for it, up to a page for each
  allocation that finds no room.
- Where each letter of a text stands is worked out for the breaking of lines and
  took 8 bytes a letter for as long as the text was there. It goes when a block
  is laid out, and is worked out again for a selection or a click in it
  (`ShapeResult::ForgetPositionData`): 2.4 MB of the long article's.
- HarfBuzz reads a font's tables where CoreText has them, not in a copy for
  every typeface.
- The window has a color buffer and no other: Skia draws it without depth or
  stencil. That is 4 bytes for each pixel of the screen, 3 MB on an iPad 2 and
  12 MB on one with a Retina screen.

### Pages

- Animations that change nothing on the screen (a spinner scrolled out of
  it, a progress bar at rest) are drawn 10 times a second, not 60, after half
  a second of that (`LayerTreeHostImpl::SetNeedsFrameForAnimations`). On
  YouTube at rest such frames were 70 % of the processor's time.
- An animation without an end is an ornament (a spinner, a placeholder that
  shimmers, the dot that pulsates in the menu of every article of
  Wikipedia's), and runs while the page behind it loads. An A5 draws those the
  compositor runs 30 times a second, and those the page's thread has to draw
  10 times (an A4 20 and 5, an A6 60 and 25), unless something else needs the
  frames too (`base/ios/old_processor.h`). Scrolls, transitions and animations
  that end keep every frame. While the page scrolls, those the compositor runs
  wait for a second between two steps. SVG's own animations (`<animate>`), with an end or
  without, get some 20 a second on an A5 and 10 on an A4.
- Where the device has no time left over, ornaments and moving images get a tenth
  of it (`base/ios/ornament_share.h`, patch 0167): they rest twenty times what a
  frame of theirs takes of the compositor's thread (ten times on two processors), a
  second at most, and both kinds go in one frame. Those the page's thread draws rest
  a second while it has other work (half of one on two processors). A page of a
  hundred shimmering placeholders costs an iPhone 4 some 80 ms a frame, on all
  threads together, and 20 of them a second left next to nothing to the page, which
  had yet to load what belongs in their place: ten loads such as sites have (objects,
  strings, JSON, new code) ran 1.4 times a second next to them when cold and 8 times
  when warm; now it is 12 and 116, and 14 and 138 without placeholders. With time to
  spare they move as before. `--vi-ornament-share=0` is the way before.
- An animation that goes on for more than a minute is an ornament too: pikabu.ru
  has spinners of a thousand turns beside pictures that were loaded long ago, and
  they kept 60 frames a second going for good (patch 0168).
- What is animated so is a layer of its own, and so is what lies above it. Each
  costs an A4 a sixth of a millisecond a frame, moving or not: a page with a hundred
  shimmering boxes scrolled at 18 to 24 pictures a second, at 29 with the shimmer
  stopped, at 55 without it. On one processor the first twelve ornaments of a page
  run, the most that a spinner is made of, and what comes after them stands still, as
  its page has it without the animation: 48 to 57 (`IsOneOrnamentTooMany` in Blink's
  css_animations.cc; `--vi-most-ornaments=0` for all).
- Animated images have a clock each, and a forum's page a dozen smileys in
  sight: some frame of one of them is due at nearly every refresh of the screen,
  and has its tile drawn and the layers composited again. Where there are more
  than two, those due meanwhile go on together, some 10 times a second on an A5
  and 5 on an A4 (`ImageAnimationController`); one or two, which the page may be
  about, up to 30 and 20 times. Images behind the time catch up, and one with a
  loop as short as the wait would come round to the same frame each time: such
  go on by one frame at a time. While the page scrolls they too wait for a second.
- Many a page at rest asks for frames all the time, and nothing on the screen
  changes in them: a script looks at every frame where the page is, a
  carousel's timer measures its pictures fifty times a second, an animation
  goes on far below what is in sight. Each such frame has style, layout, paint
  and intersections gone through all the same. Of the time of the page's thread
  at rest they were 94 % on vk.com, 88 % on rutube.ru, 56 % on lenta.ru and
  54 % on ok.ru (in Chrome on a PC, the advertising blocked but for lenta's),
  and one takes an A5 10 to 70 ms. After three close upon one another the next
  wait four times as long as the last one took, within 80 and 160 ms on an A5
  (`ProxyMain::HoldAnimateRequest`). The first that does change something ends
  it, and so do the user's input and a canvas that sends the screen frames of
  its own. What a page shows must not slow down by it, so there is more to it:
  - Frames that scripts ask for by `requestAnimationFrame()`, by which some
    also do their work in parts, and those of animations wait only after two
    seconds filled with frames in vain. One that changes something makes up for
    a third of a second: what takes three steps a second is left alone.
  - What changes at regular times (a clock, a cursor, a slow game's steps by
    the clock) comes in time: from a little before the next is due nothing
    waits.
  - A loop that counts its frames shows by as many in vain between two changes
    as before, in a longer time: scripts' requests are not held for the next
    five minutes then.

  The rules were tried on a model of such loops, with frames of 5 to 50 ms.
- In a frame of an animation most layers of the page stand still, and theirs
  need not have their tiles put in order again
  (`PictureLayerTilingSet::IsAtRest`): that, and looking through all of them
  twice for one that is not ready, was some 15 % of the compositor's time on
  YouTube.
- While a page loads, each script and each piece of text that comes in asks
  for a frame, and the style, layout and paint of one take an A5 a tenth of a
  second to a whole one, for a sight that lasts until the next. After such a
  frame the page's other tasks have twice its time to themselves, up to a
  second (`kRestAfterLongFrames`; for 40 s after a navigation, and not while a
  finger is on the screen or an answer to a tap is due).
- The scripts a page loads from other sites with `async` (counters, widgets)
  run when the page's own scripts and its text leave time for them, at the
  latest 2 s after they have come, in a page's first 40 s
  (`kLowPriorityAsyncScriptExecution`). Chromium has this only for devices of
  3 GB and more, with 1 s and 3 s. In Chrome on a PC slowed down ten times two
  news sites showed their main picture 1 to 1.5 s sooner for it (of 3).
- AVIF pictures are shown, but not asked for (`ImageAcceptHeader`, and `<source>`
  of that type is passed over): a video's thumbnail of 720x404 takes an A5 34 to
  55 million cycles as AVIF, 14 to 16 as WebP and 7 as JPEG, and is as AVIF an
  eighth smaller than as WebP.
- Web fonts are unpacked (WOFF2) and checked (OTS) once, and kept so in files of
  the app's caches, 8 MB at the most (`KeptWebFonts`; the name is the received
  file's SHA-256, "Clear browsing data" removes them with the cache). Each visit
  of a news site did it anew for its 6 to 14 fonts: 0.1 to 0.4 s of an A5's time
  before text could be drawn with them. The fonts are mapped from there, the
  first time too, so that iOS can take their 1 to 3 MB back; before, they lay in
  a buffer that doubles when it is full, as long as the page did.
- A file that a page fetched does not register for notices of low memory
  (`kOneMemoryConsumerForResources`): that was a task on the app's main thread,
  one more when the file went, and at every notice two for each file. The
  memory cache tells them all.
- While a finger moves what the compositor scrolls by itself, the page's
  thread is less important than the compositor's and the GPU's
  (`kLowerPriorityForCompositorGestures`, which Chromium has for Android).
- A page behind the one shown stops its timers and tasks after five minutes
  (Android's), and until then runs what the one shown leaves time for.
- What CoreText said of a family or a fallback font is remembered (4 % of
  the page's thread in an article with links in many scripts). So are a
  letter's glyph and advance, for which every word went through HarfBuzz's
  tables and Skia's locks (2 %), and the bounds of its outline come from the
  font, not from an outline made to be measured (1 %).
- Links are not hashed to see whether they were visited, of which nobody keeps
  a record here (1 % of the page's thread in the same article), and nobody
  waits for reports of long animation frames.
- What Skia makes a table of the fonts' weights from, eleven fonts loaded only to
  be asked (0.54 s on an iPhone 4), is not asked for before iOS 8: iOS 7 gives
  the very numbers that Skia takes without an answer.
- The browser's side is not told of each file a page has loaded, and of its
  certificate only once the user has let a wrong one pass
  (`ReduceSubresourceResponseStartedIPC`): only parts of Chrome listened. The
  clock is not read twice for each address a script asks a link for: it was two
  thirds of the 1.5 s that these took habr.com, as iOS 7 has no clock that is
  read without a call into the kernel.
- Pages aligned to 64 KB and more are asked for where the last ones were
  found: the kernel's search from the start, and its misaligned answers,
  were 1.5 % of the page's thread.
- Skia's shaders, and ANGLE's translations of them, stay on disk for the next
  start (`GrShaderCache` in the profile, up to 1 MB). content_shell names no
  directory for them, so each start made them all again. Not in the database
  Chromium 150 has for it (`GpuPersistentCache`): an error there ends the
  GPU's process on purpose, and that is the app's here.
- What iOS's driver compiles them to is kept too, on iOS 6 and 7. It compiles a
  program when something is first drawn with it, and on an iPhone 4 that was
  1.4 s before the first picture of each start. Its own cache is in the app's
  caches (`com.apple.opengl`) and holds until the device starts anew. It was of
  no use before: it locks its files, for which iOS ends an app in the background
  (see [the browser](#the-browser)), and it writes through stdio without a
  flush, so an app that iOS ends leaves files that do not fit together, which
  the next start throws away. Now the locks are let go of in the background, and
  the files are flushed after each new program. A file `nodrivercache` in
  Venetium's directory does without; on other versions of iOS, where nobody has
  seen yet whether the app stays in the background, one named `drivercache` has
  it tried.
- On devices of less than 1 GB pages have no service workers
  (`base/ios/left_out.h`). Each is a thread with a V8 of its own: 3 to 5 MB and
  0.3 to 0.4 s of an A4's time at each start, and its site's page cannot load
  before it has started, nor any of its requests without it. Many sites have
  one only for messages from their server, which do not reach this browser.
  Sites get on without: of iOS's browsers only Safari has service workers.
  `--vi-service-workers` in `flags` gives them back.
- Google's interfaces for advertisers are off: Topics, the auctions of
  Protected Audience (each bidder's script runs in a V8 of its own), Shared
  Storage, Attribution Reporting, Private Aggregation and fenced frames, with
  them the databases they open at the start. So is the record of sites that
  only bounce the visitor on (DIPS), by which Chromium clears their cookies
  where third-party cookies are blocked: here they are not, and it would only
  write. Nor are there the two shader caches of Dawn, which is not built.
- An A4, an A5 and an A6 load everything over TCP, nothing over QUIC (HTTP/3),
  which Google's and Cloudflare's servers offer. There the browser is the transport
  itself: a system call, a decryption and a search for the stream for each
  packet of some 1300 bytes, and the acknowledgements to send. Over TCP the
  kernel does that, and TLS hands on 16 KB at a time. QUIC saves a round trip
  for each new connection, and some networks let none of it through.
  `--enable-quic` in the file `flags` brings it back. (Reasoned, not measured.)
- A build of Chromium that is not Google's takes the state of its features from
  a list of the experiments Google runs
  (testing/variations/fieldtrial_testing_config.json), one for each system. That
  for iOS has hardly any of the engine's, as Chrome there is WebKit: 164 that are
  on on Android and the desktops alike were off here. Those that save such a
  device something are on now (`VI_ENABLED_FEATURES` in shell/vi_main.cc says
  what each does): a request that goes with the first packet to a server known
  from before (TLS 1.3's early data, which Google's, Cloudflare's and VK's
  servers take: in the Linux shell such a connection was ready after 0 to 1 ms,
  not 47 to 56), the cookies and the cache opened as the app starts, a page's
  request sent before anything is made to show the page in, scripts before
  pictures on the network's thread too, HTML parsed as it comes, a second tap on
  a link that does not start its page again. Those meant for more processors and
  more memory are not (pictures decoded before they are in sight, layers that are
  kept in the GPU's process as well).

### The graphics chip's programs

Skia makes a GL program for each kind of thing it draws, and the driver of a
PowerVR SGX compiles it for the hardware when something is first drawn with it:
on the one thread that draws everything, 10 ms to 1.4 s for each on an iPhone 4.
No picture is shown meanwhile. habr.com takes some 40 programs, which were 9 s of
its first minute, and so a scroll there stood still for 2 to 4 s at a time. What
is kept of them (see [Pages](#pages)) spares that from the second time on, but
after a restart of the device, and at each start on another iOS than 7, all are
compiled anew. The long ones also run slowly: a picture of 512x512 pixels is drawn
in 1 ms, a gradient in 33, one pass of a blur in 180 to 500.

So Skia has few and short programs on the graphics chips of A4 to A6
(patch 0153, `GrSimplePrograms.h`; `--vi-simple-programs=0` is Skia's own way):

- a gradient without hard edges is drawn as what it is, a strip of 256 colours,
  by the program that draws pictures. Skia's own works out for each pixel between
  which stops it is, in the colour space the page asks for, and is another one for
  each number of stops and each kind of end;
- every blur (filters, backdrops, shadows) has one program of seven samples. Where
  the samples are is computed at the corners of what is drawn, not for each pixel,
  so that the chip fetches them ahead. What is around the picture, which is
  nothing, its edge or its mirror image, is drawn around it first, not worked out
  for each sample. A larger blur than that has a smaller picture, as Skia does it
  too. 35 ms for a pass of 512x512 pixels;
- nothing is dithered, which was a part of each gradient's program;
- a picture of YUV planes (a photograph) is not kept to its wanted part by the
  program: half a pixel from beside it may show at an edge.

With that, the same minute of habr.com took 5 s of compiling, not 9, and the
longest standstill was 0.6 s. Side by side, pages of gradients, blurs, shadows and
photographs differ by less than one level of 255 on the average, and in a few
places of a strong blur by up to 18.

That is what is left after each start of the device, when the driver's cache is
empty, and at the first sight of each new kind of thing. But what the driver has
compiled it has for every context of the app: six programs that took an iPhone 4's
driver 4.4 s took it 0.1 s after a thread with a context of its own had compiled
them, and that thread did not hold up the one that draws. So programs are made
ahead:

- ANGLE tells the app of each program that is drawn with, and in which way (patch
  0165, `ProgramGL::noteDraw`). Tried one by one, the driver of an SGX 535 compiles
  a program anew for three things of a draw's state only: whether it blends, which
  channels it writes, and which channels its textures have (alpha, luminance, both,
  or colours). Not for the target's format, the textures' filters, edges and sizes,
  or how the corners' data is laid out;
- the app keeps these programs, 2 KB of text each, in `GL Programs` among its
  caches: the 120 that were needed most often and last (32 on 256 MB);
- after the device's next start a thread has the driver compile each of them in
  each of its ways, by drawing three corners with it that are all at one place, and
  so no pixel (`shell/vi_programs_ahead.mm`). 77 programs took 10 s of an iPhone 4
  that had nothing else to do. In the background the thread waits, as OpenGL ES may
  not be used there;
- it comes after every other thread of the device, those included that launchd keeps
  in the background (a VPN's program). On one core such a thread may come to hold a
  lock while others have work for seconds. So whoever goes to sleep over one of
  base's or PartitionAlloc's locks lends it a place among the others until then
  (compat/libsystem.c; iOS 10's own locks do that);
- a device that has no such list begins with the app's: `app/Resources/
  programs-535.bin` for A4, `programs-543.bin` for A5 and A6, made of the lists of
  such devices by `tools/gl-programs.py`. If pages draw with none of its programs,
  it is another build's, and is left alone.

`--vi-programs-ahead=0` does without. In a minute of habr.com on an iPhone 4 as it
is after a start of the phone, compiling then took 0.3 s, not 7.5. On an iPad 2,
104 programs took 7.3 s of one of its two cores, within the 19 s in which the first
page was loaded and scrolled.

One program took the driver 2.6 s: SVG's noise (`feTurbulence`), which an
advertisement uses, with `feDisplacementMap`, to give a box ragged edges. Such a
program looks into a table some 24 times a pixel for each octave of the noise, and
where a part of the box moves, it runs for each picture of the screen: 4 s each on
an iPhone 4, 0.15 s on an iPad 2, for as long as the box is in sight. On A4 to A6
noise is one colour, the mean of what it would be, and displaces nothing (patch
0166; `--vi-noise=1` has it worked out). The box has straight edges, and grain over
a picture is an even veil.

What was learnt of an SGX 535 on the way: arithmetic in `mediump` takes six times
as long as in `lowp`, but `lowp` moves a flat colour by up to three levels, so the
blur stays in `mediump`; and reading a texture at a place that comes out of a
varying as it is costs next to nothing, while a place worked out for each pixel
made the same blur half as slow again.

### Letters

What the parts of a page that come into sight take in the thread that prepares
their drawing is letters: 554 of 566 ms while habr.com was scrolled on an
iPad 2. (More than half of that was one advertisement's lettering, the edges of
a font with rough edges, which nothing here helps.) A letter's picture is asked
for once for each quarter of a pixel that it may begin at, for each size and
weight, and CoreGraphics works out its outline and fills it each time, 57 us on
that iPad. A synthetic bold letter, where a font has no bold one, was an outline
of the outline, filled by Skia four times as wide as it is and blurred for the
parts of a pixel, which iOS's text does not use. Now (patch 0156, `LettersOnce`
in Skia's SkScalerContext_mac_ct.cpp):

- a letter is drawn once, four times as wide as it is. Four columns of that are a
  pixel, and its four pictures begin at one column after another, each a sum of
  four neighbours, which NEON adds up eight pixels at a time;
- the wide picture is filled by an own loop from the outline that CoreText gives,
  in whole numbers: 32 us, where CoreGraphics takes 71. What has no outline is
  drawn by that. The two differ by less than 2 levels of 255 on the average, and
  by 0.05 % in how dark the letters are in all;
- a bold letter is the same picture with its edges moved out;
- what is asked for the same letter again (its width and its bounds) is kept.

The letters of the page itself, 227 ms of those above, are 102 ms at the most now.

For a weight that a family does not have iOS 6 gives another family's font:
Courier New at 500 was shown as Helvetica, and Helvetica at 600 as its regular
face made bold. Weights between regular and bold are now looked for among the
family's own faces, as CSS says. And `system-ui` is iOS's own font: a page that
asked for nothing else was set in Times (patch 0157).

### The network

An iPhone 4 behind a VPN is what these are for. The VPN answers each connection
on the device itself at once, and the server's first word comes 0.8 to 3.6 s
later; the first name asked for after a pause took 2 to 3.7 s, the next ones
0.12 s. A page needs its own server's name and connection, and only when it is
there does it name the servers of its styles and pictures, which begin at the
beginning. The numbers below are the 32-bit Linux build's, on a network made as
slow (work's slownet.c and slowproxy.mjs: a connection 1.2 s, each way 0.15 s).

- On iOS 7 a page lets other programs work while its requests are under way
  (compat/giving_way.c says how). launchd runs a program in the background there
  with priority 4, unless its list of properties asks for more, and an app's
  threads have 31: on one core, a VPN's or a proxy's that all the connections go
  through did not run at all while a script did. Names were not found within the
  30 s that iOS gives that, connections took 13 s instead of 2. The page's thread
  and its helpers are stopped now for up to 60 ms at a time while such a program
  has something to do, and keep a third of the processor at least (a seventh, if
  the page is being left). habr.com's articles, asked for while a page of ria.ru
  was still at work, were answered after 5.7 and 7.2 s, not 12.3 and 16.2; pages
  opened with nothing else at work take as long as before. `--vi-give-way=0` in
  `flags` is the way before. (The program's own remedy is one entry in its list
  of properties: `POSIXSpawnType`, `Interactive`.)
- The servers that a site's pages took things from the last times are connected
  to as soon as a page of the site is asked for (`net::PageConnections`,
  net/http/page_connections.h). Chrome has the same from its LoadingPredictor,
  which needs chrome/'s profiles and databases; this one learns from the requests
  that ask the network's part for a connection, so that what comes from the cache
  counts for nothing. At most four servers and eight connections at a time, one
  to a server that speaks HTTP/2; a server that is no longer needed is forgotten
  after a few visits. 100 sites are kept, in `Network/Page Connections` of the
  profile, with the servers' names and nothing of the pages'. On ria.ru's second
  page after a new start of the browser the pictures on the screen were there
  after 2.6 to 2.8 s, not 3.8 to 3.9; where the pages' servers are the page's own
  (kp.ru), or a page is another server's (rbc.ru by region), nothing changes.
- Which servers speak HTTP/2, and which sites take https only, is kept between
  runs (`Network Persistent State` and `TransportSecurity` in the profile).
  content_shell keeps neither: each start learnt it anew, with a connection for
  each of a page's first requests, and http asked first. Four news sites with
  two pages each made 106 connections, not 139.
- Of a server that is not known yet the first request finds out whether it speaks
  HTTP/2, and the next ones wait for that (`kOneConnectionFirst` in
  net/http/http_stream_factory_job.cc), up to 4 s, not 0.3 (`kHTTP2ThrottleMs`).
  They opened up to six connections, and nearly every server then closed five of
  them unused; each cost the VPN's program a fifth of a second of an A4's time. A
  server without HTTP/2 is remembered, and is asked over several from then on.
  Twelve sites took as long as before, with 73 connections instead of 105 and 199
  instead of 248 in two series.
- A server's last address is used while its name is asked for anew
  (`kLastAddresses` in net/socket/tcp_connect_job.cc), up to an hour after its
  time, which is a minute, as iOS does not tell a name's own; not one from before
  a change of the network. If the server has moved, the new address is connected
  to as soon as it is known, as before. A page 70 s after the last one of its
  site began after 0.01 s, not 2.5 (a name took 2.5 s there). That needs
  Chromium's newer way of connecting (`kHappyEyeballsV2`), which the tests of
  Chrome's builds have on and which is off by default.
- The first page's name is looked up while the engine still starts
  (`LookUpFirstPage` in shell/vi_application.mm).
- An address typed without a scheme is asked for by https first, as in Chrome
  (shell/vi_typed_address.h). By http first, as it was, nearly every site only
  sends one on to https: a connection and a round trip for nothing. If https
  fails, http it is; if it is not answered for 5 s, the server is asked by http
  too, and gets its way if it has a page there and does not lead back to https.
  (Chrome gives https up after 3 s; behind that VPN good servers take longer.)
- While one types, a connection is made to the server of the page from the
  history or the bookmarks whose address the letters begin, or else to the search
  engine's (`connectAhead:` in shell/vi_browser.mm); when the app comes back
  after 30 s and more, to the open page's. After two minutes away the
  connections from before are closed: one whose other end is gone without a word
  takes the next request with it, and 10 s until that is noticed.
- Cookies are written when the app leaves the screen, and what pages store
  (`writeWhatSitesKeep`). Chromium writes cookies half a minute after they were
  set, but iOS stops an app a moment after it was left, and may end it then
  without a word: who signed in to a site and went for a code to another app
  could find themselves signed out.
- "Clear browsing data" forgets all of these with the history or the cookies.

## Status

- [x] the toolchain: base (with Rust) links for armv7 / iOS 5.0, every import
  checked against iOS 5 (`vi_probe`)
- [ ] V8 for armv7 on Darwin (`d8`): the x86 host build of V8 builds and
  runs (with the 32-bit C library installed)
- [x] the content layer in one process: `Venetium` links (118 MB of code),
  every import checked against iOS 5 (`check-imports.py --sdk`: no strong
  import newer than iOS 5; lazily bound, never called: Dawn's, from the
  IOSurface shared images software compositing does not use), packaged by
  app/ (.deb and .ipa)
- [x] Venetium on a device: iPad 2, iOS 6.1.3, google.com over HTTPS,
  drawn by Blink (in software), V8 without JIT
- [x] iOS 7 (iPhone 4, 7.1.2): Speedometer 3.0's ten iterations
- [x] iOS 5 (iPad 1, 5.1.1, 256 MB): starts, light pages (above)
- [ ] iOS 8 (users' devices): it started and drew pages; the keyboard
  ended it (fixed above, not confirmed on a device yet)
- [ ] iOS 9, 12; touch, keyboard, scrolling
- [x] the Venetium interface (the look of Chrome for iOS on iOS 6): on an
  iPad 2, the tabs, toolbar, menu, new tab page, address bar with its keyboard
  and suggestions, history and find in page; on an iPhone 4 (iOS 7.1.2) a
  phone's: the bar at the top and at the bottom, gone while a page scrolls, the
  keyboard with its row, the menu, the tabs as cards, find in page, the dark
  theme. iOS 7 gives an app linked for iOS 5 the keyboard and the bars of iOS 6
- [x] its ad blocker (EasyList and EasyPrivacy through the subresource
  filter's parts, as venetium-w10m's)
- [x] error pages and certificates' warnings as Chrome's, with a site's
  certificate errors passed once or always. Tested with badssl.com: an
  exception for expired.badssl.com lets wrong.host.badssl.com and
  untrusted-root.badssl.com through.
- [ ] the address bar at the bottom, the toolbar hidden while scrolling
  (on an iPhone 4: by the test command `scroll`, not by hand)
- [x] V8's JIT on a jailbroken device (iPad 2, iOS 6.1.3): code pages
  writable and executable at once, without MAP_JIT (one region per process
  on iOS: PartitionAlloc's and V8's own mappings skip it on 32-bit iOS);
  r9 not callee-saved (Apple's ABI); Wasm code without a CodeRange; the
  snapshot's builtins call C soft-float (`arm_float_abi = "softfp"`: else
  Math.sin(1) is 1, jitless too). `Documents/jitless` turns it off.

  Not every jailbreak's kernel gives a page both. Apple's drops the
  execute bit of a page asked to be writable too, and says nothing
  (`vm_map_enter`, `vm_map_protect`; but for the one region a process
  with the dynamic-codesigning entitlement maps with MAP_JIT), so the
  first compiled code that runs is a fault at its own address. A
  jailbreak's kernel patches take that out; an iPhone 4S's with iOS 8.4.1
  did not: five crash reports, SIGBUS (KERN_PROTECTION_FAILURE) with the
  pc at the fault's address, four of them called from
  `RegExpImpl::IrregexpExecRaw`, and none with the JIT off. So main()
  maps a page both ways V8 does and runs code in it (shell/vi_main.cc):
  where that fails, V8 is started `--jitless`, and the settings' switch is
  off and says why. Each way runs in a child process with a deadline.
  The first version (150.7871.222.4) ran them in the process itself with
  the fault caught, and on that iPhone 4S a page made writable and
  executable by mprotect() did not fault once: the instruction faulted
  where it stood again and again, some 45,000 page faults a second with
  no signal, and iOS ended the app for not starting in 20 s (0x8badf00d,
  "failed to launch in time", the main thread in `MadeRwx`), at every
  start. A child not answered in 3 s is ended, and its way "hangs". What
  else such a kernel allows is tried then too, as probe/jit_probe.c does:
  the MAP_JIT region, and a page written first and made executable
  after. That iPhone 4S ran both ("mapped rwx: faults; made rwx: faults;
  MAP_JIT: runs, one region only; written, then made executable: runs").
  The answer is kept for the boot (`codecheck`: kern.boottime, the mode,
  the report), so the deadline is waited for once a boot.

  Where the MAP_JIT region runs code, V8 puts all of its code there
  (`--jit-region-mb=64`, patch 0077). 32-bit V8 has no code range: each
  code page is a mapping of its own, and a range would be each isolate's,
  where a process gets one MAP_JIT region. So V8::Initialize maps one
  region of 64 MB for the process, writable and executable from the
  start (as the kernel maps such a region only), and every isolate's heap
  takes its code pages from it (a BoundedPageAllocator) instead of the
  platform's allocator. The pages' protection is never changed: a change
  would be refused, and a decommit (V8 maps new pages over the old ones)
  would make them a plain mapping's, which runs nothing; pages given
  back are discarded (madvise). WebAssembly, whose code has reservations
  of its own, is not offered then (no `WebAssembly` global). Where the
  region cannot be mapped, V8 interprets. The log says which: "vi: the
  kernel runs code the process writes only in one MAP_JIT region: V8
  compiles into one of 64 MB at 0x... (...)", found in the address space
  (V8's tag 255, writable and executable), or "... which V8 could not
  map, so it interprets"; where the region runs nothing either, "the
  kernel does not run code the process writes, so V8 interprets".
  `nocode` in Venetium's files pretends the plain way faults, which puts
  V8 in the region on a device that does not need it (for trying it on
  one's own devices). The check's logic was run on the build machine (x86
  code in place of ARM's: as it is, without PROT_EXEC, as iOS 8's kernel,
  and code that never returns)

  (iOS 10's CoreGraphics ends an app over a variable font one of whose named
  instances has the name 2, as "Regular" may be: it looks for the style's name
  among the instances and finds itself, until the stack is used up. The kernel
  then has no room for the signal either and says SIGILL of the main thread. Found
  on ozon.ru; `fvar`'s number of instances is set to 0 in web fonts there:
  web_font_decoder.cc, patch 0196.)

  On an iPad 4 with iOS 10.3.4 (jailbroken by Socket) V8 got no region, up to
  .24, and interpreted: JavaScriptCore, which UIKit loads there, had taken the
  process's one MAP_JIT region first (16 MB, tag 64 in the address space). Now the
  region is taken at the start of main(), before UIKit, and handed to V8 (patch
  0194); and where memory of any kind runs code, as on that iPad, it is such
  memory, and JavaScriptCore keeps its own.
- [x] FFmpeg (H.264, AAC, MP3) for 32-bit ARM iOS with its ARM assembly
  (NEON, VFP, ARMv6, in Thumb-2: `tools/gen-ffmpeg-config.py` puts iOS
  arm64's configuration and Linux arm-neon's together, without .arch and
  .fpu, which clang's assembler takes for ELF only); pages get H.264 video
  only (`media_decode_h264_video_only`: VP8, VP9, AV1, HEVC unsupported),
  which YouTube then serves and plays
- [x] the GPU (iPad 2, iOS 6.1.3: PowerVR SGX 543, OpenGL ES 2.0): ANGLE's
  GL renderer on EAGL; compositing, rasterization, canvas and WebGL
  hardware accelerated (chrome://gpu), Skia's Ganesh on GL
- [x] video at full frame rate on an iPad 2, composited on the GPU (a
  320x176 H.264 video drops 40% of its frames in software, 0.7% so). H.264
  Main at 30 fps, decoder time a frame, C / NEON: 640x360 at 1 Mbit/s
  16.1 / 10.6 ms, 0.9% / 0.6% dropped; 1280x720 at 2.5 Mbit/s 50.4 / 32.8 ms,
  5.6% / 1.1-1.7% dropped. VideoToolbox's hardware decoder, unsandboxed (the
  .deb): the process's CPU time a 720p frame 22.4 ms (51.4 ms with FFmpeg's
  NEON), frames dropped only when the video loops and a snapshot is taken;
  YouTube serves 854x480 then, and plays it. In the background the video
  pauses and plays on (twice to Settings and back: 25 of 1390 frames dropped)
- [x] scrolling a page of 30 JPEGs, text, rounded corners and shadows at
  12 px a frame: 17.3 ms a frame (5 of 1660 longer than 34 ms); the raster
  worker idle (GPU rasterization's is the GPU thread's), so that more of them
  (`--num-raster-threads`, 1 of 2 cores as Chromium counts) would not help
- [x] partial redraw. Test page: six translucent full-screen layers over
  text, and a 40 px box turning at 60 fps. Over 20 s, the GPU thread takes
  2.64 s of CPU instead of 4.06 s with `--ui-disable-partial-swap`, viz's
  thread 5.46 s instead of 7.08 s, and the process 20.4 s instead of 23.9 s.
  Each frame presents a 44x44 rect. Scrolling, whose damage is the whole
  screen, takes 17.1 ms a frame (17.2 ms before retained backing).
- [x] YouTube's home, then eight videos one after another, 30 s each
  (iPad 2). Before the fixes above, the process ran out of address space at
  the first to fourth video: about 960 MB mapped, 332 MB of it files, the
  largest gap 2 to 7 MB. With them it plays all eight: at most 835 MB
  mapped, 203 MB of it files, the largest gap 16 MB or more.
- [x] arm64, for iOS 11 and later (first run on 2026-12-31: an iPhone 6s, iOS
  14.8, jailbroken by checkra1n). `args/ios-arm64.gn`, `make package
  VI_ARCH=arm64`. It is compiled and linked by Chromium's own clang and lld,
  against the same two SDKs, with every framework a weak link as above, and says
  that it was made with iOS 12's SDK: UIKit takes an app of a later one's for one
  that knows dark mode, cards and scenes. No link-time optimization and no
  profile yet.

  What iOS 14 wants of a program in /Applications that iOS 5 to 10 did not:
  - **the GPU by name.** A platform application may open only those of the
    kernel's drivers that its signature lists
    (`com.apple.security.iokit-user-client-class`). Without the list there is no
    EAGLContext and no Metal device; the system's log has "System Policy: deny
    iokit-open AGXDeviceUserClient".
  - **`uicache --path`.** The newer uicache registers nothing unless told what
    (postinst).
  - **an installer that cannot be root.** `/` is mounted nosuid there, so
    vi_install would run as the browser does: it is not used, and an update is a
    file to download.

  **V8's code in pages that turn** (patch 0191). MAP_JIT is refused there with
  every entitlement tried, and a page that is writable and executable at once
  loses the latter. But a page that was written and then made executable runs,
  and may be made writable again. So V8 has one region for its code (256 MB, half
  of it WebAssembly's), mapped writable; a fault within it turns the page of 16
  KB to what the access wants, and the instruction goes on. In the first tests:
  fib(30) 43 ms, in WebAssembly 14 ms, a worker's code runs as well.

  Addresses: an app has 7.4 GB of them there, 3.4 GB free in pieces of 1 to 1.7
  GB, which is too few for PartitionAlloc's pools of 8 GB (they are halved until
  they fit). With `com.apple.developer.kernel.extended-virtual-addressing` it has
  59 GB.

  A good part of what Venetium does its own way was written for `IS_IOS &&
  ARCH_CPU_32_BITS`, when there was no other. What is not about short addresses,
  slow cores or the graphics chips of A4 to A6 goes for both now (patch 0193);
  without it the first page with a scroll ended the app.

  It draws by OpenGL ES, as on the 32-bit devices; Metal is built in and untried
  (`--use-angle=metal`)

## Without a device

- `tools/test-v8.sh`: V8's shell (d8) for the build machine, whose generated
  code V8's own ARM simulator runs, through `tools/v8-tests`: a graph of
  objects of every kind that a collection must leave as it was, with the
  collector pressed in 15 ways, and a little of all that V8 does (numbers,
  regular expressions, ICU, WebAssembly, workers), with each compiler. After
  every change to V8.
- `tools/test-v8.sh device`: the same with the machine code a device runs, as
  the compiler and ThinLTO made it. `tools/machorun` loads a command line
  program for 32-bit iOS on Linux, under qemu-arm: it maps the Mach-O file
  where it was linked to be and binds what it imports from iOS's libraries
  to glibc's functions, or to its own where these differ (malloc's zones,
  Mach's semaphores and clock, `sysctl`, which tells of an iPad 2, and
  Darwin's stack, which is aligned to 4 bytes). Programs without a window
  only; how long something takes there says little of an A5.
- How many instructions run says more, and what the processor waits for
  besides, more still: `tools/machorun/caches.py` has qemu record every block
  of code that runs, and takes it through caches as a Cortex-A9 has them
  (32 KB of instructions, the two TLBs, half of the second level for code).

- `args/linux32.gn`: the same tree as a 32-bit Linux program, with all of
  Chromium's own checks (DCHECKs) on, which a device's build has not. Its
  `content_shell` runs `--headless` in one process, as on iOS, and DevTools'
  protocol drives it: whether pages, made up or real, trip a check, whether
  they are laid out as in a build without the changes, what Blink's heap and
  the allocator hold, by class and by stack. Chromium's unit tests
  (`cc_unittests`, `blink_unittests`, `blink_platform_unittests`…) are built and
  run there too. It links to the system's 32-bit NSS, GLib and Expat. What is
  compiled for iOS only is not in it: the features that are on only there have
  to be named with `--enable-features`.

## On the device

- `tools/idevice.py` (Python's standard library, Windows' Apple Mobile
  Device Support or usbmuxd) installs the .ipa (`install`), reads the app's
  directory (`ls`, `get`), the crash reports and the system log, removes an
  app (`uninstall`), and forwards a port (`forward 2222 22`: a jailbroken
  device's SSH). `venetium://` opens the app (`uiopen venetium://` over SSH).
- The .deb installs over SSH (`dpkg -i`; its postinst runs `uicache` as
  mobile, without which SpringBoard on iOS 6 neither shows the app nor opens
  its URLs). Its files are then ~mobile/Library/Venetium's, not an app
  directory's (house_arrest has none): over SSH too. Its preinst looks at
  the room where /Applications is (the system's partition, unless the
  jailbreak moved the folder): dpkg unpacks the new files beside the old
  before it replaces them, so an upgrade wanted 280 MB and failed half
  way with "No space left on device". The old engine is removed first
  (140 MB then do), and too little room is said before anything changes
  (with `df` or `stat`, where the device has either).
- `engine/venetium_ios/probe/kq_probe.c`: what the device's kqueue does for
  base's message pump; `vi_probe`: base, threads (an IO thread's tasks too),
  thread_local, Rust; `vt_probe.c`: VideoToolbox's functions, a session of an
  avcC atom and what its callback is given, a frame's time (as root and
  unsandboxed it decodes; in an app's sandbox it is refused); `ca_probe.m`:
  whether a thread that commits a transaction of Core Animation's lays out what
  the main thread has changed.
- The engine logs its warnings and errors to `venetium.log` in Venetium's
  files (`--enable-logging --log-file`, shell/vi_main.cc): a failed CHECK's
  message is its last line. With a file `debug` there, all of it (the pages'
  consoles too), and for the first 20 seconds the UI and IO threads say that
  they run tasks (an IO thread that runs none has every thread's stack
  logged) and the window is saved as `snapshot-4.png` and `-10.png`
  (shell/vi_platform_delegate.mm), which costs a playing video frames; a
  `flags` file with `--log-level=0` has the whole log without them.
- The log says how long the user waited, as nothing but a log comes from most
  devices: when a site answered and when its page began, was drawn and had
  loaded; when an element went fullscreen after the last touch, and when the page
  had its new size; when a video began to play, and in which size; and, where the
  page's thread was the one that kept them waiting, the tasks of a second and
  more and the touches that waited as long.
- `killall -USR1 Venetium` (over SSH) logs every thread's stack and saves the
  window as `snapshot-101.png` (102, ...), with or without `debug`. It also
  logs the process's memory:
  - resident and virtual size;
  - where the address space ends, its regions by their tags (malloc's,
    stacks, IOKit's, PartitionAlloc's 253, V8's 255) and its largest gap;
  - the first GB by 2 MB, a letter for what holds each (P PartitionAlloc's,
    V V8's, G IOKit's, S stacks, M malloc's, F a file's, A and O other
    memory, "." nothing), and the gaps of 2 MB and more with their addresses
    (the room after the last region too);
  - the mapped files of 2 MB and more;
  - malloc's regions of 1 MB and more with what of each is in RAM, and
    malloc's zones with what each holds.

  At the start one line says where the address space ends, how much of it
  is free and the device's memory: what a log sent from another device
  tells of its iOS.
- content_shell opens DevTools' protocol to its own device at every start, on a
  port of 127.0.0.1 that chance picks, and so did Venetium up to .13: any app on
  the device could have used the pages through it. It is closed unless asked for
  (patch 0128).
- `--remote-debugging-port=9222` in the flags file, with `idevice.py forward
  9222 9222`, opens DevTools' protocol to a computer: the layer tree
  (LayerTree.enable, and a change for it to be sent), Runtime.evaluate,
  synthesized gestures (which wait for the page's main thread).
- `killall -USR2 Venetium` (over SSH) runs what the file `command` in
  Venetium's directory says, a line at a time, and removes it: `open ADDRESS`,
  `type TEXT` (as into the address bar), or a command of the interface: menu,
  tabs, newtab, home, back, forward, history, downloads, bookmarks, settings, find,
  bookmark, desktop, address, close, fullscreen (the window laid out as for a
  fullscreen page, and back), type:WORDS and enter (typed into the address bar,
  with its suggestions), judge:WORDS (an address or a search, into the log), dark,
  light, top, bottom, bar:N (the Nth button of the bar at the page's bottom;
  bar:close), list-row:SECTION.ROW and list-scroll:N (in a list that is open),
  panel:N (the new tab page's),
  size:320x460 (a phone's look on an iPad; size: ends it), upright and free (the
  interface's orientation locked, and not) or dismiss. With SIGUSR1's snapshots,
  a computer sees the interface without touching the screen.
- `venetium://open?url=ADDRESS` opens an address of the web, percent-encoded,
  from another app, and nothing else. Any app and any page in Safari can open
  such a link, and up to .13 it took a `javascript:` address too, which runs in
  the page that is open, and the interface's commands above
  (`venetium://ui?do=NAME`).
- `--vi-update-url=http://localhost:PORT/latest` in the flags file has updates
  looked for there: an answer as GitHub's API gives it, the package and its note.
  (Without https only from the device itself. The note has to be signed all the
  same.)
- When the device has stored too many crash reports, ReportCrash saves no
  more. The report is then only in the system log (`idevice.py syslog`
  during the crash).
- So Venetium writes down its own crashes (shell/vi_crash_log.mm): the signal
  or the exception, the thread, its registers and frames as `image+0xoffset`,
  at the end of the run's log and in `crash.new`. The next start begins its
  log with that and keeps it as `crash.log`, and some seconds later the log has
  the names of iOS's own functions in it, which the Objective-C runtime of that
  very device knows (its libraries have no symbols for them). A frame of
  Venetium's is `Venetium+0xoffset`: with 0x4000 added, the address in the
  unstripped link of that version (below). iOS's own report is made as before.
  A file `running` is there while the app is in front: found at a start with no
  crash written down, it says that iOS ended the app, for its memory or because
  it did not answer.
- A handler runs on the stack of the thread that crashed. Where that stack is what
  ran out there is no room for it, and the kernel ends the app with nothing
  written down: up to .20 that looked like an end by iOS. Every thread of the
  engine's has 16 KB for its last words now, at the beginning of its own stack
  (patch 0178), and the record says how much of the stack was used. (Tried on the
  PC with the handler's own code: work of the same kind without them leaves
  nothing.)
- After an end without a record the next log tells what there is to tell: the
  last figures of the run (memory, what of it iOS counts as the app's own,
  addresses, threads, open files), which are written every two seconds to a file
  that is mapped (`figures`), so that they are there however the app ended; the
  last forty lines of its log; and, once iOS has written it, what its own report
  says (the exception, the crashed thread; of the lists of who had the memory only
  Venetium's part). Each of iOS's crash reports of Venetium gets into a log once,
  also one from before an update. So the log a user sends, the one of the start
  after, is enough.
- A crash report's frames: the binary is stripped; the same link without
  `-Wcrl,strip,-x,-S` (the link is deterministic: the same UUID) has the
  symbols, and a frame's address is the report's minus the slide (the
  image's load address minus `__TEXT`'s 0x4000).

## Notes

- Editing a file of the tree through `\\wsl.localhost` from Windows drops
  its executable bit (`tools/apply-patches.sh` restores the one script that
  has it).
