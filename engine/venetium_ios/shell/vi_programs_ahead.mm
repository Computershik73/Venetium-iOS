// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_programs_ahead.h"

// (OpenGL ES is what these devices have.)
#define GLES_SILENCE_DEPRECATION

#import <Foundation/Foundation.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES2/gl.h>
#import <OpenGLES/ES2/glext.h>
#import <UIKit/UIKit.h>

#include <mach/mach.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/qos.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/compiler_specific.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/pickle.h"
#include "base/synchronization/lock.h"

// ANGLE's (third_party/angle/src/libANGLE/renderer/gl/ProgramGL.h): called on
// the thread that draws, before a program is first drawn with in some way.
extern "C" void (*vi_program_drawn)(const char* vertex,
                                    const char* fragment,
                                    const char* const* attributes,
                                    size_t attribute_count,
                                    uint32_t way);

// The thread that comes after all others, which whoever waits for a lock lends
// its place (compat/libsystem.c). (On iOS 11 and later its class says so, and the
// system's own locks lend theirs.)
#if defined(__LP64__)
static void vi_set_last_thread(thread_t, int) {}
#else
extern "C" void vi_set_last_thread(thread_t thread, int importance);
#endif

namespace venetium {
namespace {

// What is kept in the file, at most; and how many of the app's runs a program
// stays in it that none of them has drawn with.
constexpr size_t kMostPrograms = 120;
constexpr size_t kMostProgramsOnLittleMemory = 32;
constexpr uint32_t kRunsUnused = 30;
constexpr size_t kMostWays = 8;
constexpr size_t kLongestText = 64 * 1024;

// The app's first moments are the first page's.
constexpr useconds_t kAfterStart = 2 * 1000 * 1000;
constexpr int64_t kSecondsUntilWritten = 15;

constexpr uint32_t kFileFormat = 0x56495031;  // "VIP1"

struct Way {
  uint32_t way = 0;  // ProgramGL::noteDraw's
  // When the device started whose driver has it compiled (0: none that runs).
  int64_t boot = 0;
};

struct Program {
  std::string vertex;
  std::string fragment;
  std::vector<std::string> attributes;  // by their locations
  std::vector<Way> ways;
  uint32_t runs = 0;  // in how many runs of the app it was drawn with
  uint32_t last = 0;  // the last of these
};

using Programs = std::map<uint64_t, Program>;

struct Kept {
  uint32_t run = 0;
  Programs programs;
};

struct State {
  std::string path;
  int64_t boot = 0;
  // (Not std::mutex: the thread that draws may come to wait for the last one.)
  base::Lock lock;
  // Without the texts of those that are in the file already.
  Kept kept;
  bool read = false;
  bool writes = false;
  // The programs that were drawn with in this run, by their names.
  std::vector<uint64_t> drawn;
  // OpenGL ES may not be used in the background: the driver ends the app.
  std::mutex gate;
  std::condition_variable changed;
  bool away = false;
  bool inside = false;
  thread_t thread = THREAD_NULL;
};

State& Get() {
  static base::NoDestructor<State> state;
  return *state;
}

// (Set anew with the clock: two starts are never this close.)
bool SameBoot(int64_t a, int64_t b) {
  return a != 0 && b != 0 && a - b < 60 && b - a < 60;
}

int64_t Boot() {
  struct timeval boot = {};
  size_t size = sizeof(boot);
  return sysctlbyname("kern.boottime", &boot, &size, nullptr, 0) == 0
             ? boot.tv_sec
             : 0;
}

size_t MostPrograms() {
  return [NSProcessInfo processInfo].physicalMemory <= 384ull * 1024 * 1024
             ? kMostProgramsOnLittleMemory
             : kMostPrograms;
}

uint64_t NameOf(const char* vertex,
                const char* fragment,
                const std::vector<std::string>& attributes) {
  uint64_t name = 0xcbf29ce484222325ull;  // FNV-1a
  auto add = [&name](std::string_view text) {
    for (char c : text) {
      name = (name ^ static_cast<uint8_t>(c)) * 0x100000001b3ull;
    }
    name = (name ^ 0xff) * 0x100000001b3ull;
  };
  add(vertex);
  add(fragment);
  for (const std::string& attribute : attributes) {
    add(attribute);
  }
  return name;
}

bool ReadProgram(base::PickleIterator& from, Program& program) {
  uint32_t attributes = 0;
  uint32_t ways = 0;
  if (!from.ReadString(&program.vertex) ||
      !from.ReadString(&program.fragment) ||
      program.vertex.size() > kLongestText ||
      program.fragment.size() > kLongestText || !from.ReadUInt32(&attributes) ||
      attributes > 16) {
    return false;
  }
  program.attributes.resize(attributes);
  for (std::string& attribute : program.attributes) {
    if (!from.ReadString(&attribute)) {
      return false;
    }
  }
  if (!from.ReadUInt32(&ways) || ways > kMostWays) {
    return false;
  }
  program.ways.resize(ways);
  for (Way& way : program.ways) {
    if (!from.ReadUInt32(&way.way) || !from.ReadInt64(&way.boot)) {
      return false;
    }
  }
  return from.ReadUInt32(&program.runs) && from.ReadUInt32(&program.last);
}

// (Nothing for a file that is not there, or is not one.)
Kept Read(const std::string& path) {
  Kept kept;
  std::string data;
  if (path.empty() || !base::ReadFileToStringWithMaxSize(
                          base::FilePath(path), &data, 4 * 1024 * 1024)) {
    return kept;
  }
  base::Pickle pickle =
      base::Pickle::WithUnownedBuffer(base::as_byte_span(data));
  base::PickleIterator from(pickle);
  uint32_t format = 0;
  uint32_t run = 0;
  uint32_t count = 0;
  if (!from.ReadUInt32(&format) || format != kFileFormat ||
      !from.ReadUInt32(&run) || !from.ReadUInt32(&count) || count > 1000) {
    return kept;
  }
  kept.run = run;
  for (uint32_t i = 0; i < count; ++i) {
    Program program;
    if (!ReadProgram(from, program)) {
      break;
    }
    const uint64_t name = NameOf(program.vertex.c_str(),
                                 program.fragment.c_str(), program.attributes);
    kept.programs.emplace(name, std::move(program));
  }
  return kept;
}

void Write(const std::string& path, const Kept& kept) {
  base::Pickle pickle;
  pickle.WriteUInt32(kFileFormat);
  pickle.WriteUInt32(kept.run);
  pickle.WriteUInt32(static_cast<uint32_t>(kept.programs.size()));
  for (const auto& [name, program] : kept.programs) {
    pickle.WriteString(program.vertex);
    pickle.WriteString(program.fragment);
    pickle.WriteUInt32(static_cast<uint32_t>(program.attributes.size()));
    for (const std::string& attribute : program.attributes) {
      pickle.WriteString(attribute);
    }
    pickle.WriteUInt32(static_cast<uint32_t>(program.ways.size()));
    for (const Way& way : program.ways) {
      pickle.WriteUInt32(way.way);
      pickle.WriteInt64(way.boot);
    }
    pickle.WriteUInt32(program.runs);
    pickle.WriteUInt32(program.last);
  }
  const base::FilePath file(path);
  const base::FilePath part(path + ".part");
  if (base::WriteFile(part, pickle.AsBytes())) {
    base::ReplaceFile(part, file, nullptr);
  }
}

// Which of the two a page is likelier to need in |run|: in how many runs it was
// needed, and how long ago that was. (So that a new one finds a place among
// many that were needed once.)
bool NeededMore(uint32_t run, const Program& a, const Program& b) {
  const uint64_t left = uint64_t{a.runs} * (1 + run - std::min(run, b.last));
  const uint64_t right = uint64_t{b.runs} * (1 + run - std::min(run, a.last));
  return left != right ? left > right : a.last > b.last;
}

void WriteKept() {
  State& state = Get();
  // (One at a time.)
  static base::NoDestructor<std::mutex> one;
  std::lock_guard<std::mutex> only(*one);
  Kept file = Read(state.path);
  {
    base::AutoLock hold(state.lock);
    state.writes = false;
    if (!state.read) {
      return;
    }
    file.run = state.kept.run;
    for (auto& [name, program] : state.kept.programs) {
      auto [it, is_new] = file.programs.try_emplace(name);
      if (is_new) {
        it->second = program;
      } else {
        it->second.ways = program.ways;
        it->second.runs = program.runs;
        it->second.last = program.last;
      }
      // (From here on the file has its text.)
      program.vertex = std::string();
      program.fragment = std::string();
      program.attributes = std::vector<std::string>();
    }
  }
  std::vector<std::pair<uint64_t, const Program*>> order;
  std::erase_if(file.programs, [&file](const auto& item) {
    return item.second.vertex.empty() || item.second.ways.empty() ||
           file.run - item.second.last > kRunsUnused;
  });
  for (const auto& [name, program] : file.programs) {
    order.emplace_back(name, &program);
  }
  std::sort(order.begin(), order.end(), [&file](const auto& a, const auto& b) {
    return NeededMore(file.run, *a.second, *b.second);
  });
  std::vector<uint64_t> left_out;
  for (size_t i = MostPrograms(); i < order.size(); ++i) {
    left_out.push_back(order[i].first);
  }
  for (uint64_t name : left_out) {
    file.programs.erase(name);
  }
  Write(state.path, file);
}

// (With the lock held.)
void WriteSoon(State& state) {
  if (state.writes || state.path.empty()) {
    return;
  }
  state.writes = true;
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, kSecondsUntilWritten * NSEC_PER_SEC),
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        WriteKept();
      });
}

