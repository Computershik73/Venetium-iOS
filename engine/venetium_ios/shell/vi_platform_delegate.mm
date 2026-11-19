// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// content_shell's platform delegate for iOS 5 and later, in place of
// shell_platform_delegate_ios.mm, which lays its window out with UIStackView
// (iOS 9) and constraint anchors (iOS 9), asks through UIAlertController
// (iOS 8) and shows the window through a UIScene (iOS 13). Here: frames and
// autoresizing masks, which every iOS has, and the window made key at once.
//
// Its windows are the tabs of Venetium's interface (vi_browser.h), which
// this hands them to. And the process's checks: its threads' stacks and its
// address space in the log, and memory pressure when the address space runs
// short.

#include "content/shell/browser/shell_platform_delegate.h"

#import <CoreText/CoreText.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <dispatch/dispatch.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>

#include <algorithm>
#include <atomic>
#include <map>
#include <set>
#include <sstream>
#include <string>

#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/memory_pressure_listener.h"
#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "content/browser/screen_orientation/screen_orientation_provider.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/screen_orientation_delegate.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/browser/shell.h"
#include "content/shell/browser/shell_content_browser_client.h"
#include "content/shell/browser/shell_file_select_helper.h"
#include "services/device/public/mojom/screen_orientation_lock_types.mojom.h"
#include "ui/display/screen.h"
#include "ui/gfx/native_ui_types.h"
#include "url/gurl.h"
#include "venetium_ios/shell/vi_ad_block.h"
#import "venetium_ios/shell/vi_browser.h"

// (libproc's: a mapped file's path, compat/libsystem.c's where iOS 5 has it
// not.)
extern "C" int proc_regionfilename(int pid, uint64_t address, void* buffer,
                                   uint32_t buffer_size);

