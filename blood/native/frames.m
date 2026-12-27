// Moves and resizes windows through Accessibility, on the queue of the app that owns them.
#import "borders.h"

static const float WRITE_SECONDS = 0.016, STILL_SECONDS = 0.006;
static const double ANIMATION_RESTS = 0.12;

typedef struct {
  uint64_t token, generation;
  CGRect from, to;
  BOOL moves, resizes, parked, offscreen, enhanced;
  float timeout;
} Write;

static BOOL current(Element *e, uint64_t generation) { return atomic_load(&e->wanted) == generation; }

static AXError setPoint(AXUIElementRef ref, CGPoint point) {
  AXValueRef value = AXValueCreate(kAXValueTypeCGPoint, &point);
  AXError error = defi_ax_write(ref, ^{ return AXUIElementSetAttributeValue(ref, kAXPositionAttribute, value); });
  CFRelease(value);
  return error;
}

static AXError setSize(AXUIElementRef ref, CGSize size) {
  AXValueRef value = AXValueCreate(kAXValueTypeCGSize, &size);
  AXError error = defi_ax_write(ref, ^{ return AXUIElementSetAttributeValue(ref, kAXSizeAttribute, value); });
  CFRelease(value);
  return error;
}

static BOOL readPoint(AXUIElementRef ref, CGPoint *point) {
  id value = defi_value(ref, kAXPositionAttribute, NULL);
  return value && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID() && AXValueGetValue((__bridge AXValueRef)value, kAXValueTypeCGPoint, point);
}

static BOOL readSize(AXUIElementRef ref, CGSize *size) {
  id value = defi_value(ref, kAXSizeAttribute, NULL);
  return value && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID() && AXValueGetValue((__bridge AXValueRef)value, kAXValueTypeCGSize, size);
}

static BOOL differs(CGSize a, CGSize b) { return fabs(a.width - b.width) >= 0.5 || fabs(a.height - b.height) >= 0.5; }

/// macOS may stop a parked window higher, for an app with a tall title bar.
static BOOL holds(CGPoint actual, CGPoint target) {
  return fabs(actual.x - target.x) <= 1 && actual.y <= target.y + 1 && actual.y >= target.y - 60;
}

/// An app with enhanced user interface on can refuse once; one that does not answer is not asked again.
static BOOL sizeOnce(Element *e, Write *w) {
  if (!current(e, w->generation)) return NO;
  AXError error = setSize(e->ref, w->to.size);
  if (!error) return YES;
  return error != kAXErrorCannotComplete && w->enhanced && current(e, w->generation) && !setSize(e->ref, w->to.size);
}

/// Moves the window. `seen` gets the place it was read back at, when it was.
static BOOL place(Element *e, Write *w, CGPoint point, BOOL always, CGPoint *seen, BOOL *read) {
  if (!always && !current(e, w->generation)) return NO;
  if (!always && (w->parked || w->offscreen)) {
    for (int i = 0; i < 2; i++) {
      if (!current(e, w->generation)) return NO;
      AXError error = setPoint(e->ref, point);
      // The later parking check covers a write that was lost.
      if (error == kAXErrorCannotComplete) return NO;
      if (error) continue;
      if (!readPoint(e->ref, seen)) return YES;
      if (holds(*seen, point)) { *read = YES; return YES; }
    }
    return NO;
  }
  AXError error = setPoint(e->ref, point);
  if (!error) return YES;
  return error != kAXErrorCannotComplete && w->enhanced && !setPoint(e->ref, point);
}

static BOOL within(CGRect display, double x, double y) {
  return x >= display.origin.x && x < CGRectGetMaxX(display) && y >= display.origin.y && y < CGRectGetMaxY(display);
}

static int displayWith(CGRect frame, const CGRect *displays, int count) {
  for (int i = 0; i < count; i++) if (within(displays[i], CGRectGetMidX(frame), CGRectGetMidY(frame))) return i;
  return -1;
}

static BOOL onlySliver(CGRect frame, const CGRect *displays, int count) {
  for (int i = 0; i < count; i++) {
    CGRect shared = CGRectIntersection(frame, displays[i]);
    if (!CGRectIsNull(shared) && MIN(shared.size.width, shared.size.height) > 1.5) return NO;
  }
  return YES;
}

/// macOS clamps a resize to the display at the window's current place: growth past its edge waits for the move.
static BOOL growsAfterMove(CGRect from, CGRect to, const CGRect *displays, int count) {
  int a = displayWith(from, displays, count), b = displayWith(to, displays, count);
  if (a >= 0 && b >= 0 && a != b) return YES;
  int i = displayWith(CGRectMake(from.origin.x, from.origin.y, 0, from.size.height), displays, count);
  return i >= 0 && (from.origin.x + to.size.width > CGRectGetMaxX(displays[i]) + 1 || from.origin.y + to.size.height > CGRectGetMaxY(displays[i]) + 1);
}

