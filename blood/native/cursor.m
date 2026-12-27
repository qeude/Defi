// What lies under the cursor, and moving it. The answers are read by `cursor.blood`.
#import "input.h"

uint64_t defi_cursor_target(double left, double top, double width, double height, double x, double y, double moved, double input, double until, uint64_t pressed,
  double *out, size_t room);

static dispatch_queue_t lookQueue(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("defi.cursor", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INTERACTIVE, 0)); });
  return queue;
}

/// Banners and the open panel of Notification Center share one window over the whole display, so only Accessibility tells
/// them from the empty rest, which it answers for with its menu bar. No answer counts as content.
static BOOL onNotice(pid_t pid, CGPoint at) {
  AXUIElementRef app = AXUIElementCreateApplication(pid), found = NULL;
  AXUIElementSetMessagingTimeout(app, 0.1);
  AXError error = AXUIElementCopyElementAtPosition(app, at.x, at.y, &found);
  CFRelease(app);
  if (error || !found) return YES;
  AXUIElementSetMessagingTimeout(found, 0.1);
  NSString *role = defi_value(found, kAXRoleAttribute, NULL);
  CFRelease(found);
  return ![role isKindOfClass:NSString.class] || ![role isEqual:(id)kAXMenuBarRole];
}

/// Defi's own windows that take no clicks.
static NSSet<NSNumber *> *ghosts(void) {
  NSMutableSet *out = [NSMutableSet new];
  defi_on_main(^{ for (NSWindow *w in NSApp.windows) if (w.ignoresMouseEvents) [out addObject:@(w.windowNumber)]; });
  return out;
}

static NSSet<NSNumber *> *processes(NSString *bundle) {
  return [NSSet setWithArray:[[NSRunningApplication runningApplicationsWithBundleIdentifier:bundle] valueForKey:@"processIdentifier"]];
}

/// Posts `under`: the tag, the point, whether it is on a notice, then a row for each window from the front: number, whose,
/// layer, alpha, left, top, width, height, whether it is one of Defi's that takes no clicks, the bytes behind it, owner, title.
void defi_cursor_look(uint64_t tag, double x, double y, uint64_t at_cursor, uint64_t fresh) {
  dispatch_async(lookQueue(), ^{
    static NSArray<NSDictionary *> *list;
    static NSSet<NSNumber *> *docks, *centres, *passing;
    static double read;
    double now = defi_now();
    // Motions come 120 times a second.
    if (fresh || !list || now - read >= 0.05) {
      list = defi_window_list(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
      docks = processes(@"com.apple.dock");
      centres = processes(@"com.apple.notificationcenterui");
      passing = ghosts();
      read = now;
    }
    CGPoint at = CGPointMake(x, y);
    if (at_cursor) at = defi_pointer();
    pid_t centre = 0;
    NSMutableString *rows = [NSMutableString new];
    for (NSDictionary *w in list) {
      CGRect frame;
      if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &frame)) continue;
      NSNumber *pid = w[(id)kCGWindowOwnerPID], *id = w[(__bridge NSString *)kCGWindowNumber];
      BOOL own = pid.intValue == getpid(), notices = [centres containsObject:pid];
      if (notices && [w[(__bridge NSString *)kCGWindowLayer] intValue] > 0 && CGRectContainsPoint(frame, at)) centre = pid.intValue;
      [rows appendFormat:@"\x1e%@\x1f%@\x1f%@\x1f%@\x1f%.17g\x1f%.17g\x1f%.17g\x1f%.17g\x1f%d\x1f%@\x1f%@\x1f%@", id, own ? @"own" : notices ? @"centre" : [docks containsObject:pid] ? @"dock" : @"",
        w[(__bridge NSString *)kCGWindowLayer] ?: @0, w[(__bridge NSString *)kCGWindowAlpha] ?: @1, frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
        own && [passing containsObject:id], w[(__bridge NSString *)kCGWindowMemoryUsage] ?: @"", defi_field(w[(__bridge NSString *)kCGWindowOwnerName]), defi_field(w[(__bridge NSString *)kCGWindowName])];
    }
    BOOL notice = centre && onNotice(centre, at);
    defi_post([NSString stringWithFormat:@"under\x1f%llu\x1f%.17g\x1f%.17g\x1f%d%@", tag, at.x, at.y, notice, rows]);
  });
}

static atomic_ullong applied, skipped, failed;

static BOOL anyButton(void) {
  if (defi_left_is_down()) return YES;
  for (CGMouseButton b = 1; b < 32; b++) if (CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, b)) return YES;
  return NO;
}

/// Brings the cursor to the middle of a frame it is out of, unless something newer than `at` happened.
void defi_cursor_warp(double x, double y, double width, double height, double at) {
  static atomic_ullong latest;
  uint64_t turn = atomic_fetch_add(&latest, 1) + 1;
  dispatch_async(dispatch_get_main_queue(), ^{
    double to[2], input, moved;
    defi_latest_input(&input, &moved);
    CGPoint now = defi_pointer();
    BOOL goes = atomic_load(&latest) == turn && defi_cursor_target(x, y, width, height, now.x, now.y, moved, input, at, anyButton(), to, 2);
    if (!goes) { atomic_fetch_add(&skipped, 1); return; }
    // Otherwise macOS ignores the mouse for a quarter second after a warp.
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
    if (source) { CGEventSourceSetLocalEventsSuppressionInterval(source, 0); CFRelease(source); }
    CGError error = CGWarpMouseCursorPosition(CGPointMake(to[0], to[1]));
    CGAssociateMouseAndMouseCursorPosition(true);
    atomic_fetch_add(error ? &failed : &applied, 1);
  });
}

void defi_cursor_counts(uint64_t *out, size_t room) {
  if (room < 3) return;
  out[0] = atomic_load(&applied); out[1] = atomic_load(&skipped); out[2] = atomic_load(&failed);
}
