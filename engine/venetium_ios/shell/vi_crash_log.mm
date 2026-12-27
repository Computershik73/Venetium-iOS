// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/shell/vi_crash_log.h"

#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <time.h>
#include <unistd.h>

#include <atomic>
#include <string>
#include <vector>

#include "base/logging.h"
#include "base/strings/sys_string_conversions.h"

namespace {

constexpr int kSignals[] = {SIGSEGV, SIGBUS,  SIGILL, SIGTRAP,
                            SIGFPE,  SIGABRT, SIGSYS};

// The record of a crash until the next start has read it, and after; this
// run's log and the last one's; and the file that is there while the app is in
// front.
char g_new_record[1024];
char g_last_record[1024];
char g_log[1024];
char g_last_log[1024];
char g_in_front[1024];

// The run's last figures (VISetFigures), in a file that is mapped: what is
// written there the kernel has, whatever becomes of the process. And those of
// the run before.
constexpr size_t kFiguresSize = 512;
char* g_figures = nullptr;
char g_last_figures[kFiguresSize];

// "Venetium 150.7871.222.13 (UUID), iPad2,1, iOS 10B329".
char g_about[256];

// 0 until VICatchCrashes().
pid_t g_process = 0;
time_t g_started = 0;

NSUncaughtExceptionHandler* g_next_exception_handler = nullptr;

// --- What the handler writes with: no malloc, no stdio, no Objective-C, any of
// which the crash may have left locked or broken. ------------------------------

char g_text[2048];
size_t g_length = 0;
int g_files[2] = {-1, -1};
// Two places kept for them: a process that has as many files open as it may
// could else not write why it ends.
int g_kept_places[2] = {-1, -1};

void OpenFiles() {
  if (g_files[0] >= 0 || g_files[1] >= 0) {
    return;
  }
  for (int& place : g_kept_places) {
    if (place >= 0) {
      close(place);
      place = -1;
    }
  }
  g_files[0] = open(g_new_record, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  g_files[1] = open(g_log, O_WRONLY | O_CREAT | O_APPEND, 0644);
}

// (At the end of every line: the next one may be the last.)
void Flush() {
  for (int file : g_files) {
    if (file >= 0 && write(file, g_text, g_length) < 0) {
      // Nothing to be done about it.
    }
  }
  g_length = 0;
}

void Put(const char* text) {
  for (; *text; ++text) {
    if (g_length == sizeof(g_text)) {
      Flush();
    }
    g_text[g_length++] = *text;
  }
}

void PutHex(uintptr_t value) {
  char digits[2 * sizeof(value) + 1];
  char* at = digits + sizeof(digits) - 1;
  *at = 0;
  do {
    *--at = "0123456789abcdef"[value & 15];
    value >>= 4;
  } while (value);
  Put("0x");
  Put(at);
}

void PutNumber(long value) {
  char digits[24];
  char* at = digits + sizeof(digits) - 1;
  *at = 0;
  unsigned long rest = value < 0 ? 0ul - value : value;
  do {
    *--at = '0' + rest % 10;
    rest /= 10;
  } while (rest);
  if (value < 0) {
    *--at = '-';
  }
  Put(at);
}

void EndLine() {
  Put("\n");
  Flush();
}

// The process's own memory, wherever the address came from.
bool ReadMemory(uintptr_t address, void* to, size_t size) {
  vm_size_t read = size;
  return vm_read_overwrite(mach_task_self(), address, size,
                           reinterpret_cast<vm_address_t>(to),
                           &read) == KERN_SUCCESS &&
         read == size;
}

#if defined(__LP64__)
using MachHeader = mach_header_64;
using SegmentCommand = segment_command_64;
constexpr uint32_t kSegment = LC_SEGMENT_64;
#else
using MachHeader = mach_header;
using SegmentCommand = segment_command;
constexpr uint32_t kSegment = LC_SEGMENT;
#endif

// The load command of |header|'s for which |matches|, or null.
template <typename Matches>
const load_command* FindCommand(const mach_header* header, Matches matches) {
  const char* at = reinterpret_cast<const char*>(header) + sizeof(MachHeader);
  for (uint32_t i = 0; i < header->ncmds; ++i) {
    const load_command* command = reinterpret_cast<const load_command*>(at);
    if (matches(command)) {
      return command;
    }
    at += command->cmdsize;
  }
  return nullptr;
}

const char* LastPart(const char* path) {
  const char* slash = strrchr(path, '/');
  return slash ? slash + 1 : path;
}

// The image |address| is in the code of, or -1. (dyld's own functions: they
// take no lock.)
int ImageOf(uintptr_t address) {
  const uint32_t count = _dyld_image_count();
  for (uint32_t i = 0; i < count; ++i) {
    const mach_header* header = _dyld_get_image_header(i);
    const uintptr_t start = reinterpret_cast<uintptr_t>(header);
    if (!header || address < start) {
      continue;
    }
    const load_command* text =
        FindCommand(header, [](const load_command* command) {
          return command->cmd == kSegment &&
                 strncmp(reinterpret_cast<const SegmentCommand*>(command)
                             ->segname,
                         SEG_TEXT, 16) == 0;
        });
    if (text && address - start <
                    reinterpret_cast<const SegmentCommand*>(text)->vmsize) {
      return i;
    }
  }
  return -1;
}

// "UIKit+0x1234", which says the same on every device of that iOS, or the
// address itself where no image is (compiled JavaScript, or nothing at all).
void PutCode(uintptr_t address) {
#if defined(__arm__)
  address &= ~uintptr_t{1};  // (Thumb's bit.)
#endif
  Put(" ");
  const int image = ImageOf(address);
  const char* path = image < 0 ? nullptr : _dyld_get_image_name(image);
  if (!path) {
    PutHex(address);
    return;
  }
  Put(LastPart(path));
  Put("+");
  PutHex(address - reinterpret_cast<uintptr_t>(_dyld_get_image_header(image)));
}

// What |value| points to if that is text: the name of the message a crash in
// objc_msgSend was sending.
void PutTextAt(uintptr_t value) {
  constexpr uintptr_t kPage = 4096;
  char text[96];
  // (The page after it may not be there to read.)
  size_t size = kPage - value % kPage;
  if (size > sizeof(text)) {
    size = sizeof(text);
  }
  if (value < kPage || !ReadMemory(value, text, size)) {
    return;
  }
  size_t length = 0;
  while (length < size && text[length] >= ' ' && text[length] < 127) {
    ++length;
  }
  if (length < 3 || (length < size && text[length] != 0)) {
    return;
  }
  text[length == size ? length - 1 : length] = 0;
  Put("vi: the message: ");
  Put(text);
  EndLine();
}

const char* SignalName(int number) {
  switch (number) {
    case SIGSEGV:
      return "SIGSEGV";
    case SIGBUS:
      return "SIGBUS";
    case SIGILL:
      return "SIGILL";
    case SIGTRAP:
      return "SIGTRAP";
    case SIGFPE:
      return "SIGFPE";
    case SIGABRT:
      return "SIGABRT";
    case SIGSYS:
      return "SIGSYS";
  }
  return "a signal";
}

struct Registers {
#if defined(__arm__)
  static constexpr int kCount = 13;
#else
  static constexpr int kCount = 29;
#endif
  uintptr_t general[kCount];
  uintptr_t fp;
  uintptr_t sp;
  uintptr_t lr;
  uintptr_t pc;
  uintptr_t fault;
};

Registers RegistersOf(const ucontext_t* context) {
  Registers registers = {};
  const auto& state = context->uc_mcontext->__ss;
#if defined(__arm__)
  memcpy(registers.general, state.__r, sizeof(registers.general));
  registers.fp = state.__r[7];
#else
  memcpy(registers.general, state.__x, sizeof(registers.general));
  registers.fp = state.__fp;
#endif
  registers.sp = state.__sp;
  registers.lr = state.__lr;
  registers.pc = state.__pc;
  registers.fault = context->uc_mcontext->__es.__far;
  return registers;
}

void WriteCrash(int number, const siginfo_t* info, const ucontext_t* context) {
  OpenFiles();
  // (Not on a line begun by another thread.)
  Put("\nvi: the app crashed: ");
  Put(SignalName(number));
  Put(", code ");
  PutNumber(info ? info->si_code : 0);
  Put(", address ");
  PutHex(info ? reinterpret_cast<uintptr_t>(info->si_addr) : 0);
  Put(pthread_main_np() ? ", in the main thread" : ", in another thread");
  Put(", ");
  PutNumber(time(nullptr) - g_started);
  Put(" s after the start");
  EndLine();
  Put("vi: ");
  Put(g_about);
  EndLine();
  if (context && context->uc_mcontext) {
    const Registers registers = RegistersOf(context);
    Put("vi: registers:");
    for (int i = 0; i < Registers::kCount; ++i) {
      Put(" ");
      PutHex(registers.general[i]);
    }
    Put(", sp ");
    PutHex(registers.sp);
    Put(", fault address ");
    PutHex(registers.fault);
    EndLine();
    Put("vi: crashed at");
    PutCode(registers.pc);
    Put(" from");
    PutCode(registers.lr);
    EndLine();
    // (The handler has a stack of its own: base's ThreadFunc gives every thread
    // one, for when the thread's has run out.)
    const uintptr_t top =
        reinterpret_cast<uintptr_t>(pthread_get_stackaddr_np(pthread_self()));
    const uintptr_t size = pthread_get_stacksize_np(pthread_self());
    if (registers.sp < top) {
      constexpr uintptr_t kNearTheEnd = 64 * 1024;
      Put("vi: of its stack's ");
      PutNumber(size / 1024);
      Put(" KB ");
      PutNumber((top - registers.sp) / 1024);
      Put(" are used");
      if (registers.fault - (top - size - kNearTheEnd) <
          kNearTheEnd + 4 * 1024) {
        Put(": it has run out");
      }
      EndLine();
    }
    // Apple's frames: {the caller's frame, the return address}.
    Put("vi: frames:");
    uintptr_t frame = registers.fp;
    for (int i = 0; i < 64 && frame && frame % sizeof(uintptr_t) == 0; ++i) {
      uintptr_t record[2];
      if (!ReadMemory(frame, record, sizeof(record)) || !record[1]) {
        break;
      }
      PutCode(record[1]);
      if (record[0] <= frame) {
        break;
      }
      frame = record[0];
    }
    EndLine();
    // (Only there: elsewhere it might be anything of the user's. The second
    // argument, or the third of one that returns a structure.)
    const int image = ImageOf(registers.pc);
    const char* path = image < 0 ? nullptr : _dyld_get_image_name(image);
    if (path && strncmp(LastPart(path), "libobjc", 7) == 0) {
      PutTextAt(registers.general[1]);
      PutTextAt(registers.general[2]);
    }
  }
  task_basic_info_data_t basic = {};
  mach_msg_type_number_t count = TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_BASIC_INFO,
                reinterpret_cast<task_info_t>(&basic),
                &count) == KERN_SUCCESS) {
    Put("vi: MB resident: ");
    PutNumber(basic.resident_size / (1024 * 1024));
    Put(", virtual: ");
    PutNumber(basic.virtual_size / (1024 * 1024));
    EndLine();
  }
  // (Last, as it takes the lock of the threads' list.)
  char name[64] = "";
  pthread_getname_np(pthread_self(), name, sizeof(name));
  Put("vi: the thread's name: ");
  Put(name);
  EndLine();
}

