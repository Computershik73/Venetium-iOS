# Venetium-iOS

**Venetium for iOS 5 and later**: Chromium 150 (Blink and V8, not the
system's WebKit) for jailbroken iPhones, iPads and iPod touches, from the
iPhone 3GS and the iPad 1 on iOS 5 to iOS 10, and since 150.7871.222.26 the
64-bit ones on iOS 11 and later — a browser of today on devices
whose own Safari stopped at iOS 5, 6 or 7. It is
[Venetium](https://github.com/hamed7ir/venetium) (Chromium for old 32-bit ARM
Windows tablets) and [venetium-w10m](https://github.com/Computershik73/venetium-w10m)
(the same for Windows 10 Mobile phones) brought to iOS, with the interface of
Chrome for iOS as it was on iOS 6, drawn natively in UIKit.

> **Status: early, usable from 512 MB of memory on.** An iPhone 4 (iOS 7.1.2)
> runs Speedometer 3.0's ten iterations without a crash; an iPad 2 (iOS 6.1.3)
> and an iPad 4 (iOS 10.3.4) scroll today's news sites at some 50 pictures a
> second; an iPhone 6s (iOS 14.8), with the 64-bit version, at 60. On 256 MB
> devices (iPad 1, iPhone 3GS) light pages work, heavy ones run out of memory.
> How it does on yours is [worth telling](#reporting-a-problem). See
> [Tested devices](#tested-devices) and [Known problems](#known-problems).

## What it does

- **The interface of Chrome for iOS** as it was on iOS 6, drawn in UIKit: an
  iPad's tabs over the toolbar, a phone's as a stack of cards; an address bar
  that takes addresses and words to search for, with suggestions; a new tab
  page with the sites visited most, their icons and pictures; and the menu: new
  tab, bookmarks, recent tabs, history, downloads, share, find in page, desktop
  site, block ads, clear browsing data, settings, About.
- **Settings**: the address bar at the bottom, the toolbar hidden while a
  page scrolls down, a black theme, the search engine, the home page and new
  tab page, page zoom, desktop site by default, JavaScript, images, pop-ups,
  certificate exceptions, the JavaScript JIT and hardware graphics, engine
  switches, and the log.
- **Downloads**: a file is asked about before anything of it is fetched, then
  goes to the folder chosen in Settings → *Downloads* (`Downloads` at first;
  any folder of the device). Pause, go on, try again; a connection that breaks
  is taken up where it broke, also after a restart of the browser, and a
  download goes on while another app is in front. The list (menu →
  *Downloads*) opens pictures, documents, music and films, gives a file to
  another app, saves it to Photos, shows it in Filza or iFile. The menu of a
  link or a picture has *Download*, too.
- **Passwords**: a sign-in that worked is offered to be kept, in iOS's own
  keychain, and filled in the next time, only on the very site it was kept for.
  Settings → *Passwords* lists them (behind Touch ID from iOS 8 on, or the
  device's passcode from iOS 9 on; earlier ones have no such question, so whoever
  has the unlocked device can look), and takes them over from Chrome, Edge,
  Yandex Browser or Firefox as a CSV file. There is a key over the keyboard with what fits the page, and
  with a new strong password for a page that asks for one.
- **Updates**: Venetium looks at this repository's
  [releases](https://github.com/Computershik73/Venetium-iOS/releases) once a
  day, fetches a newer one over Wi-Fi and, at a tap, installs it and opens
  again. Only a package that is signed with this project's key is installed.
  Both can be turned off in Settings → *Updates*.
- **Chrome's extensions**, since .29 (menu → *Extensions*): from the **Chrome Web
  Store**, which the list opens, or with the developer mode on from a folder, a
  `.zip` or a `.crx`. The browser says in words what one may do before it is
  installed. Nothing comes into the toolbar: one that is pinned is a row of the
  menu. They are Chromium's own (Manifest V3), without history, bookmarks,
  downloads, native programs, themes and apps. Each costs memory and speed
  ([how much](docs/SPEED.md)); devices of 256 MB have none.
- **A second look**, flat as Chrome 40 for iOS was, light or black, from iOS 7 on:
  Settings → *Flat look (Material Design)*. Off at first.
- **30 interface languages**, the system's or one chosen; pages are asked
  for the same language (Accept-Language).
- **A built-in ad and tracker blocker** (Venetium's): EasyList and
  EasyPrivacy through Chromium's subresource filter, on every site unless
  turned off for one (menu → *Block ads*).
- **Chrome's security**: certificates verified with the **Chrome Root
  Store** (iOS 5 to 8 know none of today's roots), Chrome's warning pages
  for bad certificates, with a site's errors passed once or always; Chrome's
  error pages.
- **The GPU**: compositing and rasterization through ANGLE, on OpenGL ES 2.0
  and, in the 64-bit version on iOS 13 and later, on Metal.
- **Video**: H.264 on the hardware decoder (VideoToolbox, iOS 6 and later),
  FFmpeg with its ARM NEON code for the rest (H.264, AAC, MP3).
- **Calls**: the camera and the microphone for sites that ask for them (WebRTC,
  VP8 and Opus), each site with your consent, as for the location. New with .22,
  and not yet tried with a camera on a device.
- **JavaScript JIT**: V8's compilers on a jailbroken device. Venetium checks
  at the start how the kernel runs code a process writes: anywhere (code
  pages writable and executable at once, the jailbreaks of iOS 5 to 7),
  only in one MAP_JIT region (iOS 8 to 10: V8 then puts all its code in one
  region of 64 MB), only what was written first and made executable then (iOS
  14 with checkra1n: pages turn from the one to the other), or not at all (V8
  interprets). `jitless` in
  Venetium's folder (the settings' switch) turns the JIT off anywhere.
- **Tabs and history are kept** across starts; tabs behind the selected one
  give their page back to the system when memory runs low, and load it again
  when shown.

## Install

A jailbroken device. There are two versions:

- **iOS 5.0 to 10.x**, on any device: **Venetium** (32 bits), about 140 MB on the
  disk.
- **iOS 11 and later**: **Venetium (iOS 11+)** (64 bits), about 170 MB. For
  jailbreaks that install into `/Applications`, not for rootless ones. Tried on
  an iPhone 6s with iOS 14.8, and by its owner on an iPhone 6 with iOS 12.5.8.

**Cydia, Sileo or Zebra**: add the source

```
https://computershik73.github.io/repo/beta/
```

and install the one for your iOS.

**By hand**: take the `.deb` from [Releases](https://github.com/Computershik73/Venetium-iOS/releases)
and install it over SSH:

```bash
# iOS 5 to 10
dpkg -i ru.computershik.venetium_150.7871.222.29_iphoneos-arm.deb
su mobile -c uicache
# iOS 11 and later
dpkg -i ru.computershik.venetium_150.7871.222.29_ios11-arm64.deb
uicache --path /Applications/Venetium.app
```

**Later versions** come by themselves (150.7871.222.25 and later): see
*Updates* above. From an older one, once more by hand or by Cydia. (Where the
jailbreak keeps the system's partition from giving a program root's rights, as on
iOS 14 with checkra1n, the browser fetches the file and you open it in Filza.)

**Without a jailbreak**, with TrollStore (iOS 14.0 to 16.6.1, 16.7 RC and
17.0), there is a [test build](https://github.com/Computershik73/Venetium-iOS/releases/tag/v150.7871.222.29-trollstore-test)
of the 64-bit version, a `.tipa`. It runs on an iPhone XS with iOS 16.6, which
has a jailbreak beside it; on one without it nobody has tried it yet: [tell how it goes](https://github.com/Computershik73/Venetium-iOS/issues/8).

For iOS 5 to 10 it is a `.deb` and not an `.ipa` for two reasons: an app's
sandbox denies VideoToolbox's hardware decoder before iOS 8, and V8's JIT needs
the `dynamic-codesigning` entitlement, which only a jailbroken device honours.
(`make ipa` still builds an `.ipa`, with neither.)

### Versions

As venetium-w10m's: Chromium's numbers, then Venetium's build.
**150.7871.222.1** is the first build on Chromium 150.0.7871.222 (its
major, build and patch numbers; the minor is always 0). Venetium's own
builds on the same Chromium change only the last number; what each one
changes is told with its [release](https://github.com/Computershik73/Venetium-iOS/releases).
(.2 to .9 were test builds, and .21 to .23 and .28.)

## Tested devices

"Mine" are the devices each of these builds was tried on by its author; the
others are their owners' reports.

| Device | iOS | RAM | Last tried with | State |
|---|---|---|---|---|
| **iPhone 6s** (iPhone8,1), mine | 14.8, checkra1n | 2 GB | .29, 64 bits | JIT and WebAssembly; vc.ru, theverge.com, GitHub and Wikipedia one after another (some 430 MB of memory at the end; with .27 also habr.com and lenta.ru, 500 MB); uBlock Origin Lite from the store; the flat look; a long page scrolls at 59 pictures a second, 300 moving layers at 60; a film of 720 lines at 60 without a loss, YouTube in 720 lines with 3 of 250 frames lost; full screen, background and back; Speedometer 3.1: 6.1, in another run 5.7 (.26) |
| **iPad 4** (iPad3,5), mine | 10.3.4, Socket | 1 GB | .29 | lenta.ru, vc.ru and habr.com one after another; uBlock Origin Lite from the store; the flat look; a video drawn on canvases; 720 lines at 60 by the hardware with 19 of 601 pictures lost; pages at the full resolution; JIT, without WebAssembly; Habr drawn after 4 s and scrolled at 48 to 59 pictures a second (.26) |
| **iPad 2** (iPad2,2), mine | 6.1.3 | 512 MB | .20 | nine heavy sites one after another; half an hour of YouTube in 1080p with hardware H.264; YouTube, rutube.ru, habr.com, pikabu.ru, vc.ru, lenta.ru, drom.ru and Wikipedia scroll at some 55 pictures a second (.19) |
| **iPhone 4** (iPhone3,2), mine | 7.1.2 | 512 MB | .29 | lenta.ru, vc.ru, ozon.ru and habr.com one after another (habr.com drawn after 7.5 s, loaded after 17, with .28); uBlock Origin Lite from the store, with which pages are markedly slower; the flat look; Speedometer 3.0, ten iterations, without a crash; nine heavy sites one after another (.20); habr.com scrolls at some 50 pictures a second, also right after a restart of the phone (.19); hardware H.264 of 360 and 720 lines; downloads, passwords and an update of itself |
| **iPad 1** (iPad1,1), mine | 5.1.1 | 256 MB | an early one | starts; bing.com, Wikipedia, lenta.ru; heavy pages (rutube.ru) run out of memory |
| iPhone XS (iPhone11,2) | 16.6, TrollStore | 4 GB | .29, 64 bits | starts, and sites open; .27 closed at its start and with every site, as on any A12 and later |
| iPhone 6 | 12.5.8 | 1 GB | .28, 64 bits | runs; .26 and .27 closed at their start on iOS 12 |
| iPad 4 (iPad3,4) | 10.3.3, h3lix | 1 GB | .25 | claude.ai and the new tab page work, pages are sharp; up to .24 the browser closed on iOS 10 within a second |
| iPhone 5 | 8 | 1 GB | before .27 | its owner says: it runs with the JIT, but sites' own fonts had only some of their letters and some sites closed the browser: .27 is to mend it, not confirmed yet |
| iPhone 4S (iPhone4,1) | 8.4.1 | 512 MB | .5 | sites work, V8 without its JIT |
| iPhone 4S | 7.1.2 | 512 MB | .13 | YouTube: 5 s from the tap to the video, 20 s to fullscreen, a crash with 1080p at 60; what .14 and later change for these is not tried there |
| iPhone 4S | 6.1.3 | 512 MB | an early one | sites work; Speedometer 3.0 ran out of address space (see below) |
| iPad 2 | not told | 512 MB | not told | the `.deb`: videos play without a crash |
| iPad mini (iPad2,5) | 8.4.1 and 9.3.5 | 512 MB | .1 | two owners: it closed when the keyboard came (mended in .10) |

Not tried by anybody yet, as far as is known: iOS 11, 13, 15, 17 and later,
any 64-bit chip but the A8, A9 and A12.

## Known problems

- **256 MB devices** (iPad 1, iPhone 3GS, iPod touch 4): iOS leaves the
  browser about 100 MB. Venetium gives the GPU less there and tells the
  engine of memory pressure early, but pages heavy with scripts and video
  still get it closed by iOS. There it also quits when sent to the
  background (its tabs are saved and come back at the next start): with a
  page open, suspending took longer than the 10 s SpringBoard allows.
- **The 32-bit address space** (about 1 GB, a third of it the system's
  shared cache) runs out before a 512 MB device's memory does on long, heavy
  runs; an iPhone 4S on iOS 6 (whose mapped system files are larger than iOS
  7's) ran out during Speedometer 3.0, and an iPad 2 after five to eight heavy
  sites one after another, up to .19. With .20 nine of them leave 120 to 190 MB
  on an iPad 2, but only 14 on an iPhone 4. A page that takes the last of it is
  closed and loaded again, not the whole browser. Each fix so far is in
  [docs/PORTING-IOS.md](docs/PORTING-IOS.md).
- **iOS 8 to 10**: the kernel runs generated code only in one MAP_JIT region, so
  V8 puts all its code there, and WebAssembly is off. It works on an iPad 4 with
  iOS 10.3.4 (Socket), and by its owner's word on an iPhone 5 with iOS 8. Should Venetium end on yours,
  turn *JavaScript JIT* off in the settings (or put an empty file `jitless` into
  Venetium's folder) and send the log: its line "the kernel runs code the process
  writes only in one region" (or "does not run code") says which way was taken.
- **Sites' own fonts on iOS 8 and 9** are read by Chrome's engine and not by iOS
  since .27, for iOS 8 lost letters and closed the browser over them. Not
  confirmed on these two yet.
- **No service workers** on devices of 256 and 512 MB, for want of memory: no
  pages without a network, and a few web apps (Telegram's, say) play a video
  only once all of it is there. A line `--vi-service-workers` in a file `flags`
  in `/var/mobile/Library/Venetium` turns them on. (Extensions have theirs.)
- **Videos of 1080 lines at 60 frames a second** lose frames on an iPad 2:
  about every twentieth of YouTube's with .11, every fifth with .10. (Apple
  names 30 a second as that iPad's most for 1080 lines, and its screen has
  768.) 720 lines at 60 play without a fault with the video's own layer, which
  iOS 6 has since .11 and iOS 7 since .14 without being asked (Settings →
  *Engine switches*, `--vi-video-layer=off`, should a video not show;
  `--vi-video-layer` turns it on elsewhere).
- **Gradients, blurs and shadows** are drawn in a simpler way on A4 to A6
  devices since .17, so that a page does not stand still while the graphics
  driver compiles what draws them. It has been compared on an iPhone 4 only:
  should colours or blurs look wrong on yours, `--vi-simple-programs=0` in
  Settings → *Engine switches* is the way it was.
- **No glass** (`backdrop-filter`, bars that blur the page behind them) on A4 to
  A6 devices: blurring took an iPad 2 longer than a picture has. (On an A6 it is
  a guess from the iPad 4's number of pixels, not measured; the iPhone 5 and 5c
  have it again since .29.) Pages show what they have for
  browsers without it, as a rule a plain colour; YouTube's bar at the bottom has
  nothing and is transparent. `--vi-backdrop-filter=1` in Settings → *Engine
  switches* brings it back.
- **YouTube's fullscreen player** took 20 s to open on an iPhone 4S with .13:
  a page's scripts came first. Since .14 they do not; whether that is all of it
  is not confirmed yet. The log tells how long it took.

## Reporting a problem

Venetium keeps its files in `/var/mobile/Library/Venetium`:
`venetium.log` (this run) and `venetium.previous.log`, `-previous-2.log`,
`-previous-3.log` (the three before), `crash.log` (the last crash),
`tabs.plist`, `history.plist`. Settings → *Log* shows the log and copies it.
After a crash, open Venetium again and wait half a minute: the log then begins
with what crashed, and that log, with the device and its iOS, is what helps
most.

iOS keeps crash reports of its own in `/var/mobile/Library/Logs/CrashReporter`
(`Venetium_*.ips` or `Venetium-*.plist`, and `LowMemory-*.plist` when iOS
closed it for memory; on iOS 5 and 6 sometimes `/Library/Logs/CrashReporter`),
until that folder is full: then none is written.

`killall -USR1 Venetium` over SSH writes every thread's stack, the memory and
the address space into the log, and saves the screen as `snapshot-101.png`.

## How

- Chromium's own iOS port of Blink (`use_blink`), in **one process** (no
  BrowserEngineKit before iOS 17.4), as
  [Blinker Fluid](https://github.com/Nodesclock/Blinker-Fluid) runs it on
  iOS 12 and later.
- Built in **WSL 2** with Chromium's clang, theos' ld64 and SDKs, as
  [Troubadour](https://github.com/Computershik73/Troubadour) is.
- For iOS 5: compiled for iOS 9 with emulated thread-locals, linked for iOS
  5, with a layer of what iOS 5's libraries lack
  (`engine/venetium_ios/compat`), and Chromium's calls of what came later
  asked first (the patches).
- For a 32-bit address space and 256 to 512 MB of memory: Chromium's low-end
  mode, smaller GPU and media buffers, a watch on the address space and the
  memory every 2 s, PartitionAlloc's reservations packed instead of placed at
  random.
- For one or two slow cores (armv7): compiled with a profile of what runs
  (PGO) and across its files (ThinLTO, which no linker for this target has),
  what runs laid out together, BoringSSL's assembly made for iOS, locks, a
  message pump and thread-locals that iOS 5 to 9 have no quick ones of.

[docs/PORTING-IOS.md](docs/PORTING-IOS.md) tells how and why, piece by piece;
[docs/SPEED.md](docs/SPEED.md) what made it fast on such devices, and how that
was found.

## Layout

```
engine/venetium_ios/   the engine: //venetium_ios in the Chromium tree
  shell/               the browser: UIKit interface, settings, platform glue
  installer/           the program that installs an update, as root
  compat/              what iOS 5 lacks, defined in the engine
  probe/               vi_probe: base on the device
patches/ios/           what is applied to Chromium 150.0.7871.222, in order
args/                  the GN arguments, per architecture
app/                   theos: the bundle, its translations and icons, the .deb
tools/                 the build, step by step (build-all.sh runs them all);
                       idevice.py: a device over USB (install, logs, SSH);
                       sign-update.py: a package signed, for the updates
docs/                  PORTING-IOS.md: how and why; SPEED.md: what made it fast
```

## Build

WSL 2 with Ubuntu, [theos](https://theos.dev) in `~/theos` with its Linux
toolchain and `iPhoneOS16.5.sdk` and `iPhoneOS9.3.sdk`, about 60 GB free on
WSL's own disk, Python 3, git, curl, ninja, and the 32-bit C library: V8's
snapshot for 32-bit ARM is made by an x86 build of V8, run on the build
machine.

```bash
sudo apt-get install libc6-i386 lib32gcc-s1 lib32stdc++6
```

```bash
bash tools/build-all.sh
```

That fetches Chromium's lite source tarball into `~/vi/src`, Chromium's
clang, Rust, gn, node and Debian sysroots for the host tools
(`tools/setup-tree.sh`), makes `libclang_rt.ios.a`
(`tools/build-clang-builtins.sh`), applies the patch series
(`tools/apply-patches.sh`), makes BoringSSL's assembly
(`tools/gen-boringssl-asm.sh`), runs gn (`tools/gen.sh`) and ninja
(`tools/ninja.sh`). `VI_ARCH=arm64` builds the 64-bit engine.

The 32-bit one is built twice and linked once more. From the first build's
symbols comes the profile it is compiled with again (`tools/pgo-profile.sh`,
which fetches Google's profile for Chrome on 32-bit Android, 224 MB), and from
the second's the order its functions are linked in (`tools/order-file.sh`).
Both stay in `~/vi` for later builds. Each of the two takes some 55 hours of
processor time, 5 to 8 hours with ten jobs (`VI_JOBS=10`), and Blink's largest
files take their compilers over 1 GB each: 16 GB for WSL are just enough for ten.

The ad blocker's lists, the package, and the check of what the engine
imports:

```bash
bash tools/build-filters.sh
```

```bash
cd app && make package FINALPACKAGE=1
```

```bash
python3 tools/check-imports.py --sdk "$VI_SDK" ~/vi/src/out/armv7/Venetium
```

## Credits

[Venetium](https://github.com/hamed7ir/venetium) by hamed7ir, Chromium for
Windows 10 on 32-bit ARM, which this port follows; Chromium by The Chromium
Authors; [Blinker Fluid](https://github.com/Nodesclock/Blinker-Fluid) for
showing Blink on iOS outside BrowserEngineKit; EasyList and EasyPrivacy by
their authors.

Ported to iOS by Computershik:
[4PDA](https://4pda.to/forum/index.php?showuser=4458524) ·
[Telegram](https://t.me/cmplog) ·
[support the work](https://pay.cloudtips.ru/p/83821e32)

## License

- This repository's own code — `engine/venetium_ios`, `tools`, `app`,
  `args` and `docs` — is under the **GNU General Public License 3.0**, as
  Venetium is (see [LICENSE](LICENSE)).
- The patches in `patches/` change Chromium's files, and like them are under
  Chromium's BSD-style license.
- The `.deb` holds Chromium and its third parties under their own licenses
  (BSD, MIT, Apache 2.0, ICU's), FFmpeg under the LGPL 2.1 or later (built
  without its GPL parts), and EasyList and EasyPrivacy under the GPL 3.0 or
  later and CC BY-SA 3.0 (`filters/LICENSE.txt` in the app).
