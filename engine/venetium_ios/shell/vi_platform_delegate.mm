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
#include <fcntl.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include <algorithm>
#include <atomic>
#include <map>
#include <memory>
#include <set>
#include <sstream>
#include <string>

#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/i18n/rtl.h"
#include "base/ios/device_memory.h"
#include "base/ios/scroll_meter.h"
#include "base/logging.h"
#include "base/memory/memory_pressure_listener.h"
#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "components/url_formatter/elide_url.h"
#include "content/browser/renderer_host/render_widget_host_impl.h"
#include "content/browser/screen_orientation/screen_orientation_provider.h"
#include "content/common/input/synthetic_smooth_scroll_gesture.h"
#include "content/common/input/synthetic_smooth_scroll_gesture_params.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/screen_orientation_delegate.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/browser/shell.h"
#include "content/shell/browser/shell_content_browser_client.h"
#include "content/shell/browser/shell_file_select_helper.h"
#include "partition_alloc/memory_reclaimer.h"
#include "partition_alloc/page_allocator.h"
#include "partition_alloc/partition_root.h"
#include "partition_alloc/partition_stats.h"
#include "partition_alloc/shim/allocator_shim_default_dispatch_to_partition_alloc.h"
#include "services/device/public/mojom/screen_orientation_lock_types.mojom.h"
#include "third_party/blink/renderer/platform/wtf/allocator/partitions.h"
#include "ui/display/screen.h"
#include "ui/gfx/native_ui_types.h"
#include "url/gurl.h"
#include "venetium_ios/shell/vi_ad_block.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_capture.h"
#include "venetium_ios/shell/vi_crash_log.h"
#include "venetium_ios/shell/vi_memory_report.h"
#include "venetium_ios/shell/vi_password_ui.h"
#include "venetium_ios/shell/vi_strings.h"
#include "venetium_ios/shell/vi_system_memory.h"

// (libproc's: a mapped file's path, compat/libsystem.c's where iOS 5 has it
// not.)
extern "C" int proc_regionfilename(int pid, uint64_t address, void* buffer,
                                   uint32_t buffer_size);

#if !defined(__LP64__)
// (partition_alloc/page_allocator.cc.)
extern "C" void (*vi_reserve_of_addresses_used)();
namespace partition_alloc {
// (There too: whether a part of the reserve was used and there is no new one.)
extern std::atomic<bool> g_addresses_are_short;
bool RenewReservation(size_t size);
size_t ReservationLeft();
}  // namespace partition_alloc
#endif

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

// What PartitionAlloc holds of the address space, by the size of what is
// allocated: its pages of 2 MB are never given back, and a run of pages within
// one that was once for a size stays that size's.
class PartitionReport : public partition_alloc::PartitionStatsDumper {
 public:
  void Report(const char* name, partition_alloc::PartitionRoot* root) {
    if (!root) {
      return;
    }
    root->DumpStats(name, /*is_light_dump=*/false,
                    /*populate_discardable_bytes=*/false, this);
    LOG(ERROR) << "vi: partition " << name << ":" << totals_.str()
               << "; by size, KB of address:runs full/in use/empty/given back:"
               << buckets_.str();
    totals_.str("");
    buckets_.str("");
  }

  void PartitionDumpTotals(
      const char*,
      const partition_alloc::PartitionMemoryStats* stats) override {
    totals_ << " " << stats->total_mmapped_bytes / 1024 << " KB of address, "
            << stats->total_committed_bytes / 1024 << " KB committed ("
            << stats->max_committed_bytes / 1024 << " at most), "
            << stats->total_allocated_bytes / 1024 << " KB allocated";
  }

  void PartitionsDumpBucketStats(
      const char*,
      const partition_alloc::PartitionBucketMemoryStats* stats) override {
    if (stats->is_direct_map) {
      buckets_ << " [alone " << stats->bucket_slot_size / 1024 << "]";
      return;
    }
    const size_t runs = stats->num_full_slot_spans +
                        stats->num_active_slot_spans +
                        stats->num_empty_slot_spans +
                        stats->num_decommitted_slot_spans;
    const size_t address = runs * stats->allocated_slot_span_size;
    if (address < 256 * 1024) {
      return;
    }
    buckets_ << " " << stats->bucket_slot_size << "=" << address / 1024 << ":"
             << stats->num_full_slot_spans << "/"
             << stats->num_active_slot_spans << "/"
             << stats->num_empty_slot_spans << "/"
             << stats->num_decommitted_slot_spans;
  }

