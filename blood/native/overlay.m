// Draws each display's motions over its windows, which move once below, unseen, and lands on them.
#import "overlay_presenter.h"

static double now(void) { return CACurrentMediaTime(); }
static uint64_t dimmedFrom, litWindow;
static double litAt = -INFINITY;
static atomic_bool enabled;

os_log_t defi_overlay_log(void) {
  static os_log_t log;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ log = os_log_create("com.qeude.defi", "ribbon-proxy"); });
  return log;
}

#pragma mark Geometry

/// How wide a part of the frame shows in the area; 0 above or below it.
double defi_seen_area(CGRect f, CGRect area) {
  if (f.origin.y >= CGRectGetMaxY(area) || area.origin.y >= CGRectGetMaxY(f)) return 0;
  return MAX(MIN(CGRectGetMaxX(f), CGRectGetMaxX(area)) - MAX(f.origin.x, area.origin.x), 0);
}

static BOOL meets(CGRect a, CGRect b) {
  return CGRectGetMaxX(a) > b.origin.x && CGRectGetMaxX(b) > a.origin.x && CGRectGetMaxY(a) > b.origin.y && CGRectGetMaxY(b) > a.origin.y;
}

/// Lands at most a sliver, like the targets a landing skips: the overlay waits until it is gone.
static BOOL leaves(OverlayProxy *w, CGRect area) { return meets(w->from, area) && defi_seen_area(w->to, area) <= 2; }

double defi_strip_distance(CGRect f, CGRect area) {
  double gap = MAX(MAX(area.origin.x - CGRectGetMaxX(f), f.origin.x - CGRectGetMaxX(area)), 0);
  if (gap > 0) return gap;
  // A parked window's sliver, or one above or below, is not in view: as far as another workspace's. Counted in view,
  // every landing took its picture again and the budget reduced it again.
  if (MIN(CGRectGetMaxY(f), CGRectGetMaxY(area)) - MAX(f.origin.y, area.origin.y) <= 4) return 100000;
  double width = MIN(CGRectGetMaxX(f), CGRectGetMaxX(area)) - MAX(f.origin.x, area.origin.x);
  // Touching the edge without entering: the next column.
  return width <= 0 ? 1 : width <= 4 ? 100000 : 0;
}

/// Apps may snap their vertical extent (Ghostty sits 4 px lower on its cell grid): the horizontal placement is what
/// the strip controls exactly.
static BOOL inPlace(CGRect f, CGRect target) { return fabs(f.origin.x - target.origin.x) < 3 && fabs(f.origin.y - target.origin.y) < 12; }

static BOOL onTarget(NSValue *frame, CGRect target) {
  // Closed: nothing left to land, and its picture must not linger.
  if (!frame) return YES;
  CGRect f = frame.rectValue;
  return inPlace(f, target) && fabs(f.size.width - target.size.width) < 3 && fabs(f.size.height - target.size.height) < 12;
}

BOOL defi_landed(FrozenFrames *native, FrozenFrames *targets) {
  for (NSNumber *window in targets) if (!onTarget(native[window], targets[window].rectValue)) return NO;
  return YES;
}

/// Every window is at its place and took any change of size, even clamped to its own limits (Safari's 504 pt). One still
/// at its size of before keeps waiting, so a slow app does not land early and pop.
BOOL defi_positioned(FrozenFrames *native, FrozenFrames *targets, FrozenFrames *starts) {
  for (NSNumber *window in targets) {
    if (!native[window]) continue;
    CGRect f = native[window].rectValue, target = targets[window].rectValue, start = starts[window].rectValue;
    if (!inPlace(f, target)) return NO;
    if (!starts[window]) continue;
    if (fabs(target.size.width - start.size.width) >= 2 && fabs(f.size.width - target.size.width) >= 3 && fabs(f.size.width - start.size.width) < 2) return NO;
    if (fabs(target.size.height - start.size.height) >= 2 && fabs(f.size.height - target.size.height) >= 12 && fabs(f.size.height - start.size.height) < 2) return NO;
  }
  return YES;
}

/// Where a sheet travels with its window: centred on it and at the same depth below its top, as macOS keeps it.
CGRect defi_attached_place(CGRect sheet, CGRect ownerNow, CGRect owner) {
  return CGRectMake(CGRectGetMidX(owner) + (CGRectGetMidX(sheet) - CGRectGetMidX(ownerNow)) - sheet.size.width / 2,
                    owner.origin.y + sheet.origin.y - ownerNow.origin.y, sheet.size.width, sheet.size.height);
}

/// A window mid-flight: its planned start, where it is drawn, and its velocities.
typedef struct { CGRect from, drawn; CGPoint velocity; CGSize sizeVelocity; BOOL floats; } Flight;

/// Where a window entering mid-flight starts: as far from its planned start as its nearest drawn neighbour, at the edge
/// they share, moving with it. From rest, a gap opened between them. One that stays put rides nothing: carried, it
/// crossed the screen back to its slot.
BOOL defi_entering_start(CGRect *from, CGRect to, const Flight *drawn, size_t count, CGPoint *velocity) {
  if (CGRectEqualToRect(*from, to)) return NO;
  const Flight *beside = NULL;
  double nearest = INFINITY;
  for (size_t i = 0; i < count; i++) {
    CGRect f = drawn[i].from;
    if (drawn[i].floats || f.origin.y >= CGRectGetMaxY(*from) || from->origin.y >= CGRectGetMaxY(f)) continue;
    double gap = MAX(f.origin.x - CGRectGetMaxX(*from), from->origin.x - CGRectGetMaxX(f));
    if (gap < nearest) { nearest = gap; beside = &drawn[i]; }
  }
  if (!beside) return NO;
  double dx = CGRectGetMidX(beside->from) < CGRectGetMidX(*from) ? CGRectGetMaxX(beside->drawn) - CGRectGetMaxX(beside->from)
                                                                  : beside->drawn.origin.x - beside->from.origin.x;
  *from = CGRectOffset(*from, dx, beside->drawn.origin.y - beside->from.origin.y);
  *velocity = beside->velocity;
  return YES;
}

static OverlayProxy *find(NSArray<OverlayProxy *> *windows, uint64_t window) {
  for (OverlayProxy *w in windows) if (w->id == window) return w;
  return nil;
}

static BOOL sameSpan(CGRect a, CGRect b) { return fabs(a.origin.x - b.origin.x) < 1 && fabs(a.size.width - b.size.width) < 1; }

/// The windows of the selected one's column, which travel as one above their neighbours.
NSSet<NSNumber *> *defi_selected_column(uint64_t selected, NSArray<OverlayProxy *> *windows) {
  OverlayProxy *column = find(windows, selected);
  NSMutableSet *out = [NSMutableSet new];
  if (!column || column->floats || column->pinned) return out;
  for (OverlayProxy *w in windows) if (!w->floats && !w->pinned && sameSpan(w->from, column->from) && sameSpan(w->to, column->to)) [out addObject:@(w->id)];
  return out;
}

/// A column as wide as the screen moved along the strip stays where it is, and only the neighbour it swapped with crosses
/// beneath it. Returns that neighbour, or 0, and the column's move: -1 left, 1 right.
uint64_t defi_column_swap(uint64_t selected, NSArray<OverlayProxy *> *windows, CGRect area, double *direction) {
  OverlayProxy *c = find(windows, selected);
  if (!c || c->floats || c->pinned || !sameSpan(c->to, c->from) || fabs(c->to.origin.y - c->from.origin.y) >= 1 || c->to.size.width < area.size.width * 0.9) return 0;
  NSSet *column = defi_selected_column(selected, windows);
  double left = c->to.origin.x + 1, right = CGRectGetMaxX(c->to) - 1;
  for (OverlayProxy *w in windows) {
    if ([column containsObject:@(w->id)] || w->floats || w->pinned || fabs(w->to.origin.y - w->from.origin.y) >= 1) continue;
    BOOL fromLeft = CGRectGetMaxX(w->from) <= left, toLeft = CGRectGetMaxX(w->to) <= left;
    *direction = fromLeft ? -1 : 1;
    if ((fromLeft && w->to.origin.x >= right) || (w->from.origin.x >= right && toLeft)) return w->id;
  }
  return 0;
}

/// The spans of the area from each edge of the screen to the inner corners of the column pinned there, while it stays at
/// its edge; a resized one covers its narrowest width. `radii` goes with `windows`. Returns how many.
int defi_pin_covers(NSArray<OverlayProxy *> *windows, CGRect area, double (^radius)(uint64_t), CGPoint out[2]) {
  double left = INFINITY, right = -INFINITY;
  for (OverlayProxy *w in windows) {
    if (!w->pinned || w->tucked || fabs(w->from.origin.y - w->to.origin.y) >= 1 || !meets(w->to, area)) continue;
    if (CGRectGetMidX(w->to) < CGRectGetMidX(area)) {
      if (fabs(w->from.origin.x - w->to.origin.x) < 1) left = MIN(left, w->to.origin.x + MIN(w->from.size.width, w->to.size.width) - radius(w->id) - area.origin.x);
    } else if (fabs(CGRectGetMaxX(w->from) - CGRectGetMaxX(w->to)) < 1) right = MAX(right, MAX(w->from.origin.x, w->to.origin.x) + radius(w->id) - area.origin.x);
  }
  int count = 0;
  if (left > 0 && left < INFINITY) out[count++] = CGPointMake(0, left);
  if (right < area.size.width && right > -INFINITY) out[count++] = CGPointMake(right, area.size.width);
  return count;
}

#pragma mark Screens and motion

static os_unfair_lock stateLock = OS_UNFAIR_LOCK_INIT;
static OverlayScreen screens[32];
static int screenCount;
static BOOL authorized, reducesMotion;
static NSMutableSet<NSNumber *> *moving[3];
static atomic_bool anyMoving;
static NSMutableArray<dispatch_block_t> *whenStill;
static NSArray<ShownWindow *> *knownWindows;

__attribute__((constructor)) static void prepare(void) {
  for (int i = 0; i < 3; i++) moving[i] = [NSMutableSet new];
  whenStill = [NSMutableArray new];
  defi_look_floating = defi_look_others = [NSSet set];
}

int defi_overlay_screens(OverlayScreen out[32]) {
  os_unfair_lock_lock(&stateLock);
  int count = screenCount;
  memcpy(out, screens, count * sizeof *out);
  os_unfair_lock_unlock(&stateLock);
  return count;
}

BOOL defi_overlay_screen(CGRect area, OverlayScreen *out) {
  OverlayScreen all[32];
  int count = defi_overlay_screens(all);
  for (int i = 0; i < count; i++) {
    if (!CGRectContainsPoint(all[i].frame, CGPointMake(CGRectGetMidX(area), CGRectGetMidY(area)))) continue;
    *out = all[i];
    return YES;
  }
  return NO;
}

static BOOL screenOf(uint32_t display, OverlayScreen *out) {
  OverlayScreen all[32];
  int count = defi_overlay_screens(all);
  for (int i = 0; i < count; i++) if (all[i].display == display) { *out = all[i]; return YES; }
  return NO;
}

