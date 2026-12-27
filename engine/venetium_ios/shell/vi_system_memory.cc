// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_system_memory.h"

#if !defined(__LP64__)
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include <algorithm>
#include <array>

#include "base/containers/span.h"
#include "base/ios/device_memory.h"

#pragma clang diagnostic ignored "-Wunsafe-buffer-usage"

#ifndef MAP_JIT
#define MAP_JIT 0x0800
#endif
#endif  // !defined(__LP64__)

namespace venetium {

#if !defined(__LP64__)
namespace {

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
  if (posix_memalign(&ptr,
                     alignment < sizeof(void*) ? sizeof(void*) : alignment,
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

// --- The zones made before main()
// ---------------------------------------------
//
// The system's default zone (of the frameworks' objects: CoreFoundation keeps
// the zone that was the default as it was loaded) and libGFXShared's are there
// before main(), and on two cores a zone has two regions of small blocks, 8 MB
// of addresses each, and two of tiny ones: on an iPad 2 with iOS 6 the two
// zones held 38 MB of addresses for 3 MB of blocks, of the 460 a page finds
// free.
//
// So from the start of main() on these zones make no block of their own any
// more: their functions are others, which ask the process's malloc (as the
// graphics libraries' zone does), and the pages of their regions in which no
// block is are given back. The blocks that are there already stay for good,
// freed or not (some hundred KB): the system's code never again touches a
// region, which it would take to be whole. Only large blocks, which malloc maps
// one by one, are its as before.

// Larger blocks than this the system's malloc maps one by one, on every iOS
// (above 15 KB on less than 1 GB of memory).
constexpr size_t kLargestInRegion = 127 * 1024;

// The process's own zone (PartitionAlloc's).
malloc_zone_t* g_own_zone = nullptr;

// What a zone's functions were.
struct FormerZone {
  malloc_zone_t* zone = nullptr;
  malloc_zone_t functions = {};
  vm_prot_t protection = VM_PROT_NONE;
};
constinit std::array<FormerZone, 12> g_former_zones;
size_t g_former_zone_count = 0;

// A region of tiny blocks (1 MB) or of small ones (8 MB), and which of its
// pages stay.
constexpr size_t kTinyRegion = 1024 * 1024;
constexpr size_t kSmallRegion = 8 * 1024 * 1024;
constexpr size_t kPage = 4096;
struct Region {
  vm_address_t begin = 0;
  size_t size = 0;
  std::array<uint8_t, kSmallRegion / kPage / 8> stays = {};

  void Keep(vm_address_t from, vm_address_t to) {
    for (size_t page = (from - begin) / kPage;
         page * kPage < to - begin && page * kPage < size; ++page) {
      stays[page / 8] |= 1 << (page % 8);
    }
  }
  bool Stays(size_t page) const { return stays[page / 8] >> (page % 8) & 1; }
};
constinit std::array<Region, 16> g_regions;
size_t g_region_count = 0;
bool g_regions_understood = true;
size_t g_given_back = 0;

const malloc_zone_t& Former(malloc_zone_t* zone) {
  for (size_t i = 0; i < g_former_zone_count; ++i) {
    if (g_former_zones[i].zone == zone) {
      return g_former_zones[i].functions;
    }
  }
  abort();
}

const Region* RegionOf(const void* block) {
  const vm_address_t address = reinterpret_cast<vm_address_t>(block);
  for (size_t i = 0; i < g_region_count; ++i) {
    if (address - g_regions[i].begin < g_regions[i].size) {
      return &g_regions[i];
    }
  }
  return nullptr;
}

// Whether it is a block of a region from before main(). (The pages given back
// may be anybody's since.)
bool IsOldBlock(const void* block) {
  const Region* region = RegionOf(block);
  return region &&
         region->Stays((reinterpret_cast<vm_address_t>(block) - region->begin) /
                       kPage);
}

bool IsOwn(const void* block) {
  return g_own_zone->size(g_own_zone, block) != 0;
}

// (A block made since is this zone's too: the Objective-C runtime and SQLite
// ask the zone that made a block, not malloc_size(), and divide by the answer.)
size_t FormerZoneSize(malloc_zone_t* zone, const void* block) {
  if (!IsOldBlock(block)) {
    const size_t size = g_own_zone->size(g_own_zone, block);
    if (size || RegionOf(block)) {
      return size;
    }
  }
  return Former(zone).size(zone, block);
}

void* FormerZoneMalloc(malloc_zone_t* zone, size_t size) {
  return size > kLargestInRegion ? Former(zone).malloc(zone, size)
                                 : g_own_zone->malloc(g_own_zone, size);
}

void* FormerZoneCalloc(malloc_zone_t* zone, size_t count, size_t size) {
  size_t total;
  return __builtin_mul_overflow(count, size, &total) || total > kLargestInRegion
             ? Former(zone).calloc(zone, count, size)
             : g_own_zone->calloc(g_own_zone, count, size);
}

void FormerZoneFree(malloc_zone_t* zone, void* block) {
  if (!block || IsOldBlock(block)) {
    return;
  }
  if (IsOwn(block)) {
    g_own_zone->free(g_own_zone, block);
  } else {
    Former(zone).free(zone, block);
  }
}

void FormerZoneFreeDefiniteSize(malloc_zone_t* zone, void* block, size_t) {
  FormerZoneFree(zone, block);
}

void* FormerZoneRealloc(malloc_zone_t* zone, void* block, size_t size) {
  size = std::max<size_t>(size, 1);
  if (block && !IsOldBlock(block)) {
    const bool own = IsOwn(block);
    if (own && size <= kLargestInRegion) {
      return g_own_zone->realloc(g_own_zone, block, size);
    }
    if (!own && size > kLargestInRegion) {
      return Former(zone).realloc(zone, block, size);
    }
  }
  void* moved = FormerZoneMalloc(zone, size);
  if (moved && block) {
    memcpy(moved, block, std::min(size, malloc_size(block)));
    FormerZoneFree(zone, block);
  }
  return moved;
}

void* FormerZoneMemalign(malloc_zone_t* zone, size_t alignment, size_t size) {
  return size > kLargestInRegion ? Former(zone).memalign(zone, alignment, size)
                                 : GraphicsZoneMemalign(zone, alignment, size);
}

unsigned FormerZoneBatchMalloc(malloc_zone_t* zone,
                               size_t size,
                               void** results,
                               unsigned count) {
  unsigned made = 0;
  while (made < count && (results[made] = FormerZoneMalloc(zone, size))) {
    ++made;
  }
  return made;
}

void FormerZoneBatchFree(malloc_zone_t* zone, void** blocks, unsigned count) {
  for (unsigned i = 0; i < count; ++i) {
    FormerZoneFree(zone, blocks[i]);
  }
}

// The enumerator's word of a zone's regions, and then of the blocks in them.
void TakeRegion(task_t,
                void*,
                unsigned type,
                vm_range_t* ranges,
                unsigned count) {
  if (type != MALLOC_PTR_REGION_RANGE_TYPE) {
    return;
  }
  for (unsigned i = 0; i < count; ++i) {
    // (The blocks' part of it: a bit less than all.)
    const vm_range_t& blocks = ranges[i];
    const size_t size = blocks.size > kTinyRegion ? kSmallRegion : kTinyRegion;
    if (blocks.address % size || blocks.size >= size ||
        blocks.size < size / 16 * 15 || g_region_count == g_regions.size()) {
      g_regions_understood = false;
      return;
    }
    Region& region = g_regions[g_region_count++];
    region.begin = blocks.address;
    region.size = size;
    // What is behind the blocks says which of them are free.
    region.Keep(blocks.address + blocks.size, blocks.address + size);
  }
}

void KeepBlocks(task_t,
                void*,
                unsigned type,
                vm_range_t* ranges,
                unsigned count) {
  if (!(type & MALLOC_PTR_IN_USE_RANGE_TYPE)) {
    return;
  }
  for (unsigned i = 0; i < count; ++i) {
    for (size_t k = 0; k < g_region_count; ++k) {
      Region& region = g_regions[k];
      if (ranges[i].address - region.begin < region.size) {
        region.Keep(ranges[i].address, ranges[i].address + ranges[i].size);
      }
    }
  }
}

vm_prot_t ProtectionOf(malloc_zone_t* zone) {
  vm_address_t address = reinterpret_cast<vm_address_t>(zone);
  vm_size_t size = 0;
  vm_region_basic_info_data_64_t info;
  mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
  mach_port_t object = MACH_PORT_NULL;
  return vm_region_64(mach_task_self(), &address, &size,
                      VM_REGION_BASIC_INFO_64,
                      reinterpret_cast<vm_region_info_t>(&info), &count,
                      &object) == KERN_SUCCESS
             ? info.protection
             : VM_PROT_NONE;
}

bool SetProtection(malloc_zone_t* zone, vm_prot_t protection) {
  return vm_protect(mach_task_self(), reinterpret_cast<vm_address_t>(zone),
                    sizeof(*zone), false, protection) == KERN_SUCCESS;
}

// Where a library's code is.
struct Code {
  uintptr_t begin = 0;
  uintptr_t end = 0;

  bool Has(uintptr_t address) const {
    return address >= begin && address < end;
  }
};

// The process's other threads stand still while this is there. (Tweaks of a
// jailbroken device may have begun some before main().)
class OthersStopped {
 public:
  OthersStopped() {
    if (task_threads(mach_task_self(), &threads_, &count_) != KERN_SUCCESS) {
      count_ = 0;
      return;
    }
    known_ = true;
    for (mach_msg_type_number_t i = 0; i < count_; ++i) {
      if (threads_[i] != self_ && thread_suspend(threads_[i]) != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), threads_[i]);
        threads_[i] = MACH_PORT_NULL;
      }
    }
  }
  OthersStopped(const OthersStopped&) = delete;
  OthersStopped& operator=(const OthersStopped&) = delete;
  ~OthersStopped() {
    for (mach_msg_type_number_t i = 0; i < count_; ++i) {
      if (threads_[i] == MACH_PORT_NULL) {
        continue;
      }
      if (threads_[i] != self_) {
        thread_resume(threads_[i]);
      }
      mach_port_deallocate(mach_task_self(), threads_[i]);
    }
    if (known_) {
      vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads_),
                    count_ * sizeof(*threads_));
    }
    mach_port_deallocate(mach_task_self(), self_);
  }

