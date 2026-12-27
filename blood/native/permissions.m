// Accessibility, Screen Recording, System Settings, and the window managers Defi competes with.
#import "chrome.h"
#import <libproc.h>

#pragma mark Accessibility

/// macOS 27.3 tells access to every app from access to some, with option names it only exports by symbol.
static NSDictionary *everyApp(void) {
  static NSDictionary *options;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    if (@available(macOS 27.3, *)) {
      CFBundleRef services = CFBundleGetBundleWithIdentifier(CFSTR("com.apple.ApplicationServices"));
      CFStringRef *target = services ? CFBundleGetDataPointerForName(services, CFSTR("kAXTrustedCheckOptionTargetBundleIdentifier")) : NULL;
      CFStringRef *all = services ? CFBundleGetDataPointerForName(services, CFSTR("kAXTrustedCheckTargetAllApplications")) : NULL;
      if (target && *target && all && *all) options = @{(__bridge id)*target: (__bridge id)*all};
    }
  });
  return options;
}

static BOOL trustedForEveryApp(BOOL prompt) {
  NSMutableDictionary *options = [NSMutableDictionary dictionaryWithDictionary:everyApp()];
  if (prompt) options[(__bridge id)kAXTrustedCheckOptionPrompt] = @YES;
  return options.count ? AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options) : AXIsProcessTrusted();
}

uint64_t defi_permits_accessibility(void) {
  @autoreleasepool { return (AXIsProcessTrusted() ? 1 : 0) | (trustedForEveryApp(NO) ? 2 : 0); }
}

/// Posts `accessibility-granted` once, at once or when the user grants it.
void defi_permits_watch(uint64_t prompt) {
  dispatch_async(dispatch_get_main_queue(), ^{
    static BOOL started;
    if (started) return;
    started = YES;
    if (trustedForEveryApp(NO)) { defi_post(@"accessibility-granted"); return; }
    __block NSTimer *timer;
    __block id token;
    void (^look)(void) = ^{
      if (!timer || !trustedForEveryApp(NO)) return;
      [timer invalidate];
      timer = nil;
      [NSDistributedNotificationCenter.defaultCenter removeObserver:token];
      defi_post(@"accessibility-granted");
    };
    // The notification is undocumented: only a hint to look sooner than the timer.
    token = [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"com.apple.accessibility.api" object:nil queue:NSOperationQueue.mainQueue
      usingBlock:^(NSNotification *n) { look(); }];
    timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { look(); }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    if (prompt) trustedForEveryApp(YES);
    look();
  });
}

void defi_permits_ask_accessibility(void) { dispatch_async(dispatch_get_main_queue(), ^{ trustedForEveryApp(YES); }); }

#pragma mark System Settings

/// macOS shows its prompt only while the choice was never made.
void defi_permits_ask_screen_recording(void) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    if (defi_runs_from_app() && !CGPreflightScreenCaptureAccess()) CGRequestScreenCaptureAccess();
  });
}

void defi_permits_open(const uint8_t *url, size_t count) {
  @autoreleasepool {
    NSURL *target = [NSURL URLWithString:defi_string(url, count)];
    if (target) dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:target]; });
  }
}

/// 1 when macOS tiles at the side edges, 2 more when it does at the menu bar.
uint64_t defi_permits_edge_tiling(void) {
  CFStringRef domain = CFSTR("com.apple.WindowManager");
  // Drops this process's copy, so a change in System Settings shows up.
  CFPreferencesAppSynchronize(domain);
  uint64_t on = 0;
  NSArray *keys = @[@"EnableTilingByEdgeDrag", @"EnableTopTilingByEdgeDrag"];
  for (NSUInteger i = 0; i < 2; i++) {
    id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)keys[i], domain));
    // A key never written keeps macOS's default: on.
    if (![value isKindOfClass:NSNumber.class] || [value boolValue]) on |= 1 << i;
  }
  return on;
}

#pragma mark Other window managers

static NSString *processName(pid_t pid) {
  char name[256];
  int length = proc_name(pid, name, sizeof name);
  return length > 0 ? [[NSString alloc] initWithBytes:name length:(NSUInteger)length encoding:NSUTF8StringEncoding] : nil;
}

/// A row for each app and process: process, bundle, name, process name. Apps come first.
uint64_t defi_permits_running(void) {
  @autoreleasepool {
    NSMutableArray *rows = [NSMutableArray new];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
      if (app.terminated || !app.bundleIdentifier.length) continue;
      [rows addObject:[@[@(app.processIdentifier).stringValue, defi_field(app.bundleIdentifier), defi_field(app.localizedName), @""] componentsJoinedByString:FIELD]];
    }
    int listed = proc_listallpids(NULL, 0);
    NSMutableData *pids = [NSMutableData dataWithLength:(NSUInteger)(MAX(listed, 0) + 64) * sizeof(pid_t)];
    int count = proc_listallpids(pids.mutableBytes, (int)pids.length);
    for (int i = 0; i < count; i++) {
      pid_t pid = ((pid_t *)pids.mutableBytes)[i];
      NSString *name = pid > 0 ? processName(pid) : nil;
      if (name) [rows addObject:[@[@(pid).stringValue, @"", @"", defi_field(name)] componentsJoinedByString:FIELD]];
    }
    return defi_answer([rows componentsJoinedByString:ROW]);
  }
}

uint64_t defi_permits_quit(uint64_t pid, const uint8_t *bundle, size_t bundleCount, const uint8_t *process, size_t processCount) {
  @autoreleasepool {
    NSString *wanted = defi_string(bundle, bundleCount), *name = defi_string(process, processCount);
    if (!wanted.length) return pid > 0 && name.length && [processName((pid_t)pid) isEqual:name] && kill((pid_t)pid, SIGTERM) == 0;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)pid];
    if (app.bundleIdentifier && !app.terminated && [app.bundleIdentifier caseInsensitiveCompare:wanted] == NSOrderedSame) return [app terminate];
    for (NSRunningApplication *other in [NSRunningApplication runningApplicationsWithBundleIdentifier:wanted]) if (!other.terminated && [other terminate]) return 1;
    return 0;
  }
}