CGRect defi_overlay_area(OverlayScreen s) {
  double top = MAX(s.visible.origin.y, s.frame.origin.y);
  return CGRectMake(s.frame.origin.x, top, s.frame.size.width, CGRectGetMaxY(s.frame) - top);
}

NSArray<ShownWindow *> *defi_known_windows(void) {
  os_unfair_lock_lock(&stateLock);
  NSArray *out = knownWindows;
  os_unfair_lock_unlock(&stateLock);
  return out;
}

void defi_set_known_windows(NSArray<ShownWindow *> *windows) {
  os_unfair_lock_lock(&stateLock);
  knownWindows = windows;
  os_unfair_lock_unlock(&stateLock);
}

BOOL defi_overlay_moving(void) { return atomic_load_explicit(&anyMoving, memory_order_relaxed); }

/// Under the lock.
static NSArray<dispatch_block_t> *settled(void) {
  BOOL any = moving[0].count || moving[1].count || moving[2].count;
  atomic_store(&anyMoving, any);
  if (any || !whenStill.count) return nil;
  NSArray *out = [whenStill copy];
  [whenStill removeAllObjects];
  return out;
}

void defi_overlay_set_moving(BOOL moves, uint32_t display, Moves what) {
  os_unfair_lock_lock(&stateLock);
  if (moves) [moving[what] addObject:@(display)]; else [moving[what] removeObject:@(display)];
  NSArray<dispatch_block_t> *waiting = settled();
  os_unfair_lock_unlock(&stateLock);
  for (dispatch_block_t work in waiting) work();
}

BOOL defi_overlay_strip_moves(uint32_t display) {
  os_unfair_lock_lock(&stateLock);
  BOOL moves = [moving[MOVES_STRIP] containsObject:@(display)];
  os_unfair_lock_unlock(&stateLock);
  return moves;
}

void defi_overlay_when_still(dispatch_block_t work) {
  os_unfair_lock_lock(&stateLock);
  BOOL waits = moving[0].count || moving[1].count || moving[2].count;
  if (waits) [whenStill addObject:[work copy]];
  os_unfair_lock_unlock(&stateLock);
  if (!waits) work();
}

os_log_t defi_motion_log(void) {
  static os_log_t log;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ log = os_log_create("com.qeude.defi", OS_LOG_CATEGORY_POINTS_OF_INTEREST); });
  return log;
}

void defi_motion_begin(const char *kind, uint64_t key) { os_signpost_event_emit(defi_motion_log(), OS_SIGNPOST_ID_EXCLUSIVE, "motion", "begin %{public}s %llu", kind, key); }
void defi_motion_end(const char *kind, uint64_t key) { os_signpost_event_emit(defi_motion_log(), OS_SIGNPOST_ID_EXCLUSIVE, "motion", "end %{public}s %llu", kind, key); }

/// An animation the render server runs for a known time. Each has its own key, so overlapping ones keep their own end.
/// `kind` is a literal.
void defi_motion_span(const char *kind, double seconds, double lead) {
  static atomic_ullong spans;
  if (!os_signpost_enabled(defi_motion_log()) || seconds <= 0) return;
  uint64_t key = atomic_fetch_add(&spans, 1) + 1;
  dispatch_queue_t main = dispatch_get_main_queue();
  if (lead > 0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(lead * NSEC_PER_SEC)), main, ^{ defi_motion_begin(kind, key); });
  else defi_motion_begin(kind, key);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((lead + seconds) * NSEC_PER_SEC)), main, ^{ defi_motion_end(kind, key); });
}

#pragma mark Threads

dispatch_queue_t defi_overlay_queue(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("com.qeude.defi.overlay", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0)); });
  return queue;
}

static dispatch_queue_t aside(void) { return dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0); }

static void later(double delay, dispatch_block_t work) {
  // Strict: a plain delay may come a tenth later.
  dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, defi_overlay_queue());
  dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(delay, 0) * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, 0);
  dispatch_source_set_event_handler(timer, ^{
    dispatch_source_cancel(timer);
    work();
  });
  dispatch_resume(timer);
}

void defi_overlay_later(OverlayPresenter *p, uint64_t motion, double delay, dispatch_block_t work) {
  later(delay, ^{ if (p->token == motion) work(); });
}

void defi_overlay_frames(NSArray<NSNumber *> *ids, void (^then)(FrozenFrames *)) {
  dispatch_async(dispatch_get_main_queue(), ^{
    FrozenFrames *frames;
    DEFI_CAUSE("poll", frames = defi_native_frames(ids));
    dispatch_async(defi_overlay_queue(), ^{ then(frames); });
  });
}

static WindowNote *noteOf(OverlayProxy *w) {
  WindowNote *n = [WindowNote new];
  n->id = w->id; n->pid = w->pid; n->app = w->app; n->frame = w->to;
  return n;
}

void defi_capture_soon(OverlayProxy *w) {
  WindowNote *note = noteOf(w);
  dispatch_async(aside(), ^{
    @autoreleasepool { defi_capture_window(note, NO); }
    defi_pictures_arrived();
  });
}

#pragma mark The surface

/// Main thread. One overlay for each display, as each moves on its own.
static NSMutableDictionary<NSNumber *, NSPanel *> *panels;
/// An opaque overlay hides the windows below: their apps stop drawing and show old content when it lifts. The overlay
/// stays just below 1 (macOS takes a layer at 0.999 for opaque), over an opaque backing pierced inside each window.
static const double DRAWING = 0.997;

void defi_clear_event_shape(NSInteger window) {
  static int32_t (*newRegion)(void **), (*setShape)(int32_t, uint32_t, void *), (*release)(void *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    setShape = defi_skylight("SLSSetWindowEventShape", "CGSSetWindowEventShape");
    newRegion = defi_skylight("CGSNewEmptyRegion", "SLSNewEmptyRegion");
    release = defi_skylight("CGSReleaseRegion", "SLSReleaseRegion");
  });
  void *region = NULL;
  if (window <= 0 || !setShape || !newRegion || !release || newRegion(&region) || !region) return;
  setShape(defi_connection(), (uint32_t)window, region);
  release(region);
}

static CGRect flipped(CGRect f) { return CGRectMake(f.origin.x, NSMaxY(NSScreen.screens.firstObject.frame) - CGRectGetMaxY(f), f.size.width, f.size.height); }

/// Orders nothing, so tests may build one.
NSPanel *defi_overlay_panel(CGRect frame) {
  NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
  panel.opaque = NO; panel.backgroundColor = NSColor.clearColor; panel.hasShadow = NO; panel.ignoresMouseEvents = YES;
  // Above ordinary windows and their dims: floating panels, the Dock and the menu bar stay in view above the motion.
  panel.level = NSNormalWindowLevel + 2;
  panel.sharingType = NSWindowSharingReadOnly;
  // Not a fullscreen auxiliary: window pictures must never cover a fullscreen Space.
  panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
  panel.animationBehavior = NSWindowAnimationBehaviorNone;
  panel.hidesOnDeactivate = NO; panel.releasedWhenClosed = NO; panel.excludedFromWindowsMenu = YES;
  panel.title = @"Defi Ribbon";
  NSView *view = [[NSView alloc] initWithFrame:CGRectMake(0, 0, frame.size.width, frame.size.height)];
  view.wantsLayer = YES;
  OverlayRoot *root = [OverlayRoot new];
  root.frame = view.bounds;
  root->rate = 120;
  root.masksToBounds = YES; root.hidden = YES;
  root.opacity = DRAWING;
  // Each layer keeps its own opacity, which spares the compositor a pass and leaves nothing opaque over the lines.
  root.allowsGroupOpacity = NO;
  CALayer *backdrop = [CALayer new];
  // A motion waits for the wallpaper, so this always covers the screen.
  backdrop.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
  backdrop.zPosition = -1000;
  [root addSublayer:backdrop];
  CALayer *host = [CALayer new], *backing = [CALayer new];
  backing.hidden = YES;
  CALayer *warmth = [CALayer new];
  // Too faint to change a pixel, but drawn.
  warmth.backgroundColor = CGColorGetConstantColor(kCGColorBlack); warmth.opacity = 0.001; warmth.hidden = YES;
  host.sublayers = @[backing, warmth, root];
  view.layer = host;
  panel.contentView = view;
  return panel;
}

/// Makes the overlay of a display, or moves it there. It stays ordered in, hidden, so a motion never waits for the main
/// thread.
static void prepareSurface(OverlayScreen s) {
  if (!defi_overlay_enabled()) return;
  CGRect area = defi_overlay_area(s), frame = flipped(area);
  NSNumber *key = @(s.display);
  panels = panels ?: [NSMutableDictionary new];
  NSPanel *panel = panels[key];
  BOOL changed = !panel || !CGRectEqualToRect(panel.frame, frame);
  if (!panel) panel = panels[key] = defi_overlay_panel(frame);
  else if (changed) [panel setFrame:frame display:NO];
  CALayer *backing = panel.contentView.layer.sublayers.firstObject;
  OverlayRoot *root = (OverlayRoot *)panel.contentView.layer.sublayers.lastObject;
  defi_quiet();
  root.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
  root.hidden = YES;
  backing.frame = root.frame;
  backing.hidden = YES;
  CALayer *warmth = panel.contentView.layer.sublayers[1];
  warmth.frame = root.frame;
  [CATransaction commit];
  if (!panel.visible) {
    [panel orderFrontRegardless];
    changed = YES;
  }
  if (changed) defi_clear_event_shape(panel.windowNumber);
  dispatch_async(defi_overlay_queue(), ^{
    OverlayPresenter *p = [OverlayPresenter on:s.display];
    if (!defi_overlay_enabled() || p->presenting || (p->root == root && CGRectEqualToRect(p->area, area))) return;
    p->root = root; p->backing = backing; p->warmth = warmth; p->backdrop = root.sublayers.firstObject; p->area = area;
    [p->cards.allValues makeObjectsPerformSelector:@selector(removeFromSuperlayer)];
    [p->cards removeAllObjects];
  });
}

NSSet<NSNumber *> *defi_overlay_surfaces(void) {
  NSMutableSet *out = [NSMutableSet new];
  for (NSPanel *panel in panels.allValues) if (panel.windowNumber > 0) [out addObject:@(panel.windowNumber)];
  return out;
}