void GiveSignalsBack() {
  struct sigaction action = {};
  action.sa_handler = SIG_DFL;
  sigemptyset(&action.sa_mask);
  for (int number : kSignals) {
    sigaction(number, &action, nullptr);
  }
}

void OnSignal(int number, siginfo_t* info, void* context) {
  static std::atomic<pthread_t> crashed{nullptr};
  // (A child process, in which vi_main.cc tries what the kernel lets run.)
  if (getpid() != g_process) {
    GiveSignalsBack();
    return;
  }
  pthread_t first = nullptr;
  if (!crashed.compare_exchange_strong(first, pthread_self())) {
    if (first == pthread_self()) {
      GiveSignalsBack();
      return;
    }
    // Another thread's crash, while the first is being written down.
    for (;;) {
      sleep(1);
    }
  }
  // (Whatever hangs here, the app does not.)
  alarm(10);
  WriteCrash(number, info, static_cast<const ucontext_t*>(context));
  GiveSignalsBack();
  // Back at the instruction that faulted, it faults again, now for the system.
  // What was sent (abort()'s) does not come again by itself.
  if (number == SIGABRT || !info || info->si_code <= 0 ||
      info->si_code == SI_USER) {
    raise(number);
  }
}

// (An exception nobody catches; abort() and its signal follow.)
void OnException(NSException* exception) {
  OpenFiles();
  Put("\nvi: an exception ends the app: ");
  Put(exception.name.UTF8String ?: "?");
  Put(": ");
  Put(exception.reason.UTF8String ?: "?");
  EndLine();
  Put("vi: thrown from:");
  for (NSNumber* address in exception.callStackReturnAddresses) {
    PutCode(address.unsignedLongValue);
  }
  EndLine();
  if (g_next_exception_handler) {
    g_next_exception_handler(exception);
  }
}