/// `wrote`: process, token, generation, outcome (`done`, `failed`, `skipped`), when, whether it moved, where it was read
/// back, whether it was resized, the size read back, whether a write was sent, milliseconds.
static double writeOne(App *app, Element *e, Write w, const CGRect *displays, int count) {
  if (!e || !current(e, w.generation)) {
    defi_post([NSString stringWithFormat:@"wrote\x1f%d\x1f%llu\x1f%llu\x1fskipped\x1f%.6f\x1f" "0" "\x1f\x1f" "0" "\x1f\x1f" "0" "\x1f" "0", app->pid, w.token, w.generation, defi_now()]);
    return -1;
  }
  double started = defi_now();
  if (e->placed) w.from.origin = e->at;
  if (e->sized) w.from.size = e->extent;
  float seconds = MAX(w.timeout, WRITE_SECONDS);
  defi_hold_timeout(e->ref, seconds);
  CGPoint seen = CGPointZero;
  CGSize kept = CGSizeZero;
  BOOL readBack = NO, sized = !w.resizes, answered = NO, moved = !w.moves;
  BOOL grows = w.to.size.width > w.from.size.width + 0.5 || w.to.size.height > w.from.size.height + 0.5;
  CGRect now = {w.from.origin, w.to.size};
  // A window resized out of sight does so at the right edge, where macOS takes any size.
  BOOL late = w.resizes && w.moves && ((w.parked && w.to.origin.x > w.from.origin.x)
    || (grows && !onlySliver(w.to, displays, count) && growsAfterMove(now, w.to, displays, count)));
  if (w.resizes && !late) { sized = sizeOnce(e, &w); answered = sized && readSize(e->ref, &kept); }
  BOOL clamped = w.moves && !late && answered && differs(kept, w.to.size);
  if (w.moves) moved = place(e, &w, w.to.origin, NO, &seen, &readBack);
  if (late) {
    sized = sizeOnce(e, &w);
    answered = sized && readSize(e->ref, &kept);
    // A busy app can apply the move after the resize and clamp it.
    if (answered && differs(kept, w.to.size)) { sized = sizeOnce(e, &w); answered = sized && readSize(e->ref, &kept); }
    // A resize can shift the origin.
    if (sized && current(e, w.generation)) moved = place(e, &w, w.to.origin, NO, &seen, &readBack);
  } else if (clamped && moved && current(e, w.generation)) {
    sized = sizeOnce(e, &w);
    answered = sized && readSize(e->ref, &kept);
    if (current(e, w.generation)) moved = place(e, &w, w.to.origin, NO, &seen, &readBack);
  }
  // Stopped by the display's edge, not by the app's widest: resize where the window fits, then bring it back.
  if (sized && moved && answered && !w.parked && kept.width < w.to.size.width - 0.5) {
    for (int i = 0; i < count; i++) {
      CGRect d = displays[i];
      if (!within(d, w.to.origin.x, w.to.origin.y)) continue;
      double fitting = MAX(d.origin.x, MIN(w.to.origin.x, CGRectGetMaxX(d) - w.to.size.width));
      if (fabs(w.to.origin.x + kept.width - CGRectGetMaxX(d)) >= 1.5 || fabs(fitting - w.to.origin.x) < 0.5 || !current(e, w.generation)) break;
      Write visible = w;
      visible.offscreen = NO;
      if (place(e, &visible, CGPointMake(fitting, w.to.origin.y), NO, &seen, &readBack)) {
        sized = sizeOnce(e, &w);
        answered = sized && readSize(e->ref, &kept);
        // Even when a newer frame arrived, never leave the window at the interim place.
        moved = place(e, &w, w.to.origin, YES, &seen, &readBack);
      }
      break;
    }
  }
  defi_drop_timeout(e->ref, seconds);
  if (w.moves && moved) { e->at = readBack ? seen : w.to.origin; e->placed = YES; }
  if (w.resizes && sized) { e->extent = answered ? kept : w.to.size; e->sized = YES; }
  if (w.moves && moved) defi_borders_wrote(e->window, w.from.origin, e->at, readBack); else if (w.resizes && sized) defi_borders_follow(e->window);
  double took = (defi_now() - started) * 1000;
  defi_post([NSString stringWithFormat:@"wrote\x1f%d\x1f%llu\x1f%llu\x1f%@\x1f%.6f\x1f%d\x1f%@\x1f%d\x1f%@\x1f" "1" "\x1f%.3f", app->pid, w.token, w.generation, moved && sized ? @"done" : @"failed",
    defi_now(), w.moves && moved, readBack ? [NSString stringWithFormat:@"%.17g,%.17g", seen.x, seen.y] : @"", w.resizes && sized,
    answered ? [NSString stringWithFormat:@"%.17g,%.17g", kept.width, kept.height] : @"", took]);
  return took;
}

