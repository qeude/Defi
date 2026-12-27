// The event taps, on a thread of their own, and the shortcuts Carbon reserves. Every decision is `input_taps.blood`'s.
#import "input.h"
#import <Carbon/Carbon.h>
#import <mach/mach_time.h>
#import <os/lock.h>
#import <pthread.h>
__asm__(".linker_option \"-framework\", \"Carbon\"");

uint64_t defi_taps_size(void);
void defi_taps_open(void *taps, uint64_t own);
uint64_t defi_taps_intercept(void *taps, const Tapped *event, double *out, size_t room);
uint64_t defi_taps_observe(void *taps, const Tapped *event, double *out, size_t room);
uint64_t defi_taps_press(void *taps, const Tapped *event, double *out, size_t room);
uint64_t defi_taps_pointer(void *taps, const Tapped *event, double *out, size_t room);
uint64_t defi_taps_rested(void *taps, uint64_t turn, double *out, size_t room);
void defi_taps_rearm(void *taps);
uint64_t defi_taps_carbon(void *taps, uint64_t row, double now, uint64_t secure, uint64_t captured, double *out, size_t room);
uint64_t defi_taps_lost(void *taps, double at, double *out, size_t room);
uint64_t defi_taps_adopt(void *taps, const uint64_t *plan, size_t count, double *out, size_t room);
void defi_taps_drop_row(void *taps, uint64_t row);
uint64_t defi_taps_set(void *taps, uint64_t mode, uint64_t on, double *out, size_t room);
uint64_t defi_taps_forget(void *taps, double *out, size_t room);
uint64_t defi_taps_is(const void *taps, uint64_t mode);
void defi_taps_counts(const void *taps, uint64_t *out, size_t room);
void defi_taps_latest(const void *taps, double *out, size_t room);
/// Of the recorders of Settings.
uint64_t defi_settings_key(uint64_t code, uint64_t flags, uint64_t again);
uint64_t defi_settings_mouse(uint64_t button, uint64_t flags);
/// Of the captures: they may rest until the user is back.
void defi_capture_wake(void);
/// Of the overlay: the shortcut's modifier went down, or every modifier is up.
void defi_overlay_expect(BOOL matches, BOOL released);
/// Of the displays: the pointer crosses the desk's edges the staircase opened.
BOOL defi_displays_route(CGEventRef event);
void defi_displays_on_routing(void (*heard)(BOOL));

/// `Taps.modes`.
enum { IN_OVERVIEW = 1, SHORTCUTS_OFF = 8, RECORDS_KEYS = 16, SETTINGS_TEXT = 64, REGISTERED = 256 };
/// The head of a packed plan.
enum { PLAN_FINGERS = 10, PLAN_OVERVIEW = 13, PLAN_PINCH, PLAN_WATCHES, PLAN_ROWS };
static const uint64_t SIDES = 0x207f, MOUSE_ROW = 0x10000;
static const CGEventFlags MODIFIERS = kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
/// NSEventTypeGesture, which CGEventType does not name.
static const CGEventType GESTURE = 29;

#pragma mark The state

static os_unfair_lock stateLock = OS_UNFAIR_LOCK_INIT;
static void *taps;
static CFRunLoopRef loop;

/// The taps in the order events cross them: those that may keep an event come first.
typedef enum { KEYS, SCROLLS, PRESSES, ROUTES, WATCH, POINTER, TOUCHES, TAPS } Tap;
static CFMachPortRef ports[TAPS];
/// Which should run. Events never wait for a tap nothing needs.
static BOOL wanted[TAPS] = {[KEYS] = YES, [WATCH] = YES};

static void want(Tap tap, BOOL on) {
  wanted[tap] = on;
  if (ports[tap] && CGEventTapIsEnabled(ports[tap]) != on) CGEventTapEnable(ports[tap], on);
}

void defi_on_taps(dispatch_block_t work) {
  if (!loop) return;
  CFRunLoopPerformBlock(loop, kCFRunLoopCommonModes, work);
  CFRunLoopWakeUp(loop);
}

/// A press kept from its app with the modifier held: macOS does not count that button as down.
static atomic_bool keptPress;
BOOL defi_left_is_down(void) { return atomic_load(&keptPress) || CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft); }

uint64_t defi_input_left_is_down(void) { return defi_left_is_down() ? 1 : 0; }

