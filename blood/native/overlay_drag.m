// What the pointer and the fingers hold: a window carried or stretched, the strip under a swipe. The main thread places
// it at each refresh; the presenter decides the rest.
#import "overlay_presenter.h"

static double now(void) { return CACurrentMediaTime(); }

#pragma mark A swipe's travel

/// Reports of a trackpad, about 60 a second and irregular: drawn as they came, they showed twice, then skipped, on a
/// 120 Hz display. Read half a report behind the fingers, and at most as far ahead.
typedef struct { double at[6], travel[6], interval, delay; int count; BOOL delayed; } Samples;
/// Fingers silent for this long rest where they are.
static const double REST = 0.04;

void defi_samples_add(Samples *s, double travel, double at, double clock) {
  if (!s->count) s->interval = 1.0 / 60;
  if (s->count) {
    int last = s->count - 1;
    if (at <= s->at[last]) {
      s->travel[last] = travel;
      return;
    }
    if (at - s->at[last] < REST) s->interval += (at - s->at[last] - s->interval) * 0.15;
  }
  double late = MIN(MAX(clock - at, 0), REST);
  s->delay = s->delayed ? s->delay + (late - s->delay) * 0.15 : late;
  s->delayed = YES;
  if (s->count == 6) {
    memmove(s->at, s->at + 1, 5 * sizeof(double));
    memmove(s->travel, s->travel + 1, 5 * sizeof(double));
    s->count--;
  }
  s->at[s->count] = at;
  s->travel[s->count++] = travel;
}

double defi_samples_travel(const Samples *s, double clock) {
  if (!s->count) return 0;
  int last = s->count - 1, next = 0;
  double at = clock - s->delay - s->interval / 2;
  if (!last || clock - s->at[last] >= REST + s->delay) return s->travel[last];
  while (next < last && s->at[next] < at) next++;
  if (!next) return s->travel[0];
  double from = s->at[next - 1], to = s->at[next];
  // Reports far apart say nothing of the speed now.
  if (to - from >= REST) return at < to ? s->travel[next - 1] : s->travel[next];
  double end = REST - s->interval / 2, idle = MAX(at - to, 0);
  // Eases back onto fingers that stopped before they count as resting, instead of jumping there.
  double ahead = MIN(idle, MIN(s->interval, to - from) / 2) * MIN(MAX((end - idle) * 2 / end, 0), 1);
  return s->travel[next - 1] + (s->travel[next] - s->travel[next - 1]) * (MIN(at, to) + ahead - from) / (to - from);
}

static double resisted(double past, double dimension, double stiffness) { return (1 - 1 / (past * stiffness / dimension + 1)) * dimension; }

double defi_rubber_band(double value, double low, double high, double dimension, double stiffness) {
  if (value < low) return low - resisted(low - value, dimension, stiffness);
  return value > high ? high + resisted(value - high, dimension, stiffness) : value;
}

#pragma mark A stretch

static double scrollsBack(Reach r, double room) {
  if (room > 0) return MIN(MAX(room - r.after, 0), MAX(r.before, 0));
  return !r.left && r.before > 0.5 && fabs(r.after) < 0.5 ? room : 0;
}

/// Where another window of the strip goes when `base` stretches to `held`.
CGRect defi_stretched(CGRect window, CGRect held, CGRect base, Reach r) {
  double left = held.origin.x - base.origin.x, right = CGRectGetMaxX(held) - CGRectGetMaxX(base);
  if (r.pinned) return CGRectOffset(window, r.left ? right + scrollsBack(r, -right) : scrollsBack(r, left), 0);
  if (fabs(window.origin.x - base.origin.x) < 1 && fabs(window.size.width - base.size.width) < 1) {
    return CGRectMake(held.origin.x, window.origin.y, held.size.width, window.size.height);
  }
  return CGRectOffset(window, window.origin.x >= CGRectGetMaxX(base) - 1 ? right : CGRectGetMaxX(window) <= base.origin.x + 1 ? left : 0, 0);
}

#pragma mark The hold

/// A card the hold places, and where it was as it began.
@interface OverlayFollower : NSObject {
 @public
  CALayer *layer;
  CGRect base;
  /// Where it rests, in layer space.
  CGPoint rest;
  /// Set for the windows of the stretched column.
  OverlayCard *card;
  CGSize picture;
  id edge;
}
@end
@implementation OverlayFollower
@end

