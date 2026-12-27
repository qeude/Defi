// Gives the keyboard to a window, on one queue: a newer request ends the wait of an older one.
#import "mac.h"

void defi_cards_focus(uint64_t window, uint64_t leaving);

static const float QUICK_SECONDS = 0.016;
static atomic_ullong latestFocus, cancelledFocus;
static _Atomic double latestInput, latestRequest, latestSwitch;

/// Called as input arrives, before Blood reads it: a focus under way must see it at once.
void defi_note_input(double at, BOOL asks, BOOL switches) {
  _Atomic double *times[] = {&latestInput, asks ? &latestRequest : NULL, switches ? &latestSwitch : NULL};
  for (int i = 0; i < 3; i++) {
    if (!times[i]) continue;
    double seen = atomic_load(times[i]);
    while (seen < at && !atomic_compare_exchange_weak(times[i], &seen, at)) {}
  }
}

static dispatch_queue_t focusQueue(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("defi.focus.write", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INITIATED, 0)); });
  return queue;
}

/// Retained, as its app may forget the window meanwhile.
static AXUIElementRef copyRef(pid_t pid, uint64_t token) CF_RETURNS_RETAINED {
  App *app = defi_app(pid, NO);
  Element *e = app ? defi_element(app, token) : nil;
  return e ? (AXUIElementRef)CFRetain(e->ref) : NULL;
}

/// A window Defi does not manage, or none when its app does not name it.
static AXUIElementRef copyNumbered(AXUIElementRef app, uint64_t number) CF_RETURNS_RETAINED {
  AXUIElementSetMessagingTimeout(app, READ_SECONDS);
  for (id window in defi_value(app, kAXWindowsAttribute, NULL)) {
    AXUIElementRef ref = (__bridge AXUIElementRef)window;
    AXUIElementSetMessagingTimeout(ref, READ_SECONDS);
    if (defi_window_number(ref) == number) return (AXUIElementRef)CFRetain(ref);
  }
  return NULL;
}

/// `busy`: the app did not answer in time.
static BOOL hasFocus(AXUIElementRef window, AXUIElementRef app, BOOL *busy) {
  AXError error;
  id focused = defi_value(window, kAXFocusedAttribute, &error);
  *busy = error == kAXErrorCannotComplete;
  if (*busy) return NO;
  if ([focused isKindOfClass:NSNumber.class] && [focused boolValue]) return YES;
  // The main window alone does not say where the keys go.
  id key = defi_value(app, kAXFocusedWindowAttribute, &error);
  *busy = error == kAXErrorCannotComplete;
  return key && CFEqual((__bridge CFTypeRef)key, window);
}

/// The process of the frontmost ordinary window, on one display when it has a size.
static pid_t frontmostOwner(CGRect display) {
  NSArray<NSDictionary *> *list = defi_window_list(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
  for (NSDictionary *w in list) {
    pid_t pid = [w[(id)kCGWindowOwnerPID] intValue];
    if ([w[(id)kCGWindowLayer] intValue] || pid == getpid()) continue;
    CGRect frame;
    if (!CGRectIsEmpty(display) && (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &frame) || !CGRectIntersectsRect(frame, display))) continue;
    return pid;
  }
  return 0;
}

static BOOL activate(pid_t pid, AXUIElementRef app) {
  AXUIElementRef system = AXUIElementCreateSystemWide();
  AXError error = AXUIElementSetAttributeValue(system, kAXFocusedApplicationAttribute, app);
  CFRelease(system);
  if (!error || [[NSRunningApplication runningApplicationWithProcessIdentifier:pid] activateWithOptions:0]) return YES;
  // macOS refuses to activate another app while Defi is an ordinary inactive one, as with Settings open.
  AXUIElementSetMessagingTimeout(app, READ_SECONDS);
  return !AXUIElementSetAttributeValue(app, kAXFrontmostAttribute, kCFBooleanTrue);
}

static AXError raise_(AXUIElementRef window, float seconds) {
  defi_hold_timeout(window, seconds);
  AXError error = defi_ax_write(window, ^{ return AXUIElementPerformAction(window, kAXRaiseAction); });
  defi_drop_timeout(window, seconds);
  return error;
}

