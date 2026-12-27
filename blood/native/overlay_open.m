// Windows that open: the screen holds still from when macOS makes one until the layout opens it in its slot, instead of
// macOS drawing it over the others first. This file says what each one is; Blood decides.
#import "overlay_presenter.h"
#import <Carbon/Carbon.h>
__asm__(".linker_option \"-framework\", \"Carbon\"");

/// Created windows Blood has not answered about yet, by the number of their opening.
static NSMutableDictionary<NSNumber *, id> *created;
static uint64_t openings;

/// An input method, such as Japanese, among the enabled sources while keys are typed: its candidate list opens in the
/// app typed into, and holding the screen for it flickered at every conversion. Main thread only, as other TIS reads.
static BOOL typesWithInputMethod(void) {
  if (CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGEventKeyDown) > 1) return NO;
  NSArray *sources = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)@{(__bridge id)kTISPropertyInputSourceCategory: (__bridge id)kTISCategoryKeyboardInputSource}, NO));
  for (id source in sources) {
    CFStringRef type = TISGetInputSourceProperty((__bridge TISInputSourceRef)source, kTISPropertyInputSourceType);
    if (type && !CFEqual(type, kTISTypeKeyboardLayout)) return YES;
  }
  return NO;
}

static BOOL isRegular(pid_t pid) { return [NSRunningApplication runningApplicationWithProcessIdentifier:pid].activationPolicy == NSApplicationActivationPolicyRegular; }

static BOOL boundsOf(NSDictionary *window, CGRect *frame) {
  id bounds = window[(id)kCGWindowBounds];
  return bounds && CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bounds, frame);
}

/// Unknown or empty bounds prove nothing: a new window can be read before it has a size.
static BOOL isSmall(NSDictionary *window) {
  CGRect frame;
  return boundsOf(window, &frame) && !CGRectIsEmpty(frame) && (frame.size.width <= 100 || frame.size.height <= 100);
}

static NSDictionary *describe(uint32_t window) { return window ? defi_describe(@[@(window)]).firstObject : nil; }

static BOOL floatsAbove(uint32_t window) { return [describe(window)[(id)kCGWindowLayer] intValue] > 0; }

static BOOL showsOnStrip(uint32_t window) {
  NSDictionary *w = describe(window);
  CGRect frame;
  return [w[(id)kCGWindowIsOnscreen] boolValue] && ![w[(id)kCGWindowLayer] intValue] && boundsOf(w, &frame) && !CGRectIsEmpty(frame) && !isSmall(w);
}

/// The standard windows WindowServer shows for an app.
static NSSet<NSNumber *> *shownBy(pid_t pid) {
  NSMutableSet *out = [NSMutableSet new];
  for (ShownWindow *w in defi_shown_windows()) if (w->pid == pid && !w->layer && w->frame.size.width > 100 && w->frame.size.height > 100) [out addObject:@(w->id)];
  return out;
}

static void tellShown(uint64_t opening, uint32_t window, NSDictionary *w, BOOL types) {
  pid_t pid = [w[(id)kCGWindowOwnerPID] intValue];
  CGRect frame;
  // The event still comes once the permission is revoked, when no layout can follow.
  if (pid == getpid() || !boundsOf(w, &frame) || !isRegular(pid) || !AXIsProcessTrusted()) return;
  defi_post([NSString stringWithFormat:@"overlay-shown" FIELD @"%llu" FIELD @"%d" FIELD @"%u" FIELD @"%.6f" FIELD @"%@" FIELD @"%d" FIELD @"%f" FIELD @"%d" FIELD @"%@", opening, pid, window,
                                       defi_now(), defi_frame(frame), [w[(id)kCGWindowLayer] intValue], [w[(id)kCGWindowAlpha] doubleValue], types, defi_traits_rows(@[@(window)])]);
}

static void tellComing(uint64_t opening, pid_t pid, NSNumber *window, BOOL busy, BOOL types, BOOL launching, NSString *traits) {
  defi_post([NSString stringWithFormat:@"overlay-coming" FIELD @"%llu" FIELD @"%d" FIELD @"%@" FIELD @"%.6f" FIELD @"%d" FIELD @"%d" FIELD @"%d" FIELD @"%@", opening, pid, window, defi_now(), busy, types, launching, traits]);
}