static OverlayFollower *follower(CALayer *layer, CGRect base) {
  OverlayFollower *f = [OverlayFollower new];
  f->layer = layer; f->base = base;
  return f;
}

/// Everything fixed when it began. The pointer's anchor is set at its first frame.
@interface OverlayHold : NSObject {
 @public
  Drag kind;
  uint64_t window;
  CGRect area;
  OverlayCard *card;
  NSArray<OverlayFollower *> *stretched, *strip;
  double low, high;
  Reach reach;
  BOOL haptics;
  CGRect base;
  Swipe swipe;
  double start;
  // Touched by one frame at a time.
  BOOL anchored, clamped, movesLeft;
  CGPoint grab;
  double pointer;
  CGRect native;
}
@end
@implementation OverlayHold
@end

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static OverlayHold *hold;
/// Copies of the carried window on the other displays that preview its drop, with each one's area.
static NSArray<OverlayFollower *> *guests;
static uint64_t swipeOf;
static Samples samples;
/// What the layers show: the pointer, or a swipe's travel as x. The same again changes nothing on screen.
static CGPoint drawnInput;
static BOOL drawn;
/// The pointer the last refresh read, and when it shows.
static CGPoint pointerAt;
static double pointerTime;

/// Reads the cursor once a refresh: while WindowServer drags a window by its title bar, mouse events come irregularly
/// and the card jumped between them.
@interface OverlayTicker : NSObject
@end

static void place(CGPoint point, double at);

@implementation OverlayTicker {
  CADisplayLink *link;
  uint32_t display;
  CGRect screen;
  double top;
}

+ (OverlayTicker *)shared {
  static OverlayTicker *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ shared = [OverlayTicker new]; });
  return shared;
}

static uint32_t numberOf(NSScreen *s) { return [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue]; }

/// At the refresh of the display that holds the window; 0 stops.
- (void)runOn:(uint32_t)wanted {
  if (wanted == display) return;
  display = wanted;
  NSScreen *found = wanted ? NSScreen.screens.firstObject : nil;
  for (NSScreen *s in wanted ? NSScreen.screens : @[]) if (numberOf(s) == wanted) found = s;
  [self tickWith:found];
}