void CatchSignals() {
  struct sigaction action = {};
  action.sa_sigaction = &OnSignal;
  action.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigfillset(&action.sa_mask);
  for (int number : kSignals) {
    sigaction(number, &action, nullptr);
  }
}

// --- The next start -----------------------------------------------------------

// (Latin-1 reads any bytes.)
NSString* TextOf(NSData* data) {
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
             ?: [[NSString alloc] initWithData:data
                                      encoding:NSISOLatin1StringEncoding]
             ?: @"";
}

// A line of another's, in the log: told from the log's own by its mark, without
// the spaces that made a table of it, and not without end.
void LogLine(NSString* line) {
  constexpr NSUInteger kLongest = 600;
  NSMutableArray* words = [NSMutableArray array];
  for (NSString* word in
       [line componentsSeparatedByCharactersInSet:
                 [NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
    if (word.length) {
      [words addObject:word];
    }
  }
  NSString* text = [words componentsJoinedByString:@" "];
  if (text.length > kLongest) {
    text = [text substringToIndex:kLongest];
  }
  if (text.length) {
    LOG(ERROR) << "vi: | " << base::SysNSStringToUTF8(text);
  }
}

// The end of the last run's log.
void LogEndOfLastLog() {
  constexpr unsigned long long kBytes = 8 * 1024;
  constexpr NSUInteger kLines = 40;
  NSFileHandle* file = [NSFileHandle
      fileHandleForReadingAtPath:[NSString stringWithUTF8String:g_last_log]];
  if (!file) {
    return;
  }
  const unsigned long long size = [file seekToEndOfFile];
  const bool cut = size > kBytes;
  [file seekToFileOffset:cut ? size - kBytes : 0];
  NSArray* lines =
      [TextOf([file readDataToEndOfFile]) componentsSeparatedByString:@"\n"];
  [file closeFile];
  const NSUInteger first =
      MAX(cut ? 1u : 0u, lines.count > kLines ? lines.count - kLines : 0u);
  LOG(ERROR) << "vi: its log's end:";
  for (NSUInteger i = first; i < lines.count; ++i) {
    LogLine([lines objectAtIndex:i]);
  }
}

// Of iOS's report of a crash: what it was, and where.
void LogCrashReport(NSString* report) {
  NSArray* const telling = @[
    @"Exception", @"Termination", @"Triggered by", @"Crashed Thread",
    @"Highlighted", @"Reason", @"Elapsed"
  ];
  int more = 0;
  for (NSString* line in [report componentsSeparatedByString:@"\n"]) {
    if (more > 0) {
      more = line.length ? more - 1 : 0;
      LogLine(line);
      continue;
    }
    for (NSString* beginning in telling) {
      if ([line hasPrefix:beginning]) {
        LogLine(line);
        break;
      }
    }
    if ([line hasPrefix:@"Thread "] && [line hasSuffix:@"Crashed:"]) {
      LogLine(line);
      more = 30;
    } else if ([line hasPrefix:@"Application Specific"]) {
      more = 3;
    }
  }
}

// Of iOS's list of who had the memory when it was short: Venetium's part. (The
// other apps in it are nobody's business.)
void LogMemoryReport(NSString* report) {
  // From iOS 9 on, an object of JSON for each process.
  const NSRange name = [report rangeOfString:@"\"name\" : \"Venetium\""];
  if (name.location != NSNotFound) {
    const NSRange begin = [report rangeOfString:@"{"
                                        options:NSBackwardsSearch
                                          range:NSMakeRange(0, name.location)];
    const NSRange end =
        [report rangeOfString:@"}"
                      options:0
                        range:NSMakeRange(NSMaxRange(name),
                                          report.length - NSMaxRange(name))];
    if (begin.location != NSNotFound && end.location != NSNotFound) {
      LogLine([report
          substringWithRange:NSMakeRange(begin.location,
                                         NSMaxRange(end) - begin.location)]);
    }
  }
  // Before, a line.
  for (NSString* line in [report componentsSeparatedByString:@"\n"]) {
    if ((name.location == NSNotFound &&
         [line rangeOfString:@"Venetium"].location != NSNotFound) ||
        [line rangeOfString:@"\"largestProcess\" : \"Venetium\""].location !=
            NSNotFound ||
        [line hasPrefix:@"Free "] || [line hasPrefix:@"Wired "]) {
      LogLine(line);
    }
  }
}

// When iOS wrote the last of its reports that is in a log already.
NSString* const kReportsLoggedKey = @"VISystemReportsLogged";

// What iOS itself wrote of Venetium since the last report that was logged; and
// of the memory since |in_front|, when the run that has ended came to the front
// (nil: nothing of that). True if there is something.
bool LogSystemReports(NSDate* in_front) {
  constexpr unsigned long long kLargest = 4 * 1024 * 1024;
  constexpr NSUInteger kMost = 2;
  constexpr NSTimeInterval kOldest = 3 * 24 * 3600;
  NSUserDefaults* const defaults = [NSUserDefaults standardUserDefaults];
  NSDate* logged = [defaults objectForKey:kReportsLoggedKey];
  if (![logged isKindOfClass:[NSDate class]]) {
    logged = [NSDate dateWithTimeIntervalSinceNow:-kOldest];
  }
  NSDate* newest = logged;
  NSFileManager* const files = [NSFileManager defaultManager];
  NSMutableDictionary* found = [NSMutableDictionary dictionary];
  for (NSString* folder in @[
         @"/var/mobile/Library/Logs/CrashReporter",
         @"/Library/Logs/CrashReporter"
       ]) {
    for (NSString* name in [files contentsOfDirectoryAtPath:folder error:nil]) {
      const bool of_memory =
          [name hasPrefix:@"JetsamEvent"] || [name hasPrefix:@"LowMemory"];
      NSDate* since = of_memory ? in_front : logged;
      if (!since || [name hasPrefix:@"LatestCrash"] ||
          (!of_memory &&
           [name rangeOfString:@"Venetium"].location == NSNotFound)) {
        continue;
      }
      NSString* path = [folder stringByAppendingPathComponent:name];
      NSDictionary* about = [files attributesOfItemAtPath:path error:nil];
      NSDate* written = about.fileModificationDate;
      if (!written || about.fileSize > kLargest ||
          [written compare:since] != NSOrderedDescending) {
        continue;
      }
      [found setObject:written forKey:path];
      if (!of_memory) {
        newest = [newest laterDate:written];
      }
    }
  }
  NSArray* paths = [found keysSortedByValueUsingSelector:@selector(compare:)];
  if (paths.count > kMost) {
    paths = [paths subarrayWithRange:NSMakeRange(paths.count - kMost, kMost)];
  }
  for (NSString* path in paths) {
    NSString* name = path.lastPathComponent;
    NSData* data = [NSData dataWithContentsOfFile:path];
    LOG(ERROR) << "vi: iOS's report " << base::SysNSStringToUTF8(name) << ":";
    if ([name hasPrefix:@"JetsamEvent"] || [name hasPrefix:@"LowMemory"]) {
      LogMemoryReport(TextOf(data));
    } else {
      LogCrashReport(TextOf(data));
    }
  }
  if (newest != logged) {
    [defaults setObject:newest forKey:kReportsLoggedKey];
  }
  return paths.count > 0;
}

// (When the start is over. Writing one takes iOS a while: of an end that it had
// to do with, one is waited for.)
void LogSystemReportsLater(NSDate* in_front) {
  dispatch_queue_t queue =
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), queue, ^{
    if (LogSystemReports(in_front) || !in_front) {
      return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), queue,
                   ^{
                     if (!LogSystemReports(in_front)) {
                       LOG(ERROR) << "vi: iOS has written no report of it";
                     }
                   });
  });
}

