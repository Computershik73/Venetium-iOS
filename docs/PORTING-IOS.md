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
| `os_unfair_lock_*` | 10 | `OSSpinLock` (the same 32 bits) |
| `aligned_alloc` | 13 | `posix_memalign` |
| `CCRandomGenerateBytes` | 8 | `arc4random_buf` |
| `pthread_set_qos_class_self_np` | 8 | nothing |
| `abort_report_np` | 11 | `fprintf` and `abort` |
| `openat`, `fstatat`, `unlinkat`, `mkdirat`, `readlinkat`, `fdopendir` | 8 | the directory's path (`F_GETPATH`) joined to the name |
| `CFRunLoopTimerSetTolerance` | 7 | nothing |
| `qos_class_self`, `pthread_override_qos_class_*_np` | 8 | none |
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
| the cameras' list (`AVCaptureDeviceDiscoverySession` and its device types; `-[AVCaptureDevice isSuspended]`) | 10; 14 | no camera before iOS 14 (the shell answers getUserMedia() with "not supported" anyway) |
| `AVAudioSession` (routes, ports, options) | 6, 7, 10 | iOS 5's "current hardware" properties |
| location (`requestWhenInUseAuthorization`) | 8 | starting the updates asks |
| `NSURL.dataRepresentation` (about: URLs) | 9 | `absoluteString` |
| base's message pump (kqueue `EVFILT_MACHPORT` on a port, not a port set) | 9 | woken by `EVFILT_USER`; each watched port in a set of its own |
| base's message pump (`KEVENT_FLAG_IMMEDIATE`, which iOS 6's kernel takes for a wait) | 7 | a zero timeout |
| the screen's bounds (`UIScreen.bounds`, portrait's before iOS 8, and after it for an app of an older SDK) | 8 | turned by the interface's orientation where they are not |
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
(`LC_VERSION_MIN_IPHONEOS`: version 5.0, sdk 5.0), which keeps such an
app's world as it was: iOS 7 keeps its window out from under the status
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

