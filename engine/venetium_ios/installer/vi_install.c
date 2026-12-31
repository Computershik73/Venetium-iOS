// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Installs a newer Venetium, which the browser has fetched: to install a package
// one has to be root on iOS, and the browser is not. This program is
// (/usr/libexec/venetium/vi_install, setuid), so anybody on the device can start
// it. It has no arguments and heeds none of its surroundings, and does one thing:
// where the package in the browser's folder is one that Venetium's makers signed
// (update_note.h), and is newer than the one installed, dpkg gets it.
//
// The package is copied to where only root can write before it is looked at: what
// is checked is what is installed, whatever happens to the browser's file
// meanwhile.
//
// It says "ready" when all is well and the browser is to end, or "error: " and a
// word. The browser's old engine is on the disk for as long as it runs, and there
// is seldom room for two (app/layout/DEBIAN/preinst). When it has ended dpkg is
// run, then the browser is opened again. What was done is in
// /var/log/venetium-update.log, its last line "result " and dpkg's.

#include <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/file.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "venetium_ios/installer/update_key.h"
#include "venetium_ios/installer/update_note.h"

#define NAME "ru.computershik.venetium"
// The package's: the one for iOS 11 and later is another (tools/info-plist.py).
#if defined(__LP64__)
#define PACKAGE NAME ".ios11"
#else
#define PACKAGE NAME
#endif
// Where the browser puts them (vi_update.mm).
#define THEIRS "/var/mobile/Library/Venetium/update/"
// And where nobody but root can.
#define OURS "/var/root/.venetium-update"
#define COPY OURS "/package.deb"
#define LOG "/var/log/venetium-update.log"

// (The user that apps run as.)
enum { kMobile = 501 };

extern char** environ;

static int g_log = -1;

static void Say(const char* format, ...) {
  char line[512];
  va_list values;
  va_start(values, format);
  int length = vsnprintf(line, sizeof(line) - 1, format, values);
  va_end(values);
  if (length < 0) {
    return;
  }
  if (length > (int)sizeof(line) - 2) {
    length = sizeof(line) - 2;
  }
  line[length++] = '\n';
  if (g_log >= 0) {
    (void)!write(g_log, line, length);
  }
}

// To the browser, which reads one line.
static void Answer(const char* line) {
  Say("%s", line);
  (void)!write(STDOUT_FILENO, line, strlen(line));
  (void)!write(STDOUT_FILENO, "\n", 1);
}

static _Noreturn void Fail(const char* why) {
  char line[128];
  snprintf(line, sizeof(line), "error: %s", why);
  Answer(line);
  exit(1);
}