void Drawn(const char* vertex,
           const char* fragment,
           const char* const* attributes,
           size_t attribute_count,
           uint32_t way) {
  std::vector<std::string> names;
  for (size_t i = 0; i < attribute_count; ++i) {
    const char* attribute = UNSAFE_TODO(attributes[i]);
    names.emplace_back(attribute ? attribute : "");
  }
  const uint64_t name = NameOf(vertex, fragment, names);
  State& state = Get();
  base::AutoLock hold(state.lock);
  auto [it, is_new] = state.kept.programs.try_emplace(name);
  Program& program = it->second;
  if (is_new) {
    program.vertex = vertex;
    program.fragment = fragment;
    program.attributes = std::move(names);
  }
  if (program.last != state.kept.run || is_new) {
    program.last = state.kept.run;
    ++program.runs;
    state.drawn.push_back(name);
  }
  // (It is drawn in this way now: the driver has it from here on.)
  auto known = std::find_if(program.ways.begin(), program.ways.end(),
                            [way](const Way& w) { return w.way == way; });
  if (known != program.ways.end()) {
    known->boot = state.boot;
  } else if (program.ways.size() < kMostWays) {
    program.ways.push_back({way, state.boot});
  }
  WriteSoon(state);
}

// --- The thread that has the driver compile them ----------------------------

