// What both programs ask macOS about the machine, the app and its processes.
#import <Foundation/Foundation.h>
#import <ServiceManagement/ServiceManagement.h>
#import <libproc.h>
#import <spawn.h>
__asm__(".linker_option \"-framework\", \"Foundation\"");
__asm__(".linker_option \"-framework\", \"ServiceManagement\"");

extern char **environ;

static NSString *text(const uint8_t *bytes, size_t count) {
  return [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding] ?: @"";
}

static uint64_t copyOut(NSString *value, uint8_t *out, size_t room) {
  NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
  if (data.length > room) return 0;
  memcpy(out, data.bytes, data.length);
  return data.length;
}

uint64_t defi_host_temp_dir(uint8_t *out, size_t room) {
  @autoreleasepool { return copyOut(NSTemporaryDirectory(), out, room); }
}

uint64_t defi_host_user(void) { return getuid(); }

uint64_t defi_host_process(void) { return (uint64_t)getpid(); }

/// `path` from the root, without `.`, `..` or links on the way that exist.
uint64_t defi_host_absolute(const uint8_t *path, size_t count, uint8_t *out, size_t room) {
  @autoreleasepool { return copyOut([NSURL fileURLWithPath:text(path, count)].absoluteURL.path, out, room); }
}

/// The version, build and commit of the app at `path`, or of this one, a line each.
uint64_t defi_host_version(const uint8_t *path, size_t count, uint8_t *out, size_t room) {
  @autoreleasepool {
    NSBundle *bundle = count ? [NSBundle bundleWithPath:text(path, count)] : NSBundle.mainBundle;
    NSString *(^value)(NSString *) = ^(NSString *key) {
      id found = [bundle objectForInfoDictionaryKey:key];
      return [found isKindOfClass:NSString.class] ? (NSString *)found : @"";
    };
    return copyOut([@[value(@"CFBundleShortVersionString"), value(@"CFBundleVersion"), value(@"DefiGitCommit")]
      componentsJoinedByString:@"\n"], out, room);
  }
}

uint64_t defi_host_system(uint8_t *out, size_t room) {
  @autoreleasepool { return copyOut(NSProcessInfo.processInfo.operatingSystemVersionString, out, room); }
}

uint64_t defi_host_system_at_least(uint64_t major, uint64_t minor) {
  return [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){(NSInteger)major, (NSInteger)minor, 0}];
}

/// Now, as `2026-01-31T09:30:00Z`.
uint64_t defi_host_date(uint8_t *out, size_t room) {
  @autoreleasepool { return copyOut([[NSISO8601DateFormatter new] stringFromDate:NSDate.date], out, room); }
}

uint64_t defi_host_process_count(const uint8_t *name, size_t count) {
  int listed = proc_listallpids(NULL, 0);
  if (listed <= 0) return 0;
  size_t room = (size_t)listed + 16;
  pid_t *pids = calloc(room, sizeof(pid_t));
  int filled = proc_listallpids(pids, (int)(room * sizeof(pid_t)));
  uint64_t found = 0;
  for (int i = 0; i < filled; i++) {
    char own[256];
    int length = pids[i] > 0 ? proc_name(pids[i], own, sizeof own) : 0;
    if (length > 0 && (size_t)length == count && memcmp(own, name, count) == 0) found++;
  }
  free(pids);
  return found;
}

uint64_t defi_host_can_run(const uint8_t *path, size_t count) {
  @autoreleasepool { return access(text(path, count).fileSystemRepresentation, X_OK) == 0; }
}

/// Runs a program to its end with this terminal; `args` are split by NULs. Returns its exit status, or -1.
int64_t defi_host_run(const uint8_t *args, size_t count, uint64_t silent) {
  @autoreleasepool {
    NSArray<NSString *> *parts = [text(args, count) componentsSeparatedByString:@"\0"];
    char **argv = calloc(parts.count + 1, sizeof(char *));
    for (NSUInteger i = 0; i < parts.count; i++) argv[i] = strdup(parts[i].UTF8String);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    if (silent) {
      posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
      posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    }
    pid_t pid = 0;
    int failed = posix_spawn(&pid, argv[0], &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    for (NSUInteger i = 0; i < parts.count; i++) free(argv[i]);
    free(argv);
    if (failed) return -1;
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) if (errno != EINTR) return -1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
  }
}

/// 0 not registered, 1 enabled, 2 waits for approval, 3 not found.
uint64_t defi_host_login_item(void) { return (uint64_t)SMAppService.mainAppService.status; }

/// Writes why it failed, or nothing.
uint64_t defi_host_set_login_item(uint64_t on, uint8_t *out, size_t room) {
  @autoreleasepool {
    NSError *error = nil;
    BOOL done = on ? [SMAppService.mainAppService registerAndReturnError:&error] : [SMAppService.mainAppService unregisterAndReturnError:&error];
    return done ? 0 : copyOut(error.localizedDescription ?: @"unknown error", out, room);
  }
}

void defi_host_open_login_items(void) { [SMAppService openSystemSettingsLoginItems]; }

/// Becomes another program in `directory`, with `first` ahead of its PATH. Returns only why it could not.
int64_t defi_host_become(const uint8_t *args, size_t count, const uint8_t *directory, size_t directoryCount, const uint8_t *first, size_t firstCount) {
  NSArray<NSString *> *parts = [text(args, count) componentsSeparatedByString:@"\0"];
  char **argv = calloc(parts.count + 1, sizeof(char *));
  for (NSUInteger i = 0; i < parts.count; i++) argv[i] = strdup(parts[i].UTF8String);
  if (chdir(text(directory, directoryCount).fileSystemRepresentation) != 0) return errno;
  const char *path = getenv("PATH");
  setenv("PATH", [NSString stringWithFormat:@"%@:%s", text(first, firstCount), path ?: ""].UTF8String, 1);
  execvp(argv[0], argv);
  return errno;
}