void defi_overlay_refresh_screens(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    double top = NSMaxY(NSScreen.screens.firstObject.frame), cap = NSProcessInfo.processInfo.lowPowerModeEnabled ? 60 : INFINITY;
    OverlayScreen found[32];
    int count = 0;
    NSMutableSet<NSNumber *> *live = [NSMutableSet new];
    for (NSScreen *screen in NSScreen.screens) {
      NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
      if (!number || count == 32) continue;
      CGRect frame = screen.frame, visible = screen.visibleFrame;
      frame.origin.y = top - CGRectGetMaxY(frame);
      visible.origin.y = top - CGRectGetMaxY(visible);
      found[count++] = (OverlayScreen){number.unsignedIntValue, frame, visible, screen.backingScaleFactor, MAX(MIN(screen.maximumFramesPerSecond, cap), 1)};
      [live addObject:number];
    }
    BOOL granted = defi_capture_allowed();
    os_unfair_lock_lock(&stateLock);
    memcpy(screens, found, sizeof found);
    screenCount = count;
    authorized = granted;
    reducesMotion = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    [moving[MOVES_STRIP] intersectSet:live];
    NSArray<dispatch_block_t> *waiting = settled();
    os_unfair_lock_unlock(&stateLock);
    for (dispatch_block_t work in waiting) work();
    defi_keep_displays(found, count);
    if (!defi_overlay_enabled()) return;
    for (NSNumber *display in panels.allKeys) {
      if ([live containsObject:display]) continue;
      [panels[display] orderOut:nil];
      panels[display] = nil;
    }
    dispatch_async(defi_overlay_queue(), ^{
      for (OverlayPresenter *p in OverlayPresenter.all) if (![live containsObject:@(p->display)]) [p retire];
    });
    // Each new or reshaped display is ready now: its first motion must not switch at once for want of a surface.
    for (int i = 0; i < count; i++) {
      if (CGRectEqualToRect(panels[@(found[i].display)].frame, flipped(defi_overlay_area(found[i])))) continue;
      prepareSurface(found[i]);
      defi_request_background(found[i], NO);
    }
  });
}

BOOL defi_overlay_enabled(void) { return atomic_load_explicit(&enabled, memory_order_relaxed); }

void defi_overlay_enable(uint64_t on) {
  if (atomic_exchange(&enabled, on != 0) == (on != 0)) return;
  if (on) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      void (^refresh)(NSNotification *) = ^(NSNotification *n) { defi_overlay_refresh_screens(); };
      // Low Power Mode trades smoothness for battery: animations then ask for 60 Hz at most.
      [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:nil usingBlock:refresh];
      [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:nil usingBlock:refresh];
      [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil queue:nil usingBlock:refresh];
    });
    defi_overlay_refresh_screens();
    return;
  }
  dispatch_async(defi_overlay_queue(), ^{
    if (defi_overlay_enabled()) return;
    for (OverlayPresenter *p in OverlayPresenter.all) {
      [p cancel:"disabled"];
      p->root = nil;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      for (NSPanel *panel in panels.allValues) [panel orderOut:nil];
      [panels removeAllObjects];
      // On again meanwhile, it needs surfaces in place of those just detached.
      if (defi_overlay_enabled()) defi_overlay_refresh_screens(); else defi_clear_pictures();
    });
  });
}

/// The shortcut's modifier is down: a motion may follow. At rest a ProMotion display and the GPU slow down, and drew the
/// first frames of a motion late: some 50 ms of drawing every frame wakes them.
static atomic_bool modifierHeld;

void defi_overlay_expect(BOOL matches, BOOL released) {
  // Shift added to it is still a shortcut under way.
  BOOL held = matches || (!released && atomic_load(&modifierHeld));
  if (atomic_exchange(&modifierHeld, held) || !held || !defi_overlay_enabled()) return;
  dispatch_async(defi_overlay_queue(), ^{ for (OverlayPresenter *p in OverlayPresenter.all) [p warm]; });
}

#pragma mark One display

@implementation OverlayMotion
@end
@implementation OverlaySlide
@end

static NSMutableDictionary<NSNumber *, OverlayPresenter *> *presenters;

static NSArray<NSNumber *> *idsOf(NSArray<OverlayProxy *> *windows) {
  NSMutableArray *out = [NSMutableArray arrayWithCapacity:windows.count];
  for (OverlayProxy *w in windows) [out addObject:@(w->id)];
  return out;
}

static double moved(CGRect a, CGRect b) { return hypot(CGRectGetMidX(b) - CGRectGetMidX(a), CGRectGetMidY(b) - CGRectGetMidY(a)); }
static double resized(CGRect a, CGRect b) { return fabs(b.size.width - a.size.width) + fabs(b.size.height - a.size.height); }
static BOOL drawnLight(WindowPicture *p) {
  return p && CFGetTypeID((__bridge CFTypeRef)p->contents) == CGImageGetTypeID() && defi_drawn_light((__bridge CGImageRef)p->contents, p->scale);
}

static BOOL resizes(CGRect a, CGRect b) { return fabs(b.size.width - a.size.width) >= 2 || fabs(b.size.height - a.size.height) >= 2; }

static double stopOf(CGRect from, CGRect to, Launch launch, Spring s) {
  return MAX(defi_visual_stop(moved(from, to), launch.position, s.stiffness, s.damping), defi_visual_stop(resized(from, to), launch.size, s.stiffness, s.damping));
}

static BOOL shows(WindowPicture *p, CGSize size) { return p && defi_sizes_match(p->size, size); }

/// What waits for the windows below, from the end of the spring to the overlay's fade.
@interface OverlayLanding : NSObject {
 @public
  OverlayPresenter *presenter;
  uint64_t motion;
  FrozenFrames *targets, *requested, *starts;
  NSSet<NSNumber *> *leaving;
  NSArray<NSNumber *> *closed;
  NSSet<NSNumber *> *drawn;
}
- (void)start;
@end

@implementation OverlayPresenter

+ (OverlayPresenter *)on:(uint32_t)display {
  presenters = presenters ?: [NSMutableDictionary new];
  OverlayPresenter *p = presenters[@(display)];
  if (p) return p;
  p = presenters[@(display)] = [OverlayPresenter new];
  p->display = display;
  return p;
}

+ (NSArray<OverlayPresenter *> *)all { return presenters.allValues; }

- (instancetype)init {
  self = [super init];
  cards = [NSMutableDictionary new]; slides = [NSMutableDictionary new]; openings = [Frames new]; unopened = [NSMutableSet new];
  resizing = [NSMutableSet new]; veiled = [NSMutableSet new]; refreshing = [NSMutableSet new]; standIns = [NSMutableSet new]; unsettled = [NSMutableSet new];
  departing = remaining = known = [NSSet set];
  closing = [NSMutableArray new]; pinCovers = [NSMutableArray new];
  ownSlot = previewSlot = previewHint = CGRectNull;
  still = YES;
  spring = defi_look.spring;
  return self;
}

/// Its display is gone: its motion stops and its windows' borders come back.
- (void)retire {
  [self cancel:"display-removed"];
  borderRestore++;
  defi_borders_hide(display, [NSSet set], NO, NO);
  [presenters removeObjectForKey:@(display)];
}

/// Draws every frame for a moment, without showing anything. A modifier held longer is for something else.
- (void)warm {
  if (!root || presenting || reducesMotion || NSProcessInfo.processInfo.lowPowerModeEnabled) return;
  warmUntil = now() + 0.4;
  if (warmth.hidden) {
    CABasicAnimation *stir = [CABasicAnimation animationWithKeyPath:@"opacity"];
    // A move too small to see draws no frame: the display would rest again. This one draws each of them.
    stir.fromValue = @0.001; stir.toValue = @0.004; stir.duration = 0.1; stir.autoreverses = YES; stir.repeatCount = INFINITY;
    defi_quiet();
    warmth.hidden = NO;
    defi_start(stir, warmth, @"warm", 0);
    defi_commit();
  }
  if (!cooling) [self coolLater];
}

- (void)coolLater {
  cooling = YES;
  later(warmUntil - now(), ^{
    self->cooling = NO;
    // A motion cools down as it ends.
    if (self->presenting) return;
    if (self->warmUntil > now()) [self coolLater]; else [self cool];
  });
}

- (void)cool {
  if (warmth.hidden) return;
  defi_quiet();
  [warmth removeAllAnimations];
  warmth.hidden = YES;
  defi_commit();
}

- (BOOL)fallback:(const char *)reason {
  os_log(defi_overlay_log(), "fallback %{public}s", reason);
  [self cancel:reason];
  return NO;
}

- (BOOL)seen:(CGRect)frame { return defi_layer_shows(frame, root.bounds); }
- (CGRect)local:(CGRect)frame { return defi_overlay_local(frame, area); }

