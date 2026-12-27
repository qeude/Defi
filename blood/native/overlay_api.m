// What Blood asks of the overlay. A question it needs the answer of runs on the overlay's queue at once: that queue
// never waits for the main thread nor for another app.
#import "overlay_presenter.h"

static void onQueue(dispatch_block_t work) { dispatch_async(defi_overlay_queue(), ^{ @autoreleasepool { work(); } }); }

static uint64_t ask(uint64_t (^work)(void)) {
  __block uint64_t answer = 0;
  dispatch_sync(defi_overlay_queue(), ^{ @autoreleasepool { answer = work(); } });
  return answer;
}

#pragma mark Reading a message

static uint64_t number(NSString *text) { return strtoull(text.UTF8String, NULL, 10); }

static CGRect frameIn(NSString *text) {
  double v[4] = {0};
  return sscanf(text.UTF8String, "%lf,%lf,%lf,%lf", v, v + 1, v + 2, v + 3) == 4 ? CGRectMake(v[0], v[1], v[2], v[3]) : CGRectNull;
}

static NSArray<NSArray<NSString *> *> *rowsIn(const uint8_t *text, size_t count) {
  NSMutableArray *out = [NSMutableArray new];
  for (NSString *row in count ? [defi_string(text, count) componentsSeparatedByString:ROW] : @[]) [out addObject:[row componentsSeparatedByString:FIELD]];
  return out;
}

static NSSet<NSNumber *> *idsIn(NSString *text) {
  NSMutableSet *out = [NSMutableSet new];
  for (NSString *part in text.length ? [text componentsSeparatedByString:@","] : @[]) [out addObject:@(number(part))];
  return out;
}

/// Window, x, y, width and height, one after the other.
static FrozenFrames *framesIn(const double *v, size_t count) {
  Frames *out = [NSMutableDictionary new];
  for (size_t i = 0; i + 5 <= count; i += 5) out[@((uint64_t)v[i])] = @(CGRectMake(v[i + 1], v[i + 2], v[i + 3], v[i + 4]));
  return out;
}

/// Four numbers, or a NaN for none.
static CGRect rectAt(const double *v) { return isnan(v[0]) ? CGRectNull : CGRectMake(v[0], v[1], v[2], v[3]); }

static OverlayProxy *windowIn(NSArray<NSString *> *f) {
  OverlayProxy *w = [OverlayProxy new];
  w->id = number(f[1]); w->pid = f[2].intValue; w->app = f[3];
  w->from = frameIn(f[4]); w->to = frameIn(f[5]);
  const char *flags = f[6].UTF8String;
  w->appears = flags[0] == '1'; w->pinned = flags[1] == '1'; w->floats = flags[2] == '1'; w->tucked = flags[3] == '1';
  w->hasPlaced = f[7].length > 0;
  if (w->hasPlaced) w->placed = frameIn(f[7]).size;
  w->docks = f[8].length > 0;
  w->lean = f[8].doubleValue;
  return w;
}