// A frame of a record in one of iOS's own libraries.
struct SystemFrame {
  std::string text;  // "UIKit+0x1234".
  uintptr_t address = 0;
  uintptr_t image_start = 0;
  std::string image_path;
  // The nearest method that begins before it.
  uintptr_t method = 0;
  std::string method_name;
};

std::vector<SystemFrame> SystemFramesOf(NSString* record) {
  std::vector<SystemFrame> frames;
  NSCharacterSet* space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
  for (NSString* word in [record componentsSeparatedByCharactersInSet:space]) {
    const NSRange plus = [word rangeOfString:@"+0x"
                                     options:NSBackwardsSearch];
    if (plus.location == NSNotFound) {
      continue;
    }
    SystemFrame frame;
    frame.text = base::SysNSStringToUTF8(word);
    const std::string image =
        base::SysNSStringToUTF8([word substringToIndex:plus.location]);
    const uintptr_t offset =
        strtoul([word substringFromIndex:NSMaxRange(plus)].UTF8String, nullptr,
                16);
    bool known = false;
    for (const SystemFrame& other : frames) {
      known = known || other.text == frame.text;
    }
    // (Image 0 is Venetium itself, whose functions its build tells.)
    const uint32_t count = _dyld_image_count();
    for (uint32_t i = 1; i < count && !known; ++i) {
      const char* path = _dyld_get_image_name(i);
      if (path && image == LastPart(path)) {
        frame.image_path = path;
        frame.image_start =
            reinterpret_cast<uintptr_t>(_dyld_get_image_header(i));
        frame.address = frame.image_start + offset;
        frames.push_back(frame);
        break;
      }
    }
  }
  return frames;
}