/// A held modifier drag: where its events say the pointer is, and where macOS left it once the button is up.
static struct { BOOL on, frozen; CGPoint at, from; } heldPointer;
static os_unfair_lock heldLock = OS_UNFAIR_LOCK_INIT;

static CGPoint systemPointer(void) {
  CGEventRef event = CGEventCreate(NULL);
  CGPoint at = event ? CGEventGetLocation(event) : CGPointZero;
  if (event) CFRelease(event);
  return at;
}

CGPoint defi_pointer(void) {
  CGPoint system = systemPointer();
  os_unfair_lock_lock(&heldLock);
  if (heldPointer.on && heldPointer.frozen && hypot(system.x - heldPointer.from.x, system.y - heldPointer.from.y) >= 0.5) heldPointer.on = NO;
  CGPoint at = heldPointer.on ? heldPointer.at : system;
  os_unfair_lock_unlock(&heldLock);
  return at;
}

static void freezePointer(const CGPoint *at) {
  CGPoint from = systemPointer();
  os_unfair_lock_lock(&heldLock);
  if (at) heldPointer.at = *at;
  heldPointer.on = heldPointer.on || at;
  heldPointer.frozen = YES;
  heldPointer.from = from;
  os_unfair_lock_unlock(&heldLock);
}

static void holdPointer(CGPoint at) {
  os_unfair_lock_lock(&heldLock);
  heldPointer.on = YES;
  heldPointer.frozen = NO;
  heldPointer.at = at;
  os_unfair_lock_unlock(&heldLock);
}

/// Whether the drag was cancelled: its motions stay kept, but its release may never come.
static BOOL pointerIsFrozen(void) {
  os_unfair_lock_lock(&heldLock);
  BOOL frozen = heldPointer.frozen;
  os_unfair_lock_unlock(&heldLock);
  return frozen;
}

static void forgetPointer(void) {
  os_unfair_lock_lock(&heldLock);
  heldPointer.on = NO;
  os_unfair_lock_unlock(&heldLock);
}

static void act(const double *row) {
  switch ((int)row[0]) {
    case 1: return defi_note_input(row[1], NO, NO);
    case 2: return want(PRESSES, row[1] != 0);
    case 3: {
      uint64_t turn = row[2];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, row[1] * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        defi_step(^(void *t, double *out) { return defi_taps_rested(t, turn, out, TOLD); });
      });
      return;
    }
    case 4: defi_note_input(row[1], row[2] || row[4], row[2] || !(row[4] || row[5] || row[7])); break;
    case 5: case 6: defi_note_input(row[1], YES, YES); break;
    case 8: defi_overlay_expect(row[1] != 0, row[2] != 0); break;
    case 12: atomic_store(&keptPress, true); break;
    case 14: atomic_store(&keptPress, false); break;
    // Its release may never come: the taps can be off by then.
    case 15: atomic_store(&keptPress, false); freezePointer(NULL); break;
    case 17: defi_note_input(nextafter(row[1], INFINITY), YES, YES); break;
    default: if (row[0] >= 20 && defi_swiped(row)) return;
  }
  char text[320];
  int size = snprintf(text, sizeof text, "input"), last = 9;
  while (last && !row[last]) last--;
  for (int i = 0; i <= last; i++) size += snprintf(text + size, sizeof text - size, "\x1f%.17g", row[i]);
  defi_post([[NSString alloc] initWithBytes:text length:size encoding:NSASCIIStringEncoding]);
}

uint64_t defi_step(uint64_t (^step)(void *, double *)) {
  @autoreleasepool {
    Told told;
    os_unfair_lock_lock(&stateLock);
    if (!taps) {
      taps = calloc(1, defi_taps_size());
      defi_taps_open(taps, getpid());
    }
    uint64_t result = step(taps, told[0]);
    // Under the lock, so the brain hears of everything in the order it happened.
    for (uint64_t i = 0; i < (result & (TAKEN - 1)); i++) act(told[i]);
    os_unfair_lock_unlock(&stateLock);
    return result;
  }
}

BOOL defi_in_overview(void) {
  os_unfair_lock_lock(&stateLock);
  BOOL open = taps && defi_taps_is(taps, IN_OVERVIEW);
  os_unfair_lock_unlock(&stateLock);
  return open;
}

void defi_latest_input(double *input, double *moved) {
  double out[2] = {0, 0};
  os_unfair_lock_lock(&stateLock);
  if (taps) defi_taps_latest(taps, out, 2);
  os_unfair_lock_unlock(&stateLock);
  *input = out[0]; *moved = out[1];
}