namespace {

// For the first seconds, the browser's UI and IO threads say in the log that
// they run their tasks: which of them does not, when the engine stalls on a
// device. With Venetium's debug file (vi_main.cc), as the snapshots at start.
std::atomic_int g_io_beats = 0;

// A word of this process's memory, or 0 where none can be read.
uintptr_t ReadWord(uintptr_t address) {
  uintptr_t value = 0;
  vm_size_t size = sizeof(value);
  if (vm_read_overwrite(mach_task_self(), address, sizeof(value),
                        reinterpret_cast<vm_address_t>(&value),
                        &size) != KERN_SUCCESS) {
    return 0;
  }
  return value;
}

// Where the process's address space ends: the kernel's limit for its map,
// which the regions do not tell. It is the end of the shared region
// (0x40000000) on an iPhone 4 with iOS 7; iOS 8's and 9's shared regions are
// larger (from 0x20000000 and 0x1A000000, not 0x2C000000), and a device of
// theirs with more memory has room above them, which the kernel gives when
// the room below is taken. Found once: the lowest address above the last
// region where no page can be mapped (a fixed mapping past the map's end is
// an invalid address; the pages tried are 64 KB apart, any page size's
// multiple).
uint64_t AddressSpaceEnd(uint64_t end_of_last) {
  static std::atomic<uint64_t> limit{0};
  if (uint64_t known = limit.load(std::memory_order_relaxed)) {
    return std::max(known, end_of_last);
  }
  constexpr uint64_t kStep = 64 * 1024;
  uint64_t inside = (end_of_last + kStep - 1) & ~(kStep - 1);
  uint64_t outside = uint64_t{1} << 32;
  while (outside > inside) {
    uint64_t middle = (inside + (outside - inside) / 2) & ~(kStep - 1);
    vm_address_t at = static_cast<vm_address_t>(middle);
    kern_return_t result =
        vm_allocate(mach_task_self(), &at, vm_page_size, VM_FLAGS_FIXED);
    if (result == KERN_SUCCESS) {
      vm_deallocate(mach_task_self(), at, vm_page_size);
    }
    // (KERN_NO_SPACE: taken meanwhile, so inside as well.)
    if (result == KERN_SUCCESS || result == KERN_NO_SPACE) {
      inside = middle + kStep;
    } else {
      outside = middle;
    }
  }
  uint64_t end = std::max(outside, end_of_last);
  limit.store(end, std::memory_order_relaxed);
  return end;
}

// Every thread's name and stack (its pc, lr and the frame pointer chain), in
// the log: what a crash report would say, without one. Each thread is stopped
// only while its registers and frames are read: nothing that could take a
// lock (the log's, malloc's) happens before it runs again.
// The address space by the regions' tags and the files mapped: what a
// mapping that fails finds no room among.
void LogAddressSpace() {
  // The address space by the regions' tags (VM_MEMORY_*: malloc's, stacks,
  // IOKit's, the allocators' own), and its largest gap: what a mapping of
  // that size or less finds room in.
  std::map<unsigned, uint64_t> by_tag;
  // In RAM, and of that dirty (what iOS, with no swap, cannot take back but
  // by ending the process), in pages.
  std::map<unsigned, uint64_t> resident_by_tag;
  std::map<unsigned, uint64_t> dirty_by_tag;
  std::map<std::string, uint64_t> by_file;
  vm_address_t address = 0;
  vm_address_t end_of_last = 0;
  uint64_t largest_gap = 0;
  uint64_t file_backed = 0;
  // The address space's first GB by 2 MB: what holds each (its last region's
  // kind), "." where nothing does; and the gaps of 2 MB and more.
  constexpr vm_address_t kStep = 2 * 1024 * 1024;
  std::string map(512, '.');
  std::ostringstream gaps;
  // malloc's regions of 1 MB and more (the system's zones': 8 MB a region of
  // small blocks, 1 MB of tiny ones), with what of each is in RAM.
  std::ostringstream malloc_regions;
  for (;;) {
    vm_size_t size = 0;
    natural_t depth = 0;
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (vm_region_recurse_64(mach_task_self(), &address, &size, &depth,
                             reinterpret_cast<vm_region_recurse_info_t>(&info),
                             &count) != KERN_SUCCESS) {
      break;
    }
    if (address > end_of_last && address - end_of_last > largest_gap) {
      largest_gap = address - end_of_last;
    }
    if (address > end_of_last && address - end_of_last >= kStep) {
      gaps << " " << (address - end_of_last) / (1024 * 1024) << "@0x"
           << std::hex << end_of_last << std::dec;
    }
    // P PartitionAlloc's, V V8's, G IOKit's (the GPU's), S stacks, M
    // malloc's, F a file's, A other anonymous memory, O the rest.
    char kind = info.user_tag == 253   ? 'P'
                : info.user_tag == 255 ? 'V'
                : info.user_tag == 21  ? 'G'
                : info.user_tag == 30  ? 'S'
                : (info.user_tag >= 1 && info.user_tag <= 11) ? 'M'
                : info.external_pager  ? 'F'
                : info.user_tag == 0   ? 'A'
                                       : 'O';
    for (vm_address_t step = address / kStep;
         step < map.size() && step * kStep < address + size; ++step) {
      map[step] = kind;
    }
    by_tag[info.user_tag] += size;
    if (info.user_tag >= 1 && info.user_tag <= 11 && size >= 1024 * 1024) {
      malloc_regions << " " << info.user_tag << ":" << size / (1024 * 1024)
                     << "@0x" << std::hex << address << std::dec << "("
                     << info.pages_resident * vm_page_size / 1024 << " KB)";
    }
    if (!info.is_submap) {
      // (A file's pages under its own tag, F.)
      unsigned key = info.external_pager ? 1000 : info.user_tag;
      resident_by_tag[key] += info.pages_resident;
      dirty_by_tag[key] += info.pages_dirtied;
    }
    if (info.external_pager) {
      file_backed += size;
      char name[1024] = {};
      if (proc_regionfilename(getpid(), address, name, sizeof(name)) > 0) {
        by_file[name] += size;
      }
    }
    end_of_last = address + size;
    address += size;
  }
  // (The room after the last region, up to the address space's end.)
  uint64_t end = AddressSpaceEnd(end_of_last);
  if (end - end_of_last > largest_gap) {
    largest_gap = end - end_of_last;
  }
  if (end - end_of_last >= kStep) {
    gaps << " " << (end - end_of_last) / (1024 * 1024) << "@0x" << std::hex
         << end_of_last << std::dec << " (to the end)";
  }
  std::ostringstream tags;
  for (const auto& [tag, size] : by_tag) {
    if (size >= 4 * 1024 * 1024) {
      tags << " " << tag << ":" << size / (1024 * 1024);
    }
  }
  LOG(ERROR) << "vi: address space to 0x" << std::hex << end << std::dec
             << ", MB by tag:" << tags.str() << "; file-backed "
             << file_backed / (1024 * 1024) << "; largest gap "
             << largest_gap / (1024 * 1024) << " MB";
  std::ostringstream resident;
  for (const auto& [tag, pages] : resident_by_tag) {
    if (pages * vm_page_size >= 1024 * 1024) {
      resident << " " << (tag == 1000 ? std::string("F") : std::to_string(tag))
               << ":" << pages * vm_page_size / (1024 * 1024) << "("
               << dirty_by_tag[tag] * vm_page_size / (1024 * 1024) << ")";
    }
  }
  LOG(ERROR) << "vi: in RAM, MB by tag (dirty; F files):" << resident.str();
  LOG(ERROR) << "vi: address space by 2 MB: " << map;
  LOG(ERROR) << "vi: gaps of 2 MB and more, MB at:" << gaps.str();
  std::ostringstream files;
  for (const auto& [file, size] : by_file) {
    if (size >= 2 * 1024 * 1024) {
      files << " " << file << ":" << size / (1024 * 1024);
    }
  }
  LOG(ERROR) << "vi: mapped files of 2 MB and more, MB:" << files.str();
  LOG(ERROR) << "vi: malloc's regions, tag:MB@address (in RAM):"
             << malloc_regions.str();
  // malloc's zones: the system's own, behind PartitionAlloc's, and those its
  // frameworks made for themselves, with what each holds.
  vm_address_t* zones = nullptr;
  unsigned zone_count = 0;
  if (malloc_get_all_zones(mach_task_self(), nullptr, &zones, &zone_count) ==
      KERN_SUCCESS) {
    std::ostringstream zone_list;
    for (unsigned i = 0; i < zone_count; ++i) {
      malloc_zone_t* zone = reinterpret_cast<malloc_zone_t*>(zones[i]);
      const char* name = malloc_get_zone_name(zone);
      malloc_statistics_t stats = {};
      malloc_zone_statistics(zone, &stats);
      zone_list << " [" << (name ? name : "?") << " " << stats.blocks_in_use
                << " blocks, " << stats.size_in_use / 1024 << " KB in use, "
                << stats.size_allocated / 1024 << " KB allocated]";
    }
    LOG(ERROR) << "vi: malloc's zones:" << zone_list.str();
  }
}

void LogThreads(const char* why) {
  LOG(ERROR) << "vi: threads, " << why << "; slide 0x" << std::hex
             << _dyld_get_image_vmaddr_slide(0);
  // The process's memory: what is in RAM, and its address space (a 32-bit
  // process's runs out before a device's RAM does).
  task_basic_info_data_t basic = {};
  mach_msg_type_number_t basic_count = TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_BASIC_INFO,
                reinterpret_cast<task_info_t>(&basic),
                &basic_count) == KERN_SUCCESS) {
    LOG(ERROR) << "vi: memory resident " << std::dec
               << basic.resident_size / (1024 * 1024) << " MB, virtual "
               << basic.virtual_size / (1024 * 1024) << " MB";
  }
  LogAddressSpace();
  thread_act_array_t threads = nullptr;
  mach_msg_type_number_t thread_count = 0;
  if (task_threads(mach_task_self(), &threads, &thread_count) !=
      KERN_SUCCESS) {
    return;
  }
  mach_port_t self = mach_thread_self();
  for (mach_msg_type_number_t i = 0; i < thread_count; ++i) {
    constexpr int kMaxFrames = 40;
    uintptr_t frames[kMaxFrames];
    int frame_count = 0;
#if defined(__arm__)
    if (threads[i] != self && thread_suspend(threads[i]) == KERN_SUCCESS) {
      arm_thread_state_t state;
      mach_msg_type_number_t state_count = ARM_THREAD_STATE_COUNT;
      if (thread_get_state(threads[i], ARM_THREAD_STATE,
                           reinterpret_cast<thread_state_t>(&state),
                           &state_count) == KERN_SUCCESS) {
        frames[frame_count++] = state.__pc;
        frames[frame_count++] = state.__lr;
        // r7: Apple's ARM frame pointer, {previous r7, return address}.
        uintptr_t fp = state.__r[7];
        while (frame_count < kMaxFrames && fp && !(fp & 3)) {
          uintptr_t next = ReadWord(fp);
          uintptr_t ret = ReadWord(fp + 4);
          if (!ret) {
            break;
          }
          frames[frame_count++] = ret;
          if (next <= fp) {
            break;
          }
          fp = next;
        }
      }
      thread_resume(threads[i]);
    }
#endif
    char name[64] = "";
    if (pthread_t thread = pthread_from_mach_thread_np(threads[i])) {
      pthread_getname_np(thread, name, sizeof(name));
    }
    // How busy: the scheduler's recent CPU use (of TH_USAGE_SCALE) and the
    // CPU time so far.
    thread_basic_info_data_t basic;
    mach_msg_type_number_t basic_count = THREAD_BASIC_INFO_COUNT;
    int cpu = -1;
    double cpu_seconds = 0;
    if (thread_info(threads[i], THREAD_BASIC_INFO,
                    reinterpret_cast<thread_info_t>(&basic),
                    &basic_count) == KERN_SUCCESS) {
      cpu = basic.cpu_usage * 100 / TH_USAGE_SCALE;
      cpu_seconds = basic.user_time.seconds +
                    basic.user_time.microseconds / 1e6 +
                    basic.system_time.seconds +
                    basic.system_time.microseconds / 1e6;
    }
    std::string stack;
    for (int f = 0; f < frame_count; ++f) {
      Dl_info info;
      uintptr_t pc = frames[f] & ~uintptr_t{1};  // (Thumb's bit.)
      char frame[160];
      if (dladdr(reinterpret_cast<void*>(pc), &info) && info.dli_fname &&
          info.dli_fbase != _dyld_get_image_header(0)) {
        const char* lib = strrchr(info.dli_fname, '/');
        snprintf(frame, sizeof(frame), " %s!%s+%lu", lib ? lib + 1 : "?",
                 info.dli_sname ? info.dli_sname : "?",
                 static_cast<unsigned long>(
                     pc - reinterpret_cast<uintptr_t>(info.dli_saddr)));
      } else {
        snprintf(frame, sizeof(frame), " 0x%lx",
                 static_cast<unsigned long>(frames[f]));
      }
      stack += frame;
    }
    LOG(ERROR) << "vi: thread " << i << " '" << name << "' cpu " << cpu
               << "% " << cpu_seconds << " s:" << stack;
    mach_port_deallocate(mach_task_self(), threads[i]);
  }
  mach_port_deallocate(mach_task_self(), self);
  vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads),
                thread_count * sizeof(thread_act_t));
}