  // Whether none of them is at work in the library that has malloc. (One that
  // waits in the kernel for something else may well have been sent there by
  // that library, which on iOS 5 and 6 is libpthread too.)
  bool AreOutside(const Code& malloc_library,
                  const Code& kernel_library) const {
    if (!known_) {
      return false;
    }
    for (mach_msg_type_number_t i = 0; i < count_; ++i) {
      if (threads_[i] == MACH_PORT_NULL || threads_[i] == self_) {
        continue;
      }
      arm_thread_state_t state;
      mach_msg_type_number_t size = ARM_THREAD_STATE_COUNT;
      if (thread_get_state(threads_[i], ARM_THREAD_STATE,
                           reinterpret_cast<thread_state_t>(&state),
                           &size) != KERN_SUCCESS ||
          malloc_library.Has(state.__pc) ||
          (malloc_library.Has(state.__lr) && !kernel_library.Has(state.__pc))) {
        return false;
      }
    }
    return true;
  }

 private:
  const mach_port_t self_ = mach_thread_self();
  thread_act_array_t threads_ = nullptr;
  mach_msg_type_number_t count_ = 0;
  bool known_ = false;
};

Code CodeOfLibraryWith(const void* function) {
  Dl_info info;
  if (!dladdr(function, &info) || !info.dli_fbase) {
    return Code();
  }
  const struct mach_header* header =
      static_cast<const struct mach_header*>(info.dli_fbase);
  const struct load_command* command =
      reinterpret_cast<const struct load_command*>(header + 1);
  for (uint32_t i = 0; i < header->ncmds; ++i) {
    const struct segment_command* segment =
        reinterpret_cast<const struct segment_command*>(command);
    if (segment->cmd == LC_SEGMENT && strcmp(segment->segname, SEG_TEXT) == 0) {
      const uintptr_t begin = reinterpret_cast<uintptr_t>(header);
      return {.begin = begin, .end = begin + segment->vmsize};
    }
    command = reinterpret_cast<const struct load_command*>(
        reinterpret_cast<const char*>(command) + command->cmdsize);
  }
  return Code();
}