/// The new windows of this app, which have no size yet, and those `followed`.
static NSArray<NSDictionary *> *newWindows(pid_t pid, NSArray<NSNumber *> *followed) {
  NSArray *all = CFBridgingRelease(CGWindowListCreate(kCGWindowListOptionAll, kCGNullWindowID));
  NSMutableArray<NSNumber *> *newest = [NSMutableArray new];
  for (CFIndex i = 0; i < (CFIndex)all.count; i++) [newest addObject:@((uint32_t)(uintptr_t)CFArrayGetValueAtIndex((__bridge CFArrayRef)all, i))];
  // Numbers only grow. Describing every window takes 10 ms.
  [newest sortUsingSelector:@selector(compare:)];
  if (newest.count > 12) [newest removeObjectsInRange:NSMakeRange(0, newest.count - 12)];
  for (NSNumber *window in followed) if (![newest containsObject:window]) [newest addObject:window];
  NSMutableArray *out = [NSMutableArray new];
  for (NSDictionary *w in defi_describe(newest)) {
    CGRect frame;
    if ([w[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid || !boundsOf(w, &frame)) continue;
    if ([followed containsObject:w[(__bridge NSString *)kCGWindowNumber]] || (![w[(__bridge NSString *)kCGWindowIsOnscreen] boolValue] && CGRectIsEmpty(frame))) [out addObject:w];
  }
  return out;
}

/// A window with a sheet, or about to go fullscreen, has neither of these: what its app makes then is no new column.
static BOOL isBusy(pid_t pid) {
  for (NSNumber *window in shownBy(pid)) {
    NSArray<NSString *> *traits = [defi_traits_rows(@[window]) componentsSeparatedByString:FIELD];
    uint64_t tags = traits.count > 2 ? strtoull(traits[2].UTF8String, NULL, 10) : 0;
    if (tags & 1ull << 57 && !(tags & 0x400400)) return YES;
  }
  return NO;
}

/// The app whose window Blood asked about last: it is followed no more.
static _Atomic pid_t opened;

/// An app has a window made 20 to 50 ms before it shows it. WindowServer tells of that too late to hide the first frame,
/// and answers nobody while it prepares one, so Blood hears of each step. `window`: the one an event told of, or 0.
/// `launching`: nothing announces the first windows of an app that has no Accessibility observer yet.
static void followNew(uint64_t opening, pid_t pid, uint32_t window, BOOL types, BOOL launching) {
  if (launching) opened = 0;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    NSMutableDictionary<NSNumber *, NSString *> *said = [NSMutableDictionary new];
    NSMutableSet<NSNumber *> *shown = [NSMutableSet new];
    BOOL busy = !launching && isBusy(pid);
    double began = defi_now(), until = began + (launching ? 1 : 0.12);
    for (; defi_now() < until && !(launching && opened == pid); usleep(launching ? 8000 : 1000)) {
      @autoreleasepool {
        NSMutableSet *closed = [NSMutableSet setWithArray:said.allKeys];
        for (NSDictionary *w in newWindows(pid, window ? [said.allKeys arrayByAddingObject:@(window)] : said.allKeys)) {
          NSNumber *id = w[(__bridge NSString *)kCGWindowNumber];
          [closed removeObject:id];
          if ([w[(__bridge NSString *)kCGWindowIsOnscreen] boolValue]) {
            if ([shown containsObject:id]) continue;
            [shown addObject:id];
            said[id] = said[id] ?: @"";
            tellShown(opening, id.unsignedIntValue, w, types);
            if (!launching) return;
            continue;
          }
          NSString *traits = defi_traits_rows(@[id]);
          if ([said[id] isEqual:traits]) continue;
          BOOL strip = ![w[(__bridge NSString *)kCGWindowLayer] intValue];
          // Font Book shows its window half a second after it makes it.
          if (launching && strip && !said[id]) until = MIN(defi_now() + 0.8, began + 2);
          said[id] = traits;
          if (strip) tellComing(opening, pid, id, busy, types, launching, traits);
        }
        // Closed before it showed, as when an app hands over to its running copy and quits.
        for (NSNumber *id in closed) {
          [said removeObjectForKey:id];
          if (![shown containsObject:id]) tellComing(opening, pid, id, busy, types, launching, @"");
        }
      }
    }
    defi_post([NSString stringWithFormat:@"overlay-opening" FIELD @"%llu" FIELD @"never" FIELD @"0" FIELD FIELD @"%d", opening, pid]);
  });
}

/// An app starts: its first windows are looked for in WindowServer, which has them about 0.1 s before they show.
void defi_opening_launched(uint64_t pid) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (defi_overlay_enabled() && (pid_t)pid != getpid() && AXIsProcessTrusted()) followNew(++openings, (pid_t)pid, 0, typesWithInputMethod(), YES);
  });
}