// The screen, in Venetium's documents (snapshot-N.png): what a test from a
// computer sees of the page. The page is an OpenGL ES layer, which
// renderInContext: does not draw: the screen's own image (UIKit's, iOS 7's
// or iOS 3 to 6's) where there is one.
UIImage* ScreenImage() {
  using CreateScreenUIImage = UIImage* (*)();
  if (auto create = reinterpret_cast<CreateScreenUIImage>(
          dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage"))) {
    return create();
  }
  using GetScreenImage = CGImageRef (*)();
  if (auto get = reinterpret_cast<GetScreenImage>(
          dlsym(RTLD_DEFAULT, "UIGetScreenImage"))) {
    if (CGImageRef screen = get()) {
      UIImage* image = [UIImage imageWithCGImage:screen];
      CGImageRelease(screen);
      return image;
    }
  }
  UIWindow* window = [UIApplication sharedApplication].keyWindow;
  if (!window) {
    return nil;
  }
  UIGraphicsBeginImageContextWithOptions(window.bounds.size, YES, 1.0);
  [window.layer renderInContext:UIGraphicsGetCurrentContext()];
  UIImage* image = UIGraphicsGetImageFromCurrentImageContext();
  UIGraphicsEndImageContext();
  return image;
}

// Venetium's documents, vi_main.cc's: the app's Documents, or
// Library/Venetium installed in /Applications.
NSString* DocumentsDirectory() {
  const char* vi_documents = getenv("VI_DOCUMENTS");
  return vi_documents ? [NSString stringWithUTF8String:vi_documents]
                      : [NSSearchPathForDirectoriesInDomains(
                            NSDocumentDirectory, NSUserDomainMask, YES)
                            objectAtIndex:0];
}

void WriteSnapshot(int n) {
  UIImage* image = ScreenImage();
  if (!image) {
    return;
  }
  NSString* path = [DocumentsDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:
                                                   @"snapshot-%d.png", n]];
  [UIImagePNGRepresentation(image) writeToFile:path atomically:YES];
  LOG(WARNING) << "vi: snapshot " << base::SysNSStringToUTF8(path);
}