// (After all others, those included that launchd runs in the background, a
// VPN's program for one: iOS holds them to a priority of 4, where a thread
// without a mark has 31.)
constexpr integer_t kLast = -29;

void SetImportance(thread_t thread, integer_t importance) {
  thread_precedence_policy_data_t policy = {importance};
  thread_policy_set(thread, THREAD_PRECEDENCE_POLICY,
                    reinterpret_cast<thread_policy_t>(&policy),
                    THREAD_PRECEDENCE_POLICY_COUNT);
}

// What this thread has had of the processor, in ms.
int64_t ProcessorMs() {
  thread_basic_info_data_t info = {};
  mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
  const thread_t thread = mach_thread_self();
  thread_info(thread, THREAD_BASIC_INFO, reinterpret_cast<thread_info_t>(&info),
              &count);
  mach_port_deallocate(mach_task_self(), thread);
  return (info.user_time.seconds + info.system_time.seconds) * 1000ll +
         (info.user_time.microseconds + info.system_time.microseconds) / 1000;
}

// The thread is in OpenGL ES while one of these is there; none comes to be
// while the app is in the background.
class InDriver {
 public:
  InDriver() {
    State& state = Get();
    std::unique_lock<std::mutex> hold(state.gate);
    state.changed.wait(hold, [&state] { return !state.away; });
    state.inside = true;
  }
  InDriver(const InDriver&) = delete;
  InDriver& operator=(const InDriver&) = delete;
  ~InDriver() {
    State& state = Get();
    std::lock_guard<std::mutex> hold(state.gate);
    state.inside = false;
    state.changed.notify_all();
  }
};