/// WindowServer's number of a window that has one, and the app it says it is.
void defi_opening_created(pid_t pid, AXUIElementRef ref) {
  if (!defi_overlay_enabled()) return;
  created = created ?: [NSMutableDictionary new];
  uint64_t opening = ++openings;
  created[@(opening)] = (__bridge id)ref;
  double at = defi_now();
  // Defi's own panels are no columns; its Settings window is.
  BOOL standard = pid != getpid() || [defi_value(ref, kAXSubroleAttribute, NULL) isEqual:(__bridge NSString *)kAXStandardWindowSubrole];
  BOOL tiles = standard && isRegular(pid), types = typesWithInputMethod();
  void (^tellBlood)(void) = ^{
    uint32_t window = defi_window_number(ref);
    defi_post([NSString stringWithFormat:@"overlay-created" FIELD @"%llu" FIELD @"%d" FIELD @"%u" FIELD @"%.6f" FIELD @"%d" FIELD @"%d" FIELD @"%d", opening, pid, window, at, tiles, floatsAbove(window), types]);
  };
  if (pid == getpid()) return tellBlood();
  if (tiles) followNew(++openings, pid, 0, types, NO);
  // Aside: the app names its window once it is done making it, some 50 ms later, and WindowServer shows it meanwhile.
  CFRetain(ref);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    @autoreleasepool {
      AXUIElementSetMessagingTimeout(ref, READ_SECONDS);
      tellBlood();
      CFRelease(ref);
    }
  });
}

/// WindowServer shows a window up to 100 ms before Accessibility reports it, or alone for the first one of an app.
void defi_opening_shown(uint32_t window) {
  if (!defi_overlay_enabled() || [NSApp windowWithWindowNumber:window]) return;
  uint64_t opening = ++openings;
  BOOL types = typesWithInputMethod();
  NSDictionary *w = describe(window);
  if ([w[(id)kCGWindowIsOnscreen] boolValue]) return tellShown(opening, window, w, types);
  // The event can also come as the window is made. One that never shows is on a Space that is not showing: nothing here
  // moves for it.
  pid_t pid = [w[(id)kCGWindowOwnerPID] intValue];
  if (w && pid != getpid() && isRegular(pid) && AXIsProcessTrusted()) followNew(opening, pid, window, types, NO);
}

static NSArray *attributes(AXUIElementRef ref, NSArray *names) {
  CFArrayRef values = NULL;
  AXUIElementSetMessagingTimeout(ref, READ_SECONDS);
  AXUIElementCopyMultipleAttributeValues(ref, (__bridge CFArrayRef)names, 0, &values);
  NSArray *read = CFBridgingRelease(values);
  return read.count == names.count ? read : nil;
}

typedef enum { UNANSWERED, NOT_TILED, OWN_WINDOW } Kind;

/// Whether the window would have a column of its own: a dialog, a panel or a tab does not.
static Kind kindOf(AXUIElementRef ref, CGRect *frame) {
  NSArray *read = attributes(ref, @[(__bridge id)kAXSubroleAttribute, (__bridge id)kAXPositionAttribute, (__bridge id)kAXSizeAttribute, (__bridge id)kAXChildrenAttribute]);
  if (![read[0] isKindOfClass:NSString.class]) return UNANSWERED;
  if (![read[0] isEqual:(__bridge id)kAXStandardWindowSubrole]) return NOT_TILED;
  for (id child in [read[3] isKindOfClass:NSArray.class] ? read[3] : @[]) {
    if (CFGetTypeID((__bridge CFTypeRef)child) != AXUIElementGetTypeID()) continue;
    AXUIElementRef c = (__bridge AXUIElementRef)child;
    AXUIElementSetMessagingTimeout(c, READ_SECONDS);
    if (![defi_value(c, kAXRoleAttribute, NULL) isEqual:(__bridge id)kAXTabGroupRole]) continue;
    NSArray *tabs = defi_value(c, kAXTabsAttribute, NULL);
    if ([tabs isKindOfClass:NSArray.class] && tabs.count > 1) return NOT_TILED;
  }
  return defi_read_frame(read[1], read[2], frame) ? OWN_WINDOW : NOT_TILED;
}