/// An opaque backing with a point missing inside each frame. A window seen through one stays visible to macOS, while its
/// shadow, whose redraw at a focus change costs the motion a frame, stays covered: a line across the screen lost that.
- (void)pierce:(NSArray<NSValue *> *)frames {
  CGSize size = root.bounds.size;
  NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *rows = [NSMutableDictionary new];
  for (NSValue *value in frames) {
    CGRect f = CGRectIntersection([self local:value.rectValue], root.bounds);
    if (f.size.width < 8 || f.size.height < 8) continue;
    // Three, as a floating window can cover one.
    for (int i = 1; i <= 3; i++) {
      NSNumber *y = @((int)(f.origin.y + f.size.height * i / 4));
      if (!rows[y]) rows[y] = [NSMutableIndexSet new];
      [rows[y] addIndex:(NSUInteger)(f.origin.x + f.size.width * i / 4)];
    }
  }
  NSMutableArray<CALayer *> *pieces = [NSMutableArray new];
  void (^fill)(double, double, double, double) = ^(double x, double y, double width, double height) {
    if (width <= 0 || height <= 0) return;
    CALayer *piece = [CALayer new];
    piece.opaque = YES; piece.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
    piece.frame = CGRectMake(x, y, width, height);
    [pieces addObject:piece];
  };
  double top = 0;
  for (NSNumber *row in [rows.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    double y = row.doubleValue;
    fill(0, top, size.width, y - top);
    __block double x = 0;
    [rows[row] enumerateIndexesUsingBlock:^(NSUInteger hole, BOOL *stop) { fill(x, y, hole - x, 1); x = hole + 1; }];
    fill(x, y, size.width - x, 1);
    top = y + 1;
  }
  fill(0, top, size.width, size.height - top);
  backing.sublayers = pieces;
}

/// The strip stops at a pinned column as at a screen edge: wallpaper covers the gaps around the column.
- (void)coverPins:(NSArray<OverlayProxy *> *)windows {
  CGPoint spans[2];
  int count = defi_pin_covers(windows, area, ^double(uint64_t window) { return defi_corner_radius((uint32_t)window); }, spans);
  while (pinCovers.count > count) {
    [pinCovers.lastObject removeFromSuperlayer];
    [pinCovers removeLastObject];
  }
  CGRect bounds = root.bounds, wallpaper = backdrop.contentsRect;
  for (int i = 0; i < count; i++) {
    if (i == pinCovers.count) {
      CALayer *cover = [CALayer new];
      cover.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
      // Over the strip and its selected column, under the scratchpad.
      cover.zPosition = 110000;
      [pinCovers addObject:cover];
      [root addSublayer:cover];
    }
    CALayer *cover = pinCovers[i];
    cover.frame = CGRectMake(spans[i].x, 0, spans[i].y - spans[i].x, bounds.size.height);
    if (cover.contents != backdrop.contents) cover.contents = backdrop.contents;
    cover.contentsRect = CGRectMake(wallpaper.origin.x + wallpaper.size.width * spans[i].x / bounds.size.width, wallpaper.origin.y,
                                    wallpaper.size.width * cover.bounds.size.width / bounds.size.width, wallpaper.size.height);
  }
}

/// A window closed under the overlay shrinks and fades behind the reflow, as in Niri.
- (void)close:(ShownWindow *)w {
  WindowPicture *picture = defi_picture(w->id);
  CGRect frame = [self local:w->frame];
  if (!shows(picture, w->frame.size) || ![self seen:frame]) return;
  CALayer *card = [CALayer new];
  card.contents = picture->contents;
  card.frame = frame;
  if (picture->composited) {
    card.cornerRadius = defi_corner_radius((uint32_t)w->id); card.cornerCurve = kCACornerCurveContinuous; card.masksToBounds = YES;
  }
  card.zPosition = -10; card.opacity = 0;
  card.transform = CATransform3DMakeScale(0.92, 0.92, 1);
  CABasicAnimation *shrink = [CABasicAnimation animationWithKeyPath:@"transform.scale"], *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  shrink.fromValue = @1; shrink.toValue = @0.92; fade.fromValue = @1; fade.toValue = @0;
  CAAnimationGroup *both = [CAAnimationGroup new];
  both.animations = @[shrink, fade]; both.duration = 0.16;
  both.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  [root addSublayer:card];
  defi_start(both, card, @"close", 0);
  [closing addObject:card];
  later(0.18, ^{
    if (![self->closing containsObject:card]) return;
    [self->closing removeObject:card];
    defi_quiet();
    [card removeFromSuperlayer];
    [CATransaction commit];
  });
}

/// It presses into place, and leans its way and back.
- (void)nudge:(NSNumber *)window lean:(double)lean scale:(double)scale at:(double)at {
  OverlayCard *card = cards[window];
  if (!card) return;
  CATransform3D leaned = CATransform3DScale(CATransform3DMakeTranslation(lean, 0, 0), scale, scale, 1);
  CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
  a.values = @[[NSValue valueWithCATransform3D:CATransform3DIdentity], [NSValue valueWithCATransform3D:leaned], [NSValue valueWithCATransform3D:CATransform3DIdentity]];
  a.keyTimes = @[@0, @0.4, @1];
  a.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut], [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
  a.duration = 0.22;
  defi_start(a, card, @"nudge", at);
}

/// The velocity of a card mid-flight, from the slide it is on.
- (void)velocityOf:(NSNumber *)window at:(double)at position:(CGPoint *)position size:(CGSize *)size {
  OverlaySlide *s = slides[window];
  *position = CGPointZero;
  *size = CGSizeZero;
  if (!s) return;
  double after = MAX(at - s->start, 0), along = defi_spring_rate(spring.stiffness, spring.damping, after, s->launch.position);
  double growing = defi_spring_rate(spring.stiffness, spring.damping, after, s->launch.size);
  *position = CGPointMake((CGRectGetMidX(s->to) - CGRectGetMidX(s->from)) * along, (CGRectGetMidY(s->to) - CGRectGetMidY(s->from)) * along);
  *size = CGSizeMake((s->to.size.width - s->from.size.width) * growing, (s->to.size.height - s->from.size.height) * growing);
}

- (void)slide:(NSNumber *)window from:(CGRect)from to:(CGRect)to at:(double)at launch:(Launch)launch {
  OverlaySlide *s = [OverlaySlide new];
  s->from = from; s->to = to; s->start = at; s->launch = launch;
  slides[window] = s;
}

/// Draws a motion from what shows now. NO when the windows must move at once instead.
- (BOOL)begin:(OverlayMotion *)m {
  double began = now();
  // A layout landing mid-drag leaves the held window to the pointer.
  uint64_t held = drag == DRAG_CARRY || drag == DRAG_STRETCH || drag == DRAG_HOST ? dragged : 0;
  if (!defi_overlay_enabled() || reducesMotion) return [self fallback:"disabled"];
  OverlayScreen screen;
  os_unfair_lock_lock(&stateLock);
  BOOL allowed = authorized;
  os_unfair_lock_unlock(&stateLock);
  if (!allowed || !screenOf(display, &screen)) {
    defi_overlay_refresh_screens();
    return [self fallback:allowed ? "screen" : "permission"];
  }
  // Down to the screen's bottom: a window dragged under the Dock must stay hidden, and the Dock is above the overlay anyway.
  if (!root || !CGRectEqualToRect(area, defi_overlay_area(screen))) {
    dispatch_async(dispatch_get_main_queue(), ^{ prepareSurface(screen); });
    return [self fallback:"surface"];
  }
  id background = defi_background(display);
  if (!background || CGImageGetWidth((__bridge CGImageRef)background) != (size_t)(screen.frame.size.width * screen.scale)) {
    defi_request_background(screen, NO);
    return [self fallback:"background"];
  }

  BOOL released = releasesPan;
  // The swapped neighbour passes beneath the column, though it shows at neither end.
  double direction = 0;
  uint64_t swapped = m->held || m->holds || released ? 0 : defi_column_swap(m->selected, m->windows, area, &direction);
  NSMutableArray<OverlayProxy *> *shown = [NSMutableArray new];
  for (OverlayProxy *w in m->windows) {
    OverlayCard *card = cards[@(w->id)];
    if (w->id == held) continue;
    // A released gesture also brings back windows it drew on screen but that rest off it.
    BOOL drawn = released && card && [self seen:defi_drawn_frame(card)];
    if (!(m->whole || drawn || meets(w->from, area) || meets(w->to, area) || w->id == swapped)) continue;
    // A window parked for the whole motion moves with a released gesture's stack: sent to its parking slot, it crossed
    // the screen.
    if (released && CGRectEqualToRect(w->from, w->to) && ![self seen:[self local:w->to]]) continue;
    [shown addObject:w];
  }
  if (!shown.count && !m->holds && !released) {
    // Windows moving off screen under a hold stay hidden; the hold goes on.
    if (presenting && holdUntil > now()) return NO;
    return [self fallback:"no-visible-window"];
  }

  NSArray<ShownWindow *> *onScreen = defi_known_windows();
  if (!onScreen.count) onScreen = defi_shown_windows();
  // A managed window outside this motion is never drawn still: the list may show it at the place it just left.
  NSMutableSet<NSNumber *> *managed = [NSMutableSet setWithArray:idsOf(m->windows)], *listed = [NSMutableSet new];
  [managed unionSet:m->managed];
  NSMutableDictionary<NSNumber *, NSNumber *> *depths = [NSMutableDictionary new];
  NSMutableDictionary<NSNumber *, ShownWindow *> *natives = [NSMutableDictionary new];
  for (NSUInteger i = 0; i < onScreen.count; i++) {
    NSNumber *window = @(onScreen[i]->id);
    [listed addObject:window];
    if (natives[window]) continue;
    natives[window] = onScreen[i];
    // Stacked like the screen, parked windows beneath.
    depths[window] = @(onScreen.count - i);
  }
  // The list still holds a window just closed: drawn as a still, it lingered over the reflow.
  NSMutableSet<NSNumber *> *gone = [known mutableCopy], *next = m->managed.count ? [known mutableCopy] : [NSMutableSet setWithSet:known];
  [gone intersectSet:listed];
  [gone minusSet:managed];
  if (!m->managed.count) [gone removeAllObjects]; else [next intersectSet:listed];
  [next unionSet:managed];
  known = next;

  // Sheets and child windows ride their parent, as macOS moves them.
  NSMutableDictionary<NSNumber *, OverlayProxy *> *movers = [NSMutableDictionary new];
  NSMutableSet<NSNumber *> *processes = [NSMutableSet new];
  for (OverlayProxy *w in m->windows) {
    movers[@(w->id)] = movers[@(w->id)] ?: w;
    [processes addObject:@(w->pid)];
  }
  NSMutableArray<ShownWindow *> *others = [NSMutableArray new];
  NSMutableArray<NSNumber *> *children = [NSMutableArray new];
  for (ShownWindow *w in onScreen) {
    if ([known containsObject:@(w->id)] || w->pid == getpid() || w->layer) continue;
    [others addObject:w];
    if ([processes containsObject:@(w->pid)]) [children addObject:@(w->id)];
  }
  NSDictionary<NSNumber *, NSNumber *> *owners = children.count ? defi_attached_owners(children, [NSSet setWithArray:movers.allKeys]) : @{};
  NSMutableSet<NSNumber *> *attached = [NSMutableSet new];
  NSMutableArray<WindowNote *> *notes = [NSMutableArray new];
  NSNumber *carried = @(m->carried ?: held);
  for (ShownWindow *w in others) {
    NSNumber *window = @(w->id), *owner = owners[window];
    // A held window's sheet is not drawn: the native one stays under the overlay until the drop.
    if ([owner isEqual:carried]) {
      [cards[window] removeFromSuperlayer];
      cards[window] = nil;
      continue;
    }
    OverlayProxy *fixed = [OverlayProxy new];
    fixed->id = w->id; fixed->pid = w->pid; fixed->app = @""; fixed->from = fixed->to = w->frame; fixed->unmanaged = YES;
    OverlayProxy *mover = owner ? movers[owner] : nil;
    BOOL rides = mover && natives[owner];
    if (rides) {
      fixed->from = defi_attached_place(w->frame, natives[owner]->frame, mover->from);
      fixed->to = defi_attached_place(w->frame, natives[owner]->frame, mover->to);
      if (!meets(fixed->from, area) && !meets(fixed->to, area)) continue;
    } else if (defi_seen_area(w->frame, area) <= 1.01) continue;
    WindowNote *note = noteOf(fixed);
    note->attached = rides;
    [notes addObject:note];
    // One that has no picture is covered for a moment instead of costing the animation, and taken for the next motion.
    if (!shows(defi_picture(w->id), fixed->from.size)) continue;
    if (rides) [attached addObject:window];
    [shown addObject:fixed];
  }
  stills = notes;

  NSMutableDictionary<NSNumber *, NSValue *> *drawn = [NSMutableDictionary new];
  if (presenting) for (NSNumber *window in cards) drawn[window] = @(defi_drawn_frame(cards[window]));
  uint64_t dropping = drag == DRAG_DROP ? dragged : 0;
  CALayer *lifted = dropping && cards[@(dropping)] ? cards[@(dropping)]->part[SHADOW] : nil;
  float lift = lifted ? (lifted.presentationLayer ?: lifted).opacity : 0;
  double at = now();
  CGPoint panned = panVelocity;
  releasesPan = NO;
  token++;
  // The window the desktop shows lit as the motion starts, which may already be the motion's own target.
  uint64_t lit = litWindow != m->selected ? litWindow : at - litAt < DIM_FADE ? dimmedFrom : 0;
  selected = m->selected;
  borderRestore++;
  defi_quiet();
  root->rate = screen.rate;
  backdrop.frame = root.bounds;
  // The same surface every time: cropping it would send a 5K texture to the compositor right as the motion starts.
  if (backdrop.contents != background) backdrop.contents = background;
  backdrop.contentsRect = CGRectMake((area.origin.x - screen.frame.origin.x) / screen.frame.size.width,
                                     (CGRectGetMaxY(screen.frame) - CGRectGetMaxY(area)) / screen.frame.size.height,
                                     area.size.width / screen.frame.size.width, area.size.height / screen.frame.size.height);
  // Windows in view outrank the others for the budget, and arriving ones those that leave: a switch lands sharp. Parked
  // ones keep their own rank: marked with the motion, they had the next column reduced and restored at every step.
  NSMutableArray<NSNumber *> *inView = [NSMutableArray new], *arriving = [NSMutableArray new], *reduced = [NSMutableArray new];
  NSMutableSet<NSNumber *> *ids = [NSMutableSet new];
  for (OverlayProxy *w in shown) {
    NSNumber *window = @(w->id);
    [ids addObject:window];
    BOOL arrives = [self seen:[self local:w->to]];
    if (arrives) [arriving addObject:window];
    if (!arrives && ![self seen:[self local:w->from]]) continue;
    [inView addObject:window];
    WindowPicture *p = defi_picture(w->id);
    if (p && p->reduced) [reduced addObject:window];
  }
  defi_pictures_shown(inView, at + 0.001);
  defi_pictures_shown(arriving, at + 0.002);
  if (reduced.count) defi_pictures_restore(reduced);
  // One command can send two layouts, the second with fewer windows: mid-motion, one left out keeps travelling.
  for (NSNumber *window in cards.allKeys) {
    if ([ids containsObject:window] || drawn[window]) continue;
    [cards[window] removeFromSuperlayer];
    cards[window] = nil;
  }

  // From rest, a motion starts two frames after its commit: the pictures reach the compositor first, and an earlier
  // clock showed its opening frames all at once.
  double rest = now() + 2 / screen.rate, stop = 0;
  // Mid-flight windows go on from where they are drawn, at their velocity. A card an earlier motion left off screen
  // starts from the planned place: continuing it came in diagonally from a corner.
  Flight *flights = calloc(shown.count + 1, sizeof *flights);
  size_t flying = 0;
  NSMutableDictionary<NSNumber *, NSNumber *> *flightOf = [NSMutableDictionary new];
  for (OverlayProxy *w in shown) {
    NSNumber *window = @(w->id);
    if (!drawn[window] || flightOf[window]) continue;
    CGRect current = drawn[window].rectValue;
    if (!released && ![self seen:current]) continue;
    Flight *f = &flights[flying];
    f->from = [self local:w->from]; f->drawn = current;
    [self velocityOf:window at:at position:&f->velocity size:&f->sizeVelocity];
    if (released) { f->velocity = panned; f->sizeVelocity = CGSizeZero; }
    f->floats = w->pinned || w->floats || [defi_look_floating containsObject:window];
    flightOf[window] = @(flying++);
  }
  Spring s = defi_look.spring;
  if (m->transform) s.damping = MAX(s.damping, 1);
  spring = s;
  NSSet<NSNumber *> *column = defi_selected_column(m->selected, shown);
  double (^depthOf)(OverlayProxy *) = ^double(OverlayProxy *w) {
    double stacked = depths[@(w->id)].doubleValue;
    BOOL chosen = w->id == m->selected;
    if (w->tucked) return -1;
    if (w->pinned) return 150000;
    if (w->floats) return 120000 + (chosen ? 10000 : stacked);
    // The active column travels above the windows it crosses, as in Niri.
    if (chosen) return 100000;
    return [column containsObject:@(w->id)] ? 99999 : stacked;
  };

  // From rest, a resize waits for the apps' new pixels, as in Niri. A hold is at rest too.
  BOOL waits = NO;
  if ((!presenting || [self isHolding]) && !m->held && !m->holds && !released && m->transform) {
    for (OverlayProxy *w in shown) waits = waits || (!w->card && !w->appears && [self seen:[self local:w->to]] && resizes(w->from, w->to));
  }
  // A new window shows once its app has drawn it at its slot's size: until then, only its old content in the corner of a
  // blank card could show. Its neighbours move at once.
  NSMutableArray<OverlayProxy *> *opening = [NSMutableArray new];
  Frames *waiting = [Frames new];
  if (!m->held && !m->holds && !waits) {
    for (OverlayProxy *w in shown) {
      NSNumber *window = @(w->id);
      if (![self seen:[self local:w->to]]) continue;
      NSValue *old = openings[window];
      if (!old && w->hasPlaced && (!defi_sizes_match(w->placed, w->to.size) || drawnLight(defi_picture(w->id)))) old = @(w->placed);
      if (!old) continue;
      [opening addObject:w];
      waiting[window] = waiting[window] ?: old;
    }
  }
  [unopened addObjectsFromArray:openings.allKeys];
  openings = waiting;
  [unopened minusSet:[NSSet setWithArray:openings.allKeys]];
  [unopened intersectSet:ids];
  for (NSNumber *window in unopened.allObjects) if (defi_picture(window.unsignedLongLongValue)) [unopened removeObject:window];

  resizedInView = NO;
  // A released gesture moved the whole stack as one: what this motion leaves out settles with it.
  CGPoint rigid = CGPointZero;
  NSMutableArray<OverlayProxy *> *resized = [NSMutableArray new];
  NSMutableArray<void (^)(double)> *deferred = [NSMutableArray new];
  NSMutableSet<NSNumber *> *painted = [NSMutableSet new];
  int pictured = 0;
  for (OverlayProxy *w in shown) {
    NSNumber *window = @(w->id);
    OverlayCard *card = cards[window];
    if (!card) card = cards[window] = defi_card();
    if (!card.superlayer) [root addSublayer:card];
    Flight *f = flightOf[window] ? &flights[flightOf[window].intValue] : NULL;
    CGRect from = f ? f->drawn : [self local:w->from], to = [self local:w->to];
    CGPoint velocity = f ? f->velocity : CGPointZero;
    CGSize growing = f ? f->sizeVelocity : CGSizeZero;
    BOOL rides = !f && !w->appears && !w->pinned && !w->floats && defi_entering_start(&from, to, flights, flying, &velocity);
    // Already leaving the screen, it keeps its course: retargeted to its parking slot, it crossed the screen.
    if (f && ![self seen:to] && ![self seen:card.frame]) to = card.frame;
    // Off screen at both ends across two edges: the straight path would cut through the screen, so it jumps. A strip
    // sweep still passes by.
    if (fabs(to.origin.y - from.origin.y) > 4 && ![self seen:from] && ![self seen:to]) from = to;
    CGPoint across = CGPointMake(CGRectGetMidX(to) - CGRectGetMidX(from), CGRectGetMidY(to) - CGRectGetMidY(from));
    if (released && f && hypot(across.x, across.y) > hypot(rigid.x, rigid.y)) rigid = across;
    if ([self seen:to] && resizes(from, to)) {
      resizedInView = YES;
      if (!w->card && !w->appears && !m->held && !m->holds) [resized addObject:w];
    }
    // The dim on screen as the motion takes over: the card's own, or the desktop's.
    CALayer *dim = card->part[DIM];
    BOOL bright = (w->id == lit || [defi_look_floating containsObject:window] || [defi_look_others containsObject:window]) && [self seen:from];
    float dimFrom = presenting && !card.hidden ? (dim.presentationLayer ?: dim).opacity : bright ? 0 : defi_look.ring.dim;
    [card removeAllAnimations];
    card.hidden = NO;
    for (CALayer *part in card.sublayers) [part removeAllAnimations];
    WindowPicture *picture = w->card ? nil : defi_picture(w->id);
    int look = defi_style(card, w, w->id == m->selected, dimFrom, ![self seen:to], picture);
    // Parked for the whole motion, its sliver gets no ring and no rail, as at rest.
    if (![self seen:from] && ![self seen:to]) card->part[BORDER].hidden = card->part[TABS].hidden = YES;
    if (look == 1) pictured++;
    if (look == 2) [veiled addObject:window]; else [veiled removeObject:window];
    if (picture && picture->reduced) [standIns addObject:window]; else [standIns removeObject:window];
    // A sheet stays just above the window it rides.
    card.zPosition = [attached containsObject:window] ? depthOf(movers[owners[window]]) + 0.5 : depthOf(w);
    if (waits) {
      card.frame = from;
      card.opacity = [unopened containsObject:window] ? 0 : 1;
      defi_place_parts(card, from.size);
      [self slide:window from:from to:from at:at launch:(Launch){0}];
      [deferred addObject:^(double start) {
        OverlayCard *card = self->cards[window];
        if (!card) return;
        Launch launch = defi_move(card, from, to, CGPointZero, CGSizeZero, s, start);
        [self slide:window from:from to:to at:start launch:launch];
        defi_move_parts(card, from.size, to.size, CGSizeZero, s, start);
        if ([painted containsObject:window]) [self dissolve:window into:to.size at:start];
      }];
      stop = MAX(stop, stopOf(from, to, (Launch){0}, s));
      continue;
    }
    // Mid-flight windows turn at once: holding them still would stall their motion.
    double start = f || rides ? at : rest;
    Launch launch = defi_move(card, from, to, velocity, growing, s, start);
    [self slide:window from:from to:to at:start launch:launch];
    stop = MAX(stop, start - at + stopOf(from, to, launch, s));
    card.opacity = 1;
    if (w->id == dropping && lift > RESTING_SHADOW + 0.01) {
      card->part[SHADOW].opacity = RESTING_SHADOW;
      defi_fade(card->part[SHADOW], @"opacity", lift, RESTING_SHADOW, 0.16, kCAMediaTimingFunctionEaseOut, start);
    }
    if (openings[window] || [unopened containsObject:window]) card.opacity = 0;
    else if (w->appears) {
      stop = MAX(stop, start - at + 0.2);
      defi_open(card, start);
    }
    defi_move_parts(card, from.size, to.size, growing, s, start);
  }
  free(flights);
  NSMutableArray<OverlayProxy *> *free = [NSMutableArray new];
  for (OverlayProxy *w in shown) if (w->id != m->carried && w->id != held) [free addObject:w];
  [self coverPins:free];

  // Otherwise nothing on screen would say that a column as wide as the screen moved, or was pinned where it stood.
  NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *nudges = [NSMutableDictionary new];
  if (swapped) for (NSNumber *window in column.count ? column : [NSSet setWithObject:@(m->selected)]) nudges[window] = @[@(40 * direction), @0.96];
  if (!m->held && !m->holds) for (OverlayProxy *w in shown) if (w->docks) nudges[@(w->id)] = @[@(w->lean), @0.98];
  for (NSNumber *window in nudges) [self nudge:window lean:nudges[window][0].doubleValue scale:nudges[window][1].doubleValue at:rest];
  if (nudges.count) stop = MAX(stop, rest - at + 0.22);
  // Not a minimized or hidden one: macOS has already taken it away, so it would show twice.
  for (NSNumber *window in gone) if (!cards[window] && ![m->hidden containsObject:window]) [self close:natives[window]];
  if (released) {
    // Nothing shown moves (an empty workspace, or only stills): the stack returns by itself.
    if (hypot(rigid.x, rigid.y) < 1) rigid = panReturn;
    for (NSNumber *window in cards) {
      if ([ids containsObject:window]) continue;
      CGRect from = defi_drawn_frame(cards[window]);
      Launch launch = defi_move(cards[window], from, CGRectOffset(from, rigid.x, rigid.y), panned, CGSizeZero, defi_look.spring, 0);
      stop = MAX(stop, defi_visual_stop(hypot(rigid.x, rigid.y), launch.position, defi_look.spring.stiffness, defi_look.spring.damping));
    }
  }
  if (drag == DRAG_DROP) drag = DRAG_NONE;
  if (held) [self showSlotFollowing:0];
  // One already fading out from a drop stays.
  else if (placeholder && ![placeholder animationForKey:@"drop-fade"]) {
    [placeholder removeFromSuperlayer];
    placeholder = nil;
  }
  [root removeAnimationForKey:@"fade"];
  root.opacity = DRAWING;
  root.allowsGroupOpacity = NO;
  NSMutableArray<NSValue *> *below = [NSMutableArray new];
  for (OverlayProxy *w in m->windows) [below addObjectsFromArray:@[@(w->from), @(w->to)]];
  for (WindowNote *w in stills) [below addObject:@(w->frame)];
  [self pierce:below];
  root.hidden = backing.hidden = NO;
  root.mask = nil;
  // The overlay is on screen before any native window moves.
  if (!m->held) defi_commit();
  // The motion moved layers the pointer or the fingers hold: the next frame places them.
  if (drag != DRAG_NONE) defi_track_redraw();
  presenting = YES;
  holdStart = now();
  holdUntil = m->holds ? holdStart + 0.5 : 0;
  landsAfterHold = NO;
  // A hold is still: the snapshot that opens its window and the fresh pictures must not wait for it.
  defi_overlay_set_moving(!m->holds, display, MOVES_STRIP);
  if (!m->holds) {
    defi_motion_begin("ribbon", display);
    defi_overview_yield(display);
  }
  NSSet *bordered = m->borders ? [m->borders setByAddingObjectsFromSet:ids] : managed;
  if (![hiddenBorders isEqualToSet:bordered]) {
    hiddenBorders = bordered;
    defi_borders_hide(display, bordered, NO, NO);
  }

  NSNumber *hand = @(held);
  NSMutableDictionary<NSNumber *, NSValue *> *awaited = [NSMutableDictionary new], *asked = [NSMutableDictionary new];
  // A target showing at most a sliver is out of view, and macOS may keep it a title bar higher than asked.
  for (NSNumber *window in m->targets) {
    if ([window isEqual:hand] || defi_seen_area(m->targets[window].rectValue, area) <= 2) continue;
    awaited[window] = m->targets[window];
    asked[window] = m->requested[window];
  }
  targets = awaited; requested = asked;
  layout = m->layout;
  startedAt = now();
  NSMutableArray<WindowNote *> *landing = [NSMutableArray new];
  NSMutableSet<NSNumber *> *leaving = [NSMutableSet new], *out = [NSMutableSet new], *stay = [NSMutableSet new];
  Frames *starts = [Frames new];
  [refreshing removeAllObjects];
  for (OverlayProxy *w in m->windows) {
    NSNumber *window = @(w->id);
    starts[window] = starts[window] ?: @(w->from);
    if (leaves(w, area)) {
      [out addObject:window];
      if (w->id != held && !w->card) [leaving addObject:window];
    }
    if (defi_seen_area(w->to, area) > 2) [stay addObject:window];
    if (w->card) continue;
    WindowNote *note = noteOf(w);
    note->distance = defi_strip_distance(w->to, area);
    [landing addObject:note];
    WindowPicture *p = defi_picture(w->id);
    if (w->app.length && ![veiled containsObject:window] && meets(w->to, area) && p && startedAt - p->takenAt > 3) [refreshing addObject:window];
  }
  landedNotes = landing;
  [veiled intersectSet:ids];
  [standIns intersectSet:ids];
  os_log(defi_overlay_log(), "present windows=%lu pictures=%d veiled=%lu closing=%lu ms=%d", shown.count, pictured, veiled.count, gone.count, (int)((now() - began) * 1000));

  uint64_t motion = token;
  // One on its way out has nothing to show; a gesture would keep the others hidden until it ends.
  for (OverlayProxy *w in shown) if ([unopened containsObject:@(w->id)] && [self seen:[self local:w->to]]) defi_capture_soon(w);
  [resizing removeAllObjects];
  [resizing addObjectsFromArray:idsOf(resized)];
  if (resized.count && !waits) {
    // Mid-flight, a resize does not wait: the redrawn window dissolves in during the spring.
    for (NSNumber *delay in @[@0.05, @0.11, @0.165]) defi_overlay_later(self, motion, delay.doubleValue, ^{ [self retake:resized]; });
  }
  // Outgoing windows must be gone too, or a slow app's pops back into view as the overlay lifts.
  [unsettled minusSet:[NSSet setWithArray:targets.allKeys]];
  [unsettled removeObject:hand];
  [unsettled unionSet:leaving];
  departing = out;
  remaining = stay;
  still = NO;
  if (m->holds) stop = 0;
  landedNative = nil;
  if (m->held) return YES;

  OverlayLanding *land = [OverlayLanding new];
  land->presenter = self; land->motion = motion; land->targets = targets; land->requested = requested; land->starts = starts;
  land->leaving = [unsettled copy];
  land->closed = gone.allObjects;
  land->drawn = ids;
  void (^settle)(double) = ^(double after) {
    defi_overlay_later(self, motion, after, ^{
      [self stopped];
      [land start];
    });
  };
  if (deferred.count) {
    [self await:resized sizes:nil until:0.13 every:0.01 most:0.15 opening:NO motion:motion then:^(NSSet<NSNumber *> *redrawn, double waited) {
      [painted setSet:redrawn];
      [self launch:deferred];
      os_log(defi_overlay_log(), "resize-launch waitedMs=%d painted=%lu/%lu", (int)(waited * 1000), redrawn.count, resized.count);
      NSMutableArray *rest = [NSMutableArray new];
      for (OverlayProxy *w in resized) if (![redrawn containsObject:@(w->id)]) [rest addObject:w];
      if (rest.count) for (NSNumber *delay in @[@0.065, @0.135]) defi_overlay_later(self, motion, delay.doubleValue, ^{ [self retake:rest]; });
      settle(stop);
    }];
  } else if (opening.count) {
    [self await:opening sizes:openings until:0.25 every:0.016 most:0.28 opening:YES motion:motion then:^(NSSet<NSNumber *> *redrawn, double waited) {
      NSMutableArray<OverlayProxy *> *late = [NSMutableArray new];
      for (OverlayProxy *w in opening) if (![redrawn containsObject:@(w->id)]) [late addObject:w];
      os_log(defi_overlay_log(), "open-reveal waitedMs=%d late=%lu", (int)(waited * 1000), late.count);
      NSSet *opened = [NSSet setWithArray:self->openings.allKeys];
      [self->openings removeAllObjects];
      [self reveal:opened];
      for (OverlayProxy *w in late) if ([opened containsObject:@(w->id)]) [self->refreshing addObject:@(w->id)];
      if (late.count) defi_overlay_later(self, motion, 0.17, ^{ for (OverlayProxy *w in late) defi_capture_soon(w); });
      settle(MAX(stop - waited, 0.2));
    }];
  } else settle(stop);
  return YES;
}

/// Waits aside for the apps to redraw, `most` seconds at worst: a read of WindowServer can block for half a second. An
/// opening window whose app never did is taken as it is.
- (void)await:(NSArray<OverlayProxy *> *)windows sizes:(FrozenFrames *)sizes until:(double)until every:(double)every most:(double)most opening:(BOOL)opens
       motion:(uint64_t)motion then:(void (^)(NSSet<NSNumber *> *redrawn, double waited))then {
  double start = now();
  NSMutableArray<WindowNote *> *notes = [NSMutableArray new];
  NSMutableArray<NSValue *> *olds = [NSMutableArray new], *slots = [NSMutableArray new];
  for (OverlayProxy *w in windows) {
    [notes addObject:noteOf(w)];
    [olds addObject:sizes[@(w->id)] ?: @(w->from.size)];
    [slots addObject:@(w->to.size)];
  }
  __block BOOL answered = NO;
  void (^answer)(NSSet *) = ^(NSSet *redrawn) {
    if (answered || self->token != motion) return;
    answered = YES;
    then(redrawn, now() - start);
  };
  dispatch_async(aside(), ^{
    @autoreleasepool {
      // The token is only compared: a stale read costs one more turn.
      NSSet *redrawn = defi_capture_redrawn(notes, olds, slots, start + until, every, opens, ^BOOL { return self->token == motion; });
      if (opens) for (WindowNote *n in notes) if (![redrawn containsObject:@(n->id)]) defi_capture_window(n, NO);
      dispatch_async(defi_overlay_queue(), ^{ answer(redrawn); });
    }
  });
  later(most, ^{ answer([NSSet set]); });
}

- (void)retake:(NSArray<OverlayProxy *> *)windows { for (OverlayProxy *w in windows) if ([resizing containsObject:@(w->id)]) defi_capture_soon(w); }

/// The spring and the dissolve start on the same frame.
- (void)launch:(NSArray<void (^)(double)> *)moves {
  if (!presenting) return;
  defi_quiet();
  double start = now();
  for (void (^move)(double) in moves) move(start);
  defi_commit();
}

- (void)dissolve:(NSNumber *)window into:(CGSize)slot at:(double)at {
  WindowPicture *picture = defi_picture(window.unsignedLongLongValue);
  if (![resizing containsObject:window] || !cards[window] || !picture || picture->takenAt <= startedAt) return;
  CALayer *fresh = cards[window]->part[FRESH];
  fresh.contents = picture->contents; fresh.contentsScale = picture->scale;
  fresh.backgroundColor = defi_edge_fill(picture, NULL, slot);
  fresh.hidden = NO; fresh.opacity = 1;
  defi_fade(fresh, @"fresh-dissolve", 0, 1, 0.11, kCAMediaTimingFunctionEaseOut, at);
  [resizing removeObject:window];
}

/// New windows drawn at their slot's size, or whose apps took too long, open now.
- (void)reveal:(NSSet<NSNumber *> *)opened {
  if (!presenting) return;
  defi_quiet();
  double start = now();
  for (NSNumber *window in opened) {
    OverlayCard *card = cards[window];
    if (!card) continue;
    WindowPicture *picture = defi_picture(window.unsignedLongLongValue);
    if (picture) {
      defi_show_picture(picture, card->part[CONTENT], 0);
      card->part[ICON].opacity = 0;
      card->part[SHADOW].hidden = !picture.opaque;
      [veiled removeObject:window];
      // A slow app's window shows as it is, then dissolves into the slot-sized one.
      if (!defi_sizes_match(picture->size, card.bounds.size)) [refreshing addObject:window];
    }
    card.opacity = 1;
    defi_open(card, start);
  }
  defi_commit();
}

/// A still overlay costs the compositor nothing: reads and captures no longer wait for slow apps to land.
- (void)stopped {
  if (!presenting || drag != DRAG_NONE) return;
  still = YES;
  defi_motion_end("ribbon", display);
  [self stopMoving];
}

- (void)stopMoving {
  BOOL was = defi_overlay_moving();
  defi_overlay_set_moving(NO, display, MOVES_STRIP);
  if (was && !defi_overlay_moving()) defi_post(@"overlay-still");
}

#pragma mark Holding still

/// Freezes the screen as it is while an app opens a window: macOS's own placement never shows, and the window then opens
/// in its slot, as in Niri.
- (void)hold:(OverlayMotion *)m opening:(uint64_t)opening since:(double)since {
  if (since > 0) since = MAX(since, now() - CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGEventScrollWheel));
  // The still windows must look unchanged: no icon, no blurred stand-in. An old picture still holds: refusing one showed
  // macOS's placement instead, and it dissolves into the new one taken at once.
  BOOL sharp = YES;
  for (OverlayProxy *w in m->windows) {
    WindowPicture *p = defi_picture(w->id);
    sharp = sharp && shows(p, w->to.size) && !p->reduced && p->takenAt >= since;
  }
  if (presenting || drag != DRAG_NONE || !sharp) {
    // Already covering the screen, it must not lift before the layout opens the window.
    if (presenting && drag == DRAG_NONE) {
      holdStart = now();
      holdUntil = MAX(holdUntil, holdStart + 0.5);
    }
    os_log(defi_overlay_log(), "open-hold-refused presenting=%d sharp=%d", presenting, sharp);
    return;
  }
  // Too late to hide macOS's placement: a still screen without the window would blink it out until its layout.
  for (NSDictionary *w in opening ? defi_describe(@[@(opening)]) : @[]) {
    if ([w[(id)kCGWindowIsOnscreen] boolValue] && [w[(id)kCGWindowAlpha] doubleValue] > 0.01) {
      os_log(defi_overlay_log(), "open-hold-late");
      return;
    }
  }
  if (![self begin:m]) return;
  int aged = 0;
  for (OverlayProxy *w in m->windows) {
    WindowPicture *p = defi_picture(w->id);
    if (!p || now() - p->takenAt <= 3) continue;
    aged++;
    defi_capture_soon(w);
  }
  os_log(defi_overlay_log(), "open-hold recaptured=%d", aged);
}