// Runs |arguments| (a program's path first), its words into the log, or into
// |output| if there is one. Its exit code, or -1.
static int Run(const char* const arguments[], char* output, size_t size) {
  int ends[2] = {-1, -1};
  if (output && pipe(ends) != 0) {
    return -1;
  }
  posix_spawn_file_actions_t files;
  posix_spawn_file_actions_init(&files);
  const int out = output ? ends[1] : g_log;
  posix_spawn_file_actions_adddup2(&files, out, STDOUT_FILENO);
  posix_spawn_file_actions_adddup2(&files, output ? g_log : out, STDERR_FILENO);
  if (output) {
    posix_spawn_file_actions_addclose(&files, ends[0]);
  }
  pid_t child = 0;
  const int error = posix_spawn(&child, arguments[0], &files, NULL,
                                (char* const*)arguments, environ);
  posix_spawn_file_actions_destroy(&files);
  if (output) {
    close(ends[1]);
    size_t filled = 0;
    ssize_t got;
    while (!error && filled + 1 < size &&
           (got = read(ends[0], output + filled, size - 1 - filled)) > 0) {
      filled += (size_t)got;
    }
    output[filled] = '\0';
    close(ends[0]);
  }
  if (error) {
    Say("%s did not start: %s", arguments[0], strerror(error));
    return -1;
  }
  int status = 0;
  while (waitpid(child, &status, 0) < 0) {
    if (errno != EINTR) {
      return -1;
    }
  }
  return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

// The package into our own folder, its size and its sum on the way.
static void CopyPackage(const struct VIUpdateNote* note) {
  const int from = open(THEIRS "package.deb", O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  struct stat facts;
  if (from < 0 || fstat(from, &facts) != 0 || !S_ISREG(facts.st_mode) ||
      (unsigned long long)facts.st_size != note->size) {
    Fail("no such package");
  }
  struct statfs disk;
  if (statfs(OURS, &disk) == 0 &&
      (unsigned long long)disk.f_bavail * disk.f_bsize <
          note->size + (8 << 20)) {
    Fail("no room");
  }
  unlink(COPY);
  const int to = open(COPY, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
  if (to < 0) {
    Fail("no copy");
  }
  static unsigned char buffer[64 * 1024];
  CC_SHA256_CTX sum;
  CC_SHA256_Init(&sum);
  unsigned long long copied = 0;
  while (copied < note->size) {
    const ssize_t got = read(from, buffer, sizeof(buffer));
    if (got <= 0 || copied + (unsigned long long)got > note->size ||
        write(to, buffer, (size_t)got) != got) {
      unlink(COPY);
      Fail("no copy");
    }
    CC_SHA256_Update(&sum, buffer, (CC_LONG)got);
    copied += (unsigned long long)got;
  }
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256_Final(digest, &sum);
  close(from);
  if (fsync(to) != 0 || close(to) != 0) {
    unlink(COPY);
    Fail("no copy");
  }
  if (memcmp(digest, note->sha256, sizeof(digest)) != 0) {
    unlink(COPY);
    Fail("not what was signed");
  }
}

// Waits until |browser| has ended, 20 s at most; after 15 it is ended. (By the
// kernel's own word of that very process: its number may be another's soon.)
static void WaitForEnd(pid_t browser) {
  const int queue = kqueue();
  struct kevent watch;
  EV_SET(&watch, browser, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
  if (browser <= 1 || queue < 0 ||
      kevent(queue, &watch, 1, NULL, 0, NULL) != 0) {
    return;  // (There is none any more.)
  }
  struct kevent ended;
  struct timespec wait = {15, 0};
  if (kevent(queue, NULL, 0, &ended, 1, &wait) == 0) {
    Say("the browser does not end: it is ended");
    kill(browser, SIGKILL);
    wait.tv_sec = 5;
    kevent(queue, NULL, 0, &ended, 1, &wait);
  }
  close(queue);
}

// --- What only the system's libraries can do ----------------------------------
// (Loaded once the package is checked and is being installed, not before.)

typedef const void* CFRef;

static void* Find(const char* library, const char* name) {
  void* loaded = dlopen(library, RTLD_LAZY);
  return loaded ? dlsym(loaded, name) : NULL;
}

static CFRef Text(const char* text) {
  CFRef (*make)(CFRef, const char*, unsigned) =
      (CFRef(*)(CFRef, const char*, unsigned))Find(
          "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
          "CFStringCreateWithCString");
  return make ? make(NULL, text, 0x08000100 /* UTF-8 */) : NULL;
}

// The device does not fall asleep in the middle of it, until this program ends.
static void StayAwake(void) {
  int (*hold)(CFRef, unsigned, CFRef, unsigned*) =
      (int (*)(CFRef, unsigned, CFRef, unsigned*))Find(
          "/System/Library/Frameworks/IOKit.framework/IOKit",
          "IOPMAssertionCreateWithName");
  CFRef kind = Text("NoIdleSleepAssertion");
  CFRef why = Text("Venetium is being updated");
  unsigned held = 0;
  if (!hold || !kind || !why || hold(kind, 255 /* on */, why, &held) != 0) {
    Say("the device may fall asleep");
  }
}

// The browser opened again, as its user would do it: this program is root no more
// from here on. (uiopen says on iOS 7 that all is well, and nothing opens: it is
// for an iOS that does not know the other way.)
static void OpenBrowser(void) {
  if (setgid(kMobile) != 0 || setuid(kMobile) != 0) {
    return;
  }
  environ[1] = "HOME=/var/mobile";
  int (*launch)(CFRef, unsigned char) = (int (*)(CFRef, unsigned char))Find(
      "/System/Library/PrivateFrameworks/SpringBoardServices.framework/"
      "SpringBoardServices",
      "SBSLaunchApplicationWithIdentifier");
  CFRef name = Text(NAME);
  int result = -1;
  // (SpringBoard may still be reading what apps there are.)
  for (int i = 0; i < 4 && launch && name && result != 0; ++i) {
    sleep(i ? 3 : 1);
    result = launch(name, 0);
  }
  Say("opened again: %d", result);
  if (result != 0) {
    const char* const open_it[] = {"/usr/bin/uiopen", "venetium://", NULL};
    Run(open_it, NULL, 0);
  }
}

int main(void) {
  const uid_t caller = getuid();
  const pid_t browser = getppid();
  if (geteuid() != 0 || (caller != 0 && caller != kMobile)) {
    fputs("error: not allowed\n", stdout);
    return 1;
  }
  // Nothing of the caller's: its groups, its environment, its limits, its files.
  static char* clean[] = {
      "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/root", "USER=root",
      "LOGNAME=root", "SHELL=/bin/sh", "DEBIAN_FRONTEND=noninteractive", NULL};
  environ = clean;
  setgroups(0, NULL);
  if (setgid(0) != 0 || setuid(0) != 0 || chdir("/") != 0) {
    fputs("error: not allowed\n", stdout);
    return 1;
  }
  umask(022);
  static const int kLimits[] = {RLIMIT_CPU, RLIMIT_FSIZE, RLIMIT_DATA};
  for (size_t i = 0; i < sizeof(kLimits) / sizeof(kLimits[0]); ++i) {
    const struct rlimit none_at_all = {RLIM_INFINITY, RLIM_INFINITY};
    setrlimit(kLimits[i], &none_at_all);
  }
  for (int file = getdtablesize() - 1; file > 2; --file) {
    close(file);
  }
  const int nothing = open("/dev/null", O_RDWR);
  dup2(nothing, STDIN_FILENO);
  dup2(nothing, STDERR_FILENO);
  signal(SIGPIPE, SIG_IGN);
  signal(SIGHUP, SIG_IGN);
  signal(SIGTERM, SIG_DFL);
  signal(SIGCHLD, SIG_DFL);
  sigset_t none;
  sigemptyset(&none);
  sigprocmask(SIG_SETMASK, &none, NULL);

  mkdir(OURS, 0700);
  struct stat ours;
  if (lstat(OURS, &ours) != 0 || !S_ISDIR(ours.st_mode) || ours.st_uid != 0 ||
      chmod(OURS, 0700) != 0) {
    Fail("no folder");
  }
  // (One at a time.)
  const int lock = open(OURS "/lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
  if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0) {
    Fail("at work already");
  }
  g_log = open(LOG, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0644);

  char text[1024];
  const int file =
      open(THEIRS "package.sig", O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  const ssize_t length = file < 0 ? -1 : read(file, text, sizeof(text));
  close(file);
  struct VIUpdateNote note;
  if (length <= 0 ||
      !VIReadUpdateNote(text, (size_t)length, kVIUpdateKey, &note)) {
    Fail("not signed");
  }
  Say("version %s, %llu bytes", note.version, note.size);

  // (An older one that was signed once may have a fault that is known by now.)
  char installed[64] = "";
  const char* const ask[] = {"/usr/bin/dpkg-query", "-W", "-f=${Version}", PACKAGE,
                             NULL};
  Run(ask, installed, sizeof(installed));
  Say("installed is %s", installed[0] ? installed : "(none)");
  if (installed[0] && VICompareVersions(note.version, installed) <= 0) {
    Fail("not newer");
  }

  CopyPackage(&note);
  Answer("ready");
  close(STDOUT_FILENO);
  dup2(nothing, STDOUT_FILENO);

  // On its own from here, whatever becomes of the browser.
  const pid_t child = fork();
  if (child != 0) {
    return child > 0 ? 0 : 1;
  }
  setsid();
  WaitForEnd(browser);
  StayAwake();
  const char* const install[] = {"/usr/bin/dpkg", "-i", COPY, NULL};
  int result = Run(install, NULL, 0);
  if (result != 0) {
    // (Another program had dpkg's lock, or something passed.)
    Say("dpkg: %d; once more", result);
    sleep(5);
    result = Run(install, NULL, 0);
  }
  unlink(COPY);
  sync();
  Say("result %d", result);
  OpenBrowser();
  return result == 0 ? 0 : 1;
}