void WaitInBackground() {
  NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
  // (Both on the main thread.)
  [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification*) {
                    State& state = Get();
                    {
                      std::unique_lock<std::mutex> hold(state.gate);
                      state.away = true;
                      if (state.inside && state.thread != THREAD_NULL) {
                        // It ends what it is at: nothing of that goes to the
                        // graphics chip, but the next would.
                        SetImportance(state.thread, 0);
                        state.changed.wait_for(
                            hold, std::chrono::milliseconds(1500),
                            [&state] { return !state.inside; });
                        SetImportance(state.thread, kLast);
                      }
                    }
                    bool writes = false;
                    {
                      base::AutoLock hold(state.lock);
                      writes = state.writes;
                    }
                    if (writes) {
                      dispatch_async(dispatch_get_global_queue(
                                         DISPATCH_QUEUE_PRIORITY_DEFAULT, 0),
                                     ^{
                                       WriteKept();
                                     });
                    }
                  }];
  [center addObserverForName:UIApplicationWillEnterForegroundNotification
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification*) {
                    State& state = Get();
                    std::lock_guard<std::mutex> hold(state.gate);
                    state.away = false;
                    state.changed.notify_all();
                  }];
}

// What a draw needs besides the program: a target of 16x16 pixels, corners that
// are all at one place, so that no pixel is drawn, and a texture of each kind.
class Scene {
 public:
  Scene() {
    glGenTextures(1, &target_);
    glBindTexture(GL_TEXTURE_2D, target_);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 16, 16, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, nullptr);
    SetTextureParameters();
    glGenFramebuffers(1, &framebuffer_);
    glBindFramebuffer(GL_FRAMEBUFFER, framebuffer_);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                           target_, 0);
    glViewport(0, 0, 16, 16);
    static const std::array<float, 64> kNowhere = {};
    glGenBuffers(1, &corners_);
    glBindBuffer(GL_ARRAY_BUFFER, corners_);
    glBufferData(GL_ARRAY_BUFFER, sizeof(kNowhere), kNowhere.data(),
                 GL_STATIC_DRAW);
    glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
  }
  Scene(const Scene&) = delete;
  Scene& operator=(const Scene&) = delete;
  ~Scene() {
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glDeleteFramebuffers(1, &framebuffer_);
    glDeleteTextures(1, &target_);
    glDeleteTextures(textures_.size(), textures_.data());
    glDeleteBuffers(1, &corners_);
  }

  bool ok() const {
    return glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
  }

  // (See ProgramGL::noteDraw for the numbers.)
  void Set(uint32_t way) {
    (way & 1 ? glEnable : glDisable)(GL_BLEND);
    const uint32_t mask = way >> 1 & 3;
    glColorMask(mask != 2, mask < 2, mask < 2, mask == 0);
    for (uint32_t unit = 0; unit < 7; ++unit) {
      glActiveTexture(GL_TEXTURE0 + unit);
      glBindTexture(GL_TEXTURE_2D, TextureOf(way >> (4 + 4 * unit) & 15));
    }
  }

 private:
  static void SetTextureParameters() {
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  }

  // (With the unit to have it active.)
  GLuint TextureOf(uint32_t channels) {
    struct Kind {
      GLenum format;
      GLenum type;
    };
    static constexpr auto kKinds = std::to_array<Kind>({
        {GL_RGBA, GL_UNSIGNED_BYTE},
        {GL_ALPHA, GL_UNSIGNED_BYTE},
        {GL_LUMINANCE, GL_UNSIGNED_BYTE},
        {GL_LUMINANCE_ALPHA, GL_UNSIGNED_BYTE},
        {GL_RED_EXT, GL_UNSIGNED_BYTE},
        {GL_RG_EXT, GL_UNSIGNED_BYTE},
        {GL_RED_EXT, GL_HALF_FLOAT_OES},
        {GL_RG_EXT, GL_HALF_FLOAT_OES},
        {GL_RGBA, GL_HALF_FLOAT_OES},
    });
    static_assert(kKinds.size() == std::tuple_size_v<decltype(textures_)>);
    if (channels >= kKinds.size()) {
      channels = 0;
    }
    GLuint& texture = textures_[channels];
    if (!texture) {
      glGenTextures(1, &texture);
      glBindTexture(GL_TEXTURE_2D, texture);
      const Kind& kind = kKinds[channels];
      glTexImage2D(GL_TEXTURE_2D, 0, kind.format, 16, 16, 0, kind.format,
                   kind.type, nullptr);
      SetTextureParameters();
    }
    return texture;
  }

  GLuint target_ = 0;
  GLuint framebuffer_ = 0;
  GLuint corners_ = 0;
  std::array<GLuint, 9> textures_ = {};
};