/// A row says what it is first: the motion itself, a window, a fullscreen window's card, a target, or lists of windows.
static OverlayMotion *motionIn(const uint8_t *text, size_t count) {
  OverlayMotion *m = [OverlayMotion new];
  NSMutableArray<OverlayProxy *> *windows = [NSMutableArray new];
  Frames *targets = [NSMutableDictionary new], *requested = [NSMutableDictionary new];
  double scale = 2;
  for (NSArray<NSString *> *f in rowsIn(text, count)) {
    switch ([f[0] characterAtIndex:0]) {
      case 'm': {
        m->display = (uint32_t)number(f[1]); m->layout = number(f[2]); m->selected = number(f[3]); m->carried = number(f[4]);
        const char *flags = f[5].UTF8String;
        m->whole = flags[0] == '1'; m->holds = flags[1] == '1'; m->held = flags[2] == '1'; m->transform = flags[3] == '1';
        OverlayScreen screens[32];
        for (int i = defi_overlay_screens(screens) - 1; i >= 0; i--) if (screens[i].display == m->display) scale = screens[i].scale;
        break;
      }
      case 'w': [windows addObject:windowIn(f)]; break;
      case 'c': {
        OverlayProxy *w = [OverlayProxy new];
        w->id = number(f[1]); w->app = f[2]; w->from = frameIn(f[4]); w->to = frameIn(f[5]);
        w->card = (__bridge id)defi_placeholder_card(f[2], f[3], w->to.size, scale, defi_look.ring.active, (uint32_t)w->id, w->id == m->selected);
        if (w->card) [windows addObject:w];
        break;
      }
      case 't':
        targets[@(number(f[1]))] = @(frameIn(f[2]));
        requested[@(number(f[1]))] = @(frameIn(f[3]));
        break;
      case 'i': m->managed = idsIn(f[1]); m->hidden = idsIn(f[2]); m->borders = idsIn(f[3]); break;
    }
  }
  m->windows = windows;
  m->targets = targets;
  m->requested = requested;
  return m;
}

/// Rows of windows: number, process, app, frame, and its place on the strip or nothing when it is not there.
static NSArray<WindowNote *> *notesIn(const uint8_t *text, size_t count, CGRect area) {
  NSMutableArray *out = [NSMutableArray new];
  for (NSArray<NSString *> *f in rowsIn(text, count)) {
    WindowNote *w = [WindowNote new];
    w->id = number(f[0]); w->pid = f[1].intValue; w->app = f[2]; w->frame = frameIn(f[3]);
    w->distance = f[4].length ? defi_strip_distance(frameIn(f[4]), area) : 100000;
    [out addObject:w];
  }
  return out;
}

#pragma mark How cards look

/// First row: stiffness, damping, ring width, dim, active, floating and inactive colours, and whether rings show, sit
/// outside and show inactive. Then the floating windows and the other displays' selections, and a row for each tab rail:
/// its shown window, that tab's place, the process of each tab.
void defi_overlay_style(const uint8_t *text, size_t count) {
  @autoreleasepool {
    NSArray<NSArray<NSString *> *> *rows = rowsIn(text, count);
    NSArray<NSString *> *f = rows[0];
    Look look = {{f[0].doubleValue, f[1].doubleValue}, {f[2].doubleValue, f[3].doubleValue, (uint32_t)number(f[4]), (uint32_t)number(f[5]), (uint32_t)number(f[6]),
                                                       f[7].boolValue, f[8].boolValue, f[9].boolValue}};
    NSSet *floating = idsIn(rows[1][0]), *others = idsIn(rows[1][1]);
    NSMutableDictionary *rails = [NSMutableDictionary new];
    for (NSUInteger i = 2; i < rows.count; i++) {
      OverlayRail *rail = [OverlayRail new];
      rail->selected = number(rows[i][1]);
      NSMutableArray *pids = [NSMutableArray new];
      for (NSString *pid in [rows[i][2] componentsSeparatedByString:@","]) {
        [pids addObject:@(pid.intValue)];
        if (!defi_app_icon(pid.intValue, NO)) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool { defi_app_icon(pid.intValue, YES); } });
      }
      rail->pids = pids;
      rails[@(number(rows[i][0]))] = rail;
    }
    onQueue(^{
      defi_look = look;
      defi_look_floating = floating;
      defi_look_others = others;
      defi_look_rails = rails;
    });
  }
}

#pragma mark Motions

uint64_t defi_overlay_ready(uint64_t display) {
  OverlayScreen screens[32];
  for (int i = defi_overlay_screens(screens) - 1; i >= 0; i--) if (screens[i].display == display) return 1;
  defi_overlay_refresh_screens();
  return 0;
}

