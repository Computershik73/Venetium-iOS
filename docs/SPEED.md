# What made Venetium fast on old devices, and how it was found

For whoever goes on with this work: what was slow, why, how the cause was found,
what was done about it and what that gave. `PORTING-IOS.md` describes the same
changes as they are now, in more detail ("Speed and memory", "The graphics chip's
programs", "Letters", "The network", and "scrolling answers" in "The browser");
this file has the reasoning, the figures, the dead ends and the tools in one place.

**Keep it going.** Each new finding belongs here in the same form: symptom, cause,
how it was found, change (patch and file), figure before and after, on which device.
A figure without a device or a way to repeat it is not a finding. Say what is only
reasoned. What did not help belongs here as well.

The devices: an **iPhone 4** (A4: one Cortex-A8 at 800 MHz, PowerVR SGX 535, 512 MB,
iOS 7.1.2), an **iPad 2** (A5: two Cortex-A9 at 1 GHz, SGX 543MP2, 512 MB, iOS 6.1.3),
now and then an iPad 1 (A4, 256 MB, iOS 5.1.1). "Linux" is the 32-bit Linux build of
the same engine on a PC. Numbers like 0167 are patches in `patches/ios`.

## The 64-bit engine, where it begins

An **iPhone 6s** (A9, 2 GB, iOS 14.8), 2026-12-31, Speedometer 3.1, one run each, by
the user's own hand:

| | Score |
|---|---|
| Venetium for arm64, its first build: no link-time optimization, no profile, OpenGL ES | 5.75 ± 0.21 |
| Reynard (Gecko), its package for jailbroken devices | 5.07 ± 0.19 |

A VPN was on in Venetium's run and off in Reynard's (the test does not use the
network once it is loaded). What later builds gain is measured against the 5.75.

With link-time optimization and Google's profile (.26): 5.72 by the user's hand an
hour after midnight, with the battery at 76 %, then 6.09 over three rounds started
by command, with a sampler beside it. So no more than a few percent, if that; the
two builds were never run side by side under the same conditions, which a phone
with an old battery would need.

Where the time goes (250 looks a second for 20 s of it, `work/arm64/p64.c`): the
page's thread is busy for 60 % of the time and waits for the next frame in the
rest. Of what it does 89 % is the engine's own C++ and V8's builtins, flat: no
function has 2 %. Style and layout are 21 %, code that V8 compiled is some 6 %.
**The pages that turn are not what holds it back**: the kernel and the signals are
1.4 % together. (It was my guess, and mapping the code twice would have been the
cure. Measured first, it was not worth doing.)

## iOS 10 without a compiler

Symptom: the log of an iPad 4 (A6X, iOS 10.3.4) with .24: "V8 could not map, so it
interprets", though each way to run code had passed its check. The figures of
`fib(30)`, a sieve of 4 million, 2 million objects, 400 thousand strings: 560,
2062, 1943, 744 ms (an iPhone 6s with its JIT: 43, 45, 17, 178).

Cause: a process has one MAP_JIT region, and JavaScriptCore had it. Found by
listing the executable memory of the running browser from outside (task_for_pid,
vm_region_recurse_64): 16 MB with tag 64, "JavaScript JIT executable allocator".

Change: the region is taken first of all, in main() (patch 0194, vi_main.cc's
TakeJitRegion). In .25, on the same iPad: 95, 188, 44 and 506 ms, 6, 11, 44 and
1.5 times faster. habr.com/ru/articles is drawn 4.1 s after it was asked for and
loaded after 4.9.

Its pages have four times the pixels in .25 (see "Linked for iOS 5" in
PORTING-IOS.md). Scrolled at 1500 points a second (`--vi-scrolls`): Habr 48
pictures a second the first time, 38 % of them with parts still missing, then 53
and 54 with none and 4 %; Wikipedia's article 59 with none.

## The largest gains

| What | Before | After | Where |
|---|---|---|---|
| rutube.ru opened (.8 to .9) | over 60 s, 299 MB dirty | 26 s, 168 MB | iPad 2 |
| rutube.ru scrolled (.17 to .18) | 11 pictures a second, up to 1.6 s late | 54-56, 0.26 s | iPad 2 |
| habr.com scrolled (.16 to .19) | a 5 s scroll took 8.3 s, standing still for 2-4 s | 50-55 a second, 0.25 s late at the most | iPhone 4 |
| habr.com loaded (.16 to .17) | drawn after 15.1 s, loaded after 26.4 | 10.7, 16.7 | iPhone 4 |
| GL programs compiled in habr's first minute after the phone's start | 9 s, then 7.5 with today's advertisements | 5 s with simple programs, 0.3 when made ahead | iPhone 4 |
| Scripts next to 97 shimmering placeholders (rounds a second, cold / warm) | 1.4 / 8.4 | 12 / 116 (without placeholders 14 / 138) | iPhone 4 |
| Scrolling a page of 97 to 400 such placeholders | 17-24 a second | 48-57 | iPhone 4 |
| An advertisement with SVG noise in sight | 4 s a picture | the noise is one colour; no such freeze in the runs since | iPhone 4 |
| A video begins behind a busy page | 2.6-3.2 s | 1.0-1.2 | iPhone 4 |
| The next page while the old one's script runs | 5.5-5.9 s after its answer | 0.2-0.7 | iPhone 4 |
| 1080p60 | every 5th frame lost, stops | every 20th, no stops | iPad 2 |
| Heavy sites in a row before the app ends (.19 to .20) | 5 to 8 | not in four runs of 9; 120 to 190 MB of addresses are free then | iPad 2 |
| Addresses free after minutes of 1080p60 (.19 to .20) | 58 MB after 17, and the end | 217 MB after 9; 185 to 216 over 31 minutes of a dozen films in a row | iPad 2 |
| One letter's pictures | 4 x 393 us | 143 us, once | iPhone 4 |
| AES-128-GCM / X25519 | 3.5 MB/s / 793 a second | 31 / 1745 | iPad 2 |

### .17 and .19 side by side

Both builds on the same iPad 2 within an hour (2026-12-26), in pictures a second over
all scrolls of a site, and the longest time a page stood still. "After a restart": with
the graphics driver's cache emptied (iOS empties it as the device starts).

| | .17 | .19 | .17 after a restart | .19 after a restart |
|---|---|---|---|---|
| m.youtube.com | 39, 0.65 s | 56, 0.15 s | 35, 0.75 s | 55, 0.56 s |
| habr.com | 35, 0.74 s | 56, 0.10 s | 35, 0.74 s | 53, 0.26 s |
| pikabu.ru | 46, 0.36 s | 55, 0.22 s | 43, 0.36 s | 48, 0.73 s |
| vc.ru | 24, 0.38 s | 54, 0.19 s | 13, 1.15 s | 50, 0.36 s |
| rutube.ru | 16, 2.5 s | 51, 0.21 s | 24, 0.31 s | 42, 0.83 s |
| the five | 34 | 55 | 31 | 51 |

What did not change there: scripts beside 97 placeholders (376 and 379 rounds a second)
and a page of such placeholders scrolled (58 to 60 pictures a second with either): two
cores have the time for them.

## How the causes were found

What worked, in the order worth trying:

1. **Which of the three is short: processor, graphics chip, or neither?** One line a
   second of how idle the processor is, who has it, and how busy the chip is
   (IOKit's "Renderer Utilization %") decides where to look. At 0 % idle and a chip
   at 30 % the work around a picture counts, not the drawing. With idle time left,
   something waits: look for locks, timers, a full queue.
2. **Processor time by thread, second by second**, not a profile of the whole run. On
   pikabu.ru the compositor's thread had 200 ms of each second while nothing moved
   that one could see: that was the thread to follow, and led to the placeholders.
   A sampler that tells processor time per thread is worth more than one that counts
   samples: a thread that waits for the processor has samples too.
3. **A page of one's own with one thing changed.** `tall.html` has the same text four
   ways: boxes that shimmer (22 pictures a second), whose animation is paused (29),
   which are layers without an animation (29), plain (55). Two minutes, and it was
   clear that the layers cost, not the movement. Guessing had pointed at the movement.
4. **The stacks of all threads at the moment of a standstill** (`--vi-scrolls=stall`):
   a scroll that stands still for 0.4 s has every thread logged. One look showed
   `ShLink` and the driver's compiler on the drawing thread.
5. **Compare with what the platform would do.** iOS 7 has no blur on an A4, Safari
   stops animated images while a page scrolls, Android gives up on a slow touch
   listener: such devices had these limits for a reason.
6. **Then measure again, the same way, on the device**, with the caches in the same
   state (see [traps](#traps-in-measuring)).

## One core: who goes first

On a single core every thread that runs takes the time from another. Most of the
iPhone 4's gains are priorities and work left undone.

- **What shows frames goes before a page's scripts** (compat/libsystem.c,
  `--vi-thread-importance`). Before iOS 8 the kernel lowers a thread by 10 and more
  for what it ran lately, so a few steps between two threads say nothing: 12 do.
- **In a scroll the thread pool comes before scripts too** (`SetScrolling`, 0149-0152).
  Frames took everything, tiles were never drawn: nine of ten pictures had parts
  missing. And with one core a picture with missing parts is followed by a beat of
  the screen without one: 0 % missing.
- **What the user waits for goes to the front of the page's queue** (0131): one thread
  serves all tabs and sites here, so a new page, fullscreen and a video's steps stood
  behind whatever the old page had queued.
- **A page that is left lets go** (`WebLeftPage`): its script is ended 0.2 s after the
  next page has answered.
- **The thread that makes GL programs ahead is the last of the whole device**, and
  whoever sleeps over a lock lends it a place meanwhile (compat/libsystem.c): on one
  core a low thread that holds the allocator's lock would stop everybody for as long
  as anybody else has work. That had been seen before with iOS 8's background class.
- **A VPN's program gets no time on iOS 7**: launchd starts daemons at priority 4, an
  app has 31. Names were not found in 30 s. The page's threads are stopped for up to
  60 ms at a time while such a program has work (compat/giving_way.c).
- **Waking is dear.** `CFRunLoopWakeUp` for every task was a third of the compositor's
  time in a scroll; a port of the pump's own, and a semaphore for threads that only
  run tasks, took that away. `os_unfair_lock` with a real queue instead of
  `OSSpinLock`: 0.04 to 0.4 ms of waiting, not 0.15 to 1.3.

## Scrolling

- **Work for nothing around each picture**: the scroll view moved and the page moved
  back in it (a third of the main thread), a scrollbar looked for under the finger at
  each move, new buffers and layout as the toolbar hides.
- **Touches that wait for the page**: 25, 100 or 400 ms by what the page did with the
  touches before (0148, 0155), 50 ms for the question of what is under the finger
  (0159). Before, a scroll on rutube.ru began after 4.8 s.
- **Glass** (`backdrop-filter`): 26 ms a picture on an iPad 2. There is none on A4 and
  A5 (0158).
- **Frames do not wait for tiles** that are not drawn yet; 64 of Skia's surfaces are
  kept, not 16; textures go to the driver whole (0160): 224 ms behind 35 tiles, and
  5 to 20 ms for each new framebuffer.
- **Letters were nearly all of preparing a tile** (554 of 566 ms on habr.com). Each was
  outlined and filled by CoreGraphics four times, for quarters of a pixel. Now once,
  four times as wide, by a loop of our own (0156).
- **Layers cost, moving or not**: 0.17 ms each for every picture on an A4. A page of a
  hundred ornaments scrolled at 22 pictures a second. See the next part.
- **A map of all layers for nobody** (`BuildHitTestData`): 9 % of the compositor's
  thread in a scroll, for frames of other processes, which this browser has not (0168).

## Ornaments: animations without an end

The largest single find on the iPhone 4, and it holds for any slow device: what a page
shows *while it loads* takes the time it would load in.

- An animation without an end, or of more than a minute (pikabu.ru has spinners of
  1000 turns), is an ornament. The compositor's run 20 times a second on an A4, the
  page's own 5 times (base/ios/old_processor.h), and those out of sight once.
- **With no time left over they get a tenth of it** (base/ios/ornament_share.h, 0167):
  they rest 20 times what their last frame took of the compositor's thread. Whether
  time is left over is asked of the kernel (`HOST_CPU_LOAD_INFO`, idle ticks) three
  times a second. Animated images go in the same frame.
- **At most 12 at a time on one core** (0168): each makes a layer, and each layer above
  it another. The rest look as their page has them without the animation.
- `--vi-ornament-share=0`, `--vi-most-ornaments=0`, `--vi-ornament-pauses=39,180`.

## The graphics chip and its driver

- **The driver compiles a GL program at the first draw with it**, on the thread that
  draws everything: 15 ms to 2.6 s each on an SGX 535. That was behind nearly every
  freeze of more than half a second.
  1. Skia's programs and ANGLE's translations are kept on disk (content_shell names no
     directory for them).
  2. The driver's own cache is made to survive (0146): its locks are let go of in the
     background, its files flushed. 1.4 s before the first picture of each start.
  3. Fewer and shorter programs (0153, `GrSimplePrograms.h`): a gradient is a strip of
     256 colours, one blur of seven samples, no dithering. 9 s to 5.
  4. Made ahead on another thread (0165, shell/vi_programs_ahead.mm). **What the driver
     compiled in one EAGLContext it has for all of the process**, also one without a
     common sharegroup, as long as its cache's files are there; a draw of three corners
     at one place is enough to have it compile; and it does not hold up the thread that
     draws. With a common sharegroup it does (103 ms).
- What an SGX 535's driver compiles a program anew for: blending on or off, the colour
  mask, a texture of alpha, luminance or luminance and alpha. Not: the blend's kind,
  the target's format, filters, wrapping, sizes, how the corners' data is laid out.
- What is dear to that chip: `mediump` is six times `lowp`; a texture read at a place
  worked out in the program half as much again as one at a varying; SVG's noise
  (`feTurbulence`: 24 reads a pixel an octave) 4 s a picture. It is one colour on A4 to
  A6 (0166). A 512x512 picture 1 ms, a gradient by Skia's own program 33, a blur's
  pass 35 (180 to 500 before).
- Two or three full layers over each other, or rounded corners, are **not** what is
  dear: 55 pictures a second with either (chip at 55 to 75 %).

### Metal instead of OpenGL ES (64 bits, iOS 13 and later)

ANGLE can draw with Metal. It is the default of the 64-bit build from iOS 13 on
(`vi_main.cc`; `--use-angle=gles` in the `flags` file goes back). iOS 11 and 12 keep OpenGL
ES, untried with Metal. Measured on an iPhone 6s (A9, iOS 14.8) with pages of my own, by
`proc_pid_rusage`; "processor" is the whole app's:

| | OpenGL ES | Metal |
|---|---|---|
| 300 moving layers and a canvas, 10 s (two runs each) | 15.5, 17.1 s; 58 pictures a second | 10.6, 11.0 s; 60 |
| a long page scrolled twice (two runs each) | 4.5, 5.2 s | 4.8, 5.0 s |
| a film, 1280x720 at 60, 8 s (one run) | 3.4 s | 3.2 s |
| WebGL, 6 s (one run) | 3.1 s | 2.3 s |
| five heavy sites, one after another (one run, live sites) | 26.3 s, 561 MB | 22.5 s, 546 MB |

So it is worth it where there are many layers and draw calls; plain scrolling is the same.
Memory is no larger. Neither has WebGL 2 on this chip.

What it took (0197): Chromium hands its layers to another process by `BELayerHierarchy`,
which is iOS 17.4's; here they go straight into the page's view. The display compositor's
thread has no run loop, so its Core Animation changes must be sent by `[CATransaction
flush]` after every frame. Without it YouTube stayed white, though its picture was drawn;
other pages looked right, so a page of one's own proves nothing here.

iOS 14's Metal divides no matrix by a number, and ANGLE wrote such a division as it was. Skia
does it in the program that fills shapes of many points, so these were not drawn at all,
and every frame tried to compile it again: 91 errors in a walk over five sites, none with
0198. After any change to the graphics grep the log for "shader compilation error":
the pictures looked right to the eye.

## Loading a page

- **Script code kept on the disk** when the page has come to rest, with all the
  functions compiled by then (`V8LateCodeCache`): habr.com's second visit compiles for
  1.1 s, not 3.4 (PC).
- **Later optimizing** (1500 calls, not 400): 7.5 % fewer cycles in a simulated
  Cortex-A9, a third to a half less generated code.
- **Single calls that took seconds**: `error.stack` read all of a script again (2.6 s
  to 0.5 on the iPhone 4), the first `Intl` listed ICU's languages (0.66 to 0.34),
  Skia loaded eleven fonts to ask their weights (0.54 to 0), the clock read twice for
  each link (1 s of habr.com). A profile by inclusive time finds these at once.
- **Frames nobody needs while a page loads**: after a long frame the page's other tasks
  have twice its time (`kRestAfterLongFrames`); scripts of others with `async` wait up
  to 2 s; frames in vain (94 % of vk.com's at rest) wait four times as long.
- **Web fonts** unpacked and checked once and kept (0.1 to 0.4 s a visit); no AVIF asked
  for; JPEGs made small by their decoder; no service workers under 1 GB (0.3 to 0.4 s
  of an A4 at each start).
- **The network** (behind a VPN on the phone: 0.8 to 3.6 s to a server's first word):
  servers of a site connected to with the page, HTTP/2 and https remembered between
  runs, one connection first, the last address used while a name is asked for anew,
  TLS 1.3's early data. See "The network".

## Video

- The decoder's surface is the contents of a layer of its own (0133, 0154): nothing is
  drawn with OpenGL ES while only the video changes. At 1080p30 that drawing took 59 %
  of a core.
- Surfaces outside the processors' caches (`IOSurfaceCacheMode` 1024 on A4, A5): half of
  the decoder thread's time was the driver emptying caches of 3 MB nobody reads.
- VideoToolbox on a thread of its own (its call is synchronous on iOS 6); pictures no
  other needs are left out when it is behind (`media::LateVideo`).
- A page is told what the device's decoder keeps up with, so YouTube does not offer
  more. Upright videos go to the hardware too (0162).

## Memory, as far as it is speed

iOS ends an app of 100 to 200 MB on these devices, and address space (1 GB or less)
runs out before that. rutube.ru: 299 to 168 MB. The most of it: no
`--optimize-for-size` while memory is there (27 % of the time went into collecting), no
reference counts for `raw_ptr`, photographs scaled before they are uploaded (rutube.ru
95 to 11 MB), the smallest holes of Blink's heap filled first, an SVG icon's document
let go, layout's results on pages of their own. See "Memory".

### Addresses, not memory (.20)

Five to eight heavy sites in a row, or 17 minutes of films in 1080p60, ended the app on an
iPad 2 with 58 to 85 MB of addresses free and memory left.

- **How it was found.** The log writes the process's own map when memory is critical: MB by
  the kernel's tags, files, gaps. Of 958 MB in use 237 were the system's shared cache, 118
  the binary, 185 PartitionAlloc, 106 the graphics driver, 65 V8, 41 stacks, 38 system
  malloc's regions (3 of them used), 43 fonts, 18 the system's ICU, 16 JavaScriptCore's
  room for a compiler nobody uses. And nine gaps of 2 MB were there 35 s before a super
  page of 2 MB found none.
- **What was done.** The kernel looks for aligned gaps (`vm_map` with a mask, 0170). iOS's
  malloc and JavaScriptCore do without their rooms (`shell/vi_system_memory.cc`), stacks
  have 512 KB (0171), a large font one file (0172). For the worst case there is a reserve,
  the page is closed and loaded again instead of the app ending (0170, 0174, 0176), and
  empty super pages go back (0175).
- **What it gave**, MB free on the iPad 2 (largest piece), each run in one tab:

| | .19 | .20 |
|---|---|---|
| at the start | 470 to 490 | 536 (533) |
| after YouTube, habr.com, pikabu.ru, vc.ru, rutube.ru | some 85, no 2 MB for a super page; the end | 241 (201) |
| after nine sites (and two that only checked for robots) | not reached | 191 (147) |
| after nine sites, with fonts of 47 MB and a film on rutube.ru | not reached | 162 (18; 63 places for 2 MB) |
| films in 1080p60 | 58 after 17 min; the end | 217 (181) after 9 min; 201, 216, 185 after 11, 21 and 31 min of a dozen films |

- **On an iPhone 4 (iOS 7.1.2)** (2026-12-27, `work/prof/row4.sh`, 27 s a site): 471 free at the
  start (440 with .19), then 319 (m.youtube.com), 286 (habr.com), 132 (pikabu.ru), 116 (vc.ru),
  76 (rutube.ru), 44 (lenta.ru), 45 (m.sports.ru), 17 (ria.ru), 14 (drom.ru), and no end. By then
  the reserve had come into use three times and iOS had warned of memory eight. V8 held 148 MB of
  addresses there (55, 73 and 76 on the iPad 2 after nine sites), PartitionAlloc 172 (161 to 176),
  iOS's own libraries 280 (235), other files 288 (204 to 263). V8's is what differs most. Likely,
  not shown: a page is left there while it still loads, and the one before is not collected yet.
  **Open:** why so much stays with V8 even after a collection under critical pressure.
- Pages scroll as in .19 (49 to 57 pictures a second on seven sites, 63 scrolls), and the same
  film in 1080p60 loses as many pictures: 14 to 18 of the first 600, then 1.2 %.
- **Tests of the worst case** (`work/bench/pages/eat.html`, `work/prof/eat2.sh`): a page that
  takes all addresses within a second, by blocks of 2.5 MB or 900 KB. It is closed 0.6 s
  later, 500 MB are free again, and it loads.
- PartitionAlloc's super pages are not worth giving back all the time: in the Linux build
  five sites in a row left 96 of them, 9 with nothing in them (`linux32/superpages.py`).

## The compiler

ThinLTO without a linker that knows it (`thin_link.py`), PGO from Android's profile with
the names translated and counters of our own beside it, functions in the order they
run in (13.4 to 5.4 MB of pages), a fixed address, BoringSSL's and FFmpeg's assembly.
See "The compiler". What of it was measured apart from the rest: 10 to 12 % fewer
instructions for a garbage collection, 5 % for JSON, 1.4 % for a page's first scripts.
Such things give a little everywhere; the finds above give two to ten times in one
place, and those are what a user sees.

## What did not help

- **The compiler's helper threads before the page** on one core. A loop ran ten times as
  fast, and it was my loop's fault (below). Ten honest loads: 14.0 and 142.8 as it is,
  13.5 and 144.0 with it.
- One ornament instead of twelve on pikabu.ru: 27 pictures a second either way.
- New storage for the GL layer after the background, or six whole frames: iOS 6 keeps
  nothing between frames from then on; every frame has to be whole (0161).
- A sharegroup for the context that compiles ahead: it holds up the one that draws.
- With the driver's cache blocked, compiling ahead on another thread gives nothing.
- Three guesses at why pikabu.ru and vc.ru stop at some 30 pictures a second. Small round
  boxes that make Skia draw all tiles with the program for clipped edges: it keeps the
  two kinds apart (`TextureOp::onCombineIfPossible`), and a page made so scrolls at 53
  to 56 like one without. A layer that keeps the last picture (`--vi-fresh-layer`): 28
  either way. A processor that is busy with memory beside the chip: 11 ms a frame either
  way.
- Moving classes between the spaces of Blink's heap: 0 to 6 %.
- `sched_yield()` or a thread of the background class, to let a VPN's program run.
- A higher priority for the page's thread beside a film in 1080p60 on an iPad 2, for
  YouTube's player to answer sooner. All of both cores is in use then (the app 950 ms of
  each second, backboardd 230, a VPN's two programs 240, the kernel some 450), and a task
  of the page's thread may have 158 of its 1306 ms. With 12 more its share grows by 15 to
  50 %, and 33 of the first 600 pictures are lost where it was 7 to 18; and the same film
  has such tasks in one run and none in the next.

## Traps in measuring

- **A loop whose result nobody uses** is thrown out by the optimizing compiler, or not,
  by chance: 2300 or 27000 rounds a second for the same page. Use loads that keep
  their result (work's `jsbench.js`), and look at the rate second by second.
- **Is it the page that moves?** A window over it (an offer to sign in, a notice about
  cookies) may take the finger, or lie there half transparent and be drawn with every
  picture. `--vi-scrolls` says what box was scrolled and from where; the places have to
  follow each other as asked for. Without that line a run says nothing: rutube.ru gave
  such void runs, and the owner of the iPhone 4 asked the same of pikabu.ru's (there it
  was the page in all runs that had the line).
- **A chip that waits looks busy.** glFinish() around a frame took 5 or 15 ms for the same
  picture: the 10 are the wait for the screen to give a buffer back.
- **An error page scrolls too.** A page that has loaded half a second after it was asked
  for, was never "first drawn" and then scrolls at 42 pictures a second without any
  wait is Chromium's own page for "no connection".
- **A VPN on the device may have stopped carrying anything**, with its programs alive.
  Those for iOS 5 and 6 turn connections round with the packet filter: `pfctl -s rules |
  grep -c .` says 0 then. On the iPad 2 a second VPN client was installed, whose daemon
  is started by launchd whenever it has ended, and as it starts it sets the filter anew:
  the rules of the one in use are gone, and the next page has no connection. (Such a
  daemon is likely what iOS ends first when a page needs the memory.)
- **A page that answers for a site's weight changes by the hour**: pikabu.ru took 47 MB
  more addresses at one time than an hour before, for fonts that some script asked for.
  Compare builds within minutes, or say "between ... and ...".
- **The first run after changing the version** has cold shader caches: compare second
  runs, or make both cold on purpose (delete the driver's cache).
- **A sampler slows a scroll down.** For speed, runs without one.
- A scroll by the app's own command costs some 150 ms of each second in made-up
  touches; a finger's do not. Compare such runs with each other only.
- Loading times over a VPN differ by a factor of two from run to run: compare
  processor time, or a page of one's own.
- iOS 6 counts a thread's time by hundredths of a second.
- `base::StringToInt` sets its result to 0 for an empty string: a default put there
  before is gone (0168 did nothing at first).
- A header that all of Blink includes (`filter_effect.h`, `fe_turbulence.h`,
  `document_timeline.h`) means 40 to 1200 files anew: declare a function where it is
  used instead. And five of Blink's largest files at once stand still at a memory
  limit of 10 GB, for ten minutes; with 13 GB it is one and a half.

## Switches to compare with

One a line in the file `flags` of Venetium's directory, or Settings, *Engine switches*:
`--vi-programs-ahead=0`, `--vi-simple-programs=0`, `--vi-noise=1`,
`--vi-ornament-share=0`, `--vi-most-ornaments=0`, `--vi-ornament-pauses=MS,MS`,
`--vi-backdrop-filter=1`, `--vi-busy-touch=MS`, `--vi-give-way=0`,
`--vi-thread-importance=A,B,C,D`, `--vi-video-layer=off`, `--vi-video-cache=0`,
`--vi-late-video=0`, `--enable-quic`, `--vi-service-workers`. Marker files:
`nodrivercache`, `drivercache`, `nolowend`, `nogpu`, `jitless`.

The log: `--vi-scrolls` (each scroll: how long, how many pictures, parts missing, the
longest wait), `=stall` (every thread's stack at a standstill), `=quads` (what a frame
is drawn of, and how many times over it covers the screen).

## Tools

In git: `tools/gl-programs.py` (the lists of GL programs), `tools/pgo-*`,
`tools/order-file.sh`, `tools/machorun` (iOS machine code under qemu, with a model of an
A9's caches), `args/linux32.gn` (the engine on a PC).

On the PC this was done on, in `work/` (not in git, as its logs hold browsed addresses):

- `work/prof/prof4.sh LABEL SECONDS HZ STEP... -- STEP...`: a run on the iPhone 4 with the
  sampler (`HZ` 0: only who has the processor, and the chip); `prof2.sh` on the iPad 2.
  Read with `threads.py`, `busy.py` (second by second), `incl.py` (inclusive time of a
  thread between two moments), `tops.py`, `tree.py`.
- `soak4.sh`, `sites4.sh`, `sites2.sh`: pages scrolled, and how that went.
  `tall4.sh`, `fill4.sh`, `orn4.sh`, `js4.sh`: pages of our own with one thing changed.
  `ahead4.sh`: as after the phone's next start.
- `work/prof/vi_first.m`, `vi_warm.m`: what a driver compiles anew for, and whether another
  thread may do it. A few seconds each on the device, no app needed.
- `work/linux32/layers.sh`, `anims.sh`, `effects.sh`: a real page's layers and why each is
  one, its animations, its filters, in the Linux build.
- `work/scripts/py/aheaddiag.py`, `skdiag.py`, `chipdiag.py on|off`: builds that tell what each
  GL program costs, and what the chip takes for tiles and for frames. Never for a release.

## What an extension costs (2027-01-01, iPhone 6s, one run of each)

| footprint, MB | none installed | uBlock Origin Lite |
|---|---|---|
| at the start | 32 | 42 |
| a page of plain text | 54 | 80 |
| theverge.com | 227 | 348 |
| then lenta.ru | 246 | 351 |

Processor for all of it: 8.3 s and 10.6 s. The blocker runs scripts of its own in every
frame, beside the browser's own blocker, which was on both times and works in the
network's code. So: with 512 MB the browser's own is the one to use. A single run, and the
sites' advertisements differ: take the figures as an order of size.

## Open

- pikabu.ru scrolls at 28 pictures a second on the iPhone 4 (21 before 0168). It is the
  processor that is short, though the chip shows 63 to 93 %: a picture takes 33 ms of it
  there and 14 on a page of two plain layers, which runs at 56. By thread, in ms
  (pikabu, the plain page): compositor 9.3 and 3.8, viz 5.1 and 2.8, graphics 5.6 and
  2.8, main 8.4 and 3.8 (that one goes by the touches, not by the pictures). The page
  has 74 layers, 39 of them only because they lie over something animated.
- The driver's cache is on by itself on iOS 6 and 7 only. Whether iOS 8 to 10 leave the
  app alive in the background with it (`drivercache`) needs a tester: without it these
  compile every program at every start.
- iOS 5, 7 and later have not run .20's changes to iOS's own malloc zones. The app heals
  itself if they do not suit one (PORTING-IOS.md, "Memory"); its log then has "iOS's
  libraries are left alone".
- STHeiti-Light.ttc, 27 MB of addresses, is opened on pikabu.ru and others by a script that
  asks for fonts by name. A page that is not in Chinese could be told there is none.
- YouTube's player stood still (its time, its buttons) for seconds while its film went on,
  once, in .19, in a minute in which addresses were short and all caches were emptied
  again and again. .20 has the room. Such tasks are 1 to 2 s now where there are any, most
  of it waiting for a processor (0173 says how much).
- On pikabu.ru a sound device ran all the time with no video in sight: 3 % of an A4
  here and 4 % in iOS's mediaserverd.
- The threads of the one process tell each other everything by messages: writing them
  (`_MojoWriteMessage`) is 15 % of the compositor's thread in a scroll.