/// Nothing behind the overlay shows: not while it fades out, nor lifted around slow windows.
- (BOOL)coversScreen { return presenting && root.opacity == (float)DRAWING && !root.mask; }

/// Still and opaque, waiting for a layout.
- (BOOL)isHolding { return presenting && holdUntil > now() && root.opacity == (float)DRAWING; }

/// The held window is not one the strip opens. A layout that already took over the hold is left alone.
- (void)releaseHold {
  if (!presenting || holdUntil <= 0) return;
  holdUntil = 0;
  if (landsAfterHold) [self land:token timedOut:NO];
}

/// The held window opens a column, but its app is slow to expose it. At most 1.2 s after the hold began, so a window
/// never opened cannot freeze the screen.
- (void)extendHold:(double)seconds {
  double until = holdStart + MIN(seconds, 1.2);
  if (presenting && holdUntil > 0 && holdUntil < until) holdUntil = until;
}

#pragma mark Landing

/// Lifts the overlay everywhere but over these frames: slow apps' windows.
- (void)cover:(NSArray<NSValue *> *)frames {
  CGMutablePathRef path = CGPathCreateMutable();
  for (NSValue *frame in frames) CGPathAddRect(path, NULL, [self local:frame.rectValue]);
  CAShapeLayer *mask = [CAShapeLayer new];
  mask.frame = root.bounds; mask.path = path;
  CGPathRelease(path);
  defi_quiet();
  root.mask = mask;
  backing.hidden = YES;
  defi_commit();
}

