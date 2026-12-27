// What happens to the Mac: displays, Spaces, sleep, and the pointer.
#import "borders.h"

static void post(NSString *what) { defi_post([NSString stringWithFormat:@"%@\x1f%.6f", what, defi_now()]); }

static void reconfigured(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *context) {
  // The begin callback comes before every change; the matching end callback carries it.
  if (flags & kCGDisplayBeginConfigurationFlag || !(flags & ~kCGDisplayBeginConfigurationFlag)) return;
  dispatch_async(dispatch_get_main_queue(), ^{ post(@"screens"); });
}

static void windowShown(uint32_t event, void *data, size_t length, void *context) {
  if (!data || length < 12) return;
  uint32_t window;
  // The Space's number comes first.
  memcpy(&window, (char *)data + 8, sizeof window);
  double at = defi_now();
  // First: Blood reads the whole desktop for the other, and the window would show at macOS's place meanwhile.
  defi_opening_shown(window);
  defi_post([NSString stringWithFormat:@"window-shown\x1f%.6f\x1f%u", at, window]);
}

static void windowAnimates(uint32_t event, void *data, size_t length, void *context) {
  defi_borders_animates();
  post(@"window-animates");
}

static void pointer(NSEvent *event) {
  CGEventRef e = event.CGEvent;
  int64_t window = e ? CGEventGetIntegerValueField(e, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent) : event.windowNumber;
  CGPoint at = e ? CGEventGetLocation(e) : CGPointZero;
  NSEventModifierFlags held = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift);
  BOOL left = event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeLeftMouseDragged || event.type == NSEventTypeLeftMouseUp;
  if (left) defi_borders_press(event.type);
  defi_post([NSString stringWithFormat:@"mouse\x1f%.6f\x1f%lu\x1f%ld\x1f%lld\x1f%.17g\x1f%.17g\x1f%d\x1f%d\x1f%ld", event.timestamp, (unsigned long)event.type, (long)event.buttonNumber,
    window, at.x, at.y, held != 0, left && event.subtype == NSEventSubtypeTouch, event.type == NSEventTypeLeftMouseDown ? (long)event.clickCount : 0]);
}

void defi_events_start(void) {
  NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
  NSDictionary<NSString *, NSString *> *names = @{
    NSWorkspaceActiveSpaceDidChangeNotification: @"space", NSWorkspaceWillSleepNotification: @"will-sleep", NSWorkspaceDidWakeNotification: @"did-wake",
    NSWorkspaceScreensDidSleepNotification: @"screens-sleep", NSWorkspaceScreensDidWakeNotification: @"screens-wake",
    NSWorkspaceSessionDidResignActiveNotification: @"session-left", NSWorkspaceSessionDidBecomeActiveNotification: @"session-back",
  };
  for (NSString *name in names) {
    [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { post(names[name]); }];
  }
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:nil
                                              usingBlock:^(NSNotification *n) { post(@"screens"); }];
  CGDisplayRegisterReconfigurationCallback(reconfigured, NULL);
  int32_t (*notify)(void (*)(uint32_t, void *, size_t, void *), uint32_t, void *) = defi_skylight("SLSRegisterNotifyProc", "CGSRegisterNotifyProc");
  if (notify) {
    notify(windowShown, 1325, NULL);
    notify(windowAnimates, 1327, NULL);
  }
  [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp | NSEventMaskRightMouseDown
    | NSEventMaskRightMouseUp | NSEventMaskOtherMouseDown | NSEventMaskOtherMouseUp handler:^(NSEvent *event) { pointer(event); }];
}

/// Whether the login session is on this screen, and whether a display is awake: "11", "10"…
uint64_t defi_mac_session(void) {
  NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
  id console = session[(id)kCGSessionOnConsoleKey], login = session[(id)kCGSessionLoginDoneKey];
  BOOL active = (!console || [console boolValue]) && (!login || [login boolValue]), awake = YES;
  CGDirectDisplayID displays[32];
  uint32_t count = 0;
  if (!CGGetOnlineDisplayList(32, displays, &count) && count) {
    awake = NO;
    for (uint32_t i = 0; i < count; i++) awake = awake || !CGDisplayIsAsleep(displays[i]);
  }
  return (active ? 2 : 0) | (awake ? 1 : 0);
}