// Has the zones' functions replaced and their free pages given back, if nobody
// is at work in them. (Nothing here takes a lock that a thread standing still
// may have: neither malloc's nor dyld's.)
bool TakeZones(malloc_zone_t* purgeable_zone,
               const Code& malloc_library,
               const Code& kernel_library) {
  OthersStopped others;
  if (!others.AreOutside(malloc_library, kernel_library)) {
    return false;
  }
  g_region_count = 0;
  g_regions_understood = true;
  g_regions = {};
  for (size_t i = 0; i < g_former_zone_count; ++i) {
    malloc_zone_t* zone = g_former_zones[i].zone;
    if (zone->introspect->zone_locked && zone->introspect->zone_locked(zone)) {
      return false;
    }
    if (zone != purgeable_zone &&
        zone->introspect->enumerator(mach_task_self(), nullptr,
                                     MALLOC_PTR_REGION_RANGE_TYPE,
                                     reinterpret_cast<vm_address_t>(zone),
                                     nullptr, &TakeRegion) != KERN_SUCCESS) {
      g_regions_understood = false;
    }
  }
  // Before anything is changed: which pages have blocks.
  for (size_t i = 0; i < g_former_zone_count; ++i) {
    malloc_zone_t* zone = g_former_zones[i].zone;
    if (zone != purgeable_zone &&
        zone->introspect->enumerator(mach_task_self(), nullptr,
                                     MALLOC_PTR_IN_USE_RANGE_TYPE,
                                     reinterpret_cast<vm_address_t>(zone),
                                     nullptr, &KeepBlocks) != KERN_SUCCESS) {
      g_regions_understood = false;
    }
  }
  if (!g_regions_understood) {
    g_region_count = 0;
    g_former_zone_count = 0;
    return true;
  }
  // (All of them or none: the purgeable zone's smaller blocks are the default
  // zone's. A zone's functions are on a page that is read only.)
  for (size_t i = 0; i < g_former_zone_count; ++i) {
    if (g_former_zones[i].protection == VM_PROT_NONE ||
        !SetProtection(g_former_zones[i].zone, VM_PROT_READ | VM_PROT_WRITE)) {
      g_region_count = 0;
      g_former_zone_count = 0;
      return true;
    }
  }
  for (size_t i = 0; i < g_former_zone_count; ++i) {
    malloc_zone_t* zone = g_former_zones[i].zone;
    zone->size = FormerZoneSize;
    zone->malloc = FormerZoneMalloc;
    zone->calloc = FormerZoneCalloc;
    // (valloc's blocks are mapped one by one, whatever their size.)
    zone->free = FormerZoneFree;
    zone->realloc = FormerZoneRealloc;
    zone->destroy = GraphicsZoneDestroy;
    zone->batch_malloc = FormerZoneBatchMalloc;
    zone->batch_free = FormerZoneBatchFree;
    if (zone->version >= 5 && zone->memalign) {
      zone->memalign = FormerZoneMemalign;
    }
    if (zone->version >= 6 && zone->free_definite_size) {
      zone->free_definite_size = FormerZoneFreeDefiniteSize;
    }
    if (zone->version >= 8 && zone->pressure_relief) {
      zone->pressure_relief = GraphicsZonePressureRelief;
    }
    SetProtection(zone, g_former_zones[i].protection);
  }
  for (size_t i = 0; i < g_region_count; ++i) {
    const Region& region = g_regions[i];
    const size_t pages = region.size / kPage;
    for (size_t page = 0; page < pages;) {
      size_t end = page;
      while (end < pages && !region.Stays(end)) {
        ++end;
      }
      if (end > page &&
          vm_deallocate(mach_task_self(), region.begin + page * kPage,
                        (end - page) * kPage) == KERN_SUCCESS) {
        g_given_back += (end - page) * kPage;
      }
      page = std::max(end, page + 1);
    }
  }
  return true;
}