void Heartbeat(const char* thread, int count) {
  LOG(WARNING) << "vi: " << thread << " thread alive (" << count << ")";
  bool on_ui = strcmp(thread, "UI") == 0;
  if (!on_ui) {
    ++g_io_beats;
  }
  // An IO thread that has run no task is stuck in one: where, twice, to see
  // whether it moves.
  if (on_ui && (count == 3 || count == 5) && g_io_beats == 0) {
    LogThreads("the IO thread has run no task");
  }
  if (on_ui && (count == 4 || count == 10)) {
    WriteSnapshot(count);
  }
  if (count >= 10) {
    return;
  }
  scoped_refptr<base::SequencedTaskRunner> runner =
      base::SequencedTaskRunner::GetCurrentDefault();
  runner->PostDelayedTask(FROM_HERE,
                          base::BindOnce(&Heartbeat, thread, count + 1),
                          base::Seconds(2));
}

// SIGUSR1 (killall -USR1 Venetium over SSH): every thread's stack in the
// log, and the window's snapshot, whenever a test wants them, a stuck main
// thread or not (the stacks are taken on a queue of libdispatch's).
void HandleDumpSignal() {
  signal(SIGUSR1, SIG_IGN);
  static dispatch_source_t source = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0,
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0));
  dispatch_source_set_event_handler(source, ^{
    static int n = 0;
    int now = ++n;
    LogThreads("SIGUSR1");
    dispatch_async(dispatch_get_main_queue(), ^{
      WriteSnapshot(100 + now);
    });
  });
  dispatch_resume(source);
}

// The address space's room: its gaps together (the room after the last
// region with them), the largest of them, and where it ends.
struct AddressSpaceRoom {
  uint64_t free = 0;
  uint64_t largest_gap = 0;
  uint64_t end = 0;
};