- (void)tickWith:(NSScreen *)s {
  [link invalidate];
  link = [s displayLinkWithTarget:self selector:@selector(tick:)];
  if (!s) return;
  OverlayScreen all[32];
  double rate = s.maximumFramesPerSecond;
  int count = defi_overlay_screens(all);
  for (int i = 0; i < count; i++) if (all[i].display == numberOf(s)) rate = all[i].rate;
  link.preferredFrameRateRange = defi_frame_rates(rate);
  [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  screen = s.frame;
  top = NSMaxY(NSScreen.screens.firstObject.frame);
}

- (void)tick:(CADisplayLink *)l {
  os_unfair_lock_lock(&lock);
  BOOL swipes = hold && hold->kind == DRAG_PAN;
  os_unfair_lock_unlock(&lock);
  if (swipes) return place(CGPointZero, l.timestamp);
  CGPoint at = defi_pointer();
  NSPoint location = NSMakePoint(at.x, top - at.y);
  place(at, l.targetTimestamp);
  // A window carried onto another display follows the pointer at that display's refresh.
  if (NSPointInRect(location, screen)) return;
  for (NSScreen *s in NSScreen.screens) if (NSPointInRect(location, s.frame)) return [self tickWith:s];
}

@end

static void take(OverlayHold *next, uint32_t display) {
  os_unfair_lock_lock(&lock);
  hold = next;
  drawn = NO;
  if (!next) {
    guests = nil;
    pointerTime = 0;
  }
  os_unfair_lock_unlock(&lock);
  dispatch_async(dispatch_get_main_queue(), ^{ [OverlayTicker.shared runOn:next ? display : 0]; });
}

void defi_track_redraw(void) {
  os_unfair_lock_lock(&lock);
  drawn = NO;
  os_unfair_lock_unlock(&lock);
}

void defi_overlay_travel(uint64_t pan, double travel, double at) {
  double clock = now();
  os_unfair_lock_lock(&lock);
  if (swipeOf != pan) samples = (Samples){0};
  swipeOf = pan;
  defi_samples_add(&samples, travel, at, clock);
  os_unfair_lock_unlock(&lock);
}

static CGPoint localPoint(CGPoint p, CGRect area) { return CGPointMake(p.x - area.origin.x, CGRectGetMaxY(area) - p.y); }

/// Flashes a ring on a stretched window as it meets a width limit.
static void pulse(OverlayCard *card) {
  if (!card->limit) {
    CALayer *ring = card->limit = [CALayer new];
    ring.cornerCurve = kCACornerCurveContinuous; ring.borderWidth = 3; ring.opacity = 0;
    [card addSublayer:ring];
  }
  card->limit.frame = card.bounds;
  card->limit.cornerRadius = card->radius;
  CGColorRef accent = defi_accent();
  card->limit.borderColor = accent;
  CGColorRelease(accent);
  CAKeyframeAnimation *flash = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
  flash.values = @[@0, @1, @0]; flash.keyTimes = @[@0, @0.25, @1]; flash.duration = 0.3;
  defi_start(flash, card->limit, @"limit", 0);
}

/// A frame pulled wider than the picture shows the edge colour beyond it, never the wallpaper.
static void stretch(OverlayFollower *f, CGRect rect, CGRect area) {
  CGRect frame = defi_overlay_local(rect, area);
  [f->card removeAllAnimations];
  f->card.frame = frame;
  for (Part p = 0; p < PARTS; p++) [f->card->part[p] removeAllAnimations];
  defi_place_parts(f->card, frame.size);
  BOOL fills = frame.size.width > f->picture.width + 0.5 || frame.size.height > f->picture.height + 0.5;
  f->card->part[CONTENT].backgroundColor = fills ? (__bridge CGColorRef)f->edge : NULL;
}

static CGRect nativeFrame(uint64_t window, BOOL *found) {
  NSValue *frame = defi_native_frames(@[@(window)])[@(window)];
  *found = frame != nil;
  return frame.rectValue;
}

static BOOL placeCarried(OverlayHold *h, NSArray<OverlayFollower *> *copies, CGPoint point) {
  CGPoint local = localPoint(point, h->area);
  if (!h->anchored) {
    // Read with the pointer, at the same instant: the window kept moving since the drag was seen, and an older place
    // left the card trailing the cursor.
    BOOL found;
    CGRect native = nativeFrame(h->window, &found), frame = defi_overlay_local(native, h->area);
    h->grab = found ? CGPointMake(CGRectGetMidX(frame) - local.x, CGRectGetMidY(frame) - local.y) : CGPointMake(h->card.position.x - local.x, h->card.position.y - local.y);
    h->anchored = YES;
  }
  defi_drop_position(h->card, NO);
  CGPoint position = CGPointMake(local.x + h->grab.x, local.y + h->grab.y);
  // Like the native window, it stops at the menu bar, which would hide its top.
  OverlayScreen screen;
  if (defi_overlay_screen(h->area, &screen)) position.y = MIN(position.y, CGRectGetMaxY(h->area) - screen.visible.origin.y - h->card.bounds.size.height / 2);
  h->card.position = position;
  for (OverlayFollower *guest in copies) {
    CGPoint there = localPoint(point, guest->base);
    defi_drop_position(guest->layer, NO);
    guest->layer.position = CGPointMake(there.x + h->grab.x, there.y + h->grab.y);
  }
  return YES;
}

static BOOL placeStretched(OverlayHold *h, CGPoint point) {
  if (!h->anchored) {
    // The pointer is on the held edge; a fast drag may have resized the native frame already.
    h->native = nativeFrame(h->window, &h->anchored);
    h->pointer = point.x;
    h->movesLeft = point.x < CGRectGetMidX(h->native);
    if (!h->anchored) return NO;
  }
  double delta = point.x - h->pointer, pulled = h->native.size.width + (h->movesLeft ? -delta : delta);
  double width = MIN(MAX(pulled, h->low), h->high);
  if (width != pulled && !h->clamped) {
    pulse(h->card);
    if (h->haptics) dispatch_async(dispatch_get_main_queue(), ^{
      [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternAlignment performanceTime:NSHapticFeedbackPerformanceTimeNow];
    });
  }
  h->clamped = width != pulled;
  CGRect held = CGRectMake(h->movesLeft ? CGRectGetMaxX(h->native) - width : h->native.origin.x, h->native.origin.y, width, h->native.size.height);
  for (OverlayFollower *f in h->stretched) stretch(f, f->card == h->card ? held : defi_stretched(f->base, held, h->base, (Reach){0}), h->area);
  for (OverlayFollower *f in h->strip) {
    CGRect moved = defi_overlay_local(defi_stretched(f->base, held, h->base, h->reach), h->area);
    defi_drop_position(f->layer, NO);
    f->layer.position = CGPointMake(CGRectGetMidX(moved), CGRectGetMidY(moved));
  }
  return YES;
}

static BOOL placeSwiped(OverlayHold *h, double travel) {
  double shift = defi_rubber_band(h->start + travel * h->swipe.scale, h->swipe.low, h->swipe.high, h->swipe.dimension, h->swipe.stiffness);
  for (OverlayFollower *f in h->strip) {
    defi_drop_position(f->layer, YES);
    f->layer.position = h->swipe.vertical ? CGPointMake(f->rest.x, f->rest.y - shift) : CGPointMake(f->rest.x + shift, f->rest.y);
  }
  return YES;
}

/// `point` is global, shown at the refresh at `at`; a swipe ignores it. `at` 0 leaves the transaction to the caller.
static void place(CGPoint point, double at) {
  os_unfair_lock_lock(&lock);
  OverlayHold *h = hold;
  NSArray<OverlayFollower *> *copies = guests;
  if (h && h->kind == DRAG_PAN) point = CGPointMake(swipeOf == h->swipe.id ? defi_samples_travel(&samples, at ?: now()) : 0, 0);
  else if (h && at) {
    pointerAt = point;
    pointerTime = at;
  }
  BOOL same = !h || (drawn && CGPointEqualToPoint(point, drawnInput));
  os_unfair_lock_unlock(&lock);
  if (same) return;
  defi_quiet();
  BOOL placed = h->kind == DRAG_CARRY ? placeCarried(h, copies, point) : h->kind == DRAG_STRETCH ? placeStretched(h, point) : placeSwiped(h, point.x);
  if (at) defi_commit(); else [CATransaction commit];
  os_unfair_lock_lock(&lock);
  if (hold == h) {
    drawnInput = point;
    // Nothing drawn yet: the next frame reads the native frame again.
    drawn = placed;
  }
  os_unfair_lock_unlock(&lock);
}

/// The pointer the held window follows, so a drag reads the same: x, y, and when it shows. Returns 0 while none is held.
uint64_t defi_overlay_pointer(double *out, size_t count) {
  if (count < 3) return 0;
  os_unfair_lock_lock(&lock);
  out[0] = pointerAt.x; out[1] = pointerAt.y; out[2] = pointerTime;
  os_unfair_lock_unlock(&lock);
  return out[2] > 0;
}

uint64_t defi_overlay_stretching(void) {
  os_unfair_lock_lock(&lock);
  BOOL stretches = hold && hold->kind == DRAG_STRETCH;
  os_unfair_lock_unlock(&lock);
  return stretches;
}

#pragma mark One display

@implementation OverlayPresenter (Drag)

- (BOOL)isCarrying { return drag == DRAG_CARRY || drag == DRAG_STRETCH; }

/// The pointer belongs to the display that holds the window: one that previews the drop only lets go of its copy.
- (void)releaseTrack {
  if (drag == DRAG_HOST) {
    CALayer *copy = cards[@(dragged)];
    os_unfair_lock_lock(&lock);
    guests = [guests filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(OverlayFollower *f, id unused) { return f->layer != copy; }]];
    os_unfair_lock_unlock(&lock);
  } else if (self.isCarrying || drag == DRAG_PAN) take(nil, 0);
}