/// Bits: its screen is known, a released swipe waits to settle, nothing behind the overlay shows, it holds still, it
/// draws the pointer's window, it draws a copy of one.
uint64_t defi_overlay_state(uint64_t display) {
  if (!defi_overlay_ready(display)) return 0;
  return ask(^uint64_t {
    OverlayPresenter *p = [OverlayPresenter on:(uint32_t)display];
    return 1 | p->releasesPan << 1 | p.coversScreen << 2 | p.isHolding << 3 | p.isCarrying << 4 | (p->drag == DRAG_HOST) << 5;
  });
}

uint64_t defi_overlay_is_moving(void) { return defi_overlay_moving(); }

uint64_t defi_overlay_carrying(void) {
  return ask(^uint64_t {
    for (OverlayPresenter *p in OverlayPresenter.all) if (p.isCarrying) return 1;
    return 0;
  });
}

uint64_t defi_overlay_begin(const uint8_t *text, size_t count) {
  return ask(^uint64_t {
    OverlayMotion *m = motionIn(text, count);
    return [[OverlayPresenter on:m->display] begin:m];
  });
}

/// Whether this layout sends the windows of the running motion elsewhere; `ends` stops it then.
uint64_t defi_overlay_retargets(uint64_t display, uint64_t layout, const double *frames, size_t count, uint64_t ends) {
  return ask(^uint64_t {
    OverlayPresenter *p = [OverlayPresenter on:(uint32_t)display];
    BOOL moved = [p isRetargetedBy:framesIn(frames, count) layout:layout];
    if (moved && ends) [p cancel:"superseded"];
    return moved;
  });
}

static void eachOn(uint64_t display, void (^work)(OverlayPresenter *p)) {
  onQueue(^{ for (OverlayPresenter *p in OverlayPresenter.all) if (!display || p->display == display) work(p); });
}

/// Every display's overlay when `display` is 0, as below.
void defi_overlay_cancel(uint64_t display, const uint8_t *reason, size_t count) {
  NSString *why = defi_string(reason, count);
  eachOn(display, ^(OverlayPresenter *p) { [p cancel:why.UTF8String]; });
}

void defi_overlay_fade(void) { eachOn(0, ^(OverlayPresenter *p) { [p fade]; }); }

void defi_overlay_hold(const uint8_t *text, size_t count, uint64_t opening, double since) {
  ask(^uint64_t {
    OverlayMotion *m = motionIn(text, count);
    [[OverlayPresenter on:m->display] hold:m opening:opening since:since];
    return 0;
  });
}

void defi_overlay_release_hold(uint64_t display) { eachOn(display, ^(OverlayPresenter *p) { [p releaseHold]; }); }
void defi_overlay_extend_holds(double seconds) { eachOn(0, ^(OverlayPresenter *p) { [p extendHold:seconds]; }); }

#pragma mark Pictures

void defi_overlay_note(uint64_t display, const uint8_t *text, size_t count) {
  @autoreleasepool {
    OverlayScreen screens[32];
    CGRect area = CGRectNull;
    for (int i = defi_overlay_screens(screens) - 1; i >= 0; i--) if (screens[i].display == display) area = screens[i].visible;
    if (!CGRectIsNull(area)) defi_note_windows(notesIn(text, count, area), NO);
  }
}

/// Takes these windows now, for 40 ms at most: a window missed grows in and dissolves into its picture when that comes.
/// Answers those it has.
uint64_t defi_overlay_take(const uint8_t *text, size_t count) {
  @autoreleasepool {
    if (!defi_capture_allowed() || !defi_can_capture()) return 0;
    double started = CACurrentMediaTime();
    NSMutableArray *taken = [NSMutableArray new];
    NSArray<WindowNote *> *windows = notesIn(text, count, CGRectZero);
    for (WindowNote *w in windows) {
      if (CACurrentMediaTime() - started >= 0.04) break;
      if (defi_capture_window(w, YES)) [taken addObject:@(w->id)];
    }
    os_log(defi_overlay_log(), "capture-spawned windows=%lu captured=%lu ms=%d", (unsigned long)windows.count, (unsigned long)taken.count, (int)((CACurrentMediaTime() - started) * 1000));
    return defi_answer([taken componentsJoinedByString:@","]);
  }
}