GLuint Shader(GLenum type, const std::string& text) {
  const GLuint shader = glCreateShader(type);
  const char* source = text.c_str();
  glShaderSource(shader, 1, &source, nullptr);
  glCompileShader(shader);
  return shader;
}

// The program linked as ANGLE does it (ProgramGL::linkJobImpl); 0 if the driver
// does not take it.
GLuint Link(const Program& from) {
  const GLuint program = glCreateProgram();
  const GLuint vertex = Shader(GL_VERTEX_SHADER, from.vertex);
  const GLuint fragment = Shader(GL_FRAGMENT_SHADER, from.fragment);
  glAttachShader(program, vertex);
  glAttachShader(program, fragment);
  for (size_t i = 0; i < from.attributes.size(); ++i) {
    if (!from.attributes[i].empty()) {
      glBindAttribLocation(program, static_cast<GLuint>(i),
                           from.attributes[i].c_str());
    }
  }
  glLinkProgram(program);
  glDeleteShader(vertex);
  glDeleteShader(fragment);
  GLint linked = GL_FALSE;
  glGetProgramiv(program, GL_LINK_STATUS, &linked);
  if (!linked) {
    glDeleteProgram(program);
    return 0;
  }
  glUseProgram(program);
  // The textures' units, in the order in which the text has them.
  GLint uniforms = 0;
  glGetProgramiv(program, GL_ACTIVE_UNIFORMS, &uniforms);
  std::vector<std::pair<size_t, std::string>> samplers;
  for (GLint i = 0; i < uniforms; ++i) {
    std::array<char, 256> name = {};
    GLint size = 0;
    GLenum type = 0;
    glGetActiveUniform(program, i, name.size() - 1, nullptr, &size, &type,
                       name.data());
    if (type == GL_SAMPLER_2D) {
      samplers.emplace_back(from.fragment.find(name.data()), name.data());
    }
  }
  std::sort(samplers.begin(), samplers.end());
  for (size_t i = 0; i < samplers.size(); ++i) {
    glUniform1i(glGetUniformLocation(program, samplers[i].second.c_str()),
                static_cast<GLint>(i));
  }
  for (GLuint i = 0; i < 8; ++i) {
    if (i < from.attributes.size() && !from.attributes[i].empty()) {
      glEnableVertexAttribArray(i);
      glVertexAttribPointer(i, 4, GL_FLOAT, GL_FALSE, 16, nullptr);
    } else {
      glDisableVertexAttribArray(i);
    }
  }
  return program;
}

struct Job {
  uint64_t name = 0;
  Program program;
  bool from_app = false;
};

std::vector<Job> InOrder(Kept kept, bool from_app) {
  std::vector<Job> jobs;
  for (auto& [name, program] : kept.programs) {
    jobs.push_back({name, std::move(program), from_app});
  }
  std::sort(jobs.begin(), jobs.end(), [&kept](const Job& a, const Job& b) {
    return NeededMore(kept.run, a.program, b.program);
  });
  return jobs;
}