- (void)carry:(OverlayMotion *)m stretches:(BOOL)stretches low:(double)low high:(double)high reach:(Reach)reach haptics:(BOOL)haptics slot:(CGRect)slot grab:(const CGPoint *)grab {
  if (drag != DRAG_NONE || ![self begin:m]) return;
  // Still in the motion's transaction, so the lift lands in its one commit.
  OverlayCard *card = cards[@(m->carried)];
  if (!card) return defi_commit();
  OverlayHold *h = [OverlayHold new];
  h->kind = drag = stretches ? DRAG_STRETCH : DRAG_CARRY;
  h->window = dragged = m->carried;
  h->area = area;
  h->card = card;
  card.zPosition = 200000;
  os_log(defi_overlay_log(), "%{public}s id=%llu", stretches ? "stretch" : "carry", dragged);
  if (!stretches) {
    // Lifted by its shadow only: scaling the picture made the edges jump on grab.
    card->part[SHADOW].opacity = 1;
    defi_fade(card->part[SHADOW], @"opacity", RESTING_SHADOW, 1, 0.18, NULL, 0);
    ownSlot = slot;
    previewSlot = previewHint = CGRectNull;
    [self showSlotFollowing:0];
    defi_commit();
    if (grab) {
      h->anchored = YES;
      // The overlay's y grows upward.
      h->grab = CGPointMake(grab->x, -grab->y);
    }
    return take(h, display);
  }
  NSMutableArray<OverlayFollower *> *stretched = [NSMutableArray new], *strip = [NSMutableArray new];
  OverlayProxy *held = nil;
  for (OverlayProxy *w in m->windows) if (w->id == dragged) held = w;
  // Its place on the strip: a fast drag has resized the native window before the overlay starts.
  h->base = CGRectIsNull(slot) ? held->to : slot;
  h->low = low; h->high = high; h->reach = reach; h->haptics = haptics;
  for (OverlayProxy *w in m->windows) {
    OverlayCard *other = cards[@(w->id)];
    if (!other) continue;
    BOOL stacked = !w->floats && w->pinned == held->pinned && fabs(w->to.origin.x - h->base.origin.x) < 1 && fabs(w->to.size.width - h->base.size.width) < 1;
    OverlayFollower *f = follower(other, w->to);
    if (w != held && !stacked) {
      if (!w->pinned) [strip addObject:f];
      continue;
    }
    // The picture keeps its start width: narrowed, it spilled into the gap.
    other->part[CONTENT].masksToBounds = YES;
    WindowPicture *picture = defi_picture(w->id);
    f->card = other;
    f->picture = picture ? picture->size : CGSizeZero;
    // Without a picture, the grey card stays.
    f->edge = (__bridge id)picture.edge ?: CFBridgingRelease(CGColorCreateGenericGray(0.16, 1));
    [stretched addObject:f];
  }
  h->stretched = stretched; h->strip = strip;
  defi_commit();
  take(h, display);
}