void EmptyFormerZones() {
  g_own_zone = malloc_default_zone();
  const char* own_name = malloc_get_zone_name(g_own_zone);
  vm_address_t* zones = nullptr;
  unsigned zone_count = 0;
  if (!own_name || strcmp(own_name, "PartitionAlloc") != 0 ||
      vm_page_size != kPage ||
      malloc_get_all_zones(mach_task_self(), nullptr, &zones, &zone_count) !=
          KERN_SUCCESS) {
    return;
  }
  // The system's own kind of zone: that of the default one, and the purgeable
  // one, which has it make its smaller blocks.
  malloc_zone_t* system_zone = nullptr;
  for (unsigned i = 0; i < zone_count; ++i) {
    malloc_zone_t* zone = reinterpret_cast<malloc_zone_t*>(zones[i]);
    const char* name = zone ? malloc_get_zone_name(zone) : nullptr;
    if (name && strcmp(name, "DefaultMallocZone") == 0) {
      system_zone = zone;
    }
  }
  if (!system_zone || !system_zone->introspect ||
      !system_zone->introspect->enumerator) {
    return;
  }
  malloc_zone_t* const purgeable_zone = malloc_default_purgeable_zone();
  for (unsigned i = 0; i < zone_count; ++i) {
    malloc_zone_t* zone = reinterpret_cast<malloc_zone_t*>(zones[i]);
    if (!zone ||
        (zone->malloc != system_zone->malloc && zone != purgeable_zone)) {
      continue;
    }
    if (g_former_zone_count == g_former_zones.size() || !zone->introspect) {
      g_former_zone_count = 0;
      return;
    }
    FormerZone& former = g_former_zones[g_former_zone_count++];
    former.zone = zone;
    former.functions = *zone;
    former.protection = ProtectionOf(zone);
  }
  // (A few looks for a moment in which nobody is in malloc: mostly the first.)
  const Code malloc_library =
      CodeOfLibraryWith(reinterpret_cast<const void*>(system_zone->malloc));
  const Code kernel_library =
      CodeOfLibraryWith(reinterpret_cast<const void*>(&mach_msg));
  for (int i = 0; malloc_library.end && kernel_library.end && i < 50; ++i) {
    if (TakeZones(purgeable_zone, malloc_library, kernel_library)) {
      return;
    }
    usleep(500);
  }
  g_region_count = 0;
  g_former_zone_count = 0;
}