// The programs that come with the app for a device's graphics chip: a file of a
// run on such a device (tools/gl-programs.py makes it).
std::string FileOfApp(const std::string& renderer) {
  if (renderer.find("SGX") == std::string::npos) {
    return std::string();
  }
  const bool old = renderer.find("SGX 535") != std::string::npos;
  NSString* path = [[NSBundle mainBundle]
      pathForResource:old ? @"programs-535" : @"programs-543"
               ofType:@"bin"];
  return path ? std::string(path.fileSystemRepresentation) : std::string();
}

void MakeAll() {
  State& state = Get();
  Kept file = Read(state.path);
  const int64_t boot = state.boot;
  EAGLContext* context = nil;
  std::string renderer;
  std::optional<Scene> scene;
  {
    InDriver in;
    context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    if (!context || ![EAGLContext setCurrentContext:context]) {
      return;
    }
    if (const GLubyte* name = glGetString(GL_RENDERER)) {
      renderer = reinterpret_cast<const char*>(name);
    }
    scene.emplace();
    if (!scene->ok()) {
      LOG(WARNING) << "vi: no programs made ahead: no target to draw to";
      scene.reset();
      [EAGLContext setCurrentContext:nil];
      return;
    }
  }

  Kept of_app = Read(FileOfApp(renderer));
  std::vector<uint64_t> app_has;
  for (const auto& [name, program] : of_app.programs) {
    app_has.push_back(name);
  }
  std::erase_if(of_app.programs, [&file](const auto& item) {
    return file.programs.contains(item.first);
  });
  const uint32_t run = file.run + 1;
  std::vector<Job> jobs = InOrder(std::move(file), false);
  for (Job& job : InOrder(std::move(of_app), true)) {
    if (jobs.size() == MostPrograms()) {
      break;
    }
    for (Way& way : job.program.ways) {
      way.boot = 0;
    }
    job.program.runs = 0;
    job.program.last = run;
    jobs.push_back(std::move(job));
  }

  // Compiles what the driver does not have yet of a program (or all of it), and
  // says what that took of the processor's time.
  auto make = [&](Job& job, bool all) {
    const int64_t start = ProcessorMs();
    GLuint program = 0;
    {
      InDriver in;
      program = Link(job.program);
    }
    if (!program) {
      return int64_t{-1};
    }
    for (Way& way : job.program.ways) {
      if (all || !SameBoot(way.boot, boot)) {
        InDriver in;
        scene->Set(way.way);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        glFlush();
        way.boot = boot;
      }
    }
    InDriver in;
    glDeleteProgram(program);
    return ProcessorMs() - start;
  };
  // (With the lock held.) The app's list is not this build's, whose programs
  // have other texts: pages draw, and with none of those.
  auto is_strange = [&] {
    return state.drawn.size() >= 4 &&
           std::none_of(state.drawn.begin(), state.drawn.end(),
                        [&app_has](uint64_t name) {
                          return std::binary_search(app_has.begin(),
                                                    app_has.end(), name);
                        });
  };
  auto to_do = [boot](const Job& job) {
    return std::any_of(
        job.program.ways.begin(), job.program.ways.end(),
        [boot](const Way& way) { return !SameBoot(way.boot, boot); });
  };

  // The driver throws its files away if they do not fit together (the app was
  // ended in the middle of a write), and somebody else may. What it still has
  // costs as little the first time as the second.
  bool lost = false;
  auto had_one = std::find_if(jobs.begin(), jobs.end(),
                              [&to_do](const Job& job) { return !to_do(job); });
  if (had_one != jobs.end()) {
    Job copy = *had_one;
    const int64_t first = make(copy, true);
    const int64_t second = make(copy, true);
    lost = first > 3 * second + 10;
  }

  const base::TimeTicks start = base::TimeTicks::Now();
  const int64_t processor = ProcessorMs();
  int made = 0;
  int had = 0;
  int refused = 0;
  int strange = 0;
  for (Job& job : jobs) {
    if (!lost && !to_do(job)) {
      ++had;
      continue;
    }
    {
      base::AutoLock hold(state.lock);
      // (It may have been drawn with since.)
      auto it = state.kept.programs.find(job.name);
      if (it != state.kept.programs.end() && !lost) {
        job.program.ways = it->second.ways;
      }
      if (job.from_app && is_strange()) {
        ++strange;
        continue;
      }
    }
    if (!to_do(job) && !lost) {
      ++had;
      continue;
    }
    const int64_t took = make(job, lost);
    if (took < 0) {
      ++refused;
      continue;
    }
    ++made;
    if (made % 8 == 0) {
      // (See gpu/command_buffer/service/gr_shader_cache.cc.)
      fflush(nullptr);
    }
    base::AutoLock hold(state.lock);
    auto [it, is_new] = state.kept.programs.try_emplace(job.name);
    if (is_new) {
      it->second = std::move(job.program);
    } else {
      for (Way& way : it->second.ways) {
        way.boot = boot;
      }
    }
    WriteSoon(state);
  }
  {
    InDriver in;
    scene.reset();
    glFinish();
    [EAGLContext setCurrentContext:nil];
    context = nil;
  }
  fflush(nullptr);
  LOG(WARNING) << "vi: programs made ahead: " << made << " in "
               << (base::TimeTicks::Now() - start).InMilliseconds() << " ms, "
               << ProcessorMs() - processor << " ms of them the processor's; "
               << had << " the driver had" << (lost ? ", all of them lost" : "")
               << ", " << strange << " are another build's, " << refused
               << " refused";
}