/// Another display's carried window came over this one: this strip previews the drop, and a copy of the card follows the
/// pointer here too, above the native window hidden below.
- (BOOL)host:(OverlayMotion *)m {
  if (drag != DRAG_NONE || ![self begin:m]) return NO;
  OverlayCard *card = cards[@(m->carried)];
  if (!card) {
    defi_commit();
    return NO;
  }
  drag = DRAG_HOST;
  dragged = m->carried;
  ownSlot = previewSlot = previewHint = CGRectNull;
  card.zPosition = 200000;
  card->part[SHADOW].opacity = 1;
  defi_commit();
  os_log(defi_overlay_log(), "host id=%llu", dragged);
  os_unfair_lock_lock(&lock);
  guests = [guests ?: @[] arrayByAddingObject:follower(card, area)];
  drawn = NO;
  os_unfair_lock_unlock(&lock);
  return YES;
}

/// Clipped whenever either end is smaller than the picture, so leaving a stack does not pop the full-height picture out
/// before the frame grows.
- (void)fit:(OverlayCard *)card window:(NSNumber *)window from:(CGSize)from to:(CGSize)to {
  WindowPicture *picture = defi_picture(window.unsignedLongLongValue);
  if (!picture) return;
  CALayer *content = card->part[CONTENT];
  CGSize shown;
  content.masksToBounds = defi_picture_overflows(picture, from, to);
  content.backgroundColor = defi_edge_fill(picture, defi_drawn_size(content, &shown) ? &shown : NULL, CGSizeMake(MAX(from.width, to.width), MAX(from.height, to.height)));
}