/// Gives the keyboard to a window. Fields: request, process, token (0 for the app
/// alone, or # and the number of a window Defi does not manage), selects it, checks it, activates
/// its app, newest input it may follow or nothing, what cancels it (0 any input, 1 a request, 2 what can ask for another window), its display, then the windows to
/// bring over it, `process:token` separated by commas. `focused`: request, result, start, end, milliseconds spent
/// selecting, activating, waiting for the app, and raising other windows.
void defi_mac_focus(const uint8_t *text, size_t size) {
  @autoreleasepool {
    NSArray<NSString *> *f = [defi_string(text, size) componentsSeparatedByString:FIELD];
    uint64_t request = strtoull(f[0].UTF8String, NULL, 10), token = strtoull(f[2].UTF8String, NULL, 10), number = [f[2] hasPrefix:@"#"] ? strtoull(f[2].UTF8String + 1, NULL, 10) : 0;
    pid_t pid = f[1].intValue;
    BOOL selects = f[3].boolValue, checks = f[4].boolValue, activates = f[5].boolValue, guarded = f[6].length > 0;
    _Atomic double *stops = f[7].intValue == 1 ? &latestRequest : f[7].intValue == 2 ? &latestSwitch : &latestInput;
    double until = f[6].doubleValue;
    NSArray<NSString *> *n = [f[8] componentsSeparatedByString:@","];
    CGRect display = n.count == 4 ? CGRectMake(n[0].doubleValue, n[1].doubleValue, n[2].doubleValue, n[3].doubleValue) : CGRectZero;
    NSArray<NSString *> *over = f[9].length ? [f[9] componentsSeparatedByString:@","] : @[];
    atomic_store(&latestFocus, request);
    dispatch_async(focusQueue(), ^{
      BOOL (^newest)(void) = ^{ return (BOOL)(atomic_load(&latestFocus) == request); };
      BOOL (^wanted)(void) = ^{ return (BOOL)(atomic_load(&cancelledFocus) != request && (!guarded || atomic_load(stops) <= until)); };
      BOOL (^current)(void) = ^{ return (BOOL)(newest() && wanted()); };
      double started = defi_now(), selecting = 0, activating = 0, waiting = 0, raising = 0;
      BOOL changed = NO, cancelled = !current(), active = YES, activated = NO;
      AXUIElementRef app = AXUIElementCreateApplication(pid), window = token ? copyRef(pid, token) : number ? copyNumbered(app, number) : NULL;
      BOOL selected = !window;
      if (token && !window) {
        CFRelease(app);
        defi_post([NSString stringWithFormat:@"focused\x1f%llu\x1f" "failed\x1f%.6f\x1f%.6f\x1f" "0\x1f" "0\x1f" "0\x1f" "0", request, started, defi_now()]);
        return;
      }
      AXUIElementSetMessagingTimeout(app, QUICK_SECONDS);
      cancelled = !current();
      if (!cancelled && window) {
        BOOL busy = NO, focused = YES;
        if (selects || checks) {
          defi_hold_timeout(window, QUICK_SECONDS);
          focused = hasFocus(window, app, &busy);
          defi_drop_timeout(window, QUICK_SECONDS);
          cancelled = !current();
        }
        if (!focused) {
          // A busy app answers late whatever it is asked: more short questions only add their waits.
          for (int i = busy ? 1 : 0; i < 2 && !selected && !cancelled; i++) {
            float seconds = i ? READ_SECONDS : QUICK_SECONDS;
            defi_hold_timeout(window, seconds);
            if (!defi_ax_write(window, ^{ return AXUIElementSetAttributeValue(window, kAXMainAttribute, kCFBooleanTrue); })) selected = changed = YES;
            else if (current() && !defi_ax_write(window, ^{ return AXUIElementPerformAction(window, kAXRaiseAction); })) selected = changed = YES;
            defi_drop_timeout(window, seconds);
            cancelled = !current();
          }
        } else {
          selected = YES;
        }
        selecting = (defi_now() - started) * 1000;
      }
      if (!cancelled && (activates || ![NSRunningApplication runningApplicationWithProcessIdentifier:pid].active)) {
        double from = defi_now();
        activated = YES;
        active = activate(pid, app);
        changed = changed || active;
        activating = (defi_now() - from) * 1000;
        cancelled = !current();
      }
      if (!cancelled && selected && active) {
        BOOL again = NO;
        if (activated && (selects || over.count)) {
          // Activation returns before the app's windows come forward; one raised before that lands under them.
          double from = defi_now();
          while (current() && defi_now() - from < 0.25 && frontmostOwner(over.count ? display : CGRectZero) != pid) usleep(8000);
          waiting = (defi_now() - from) * 1000;
          // Activation can bring back the window the app had before.
          if (window && selects && current()) {
            BOOL busy;
            defi_hold_timeout(window, QUICK_SECONDS);
            again = !hasFocus(window, app, &busy);
            defi_drop_timeout(window, QUICK_SECONDS);
          }
        }
        if (again) {
          selected = !raise_(window, QUICK_SECONDS) || (current() && !raise_(window, READ_SECONDS));
        }
        cancelled = !current();
        double from = defi_now();
        for (NSString *item in over) {
          if (cancelled) break;
          NSArray<NSString *> *parts = [item componentsSeparatedByString:@":"];
          AXUIElementRef other = copyRef(parts[0].intValue, strtoull(parts[1].UTF8String, NULL, 10));
          if (other) {
            raise_(other, QUICK_SECONDS);
            CFRelease(other);
          }
          cancelled = !current();
        }
        raising = (defi_now() - from) * 1000;
      }
      if (window) CFRelease(window);
      CFRelease(app);
      BOOL last = newest(), welcome = wanted();
      NSString *result = changed && last && !welcome ? @"cancelled-after-input" : changed && !last ? @"superseded-after" : changed && cancelled ? @"cancelled-after"
        : !last ? @"superseded" : cancelled || !welcome ? @"cancelled" : selected && active ? (changed ? @"completed" : @"unchanged") : changed ? @"failed-after" : @"failed";
      defi_post([NSString stringWithFormat:@"focused\x1f%llu\x1f%@\x1f%.6f\x1f%.6f\x1f%.3f\x1f%.3f\x1f%.3f\x1f%.3f", request, result, started, defi_now(), selecting, activating, waiting, raising]);
    });
  }
}