#pragma mark Reading an event

/// Apps such as virtual machines silence Carbon's shortcuts through this private mode, but not the taps. Read only.
static BOOL captured(void) {
  static int32_t (*mode)(int32_t, int32_t *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{ mode = defi_skylight("SLSGetGlobalHotKeyOperatingMode", "CGSGetGlobalHotKeyOperatingMode"); });
  int32_t now = 0;
  return mode && !mode(defi_connection(), &now) && now;
}

/// Hardware events carry ticks, events posted by software nanoseconds: whichever clock reads nearer now is the event's.
double defi_event_seconds(CGEventRef event) {
  static double scale;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ mach_timebase_info_data_t t; mach_timebase_info(&t); scale = (double)t.numer / t.denom; });
  double stamp = CGEventGetTimestamp(event), ticks = mach_absolute_time(), nanoseconds = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  return stamp * (fabs(stamp - ticks) < fabs(stamp - nanoseconds) ? scale : 1) / 1e9;
}

static os_unfair_lock movableLock = OS_UNFAIR_LOCK_INIT;
static uint64_t *movable;
static size_t movableCount;

void defi_input_movable(const uint64_t *ids, size_t count) {
  uint64_t *next = count ? malloc(count * sizeof *ids) : NULL;
  if (count) memcpy(next, ids, count * sizeof *ids);
  os_unfair_lock_lock(&movableLock);
  uint64_t *old = movable;
  movable = next;
  movableCount = count;
  os_unfair_lock_unlock(&movableLock);
  free(old);
}

/// The window a held modifier may move there, or 0. A tap's mouse events name no window yet. AppKit wants its main thread
/// for this, but the call only asks WindowServer, and the taps cannot wait for that thread.
static uint64_t movableAt(CGPoint at) {
  NSInteger id = [NSWindow windowNumberAtPoint:CGPointMake(at.x, CGDisplayBounds(CGMainDisplayID()).size.height - at.y) belowWindowWithWindowNumber:0];
  BOOL found = NO;
  os_unfair_lock_lock(&movableLock);
  for (size_t i = 0; i < movableCount && !found; i++) found = movable[i] == (uint64_t)id;
  os_unfair_lock_unlock(&movableLock);
  return found ? id : 0;
}

static Tapped readEvent(CGEventType type, CGEventRef event, Tap tap) {
  CGPoint at = CGEventGetLocation(event);
  Tapped e = {.kind = type, .at = CGEventGetTimestamp(event) / 1e9, .now = defi_now(), .flags = CGEventGetFlags(event), .x = at.x, .y = at.y};
  BOOL modified = e.flags & MODIFIERS;
#define FIELD_OF(name) CGEventGetIntegerValueField(event, name)
  switch (type) {
    case kCGEventKeyDown: case kCGEventFlagsChanged:
      e.code = FIELD_OF(kCGKeyboardEventKeycode);
      e.repeats = FIELD_OF(kCGKeyboardEventAutorepeat);
      e.source = FIELD_OF(kCGEventSourceUnixProcessID);
      e.target = FIELD_OF(kCGEventTargetUnixProcessID);
      // Only chords ask, so plain typing costs neither call.
      if (modified) { e.captured = captured(); e.secure = type == kCGEventKeyDown && IsSecureEventInputEnabled(); }
      if (tap == KEYS && defi_in_overview()) {
        UniChar text[8];
        UniCharCount count = 0;
        CGEventKeyboardGetUnicodeString(event, 8, &count, text);
        count = MIN(count, 8);
        for (UniCharCount i = 0, n = 0; i < count; i++, n++) {
          uint64_t c = text[i];
          if (CFStringIsSurrogateHighCharacter(text[i]) && i + 1 < count) c = CFStringGetLongCharacterForSurrogatePair(text[i], text[i + 1]), i++;
          e.text[n / 2] |= c << (n % 2 ? 21 : 0);
        }
      }
      break;
    case kCGEventScrollWheel:
      e.clock = defi_event_seconds(event);
      e.phase = FIELD_OF(kCGScrollWheelEventScrollPhase);
      e.momentum = FIELD_OF(kCGScrollWheelEventMomentumPhase);
      e.dx = CGEventGetDoubleValueField(event, kCGScrollWheelEventPointDeltaAxis2);
      e.dy = CGEventGetDoubleValueField(event, kCGScrollWheelEventPointDeltaAxis1);
      e.line_x = FIELD_OF(kCGScrollWheelEventDeltaAxis2);
      e.line_y = FIELD_OF(kCGScrollWheelEventDeltaAxis1);
      break;
    case kCGEventMouseMoved: e.window = MAX(FIELD_OF(kCGMouseEventWindowUnderMousePointer), 0); break;
    case kCGEventOtherMouseDown: case kCGEventOtherMouseUp:
      e.code = FIELD_OF(kCGMouseEventButtonNumber);
      e.source = FIELD_OF(kCGEventSourceUnixProcessID);
      if (tap == KEYS && type == kCGEventOtherMouseDown) e.captured = captured();
    case kCGEventLeftMouseDown: case kCGEventRightMouseDown:
      if (tap == WATCH) e.window = MAX(FIELD_OF(kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent), 0);
      if (tap == PRESSES) {
        e.captured = captured();
        e.window = movableAt(at);
        e.touch = FIELD_OF(kCGMouseEventSubtype) == NSEventSubtypeTouch;
      }
    default: break;
  }
#undef FIELD_OF
  return e;
}