- (void)preview:(FrozenFrames *)frames held:(uint64_t)held rejected:(CGRect)rejected hint:(CGRect)hint scrolled:(NSSet<NSNumber *> *)scrolled by:(double)shift {
  if ((drag != DRAG_CARRY && drag != DRAG_HOST) || dragged != held || !root) return;
  double at = now();
  defi_quiet();
  for (NSNumber *window in cards) {
    if (window.unsignedLongLongValue == held || !frames[window]) continue;
    OverlayCard *card = cards[window];
    double follows = [scrolled containsObject:window] ? shift : 0;
    CGRect current = defi_drawn_frame(card), followed = CGRectOffset(card.frame, follows, 0), to = [self local:frames[window].rectValue];
    // Same height and place: the app's own vertical placement stays. One moving to another row of its stack keeps its
    // height, and moves.
    if (fabs(to.size.height - followed.size.height) < 40 && fabs(to.origin.y - followed.origin.y) < 40) {
      to.origin.y = followed.origin.y;
      to.size.height = followed.size.height;
    }
    // Logical and native frames differ by a point or two: not a move.
    if (fabs(to.origin.x - followed.origin.x) < 3 && fabs(to.size.width - followed.size.width) < 3
        && fabs(to.origin.y - followed.origin.y) < 3 && fabs(to.size.height - followed.size.height) < 3) {
      if (follows) card.position = CGPointMake(card.position.x + follows, card.position.y);
      continue;
    }
    [self slide:window from:current to:to at:at launch:(Launch){0}];
    defi_retarget(card, to, follows);
    [self fit:card window:window from:current.size to:to.size];
    CGRect end;
    for (Part p = 0; p < PARTS; p++) if (defi_part_frame(card, p, to.size, &end)) defi_retarget(card->part[p], end, 0);
  }
  previewSlot = frames[@(held)] ? frames[@(held)].rectValue : CGRectNull;
  previewHint = hint;
  [self showSlotFollowing:[scrolled containsObject:@(held)] ? shift : 0];
  if (CGRectIsNull(rejected) || !CGRectIntersectsRect(rejected, area)) [self removeRejection];
  else {
    if (!rejection) {
      rejection = [CALayer new];
      CGColorRef red = NSColor.systemRedColor.CGColor, pale = CGColorCreateCopyWithAlpha(red, 0.15);
      rejection.cornerCurve = kCACornerCurveContinuous; rejection.borderWidth = 4; rejection.borderColor = red; rejection.backgroundColor = pale;
      CGColorRelease(pale);
      // Over the column's windows, under the carried one.
      rejection.zPosition = 100000;
      [root addSublayer:rejection];
    }
    rejection.frame = [self local:rejected];
    rejection.cornerRadius = [self markRadius:rejected.size];
  }
  defi_commit();
}

- (void)removeRejection {
  [rejection removeFromSuperlayer];
  rejection = nil;
}

/// The released card glides into its slot. The drop's layout takes over from wherever it is; without one, the overlay
/// lands by itself.
- (void)endDrag {
  if (!self.isCarrying && drag != DRAG_HOST) return;
  BOOL carried = drag != DRAG_STRETCH;
  [self removeRejection];
  [self releaseTrack];
  drag = DRAG_DROP;
  os_log(defi_overlay_log(), "drop id=%llu", dragged);
  CGRect landing = !CGRectIsNull(previewSlot) ? [self local:previewSlot] : placeholder ? placeholder.frame : CGRectNull;
  if (!CGRectIsNull(landing)) {
    double at = now();
    defi_quiet();
    if (placeholder) {
      // The mark becomes the slot under the window gliding into it, and fades instead of blinking out with the layout.
      if (CGRectIsNull(previewHint) && !CGRectEqualToRect(placeholder.frame, landing)) {
        placeholder.borderWidth = 4;
        defi_retarget(placeholder, landing, 0);
      }
      placeholder.zPosition = -1;
      double shown = (placeholder.presentationLayer ?: placeholder).opacity;
      placeholder.opacity = 0;
      defi_fade(placeholder, @"drop-fade", shown, 0, 0.14, kCAMediaTimingFunctionEaseOut, at);
    }
    NSNumber *window = @(dragged);
    OverlayCard *card = cards[window];
    if (carried && card) {
      CALayer *shown = card.presentationLayer ?: card, *shadow = card->part[SHADOW];
      CGSize size = shown.bounds.size;
      CGRect from = CGRectMake(shown.position.x - size.width / 2, shown.position.y - size.height / 2, size.width, size.height);
      double lifted = (shadow.presentationLayer ?: shadow).opacity;
      [card removeAllAnimations];
      [self slide:window from:from to:landing at:at launch:defi_move(card, from, landing, CGPointZero, CGSizeZero, defi_look.spring, at)];
      [self fit:card window:window from:from.size to:landing.size];
      for (Part p = 0; p < PARTS; p++) [card->part[p] removeAllAnimations];
      defi_move_parts(card, from.size, landing.size, CGSizeZero, defi_look.spring, at);
      // It sets down as it was lifted.
      shadow.opacity = RESTING_SHADOW;
      defi_fade(shadow, @"opacity", lifted, RESTING_SHADOW, 0.18, kCAMediaTimingFunctionEaseOut, at);
    }
    defi_commit();
  }
  defi_overlay_later(self, token, 0.9, ^{ [self landDrop]; });
}