 private:
  std::ostringstream totals_;
  std::ostringstream buckets_;
};

void LogPartitions() {
  PartitionReport report;
  report.Report("malloc",
                allocator_shim::internal::PartitionAllocMalloc::Allocator());
  report.Report(
      "malloc, before it was set up",
      allocator_shim::internal::PartitionAllocMalloc::OriginalAllocator());
  report.Report("buffer", blink::Partitions::BufferPartition());
  if (blink::Partitions::ArrayBufferPartitionInitialized()) {
    report.Report("array_buffer", blink::Partitions::ArrayBufferPartition());
  }
}

// What the threads are at; first what the process has of memory, which on an A4
// takes more than a second to go through: not where the moment counts.
void LogThreads(const char* why, bool with_memory = true) {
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
  if (with_memory) {
    LogAddressSpace();
    LogPartitions();
  }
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
#elif defined(__arm64__)
    if (threads[i] != self && thread_suspend(threads[i]) == KERN_SUCCESS) {
      arm_thread_state64_t state;
      mach_msg_type_number_t state_count = ARM_THREAD_STATE64_COUNT;
      if (thread_get_state(threads[i], ARM_THREAD_STATE64,
                           reinterpret_cast<thread_state_t>(&state),
                           &state_count) == KERN_SUCCESS) {
        frames[frame_count++] = state.__pc;
        frames[frame_count++] = state.__lr;
        // x29: {the previous one, the return address}.
        uintptr_t fp = state.__fp;
        while (frame_count < kMaxFrames && fp && !(fp & 7)) {
          const uintptr_t next = ReadWord(fp);
          const uintptr_t ret = ReadWord(fp + 8);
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
  // (iOS 7 raises an exception, the app's end, for one taken in the
  // background.)
  if ([UIApplication sharedApplication].applicationState ==
      UIApplicationStateBackground) {
    LOG(WARNING) << "vi: no snapshot in the background";
    return nil;
  }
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
// log, who holds the memory (vi_memory_report.h), and the window's snapshot,
// whenever a test wants them, a stuck main thread or not (the stacks are
// taken on a queue of libdispatch's).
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
      content::GetUIThreadTaskRunner({})->PostTask(
          FROM_HERE,
          base::BindOnce(
              &VIReportMemory,
              base::SysNSStringToUTF8([DocumentsDirectory()
                  stringByAppendingPathComponent:@"heap.txt"])));
    });
  });
  dispatch_resume(source);
}

// --vi-scrolls=stall, for tests: every thread's stack when a page has had no
// new picture for 400 ms in the middle of a scroll, and once more after 400.
void WatchScrolls() {
  if (base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
          "vi-scrolls") != "stall") {
    return;
  }
  static dispatch_source_t timer = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0));
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC,
                            10 * NSEC_PER_MSEC);
  dispatch_source_set_event_handler(timer, ^{
    static int shown = 0;
    static int looks = 0;
    const base::ios::ScrollMeter& meter = base::ios::ScrollMeter::Get();
    if (!meter.on() || meter.shown() != shown) {
      shown = meter.shown();
      looks = 0;
    } else if (++looks == 4 || looks == 8) {
      LogThreads("a scroll stands still", /*with_memory=*/false);
    }
  });
  dispatch_resume(timer);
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
  bool runs = false;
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
#if defined(__LP64__)
    // (Of pages that turn, v8/src/heap/code-range.h, each is writable or
    // executable at a time; a run of V8's with one of the latter is the region.)
    constexpr vm_prot_t kWritten = VM_PROT_READ | VM_PROT_WRITE;
    constexpr vm_prot_t kRun = VM_PROT_READ | VM_PROT_EXECUTE;
    const bool is_code = info.protection == VM_PROT_ALL ||
                         info.protection == kWritten || info.protection == kRun;
#else
    const bool is_code = info.protection == VM_PROT_ALL;