#pragma mark The taps

static void lost(CGEventRef event) {
  double at = CGEventGetTimestamp(event) / 1e9;
  BOOL any = NO;
  os_unfair_lock_lock(&stateLock);
  // The others are off on purpose.
  for (Tap t = 0; t < TAPS; t++) any = any || (ports[t] && wanted[t] && !CGEventTapIsEnabled(ports[t]));
  os_unfair_lock_unlock(&stateLock);
  if (!any) return;
  defi_step(^(void *t, double *out) {
    for (Tap i = 0; i < TAPS; i++) want(i, wanted[i]);
    return defi_taps_lost(t, at, out, TOLD);
  });
}

/// The keyboard of the last real key, 0 until then: with several attached, the one in use. Main thread only.
static uint32_t seenKeyboard;
static void readLayout(void);

static CGEventRef tapped(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *context) {
  Tap tap = (Tap)(intptr_t)context;
  if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
    lost(event);
    return event;
  }
  if (tap == TOUCHES) {
    if (type == GESTURE) defi_touches(event);
    return event;
  }
  if (tap == ROUTES) {
    defi_displays_route(event);
    return event;
  }
  defi_capture_wake();
  if (type == kCGEventLeftMouseDown) { atomic_store(&keptPress, false); if (tap == PRESSES) forgetPointer(); }
  Tapped e = readEvent(type, event, tap);
  const Tapped *read = &e;
  // A recorder of Settings hears the key; its mode keeps it from everything else.
  if (tap == KEYS && type == kCGEventKeyDown) defi_settings_key(e.code, e.flags, e.repeats);
  if (tap == KEYS && type == kCGEventOtherMouseDown) defi_settings_mouse(e.code, e.flags);
  if (tap == WATCH && type == kCGEventKeyDown) {
    // Keys of another keyboard may print differently. Software's events say 0.
    static int64_t keyboard;
    int64_t now = CGEventGetIntegerValueField(event, kCGKeyboardEventKeyboardType);
    if (now && now != keyboard) { keyboard = now; dispatch_async(dispatch_get_main_queue(), ^{ seenKeyboard = (uint32_t)now; readLayout(); }); }
  }
  uint64_t result = defi_step(^(void *t, double *out) {
    switch (tap) {
      case KEYS: case SCROLLS: return defi_taps_intercept(t, read, out, TOLD);
      case PRESSES: {
        uint64_t told = defi_taps_press(t, read, out, TOLD);
        // Before the brain hears of the step, so its next look reads this place.
        CGPoint at = CGPointMake(read->x, read->y);
        if (told & TAKEN) { if (type == kCGEventLeftMouseUp || (type == kCGEventLeftMouseDragged && pointerIsFrozen())) freezePointer(&at); else holdPointer(at); }
        return told;
      }
      case WATCH: return defi_taps_observe(t, read, out, TOLD);
      default: return defi_taps_pointer(t, read, out, TOLD);
    }
  });
  return result & TAKEN ? NULL : event;
}

static void routes(BOOL on) {
  os_unfair_lock_lock(&stateLock);
  want(ROUTES, on);
  os_unfair_lock_unlock(&stateLock);
}