/// Opens the Space of a fullscreen video, whose browser window stays on the desktop. An app that does not name the
/// video's window (Safari) leaves the keyboard to its card: raising the browser would only cover it.
void defi_mac_enter_video(uint64_t pid, uint64_t video, uint64_t card) {
  uint64_t request = atomic_load(&latestFocus);
  double asked = atomic_load(&latestInput);
  dispatch_async(focusQueue(), ^{
    BOOL (^current)(void) = ^{ return (BOOL)(atomic_load(&latestFocus) == request && atomic_load(&latestInput) <= asked); };
    AXUIElementRef app = AXUIElementCreateApplication((pid_t)pid);
    AXUIElementSetMessagingTimeout(app, READ_SECONDS);
    id shown = nil;
    for (id window in defi_value(app, kAXWindowsAttribute, NULL)) {
      AXUIElementRef ref = (__bridge AXUIElementRef)window;
      AXUIElementSetMessagingTimeout(ref, READ_SECONDS);
      if (defi_window_number(ref) == video && [defi_value(ref, CFSTR("AXFullScreen"), NULL) isEqual:@YES]) { shown = window; break; }
    }
    CFRelease(app);
    if (!current()) return;
    if (!shown) { defi_cards_focus(card, 0); return; }
    AXUIElementSetAttributeValue((__bridge AXUIElementRef)shown, kAXMainAttribute, kCFBooleanTrue);
    AXUIElementPerformAction((__bridge AXUIElementRef)shown, kAXRaiseAction);
    if (current()) [[NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)pid] activateWithOptions:0];
  });
}

void defi_mac_cancel_focus(uint64_t request) { atomic_store(&cancelledFocus, request); }

/// Retires the request under way, whatever it is.
void defi_mac_drop_focus(uint64_t request) { atomic_store(&latestFocus, request); }

/// Brings windows forward, the last one on top, without activating their apps.
void defi_mac_raise(const uint8_t *text, size_t size) {
  NSArray<NSString *> *items = size ? [defi_string(text, size) componentsSeparatedByString:@","] : @[];
  // One at a time, or an older batch could end over a newer one.
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("defi.raise", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
  dispatch_async(queue, ^{
    for (NSString *item in items) {
      NSArray<NSString *> *parts = [item componentsSeparatedByString:@":"];
      AXUIElementRef window = copyRef(parts[0].intValue, strtoull(parts[1].UTF8String, NULL, 10));
      if (!window) continue;
      raise_(window, QUICK_SECONDS);
      CFRelease(window);
    }
  });
}