#endif
    if (info.user_tag == 255 && is_code) {
      if (address != run_end) {
        run_start = address;
        runs = false;
      }
      run_end = address + size;
      // (None is executable before the first script. Nothing else of V8's is as
      // large.)
      runs |= (info.protection & VM_PROT_EXECUTE) != 0 ||
              run_end - run_start >= (uint64_t{200} << 20);
      if (runs && run_end - run_start > largest) {
        largest = run_end - run_start;
        *at = run_start;
      }
    }
    address += size;
  }
  return largest / (1024 * 1024);
}

// What the kernel counts for the process, in one call: its address space in
// use, and its memory in RAM (its code's and its fonts' pages, which iOS can
// drop, among it).
struct TaskMemory {
  uint64_t mapped = 0;
  uint64_t resident = 0;
  // What iOS holds against the process: its own pages, the GPU's of them
  // (iOS 7 and later; 0 where it does not say).
  uint64_t own = 0;
  uint64_t gpu = 0;
};

TaskMemory ReadTaskMemory() {
  TaskMemory memory;
  task_basic_info_data_t basic = {};
  mach_msg_type_number_t basic_count = TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_BASIC_INFO,
                reinterpret_cast<task_info_t>(&basic),
                &basic_count) == KERN_SUCCESS) {
    memory.mapped = basic.virtual_size;
    memory.resident = basic.resident_size;
  }
  task_vm_info_data_t vm = {};
  mach_msg_type_number_t vm_count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO,
                reinterpret_cast<task_info_t>(&vm),
                &vm_count) == KERN_SUCCESS) {
    memory.gpu = vm.device;
    memory.own = vm_count >= TASK_VM_INFO_REV1_COUNT
                     ? vm.phys_footprint
                     : vm.internal + vm.compressed + vm.device;
  }
  return memory;
}

// Whether the address space has |size| in one piece: by taking it for a
// moment (no page of it is touched).
bool HasGapOf(vm_size_t size) {
  vm_address_t address = 0;
  if (vm_allocate(mach_task_self(), &address, size, VM_FLAGS_ANYWHERE) !=
      KERN_SUCCESS) {
    return false;
  }
  vm_deallocate(mach_task_self(), address, size);
  return true;
}

// A 32-bit process's address space runs out before an iPad's memory does,
// and no memory warning of iOS's says so: YouTube's video segments are
// ArrayBuffers of a few MB, each mapped on its own, which stay mapped after
// the page lets go of them until V8 collects them, when the memory they take
// says to, not the room left. So the room, every 2 s: when it runs low, the
// memory pressure iOS's warning would be. Moderate, V8 starts to collect (for
// a page on the screen it does no more when critical, either: a full
// collection in one go is a second and more of the page's thread); critical,
// Blink's caches and the GPU's let go.
//
// And the device's memory: iOS 5 to 7 tell Chromium of no memory pressure
// (their libdispatch has no source of it, UIKit's warning comes late, and
// then iOS kills the app): moderate from kModeratePercent of it left,
// critical from kCriticalPercent, by iOS's own count. On 256 MB, by the
// process's memory in RAM too (moderate from 28% of the device's, critical
// from 34%: 69 and 84 MB of an iPad 1's 247; iOS ended it at 90 to 113).
//
// On 1 GB and more iOS ends an app that has 57 to 68% of the memory for its own
// (585 MB on an iPad 4), however much is left: so by that too, moderate from
// 45%, critical from 52%.
//
// It must cost nothing. It was a walk of the whole map, region by region,
// which takes the kernel 330 ms with a heavy page's 3000 regions on an iPad
// 2: a sixth of a core all the time, a tenth of all the CPU a page's loading
// took. And the memory in RAM was held against a third of the device's: the
// code's own pages, 50 to 110 MB that iOS can drop, were over half of it,
// so every page was "low on memory" and V8 collected (and compacted) again
// and again. Now a call each for the address space in use (the room is what
// is left of the first walk's sum), for iOS's own count, and for whether
// there is a gap of 24 MB; the walk is made at the start, and for the log.
//
// Said again soon only of what got worse (the level, 8 MB more in RAM or
// less of room): a heavy page that stays as it is above a threshold gains
// nothing from another collection every 10 s, which on one slow core is
// the page's own time.
//
// And when it is over, that is said too, after 10 s without cause: what is
// made under pressure starts out with small caches and keeps them until then.
// (10 s: memory swings around the thresholds, and each time it came below one
// was a new beginning, with V8's collection at once.)
constexpr int kModeratePercent = 15;
constexpr int kCriticalPercent = 8;
constexpr int kClearChecks = 5;