static void *runTaps(void *context) {
  pthread_setname_np("defi.input");
  @autoreleasepool {
#define BIT(type) CGEventMaskBit(type)
    CGEventMask masks[TAPS] = {
      [KEYS] = BIT(kCGEventKeyDown) | BIT(kCGEventOtherMouseDown) | BIT(kCGEventOtherMouseUp), [SCROLLS] = BIT(kCGEventScrollWheel),
      [PRESSES] = BIT(kCGEventLeftMouseDown) | BIT(kCGEventLeftMouseDragged) | BIT(kCGEventLeftMouseUp),
      [WATCH] = BIT(kCGEventKeyDown) | BIT(kCGEventFlagsChanged) | BIT(kCGEventLeftMouseDown) | BIT(kCGEventRightMouseDown) | BIT(kCGEventOtherMouseDown) | BIT(kCGEventScrollWheel),
      [POINTER] = BIT(kCGEventMouseMoved) | BIT(kCGEventLeftMouseDragged) | BIT(kCGEventRightMouseDragged) | BIT(kCGEventOtherMouseDragged), [TOUCHES] = BIT(GESTURE),
    };
    masks[ROUTES] = masks[POINTER];
#undef BIT
    CFMachPortRef made[TAPS] = {0};
    BOOL all = YES;
    for (Tap t = 0; t < TAPS && all; t++) {
      made[t] = CGEventTapCreate(kCGSessionEventTap, kCGTailAppendEventTap, t < WATCH ? kCGEventTapOptionDefault : kCGEventTapOptionListenOnly, masks[t], tapped, (void *)(intptr_t)t);
      all = made[t] != NULL;
      if (all) CGEventTapEnable(made[t], false);
    }
    if (!all) {
      for (Tap t = 0; t < TAPS; t++) if (made[t]) { CFMachPortInvalidate(made[t]); CFRelease(made[t]); }
      atomic_store((atomic_bool *)context, false);
      defi_post(@"input-unavailable");
      return NULL;
    }
    os_unfair_lock_lock(&stateLock);
    loop = CFRunLoopGetCurrent();
    for (Tap t = 0; t < TAPS; t++) {
      CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, made[t], 0);
      CFRunLoopAddSource(loop, source, kCFRunLoopCommonModes);
      CFRelease(source);
      ports[t] = made[t];
      want(t, wanted[t]);
    }
    os_unfair_lock_unlock(&stateLock);
  }
  defi_displays_on_routing(routes);
  defi_post(@"input-ready");
  CFRunLoopRun();
  return NULL;
}

#pragma mark The keyboard layout

static uint32_t keyboardType(void) { return seenKeyboard ?: LMGetKbdType(); }

/// macOS prints for the key only ISO keyboards have (10), the one Japanese ones lack (50) and those only they have (93, 94)
/// on every type: a shortcut on a key the hardware lacks could never be pressed.
static BOOL exists(UInt16 code, uint32_t type) {
  OSType layout = KBGetLayoutType((SInt16)type);
  if (code == 10) return layout != kKeyboardANSI && layout != kKeyboardJIS;
  if (code == 50) return layout != kKeyboardJIS;
  return (code != 93 && code != 94) || (layout != kKeyboardANSI && layout != kKeyboardISO);
}

static NSString *printed(const UCKeyboardLayout *layout, UInt16 code, UInt32 held, uint32_t type) {
  UInt32 dead = 0;
  UniChar text[4];
  UniCharCount count = 0;
  if (UCKeyTranslate(layout, code, kUCKeyActionDown, held, type, 0, &dead, 4, &count, text)) return @"";
  // A dead key prints nothing until Space completes it; that spacing character is its keycap.
  if (!count && dead && UCKeyTranslate(layout, kVK_Space, kUCKeyActionDown, 0, type, 0, &dead, 4, &count, text)) return @"";
  if (!count || text[0] < 32 || text[0] == 127) return @"";
  NSString *out = [NSString stringWithCharacters:text length:count];
  return [out rangeOfComposedCharacterSequenceAtIndex:0].length == count ? out.lowercaseString : @"";
}