void FindMethods(Class of, const char* class_name, bool instance,
                 std::vector<SystemFrame>& frames) {
  unsigned count = 0;
  Method* methods = class_copyMethodList(of, &count);
  for (unsigned i = 0; i < count; ++i) {
    const uintptr_t start =
        reinterpret_cast<uintptr_t>(method_getImplementation(methods[i])) &
        ~uintptr_t{1};
    for (SystemFrame& frame : frames) {
      if (start >= frame.image_start && start <= frame.address &&
          start > frame.method) {
        frame.method = start;
        frame.method_name = std::string(instance ? "-[" : "+[") + class_name +
                            " " + sel_getName(method_getName(methods[i])) + "]";
      }
    }
  }
  free(methods);
}

// What iOS's own functions in |record| are called: "UIKit+0x1234" says it only
// with that iOS's UIKit at hand, which is on the device. Its libraries have no
// names for most of their functions (dladdr() says "<redacted>"), but the
// Objective-C runtime knows every method.
void LogSystemNames(NSString* record) {
  std::vector<SystemFrame> frames = SystemFramesOf(record);
  std::vector<std::string> images;
  for (const SystemFrame& frame : frames) {
    bool known = false;
    for (const std::string& image : images) {
      known = known || image == frame.image_path;
    }
    if (!known) {
      images.push_back(frame.image_path);
    }
  }
  for (const std::string& image : images) {
    @autoreleasepool {
      unsigned count = 0;
      const char** names = objc_copyClassNamesForImage(image.c_str(), &count);
      for (unsigned i = 0; i < count; ++i) {
        if (Class found = objc_lookUpClass(names[i])) {
          FindMethods(found, names[i], true, frames);
          FindMethods(object_getClass(found), names[i], false, frames);
        }
      }
      free(names);
    }
  }
  for (const SystemFrame& frame : frames) {
    Dl_info info = {};
    uintptr_t symbol = 0;
    if (dladdr(reinterpret_cast<const void*>(frame.address), &info)) {
      symbol = reinterpret_cast<uintptr_t>(info.dli_saddr) & ~uintptr_t{1};
    }
    std::string name = "?";
    uintptr_t start = 0;
    if (frame.method && frame.method >= symbol) {
      name = frame.method_name;
      start = frame.method;
    } else if (info.dli_sname && strcmp(info.dli_sname, "<redacted>") != 0) {
      name = info.dli_sname;
      start = symbol;
    }
    if (start) {
      name += "+" + std::to_string(frame.address - start);
    }
    LOG(ERROR) << "vi: " << frame.text << " is " << name;
  }
}

}  // namespace