static BOOL setEnhanced(App *app, BOOL on, float seconds) {
  AXUIElementSetMessagingTimeout(app->ref, seconds);
  AXError error = AXUIElementSetAttributeValue(app->ref, CFSTR("AXEnhancedUserInterface"), on ? kCFBooleanTrue : kCFBooleanFalse);
  AXUIElementSetMessagingTimeout(app->ref, READ_SECONDS);
  return !error;
}

static void restLater(App *app, BOOL again) {
  uint64_t rest = ++app->rests;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ANIMATION_RESTS * NSEC_PER_SEC)), app->queue, ^{
    if (app->rests != rest || !app->still) return;
    if (setEnhanced(app, YES, WRITE_SECONDS)) app->still = NO; else if (again) restLater(app, NO);
  });
}

/// `batch`: process, writes sent, milliseconds each.
static void writeBatch(App *app, NSData *data, NSData *displays) {
  const Write *writes = data.bytes;
  int count = (int)(data.length / sizeof(Write)), sent = 0;
  double total = 0;
  BOOL animates = NO;
  for (int i = 0; i < count; i++) animates = animates || writes[i].enhanced;
  // An app's own animation would drag every move behind it.
  if (animates && !app->still) app->still = setEnhanced(app, NO, STILL_SECONDS);
  for (int i = 0; i < count; i++) {
    double took = writeOne(app, defi_element(app, writes[i].token), writes[i], displays.bytes, (int)(displays.length / sizeof(CGRect)));
    if (took >= 0) { sent++; total += took; }
  }
  if (app->still) restLater(app, YES);
  if (sent) defi_post([NSString stringWithFormat:@"batch\x1f%d\x1f%d\x1f%.3f", app->pid, sent, total / sent]);
}

static CGRect rectOf(NSString *text) {
  NSArray<NSString *> *n = [text componentsSeparatedByString:@","];
  return n.count == 4 ? CGRectMake(n[0].doubleValue, n[1].doubleValue, n[2].doubleValue, n[3].doubleValue) : CGRectZero;
}

/// The parked windows not handed to their apps yet.
static dispatch_group_t staging(void) {
  static dispatch_group_t group;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ group = dispatch_group_create(); });
  return group;
}

/// Writes frames. First row: generation, whether visible windows go before parked ones, then the displays' frames. Then a
/// row for each window, in order: process, token, from, to, moves, resizes, parked, offscreen, enhanced, timeout.
void defi_mac_write(const uint8_t *text, size_t size) {
  @autoreleasepool {
    NSArray<NSString *> *rows = [defi_string(text, size) componentsSeparatedByString:ROW];
    NSArray<NSString *> *head = [rows[0] componentsSeparatedByString:FIELD];
    uint64_t generation = strtoull(head[0].UTF8String, NULL, 10);
    BOOL staged = [head[1] isEqual:@"1"];
    NSMutableData *displays = [NSMutableData new];
    for (NSUInteger i = 2; i < head.count; i++) { CGRect d = rectOf(head[i]); [displays appendBytes:&d length:sizeof d]; }
    NSMutableDictionary<NSNumber *, NSMutableData *> *stages[2] = {[NSMutableDictionary new], [NSMutableDictionary new]};
    for (NSUInteger i = 1; i < rows.count; i++) {
      NSArray<NSString *> *f = [rows[i] componentsSeparatedByString:FIELD];
      Write w = {.token = strtoull(f[1].UTF8String, NULL, 10), .generation = generation, .from = rectOf(f[2]), .to = rectOf(f[3]), .moves = f[4].boolValue,
        .resizes = f[5].boolValue, .parked = f[6].boolValue, .offscreen = f[7].boolValue, .enhanced = f[8].boolValue, .timeout = f[9].floatValue};
      NSNumber *pid = @(f[0].intValue);
      Element *e = defi_element(defi_app(pid.intValue, YES), w.token);
      if (e) atomic_store(&e->wanted, generation);
      NSMutableDictionary *stage = stages[staged && w.parked];
      if (!stage[pid]) stage[pid] = [NSMutableData new];
      [stage[pid] appendBytes:&w length:sizeof w];
    }
    dispatch_group_t shown = dispatch_group_create();
    [stages[0] enumerateKeysAndObjectsUsingBlock:^(NSNumber *pid, NSMutableData *writes, BOOL *stop) {
      App *app = defi_app(pid.intValue, YES);
      dispatch_group_async(shown, app->queue, ^{ writeBatch(app, writes, displays); });
    }];
    NSDictionary<NSNumber *, NSMutableData *> *parked = stages[1];
    if (!parked.count) return;
    dispatch_group_enter(staging());
    dispatch_group_notify(shown, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
      [parked enumerateKeysAndObjectsUsingBlock:^(NSNumber *pid, NSMutableData *writes, BOOL *stop) {
        App *app = defi_app(pid.intValue, YES);
        dispatch_async(app->queue, ^{ writeBatch(app, writes, displays); });
      }];
      dispatch_group_leave(staging());
    });
  }
}