/// Posts what each key prints, by layer (1 Shift, 2 Option, 4 Command) then by key: nothing at all when macOS does not say.
/// The layout behind an input method such as Japanese's is the one shortcuts use. Main thread, as TIS wants.
static void readLayout(void) {
  NSMutableString *out = [NSMutableString stringWithString:@"layout"];
  TISInputSourceRef source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
  CFDataRef data = source ? TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) : NULL;
  uint32_t type = keyboardType();
  if (data) for (int layer = 0; layer < 8; layer++) {
    UInt32 held = ((layer & 1 ? shiftKey : 0) | (layer & 2 ? optionKey : 0) | (layer & 4 ? cmdKey : 0)) >> 8;
    for (UInt16 code = 0; code < 95; code++) {
      BOOL scanned = (code < 48 && code != kVK_Return) || code == 50 || code == 93 || code == 94;
      [out appendFormat:@"\x1f%@", scanned && exists(code, type) ? defi_field(printed((const UCKeyboardLayout *)CFDataGetBytePtr(data), code, held, type)) : @""];
    }
  }
  if (source) CFRelease(source);
  defi_post(out);
}

static void layoutChanged(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info) {
  readLayout();
  // The notice can come before macOS reports the new source.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ readLayout(); });
}

uint64_t defi_input_has_method(void) {
  __block BOOL found = NO;
  defi_on_main(^{
    NSArray *sources = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)@{(id)kTISPropertyInputSourceCategory: (id)kTISCategoryKeyboardInputSource}, false));
    for (id source in sources) {
      CFStringRef type = TISGetInputSourceProperty((__bridge TISInputSourceRef)source, kTISPropertyInputSourceType);
      found = found || (type && !CFEqual(type, kTISTypeKeyboardLayout));
    }
  });
  return found;
}

#pragma mark The shortcuts macOS reserves

/// The plan in use, and Carbon's references by row. Main thread only, as Carbon wants.
static NSData *plan;
static NSMutableArray<NSValue *> *references;
static uint64_t modes;
static BOOL suspended;

/// The plan whose rows the taps have, as Carbon's identifiers carry it. Under `stateLock`.
static uint32_t given;
static uint32_t planTag(const uint64_t *words) { return words[0] & 0xfffff; }

static OSStatus pressed(EventHandlerCallRef next, EventRef event, void *context) {
  EventHotKeyID id;
  if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof id, NULL, &id)) return noErr;
  uint64_t row = (id.id & 0xfff) - 1;
  uint32_t of = id.id >> 12;
  defi_on_taps(^{
    double now = defi_now();
    BOOL secure = IsSecureEventInputEnabled(), taken = captured();
    // The rows may have changed since the press.
    defi_step(^(void *t, double *out) { return of == given ? defi_taps_carbon(t, row, now, secure, taken, out, TOLD) : 0; });
  });
  return noErr;
}

static void setMode(uint64_t mode, BOOL on) {
  defi_step(^(void *t, double *out) { return defi_taps_set(t, mode, on, out, TOLD); });
}

static void unregister(void) {
  setMode(REGISTERED, NO);
  for (NSValue *r in references) UnregisterEventHotKey(r.pointerValue);
  references = [NSMutableArray new];
}

/// Text editing in Defi and its recorder keep the system's own shortcuts.
static BOOL suspends(void) { return modes & (RECORDS_KEYS | SHORTCUTS_OFF) || (modes & SETTINGS_TEXT && NSApp.active); }

/// Reserves the chords of the plan. One that names a side is not registered, as Carbon takes both; the taps keep it alone.
static void reserve(void) {
  unregister();
  suspended = suspends();
  if (!plan || suspended) return;
  const uint64_t *words = plan.bytes;
  uint64_t count = (plan.length / 8 - PLAN_ROWS) / 3, refused = 0;
  OSStatus error = noErr;
  BOOL sided = NO;
  NSMutableArray *lost = [NSMutableArray new];
  for (uint64_t i = 0; i < count; i++) {
    uint64_t code = words[PLAN_ROWS + i * 3], held = words[PLAN_ROWS + 1 + i * 3];
    if (code >= MOUSE_ROW) continue;
    if (held & SIDES) { sided = YES; continue; }
    UInt32 carbon = (held & kCGEventFlagMaskCommand ? cmdKey : 0) | (held & kCGEventFlagMaskAlternate ? optionKey : 0)
      | (held & kCGEventFlagMaskControl ? controlKey : 0) | (held & kCGEventFlagMaskShift ? shiftKey : 0);
    EventHotKeyRef reference = NULL;
    OSStatus status = RegisterEventHotKey((UInt32)code, carbon, (EventHotKeyID){'Defi', planTag(words) << 12 | ((UInt32)i + 1)}, GetApplicationEventTarget(), kEventHotKeyNoOptions, &reference);
    if (!status && reference) { [references addObject:[NSValue valueWithPointer:reference]]; continue; }
    if (!lost.count) { refused = code; error = status; }
    [lost addObject:@(i)];
  }
  BOOL works = references.count || sided;
  // The taps must not run a command whose chord another app owns.
  defi_step(^(void *t, double *out) {
    for (NSNumber *row in lost) defi_taps_drop_row(t, row.unsignedLongLongValue);
    return defi_taps_set(t, REGISTERED, works, out, TOLD);
  });
  defi_post([NSString stringWithFormat:@"keys\x1f%llu\x1f%@\x1f%llu\x1f%d\x1f%@", words[0], works ? @"works" : lost.count ? @"refused" : @"suspended",
    refused, (int)error, [lost componentsJoinedByString:@","]]);
}