- (void)landDrop {
  if (drag != DRAG_DROP) return;
  drag = DRAG_NONE;
  [self land:token timedOut:NO];
}

/// The window dropped from this display belongs to another now: its card leaves at once instead of gliding back to its
/// old slot. Its native frame may still be here, so a landing waits for it. Returns whether this display held it.
- (BOOL)release:(uint64_t)window to:(CGRect)target {
  if (drag != DRAG_DROP || dragged != window) return NO;
  NSNumber *key = @(window);
  if (!CGRectIsNull(target) && defi_seen_area(target, area) <= 2) [unsettled addObject:key];
  defi_quiet();
  [cards[key] removeFromSuperlayer];
  [CATransaction commit];
  cards[key] = nil;
  slides[key] = nil;
  [self removePlaceholder];
  return YES;
}

/// The overlay stays until the native window reached its new display, or it would show at its old place. `endDrag`
/// bounds the wait.
- (void)landDropAfter:(uint64_t)window reaches:(CGRect)target {
  if (CGRectIsNull(target)) return [self landDrop];
  uint64_t motion = token;
  NSNumber *key = @(window);
  defi_overlay_frames(@[key], ^(FrozenFrames *native) {
    if (self->token != motion) return;
    if (!defi_positioned(native, @{key: @(target)}, @{})) {
      defi_overlay_later(self, motion, 0.016, ^{ [self landDropAfter:window reaches:target]; });
      return;
    }
    [self->unsettled removeObject:key];
    [self landDrop];
  });
}

#pragma mark The mark of the drop

/// Every mark has the held window's corners, like Niri's insert hint.
- (double)markRadius:(CGSize)size { return MIN(defi_corner_radius((uint32_t)dragged), MIN(size.width, size.height) / 2); }

- (void)showSlotFollowing:(double)shift {
  CGRect slot = !CGRectIsNull(previewHint) ? previewHint : !CGRectIsNull(previewSlot) ? previewSlot : ownSlot;
  if (CGRectIsNull(slot) || !CGRectIntersectsRect(slot, area)) return [self removePlaceholder];
  slot = [self local:slot];
  if (placeholder) {
    if (!CGRectEqualToRect(placeholder.frame, slot)) defi_retarget(placeholder, slot, shift);
  } else {
    placeholder = [CALayer new];
    placeholder.cornerCurve = kCACornerCurveContinuous;
    [root addSublayer:placeholder];
    placeholder.frame = slot;
    CASpringAnimation *grow = defi_spring(@"transform.scale", defi_look.spring);
    grow.fromValue = @0.94; grow.toValue = @1;
    defi_start(grow, placeholder, @"transform.scale", 0);
    defi_fade(placeholder, @"opacity", 0, 1, 0.15, NULL, 0);
  }
  placeholder.cornerRadius = [self markRadius:slot.size];
  BOOL held = drag == DRAG_CARRY || drag == DRAG_HOST, hints = held && !CGRectIsNull(previewHint);
  // The insert hint is over every window, the held one included, which is opaque. The whole slot sits just beneath the
  // held window, which hangs over where it lands.
  placeholder.zPosition = hints ? 300000 : held ? 190000 : -1;
  placeholder.borderWidth = hints ? 0 : held ? 2.5 : 4;
  CGColorRef accent = defi_accent(), line = CGColorCreateCopyWithAlpha(accent, held && !hints ? 0.85 : 1), fill = CGColorCreateCopyWithAlpha(accent, hints ? 0.5 : held ? 0.2 : 0.4);
  placeholder.borderColor = line; placeholder.backgroundColor = fill;
  CGColorRelease(accent); CGColorRelease(line); CGColorRelease(fill);
}