void* Ahead(void*) {
  @autoreleasepool {
    pthread_setname_np("vi makes programs ahead");
    State& state = Get();
    {
      std::lock_guard<std::mutex> hold(state.gate);
      state.thread = mach_thread_self();
    }
    // (iOS 8 on goes by a thread's class.)
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
    vi_set_last_thread(state.thread, kLast);
    // What pages need is noted from the start on (see Drawn()): the texts are
    // read when this thread comes to them.
    Kept file = Read(state.path);
    {
      base::AutoLock hold(state.lock);
      state.kept.run = file.run + 1;
      state.read = true;
      for (auto& [name, program] : file.programs) {
        program.vertex = std::string();
        program.fragment = std::string();
        program.attributes = std::vector<std::string>();
        auto [it, is_new] = state.kept.programs.try_emplace(name);
        if (is_new) {
          it->second = std::move(program);
          continue;
        }
        // Drawn with before the file was read.
        Program& drawn = it->second;
        drawn.last = state.kept.run;
        drawn.runs = program.runs + 1;
        for (const Way& way : program.ways) {
          if (std::none_of(drawn.ways.begin(), drawn.ways.end(),
                           [&way](const Way& w) { return w.way == way.way; }) &&
              drawn.ways.size() < kMostWays) {
            drawn.ways.push_back(way);
          }
        }
      }
      for (auto& [name, program] : state.kept.programs) {
        if (program.last == 0) {
          program.last = state.kept.run;
        }
      }
    }
    file = Kept();
    do {
      usleep(kAfterStart);
    } while (!base::CommandLine::InitializedForCurrentProcess());
    if (base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
            "vi-programs-ahead") != "0") {
      MakeAll();
    }
    vi_set_last_thread(THREAD_NULL, 0);
    std::lock_guard<std::mutex> hold(state.gate);
    mach_port_deallocate(mach_task_self(), state.thread);
    state.thread = THREAD_NULL;
  }
  return nullptr;
}

}  // namespace

void MakeProgramsAhead(const std::string& file) {
  State& state = Get();
  state.path = file;
  state.boot = Boot();
  vi_program_drawn = &Drawn;
  WaitInBackground();
  pthread_attr_t attributes;
  pthread_attr_init(&attributes);
  pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
  // (The driver's compiler goes deep.)
  pthread_attr_setstacksize(&attributes, 1024 * 1024);
  pthread_t thread;
  pthread_create(&thread, &attributes, &Ahead, nullptr);
  pthread_attr_destroy(&attributes);
}

}  // namespace venetium