constexpr uint64_t kMB = 1024 * 1024;

// Whether the engine was told of pressure (by the checks below or by iOS's
// warning) and not yet that it is over.
std::atomic<bool> g_under_pressure{false};
// What it was last told, but for iOS's warning.
std::atomic<base::MemoryPressureLevel> g_last_level{
    base::MEMORY_PRESSURE_LEVEL_NONE};
// The address space, in use and free: one sum, measured at the start (0 until
// then).
std::atomic<uint64_t> g_address_space{0};

struct MemoryRoom {
  uint64_t resident = 0;
  // (See TaskMemory.)
  uint64_t own = 0;
  uint64_t gpu = 0;
  // Of the address space.
  uint64_t free = 0;
  // Of the device's memory, in percent; -1 if iOS doesn't say.
  int available = -1;
  base::MemoryPressureLevel level = base::MEMORY_PRESSURE_LEVEL_NONE;
};

// The longest piece of free addresses below which memory is short. (24 and 12 MB
// once, as PartitionAlloc's super pages found the gaps of their own size only by
// chance; each word of critical memory costs the page a second of collecting.)
constexpr uint64_t kModerateGap = 16 * kMB;
constexpr uint64_t kCriticalGap = 6 * kMB;

// (See WatchReserve.)
constexpr uint64_t kReserveOfAddresses = 16 * kMB;

MemoryRoom ReadMemoryRoom() {
  static const uint64_t physical = [NSProcessInfo processInfo].physicalMemory;
  static const bool little = physical <= 384 * kMB;
  static const bool much = physical >= 768 * kMB;
  const TaskMemory memory = ReadTaskMemory();
  const uint64_t address_space = g_address_space;
  MemoryRoom room;
  room.resident = memory.resident;
  room.own = memory.own;
  room.gpu = memory.gpu;
  room.available = base::ios::AvailableMemoryPercent();
  if (!address_space) {
    return room;
  }
  room.free = address_space > memory.mapped ? address_space - memory.mapped : 0;
#if !defined(__LP64__)
  room.free += partition_alloc::ReservationLeft();
#endif
  if (room.free < 48 * kMB || !HasGapOf(kCriticalGap) ||
      (room.available >= 0 && room.available < kCriticalPercent) ||
      (little && room.resident > physical * 34 / 100) ||
      (much && room.own > physical / 100 * 52)) {
    room.level = base::MEMORY_PRESSURE_LEVEL_CRITICAL;
  } else if (room.free < 96 * kMB || !HasGapOf(kModerateGap) ||
             (room.available >= 0 && room.available < kModeratePercent) ||
             (little && room.resident > physical * 28 / 100) ||
             (much && room.own > physical / 100 * 45)) {
    room.level = base::MEMORY_PRESSURE_LEVEL_MODERATE;
  }
  return room;
}

#if !defined(__LP64__)
// --- The last addresses ------------------------------------------------------
//
// PartitionAlloc ends the app where it finds no 2 MB of addresses for a super
// page. 16 MB are kept from everybody for that moment, and it has its super
// pages from them then, one by one (who can be refused is, until there is a new
// reserve). With the first of them all caches let go and the tabs behind close
// their pages. If there is no room for a new reserve within 3 s, or little is
// left of this one, the page in front is what takes the addresses: it is closed
// and loaded again.
semaphore_t g_reserve_used = SEMAPHORE_NULL;

constexpr uint64_t kLeastReserve = 8 * kMB;

// (The main thread's.) Whether somebody looks for a new reserve already.
bool g_looks_for_reserve = false;

// (Called under PartitionAlloc's locks: nothing in it may allocate.)
void SignalReserveUsed() {
  semaphore_signal(g_reserve_used);
}

// PartitionAlloc keeps what was once a super page: those with nothing in them,
// which a page leaves behind when it is closed, go back to the system.
void GiveBackSuperPages() {
  const size_t given =
      partition_alloc::MemoryReclaimer::Instance()->GiveBackSuperPages();
  if (given) {
    LOG(WARNING) << "vi: " << given / kMB
                 << " MB of addresses with nothing in them were given back";
  }
}