#pragma mark Drags and swipes

/// `n`: stretches, least and greatest width; pinned, at the left, its greatest width and the strip before and after it;
/// haptics; the slot; the window's centre from the pointer. Returns whether the overlay took the window.
uint64_t defi_overlay_carry(const uint8_t *text, size_t count, const double *n, size_t numbers) {
  if (numbers < 15) return 0;
  return ask(^uint64_t {
    OverlayMotion *m = motionIn(text, count);
    OverlayPresenter *p = [OverlayPresenter on:m->display];
    CGPoint grab = {n[13], n[14]};
    [p carry:m stretches:n[0] > 0 low:n[1] high:n[2] reach:(Reach){n[3] > 0, n[4] > 0, n[5], n[6], n[7]} haptics:n[8] > 0 slot:rectAt(n + 9) grab:isnan(n[13]) ? NULL : &grab];
    return p.isCarrying;
  });
}

uint64_t defi_overlay_host(const uint8_t *text, size_t count) {
  return ask(^uint64_t {
    OverlayMotion *m = motionIn(text, count);
    return [[OverlayPresenter on:m->display] host:m];
  });
}

/// `marks`: the column a drop is refused by, then the hint of the drop.
void defi_overlay_preview(uint64_t held, const double *frames, size_t count, const double *marks, size_t markCount, const uint64_t *scrolled, size_t scrolledCount, double shift) {
  if (markCount < 8) return;
  FrozenFrames *places = framesIn(frames, count);
  CGRect rejected = rectAt(marks), hint = rectAt(marks + 4);
  NSMutableSet *moved = scrolledCount ? [NSMutableSet new] : nil;
  for (size_t i = 0; i < scrolledCount; i++) [moved addObject:@(scrolled[i])];
  eachOn(0, ^(OverlayPresenter *p) { [p preview:places held:held rejected:rejected hint:hint scrolled:moved by:shift]; });
}

void defi_overlay_end_drag(void) { eachOn(0, ^(OverlayPresenter *p) { [p endDrag]; }); }

/// `target` may be empty. Returns whether that display held the window.
uint64_t defi_overlay_release(uint64_t display, uint64_t window, const double *target, size_t count) {
  return ask(^uint64_t { return [[OverlayPresenter on:(uint32_t)display] release:window to:count < 4 ? CGRectNull : rectAt(target)]; });
}

void defi_overlay_land_drop(uint64_t display, uint64_t window, const double *target, size_t count) {
  CGRect to = count < 4 ? CGRectNull : rectAt(target);
  eachOn(display, ^(OverlayPresenter *p) { [p landDropAfter:window reaches:to]; });
}

/// `n`: the swipe, whether it is vertical, points per travel point, the least and greatest rest, the rubber band's size
/// and stiffness. Answers how far from rest the strip is drawn, or a NaN when the overlay cannot draw it.
double defi_overlay_pan(const uint8_t *text, size_t count, const uint64_t *strip, size_t stripCount, const double *n, size_t numbers) {
  if (numbers < 7) return NAN;
  __block double shift = NAN;
  ask(^uint64_t {
    OverlayMotion *m = motionIn(text, count);
    NSMutableSet *moving = [NSMutableSet new];
    for (size_t i = 0; i < stripCount; i++) [moving addObject:@(strip[i])];
    double at = 0;
    if ([[OverlayPresenter on:m->display] pan:m strip:moving swipe:(Swipe){(uint64_t)n[0], n[1] > 0, n[2], n[3], n[4], n[5], n[6]} shift:&at]) shift = at;
    return 0;
  });
  return shift;
}

void defi_overlay_end_pan(uint64_t display, double velocity, uint64_t vertical) { eachOn(display, ^(OverlayPresenter *p) { [p endPan:velocity vertical:vertical != 0]; }); }