- (void)land:(uint64_t)motion timedOut:(BOOL)timedOut {
  if (token != motion || !presenting) return;
  double left = holdUntil - now();
  landsAfterHold = left > 0;
  if (left > 0) {
    // No layout opened the window: the hold lifts alone.
    defi_overlay_later(self, motion, left, ^{ if (self->landsAfterHold) [self land:motion timedOut:timedOut]; });
    return;
  }
  // The held window and its reflowed neighbours stay until the drop's layout, or its delay, takes over.
  if (drag != DRAG_NONE) return;
  // Longer only when a resized window never got its redrawn picture.
  BOOL stale = resizing.count > 0;
  for (WindowNote *n in resizedInView ? landedNotes : @[]) {
    WindowPicture *p = n->distance == 0 ? defi_picture(n->id) : nil;
    stale = stale || (p && !defi_sizes_match(p->size, n->frame.size));
  }
  defi_note_windows(landedNotes ?: @[], YES);
  defi_note_stills(stills ?: @[]);
  if (!root) return [self cancel:"no-surface"];
  uint64_t fading = ++token;
  double duration = veiled.count ? 0.18 : stale ? 0.11 : 0.06;
  CAMediaTimingFunctionName timing = veiled.count ? kCAMediaTimingFunctionEaseInEaseOut : kCAMediaTimingFunctionEaseOut;
  defi_quiet();
  // Landing accepts a few points of difference, an app's own rounding: the pictures glide onto the real windows, so
  // nothing shifts in the dissolve.
  for (NSNumber *window in cards) {
    if (!landedNative[window]) continue;
    OverlayCard *card = cards[window];
    CGRect to = [self local:landedNative[window].rectValue], from = card.frame;
    if (CGRectEqualToRect(from, to) || fabs(to.origin.x - from.origin.x) >= 40 || fabs(to.origin.y - from.origin.y) >= 40
        || fabs(to.size.width - from.size.width) >= 40 || fabs(to.size.height - from.size.height) >= 40) continue;
    defi_glide(card, from, to, duration, timing);
    WindowPicture *picture = defi_picture(window.unsignedLongLongValue);
    CGSize drawn;
    if (picture) card->part[CONTENT].backgroundColor = defi_edge_fill(picture, defi_drawn_size(card->part[CONTENT], &drawn) ? &drawn : NULL,
      CGSizeMake(MAX(from.size.width, to.size.width), MAX(from.size.height, to.size.height)));
    CGRect start, end;
    for (Part p = 0; p < PARTS; p++) if (defi_part_frame(card, p, from.size, &start) && defi_part_frame(card, p, to.size, &end)) defi_glide(card->part[p], start, end, duration, timing);
  }
  defi_commit();
  // The real rings and dims come back under the cards, which stay until they show: fading first left the focused ring
  // out, and an arriving window without its dim flashed.
  borderRestore++;
  if (hiddenBorders) {
    NSMutableSet *left = [hiddenBorders mutableCopy];
    [left intersectSet:departing];
    hiddenBorders = nil;
    // Those that left view stay hidden until the plan drops them.
    if (left.count) defi_borders_hide(display, left, YES, NO);
    if (remaining.count || !left.count) defi_borders_hide(display, remaining, NO, remaining.count > 0);
  }
  [self stopMoving];
  OverlayCard *lit = cards[@(selected)];
  uint32_t ring = lit && !lit->part[BORDER].hidden ? (uint32_t)selected : 0;
  NSMutableSet *dimmed = [NSMutableSet new];
  if (defi_look.ring.dim > 0) {
    [dimmed unionSet:remaining];
    [dimmed removeObject:@(litWindow)];
    [dimmed minusSet:defi_look_floating];
    [dimmed minusSet:defi_look_others];
  }
  if (ring || dimmed.count) [self handOff:fading ring:ring dimmed:dimmed until:now() + 0.3 duration:duration timing:timing];
  else [self lift:fading duration:duration timing:timing];
}