// Whether there is a whole reserve: a new one, if there is room for it.
bool KeepReserve() {
  if (!partition_alloc::g_addresses_are_short &&
      partition_alloc::ReservationLeft() >= kLeastReserve) {
    return true;
  }
  GiveBackSuperPages();
  return partition_alloc::RenewReservation(kReserveOfAddresses) ||
         partition_alloc::RenewReservation(kLeastReserve);
}

void AfterMs(int64_t ms, void (^block)()) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * NSEC_PER_MSEC),
                 dispatch_get_main_queue(), block);
}

// The page that was closed is loaded again when there is room. (What it had is
// free only when it has been collected, and a page at work takes a while to
// go.)
void LoadWhenThereIsRoom(int more_looks) {
  AfterMs(200, ^{
    base::MemoryPressureListener::NotifyMemoryPressure(
        base::MEMORY_PRESSURE_LEVEL_CRITICAL);
    AfterMs(800, ^{
      if (!KeepReserve() && more_looks > 0) {
        LoadWhenThereIsRoom(more_looks - 1);
        return;
      }
      g_looks_for_reserve = false;
      [[VIBrowserController sharedController] loadAfterMemory];
    });
  });
}

void LookForReserve(int more_looks) {
  g_looks_for_reserve = true;
  AfterMs(250, ^{
    if (KeepReserve()) {
      g_looks_for_reserve = false;
    } else if (more_looks > 0 &&
               partition_alloc::ReservationLeft() >= kLeastReserve) {
      LookForReserve(more_looks - 1);
    } else {
      [[VIBrowserController sharedController] closeForMemory];
      LoadWhenThereIsRoom(7);
    }
  });
}

void* WaitForReserveUsed(void*) {
  pthread_setname_np("vi watches the reserve");
  for (;;) {
    if (semaphore_wait(g_reserve_used) != KERN_SUCCESS) {
      continue;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      // (Each part of it that is used says so.)
      if (g_looks_for_reserve) {
        return;
      }
      LOG(WARNING) << "vi: the last " << kReserveOfAddresses / kMB
                   << " MB of addresses come into use, "
                   << ReadMemoryRoom().free / kMB
                   << " MB are free in small pieces: memory pressure critical";
      g_under_pressure = true;
      [[VIBrowserController sharedController] discardBackgroundTabs];
      base::MemoryPressureListener::NotifyMemoryPressure(
          base::MEMORY_PRESSURE_LEVEL_CRITICAL);
      LookForReserve(11);
    });
  }
  return nullptr;
}

void WatchReserve() {
  if (semaphore_create(mach_task_self(), &g_reserve_used, SYNC_POLICY_FIFO,
                       0) != KERN_SUCCESS) {
    return;
  }
  pthread_attr_t attributes;
  pthread_attr_init(&attributes);
  pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
  pthread_attr_setstacksize(&attributes, 64 * 1024);
  pthread_t thread;
  if (pthread_create(&thread, &attributes, &WaitForReserveUsed, nullptr) == 0) {
    vi_reserve_of_addresses_used = &SignalReserveUsed;
    KeepReserve();
  }
  pthread_attr_destroy(&attributes);
}
#endif  // !defined(__LP64__)

// How the run stands, for the next start's log (vi_crash_log.h). (On the
// timer's queue. What is dearer is counted every fifth time.)
void NoteFigures(const MemoryRoom& room) {
  static int turn = 0;
  static int threads = 0;
  static int files = 0;
  if (turn++ % 5 == 0) {
    thread_act_array_t list = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &list, &count) == KERN_SUCCESS) {
      threads = count;
      for (mach_msg_type_number_t i = 0; i < count; ++i) {
        mach_port_deallocate(mach_task_self(), list[i]);
      }
      vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(list),
                    count * sizeof(*list));
    }
    files = 0;
    for (int file = 0; file < 1024; ++file) {
      files += fcntl(file, F_GETFD) != -1;
    }
  }
  const time_t now = time(nullptr);
  struct tm local = {};
  localtime_r(&now, &local);
  char own[64] = "";
  if (room.own) {
    snprintf(own, sizeof(own), " (%d its own, %d the GPU's)",
             static_cast<int>(room.own / kMB),
             static_cast<int>(room.gpu / kMB));
  }
  char figures[256];
  snprintf(figures, sizeof(figures),
           "at %02d:%02d:%02d %d MB resident%s, %d%% of the device's left; "
           "address space %d MB free; %d threads, %d files",
           local.tm_hour, local.tm_min, local.tm_sec,
           static_cast<int>(room.resident / kMB), own, room.available,
           static_cast<int>(room.free / kMB), threads, files);
  VISetFigures(figures);
}