void VICatchCrashes(const char* documents) {
  snprintf(g_new_record, sizeof(g_new_record), "%s/crash.new", documents);
  snprintf(g_last_record, sizeof(g_last_record), "%s/crash.log", documents);
  snprintf(g_log, sizeof(g_log), "%s/venetium.log", documents);
  snprintf(g_last_log, sizeof(g_last_log), "%s/venetium.previous.log",
           documents);
  snprintf(g_in_front, sizeof(g_in_front), "%s/running", documents);
  g_process = getpid();
  g_started = time(nullptr);

  char version[64] = "?";
  if (CFTypeRef value = CFBundleGetValueForInfoDictionaryKey(
          CFBundleGetMainBundle(), CFSTR("CFBundleShortVersionString"))) {
    if (CFGetTypeID(value) == CFStringGetTypeID()) {
      CFStringGetCString(static_cast<CFStringRef>(value), version,
                         sizeof(version), kCFStringEncodingUTF8);
    }
  }
  char uuid[33] = "";
  if (const load_command* command = FindCommand(
          _dyld_get_image_header(0), [](const load_command* command) {
            return command->cmd == LC_UUID;
          })) {
    const uint8_t* bytes =
        reinterpret_cast<const uuid_command*>(command)->uuid;
    for (int i = 0; i < 16; ++i) {
      snprintf(uuid + 2 * i, 3, "%02X", bytes[i]);
    }
  }
  char machine[32] = "?";
  size_t size = sizeof(machine) - 1;
  sysctlbyname("hw.machine", machine, &size, nullptr, 0);
  char build[32] = "?";
  size = sizeof(build) - 1;
  sysctlbyname("kern.osversion", build, &size, nullptr, 0);
  snprintf(g_about, sizeof(g_about), "Venetium %s (%s), %s, iOS %s", version,
           uuid, machine, build);

  char path[1024];
  snprintf(path, sizeof(path), "%s/figures", documents);
  const int figures = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
  if (figures >= 0) {
    // (The last run's, before this one's take their place.)
    if (pread(figures, g_last_figures, sizeof(g_last_figures) - 1, 0) <= 0) {
      g_last_figures[0] = 0;
    }
    if (ftruncate(figures, kFiguresSize) == 0) {
      void* mapped = mmap(nullptr, kFiguresSize, PROT_READ | PROT_WRITE,
                          MAP_SHARED, figures, 0);
      if (mapped != MAP_FAILED) {
        g_figures = static_cast<char*>(mapped);
        g_figures[0] = 0;
      }
    }
    close(figures);
  }
  for (int& place : g_kept_places) {
    place = open("/dev/null", O_RDONLY | O_CLOEXEC);
  }

  // The main thread's own stack has no room left when it is what ran out.
  static char stack[64 * 1024];
  stack_t other = {};
  other.ss_sp = stack;
  other.ss_size = sizeof(stack);
  sigaltstack(&other, nullptr);
  CatchSignals();
  g_next_exception_handler = NSGetUncaughtExceptionHandler();
  NSSetUncaughtExceptionHandler(&OnException);
}

