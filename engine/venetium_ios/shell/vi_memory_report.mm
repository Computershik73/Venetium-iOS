// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Who holds the process's memory (vi_memory_report.h).

#include "venetium_ios/shell/vi_memory_report.h"

#include <mach-o/dyld.h>
#include <stdint.h>
#include <stdio.h>

#include <iterator>
#include <memory>
#include <optional>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/sampling_heap_profiler/sampling_heap_profiler.h"
#include "services/resource_coordinator/public/cpp/memory_instrumentation/memory_instrumentation.h"

namespace {

constexpr char kHeapReport[] = "vi-heap-report";

// The accounts asked for, by the names their keepers give them. One that has
// others below it (v8/main/heap, partition_alloc/partitions...) is not asked
// for where the parts say more.
const char* const kOwners[] = {
    "malloc",
    "malloc/partitions/allocator/thread_cache",
    "malloc/partitions/allocator/scheduler_loop_quarantine",
    "partition_alloc/partitions/buffer",
    "partition_alloc/partitions/array_buffer",
    "partition_alloc/partitions/fast_malloc",
    "partition_alloc/partitions/layout",
    "v8/main/heap/new_space",
    "v8/main/heap/old_space",
    "v8/main/heap/trusted_space",
    "v8/main/heap/code_space",
    "v8/main/heap/large_object_space",
    "v8/main/heap/new_large_object_space",
    "v8/main/heap/trusted_large_object_space",
    "v8/main/heap/code_large_object_space",
    "v8/main/heap/read_only_space",
    "v8/main/malloc",
    "v8/main/global_handles",
    "v8/workers",
    "v8/utility",
    "blink_gc/main/heap",
    "blink_gc/workers",
    "web_cache/Image_resources",
    "web_cache/Script_resources",
    "web_cache/CSS stylesheet_resources",
    "web_cache/Font_resources",
    "web_cache/Code_cache",
    "web_cache/Other_resources",
    "font_caches/font_platform_data_cache",
    "font_caches/shape_caches",
    "parkable_strings",
    "parkable_images",
    "canvas",
    "cc/tile_memory",
    "cc/image_memory",
    "discardable",
    "skia/sk_glyph_cache",
    "skia/sk_resource_cache",
    "skia/gpu_resources",
    "gpu/gl/textures",
    "gpu/gl/buffers",
    "gpu/gl/renderbuffers",
    "gpu/transfer_buffer_memory",
    "gpu/transfer_cache",
    "gpu/discardable_cache",
    "gpu/mapped_memory",
    "gpu/shared_images",
    "gpu/shader_cache",
    "media/webmediaplayer",
    "mojo",
    "net",
    "site_storage",
    "sqlite",
    "leveldatabase",
};

void LogOwners(
    memory_instrumentation::mojom::RequestOutcome outcome,
    std::unique_ptr<memory_instrumentation::GlobalMemoryDump> dump) {
  if (!dump) {
    LOG(WARNING) << "vi: no memory accounts";
    return;
  }
  for (const auto& process : dump->process_dumps()) {
    std::ostringstream text;
    for (const char* owner : kOwners) {
      std::optional<uint64_t> size = process.GetMetric(owner, "size");
      if (!size) {
        size = process.GetMetric(owner, "total_size");
      }
      if (!size || *size < 1024) {
        continue;
      }
      text << "\n  " << owner << ": " << *size / 1024 << " KB";
      // (Of a heap: how much of it is objects, where its keeper says.)
      if (const std::optional<uint64_t> objects =
              process.GetMetric(owner, "allocated_objects_size")) {
        text << ", objects " << *objects / 1024;
      }
      // (Of what a page's scripts and pictures were loaded as: how much of it
      // was written out for want of use, blink::DiskDataAllocator's file.)
      if (const std::optional<uint64_t> parked =
              process.GetMetric(owner, "on_disk_size");
          parked && *parked) {
        text << ", " << *parked / 1024 << " on the disk";
      }
    }
    LOG(WARNING) << "vi: memory by owner:" << text.str();
  }
}

// Where the code is loaded, then an allocation a line: the bytes it stands
// for (itself and those not noted before it), its own size, its stack.
void WriteHeap(const std::string& path) {
  const std::vector<base::SamplingHeapProfiler::Sample> samples =
      base::SamplingHeapProfiler::Get()->GetSamples(0);
  FILE* file = fopen(path.c_str(), "w");
  if (!file) {
    return;
  }
  fprintf(file, "load 0x%lx\n",
          static_cast<unsigned long>(
              reinterpret_cast<uintptr_t>(_dyld_get_image_header(0))));
  size_t total = 0;
  for (const base::SamplingHeapProfiler::Sample& sample : samples) {
    total += sample.total;
    fprintf(file, "%lu %lu", static_cast<unsigned long>(sample.total),
            static_cast<unsigned long>(sample.size));
    for (const void* address : sample.stack) {
      fprintf(file, " %lx",
              static_cast<unsigned long>(
                  reinterpret_cast<uintptr_t>(address)));
    }
    fputc('\n', file);
  }
  fclose(file);
  LOG(WARNING) << "vi: heap report " << path << ": " << samples.size()
               << " allocations for " << total / 1024 << " KB";
}

bool WantsHeapReport() {
  return base::CommandLine::ForCurrentProcess()->HasSwitch(kHeapReport);
}

}  // namespace

void VIStartHeapReport() {
  if (!WantsHeapReport()) {
    return;
  }
  base::SamplingHeapProfiler* profiler = base::SamplingHeapProfiler::Get();
  profiler->SetSamplingInterval(32 * 1024);
  profiler->Start();
}

void VIReportMemory(const std::string& heap_file) {
  if (WantsHeapReport()) {
    WriteHeap(heap_file);
  }
  memory_instrumentation::MemoryInstrumentation* instrumentation =
      memory_instrumentation::MemoryInstrumentation::GetInstance();
  if (!instrumentation) {
    return;
  }
  instrumentation->RequestGlobalDump(
      std::vector<std::string>(std::begin(kOwners), std::end(kOwners)),
      base::BindOnce(&LogOwners));
}