- (void)handOff:(uint64_t)fading ring:(uint32_t)ring dimmed:(NSSet *)dimmed until:(double)deadline duration:(double)duration timing:(CAMediaTimingFunctionName)timing {
  defi_borders_when_shown(ring, dimmed, ^(BOOL ready) {
    dispatch_async(defi_overlay_queue(), ^{
      if (self->token != fading) return;
      if (!ready && now() < deadline) {
        defi_overlay_later(self, fading, 0.008, ^{ [self handOff:fading ring:ring dimmed:dimmed until:deadline duration:duration timing:timing]; });
        return;
      }
      OverlayScreen screen;
      // Borders just committed can take two refreshes to reach the screen.
      double delay = ready && screenOf(self->display, &screen) ? MIN(2 / screen.rate, 0.04) : 0.04;
      defi_overlay_later(self, fading, delay, ^{ [self lift:fading duration:duration timing:timing]; });
    });
  });
}

/// The cards dissolve into the real windows below.
- (void)lift:(uint64_t)fading duration:(double)duration timing:(CAMediaTimingFunctionName)timing {
  // A window opening meanwhile: lifting now would show macOS's placement.
  if (holdUntil > now()) {
    defi_overlay_later(self, fading, 0.008, ^{ [self lift:fading duration:duration timing:timing]; });
    return;
  }
  if (!root) return;
  defi_quiet();
  // Each dims as the desktop now does, so a card styled for an older selection cannot leave the focused window dark.
  for (NSNumber *window in cards) {
    CALayer *dim = cards[window]->part[DIM];
    float shown = (dim.presentationLayer ?: dim).opacity;
    BOOL bright = window.unsignedLongLongValue == litWindow || [defi_look_floating containsObject:window] || [defi_look_others containsObject:window];
    float target = bright ? 0 : defi_look.ring.dim;
    [dim removeAllAnimations];
    dim.opacity = target;
    if (fabsf(shown - target) > 0.001f) defi_fade(dim, @"dim", shown, target, duration, timing, 0);
  }
  root.opacity = 0;
  root.allowsGroupOpacity = YES;
  backing.hidden = YES;
  defi_fade(root, @"fade", 1, 0, duration, timing, 0);
  defi_commit();
  defi_motion_begin("ribbon", display);
  defi_overlay_later(self, fading, duration + 0.01, ^{ [self cancel:"landed"]; });
}

