// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Venetium's main(): content_shell's ContentAppMain (content/shell/app/
// shell_main.cc), with the switches that make the engine one process.
//
// iOS 5 has no BrowserEngineKit, with which Chromium for iOS launches its
// renderer, GPU and network processes; they run in the browser process as
// threads (--single-process, --in-process-gpu). Nor has it Metal, on which
// ANGLE draws on iOS: ANGLE draws on the device's OpenGL ES instead (its EAGL
// back end), which composites the frames and rasterizes the pages' tiles.

#include <CoreFoundation/CoreFoundation.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>

#include <string>
#include <vector>

#include "base/ios/old_processor.h"
#include "net/base/network_activity_monitor.h"
#include "venetium_ios/compat/giving_way.h"
#include "venetium_ios/shell/vi_crash_log.h"
#include "venetium_ios/shell/vi_programs_ahead.h"

extern "C" int ContentAppMain(int argc, const char** argv);

// How much less important than the page's a thread is for iOS before 8, by its
// class (compat/libsystem.c).
extern "C" int vi_thread_importance[4];

// The last of the code the linker's order file puts first
// (ReadHotCodeAhead(), below).
extern "C" __attribute__((noinline, used)) void vi_hot_code_end() {
  __asm__ volatile("");
}

namespace {

// Venetium's own files: its log, the screen's snapshots and the files that
// change how it runs (nogpu, jitless, nolowend). An app installed as an .ipa
// has a directory of its own (HOME), sandboxed: its Documents. One installed
// as a .deb is in /Applications, unsandboxed (which VideoToolbox's hardware
// decoder needs before iOS 8), and its HOME is the user's: Library/Venetium
// there.
std::string DocumentsDirectory(const char* executable, const char* home) {
  if (strncmp(executable, "/Applications/", strlen("/Applications/")) == 0) {
    std::string library = std::string(home) + "/Library/Venetium";
    mkdir(library.c_str(), 0755);
    return library;
  }
  return std::string(home) + "/Documents";
}

bool HasDocument(const std::string& documents, const char* name) {
  return access((documents + "/" + name).c_str(), F_OK) == 0;
}

// Where the app's caches are, or an empty string: Library/Caches of its own
// directory, or for one in /Applications the bundle's in the user's.
std::string CachesDirectory(const char* executable, const char* home) {
  std::string caches = std::string(home) + "/Library/Caches";
  if (strncmp(executable, "/Applications/", strlen("/Applications/")) != 0) {
    return caches;
  }
  CFStringRef bundle_id = CFBundleGetIdentifier(CFBundleGetMainBundle());
  char id[256] = {};
  if (!bundle_id ||
      !CFStringGetCString(bundle_id, id, sizeof(id), kCFStringEncodingUTF8)) {
    return std::string();
  }
  caches = caches + "/" + id;
  mkdir(caches.c_str(), 0755);
  return caches;
}

// The device's memory in MB (an iPad 4's 1 GB is 987), or 0.
uint64_t MemoryMB() {
  uint64_t memory = 0;
  size_t size = sizeof(memory);
  if (sysctlbyname("hw.memsize", &memory, &size, nullptr, 0) != 0) {
    return 0;
  }
  return memory / (1024 * 1024);
}

// A device of 256 MB (an iPad 1, an iPhone 3GS, an iPod touch 4).
bool HasLittleMemory() {
  const uint64_t memory = MemoryMB();
  return memory && memory <= 384;
}

// An iPad (hw.machine: "iPad2,2").
bool IsPad() {
  char machine[32] = {};
  size_t size = sizeof(machine) - 1;
  return sysctlbyname("hw.machine", machine, &size, nullptr, 0) == 0 &&
         strncmp(machine, "iPad", 4) == 0;
}

// iOS stops an app suspended in the background with a lock on a file outside
// an app's container (0xdead10cc), and all of an app's files are outside one
// in /Applications: OpenGL ES's shader cache too (Library/Caches/BUNDLE/
// com.apple.opengl/shaders.maps), which its driver keeps locked.
//
// Its locks are let go of as the app enters the background (content/gpu/
// in_process_gpu_thread_ios.mm), so the driver has its cache with |keep|: what
// it compiles for the hardware at the first draws of a run is 1.5 s of an
// iPhone 4's time, before the first picture of the first page. The cache lasts
// until the device's next start.
//
// Otherwise a file in the directory's place leaves the driver without a cache
// (shaders are compiled anew each start; Chromium's own caches stay).
void SetUpDriverShaderCache(const char* executable,
                            const std::string& caches,
                            bool keep) {
  if (caches.empty() ||
      strncmp(executable, "/Applications/", strlen("/Applications/")) != 0) {
    return;
  }
  std::string cache = caches + "/com.apple.opengl";
  struct stat info;
  const bool blocked =
      stat(cache.c_str(), &info) == 0 && S_ISREG(info.st_mode);
  if (keep) {
    if (blocked) {
      unlink(cache.c_str());
    }
    return;
  }
  if (blocked) {
    return;
  }
  if (DIR* dir = opendir(cache.c_str())) {
    while (dirent* entry = readdir(dir)) {
      if (strcmp(entry->d_name, ".") && strcmp(entry->d_name, "..")) {
        unlink((cache + "/" + entry->d_name).c_str());
      }
    }
    closedir(dir);
    rmdir(cache.c_str());
  }
  if (int fd = open(cache.c_str(), O_CREAT | O_WRONLY, 0644); fd >= 0) {
    close(fd);
  }
}

#if !defined(__LP64__)
// --- The graphics libraries' malloc zones -----------------------------------
//
// OpenGL ES's libraries allocate from malloc zones of their own: libGFXShared
// (GFXMallocZone), GPUSupport (GPUSupport_mallocZone) and the driver (an SGX
// 535's SGX535_glrPPIMGMallocZone and SGX535_glrIMGCompilerMallocZone). On
// an iPhone 4 the four hold 1 MB between them, and each reserves 9 MB of the
// address space for it: a zone's first region of small blocks is 8 MB, its
// first of tiny ones 1 MB, and with two cores a zone has two of each. That
// is 37 MB of the 704 a process has on an iPhone 4 with iOS 7, and more of
// the 512 that iOS 8 leaves on a device of two cores.
//
// So what these libraries ask malloc_create_zone() for is one zone that
// keeps nothing itself: it allocates from the process's malloc
// (PartitionAlloc's zone, the default, whose blocks are aligned to 16 bytes
// as the system's zones' are). Its blocks are the default zone's: free()
// and malloc_size() find them there. Only the three functions that
// make, name and destroy a zone are changed, and only in the graphics
// libraries: where their code calls them through a pointer in its data
// (every library's calls to another's go through one), the pointer is set
// to the functions here, as each library is loaded. The zone is never
// destroyed (the libraries make theirs once, for the process's life).
//
// nozone in Venetium's files leaves the libraries their own zones.

size_t GraphicsZoneSize(malloc_zone_t*, const void* ptr) {
  return malloc_size(ptr);
}

void* GraphicsZoneMalloc(malloc_zone_t*, size_t size) {
  return malloc(size);
}

void* GraphicsZoneCalloc(malloc_zone_t*, size_t count, size_t size) {
  return calloc(count, size);
}

void* GraphicsZoneValloc(malloc_zone_t*, size_t size) {
  return valloc(size);
}

void GraphicsZoneFree(malloc_zone_t*, void* ptr) {
  free(ptr);
}

void GraphicsZoneFreeDefiniteSize(malloc_zone_t*, void* ptr, size_t) {
  free(ptr);
}

void* GraphicsZoneRealloc(malloc_zone_t*, void* ptr, size_t size) {
  return realloc(ptr, size);
}

void* GraphicsZoneMemalign(malloc_zone_t*, size_t alignment, size_t size) {
  void* ptr = nullptr;
  if (posix_memalign(&ptr, alignment < sizeof(void*) ? sizeof(void*) : alignment,
                     size) != 0) {
    return nullptr;
  }
  return ptr;
}

void GraphicsZoneDestroy(malloc_zone_t*) {}

unsigned GraphicsZoneBatchMalloc(malloc_zone_t*,
                                 size_t size,
                                 void** results,
                                 unsigned count) {
  unsigned made = 0;
  for (; made < count; ++made) {
    results[made] = malloc(size);
    if (!results[made]) {
      break;
    }
  }
  return made;
}

void GraphicsZoneBatchFree(malloc_zone_t*, void** blocks, unsigned count) {
  for (unsigned i = 0; i < count; ++i) {
    free(blocks[i]);
  }
}

size_t GraphicsZonePressureRelief(malloc_zone_t*, size_t) {
  return 0;
}

// What malloc's tools ask a zone: nothing to tell, the blocks are another's.
kern_return_t GraphicsZoneEnumerator(task_t,
                                     void*,
                                     unsigned,
                                     vm_address_t,
                                     memory_reader_t,
                                     vm_range_recorder_t) {
  return KERN_SUCCESS;
}

size_t GraphicsZoneGoodSize(malloc_zone_t*, size_t size) {
  return (size + 15) & ~size_t{15};
}

boolean_t GraphicsZoneCheck(malloc_zone_t*) {
  return true;
}

void GraphicsZonePrint(malloc_zone_t*, boolean_t) {}
void GraphicsZoneLog(malloc_zone_t*, void*) {}
void GraphicsZoneForceLock(malloc_zone_t*) {}
void GraphicsZoneForceUnlock(malloc_zone_t*) {}

void GraphicsZoneStatistics(malloc_zone_t*, malloc_statistics_t* stats) {
  memset(stats, 0, sizeof(*stats));
}

boolean_t GraphicsZoneLocked(malloc_zone_t*) {
  return false;
}

malloc_introspection_t g_graphics_zone_introspection = {
    .enumerator = GraphicsZoneEnumerator,
    .good_size = GraphicsZoneGoodSize,
    .check = GraphicsZoneCheck,
    .print = GraphicsZonePrint,
    .log = GraphicsZoneLog,
    .force_lock = GraphicsZoneForceLock,
    .force_unlock = GraphicsZoneForceUnlock,
    .statistics = GraphicsZoneStatistics,
    .zone_locked = GraphicsZoneLocked,
};

malloc_zone_t g_graphics_zone = {
    .size = GraphicsZoneSize,
    .malloc = GraphicsZoneMalloc,
    .calloc = GraphicsZoneCalloc,
    .valloc = GraphicsZoneValloc,
    .free = GraphicsZoneFree,
    .realloc = GraphicsZoneRealloc,
    .destroy = GraphicsZoneDestroy,
    .zone_name = "VenetiumGraphics",
    .batch_malloc = GraphicsZoneBatchMalloc,
    .batch_free = GraphicsZoneBatchFree,
    .introspect = &g_graphics_zone_introspection,
    // (With memalign, free_definite_size and pressure_relief.)
    .version = 8,
    .memalign = GraphicsZoneMemalign,
    .free_definite_size = GraphicsZoneFreeDefiniteSize,
    .pressure_relief = GraphicsZonePressureRelief,
};

malloc_zone_t* GraphicsCreateZone(vm_size_t, unsigned) {
  return &g_graphics_zone;
}

void GraphicsDestroyZone(malloc_zone_t* zone) {
  if (zone != &g_graphics_zone) {
    malloc_destroy_zone(zone);
  }
}

// (malloc_set_zone_name() would copy the name into the zone and change its
// page's protection.)
void GraphicsSetZoneName(malloc_zone_t* zone, const char* name) {
  if (zone != &g_graphics_zone) {
    malloc_set_zone_name(zone, name);
  }
}

// Whether a word of this process's memory can be written (a shared library's
// data is inside the shared region's map, looked into).
bool IsWritable(void* word) {
  vm_address_t address = reinterpret_cast<vm_address_t>(word);
  natural_t depth = 0;
  for (;;) {
    vm_address_t start = address;
    vm_size_t size = 0;
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (vm_region_recurse_64(mach_task_self(), &start, &size, &depth,
                             reinterpret_cast<vm_region_recurse_info_t>(&info),
                             &count) != KERN_SUCCESS ||
        start > address) {
      return false;
    }
    if (info.is_submap) {
      ++depth;
      continue;
    }
    return (info.protection & VM_PROT_WRITE) != 0;
  }
}

bool IsGraphicsLibrary(const char* path) {
  return strstr(path, "/OpenGLES.framework/") ||
         strstr(path, "/GPUSupport.framework/") ||
         strstr(path, "GLDriver.bundle/");
}

// dyld's call for every library, those loaded already and each one loaded
// later (the driver is, with the first OpenGL ES context): the pointers
// through which a graphics library calls the three functions.
void UseGraphicsZoneIn(const struct mach_header* header, intptr_t slide) {
  Dl_info info;
  if (!dladdr(header, &info) || !info.dli_fname ||
      !IsGraphicsLibrary(info.dli_fname)) {
    return;
  }
  const struct segment_command* linkedit = nullptr;
  const struct symtab_command* symtab = nullptr;
  const struct dysymtab_command* dysymtab = nullptr;
  const struct load_command* command =
      reinterpret_cast<const struct load_command*>(header + 1);
  for (uint32_t i = 0; i < header->ncmds; ++i) {
    if (command->cmd == LC_SEGMENT) {
      const struct segment_command* segment =
          reinterpret_cast<const struct segment_command*>(command);
      if (strcmp(segment->segname, SEG_LINKEDIT) == 0) {
        linkedit = segment;
      }
    } else if (command->cmd == LC_SYMTAB) {
      symtab = reinterpret_cast<const struct symtab_command*>(command);
    } else if (command->cmd == LC_DYSYMTAB) {
      dysymtab = reinterpret_cast<const struct dysymtab_command*>(command);
    }
    command = reinterpret_cast<const struct load_command*>(
        reinterpret_cast<const char*>(command) + command->cmdsize);
  }
  if (!linkedit || !symtab || !dysymtab || !dysymtab->nindirectsyms) {
    return;
  }
  uintptr_t linkedit_base = slide + linkedit->vmaddr - linkedit->fileoff;
  const struct nlist* symbols =
      reinterpret_cast<const struct nlist*>(linkedit_base + symtab->symoff);
  const char* strings =
      reinterpret_cast<const char*>(linkedit_base + symtab->stroff);
  const uint32_t* indirect = reinterpret_cast<const uint32_t*>(
      linkedit_base + dysymtab->indirectsymoff);
  command = reinterpret_cast<const struct load_command*>(header + 1);
  for (uint32_t i = 0; i < header->ncmds; ++i) {
    const struct segment_command* segment =
        reinterpret_cast<const struct segment_command*>(command);
    command = reinterpret_cast<const struct load_command*>(
        reinterpret_cast<const char*>(command) + command->cmdsize);
    if (segment->cmd != LC_SEGMENT || strcmp(segment->segname, SEG_DATA) != 0) {
      continue;
    }
    const struct section* section =
        reinterpret_cast<const struct section*>(segment + 1);
    for (uint32_t j = 0; j < segment->nsects; ++j, ++section) {
      uint32_t type = section->flags & SECTION_TYPE;
      if (type != S_LAZY_SYMBOL_POINTERS &&
          type != S_NON_LAZY_SYMBOL_POINTERS) {
        continue;
      }
      void** pointers = reinterpret_cast<void**>(slide + section->addr);
      uint32_t count = section->size / sizeof(void*);
      for (uint32_t k = 0; k < count; ++k) {
        if (section->reserved1 + k >= dysymtab->nindirectsyms) {
          break;
        }
        uint32_t index = indirect[section->reserved1 + k];
        if ((index & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) ||
            index >= symtab->nsyms ||
            symbols[index].n_un.n_strx >= symtab->strsize) {
          continue;
        }
        const char* name = strings + symbols[index].n_un.n_strx;
        void* function = nullptr;
        if (strcmp(name, "_malloc_create_zone") == 0) {
          function = reinterpret_cast<void*>(&GraphicsCreateZone);
        } else if (strcmp(name, "_malloc_destroy_zone") == 0) {
          function = reinterpret_cast<void*>(&GraphicsDestroyZone);
        } else if (strcmp(name, "_malloc_set_zone_name") == 0) {
          function = reinterpret_cast<void*>(&GraphicsSetZoneName);
        }
        // (Written only where the page takes a write, as a library's data
        // does: a write to one that did not would end the process.)
        if (function && IsWritable(&pointers[k])) {
          pointers[k] = function;
        }
      }
    }
  }
}
#endif  // !defined(__LP64__)

// --- Whether the kernel runs code the process writes ------------------------
//
// V8's compilers write ARM code into pages that are writable and executable
// at once, which Apple's kernel does not give a process: asked for both, it
// makes the page writable only and says nothing (vm_map_enter and
// vm_map_protect drop the execute bit, but for the one region a process with
// the dynamic-codesigning entitlement maps with MAP_JIT), and the first
// compiled code that runs is a fault at its own address. A jailbreak's kernel
// patches take that out, but not every jailbreak's: an iPhone 4S with iOS
// 8.4.1 ended so five times, four of them in a regular expression's compiled
// code (SIGBUS, KERN_PROTECTION_FAILURE, the pc at the fault's address), and
// not once with the JIT turned off in the settings.
//
// So at the start a page is mapped as V8's are and code in it is run: where
// that fails, V8 gets --jitless, as from the settings. Each way runs in a
// child process of its own, given a deadline. 150.7871.222.4 ran them in the
// process itself, with the fault caught, and on that iPhone 4S a page made
// writable and executable by mprotect() did not fault once and for all: the
// instruction faulted again and again where it stood (some 45,000 page
// faults a second, no signal), the main thread never came back, and iOS
// ended the app for not starting in 20 s, at every start. A child that has
// not answered by the deadline is ended, and its way counts as code that
// does not run; the kernel's code signing may also end a child outright,
// which no handler catches.
//
// What else such a kernel lets a process do is tried then: the one region
// a process with the dynamic-codesigning entitlement may map writable and
// executable with MAP_JIT (Apple's kernel allows that much, and the
// jailbreaks of iOS 8 and later leave it so), and a page written first and
// made executable after. Where the region runs code, V8 puts all of its
// code there (--jit-region-mb: v8/src/heap/code-range.h); where it does
// not either, V8 interprets. That iPhone 4S's kernel ran the region. The
// answer is kept for the boot (the file codecheck in Venetium's
// documents), so a deadline is waited for once a boot, not at every start.

// How V8 may run the code it generates on this device's kernel.
enum class CodeMode {
  kAnywhere,   // In pages writable and executable at once: V8's own way.
  kJitRegion,  // Only in the one MAP_JIT region: --jit-region-mb.
  kNone,       // Not at all: --jitless.
};

// The MAP_JIT region's size: room for every isolate's code (a heavy site's
// main thread has some 10 to 20 MB), taken from the address space at once.
constexpr int kJitRegionMB = 64;

#if defined(__arm__)

#ifndef MAP_JIT
#define MAP_JIT 0x800
#endif

constexpr size_t kCodeProbeSize = 16384;

// What a way of mapping code came to.
enum CodeProbe {
  kCodeRuns = 0,
  kCodeRefused = 1,  // The mapping, or the change of its protection.
  kCodeFaults = 2,
  kCodeWrong = 3,     // It ran, and returned something else.
  kCodeRunsOnce = 10,  // MAP_JIT: one such region, no second.
};

sigjmp_buf g_code_probe_jump;

void CodeProbeFault(int) {
  siglongjmp(g_code_probe_jump, 1);
}

// ARM (not Thumb), as V8's code is: mov r0, #value; bx lr.
void WriteCode(void* memory, int value) {
  uint32_t* code = static_cast<uint32_t*>(memory);
  code[0] = 0xE3A00000u | static_cast<uint32_t>(value & 0xFF);
  code[1] = 0xE12FFF1Eu;
  sys_icache_invalidate(code, 8);
}

bool Runs(void* memory, int value) {
  return reinterpret_cast<int (*)()>(memory)() == value;
}

// As V8 maps a code page: writable and executable at once.
int MappedRwx() {
  void* memory = mmap(nullptr, kCodeProbeSize,
                      PROT_READ | PROT_WRITE | PROT_EXEC,
                      MAP_PRIVATE | MAP_ANON, -1, 0);
  if (memory == MAP_FAILED) {
    return kCodeRefused;
  }
  WriteCode(memory, 42);
  const int result = Runs(memory, 42) ? kCodeRuns : kCodeWrong;
  munmap(memory, kCodeProbeSize);
  return result;
}

// Or as it reserves one, and makes it so when it is used.
int MadeRwx() {
  void* memory = mmap(nullptr, kCodeProbeSize, PROT_NONE,
                      MAP_PRIVATE | MAP_ANON, -1, 0);
  if (memory == MAP_FAILED) {
    return kCodeRefused;
  }
  int result = kCodeRefused;
  if (mprotect(memory, kCodeProbeSize,
               PROT_READ | PROT_WRITE | PROT_EXEC) == 0) {
    WriteCode(memory, 43);
    result = Runs(memory, 43) ? kCodeRuns : kCodeWrong;
  }
  munmap(memory, kCodeProbeSize);
  return result;
}

// The region a process with the dynamic-codesigning entitlement may map
// writable and executable (which the .deb's binary is signed with), and
// whether there may be a second.
int MappedJit() {
  void* memory = mmap(nullptr, kCodeProbeSize,
                      PROT_READ | PROT_WRITE | PROT_EXEC,
                      MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
  if (memory == MAP_FAILED) {
    return kCodeRefused;
  }
  WriteCode(memory, 44);
  if (!Runs(memory, 44)) {
    return kCodeWrong;
  }
  void* second = mmap(nullptr, kCodeProbeSize,
                      PROT_READ | PROT_WRITE | PROT_EXEC,
                      MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
  return second == MAP_FAILED ? kCodeRunsOnce : kCodeRuns;
}

// A page written, then made executable; and again, as a JIT patches the code
// it made.
int WrittenThenExecutable() {
  void* memory = mmap(nullptr, kCodeProbeSize, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANON, -1, 0);
  if (memory == MAP_FAILED) {
    return kCodeRefused;
  }
  WriteCode(memory, 45);
  if (mprotect(memory, kCodeProbeSize, PROT_READ | PROT_EXEC) != 0) {
    return kCodeRefused;
  }
  if (!Runs(memory, 45)) {
    return kCodeWrong;
  }
  if (mprotect(memory, kCodeProbeSize, PROT_READ | PROT_WRITE) != 0) {
    return kCodeRefused;
  }
  WriteCode(memory, 46);
  if (mprotect(memory, kCodeProbeSize, PROT_READ | PROT_EXEC) != 0) {
    return kCodeRefused;
  }
  return Runs(memory, 46) ? kCodeRuns : kCodeWrong;
}

// |test|'s result, or kCodeFaults where it faulted (its page stays mapped
// then: 16 KB).
int WithoutFault(int (*test)()) {
  struct sigaction caught = {};
  caught.sa_handler = &CodeProbeFault;
  sigemptyset(&caught.sa_mask);
  struct sigaction bus = {};
  struct sigaction segv = {};
  struct sigaction ill = {};
  sigaction(SIGBUS, &caught, &bus);
  sigaction(SIGSEGV, &caught, &segv);
  sigaction(SIGILL, &caught, &ill);
  volatile int result = kCodeFaults;
  if (sigsetjmp(g_code_probe_jump, 1) == 0) {
    result = test();
  }
  sigaction(SIGBUS, &bus, nullptr);
  sigaction(SIGSEGV, &segv, nullptr);
  sigaction(SIGILL, &ill, nullptr);
  return result;
}

std::string CodeProbeWord(int result) {
  switch (result) {
    case kCodeRuns:
      return "runs";
    case kCodeRefused:
      return "refused";
    case kCodeFaults:
      return "faults";
    case kCodeWrong:
      return "runs wrong";
    case kCodeRunsOnce:
      return "runs, one region only";
  }
  return "exit " + std::to_string(result);
}

// A way of mapping code, tried in a child process (which an app's sandbox
// does not let it make: there the JIT is left as the settings have it).
struct CodeProbeChild {
  int (*test)() = nullptr;
  pid_t pid = -1;
  std::string result;  // Empty while it runs.
};

void StartCodeProbe(CodeProbeChild* child) {
  child->pid = fork();
  if (child->pid == 0) {
    // (Only if the parent is gone: it ends the child at the deadline.)
    alarm(10);
    _exit(WithoutFault(child->test));
  }
  if (child->pid < 0) {
    child->result = "no child process";
  }
}

std::string CodeProbeStatus(int status) {
  if (WIFSIGNALED(status)) {
    return "ended by signal " + std::to_string(WTERMSIG(status));
  }
  return CodeProbeWord(WEXITSTATUS(status));
}

// Whether |child| has ended (and its result is in), without waiting.
bool CodeProbeEnded(CodeProbeChild* child) {
  if (!child->result.empty()) {
    return true;
  }
  int status = 0;
  const pid_t ended = waitpid(child->pid, &status, WNOHANG);
  if (ended == child->pid) {
    child->result = CodeProbeStatus(status);
  } else if (ended < 0 && errno != EINTR) {
    child->result = "child lost";
  }
  return !child->result.empty();
}

// Waits for |children| up to |deadline_ms|; one that is still running then
// is ended, and its way "hangs".
void WaitForCodeProbes(const std::vector<CodeProbeChild*>& children,
                       int deadline_ms) {
  constexpr int kStepMs = 2;
  for (int waited_ms = 0;; waited_ms += kStepMs) {
    bool running = false;
    for (CodeProbeChild* child : children) {
      running |= !CodeProbeEnded(child);
    }
    if (!running || waited_ms >= deadline_ms) {
      break;
    }
    usleep(kStepMs * 1000);
  }
  for (CodeProbeChild* child : children) {
    if (!child->result.empty()) {
      continue;
    }
    kill(child->pid, SIGKILL);
    // (Reaped if it ends soon; a child the kernel would not let end is left,
    // not waited for.)
    for (int waited_ms = 0; waited_ms < 500 && !CodeProbeEnded(child);
         waited_ms += kStepMs) {
      usleep(kStepMs * 1000);
    }
    child->result = "hangs";
  }
}

// The boot's time (kern.boottime), which a kept answer must have: another
// boot may have the jailbreak's patches, or others.
long BootTime() {
  struct timeval boot = {};
  size_t size = sizeof(boot);
  if (sysctlbyname("kern.boottime", &boot, &size, nullptr, 0) != 0) {
    return 0;
  }
  return boot.tv_sec;
}

// The answer kept in |path| for this boot, if there is one: its mode and
// report. (A file of 150.7871.222.5, which kept no mode, is not one.)
bool KeptCodeCheck(const std::string& path,
                   long boot,
                   CodeMode* mode,
                   std::string* report) {
  FILE* file = fopen(path.c_str(), "r");
  if (!file) {
    return false;
  }
  char line[1024] = {};
  bool kept = false;
  if (fgets(line, sizeof(line), file) &&
      strtol(line, nullptr, 10) == boot && fgets(line, sizeof(line), file)) {
    const std::string word(line);
    const bool region = word == "region\n";
    if ((region || word == "none\n") && fgets(line, sizeof(line), file)) {
      std::string kept_report(line);
      while (!kept_report.empty() && kept_report.back() == '\n') {
        kept_report.pop_back();
      }
      *mode = region ? CodeMode::kJitRegion : CodeMode::kNone;
      *report = kept_report + " (found earlier since the device started)";
      kept = true;
    }
  }
  fclose(file);
  return kept;
}

// How V8 may run the code it generates; |report| is what was tried, where
// not as anywhere. |documents| keeps the answer for the boot (none if
// empty). |pretend| has it find that a page writable and executable at once
// does not run, on a device where it does (the file nocode in Venetium's
// documents: for trying the other ways where they are not needed).
CodeMode KernelCodeMode(const std::string& documents,
                        bool pretend,
                        std::string* report) {
  const std::string kept_path =
      documents.empty() ? std::string() : documents + "/codecheck";
  const long boot = BootTime();
  CodeMode kept_mode = CodeMode::kNone;
  if (!pretend && boot && !kept_path.empty() &&
      KeptCodeCheck(kept_path, boot, &kept_mode, report)) {
    return kept_mode;
  }
  // V8's ways first, and only they on a device whose kernel runs both (they
  // end in a few milliseconds there). The deadline is for a kernel that
  // would never answer: a child is quick even on an A4 at the start.
  CodeProbeChild mapped;
  mapped.test = &MappedRwx;
  CodeProbeChild made;
  made.test = &MadeRwx;
  StartCodeProbe(&mapped);
  StartCodeProbe(&made);
  WaitForCodeProbes({&mapped, &made}, 3000);
  if (mapped.result == "no child process" || made.result == "no child process") {
    return CodeMode::kAnywhere;
  }
  if (mapped.result == "runs" && made.result == "runs" && !pretend) {
    return CodeMode::kAnywhere;
  }
  CodeProbeChild jit;
  jit.test = &MappedJit;
  CodeProbeChild written;
  written.test = &WrittenThenExecutable;
  StartCodeProbe(&jit);
  StartCodeProbe(&written);
  WaitForCodeProbes({&jit, &written}, 1000);
  *report = "mapped rwx: " + mapped.result + "; made rwx: " + made.result +
            "; MAP_JIT: " + jit.result +
            "; written, then made executable: " + written.result;
  // ("runs", or "runs, one region only".)
  const CodeMode mode = jit.result.compare(0, 4, "runs") == 0
                            ? CodeMode::kJitRegion
                            : CodeMode::kNone;
  if (pretend) {
    *report += " (nocode)";
  } else if (boot && !kept_path.empty()) {
    if (FILE* file = fopen(kept_path.c_str(), "w")) {
      fprintf(file, "%ld\n%s\n%s\n", boot,
              mode == CodeMode::kJitRegion ? "region" : "none",
              report->c_str());
      fclose(file);
    }
  }
  return mode;
}

#else  // defined(__arm__)

CodeMode KernelCodeMode(const std::string& documents,
                        bool pretend,
                        std::string* report) {
  return CodeMode::kAnywhere;
}

#endif  // defined(__arm__)

// The code every page runs lies together at the start of the binary's
// __text, up to vi_hot_code_end() (the linker's order file has it there). It
// is read in one go as the app starts, not in some two thousand page faults,
// each a read of its own from the flash.
void ReadHotCodeAhead(const char* executable) {
#if !defined(__LP64__)
  extern const char text_start[] __asm("section$start$__TEXT$__text");
  const uintptr_t header = reinterpret_cast<uintptr_t>(_dyld_get_image_header(0));
  const uintptr_t start = reinterpret_cast<uintptr_t>(text_start);
  const uintptr_t end = reinterpret_cast<uintptr_t>(&vi_hot_code_end) & ~1u;
  // (Without an order file it is where its object file came.)
  constexpr uintptr_t kMostExpected = 16 << 20;
  if (header == 0 || end < start || end - start > kMostExpected) {
    return;
  }
  const int fd = open(executable, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    return;
  }
  // (__TEXT is the file from its start. The kernel reads on after this.)
  struct radvisory advice = {static_cast<off_t>(start - header),
                             static_cast<int>(end - start)};
  fcntl(fd, F_RDADVISE, &advice);
  close(fd);
#endif
}

}  // namespace

// Features that do nothing for a page here, but cost it time or memory:
//   MemoryCacheStrongReference: up to 15 MB of the files of pages left, kept
//     for one that may want them (off on Android too; the HTTP cache has
//     them);
//   NavigationPredictor: where every link of the page is and how large, told
//     after each layout to a predictor only Chrome has (1.2 % of the time an
//     iPad 2 took to show a long article of Wikipedia's);
//   PartitionAllocUseDenserDistribution: twice as many sizes of memory
//     blocks, each with pages of its own that are partly empty (off on 32-bit
//     Android too);
//   PrivacySandboxAdsAPIsM1Override to FencedFrames: Google's interfaces for
//     advertisers, which Safari and Firefox do not have (the browser telling
//     sites one's topics of interest, auctions of ads in JavaScript engines of
//     their own, a count of what ads sold): databases, and work for ads;
//   DIPS: a database of the sites used and when, to clear those that only
//     pass one on to others; without a block of third-party cookies, which
//     there is not, it clears nothing.
// And one that tells pages of 2 GB of memory where there are less: by what
// navigator.deviceMemory says (0.5 on an iPad 2), a page can choose what to
// load, and Google's do.
#define VI_DISABLED_FEATURES                            \
  "MemoryCacheStrongReference,NavigationPredictor,"     \
  "PartitionAllocUseDenserDistribution,"                \
  "PrivacySandboxAdsAPIsM1Override,Fledge,"             \
  "InterestGroupStorage,BrowsingTopics,"                \
  "SharedStorageAPI,ConversionMeasurement,"             \
  "PrivateAggregationApi,FencedFrames,DIPS,"            \
  "UpdatedDeviceMemoryLimitsFor2026"

// And features that Chromium has ready, but not on:
//   IgnoreMemoryPressureForSslClientSessionCache and
//   IgnoreQuicCryptoConfigMemoryPressure: what the servers a page uses gave
//     for the next connection to them stays when memory runs low, which it
//     does here every few minutes with a heavy page: some KB each, against
//     another round trip, a key exchange and the check of the certificates.
// The others Google has on in Chrome, on Android and the desktops alike. Builds
// that are not Google's take them from testing/variations, whose list for iOS
// lacks them only because Chrome there is WebKit:
//   EnableTLS13EarlyData: to a server known from before that takes it
//     (Google's, Cloudflare's, VK's) the request goes with the first packet,
//     one round trip sooner;
//   SpdyHeadersToHttpResponseUseBuilder: the headers of an HTTP/2 answer are
//     not written out as text only to be read again;
//   NetworkServicePerPriorityTaskQueues, NetTaskScheduler2: on the network's
//     thread, too, a style sheet or a script goes before a picture;
//   SQLitePersistentCookieStoreEarlyInit,
//   HttpCacheInitializeDiskCacheBackendEarly: the cookies and the cache are
//     opened as the app starts, not when the first page asks for them;
//   StreamlineRendererInit: a new tab's empty document without the parser;
//   DeferSpeculativeRFHCreation: a page's request is sent first, and what will
//     show the page is made while the server answers;
//   IgnoreDuplicateNavs: a second tap on a link within 3 s does not start the
//     same navigation again;
//   AsyncBeforeUnload: a page that may not ask whether to leave it does not
//     hold up the next one until its busy thread has run its handlers;
//   ProcessHtmlDataImmediately: HTML is parsed as it comes, not in a task of
//     its own behind the page's others;
//   AvoidUnnecessaryForcedLayoutMeasurements: the clock is not read twice each
//     time a script asks for a size;
//   ReduceSubresourceResponseStartedIPC: the browser is told of each file's
//     certificate only where one was let pass in spite of an error;
//   Canvas2DReclaimUnusedResources: a canvas not drawn to for 5 s gives its
//     spare buffers back;
//   V8MemoryPoolReleaseOnMallocFailures: V8's spare pages go before an
//     allocation fails, as those of 32-bit addresses do.
#define VI_ENABLED_FEATURES                                              \
  "IgnoreMemoryPressureForSslClientSessionCache,"                        \
  "IgnoreQuicCryptoConfigMemoryPressure,"                                \
  "EnableTLS13EarlyData,SpdyHeadersToHttpResponseUseBuilder,"            \
  "NetworkServicePerPriorityTaskQueues,"                                 \
  "NetTaskScheduler2:http_cache/true/http_cache_transaction/true,"       \
  "SQLitePersistentCookieStoreEarlyInit,"                                \
  "HttpCacheInitializeDiskCacheBackendEarly,"                            \
  "StreamlineRendererInit,"                                              \
  "DeferSpeculativeRFHCreation:create_speculative_rfh_delay_ms/1/"       \
  "create_speculative_rfh_filter_restore/true,"                          \
  "IgnoreDuplicateNavs:duplicate_nav_threshold/3s,AsyncBeforeUnload,"    \
  "ProcessHtmlDataImmediately:first/true/main/true/rest/true,"           \
  "AvoidUnnecessaryForcedLayoutMeasurements,"                            \
  "ReduceSubresourceResponseStartedIPC,"                                 \
  "Canvas2DReclaimUnusedResources,V8MemoryPoolReleaseOnMallocFailures"

int main(int argc, char** argv) {
  ReadHotCodeAhead(argv[0]);
  static const char* const kSwitches[] = {
      "--single-process",
      "--in-process-gpu",
      // The engine's log (and a failed CHECK's message) in Venetium's
      // documents, which iOS before 10 has no system log of an app's for:
      // its warnings and errors (all of it, the pages' consoles too, with
      // debug).
      "--enable-logging",
      // A page's media plays with its sound before the page is touched (as
      // Chrome lets a site the user watches media on: content_shell keeps no
      // such record, and YouTube's player, unmuting, was paused instead).
      "--autoplay-policy=no-user-gesture-required",
      // A 32-bit process's address space, which runs out before an iPad's
      // memory does (vi_platform_delegate.mm): a page's media buffered ahead
      // (and kept once played, until there is as much) up to Android Go's
      // limits, 30 MB of video and 4 of sound, not a desktop's 150 and 12.
      // (Half of it on 512 MB: below.)
      "--mse-video-buffer-size-limit-mb=30",
      "--mse-audio-buffer-size-limit-mb=4",
      // As on Android; of more, the page loses the oldest.
      "--max-active-webgl-contexts=8",
      // No LCD text (iOS draws none), so Blink composites a page's scrolling
      // boxes on a screen of scale 1 (an iPad 2's) too: else, to keep LCD
      // text, it scrolls them on the page's main thread, which a page's
      // JavaScript keeps busy for seconds on such a device, and a swipe went
      // unanswered (a phone's scale of 2 composites them anyway).
      "--disable-lcd-text",
      // (With the GPU's own to them, below: the last of a switch wins.)
      "--disable-features=" VI_DISABLED_FEATURES,
      "--enable-features=" VI_ENABLED_FEATURES,
  };
  // Less memory (but with nolowend in Venetium's documents, for comparing):
  static const char* const kLowMemorySwitches[] = {
      // Chromium's low-end mode, as on Android Go (which iOS never detects:
      // Android and ChromeOS do): an iPad 2's and an iPhone 4's 512 MB, and
      // a 32-bit address space. V8's young generation is small (and on
      // 256 MB V8 saves memory before all else), Skia's caches are halved
      // (48 MB of resources, 2 MB of glyphs), the raster's staging buffers
      // are a quarter, trivial 3D transforms make no layers.
      "--enable-low-end-device-mode",
      // (Not its 16-bit tiles for 512 MB: the tiles' memory is capped below
      // anyway, and they band gradients.)
      "--disable-rgba-4444-textures",
      // No back-forward cache: a page left would stay alive for Back (up to
      // six of them a tab), tens of MB each. Back loads it again, from the
      // HTTP cache.
      "--disable-back-forward-cache",
  };
  static const char* const kGpuSwitches[] = {
      "--use-gl=angle",
      "--use-angle=gles",
      // Skia's Ganesh on OpenGL ES (its Graphite needs Metal or Dawn).
      "--disable-skia-graphite",
      "--enable-gpu-rasterization",
      // Chromium's lists know no PowerVR SGX of an iPad's or iPhone's.
      "--ignore-gpu-blocklist",
      // Textures, not the IOSurfaces Chromium for Apple's systems otherwise
      // gives tiles, video frames and canvases, which ANGLE's OpenGL ES back
      // end cannot bind.
      "--disable-gpu-memory-buffer-compositor-resources",
      "--disable-gpu-memory-buffer-video-frames",
      // The tiles' memory and the GPU's cache of decoded images, which the
      // driver maps into the process: 48 MB (16 screens of an iPad 2's)
      // and 24, not a desktop's 512 and 192. (More on more memory, less
      // on 256 MB: below.)
      "--force-gpu-mem-available-mb=48",
      "--force-gpu-mem-discardable-limit-mb=24",
      // The shaders Skia writes, and ANGLE's translations of them, are kept
      // for the next start (GrShaderCache in the profile), up to 1 MB.
      ("--enable-features=" VI_ENABLED_FEATURES ","
       "ANGLEPerContextBlobCache"),
      "--gpu-disk-cache-size-kb=1024",
      // (FallbackToSWIfGLES3NotSupported: OpenGL ES 2.0 is all an SGX 5
      // has, which Chromium would otherwise draw in software for.
      // GpuPersistentCache: a database for these shaders, an error of which
      // ends the GPU's process on purpose, and that is the app's here.)
      ("--disable-features=" VI_DISABLED_FEATURES ","
       "CanvasResourceIsWebGPUCompatible,FallbackToSWIfGLES3NotSupported,"
       "GpuPersistentCache"),
  };
  static const char* const kSoftwareSwitches[] = {
      "--disable-gpu",
      "--disable-gpu-compositing",
  };
  std::vector<const char*> args(argv, argv + argc);
  for (const char* sw : kSwitches) {
    args.push_back(sw);
  }
  static std::string documents;
  static std::string log_file;
  static std::string web_fonts;
  if (const char* home = getenv("HOME")) {
    documents = DocumentsDirectory(argv[0], home);
    const std::string caches = CachesDirectory(argv[0], home);
    // (Seen to go well on iOS 6 and 7 only: an app ended in the background is
    // worse than one that starts later. A file in Venetium's documents turns
    // it: nodrivercache there, drivercache on the others.)
    const bool seen = kCFCoreFoundationVersionNumber >= 793.00 &&
                      kCFCoreFoundationVersionNumber < 1140.1;
    const bool keeps = seen ? !HasDocument(documents, "nodrivercache")
                            : HasDocument(documents, "drivercache");
    SetUpDriverShaderCache(argv[0], caches, keeps);
    // (Where the driver keeps nothing, nothing can be made ahead. An app that is
    // not in /Applications has its files, and the driver's, in a container.)
    if ((keeps || strncmp(argv[0], "/Applications/", 14) != 0) &&
        !caches.empty() && !HasDocument(documents, "nogpu")) {
      venetium::MakeProgramsAhead(caches + "/GL Programs");
    }
    // Pages' fonts, unpacked and checked once, are used mapped from files
    // (Blink's KeptWebFonts; "Clear browsing data" removes them with the
    // cache).
    if (!caches.empty()) {
      web_fonts = "--kept-web-fonts=" + caches + "/Web Fonts";
      args.push_back(web_fonts.c_str());
    }
    // (For the platform delegate's snapshots.)
    setenv("VI_DOCUMENTS", documents.c_str(), 1);
    // (The last three runs' logs are kept: after a crash, what led to it is
    // there though the app was opened again since, where the next start
    // would have written over it.)
    rename((documents + "/venetium.previous-2.log").c_str(),
           (documents + "/venetium.previous-3.log").c_str());
    rename((documents + "/venetium.previous.log").c_str(),
           (documents + "/venetium.previous-2.log").c_str());
    rename((documents + "/venetium.log").c_str(),
           (documents + "/venetium.previous.log").c_str());
    log_file = "--log-file=" + documents + "/venetium.log";
    args.push_back(log_file.c_str());
    // (A crash is written into it.)
    VICatchCrashes(documents.c_str());
  }
#if !defined(__LP64__)
  // The graphics libraries' zones, before any of them makes one.
  if (documents.empty() || !HasDocument(documents, "nozone")) {
    _dyld_register_func_for_add_image(&UseGraphicsZoneIn);
  }
#endif
  // debug: the whole log, and the platform delegate's checks of the threads
  // and snapshots of the screen at start (vi_platform_delegate.mm), which cost
  // a playing video frames. (SIGUSR1's stacks and snapshot are there always.)
  if (!documents.empty() && HasDocument(documents, "debug")) {
    setenv("VI_DEBUG", "1", 1);
    args.push_back("--log-level=0");
  } else {
    args.push_back("--log-level=1");
  }
  // On 256 MB: the GPU's memory is the device's, wired (iOS takes none of it
  // back), and the wired memory, the kernel's with it, was 68 MB when iOS
  // ended the app at 113 MB of its own (an iPad 1 on bing.com, then
  // YouTube). The tiles get a third as much and 16 bits a pixel (low-end
  // mode's own choice), the decoded images' cache a third.
  const bool little_memory = HasLittleMemory();
  // What Android gives a device of 512 MB: half a minute of 4 Mbit/s, two
  // minutes of what YouTube sends an iPad 2's screen. Of that a minute on
  // 256 MB, where iOS ends the app at some 100 MB of its own.
  if (little_memory) {
    args.push_back("--mse-video-buffer-size-limit-mb=8");
    args.push_back("--mse-audio-buffer-size-limit-mb=1");
  } else if (MemoryMB() < 768) {
    args.push_back("--mse-video-buffer-size-limit-mb=15");
    args.push_back("--mse-audio-buffer-size-limit-mb=2");
  }
  if (documents.empty() || !HasDocument(documents, "nolowend")) {
    for (const char* sw : kLowMemorySwitches) {
      if (little_memory &&
          strcmp(sw, "--disable-rgba-4444-textures") == 0) {
        continue;
      }
      args.push_back(sw);
    }
  }
  // nogpu draws in software, as before ANGLE had OpenGL ES.
  if (!documents.empty() && HasDocument(documents, "nogpu")) {
    for (const char* sw : kSoftwareSwitches) {
      args.push_back(sw);
    }
  } else {
    for (const char* sw : kGpuSwitches) {
      args.push_back(sw);
    }
    // (The last of a switch wins.)
    //
    // A device of 1 GB may have a screen of four times an iPad 2's pixels
    // (an iPad 3's and 4's 2048x1536, 12.5 MB a layer's worth of tiles;
    // an iPhone 6 Plus draws 1242x2208): 48 MB is four of its screens,
    // and an iPad 4's log had "tile memory limits exceeded, some content
    // may not draw" 484 times in three minutes. So twice as much there
    // (about what Chrome for Android gives 1 GB), three times on 2 GB and
    // more (an iPad Pro's 2732x2048).
    const uint64_t memory = MemoryMB();
    if (little_memory) {
      args.push_back("--force-gpu-mem-available-mb=16");
      args.push_back("--force-gpu-mem-discardable-limit-mb=8");
    } else if (memory >= 1536) {
      args.push_back("--force-gpu-mem-available-mb=144");
      args.push_back("--force-gpu-mem-discardable-limit-mb=72");
    } else if (memory >= 768) {
      args.push_back("--force-gpu-mem-available-mb=96");
      args.push_back("--force-gpu-mem-discardable-limit-mb=48");
    }
  }
  // A phone's video gone fullscreen turns the interface to the video's shape
  // (Blink's lock of the orientation, as Chrome for Android has it; the
  // platform delegate turns the interface).
  if (!IsPad()) {
    args.push_back("--enable-blink-features=VideoFullscreenOrientationLock");
  }
  // V8 compiles JavaScript to ARM code where the kernel runs code a process
  // writes (a jailbroken device's, with the patches for it: above), into
  // its one MAP_JIT region where the kernel runs code only there, and
  // interprets it instead where it runs none, or with jitless in
  // Venetium's documents (the settings' switch). The platform delegate logs
  // what was found; where there is no JIT at all, the settings show the
  // switch off.
  static std::string code_report;
  const CodeMode code_mode = KernelCodeMode(
      documents, !documents.empty() && HasDocument(documents, "nocode"),
      &code_report);
  if (code_mode == CodeMode::kNone) {
    setenv("VI_NO_JIT", code_report.c_str(), 1);
  } else if (code_mode == CodeMode::kJitRegion) {
    setenv("VI_JIT_REGION", code_report.c_str(), 1);
  }
  // (One --js-flags: of two, the last would win.)
  static std::string js_flags;
  if (code_mode == CodeMode::kNone ||
      (!documents.empty() && HasDocument(documents, "jitless"))) {
    js_flags = "--js-flags=--jitless";
  } else if (code_mode == CodeMode::kJitRegion) {
    js_flags = "--js-flags=--jit-region-mb=" + std::to_string(kJitRegionMB);
  }
  if (!js_flags.empty()) {
    args.push_back(js_flags.c_str());
  }
  // On iOS 7 a VPN's program has the processor only while nobody else wants
  // it: while requests are under way, the page lets it work. (After every so
  // many milliseconds, for how many at most, until it did nothing for how
  // many; 0: never.)
  int give_way[3] = {0, 60, 8};
  if (kCFCoreFoundationVersionNumber >= 800 &&
      kCFCoreFoundationVersionNumber < 1129) {
    give_way[0] = 10;
  }
  // flags: more switches, one a line (as chrome://flags' would be), after
  // these (the last of a switch wins), for trying them on a device.
  static std::vector<std::string> extra_switches;
  if (!documents.empty()) {
    if (FILE* file = fopen((documents + "/flags").c_str(), "r")) {
      char line[1024];
      while (fgets(line, sizeof(line), file)) {
        std::string sw(line);
        while (!sw.empty() && (sw.back() == '\n' || sw.back() == '\r' ||
                               sw.back() == ' ')) {
          sw.pop_back();
        }
        if (sw.rfind("--", 0) == 0) {
          extra_switches.push_back(sw);
        }
        // (0,0,0,0: all threads equal.)
        sscanf(sw.c_str(), "--vi-thread-importance=%d,%d,%d,%d",
               &vi_thread_importance[0], &vi_thread_importance[1],
               &vi_thread_importance[2], &vi_thread_importance[3]);
        sscanf(sw.c_str(), "--vi-give-way=%d,%d,%d", &give_way[0],
               &give_way[1], &give_way[2]);
      }
      fclose(file);
    }
  }
  bool quic = false;
  for (const std::string& sw : extra_switches) {
    args.push_back(sw.c_str());
    quic |= sw == "--enable-quic";
  }
  // Over QUIC (HTTP/3: Google's servers, Cloudflare's) the browser does the
  // transport's work itself: each packet of some 1300 bytes is a system call,
  // a decryption, a search for its stream and a share of an acknowledgement
  // to send. Over TCP the kernel does it, and TLS hands on 16 KB at a time.
  // What QUIC saves, a round trip for each new connection, is less than what
  // that takes these processors at a page's load; and where a network lets no
  // QUIC through, it is tried in vain.
  const base::ios::OldProcessor processor = base::ios::GetOldProcessor();
  if (!quic && (processor == base::ios::OldProcessor::kA4 ||
                processor == base::ios::OldProcessor::kA5)) {
    args.push_back("--disable-quic");
  }
  if (give_way[0] > 0) {
    net::activity_monitor::SetRequestsObserver(&vi_requests_under_way);
    vi_start_giving_way(give_way[0], give_way[1], give_way[2],
                        &net::activity_monitor::GetBytesReceived);
  }
  // content_shell's first window, blank (not google.com): the browser keeps
  // it hidden, and the tabs open windows of their own (vi_browser.h).
  args.push_back("about:blank");
  args.push_back(nullptr);
  return ContentAppMain(static_cast<int>(args.size()) - 1, args.data());
}