/// Skips every write not sent yet, and forgets where the last ones left the windows.
void defi_mac_drop_writes(void) {
  for (App *app in defi_apps()) {
    NSArray<Element *> *elements;
    @synchronized(app) { elements = app->tokens.allValues; }
    for (Element *e in elements) atomic_store(&e->wanted, 0);
    dispatch_async(app->queue, ^{ for (Element *e in elements) e->placed = e->sized = NO; });
  }
}

/// Waits for the writes under way, then gives every app its own animation back.
void defi_mac_settle_writes(void) {
  dispatch_group_wait(staging(), dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
  dispatch_group_t all = dispatch_group_create();
  for (App *app in defi_apps()) {
    dispatch_group_async(all, app->queue, ^{
      if (app->still && (setEnhanced(app, YES, WRITE_SECONDS) || setEnhanced(app, YES, WRITE_SECONDS))) app->still = NO;
    });
  }
  dispatch_group_wait(all, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
}

/// Asks an app where a window is; `measured`: process, token, tag, when it was asked, frame or nothing.
void defi_mac_measure(uint64_t pid, uint64_t token, uint64_t tag) {
  App *app = defi_app((pid_t)pid, NO);
  if (!app) return;
  dispatch_async(app->queue, ^{
    Element *e = defi_element(app, token);
    double asked = defi_now();
    CGPoint point;
    CGSize size;
    NSString *frame = e && readPoint(e->ref, &point) && readSize(e->ref, &size) ? defi_frame((CGRect){point, size}) : @"";
    defi_post([NSString stringWithFormat:@"measured\x1f%d\x1f%llu\x1f%llu\x1f%.6f\x1f%@", app->pid, token, tag, asked, frame]);
  });
}

static void pressClose(App *app, Element *e, int tries) {
  static const double waits[] = {0.1, 0.25, 0.5};
  dispatch_async(app->queue, ^{
    defi_hold_timeout(e->ref, 1);
    AXError error;
    id button = defi_value(e->ref, kAXCloseButtonAttribute, &error);
    if (button && CFGetTypeID((__bridge CFTypeRef)button) == AXUIElementGetTypeID()) error = defi_ax_write((__bridge AXUIElementRef)button, ^{ return AXUIElementPerformAction((__bridge AXUIElementRef)button, kAXPressAction); });
    defi_drop_timeout(e->ref, 1);
    // An app still opening or moving a window does not answer; a later press lands.
    if (error != kAXErrorCannotComplete || tries >= 3) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waits[tries] * NSEC_PER_SEC)), app->queue, ^{ pressClose(app, e, tries + 1); });
  });
}

/// Presses a window's close button. The answer is whether the window is known.
uint64_t defi_mac_close(uint64_t pid, uint64_t token) {
  App *app = defi_app((pid_t)pid, NO);
  Element *e = app ? defi_element(app, token) : nil;
  if (!e) return 0;
  pressClose(app, e, 0);
  return 1;
}

/// A row for each of the windows `ids` (comma separated) WindowServer shows: number, frame.
uint64_t defi_mac_bounds(const uint8_t *ids, size_t count) {
  @autoreleasepool {
    CFMutableArrayRef wanted = CFArrayCreateMutable(NULL, 0, NULL);
    for (NSString *id in count ? [defi_string(ids, count) componentsSeparatedByString:@","] : @[]) CFArrayAppendValue(wanted, (void *)(uintptr_t)id.longLongValue);
    NSArray<NSDictionary *> *list = defi_window_rows(wanted);
    CFRelease(wanted);
    NSMutableArray *rows = [NSMutableArray new];
    for (NSDictionary *w in list) {
      CGRect frame;
      if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &frame)) [rows addObject:[NSString stringWithFormat:@"%@\x1f%@", w[(id)kCGWindowNumber], defi_frame(frame)]];
    }
    return defi_answer([rows componentsJoinedByString:ROW]);
  }
}