/// A candidate list or an input mode marker: a dialog without a close button that is not modal.
static BOOL isTextAccessory(AXUIElementRef ref) {
  NSArray *read = attributes(ref, @[(__bridge id)kAXSubroleAttribute, (__bridge id)kAXCloseButtonAttribute, (__bridge id)kAXModalAttribute]);
  // A missing attribute reads back as an error value.
  return [read[0] isEqual:(__bridge id)kAXDialogSubrole] && CFGetTypeID((__bridge CFTypeRef)read[1]) != AXUIElementGetTypeID()
    && !([read[2] isKindOfClass:NSNumber.class] && [read[2] boolValue]);
}

/// hold: the window is about to show, or floats, own (its frame, or none for a tab or a dialog), wait, shown, gone.
static void tell(uint64_t opening, pid_t pid, NSString *what, uint32_t window, NSString *frame) {
  defi_post([NSString stringWithFormat:@"overlay-opening" FIELD @"%llu" FIELD @"%@" FIELD @"%u" FIELD @"%@" FIELD @"%d", opening, what, window, frame, pid]);
}

static void check(uint64_t opening, AXUIElementRef ref, pid_t pid, BOOL typing, BOOL known, BOOL held) {
  if (typing && isTextAccessory(ref)) return;
  double began = defi_now();
  uint32_t window = defi_window_number(ref);
  CGRect frame = CGRectZero;
  // Native fullscreen creates a window during its zoom, which a hold would flash the desktop over: its type comes first.
  Kind kind = known ? kindOf(ref, &frame) : UNANSWERED;
  // An unidentified surface of an app that has windows may still be that helper.
  if (kind == NOT_TILED || (known && kind == UNANSWERED && !window)) return;
  // A busy app answers too late to name its link bubble or tooltip, which WindowServer's size tells.
  if (known && kind == UNANSWERED) {
    while (isSmall(describe(window))) {
      if (defi_now() >= began + 0.8) return;
      usleep(20000);
    }
  }
  NSSet *before = window ? nil : shownBy(pid);
  if (!held) {
    // It is about to show, or just did. A hold crossing it hides it again for a few frames: given two frames, it stays.
    double until = defi_now() + 0.032;
    while (!(window && showsOnStrip(window)) && defi_now() < until) {
      usleep(4000);
      if (!window) window = defi_window_number(ref);
    }
    if (window || [shownBy(pid) isSubsetOfSet:before]) tell(opening, pid, @"hold", window, @"");
  }
  // Picture in picture floats above the overlay: holding the screen for a layout froze every window behind it.
  if (floatsAbove(window)) return tell(opening, pid, @"floats", window, @"");
  if (kind == OWN_WINDOW) return tell(opening, pid, @"own", window, defi_frame(frame));
  tell(opening, pid, @"wait", window, @"");
  for (double until = defi_now() + 0.8; defi_now() < until; usleep(20000)) {
    if (window ? showsOnStrip(window) : ![shownBy(pid) isSubsetOfSet:before]) return tell(opening, pid, @"shown", window, @"");
  }
  tell(opening, pid, @"gone", window, @"");
}

/// `known`: its app had windows already. `held`: the screen holds for it.
void defi_opening_check(uint64_t opening, uint64_t pid, uint64_t typing, uint64_t known, uint64_t held) {
  dispatch_async(dispatch_get_main_queue(), ^{
    id ref = created[@(opening)];
    created[@(opening)] = nil;
    if (ref) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ @autoreleasepool { check(opening, (__bridge AXUIElementRef)ref, (pid_t)pid, typing != 0, known != 0, held != 0); } });
  });
}

void defi_opening_ignore(uint64_t opening) { dispatch_async(dispatch_get_main_queue(), ^{ created[@(opening)] = nil; }); }

/// Asks the app what the window it shows is, until it answers.
void defi_opening_watch(uint64_t opening, uint64_t pid, uint64_t window) {
  opened = (pid_t)pid;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    @autoreleasepool {
      id app = CFBridgingRelease(AXUIElementCreateApplication((pid_t)pid));
      AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)app, READ_SECONDS);
      for (double until = defi_now() + 0.8; defi_now() < until; usleep(20000)) {
        for (id ref in defi_value((__bridge AXUIElementRef)app, kAXWindowsAttribute, NULL)) {
          if (defi_window_number((__bridge AXUIElementRef)ref) != window) continue;
          CGRect frame;
          Kind kind = kindOf((__bridge AXUIElementRef)ref, &frame);
          if (kind != UNANSWERED) return tell(opening, (pid_t)pid, @"own", (uint32_t)window, kind == OWN_WINDOW ? defi_frame(frame) : @"");
        }
      }
    }
  });
}