AddressSpaceRoom MeasureAddressSpace() {
  AddressSpaceRoom room;
  vm_address_t address = 0;
  vm_address_t end_of_last = 0;
  for (;;) {
    vm_size_t size = 0;
    natural_t depth = 0;
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (vm_region_recurse_64(mach_task_self(), &address, &size, &depth,
                             reinterpret_cast<vm_region_recurse_info_t>(&info),
                             &count) != KERN_SUCCESS) {
      break;
    }
    if (address > end_of_last) {
      room.free += address - end_of_last;
      room.largest_gap = std::max<uint64_t>(room.largest_gap,
                                            address - end_of_last);
    }
    end_of_last = address + size;
    address += size;
  }
  // (And after the last region, up to the address space's end.)
  room.end = AddressSpaceEnd(end_of_last);
  if (room.end > end_of_last) {
    room.free += room.end - end_of_last;
    room.largest_gap =
        std::max<uint64_t>(room.largest_gap, room.end - end_of_last);
  }
  return room;
}

// V8's MAP_JIT region (--jit-region-mb: v8/src/heap/code-range.h), in MB:
// the largest run of V8's regions (tag 255) writable and executable at
// once, which no other page of the process is on such a kernel. 0: none.
uint64_t JitRegionMB(vm_address_t* at) {
  uint64_t largest = 0;
  vm_address_t run_start = 0;
  vm_address_t run_end = 0;
  vm_address_t address = 0;
  for (;;) {
    vm_size_t size = 0;
    natural_t depth = 0;
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (vm_region_recurse_64(mach_task_self(), &address, &size, &depth,
                             reinterpret_cast<vm_region_recurse_info_t>(&info),
                             &count) != KERN_SUCCESS) {
      break;
    }
    if (info.user_tag == 255 && info.protection == VM_PROT_ALL) {
      if (address != run_end) {
        run_start = address;
      }
      run_end = address + size;
      if (run_end - run_start > largest) {
        largest = run_end - run_start;
        *at = run_start;
      }
    }
    address += size;
  }
  return largest / (1024 * 1024);
}

// The process's memory in RAM.
uint64_t ResidentBytes() {
  task_basic_info_data_t basic = {};
  mach_msg_type_number_t basic_count = TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_BASIC_INFO,
                reinterpret_cast<task_info_t>(&basic),
                &basic_count) != KERN_SUCCESS) {
    return 0;
  }
  return basic.resident_size;
}