void WatchAddressSpace() {
  static dispatch_source_t timer = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
  dispatch_source_set_timer(timer,
                            dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                            2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
  dispatch_source_set_event_handler(timer, ^{
    static base::TimeTicks last_notified;
    // (Once, for a log sent from a device: what its iOS leaves a process.)
    if (!g_address_space) {
      const AddressSpaceRoom space = MeasureAddressSpace();
      const TaskMemory memory = ReadTaskMemory();
      g_address_space = memory.mapped + space.free;
      LOG(WARNING)
          << "vi: address space to 0x" << std::hex << space.end << std::dec
          << ": " << space.free / kMB << " MB free at start, largest gap "
          << space.largest_gap / kMB << " MB; "
          << [NSProcessInfo processInfo].physicalMemory / kMB
          << " MB of memory, " << memory.resident / kMB << " MB resident; "
          << venetium::SystemsMallocGivenBackKB() / 1024
          << " MB of malloc's regions were given back"
          << (venetium::AreSystemsAddressesSaved() ? ""
              : venetium::AreSystemsAddressesNeeded()
                  ? " (iOS's libraries are left alone: nozone, or a "
                    "start before that did not come through)"
                  : " (iOS's libraries are left alone: there is room)");
#if !defined(__LP64__)
      WatchReserve();
      // (On the main thread: it is at work.)
      dispatch_async(dispatch_get_main_queue(), ^{
        venetium::SystemsAddressesCameThrough();
      });
#endif
      if (const char* temporary = getenv("VI_TEMPORARY")) {
        LOG(WARNING) << "vi: " << temporary;
      }
      // (vi_main.cc's finding.)
      if (const char* anywhere = getenv("VI_JIT_ANYWHERE")) {
        LOG(WARNING) << "vi: the kernel runs code the process writes ("
                     << anywhere << ")";
      }
      // (Where V8 was started without its JIT for it.)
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
                          "only in one region: V8 compiles into one "
                          "of "
                       << mb << " MB at 0x" << std::hex << at << std::dec
                       << " (" << region << ")";
        } else {
          LOG(WARNING) << "vi: the kernel runs code the process writes "
                          "only in one region, which V8 could not "
                          "map, so it interprets ("
                       << region << ")";
        }
      }
    }
#if !defined(__LP64__)
    if (partition_alloc::g_addresses_are_short) {
      dispatch_async(dispatch_get_main_queue(), ^{
        KeepReserve();
      });
    }
#endif
    static uint64_t last_resident = 0;
    static uint64_t last_free = 0;
    static int clear_checks = 0;
    const MemoryRoom room = ReadMemoryRoom();
    NoteFigures(room);
    const base::MemoryPressureLevel level = room.level;
    if (level == base::MEMORY_PRESSURE_LEVEL_NONE) {
      if (g_under_pressure && ++clear_checks >= kClearChecks) {
        clear_checks = 0;
        g_last_level = base::MEMORY_PRESSURE_LEVEL_NONE;
        g_under_pressure = false;
        LOG(WARNING) << "vi: memory pressure is over: " << room.resident / kMB
                     << " MB resident, " << room.available
                     << "% of the device's left";
        content::GetUIThreadTaskRunner({})->PostTask(
            FROM_HERE,
            base::BindOnce(&base::MemoryPressureListener::NotifyMemoryPressure,
                           base::MEMORY_PRESSURE_LEVEL_NONE));
      }
      return;
    }
    clear_checks = 0;
    const bool critical = level == base::MEMORY_PRESSURE_LEVEL_CRITICAL;
    const bool worse = level > g_last_level ||
                       room.resident > last_resident + 8 * kMB ||
                       room.free + 8 * kMB < last_free;
    base::TimeDelta interval =
        worse ? base::Seconds(critical ? 5 : 10)
              : base::Seconds(critical ? 20 : 60);
    base::TimeTicks now = base::TimeTicks::Now();
    if (!last_notified.is_null() && now - last_notified < interval) {
      return;
    }
    last_notified = now;
    g_last_level = level;
    last_resident = room.resident;
    last_free = room.free;
    LOG(WARNING) << "vi: memory low: " << room.resident / kMB
                 << " MB resident, "
                 << (room.own ? std::to_string(room.own / kMB) + " its own, "
                              : std::string())
                 << room.available << "% of the device's left; address space "
                 << room.free / kMB << " MB free"
                 << (HasGapOf(kModerateGap)   ? ""
                     : HasGapOf(kCriticalGap) ? ", no 16 MB of it in one piece"
                                              : ", no 6 MB of it in one piece")
                 << ": memory pressure "
                 << (critical ? "critical" : "moderate");
    // Critical: the tabs behind close their pages too (vi_browser.h); the
    // log says what holds the address space (a walk of the map: not each time).
    static base::TimeTicks last_walk;
    if (critical) {
      if (last_walk.is_null() || now - last_walk >= base::Minutes(2)) {
        last_walk = now;
        LogAddressSpace();
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        [[VIBrowserController sharedController] discardBackgroundTabs];
      });
    }
    g_under_pressure = true;
    // (On the UI thread: memory pressure's listeners are told from there.)
    content::GetUIThreadTaskRunner({})->PostTask(
        FROM_HERE,
        base::BindOnce(&base::MemoryPressureListener::NotifyMemoryPressure,
                       level));
#if !defined(__LP64__)
    if (room.free < 96 * kMB || !HasGapOf(kModerateGap)) {
      // (When the caches have let go.)
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                     dispatch_get_main_queue(), ^{
                       GiveBackSuperPages();
                     });
    }