The same holds for a button inside a view with a tap recognizer: UIKit
lets the button have the tap from iOS 6 on, but only for an app linked
for iOS 6 or later. The tab switcher's cards (a tap selects the tab)
took the taps of their close buttons, which did nothing on any iOS; the
card's recognizer now refuses a touch on a control
(shell/vi_tab_grid.mm).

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
  `presentRenderbuffer:`, its depth and stencil discarded). Chromium picks it
  where `MTLCreateSystemDefaultDevice` gives nothing (`--use-angle=gles`):
  the display compositor (SkiaRenderer, Skia's Ganesh on GL) draws into that
  layer, without the IOSurfaces of the overlay presenter or CALayer overlays,
  which ANGLE's GL back end has none of; the pages' tiles are rasterized on
  the GPU (`--enable-gpu-rasterization`), video frames composited there.
  A frame redraws only what changed: the layer has retained backing, and
  ANGLE's EAGL window surface then has `eglPostSubBufferNV` (presenting the
  whole renderbuffer, the rest of it kept from the frames before), which
  viz's partial swap draws only the damage for.
  Textures, not IOSurfaces, for tiles, video frames and canvases (switches
  in shell/vi_main.cc), ES 2.0 contexts where Chromium asks for 3.0
  (`FallbackToSWIfGLES3NotSupported` off), and Skia's shaders through ANGLE's
  translator: a passthrough program counts a fragment shader's samplers as
  the vertex shader's too, which has no texture units on an SGX under iOS 6.
  Skia's callbacks for finished GPU work need fence syncs to be asked
  whether the work is done, and OpenGL ES 2.0 through ANGLE has none: a
  submit then finishes the work (glFinish) and calls them all, but a check
  that came before one (the raster decoder's, of a canvas's queries, with
  a flush of the compositor's still to be submitted) asked a fence and
  ended the process ("Testing sync without sync support", on vkvideo.ru
  with a video playing). The check does what the submit does (patch 0071).
  In the background (which an app that gives OpenGL ES work is stopped in:
  `gpus_ReturnNotPermittedKillClient`) the pages are hidden (shell/
  vi_application.mm) and the GPU thread parks, its work finished, until the
  app is in the foreground again (content/gpu/in_process_gpu_thread_ios.mm);
- H.264 in hardware: Chromium's VideoToolbox decoder, whose decompression
  sessions iOS 6 has (private before iOS 8), the format of an avcC atom
  before iOS 7; its frames, NV12 IOSurfaces, are textures without a copy
  (ANGLE's IOSurface pbuffers on EAGL: `texImageIOSurface:` into an R8 and an
  RG8 plane). Only unsandboxed, as installed from the .deb (below); the .ipa's
  sandbox denies the decoder, and FFmpeg decodes there;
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
  and in place of OpenGL ES's shader cache directory (its driver keeps
  shaders.maps locked) a file (shell/vi_main.cc);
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
    system has, about 150 MB that stay mapped, in three cases:
    - listing the families, which Skia's CoreText font manager did when it
      was made, so it now lists them only when asked;
    - looking for a family the system has not, as for a page's "Segoe UI";
      Skia now checks UIKit's list of families first, which costs nothing;
    - looking for a font for a character no font of the cascade list has, as
      for an emoji newer than the system; Skia now checks the list's own
      character sets first, which open no font.

    (third_party/skia's SkFontMgr_mac_ct.cpp.)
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
  - Every 2 s the address space's free room and the RAM the process takes
    are measured. The room is the gaps between the regions and what is
    left after the last one, up to the map's end, which no call tells:
    it is found once, as the lowest address above the last region where
    a page cannot be mapped (a fixed mapping past the end is an invalid
    address). Without it the A6 device above was told of critical memory
    pressure every 5 s, with room left above its shared region. When
    either runs low, memory pressure is sent, as iOS's memory warning
    would be (iOS 5 to 7 tell Chromium of none):
    - moderate under a 24 MB gap or from a third of the device's RAM: V8
      starts to collect;
    - critical under 12 MB or from 45%: V8 collects the pages' dropped
      ArrayBuffers (a few MB each of YouTube's video), Blink's and the GPU's
      caches let go, and the tabs behind close their pages.

    It is said again after 10 s (critical: 5 s) only of what got worse,
    the level, 8 MB more in RAM or 8 MB less of room; of what stays as it
    is, after 60 s (20 s): a heavy page steady above a threshold gains
    nothing from a collection every 10 s, which on one slow core is the
    page's own time.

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
  - The thread pool is a phone's (patch 0072): Chrome for Android's 6
    threads that stay, not a desktop's 16, each a 1 MB stack. V8 took the
    pool's size for the number of cores to split a garbage collection
    among (16 helpers on an A4's one core); it is told the cores.
  - Chromium's low-end mode (`--enable-low-end-device-mode`, which iOS never
    detects): V8 optimizes for size, Skia's caches are halved (48 MB of
    resources, 2 MB of glyph textures), the raster's staging buffers are a
    quarter, and trivial 3D transforms make no layers. Not its 16-bit tiles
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
  them for iOS 5 (frames and autoresizing, UIActionSheet), put in their place
  by `content_shell_ios_ui_dir`;
- Venetium's interface (shell/vi_browser.h) is Chrome for Android's on a
  phone, as venetium-w10m lays Chrome out, drawn natively in UIKit for iOS 5.
  Chrome's own interface is its browser layer (//chrome, Views), which
  neither builds for iOS nor fits a 32-bit address space beside the engine.
  - The toolbar has Back (iOS has no Back key), Home, the address bar, the
    tab count and the menu; an iPad adds Forward, Reload and a new tab
    button.
  - While one types, the address bar takes the whole toolbar, with
    suggestions under it from the bookmarks and the history.
  - The menu's first row is Forward, the bookmark star, Share and Reload.
    Then come, in Chrome for Android's order: New tab, History, Clear
    browsing data, Bookmarks, Recent tabs (the tabs closed lately, reopened
    as tabs), Find in page, Desktop site (remembered per site, as on Chrome
    for Android), Block ads, Settings and About Venetium. It scrolls where
    the screen is short (a phone on its side).
  - The toolbar can be at the bottom ("Address bar at the bottom", as
    venetium-w10m's): it rises over the keyboard while one types in it,
    with the suggestions above it, and the menu opens upwards.
  - "Hide the toolbar when scrolling" (venetium-w10m's) slides it away
    while a page scrolls down and back when it scrolls up, reaches its top
    or loads another page. The page's WebContents view is a UIScrollView
    that RenderWidgetHostViewIOS keeps at the page's root scroll offset and
    tells of the user's scrolls (its delegate's four calls); the browser is
    that delegate. The page then gets the toolbar's room: one resize, at
    the scroll's end.
  - The tab switcher is a grid of cards: each page's picture
    (`CopyFromSurface`), its title and a close button.
  - The new tab page is native: Venetium's name, a search box and the sites
    visited most.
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
    renderer's preferences). The error pages are written right to left in
    Arabic, Persian and Hebrew.
  - Each tab is a content_shell window. Only two keep their page open on a
    device of 512 MB (three on one of more): the others close theirs, oldest
    first, and open it again when chosen.
    On critical memory pressure every tab behind closes its page. One blank
    window stays hidden, so that closing the last tab never quits
    content_shell. The tabs, history and bookmarks are kept in Venetium's
    files (`tabs.plist`, `history.plist`, `bookmarks.plist`);
  - a page's popup opens as a tab (one opened without a tap is blocked, as
    Chrome blocks it); a link's long press has Open in new tab;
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
    orientation it was set to). Not tested on a device yet.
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
- a `<select>` opens a context menu, as upstream, from iOS 14 (with the
  private `_presentMenuAtLocation:`); before, its options are a table
  presented modally (`VIWebMenuTableController` in web_menu_runner_ios.mm),
  groups as sections;