// --- JavaScriptCore's room for compiled code
// ----------------------------------
//
// iOS 5's and 6's text fields are WebKit's: with the first one in use (the
// address bar's) its JavaScript engine is set up, which reserves 16 MB of
// addresses for the code it compiles, as this app may have pages it writes run.
// No script of anybody's ever runs in it here. Refused it, as every app without
// that right is, the engine does without a compiler.

constexpr size_t kLeastRoomForCode = 1024 * 1024;

void* MapWithoutRoomForCode(void* address,
                            size_t size,
                            int protection,
                            int flags,
                            int fd,
                            off_t offset) {
  if ((flags & MAP_JIT) && size >= kLeastRoomForCode) {
    errno = EPERM;
    return MAP_FAILED;
  }
  return mmap(address, size, protection, flags, fd, offset);
}

bool IsGraphicsLibrary(const char* path) {
  return strstr(path, "/OpenGLES.framework/") ||
         strstr(path, "/GPUSupport.framework/") ||
         strstr(path, "GLDriver.bundle/");
}

struct Replacement {
  const char* name;
  void* function;
};

// The pointers in a library's data through which it calls these functions of
// others are set to ours.
void SetPointersIn(const struct mach_header* header,
                   intptr_t slide,
                   base::span<const Replacement> replacements) {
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
        for (const Replacement& replacement : replacements) {
          if (strcmp(name, replacement.name) == 0) {
            function = replacement.function;
          }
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

// dyld's call for every library, those loaded already and each one loaded later
// (the driver is, with the first OpenGL ES context).
void ChangeLibrary(const struct mach_header* header, intptr_t slide) {
  Dl_info info;
  if (!dladdr(header, &info) || !info.dli_fname) {
    return;
  }
  if (IsGraphicsLibrary(info.dli_fname)) {
    static const Replacement kZone[] = {
        {"_malloc_create_zone", reinterpret_cast<void*>(&GraphicsCreateZone)},
        {"_malloc_destroy_zone", reinterpret_cast<void*>(&GraphicsDestroyZone)},
        {"_malloc_set_zone_name",
         reinterpret_cast<void*>(&GraphicsSetZoneName)},
    };
    SetPointersIn(header, slide, kZone);
  } else if (strstr(info.dli_fname, "/JavaScriptCore.framework/")) {
    static const Replacement kMap[] = {
        {"_mmap", reinterpret_cast<void*>(&MapWithoutRoomForCode)},
    };
    SetPointersIn(header, slide, kMap);
  }
}

// --- Whether it is done ------------------------------------------------------

// The build's number (LC_UUID), as 32 digits.
std::array<char, 33> BuildNumber() {
  std::array<char, 33> number = {};
  const struct mach_header* header =
      reinterpret_cast<const struct mach_header*>(_dyld_get_image_header(0));
  const struct load_command* command =
      reinterpret_cast<const struct load_command*>(header + 1);
  for (uint32_t i = 0; i < header->ncmds; ++i) {
    if (command->cmd == LC_UUID) {
      const uint8_t* uuid =
          reinterpret_cast<const struct uuid_command*>(command)->uuid;
      for (size_t k = 0; k < 16; ++k) {
        snprintf(&number[2 * k], 3, "%02x", uuid[k]);
      }
    }
    command = reinterpret_cast<const struct load_command*>(
        reinterpret_cast<const char*>(command) + command->cmdsize);
  }
  return number;
}

// The file that says how the last starts went: the build, how many tries did
// not come through, and whether the last start was one ("try") or did without
// ("rest"). There is none while all is well.
std::array<char, 1024> g_tries_path = {};

bool WriteTries(const char* build, int failed, const char* last) {
  const int fd = open(g_tries_path.data(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0) {
    return false;
  }
  std::array<char, 64> line = {};
  const int length =
      snprintf(line.data(), line.size(), "%s %d %s\n", build, failed, last);
  const bool written = write(fd, line.data(), length) == length;
  close(fd);
  return written;
}

bool IsToBeTried(const char* documents) {
  std::array<char, 1024> path = {};
  if (!*documents) {
    return true;
  }
  snprintf(path.data(), path.size(), "%s/nozone", documents);
  if (access(path.data(), F_OK) == 0) {
    return false;
  }
  snprintf(g_tries_path.data(), g_tries_path.size(), "%s/zones", documents);
  const std::array<char, 33> build = BuildNumber();
  std::array<char, 65> line = {};
  const int fd = open(g_tries_path.data(), O_RDONLY);
  if (fd >= 0) {
    if (read(fd, line.data(), line.size() - 1) < 0) {
      line[0] = 0;
    }
    close(fd);
  }
  std::array<char, 65> of_build = {};
  std::array<char, 65> last = {};
  int failed = 0;
  if (sscanf(line.data(), "%64s %d %64s", of_build.data(), &failed,
             last.data()) != 3 ||
      strcmp(of_build.data(), build.data()) != 0) {
    failed = 0;
  } else if (strcmp(last.data(), "try") == 0) {
    WriteTries(build.data(), failed + 1, "rest");
    return false;
  } else if (failed > 1) {
    return false;
  }
  // (Without the file a start that fails could not be told: rather not then.)
  return WriteTries(build.data(), failed, "try");
}

bool g_is_try = false;
bool g_is_needed = true;

}  // namespace
#endif  // !defined(__LP64__)

void SaveSystemsAddresses(const char* documents) {
#if !defined(__LP64__)
  // (With 2 GB of addresses there is no call for it.)
  g_is_needed = !base::ios::HasManyAddresses();
  g_is_try = g_is_needed && IsToBeTried(documents);
  if (!g_is_try) {
    return;
  }
  EmptyFormerZones();
  // (Before any graphics library makes a zone.)
  _dyld_register_func_for_add_image(&ChangeLibrary);
#endif
}

void SystemsAddressesCameThrough() {
#if !defined(__LP64__)
  if (g_is_try && g_tries_path[0]) {
    unlink(g_tries_path.data());
  }
#endif
}

bool AreSystemsAddressesSaved() {
#if !defined(__LP64__)
  return g_is_try;
#else
  return false;
#endif
}

bool AreSystemsAddressesNeeded() {
#if !defined(__LP64__)
  return g_is_needed;
#else
  return false;
#endif
}

int SystemsMallocGivenBackKB() {
#if !defined(__LP64__)
  return static_cast<int>(g_given_back / 1024);
#else
  return 0;
#endif
}

}  // namespace venetium