#endif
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
                             << ReadTaskMemory().resident / (1024 * 1024)
                             << " MB resident, "
                             << base::ios::AvailableMemoryPercent()
                             << "% of the device's left: memory pressure "
                                "critical";
                g_under_pressure = true;
                content::GetUIThreadTaskRunner({})->PostTask(
                    FROM_HERE,
                    base::BindOnce(
                        &base::MemoryPressureListener::NotifyMemoryPressure,
                        base::MEMORY_PRESSURE_LEVEL_CRITICAL));
              }];
}

}  // namespace

void VISayMemoryPressure() {
  const MemoryRoom room = ReadMemoryRoom();
  g_last_level = room.level;
  g_under_pressure = room.level != base::MEMORY_PRESSURE_LEVEL_NONE;
  LOG(WARNING) << "vi: back with " << room.resident / kMB << " MB resident, "
               << room.available << "% of the device's left: memory pressure "
               << (room.level == base::MEMORY_PRESSURE_LEVEL_NONE ? "none"
                   : room.level == base::MEMORY_PRESSURE_LEVEL_MODERATE
                       ? "moderate"
                       : "critical");
  base::MemoryPressureListener::NotifyMemoryPressure(room.level);
}

namespace {

// The page moves as under a finger (Chromium's own gesture for its measurements
// of scrolling): |distance| points down the page, at |speed| points a second.
// With |fling| it goes on as when the finger lets go of it moving.
void ScrollPage(content::WebContents* contents,
                float distance,
                float speed,
                bool fling) {
  content::RenderWidgetHostView* view =
      contents ? contents->GetRenderWidgetHostView() : nullptr;
  if (!view || !distance || speed <= 0) {
    return;
  }
  content::SyntheticSmoothScrollGestureParams params;
  params.gesture_source_type = content::mojom::GestureSourceType::kTouchInput;
  const gfx::Size size = view->GetVisibleViewportSize();
  params.anchor = gfx::PointF(size.width() / 2, size.height() / 2);
  params.distances.push_back(gfx::Vector2dF(0, -distance));
  params.speed_in_pixels_s = speed;
  params.prevent_fling = !fling;
  static_cast<content::RenderWidgetHostImpl*>(view->GetRenderWidgetHost())
      ->QueueSyntheticGesture(
          std::make_unique<content::SyntheticSmoothScrollGesture>(params),
          base::BindOnce([](content::SyntheticGesture::Result result) {
            LOG(WARNING) << "vi: scrolled (" << result << ")";
          }));
}

// SIGUSR2 (killall -USR2 Venetium over SSH): the commands a computer's test
// wrote in Venetium's documents ("command"), one a line: "open ADDRESS", "type
// TEXT" (as into the address bar), "scroll DISTANCE SPEED [fling]" (points,
// points a second), or a command of the interface (VIBrowserController's
// performCommand:).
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
        if (url.is_valid() && (url.SchemeIsHTTPOrHTTPS() || url.SchemeIsFile() ||
                               url.SchemeIs("about"))) {
          [browser openURL:url];
        }
      } else if ([command hasPrefix:@"type "]) {
        [browser navigateToText:[command substringFromIndex:5]];
      } else if ([command hasPrefix:@"scroll "]) {
        NSArray* words = [command componentsSeparatedByString:@" "];
        content::Shell* shell = browser.selectedTab.shell;
        if (shell && words.count >= 3) {
          ScrollPage(shell->web_contents(), [words[1] floatValue],
                     [words[2] floatValue], words.count > 3);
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
  WatchScrolls();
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
  VIReportLastRun();
  screen_ = std::make_unique<display::ScopedNativeScreen>();
  // The language of dates and numbers where a page names none (Intl,
  // toLocaleString()): the interface's, the first of the requests'
  // Accept-Language, as Chrome does it. (ICU itself finds "en-US" on every
  // device: an app's environment has no LANG.)
  const std::string languages = venetium::AcceptLanguages();
  base::i18n::SetICUDefaultLocale(languages.substr(0, languages.find(',')));
  static base::NoDestructor<OrientationDelegate> orientation_delegate;
  ScreenOrientationProvider::SetDelegate(orientation_delegate.get());
  // The ad blocker: its lists (checked off this thread), and a throttle for
  // the frames they block.
  venetium::AdBlock::Get()->Load();
  ShellContentBrowserClient::Get()->set_create_throttles_for_navigation_callback(
      base::BindRepeating(&venetium::AddAdBlockThrottle));
  venetium::StartPasswords();
  // (The browser's window, shown at once.)
  [VIBrowserController sharedController];
  VIStartHeapReport();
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

void ShellPlatformDelegate::AskForCapture(
    Shell* shell,
    const url::Origin& site,
    ShellCaptureKinds kinds,
    base::OnceCallback<void(bool)> answer) {
  auto shared =
      std::make_shared<base::OnceCallback<void(bool)>>(std::move(answer));
  VIAskForCapture(
      base::SysUTF16ToNSString(url_formatter::FormatOriginForSecurityDisplay(
          site, url_formatter::SchemeDisplay::OMIT_CRYPTOGRAPHIC)),
      kinds.audio, kinds.video, ^(BOOL allowed) {
        std::move(*shared).Run(allowed);
      });
}

void ShellPlatformDelegate::AskSystemForCapture(
    ShellCaptureKinds kinds,
    base::OnceCallback<void(ShellCaptureKinds)> answer) {
  auto shared = std::make_shared<base::OnceCallback<void(ShellCaptureKinds)>>(
      std::move(answer));
  VIAskSystemForCapture(kinds.audio, kinds.video,
                        ^(BOOL microphone, BOOL camera) {
                          std::move(*shared).Run({static_cast<bool>(microphone),
                                                  static_cast<bool>(camera)});
                        });
}

void ShellPlatformDelegate::AskForLocation(
    Shell* shell,
    const url::Origin& site,
    base::OnceCallback<void(bool)> answer) {
  auto shared =
      std::make_shared<base::OnceCallback<void(bool)>>(std::move(answer));
  VIAskForLocation(
      base::SysUTF16ToNSString(url_formatter::FormatOriginForSecurityDisplay(
          site, url_formatter::SchemeDisplay::OMIT_CRYPTOGRAPHIC)),
      ^(BOOL allowed) {
        std::move(*shared).Run(allowed);
      });
}

void ShellPlatformDelegate::CaptureChanged(Shell* shell,
                                           ShellCaptureKinds in_use) {
  [[VIBrowserController sharedController] setCapturing:in_use.any()
                                              forShell:shell];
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