- app/ packages it with theos (Info.plist, ldid's signature, .deb and .ipa).

The lite tarball lacks what an iOS checkout has: `//ios/web` (WebKit's iOS
layer, which autofill reached; it now takes only its feature list),
`third_party/test_fonts` (fetched from GCS, as DEPS does) and test data lists
(stand-ins, see setup-tree.sh).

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
- [x] the Venetium interface (the layout of Chrome for Android, as in
  venetium-w10m): on an iPad 2, the toolbar, menu, tab switcher, new tab
  page, address bar suggestions, history and find in page
- [x] its ad blocker (EasyList and EasyPrivacy through the subresource
  filter's parts, as venetium-w10m's)
- [x] error pages and certificates' warnings as Chrome's, with a site's
  certificate errors passed once or always. Tested with badssl.com: an
  exception for expired.badssl.com lets wrong.host.badssl.com and
  untrusted-root.badssl.com through.
- [ ] the address bar at the bottom, the toolbar hidden while scrolling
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
  and code that never returns); V8 in the region, on no device yet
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
- [ ] arm64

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
  unsandboxed it decodes; in an app's sandbox it is refused).
- The engine logs its warnings and errors to `venetium.log` in Venetium's
  files (`--enable-logging --log-file`, shell/vi_main.cc): a failed CHECK's
  message is its last line. With a file `debug` there, all of it (the pages'
  consoles too), and for the first 20 seconds the UI and IO threads say that
  they run tasks (an IO thread that runs none has every thread's stack
  logged) and the window is saved as `snapshot-4.png` and `-10.png`
  (shell/vi_platform_delegate.mm), which costs a playing video frames; a
  `flags` file with `--log-level=0` has the whole log without them.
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
- `--remote-debugging-port=9222` in the flags file, with `idevice.py forward
  9222 9222`, opens DevTools' protocol to a computer: the layer tree
  (LayerTree.enable, and a change for it to be sent), Runtime.evaluate,
  synthesized gestures (which wait for the page's main thread).
- `venetium://ui?do=NAME` runs a command of the interface. NAME is one of
  menu, tabs, newtab, home, back, forward, history, bookmarks, settings,
  find, bookmark, desktop, address, close, fullscreen (the window laid out
  as for a fullscreen page, and back) or dismiss. With SIGUSR1's
  snapshots, a computer sees the interface without touching the screen.
- When the device has stored too many crash reports, ReportCrash saves no
  more. The report is then only in the system log (`idevice.py syslog`
  during the crash).
- A crash report's frames: the binary is stripped; the same link without
  `-Wcrl,strip,-x,-S` (the link is deterministic: the same UUID) has the
  symbols, and a frame's address is the report's minus the slide (the
  image's load address minus `__TEXT`'s 0x4000).

## Notes

- Editing a file of the tree through `\\wsl.localhost` from Windows drops
  its executable bit (`tools/apply-patches.sh` restores the one script that
  has it).