/// Late pictures come into the cards of a running motion.
- (void)picturesArrived {
  if (!presenting) return;
  NSMutableSet<NSNumber *> *opened = [NSMutableSet new];
  for (NSNumber *window in unopened) if (defi_picture(window.unsignedLongLongValue)) [opened addObject:window];
  if (opened.count) {
    [unopened minusSet:opened];
    [self reveal:opened];
  }
  defi_quiet();
  for (NSNumber *window in cards) {
    OverlayCard *card = cards[window];
    CALayer *content = card->part[CONTENT];
    WindowPicture *picture = card->part[CARD] ? nil : defi_picture(window.unsignedLongLongValue);
    if (!picture) continue;
    CGSize slot = card.bounds.size;
    BOOL fits = defi_sizes_match(picture->size, slot), fresh = picture->takenAt > startedAt;
    // A restored stand-in sharpens in place, without a dissolve.
    if ([standIns containsObject:window] && !picture->reduced) {
      defi_show_picture(picture, content, 0);
      [standIns removeObject:window];
    }
    // A resized window dissolves into its new layout inside the moving frame, once its app drew it at another size.
    if (fresh && [resizing containsObject:window]) {
      CGSize old = CGSizeZero;
      defi_drawn_size(content, &old);
      BOOL image = CFGetTypeID((__bridge CFTypeRef)picture->contents) == CGImageGetTypeID();
      BOOL ready = image ? defi_resize_painted((__bridge CGImageRef)picture->contents, old, slot, picture->scale, 0, NO) : fits || defi_was_resized(old, picture->size, NO);
      if (ready) {
        defi_show_picture(picture, content, 0.13);
        if (fits) [resizing removeObject:window];
      }
    }
    // A fresh one takes over an icon or an old one.
    BOOL veils = [veiled containsObject:window];
    if (fresh && (veils || [refreshing containsObject:window])) {
      defi_show_picture(picture, content, 0.22);
      if (card->part[ICON].opacity > 0 && veils) defi_fade(card->part[ICON], @"opacity", 1, 0, 0.22, kCAMediaTimingFunctionEaseInEaseOut, 0);
      card->part[ICON].opacity = 0;
      // Taken before the app redrew at its slot's size, it shows, and the next one is awaited.
      if (fits) [refreshing removeObject:window];
      [veiled removeObject:window];
    }
    if (!content.contents) defi_show_picture(picture, content, 0.18);
  }
  defi_commit();
}

#pragma mark Ending

/// Whether a newer layout moves windows the running motion still carries.
- (BOOL)isRetargetedBy:(FrozenFrames *)assigned layout:(uint64_t)newer {
  if (!presenting || newer <= layout) return NO;
  // Only x: native clamping makes the vertical extent differ by design.
  for (NSNumber *window in assigned) if (requested[window] && fabs(requested[window].rectValue.origin.x - assigned[window].rectValue.origin.x) >= 3) return YES;
  return NO;
}

/// A click interrupts the motion: the pictures fade over the windows already in place.
- (void)fade {
  if (!presenting || !root) return [self cancel:"click"];
  uint64_t fading = ++token;
  defi_quiet();
  double shown = (root.presentationLayer ?: root).opacity;
  root.opacity = 0;
  root.allowsGroupOpacity = YES;
  backing.hidden = YES;
  // Under the same key: a motion starting during this fade removes it.
  defi_fade(root, @"fade", shown, 0, 0.06, NULL, 0);
  defi_commit();
  defi_overlay_later(self, fading, 0.06, ^{ [self cancel:"click"]; });
}

- (void)cancel:(const char *)reason {
  token++;
  holdUntil = 0;
  landsAfterHold = NO;
  targets = requested = nil;
  [self releaseTrack];
  drag = DRAG_NONE;
  releasesPan = resizedInView = NO;
  ownSlot = previewSlot = previewHint = CGRectNull;
  [openings removeAllObjects];
  for (NSMutableSet *set in @[resizing, veiled, refreshing, unopened, standIns]) [set removeAllObjects];
  [self removeRejection];
  if (!presenting || !root) return;
  [self removePlaceholder];
  if (strcmp(reason, "landed")) os_log(defi_overlay_log(), "cancel %{public}s", reason);
  presenting = NO;
  still = YES;
  defi_motion_end("ribbon", display);
  [self stopMoving];
  defi_quiet();
  root.hidden = backing.hidden = YES;
  root.mask = nil;
  // The next motion styles new cards: kept ones held pictures the store had let go.
  for (NSArray<CALayer *> *layers in @[cards.allValues, closing, pinCovers]) [layers makeObjectsPerformSelector:@selector(removeFromSuperlayer)];
  [cards removeAllObjects]; [slides removeAllObjects]; [closing removeAllObjects]; [pinCovers removeAllObjects];
  defi_commit();
  // Held, the modifier may send the next step.
  if (atomic_load(&modifierHeld)) [self warm]; else [self cool];
  // Quick navigation keeps the borders hidden instead of toggling them at each step. After a click, the ring shows at once.
  uint64_t restore = ++borderRestore;
  later(strcmp(reason, "click") ? 0.25 : 0, ^{
    if (restore != self->borderRestore || self->presenting || !self->hiddenBorders) return;
    self->hiddenBorders = nil;
    defi_borders_hide(self->display, [NSSet set], NO, NO);
  });
}

@end

@implementation OverlayLanding {
  FrozenFrames *native, *stable;
  NSMutableArray<NSNumber *> *polled;
  double deadline, stableSince;
  BOOL quick, covers, finished;
}

- (void)later:(double)delay do:(dispatch_block_t)work { defi_overlay_later(presenter, motion, delay, work); }

- (void)read:(NSArray<NSNumber *> *)ids then:(void (^)(FrozenFrames *))then {
  defi_overlay_frames(ids, ^(FrozenFrames *frames) { if (self->presenter->token == self->motion) then(frames); });
}

- (BOOL)isGone:(NSNumber *)window { return !native[window] || defi_seen_area(native[window].rectValue, presenter->area) <= 2; }

/// By position only: an app that refuses the asked size is in place, not late.
- (BOOL)isThere:(NSNumber *)window {
  if (!targets[window]) return [self isGone:window];
  return !native[window] || inPlace(native[window].rectValue, targets[window].rectValue);
}

/// Native windows moved from the start, under the overlay: they usually wait here already. Apps that apply moves late get
/// a short grace.
- (void)start {
  polled = [targets.allKeys mutableCopy];
  for (NSNumber *window in leaving) if (!targets[window]) [polled addObject:window];
  deadline = now() + 0.9;
  quick = YES;
  [self poll];
}

- (void)poll {
  if (!polled.count) {
    finished = YES;
    return [self waitForClosed:now() + 0.3];
  }
  [self read:polled then:^(FrozenFrames *frames) {
    self->native = frames;
    BOOL cleared = YES, landed = NO;
    for (NSNumber *window in self->leaving) cleared = cleared && [self isGone:window];
    if (cleared && defi_landed(frames, self->targets)) landed = YES;
    // An app clamping to its own limits is in place already: still for 40 ms, it lands without the whole wait.
    else if (cleared && defi_positioned(frames, self->targets, self->starts)) {
      if (![self->stable isEqual:frames]) {
        self->stable = frames;
        self->stableSince = now();
      } else landed = now() - self->stableSince >= 0.04;
    } else self->stable = nil;
    if (landed) {
      self->finished = YES;
      [self learn:self->requested];
      [self waitForClosed:now() + 0.3];
    } else if (now() >= self->deadline) [self coverLate];
    else {
      // One quick look again, then a frame apart: a slow app must not cost the main thread a read every 8 ms.
      double pause = self->quick ? 0.008 : 0.016;
      self->quick = NO;
      [self later:pause do:^{ [self poll]; }];
    }
  }];
}

/// Tells Blood where each app put its window for the size asked.
- (void)learn:(FrozenFrames *)asked {
  NSMutableString *text = [@"overlay-landed" mutableCopy];
  for (NSNumber *window in asked) {
    if (native[window]) [text appendFormat:ROW @"%@" FIELD @"%@" FIELD @"%@", window, defi_frame(asked[window].rectValue), defi_frame(native[window].rectValue)];
  }
  if (text.length > 14) defi_post(text);
}

/// A slow app has not moved its window yet: lifting would show it slide into place later, so the overlay keeps covering
/// it alone, where it is and where it goes, until it gets there.
- (void)coverLate {
  NSMutableArray<NSNumber *> *late = [NSMutableArray new];
  NSMutableArray<NSValue *> *frames = [NSMutableArray new];
  for (NSNumber *window in polled) {
    if ([self isThere:window]) continue;
    [late addObject:window];
    if (native[window]) [frames addObject:native[window]];
    if (targets[window]) [frames addObject:targets[window]];
  }
  if (late.count) {
    [presenter cover:frames];
    return [self waitFor:late until:now() + 2];
  }
  [self timedOut];
}

- (void)waitFor:(NSArray<NSNumber *> *)late until:(double)until {
  BOOL arrived = YES;
  for (NSNumber *window in late) arrived = arrived && [self isThere:window];
  if (arrived || now() >= until) {
    os_log(defi_overlay_log(), "landing-cover windows=%lu arrived=%d", late.count, arrived);
    finished = arrived;
    if (!arrived) return [self timedOut];
    return [self waitForClosed:now() + 0.3];
  }
  [self later:0.016 do:^{
    [self read:late then:^(FrozenFrames *frames) {
      NSMutableDictionary *next = [self->native mutableCopy];
      for (NSNumber *window in late) next[window] = frames[window];
      self->native = next;
      [self waitFor:late until:until];
    }];
  }];
}

- (void)timedOut {
  // Placed but not at the asked size: the app's own limit, expected from now on.
  NSMutableDictionary<NSNumber *, NSValue *> *placed = [NSMutableDictionary new];
  for (NSNumber *window in requested) if (native[window] && inPlace(native[window].rectValue, targets[window].rectValue)) placed[window] = requested[window];
  [self learn:placed];
  NSMutableArray *late = [NSMutableArray new];
  for (NSNumber *window in polled) {
    if (targets[window] ? !onTarget(native[window], targets[window].rectValue) : ![self isGone:window]) {
      [late addObject:[NSString stringWithFormat:@"%@:%@->%@", window, defi_frame(native[window].rectValue), targets[window] ? defi_frame(targets[window].rectValue) : @"offscreen"]];
    }
  }
  os_log(defi_overlay_log(), "landing-timeout late=%{public}@", [late componentsJoinedByString:@" "]);
  [self waitForClosed:now() + 0.3];
}

/// A closed window macOS still animates out would show as the overlay lifts.
- (void)waitForClosed:(double)until {
  if (!closed.count) return [self land];
  dispatch_async(dispatch_get_main_queue(), ^{
    BOOL shown = NO;
    for (NSDictionary *w in now() < until ? defi_describe(self->closed) : @[]) shown = shown || [w[(id)kCGWindowIsOnscreen] boolValue];
    if (!shown) defi_set_known_windows(defi_shown_windows());
    dispatch_async(defi_overlay_queue(), ^{
      if (self->presenter->token != self->motion) return;
      if (shown) [self later:0.016 do:^{ [self waitForClosed:until]; }]; else [self land];
    });
  });
}

- (void)land {
  // Waited for once: a window that never leaves must not hold every later landing.
  [presenter->unsettled minusSet:leaving];
  presenter->landedNative = native;
  [presenter land:motion timedOut:!finished];
}

@end

#pragma mark From the other modules

void defi_overlay_dim_focus(uint64_t window) {
  dispatch_async(defi_overlay_queue(), ^{
    if (litWindow == window) return;
    dimmedFrom = litWindow;
    litWindow = window;
    litAt = now();
  });
}

void defi_pictures_arrived(void) {
  dispatch_async(defi_overlay_queue(), ^{ for (OverlayPresenter *p in OverlayPresenter.all) [p picturesArrived]; });
  dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:DefiPicturesArrived object:nil]; });
}