void VIReportLastRun() {
  if (!g_process) {
    return;
  }
  CatchSignals();
  NSDate* in_front = nil;
  NSData* data = [NSData
      dataWithContentsOfFile:[NSString stringWithUTF8String:g_new_record]];
  if (data.length) {
    NSString* record = TextOf(data);
    LOG(ERROR) << "vi: the last run ended with a crash:";
    for (NSString* line in [record componentsSeparatedByString:@"\n"]) {
      if (line.length) {
        LOG(ERROR) << base::SysNSStringToUTF8(line);
      }
    }
    if (g_last_figures[0]) {
      LOG(ERROR) << "vi: its last figures: " << g_last_figures;
    }
    rename(g_new_record, g_last_record);
    // (A second's work, when the start is over.)
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC),
        dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
          LogSystemNames(record);
        });
  } else if (struct stat file; stat(g_in_front, &file) == 0) {
    LOG(ERROR) << "vi: the last run ended in front of the user without a "
                  "crash: iOS ended it (for memory, or as it did not answer), "
                  "or the device was restarted";
    if (g_last_figures[0]) {
      LOG(ERROR) << "vi: its last figures: " << g_last_figures;
    }
    LogEndOfLastLog();
    in_front = [NSDate dateWithTimeIntervalSince1970:file.st_mtime];
  }
  LogSystemReportsLater(in_front);
  // (A new file: its time is this run's.)
  VISetInFront(false);
  VISetInFront(true);
}

void VISetInFront(bool in_front) {
  if (!g_process) {
    return;
  }
  if (!in_front) {
    unlink(g_in_front);
    return;
  }
  const int file = open(g_in_front, O_WRONLY | O_CREAT, 0644);
  if (file >= 0) {
    close(file);
  }
}

void VISetFigures(const char* figures) {
  if (g_figures) {
    strlcpy(g_figures, figures, kFiguresSize);
  }
}
