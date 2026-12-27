// What only the daemon's process does: the instance lock, signals, the file it watches, shell commands, and what it tells other apps.
#import "mac.h"
#import "chrome.h"
#import <bsm/audit.h>
#import <bsm/audit_session.h>
#import <fcntl.h>
#import <libproc.h>
#import <spawn.h>
#import <sys/file.h>
#import <sys/sysctl.h>
#import <sys/wait.h>

extern char **environ;
BOOL defi_capture_allowed(void);
void defi_capture_pressure(uint32_t level);

/// 0 once this process holds the lock at `path`, for as long as it lives; EWOULDBLOCK when another one does.
int32_t defi_program_claim(const uint8_t *path, size_t count) {
  int fd = open(defi_string(path, count).fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR);
  if (fd < 0) return errno;
  if (flock(fd, LOCK_EX | LOCK_NB) == 0) return 0;
  int why = errno;
  close(fd);
  return why;
}

/// Names the login session, which window numbers do not outlive. 0 when macOS does not say.
uint64_t defi_program_session(void) {
  // audit_session_self() returns a port of this process, not the session.
  auditinfo_addr_t audit = {0};
  char boot[128] = {0};
  size_t size = sizeof boot;
  if (getaudit_addr(&audit, sizeof audit) != 0 || sysctlbyname("kern.bootsessionuuid", boot, &size, NULL, 0) != 0) return 0;
  return defi_answer([NSString stringWithFormat:@"%s:%d", boot, audit.ai_asid]);
}

/// Whether a process is on its way out, or gone.
uint64_t defi_program_exiting(uint64_t pid) {
  struct proc_bsdshortinfo info;
  if (proc_pidinfo((pid_t)pid, PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof info) != sizeof info) return errno == ESRCH;
  return (info.pbsi_flags & PROC_FLAG_INEXIT) != 0;
}

/// Posts `stop` instead of dying, and gives pictures up when memory runs short.
void defi_program_signals(void) {
  static NSMutableArray *sources;
  sources = [NSMutableArray new];
  dispatch_source_t memory = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
  dispatch_source_set_event_handler(memory, ^{ defi_capture_pressure((uint32_t)dispatch_source_get_data(memory)); });
  dispatch_resume(memory);
  [sources addObject:memory];
  signal(SIGPIPE, SIG_IGN);
  for (NSNumber *n in @[ @SIGINT, @SIGTERM ]) {
    signal(n.intValue, SIG_IGN);
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, n.intValue, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_set_event_handler(s, ^{ defi_post(@"stop"); });
    dispatch_resume(s);
    [sources addObject:s];
  }
}

static dispatch_queue_t watching;
static dispatch_source_t folder, file;
static uint64_t change;

static dispatch_source_t watched(NSString *path, dispatch_block_t changed) {
  int fd = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
  if (fd < 0) return nil;
  dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_DELETE, watching);
  dispatch_source_set_event_handler(s, changed);
  dispatch_source_set_cancel_handler(s, ^{ close(fd); });
  return s;
}

/// Posts `config` when the file at `path` is written, replaced or created, once it rests. 0 when its folder cannot be watched.
uint64_t defi_program_watch(const uint8_t *text, size_t count) {
  NSString *path = defi_string(text, count);
  NSString *home = path.stringByDeletingLastPathComponent;
  [NSFileManager.defaultManager createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:nil];
  watching = dispatch_queue_create("defi.config", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_UTILITY, 0));
  static dispatch_block_t changed;
  dispatch_block_t follow = ^{
    if (file) dispatch_source_cancel(file);
    file = watched(path, changed);
    if (file) dispatch_resume(file);
  };
  changed = ^{
    uint64_t now = ++change;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), watching, ^{
      if (now != change) return;
      follow();
      defi_post(@"config");
    });
  };
  folder = watched(home, changed);
  if (!folder) return 0;
  // Read again once observed: a save can fall between the first read and now.
  dispatch_source_set_registration_handler(folder, changed);
  dispatch_resume(folder);
  dispatch_async(watching, follow);
  return 1;
}

/// Runs a script of the configuration from the home folder and leaves it be. Its error, or 0.
int32_t defi_program_spawn(const uint8_t *script, size_t count, const uint8_t *path, size_t pathCount) {
  @autoreleasepool {
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:[@"PATH=" stringByAppendingString:defi_string(path, pathCount)]];
    for (char **e = environ; *e; e++) if (strncmp(*e, "PATH=", 5)) [lines addObject:@(*e)];
    char **env = calloc(lines.count + 1, sizeof(char *));
    for (NSUInteger i = 0; i < lines.count; i++) env[i] = strdup(lines[i].UTF8String);
    char *argv[] = {"/bin/sh", "-c", strdup(defi_string(script, count).UTF8String), NULL};
    posix_spawn_file_actions_t files;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addchdir_np(&files, NSHomeDirectory().fileSystemRepresentation);
    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
    // Ignored signals are inherited: a script must still end on Control-C, on `kill` and on a closed pipe.
    sigset_t usual;
    sigemptyset(&usual);
    sigaddset(&usual, SIGINT);
    sigaddset(&usual, SIGTERM);
    sigaddset(&usual, SIGPIPE);
    posix_spawnattr_setsigdefault(&attributes, &usual);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawn_file_actions_addinherit_np(&files, STDOUT_FILENO);
    posix_spawn_file_actions_addinherit_np(&files, STDERR_FILENO);
    pid_t pid = 0;
    int failed = posix_spawn(&pid, argv[0], &files, &attributes, argv, env);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attributes);
    for (NSUInteger i = 0; i < lines.count; i++) free(env[i]);
    free(env);
    free(argv[2]);
    if (failed) return failed;
    dispatch_source_t end = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_event_handler(end, ^{
      waitpid(pid, NULL, 0);
      dispatch_source_cancel(end);
    });
    dispatch_resume(end);
    return 0;
  }
}

/// Under the fingers of a drag: the drop took another place.
void defi_program_tap(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternAlignment performanceTime:NSHapticFeedbackPerformanceTimeNow];
  });
}

/// Where the pointer is.
void defi_program_pointer(double *out, size_t room) {
  if (room < 2) return;
  CGPoint at = defi_pointer();
  out[0] = at.x;
  out[1] = at.y;
}

/// The folder of the running program, where `defi` lies too.
uint64_t defi_program_folder(void) { return defi_answer(NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent ?: @""); }
uint64_t defi_program_packaged(void) { return defi_runs_from_app(); }
uint64_t defi_program_captures(void) { return defi_capture_allowed(); }

/// Leaves at once: what had to be written is.
void defi_program_exit(uint64_t code) { exit((int)code); }