- (void)removePlaceholder {
  if (!placeholder) return;
  defi_quiet();
  [placeholder removeFromSuperlayer];
  [CATransaction commit];
  placeholder = nil;
}

#pragma mark A swipe

- (BOOL)pan:(OverlayMotion *)m strip:(NSSet<NSNumber *> *)strip swipe:(Swipe)swipe shift:(double *)shift {
  if (drag != DRAG_NONE) return NO;
  NSMutableDictionary<NSNumber *, NSArray<NSValue *> *> *moving = [NSMutableDictionary new];
  double at = now();
  if (presenting) {
    for (NSNumber *window in cards) {
      CGPoint velocity;
      CGSize unused;
      [self velocityOf:window at:at position:&velocity size:&unused];
      moving[window] = @[@(defi_drawn_frame(cards[window])), @(velocity)];
    }
  }
  if (![self begin:m]) return NO;
  drag = DRAG_PAN;
  dragged = 0;
  // A swipe lasts: opaque at once, or the compositor draws every window below again at each frame, one hitch in three
  // frames until then.
  [self letWindowsDraw:NO];
  // Along the swipe, a strip still moving goes on as one from where it is drawn; across it each window finishes its way.
  NSMutableArray<OverlayFollower *> *followers = [NSMutableArray new];
  NSMutableDictionary<NSNumber *, NSValue *> *offsets = [NSMutableDictionary new];
  NSNumber *leader = nil;
  for (OverlayProxy *w in m->windows) {
    NSNumber *window = @(w->id);
    if (![strip containsObject:window] || !cards[window]) continue;
    CGRect rest = [self local:w->to], shown = [moving[window][0] rectValue];
    OverlayFollower *f = follower(cards[window], w->to);
    f->rest = CGPointMake(CGRectGetMidX(rest), CGRectGetMidY(rest));
    [followers addObject:f];
    if (!moving[window] || ![self seen:shown]) continue;
    offsets[window] = @(CGPointMake(CGRectGetMidX(shown) - f->rest.x, CGRectGetMidY(shown) - f->rest.y));
    if (!leader || w->id == m->selected) leader = window;
  }
  CGPoint lead = offsets[leader].pointValue;
  OverlayHold *h = [OverlayHold new];
  h->kind = DRAG_PAN;
  h->area = area;
  h->strip = followers;
  h->swipe = swipe;
  h->start = *shift = swipe.vertical ? -lead.y : lead.x;
  // Widened to where it is drawn, so a swipe starting mid-motion does not jump into the rubber band.
  h->swipe.low = MIN(swipe.low, h->start);
  h->swipe.high = MAX(swipe.high, h->start);
  panCard = followers.firstObject ? followers.firstObject->layer : nil;
  panRest = followers.firstObject ? followers.firstObject->rest : CGPointZero;
  take(h, display);
  // In the motion's own commit: the first refresh may come after the spring it started.
  place(CGPointZero, 0);
  for (NSNumber *window in offsets) {
    CGPoint offset = offsets[window].pointValue;
    defi_drift(cards[window], swipe.vertical ? CGPointMake(offset.x, 0) : CGPointMake(0, offset.y), moving[window][1].pointValue);
  }
  defi_commit();
  os_log(defi_overlay_log(), "pan id=%llu shift=%d", swipe.id, (int)*shift);
  return YES;
}

/// The fingers lifted: the next layout settles the strip from where it is drawn, at `velocity` points per second.
/// Without one soon, the overlay lifts.
- (void)endPan:(double)velocity vertical:(BOOL)vertical {
  if (drag != DRAG_PAN) return;
  CGPoint shown = (panCard.presentationLayer ?: panCard).position;
  panReturn = panCard ? CGPointMake(panRest.x - shown.x, panRest.y - shown.y) : CGPointZero;
  panCard = nil;
  [self releaseTrack];
  drag = DRAG_NONE;
  releasesPan = YES;
  panVelocity = vertical ? CGPointMake(0, -velocity) : CGPointMake(velocity, 0);
  defi_overlay_later(self, token, 0.15, ^{ if (self->releasesPan) [self cancel:"pan-unsettled"]; });
}

@end