/// Hands the rows of the plan to the taps again, those another app held included.
static void give(void) {
  NSData *now = plan;
  const uint64_t *words = now.bytes;
  // None runs before macOS says which another app holds.
  setMode(REGISTERED, NO);
  defi_step(^(void *t, double *out) {
    given = planTag(words);
    want(SCROLLS, words[PLAN_FINGERS] || words[PLAN_OVERVIEW]);
    want(TOUCHES, words[PLAN_FINGERS] >= 3 || words[PLAN_OVERVIEW] || words[PLAN_PINCH]);
    want(POINTER, words[PLAN_WATCHES] != 0);
    return defi_taps_adopt(t, words, now.length / 8, out, TOLD);
  });
  defi_swipes_setup(words[PLAN_FINGERS], words[PLAN_OVERVIEW], words[PLAN_PINCH] != 0);
}

static void refresh(void) {
  if (suspends() == suspended) return;
  if (plan) give();
  reserve();
}

void defi_input_adopt(const uint64_t *words, size_t count) {
  NSData *next = [NSData dataWithBytes:words length:count * sizeof *words];
  dispatch_async(dispatch_get_main_queue(), ^{
    plan = next;
    give();
    reserve();
  });
}

#pragma mark For the brain

void defi_input_start(void) {
  static atomic_bool running;
  static dispatch_once_t once;
  dispatch_async(dispatch_get_main_queue(), ^{
    dispatch_once(&once, ^{
      EventTypeSpec kinds[] = {{kEventClassKeyboard, kEventHotKeyPressed}};
      InstallEventHandler(GetApplicationEventTarget(), pressed, 1, kinds, NULL, NULL);
      CFNotificationCenterAddObserver(CFNotificationCenterGetDistributedCenter(), NULL, layoutChanged, kTISNotifySelectedKeyboardInputSourceChanged, NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
      for (NSNotificationName name in @[NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { refresh(); }];
      }
      readLayout();
    });
    if (atomic_exchange(&running, true)) return defi_post(@"input-ready");
    pthread_t thread;
    pthread_attr_t traits;
    pthread_attr_init(&traits);
    pthread_attr_setdetachstate(&traits, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&traits, QOS_CLASS_USER_INTERACTIVE, 0);
    if (pthread_create(&thread, &traits, runTaps, &running)) {
      atomic_store(&running, false);
      defi_post(@"input-unavailable");
    }
    pthread_attr_destroy(&traits);
  });
}

void defi_input_mode(uint64_t mode, uint64_t on) {
  // At once: the next key must already go where the brain decided.
  setMode(mode, on != 0);
  if (mode & (RECORDS_KEYS | SHORTCUTS_OFF | SETTINGS_TEXT)) {
    dispatch_async(dispatch_get_main_queue(), ^{
      modes = on ? modes | mode : modes & ~mode;
      refresh();
    });
  }
}

void defi_input_forget(void) { defi_step(^(void *t, double *out) { return defi_taps_forget(t, out, TOLD); }); }

void defi_input_rearm_pointer(void) { defi_step(^(void *t, double *out) { defi_taps_rearm(t); return 0ull; }); }

void defi_input_counts(uint64_t *out, size_t room) {
  if (room < 4) return;
  memset(out, 0, 4 * sizeof *out);
  os_unfair_lock_lock(&stateLock);
  out[0] = ports[0] != NULL;
  for (Tap t = 0; t < TAPS; t++) if (ports[t] && wanted[t] && !CGEventTapIsEnabled(ports[t])) out[0] = 0;
  if (taps) defi_taps_counts(taps, out + 1, 3);
  os_unfair_lock_unlock(&stateLock);
}