// A 32-bit process's address space runs out before an iPad's memory does,
// and no memory warning of iOS's says so: YouTube's video segments are
// ArrayBuffers of a few MB, each mapped on its own, which stay mapped after
// the page lets go of them until V8 collects them, when the memory they take
// says to, not the room left. So the room, every 2 s: when it runs low, the
// memory pressure iOS's warning would be. Moderate, V8 starts to collect;
// critical, it collects at once and Blink's caches and the GPU's let go.
//
// And the RAM it takes, of a device's: iOS 5 to 7 tell Chromium of no
// memory pressure (their libdispatch has no source of it, UIKit's warning
// comes late, and then iOS kills the app): moderate from a third of the
// device's memory, critical from 45% (170 and 230 MB of 512). On 256 MB,
// where the GPU's wired memory takes a larger part, from 28% and 34% (69
// and 84 MB of an iPad 1's 247: iOS ended it at 90 to 113).
//
// Said again soon only of what got worse (the level, 8 MB more in RAM or
// less of room): a heavy page that stays as it is above a threshold gains
// nothing from another collection every 10 s, which on one slow core is
// the page's own time.
void WatchAddressSpace() {
  static dispatch_source_t timer = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
  dispatch_source_set_timer(timer,
                            dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                            2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
  dispatch_source_set_event_handler(timer, ^{
    constexpr uint64_t kMB = 1024 * 1024;
    static base::TimeTicks last_notified;
    AddressSpaceRoom room = MeasureAddressSpace();
    static const uint64_t physical = [NSProcessInfo processInfo].physicalMemory;
    static const bool little = physical <= 384 * kMB;
    static const uint64_t critical_resident =
        physical * (little ? 34 : 45) / 100;
    static const uint64_t moderate_resident =
        little ? physical * 28 / 100 : physical / 3;
    uint64_t resident = ResidentBytes();
    // (Once, for a log sent from a device: what its iOS leaves a process.)
    static bool told = false;
    if (!told) {
      told = true;
      LOG(WARNING) << "vi: address space to 0x" << std::hex << room.end
                   << std::dec << ": " << room.free / kMB
                   << " MB free at start, largest gap "
                   << room.largest_gap / kMB << " MB; " << physical / kMB
                   << " MB of memory, " << resident / kMB << " MB resident";
      // (vi_main.cc's finding, where V8 was started without its JIT for
      // it.)
      if (const char* no_jit = getenv("VI_NO_JIT")) {
        LOG(WARNING) << "vi: the kernel does not run code the process "
                        "writes, so V8 interprets ("
                     << no_jit << ")";
      }
      // (And whether V8 mapped its region: where it could not, it
      // interprets.)
      if (const char* region = getenv("VI_JIT_REGION")) {
        vm_address_t at = 0;
        const uint64_t mb = JitRegionMB(&at);
        if (mb >= 16) {
          LOG(WARNING) << "vi: the kernel runs code the process writes "
                          "only in one MAP_JIT region: V8 compiles into one "
                          "of "
                       << mb << " MB at 0x" << std::hex << at << std::dec
                       << " (" << region << ")";
        } else {
          LOG(WARNING) << "vi: the kernel runs code the process writes "
                          "only in one MAP_JIT region, which V8 could not "
                          "map, so it interprets ("
                       << region << ")";
        }
      }
    }
    static base::MemoryPressureLevel last_level =
        base::MEMORY_PRESSURE_LEVEL_NONE;
    static uint64_t last_resident = 0;
    static uint64_t last_free = 0;
    base::MemoryPressureLevel level;
    if (room.largest_gap < 12 * kMB || room.free < 48 * kMB ||
        resident > critical_resident) {
      level = base::MEMORY_PRESSURE_LEVEL_CRITICAL;
    } else if (room.largest_gap < 24 * kMB || room.free < 96 * kMB ||
               resident > moderate_resident) {
      level = base::MEMORY_PRESSURE_LEVEL_MODERATE;
    } else {
      last_level = base::MEMORY_PRESSURE_LEVEL_NONE;
      return;
    }
    const bool critical = level == base::MEMORY_PRESSURE_LEVEL_CRITICAL;
    const bool worse = level > last_level ||
                       resident > last_resident + 8 * kMB ||
                       room.free + 8 * kMB < last_free;
    base::TimeDelta interval =
        worse ? base::Seconds(critical ? 5 : 10)
              : base::Seconds(critical ? 20 : 60);
    base::TimeTicks now = base::TimeTicks::Now();
    if (!last_notified.is_null() && now - last_notified < interval) {
      return;
    }
    last_notified = now;
    last_level = level;
    last_resident = resident;
    last_free = room.free;
    LOG(WARNING) << "vi: memory low: " << resident / kMB
                 << " MB resident; address space " << room.free / kMB
                 << " MB free, largest gap " << room.largest_gap / kMB
                 << " MB: memory pressure "
                 << (critical ? "critical" : "moderate");
    // Critical: the tabs behind close their pages too (vi_browser.h); the
    // log says what holds the address space.
    if (critical) {
      LogAddressSpace();
      dispatch_async(dispatch_get_main_queue(), ^{
        [[VIBrowserController sharedController] discardBackgroundTabs];
      });
    }
    // (On the UI thread: memory pressure's listeners are told from there.)
    content::GetUIThreadTaskRunner({})->PostTask(
        FROM_HERE,
        base::BindOnce(&base::MemoryPressureListener::NotifyMemoryPressure,
                       level));
  });
  dispatch_resume(timer);
  // UIKit's memory warning (the tabs behind close their pages, vi_browser.mm)
  // is critical memory pressure for the engine too: its caches let go.
  [[NSNotificationCenter defaultCenter]
      addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                  object:nil
                   queue:[NSOperationQueue mainQueue]
              usingBlock:^(NSNotification*) {
                LOG(WARNING) << "vi: iOS's memory warning, "
                             << ResidentBytes() / (1024 * 1024)
                             << " MB resident: memory pressure critical";
                content::GetUIThreadTaskRunner({})->PostTask(
                    FROM_HERE,
                    base::BindOnce(
                        &base::MemoryPressureListener::NotifyMemoryPressure,
                        base::MEMORY_PRESSURE_LEVEL_CRITICAL));
              }];
}

// SIGUSR2 (killall -USR2 Venetium over SSH): the commands a computer's test
// wrote in Venetium's documents ("command"), one a line: "open ADDRESS", or
// a command of the interface (VIBrowserController's performCommand:), as
// venetium:// URLs give them where uiopen can (iOS 7's opens no app's URL:
// LaunchServices' error 9).
void HandleCommandSignal() {
  signal(SIGUSR2, SIG_IGN);
  static dispatch_source_t source = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR2, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(source, ^{
    NSString* path =
        [DocumentsDirectory() stringByAppendingPathComponent:@"command"];
    NSString* text = [NSString stringWithContentsOfFile:path
                                               encoding:NSUTF8StringEncoding
                                                  error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    VIBrowserController* browser = [VIBrowserController sharedController];
    for (NSString* line in [text componentsSeparatedByString:@"\n"]) {
      NSString* command = [line
          stringByTrimmingCharactersInSet:[NSCharacterSet
                                              whitespaceAndNewlineCharacterSet]];
      if (!command.length) {
        continue;
      }
      LOG(WARNING) << "vi: command " << base::SysNSStringToUTF8(command);
      if ([command hasPrefix:@"open "]) {
        GURL url(base::SysNSStringToUTF8([command substringFromIndex:5]));
        if (url.is_valid()) {
          [browser openURL:url];
        }
      } else {
        [browser performCommand:command];
      }
    }
  });
  dispatch_resume(source);
}

void StartHeartbeats() {
  HandleDumpSignal();
  HandleCommandSignal();
  // (With Venetium's debug file only: vi_main.cc.)
  if (!getenv("VI_DEBUG")) {
    return;
  }
  content::GetUIThreadTaskRunner({})->PostTask(
      FROM_HERE, base::BindOnce(&Heartbeat, "UI", 0));
  content::GetIOThreadTaskRunner({})->PostTask(
      FROM_HERE, base::BindOnce(&Heartbeat, "IO", 0));
}

}  // namespace

namespace content {

struct ShellPlatformDelegate::ShellData {};

namespace {

// The windows whose page is fullscreen.
std::set<Shell*>& FullscreenShells() {
  static base::NoDestructor<std::set<Shell*>> shells;
  return *shells;
}

}  // namespace

struct ShellPlatformDelegate::PlatformData {};

ShellPlatformDelegate::ShellPlatformDelegate() = default;
ShellPlatformDelegate::~ShellPlatformDelegate() = default;

namespace {

// iOS's colour emoji, read once while the address space has room: iOS 7's
// CoreText takes 24 MB in one piece for them (AppleColorEmoji@2x.ttf) at the
// first emoji. A fragmented address space later had no 24 MB in one piece,
// and an emoji ended the process. Not on iOS 5 and 6, whose CoreText maps the
// font's file only when it draws an emoji: read early, it would stay mapped
// (32 MB of an emoji theme's on an iPhone 4S) through pages without any.
void ReadColorEmojiEarly() {
  if (kCFCoreFoundationVersionNumber < 847.20) {  // iOS 7.0
    return;
  }
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        // (Where the address space is short from the start, as on iOS 8
        // with 512 MB, the font's 22 MB stay free for pages without
        // emoji; one with them maps the font then, if a gap is left.)
        AddressSpaceRoom room = MeasureAddressSpace();
        if (room.free < 256 * 1024 * 1024) {
          LOG(WARNING) << "vi: colour emoji not read ahead: "
                       << room.free / (1024 * 1024)
                       << " MB of address space free";
          return;
        }
        CTFontRef font =
            CTFontCreateWithName(CFSTR("AppleColorEmoji"), 20, nullptr);
        if (!font) {
          return;
        }
        // U+1F600, a grinning face.
        UniChar characters[2] = {0xD83D, 0xDE00};
        CGGlyph glyphs[2] = {};
        if (CTFontGetGlyphsForCharacters(font, characters, glyphs, 2) &&
            glyphs[0]) {
          uint32_t pixels[32 * 32] = {};
          CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
          CGContextRef context = CGBitmapContextCreate(
              pixels, 32, 32, 8, 32 * 4, space,
              kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
          CGPoint origin = CGPointMake(4, 6);
          if (context) {
            CTFontDrawGlyphs(font, glyphs, &origin, 1, context);
            CGContextRelease(context);
          }
          CGColorSpaceRelease(space);
        }
        CFRelease(font);
        LOG(WARNING) << "vi: colour emoji read";
      });
}

// A fullscreen page's lock of the screen's orientation: the page's own
// (screen.orientation.lock(), which a player calls as its video goes
// fullscreen) or Blink's for a video it shows fullscreen itself (vi_main.cc's
// VideoFullscreenOrientationLock). The browser turns its interface for it
// (vi_browser.mm), on a phone, as Chrome for Android does; without this a
// video in fullscreen stayed upright in a portrait window until the phone
// was turned by hand.
class OrientationDelegate : public content::ScreenOrientationDelegate {
 public:
  bool FullScreenRequired(content::WebContents* web_contents) override {
    return true;
  }

  void Lock(content::WebContents* web_contents,
            device::mojom::ScreenOrientationLockType lock) override {
    NSUInteger orientations = 0;
    switch (lock) {
      case device::mojom::ScreenOrientationLockType::PORTRAIT_PRIMARY:
      case device::mojom::ScreenOrientationLockType::NATURAL:
        orientations = UIInterfaceOrientationMaskPortrait;
        break;
      case device::mojom::ScreenOrientationLockType::PORTRAIT_SECONDARY:
        orientations = UIInterfaceOrientationMaskPortraitUpsideDown;
        break;
      case device::mojom::ScreenOrientationLockType::LANDSCAPE_PRIMARY:
        orientations = UIInterfaceOrientationMaskLandscapeRight;
        break;
      case device::mojom::ScreenOrientationLockType::LANDSCAPE_SECONDARY:
        orientations = UIInterfaceOrientationMaskLandscapeLeft;
        break;
      case device::mojom::ScreenOrientationLockType::LANDSCAPE:
        orientations = UIInterfaceOrientationMaskLandscape;
        break;
      case device::mojom::ScreenOrientationLockType::PORTRAIT:
        orientations = UIInterfaceOrientationMaskPortrait |
                       UIInterfaceOrientationMaskPortraitUpsideDown;
        break;
      case device::mojom::ScreenOrientationLockType::ANY:
        orientations = UIInterfaceOrientationMaskAll;
        break;
      case device::mojom::ScreenOrientationLockType::DEFAULT:
        break;
    }
    [[VIBrowserController sharedController]
        lockOrientations:orientations
                forShell:content::Shell::FromWebContents(web_contents)];
  }

  bool ScreenOrientationProviderSupported(
      content::WebContents* web_contents) override {
    return [UIDevice currentDevice].userInterfaceIdiom ==
           UIUserInterfaceIdiomPhone;
  }

  void Unlock(content::WebContents* web_contents) override {
    [[VIBrowserController sharedController]
        lockOrientations:0
                forShell:content::Shell::FromWebContents(web_contents)];
  }
};

}  // namespace

void ShellPlatformDelegate::Initialize(const gfx::Size& default_window_size) {
  screen_ = std::make_unique<display::ScopedNativeScreen>();
  static base::NoDestructor<OrientationDelegate> orientation_delegate;
  ScreenOrientationProvider::SetDelegate(orientation_delegate.get());
  // The ad blocker: its lists (checked off this thread), and a throttle for
  // the frames they block.
  venetium::AdBlock::Get()->Load();
  ShellContentBrowserClient::Get()->set_create_throttles_for_navigation_callback(
      base::BindRepeating(&venetium::AddAdBlockThrottle));
  // (The browser's window, shown at once.)
  [VIBrowserController sharedController];
  StartHeartbeats();
  ReadColorEmojiEarly();
  WatchAddressSpace();
}

void ShellPlatformDelegate::CreatePlatformWindow(
    Shell* shell,
    const gfx::Size& initial_size) {
  DCHECK(!shell_data_map_.contains(shell));
  shell_data_map_[shell];
  [[VIBrowserController sharedController] addShell:shell];
}

gfx::NativeWindow ShellPlatformDelegate::GetNativeWindow(Shell* shell) {
  return gfx::NativeWindow([VIBrowserController sharedController].window);
}

void ShellPlatformDelegate::CleanUp(Shell* shell) {
  DCHECK(shell_data_map_.contains(shell));
  shell_data_map_.erase(shell);
  FullscreenShells().erase(shell);
  [[VIBrowserController sharedController] removeShell:shell];
}

void ShellPlatformDelegate::SetContents(Shell* shell) {
  [[VIBrowserController sharedController] attachContentsOfShell:shell];
}

void ShellPlatformDelegate::ResizeWebContent(Shell* shell,
                                             const gfx::Size& content_size) {}

void ShellPlatformDelegate::EnableUIControl(Shell* shell,
                                            UIControl control,
                                            bool is_enabled) {
  [[VIBrowserController sharedController] updateShell:shell];
}

void ShellPlatformDelegate::SetAddressBarURL(Shell* shell, const GURL& url) {
  [[VIBrowserController sharedController] updateShell:shell];
}

void ShellPlatformDelegate::SetIsLoading(Shell* shell, bool loading) {
  [[VIBrowserController sharedController] updateShell:shell];
}

void ShellPlatformDelegate::SetTitle(Shell* shell,
                                     const std::u16string& title) {
  [[VIBrowserController sharedController] updateShell:shell];
}

void ShellPlatformDelegate::MainFrameCreated(Shell* shell,
                                             RenderFrameHost* main_frame) {}

bool ShellPlatformDelegate::DestroyShell(Shell* shell) {
  return false;  // The shell destroys itself.
}

std::unique_ptr<ColorChooser> ShellPlatformDelegate::OpenColorChooser(
    WebContents* web_contents,
    SkColor color,
    const std::vector<blink::mojom::ColorSuggestionPtr>& suggestions) {
  // UIColorPickerViewController is iOS 14's; there is none before.
  return nullptr;
}

void ShellPlatformDelegate::RunFileChooser(
    RenderFrameHost* render_frame_host,
    scoped_refptr<FileSelectListener> listener,
    const blink::mojom::FileChooserParams& params) {
  ShellFileSelectHelper::RunFileChooser(render_frame_host, std::move(listener),
                                        params);
}

void ShellPlatformDelegate::ToggleFullscreenModeForTab(
    Shell* shell,
    WebContents* web_contents,
    bool enter_fullscreen) {
  FullscreenShells().erase(shell);
  if (enter_fullscreen) {
    FullscreenShells().insert(shell);
  }
  [[VIBrowserController sharedController] setFullscreen:enter_fullscreen
                                               forShell:shell];
}

bool ShellPlatformDelegate::IsFullscreenForTabOrPending(
    Shell* shell,
    const WebContents* web_contents) const {
  return FullscreenShells().contains(shell);
}

void ShellPlatformDelegate::FindReply(Shell* shell,
                                      int number_of_matches,
                                      int active_match_ordinal) {
  [[VIBrowserController sharedController] findReplyForShell:shell
                                                    matches:number_of_matches
                                                     active:active_match_ordinal];
}

}  // namespace content
