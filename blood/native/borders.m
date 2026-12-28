// The rings and dims around windows, and the lines over parked slivers. The brain sends a plan; between two plans these
// panels follow their windows on their own.
#import "borders.h"
#import "input.h"
#import <os/lock.h>
__asm__(".linker_option \"-framework\", \"QuartzCore\"");

/// Just above every normal window: an app brought forward cannot cover a dim there, and floating windows and the motion
/// overlay stay above it.
static const NSInteger RAISED_DIM = 1;
static const double WRITE_FRESH = 0.2, DIM_FADES = 0.15, SPLIT = 0.05;
static const uint32_t REFUSAL = 0xffff3b30;
/// A window's corner radius when macOS does not say.
static const double CORNER = 12;
/// Transient keeps a panel out of Mission Control, but macOS fades transient panels back in after a Space switch: around
/// a fullscreen Space they stay stationary until the desktop settles.
static const NSWindowCollectionBehavior DESKTOP = NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorTransient;
static const NSWindowCollectionBehavior BESIDE_FULLSCREEN = NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorStationary;

/// The level of a ring nothing covers, `FLOATING_LAYER` in Blood.
static const NSInteger IN_FRONT = 3;
enum { CAPTURED = 1, OUTSIDE = 2, FADES = 4, DIMS = 8, REUSES = 16, READY = 32, DRAWS = 64, RAISES = 128 };

static BOOL animated = YES, suppressed;

#pragma mark Helpers

NSPanel *defi_ring_panel(NSPanel *panel, NSWindowLevel level, NSWindowSharingType sharing, NSWindowCollectionBehavior behavior) {
  panel.opaque = NO;
  panel.backgroundColor = NSColor.clearColor;
  panel.hasShadow = NO;
  panel.ignoresMouseEvents = YES;
  panel.level = level;
  panel.sharingType = sharing;
  panel.collectionBehavior = behavior;
  panel.animationBehavior = NSWindowAnimationBehaviorNone;
  panel.hidesOnDeactivate = NO;
  panel.releasedWhenClosed = NO;
  panel.excludedFromWindowsMenu = YES;
  return panel;
}

static NSPanel *plainPanel(NSWindowLevel level, NSWindowSharingType sharing, NSWindowCollectionBehavior behavior) {
  NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                backing:NSBackingStoreBuffered defer:NO];
  return defi_ring_panel(panel, level, sharing, behavior);
}

/// The pointer never hit-tests these panels: an empty event shape, set again when the size changes, keeps WindowServer
/// from routing moves to them.
void defi_ring_clear_event_shape(NSPanel *panel) {
  static int32_t (*empty)(CFTypeRef *), (*shape)(int32_t, uint32_t, CFTypeRef), (*release)(CFTypeRef);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    empty = defi_skylight("CGSNewEmptyRegion", "SLSNewEmptyRegion");
    shape = defi_skylight("SLSSetWindowEventShape", "CGSSetWindowEventShape");
    release = defi_skylight("CGSReleaseRegion", "SLSReleaseRegion");
  });
  CFTypeRef region = NULL;
  if (!empty || !shape || !release || panel.windowNumber <= 0 || empty(&region) || !region) return;
  shape(defi_connection(), (uint32_t)panel.windowNumber, region);
  release(region);
}

typedef struct { int count; double top; CGRect frames[16]; double scales[16]; } Screens;

/// Read once per turn of the main queue: `NSScreen.screens` builds its list on every call.
static const Screens *screens(void) {
  static Screens read;
  static BOOL fresh;
  if (fresh) return &read;
  NSArray<NSScreen *> *all = NSScreen.screens;
  read.count = (int)MIN(all.count, 16);
  read.top = NSMaxY(all.firstObject.frame);
  for (int i = 0; i < read.count; i++) { read.frames[i] = all[i].frame; read.scales[i] = all[i].backingScaleFactor; }
  fresh = YES;
  dispatch_async(dispatch_get_main_queue(), ^{ fresh = NO; });
  return &read;
}

/// Between the desk's coordinates, y downward, and AppKit's.
CGRect defi_ring_flipped(CGRect f) { return CGRectMake(f.origin.x, screens()->top - f.origin.y - f.size.height, f.size.width, f.size.height); }

static double scaleAt(CGRect frame) {
  const Screens *s = screens();
  CGPoint center = CGPointMake(CGRectGetMidX(frame), s->top - CGRectGetMidY(frame));
  for (int i = 0; i < s->count; i++) if (CGRectContainsPoint(s->frames[i], center)) return s->scales[i];
  return 1;
}

CGColorRef defi_ring_color(uint32_t argb, CGFloat alpha) {
  return CGColorCreateSRGB(((argb >> 16) & 0xff) / 255.0, ((argb >> 8) & 0xff) / 255.0, (argb & 0xff) / 255.0, alpha);
}

void defi_ring_quietly(dispatch_block_t work) {
  [CATransaction begin];
  CATransaction.disableActions = YES;
  work();
  [CATransaction commit];
}

BOOL defi_ring_skips_fades(void) { return !animated || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

static BOOL overlap(CGRect a, CGRect b) {
  return CGRectGetMaxX(a) > b.origin.x && a.origin.x < CGRectGetMaxX(b) && CGRectGetMaxY(a) > b.origin.y && a.origin.y < CGRectGetMaxY(b);
}

static BOOL sameFrame(CGRect a, CGRect b) {
  return fabs(a.origin.x - b.origin.x) + fabs(a.origin.y - b.origin.y) + fabs(a.size.width - b.size.width) + fabs(a.size.height - b.size.height) <= 1;
}

static BOOL samePanelFrame(CGRect a, CGRect b) {
  return fabs(a.origin.x - b.origin.x) < 0.5 && fabs(a.origin.y - b.origin.y) < 0.5 && fabs(a.size.width - b.size.width) < 0.5 && fabs(a.size.height - b.size.height) < 0.5;
}

static CAFrameRateRange fullRate(NSScreen *screen) {
  float rate = MAX(screen ? (float)screen.maximumFramesPerSecond : 60, 1);
  return CAFrameRateRangeMake(MIN(80, rate), rate, rate);
}

static BOOL leftIsDown(void) { return defi_left_is_down(); }

#pragma mark Fades

@interface Fade : NSObject { @public CALayer *layer; float from, to; double start; BOOL done; }
@end
@implementation Fade
@end

/// Every dim fade steps on one display link, paused while none runs: on these panels a Core Animation fade first drew its
/// end value, a dark flash, and making a link takes the main thread 2 ms.
@interface Fades : NSObject { @public NSMutableArray<Fade *> *running; CADisplayLink *link; NSScreen *screen; }
@end
@implementation Fades
+ (Fades *)shared {
  static Fades *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    shared = [Fades new];
    shared->running = [NSMutableArray new];
    // A link does not outlive a change of its display.
    [NSNotificationCenter.defaultCenter addObserver:shared selector:@selector(dropLink) name:NSApplicationDidChangeScreenParametersNotification object:nil];
  });
  return shared;
}
- (void)dropLink { [link invalidate]; link = nil; screen = nil; }
- (Fade *)fade:(CALayer *)layer to:(float)to from:(NSWindow *)window {
  Fade *fade = [Fade new];
  fade->layer = layer;
  fade->from = layer.opacity;
  fade->to = to;
  fade->start = CACurrentMediaTime();
  BOOL first = !running.count;
  [running addObject:fade];
  NSScreen *on = window.screen ?: NSScreen.mainScreen ?: NSScreen.screens.firstObject;
  if ((first || !link) && on) {
    if (screen != on) [self dropLink];
    if (!link) {
      // Not the view's own link: it never ticks while a motion hides that view.
      link = [on displayLinkWithTarget:self selector:@selector(step:)];
      link.preferredFrameRateRange = fullRate(on);
      [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
      screen = on;
    }
    link.paused = NO;
  }
  // A panel off screen gets no refresh: the fade still ends.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((DIM_FADES + 0.1) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (!fade->done) [self draw:fade at:INFINITY];
    [self rest];
  });
  return fade;
}
- (void)draw:(Fade *)fade at:(double)time {
  double t = MIN(MAX((time - fade->start) / DIM_FADES, 0), 1), eased = t < 0.5 ? 2 * t * t : 1 - (2 - 2 * t) * (2 - 2 * t) / 2;
  defi_ring_quietly(^{ fade->layer.opacity = fade->from + (fade->to - fade->from) * (float)eased; });
  if (t >= 1) fade->done = YES;
}
- (void)step:(CADisplayLink *)sender {
  for (Fade *fade in running) if (!fade->done) [self draw:fade at:sender.targetTimestamp];
  [self rest];
}
- (void)rest {
  [running filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(Fade *fade, id bindings) { return !fade->done; }]];
  if (!running.count) link.paused = YES;
}
@end

#pragma mark One panel

typedef enum { TOP, BOTTOM, LEFT, RIGHT, EDGES } Edge;
typedef struct { CGRect frame; CGPoint origin; BOOL there; } Piece;

/// The four panels of a ring drawn inside `ring`: only its edges have a surface. `origin` is each one's place in the ring,
/// from its bottom-left corner.
static void piecesOf(CGRect ring, double width, double radius, Piece out[EDGES]) {
  for (int i = 0; i < EDGES; i++) out[i].there = NO;
  if (ring.size.width <= 0 || ring.size.height <= 0) return;
  double band = MIN(ceil(MAX(MAX(width * 2, radius + width), 1)), floor(MIN(ring.size.width, ring.size.height) / 2));
  if (band <= 0) return;
  double x = ring.origin.x, y = ring.origin.y, w = ring.size.width, h = ring.size.height, middle = MAX(h - band * 2, 0);
  out[TOP] = (Piece){CGRectMake(x, y, w, band), CGPointMake(0, h - band), YES};
  out[BOTTOM] = (Piece){CGRectMake(x, y + h - band, w, band), CGPointZero, YES};
  if (middle <= 0) return;
  out[LEFT] = (Piece){CGRectMake(x, y + band, band, middle), CGPointMake(0, band), YES};
  out[RIGHT] = (Piece){CGRectMake(x + w - band, y + band, band, middle), CGPointMake(w - band, band), YES};
}

/// One panel: an edge of a ring, or the dim over its window.
@interface Band : NSObject {
 @public
  NSPanel *panel;
  NSView *root;
  /// A layer border the GPU draws, sized to the whole ring and clipped to this edge; or the dim's fill.
  CALayer *drawn, *flash;
  BOOL fills, placed, ordered, suspended, reorder, restacked, waits;
  CGRect frame, waiting;
  double scale, orderedAt;
  NSInteger target, upper;
  Fade *fade;
}
@end

@implementation Band
- (instancetype)initOver:(NSInteger)window fills:(BOOL)fill {
  self = [super init];
  target = window;
  fills = fill;
  scale = 1;
  orderedAt = -INFINITY;
  // On the desktop Space only, so rings and dims slide with it and stay off fullscreen Spaces.
  panel = plainPanel(NSNormalWindowLevel, NSWindowSharingNone, DESKTOP);
  panel.alphaValue = 0;
  root = [[NSView alloc] initWithFrame:NSZeroRect];
  root.wantsLayer = YES;
  root.layer.masksToBounds = YES;
  drawn = [CALayer layer];
  drawn.cornerCurve = kCACornerCurveContinuous;
  if (fills) {
    drawn.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
    // A fade starts from the drawn opacity: a new fill must start clear, not black.
    drawn.opacity = 0;
  }
  [root.layer addSublayer:drawn];
  panel.contentView = root;
  return self;
}

- (void)setPanel:(CGRect)to {
  BOOL resized = !CGSizeEqualToSize(panel.frame.size, to.size);
  [panel setFrame:to display:NO];
  if (resized) defi_ring_clear_event_shape(panel);
}

- (void)move:(CGRect)to {
  waits = root.hidden;
  if (waits) waiting = to; else [self setPanel:to];
}

- (void)place:(Piece)piece ring:(CGSize)ring width:(double)width radius:(double)radius captured:(BOOL)captured redraw:(BOOL)redraw {
  BOOL sized = !placed || !CGSizeEqualToSize(frame.size, piece.frame.size);
  double at = scaleAt(piece.frame);
  if (!placed || !CGRectEqualToRect(frame, piece.frame) || scale != at) [self move:defi_ring_flipped(piece.frame)];
  if (redraw || sized || scale != at) defi_ring_quietly(^{
    CGRect bounds = {CGPointZero, piece.frame.size};
    self->root.layer.contentsScale = at;
    if (sized) { self->root.frame = bounds; self->root.layer.frame = bounds; }
    self->drawn.frame = self->fills ? bounds : CGRectMake(-piece.origin.x, -piece.origin.y, ring.width, ring.height);
    self->drawn.borderWidth = self->fills ? 0 : width;
    self->drawn.cornerRadius = radius;
  });
  NSWindowSharingType sharing = captured ? NSWindowSharingReadOnly : NSWindowSharingNone;
  if (panel.sharingType != sharing) panel.sharingType = sharing;
  frame = piece.frame;
  scale = at;
  placed = YES;
}

- (void)setHidden:(BOOL)hidden {
  if (!hidden && waits) {
    waits = NO;
    if (!samePanelFrame(panel.frame, waiting)) [self setPanel:waiting];
  }
  // Both: AppKit rewrites a layer-backed view's layer visibility on its next update, while the view alone reached the
  // screen frames late.
  root.hidden = hidden;
  root.layer.hidden = hidden;
  if (!hidden && ordered && reorder) [self order];
}

- (void)setSuspended:(BOOL)on {
  suspended = on;
  if (on) panel.collectionBehavior = BESIDE_FULLSCREEN; else if (ordered && reorder) [self order];
}

- (void)spaceSettled { if (!suspended) panel.collectionBehavior = DESKTOP; }

- (void)retarget:(NSInteger)window {
  target = window;
  orderedAt = -INFINITY;
  restacked = YES;
}

- (void)order {
  // Ordered during a fullscreen Space, the panel would move onto it: it waits for the desktop.
  reorder = suspended || root.hidden;
  if (reorder) return;
  restacked = NO;
  orderedAt = defi_now();
  if (upper) [panel orderWindow:NSWindowBelow relativeTo:upper]; else [panel orderWindow:NSWindowAbove relativeTo:target];
}

- (void)orderIn {
  if (ordered || suspended) return;
  panel.alphaValue = 0;
  [self order];
  defi_ring_clear_event_shape(panel);
  ordered = YES;
}

- (void)setLevel:(NSInteger)level below:(NSInteger)window {
  if (panel.level == level && upper == window) return;
  panel.level = level;
  upper = window;
  if (ordered) [self order];
}

/// Puts back what something else changed.
- (void)repair {
  if (!placed) return;
  CGRect expected = defi_ring_flipped(frame);
  if (root.hidden || !samePanelFrame(panel.frame, expected)) [self move:expected];
  BOOL was = ordered;
  [self orderIn];
  if (panel.alphaValue != 1) panel.alphaValue = 1;
  // At rest nothing restacks the windows, and a hidden panel waits for its reveal: a reorder blocks the main thread.
  if (was && restacked && !root.hidden && defi_now() - orderedAt >= 1) [self order];
}

- (void)stopFade { if (fade) fade->done = YES; fade = nil; }

- (void)setOpacity:(float)opacity {
  [self stopFade];
  if (drawn.opacity != opacity) defi_ring_quietly(^{ self->drawn.opacity = opacity; });
}

- (void)fadeTo:(float)opacity {
  [self stopFade];
  fade = [Fades.shared fade:drawn to:opacity from:panel];
}

/// Strokes the edge over the ring for a moment, fading toward both ends so it never stops square against a corner.
- (void)flashFor:(double)seconds {
  if (!placed) return;
  if (!flash) {
    flash = [CALayer layer];
    flash.cornerCurve = kCACornerCurveContinuous;
    flash.opacity = 0;
    CAGradientLayer *mask = [CAGradientLayer layer];
    CGColorRef clear = CGColorCreateGenericGray(0, 0), full = CGColorCreateGenericGray(0, 1);
    mask.colors = @[(__bridge id)clear, (__bridge id)full, (__bridge id)full, (__bridge id)clear];
    CGColorRelease(clear);
    CGColorRelease(full);
    mask.locations = @[@0, @0.3, @0.7, @1];
    flash.mask = mask;
    [root.layer addSublayer:flash];
  }
  defi_ring_quietly(^{
    self->flash.frame = self->drawn.frame;
    self->flash.borderWidth = self->drawn.borderWidth;
    self->flash.cornerRadius = self->drawn.cornerRadius;
    CGColorRef red = defi_ring_color(REFUSAL, 1);
    self->flash.borderColor = red;
    CGColorRelease(red);
    // The fade spans this edge, not the whole ring it is cut from.
    self->flash.mask.frame = CGRectOffset(self->root.layer.bounds, -self->drawn.frame.origin.x, -self->drawn.frame.origin.y);
  });
  CAKeyframeAnimation *pulse = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
  pulse.values = @[@0, @1, @0];
  pulse.keyTimes = @[@0, @0.2, @1];
  pulse.duration = seconds;
  pulse.preferredFrameRateRange = fullRate(panel.screen);
  [flash addAnimation:pulse forKey:@"flash"];
}

- (void)clear { if (panel.alphaValue != 0) panel.alphaValue = 0; }

/// Transparent and one point large, the panel can stay ordered in: ordering it out waits for WindowServer, tens of
/// milliseconds on the main thread.
- (void)compact {
  if (!placed) return;
  [self clear];
  [self stopFade];
  CGRect point = CGRectMake(0, 0, 1, 1);
  defi_ring_quietly(^{
    self->drawn.opacity = 0;
    self->root.frame = point;
    self->root.layer.frame = point;
    self->drawn.frame = point;
    self->drawn.borderWidth = 0;
  });
  [self move:point];
  placed = NO;
  scale = 1;
  // Still on screen, but ordered again against its next window.
  ordered = NO;
}

- (void)close {
  [self stopFade];
  [panel orderOut:nil];
  ordered = NO;
}

- (BOOL)isShown { return ordered && placed && panel.alphaValue > 0 && !root.hidden; }
- (double)pixels { return placed ? MAX(ceil(frame.size.width * scale), 1) * MAX(ceil(frame.size.height * scale), 1) : 0; }
@end

#pragma mark One window's ring and dim

@interface Ring : NSObject {
 @public
  Band *edges[EDGES], *shade;
  uint32_t window;
  CGRect frame;
  double width, corner;
  uint32_t color;
  /// `raised`: the dim is above every normal window; -1 until known.
  int options, raised;
  BOOL framed, ringed, stale, visible, hidden, suspended;
  float opacity, dim, pending;
  NSInteger level, upper;
}
@end

@implementation Ring
- (instancetype)initFor:(uint32_t)id {
  self = [super init];
  window = id;
  for (int i = 0; i < EDGES; i++) edges[i] = [[Band alloc] initOver:id fills:NO];
  ringed = YES;
  width = -1;
  raised = -1;
  pending = -1;
  return self;
}

- (void)each:(void (^)(Band *))work {
  for (int i = 0; i < EDGES; i++) work(edges[i]);
  if (shade) work(shade);
}

- (void)setHidden:(BOOL)on {
  if (hidden == on) return;
  hidden = on;
  [self each:^(Band *b) { [b setHidden:on]; }];
}

- (void)setSuspended:(BOOL)on {
  suspended = on;
  [self each:^(Band *b) { [b setSuspended:on]; }];
}

- (void)spaceSettled { [self each:^(Band *b) { [b spaceSettled]; }]; }

/// Off-screen panels count: they cannot fade in.
- (BOOL)onActiveSpace {
  __block BOOL all = YES;
  [self each:^(Band *b) { all = all && (!b->panel.visible || b->panel.onActiveSpace); }];
  return all;
}

- (void)orderShade {
  if (raised == 1) [shade setLevel:RAISED_DIM below:0]; else [shade setLevel:level below:upper];
}

- (void)setLevel:(NSInteger)to below:(NSInteger)above {
  level = to;
  upper = above;
  for (int i = 0; i < EDGES; i++) [edges[i] setLevel:to below:above];
  [self orderShade];
}

- (void)setRaised:(int)to {
  if (raised == to) return;
  raised = to;
  [self orderShade];
}

- (void)hide {
  [self each:^(Band *b) { [b compact]; }];
  framed = visible = NO;
  dim = opacity = 0;
  pending = -1;
}

/// Gives the panels to another window. `keeping` leaves the ring lit where it is, as when a tab takes another's place;
/// `backed` keeps the surfaces, transparent, for a window about to be ringed.
- (void)retarget:(uint32_t)id backed:(BOOL)backed keeping:(BOOL)keeping {
  if (!backed) {
    [self hide];
  } else {
    pending = -1;
    if (!keeping) {
      [self each:^(Band *b) { [b clear]; }];
      opacity = 0;
      visible = NO;
      stale = YES;
    }
  }
  window = id;
  [self each:^(Band *b) { [b retarget:id]; }];
  [self setRaised:-1];
}

- (void)placeShade:(BOOL)redraw {
  if (shade && framed) [shade place:(Piece){frame, CGPointZero, YES} ring:frame.size width:0 radius:corner captured:options & CAPTURED redraw:redraw];
}

- (BOOL)place:(CGRect)to width:(double)wide corner:(double)radius options:(int)next {
  next &= CAPTURED | OUTSIDE;
  BOOL redraw = stale || !framed || !CGSizeEqualToSize(frame.size, to.size) || width != wide || corner != radius || (options & OUTSIDE) != (next & OUTSIDE);
  if (!redraw && CGRectEqualToRect(frame, to) && options == next) return NO;
  // The stroke hugs the window's edge from the inside. Outside, it does so in a frame grown by its width, with a radius
  // grown as much.
  double out = next & OUTSIDE ? wide : 0;
  CGRect ring = CGRectInset(to, -out, -out);
  Piece pieces[EDGES] = {0};
  if (ringed) piecesOf(ring, wide, radius + out, pieces);
  for (int i = 0; i < EDGES; i++) {
    if (pieces[i].there) [edges[i] place:pieces[i] ring:ring.size width:wide radius:radius + out captured:next & CAPTURED redraw:redraw]; else [edges[i] compact];
  }
  frame = to;
  framed = YES;
  width = wide;
  corner = radius;
  options = next;
  stale = NO;
  [self placeShade:redraw];
  return YES;
}

- (void)setRinged:(BOOL)on {
  if (ringed == on) return;
  ringed = on;
  stale = YES;
  if (framed) [self place:frame width:MAX(width, 0) corner:corner options:options];
}

- (BOOL)orderIn {
  if (visible) return NO;
  opacity = 0;
  visible = YES;
  for (int i = 0; i < EDGES; i++) {
    if (!edges[i]->placed) continue;
    [edges[i] setOpacity:0];
    [edges[i] orderIn];
  }
  // After the ring: each panel orders just above the window, so the dim lies under the ring.
  if (shade && shade->placed) [shade orderIn];
  return YES;
}

- (void)setOpacity:(float)to {
  opacity = to;
  for (int i = 0; i < EDGES; i++) if (edges[i]->placed) [edges[i] setOpacity:to];
}

- (void)paint:(uint32_t)argb {
  if (color == argb) return;
  color = argb;
  defi_ring_quietly(^{
    CGColorRef opaque = defi_ring_color(argb, 1);
    for (int i = 0; i < EDGES; i++) self->edges[i]->drawn.borderColor = opaque;
    CGColorRelease(opaque);
  });
}

/// Colours the ring; one just ordered in stays transparent until `reveal`, as does any when `later`.
- (void)light:(uint32_t)argb later:(BOOL)later {
  [self setRinged:YES];
  [self paint:argb];
  float to = (argb >> 24) / 255.0f;
  BOOL fresh = [self orderIn];
  if (fresh || later || pending >= 0) pending = to; else [self setOpacity:to];
}

- (void)reveal {
  if (pending < 0) return;
  float to = pending;
  pending = -1;
  [self setOpacity:to];
}

/// Takes the ring away and leaves the dim.
- (void)unlight {
  [self setRinged:NO];
  pending = -1;
  opacity = 0;
}

/// Fades a dim in when `fades`; drops one at once, so the focused window brightens at once.
- (void)setDim:(float)to fades:(BOOL)fades {
  if (to == dim) return;
  // Hidden under a motion, nothing would show the fade.
  fades = fades && to > dim && !hidden;
  dim = to;
  if (to > 0 && !shade) {
    shade = [[Band alloc] initOver:window fills:YES];
    [shade setHidden:hidden];
    shade->suspended = suspended;
    if (suspended) shade->panel.collectionBehavior = BESIDE_FULLSCREEN;
    [self orderShade];
    [self placeShade:YES];
    if (visible && shade->placed) [shade orderIn];
  }
  if (fades) [shade fadeTo:to]; else [shade setOpacity:to];
}

- (void)dropShade {
  [shade close];
  shade = nil;
  dim = 0;
}

- (void)repair { if (visible) [self each:^(Band *b) { [b repair]; }]; }

- (void)close { [self each:^(Band *b) { [b close]; }]; }

- (BOOL)showsDim { return visible && !hidden && dim > 0 && shade.isShown; }

- (float)shownRing { return ringed ? opacity : 0; }

- (void)pulse {
  if (!visible || !ringed || pending >= 0 || opacity <= 0) return;
  [edges[LEFT] flashFor:0.5];
  [edges[RIGHT] flashFor:0.5];
}
@end

#pragma mark Where windows are

static BOOL usable(CGRect f) { return isfinite(f.origin.x) && isfinite(f.origin.y) && isfinite(f.size.width) && isfinite(f.size.height) && f.size.width > 0 && f.size.height > 0; }

static BOOL publicBounds(uint32_t window, CGRect *out, BOOL *exists) {
  CFMutableArrayRef wanted = CFArrayCreateMutable(NULL, 1, NULL);
  CFArrayAppendValue(wanted, (void *)(uintptr_t)window);
  NSArray<NSDictionary *> *list = defi_window_rows(wanted);
  CFRelease(wanted);
  *exists = list.count > 0;
  CFDictionaryRef bounds = (__bridge CFDictionaryRef)list.firstObject[(id)kCGWindowBounds];
  return bounds && CGRectMakeWithDictionaryRepresentation(bounds, out) && usable(*out);
}

/// Where WindowServer shows a window. The private read is dropped for good once it fails for a window that exists.
static BOOL serverBounds(uint32_t window, CGRect *out) {
  static int32_t (*get)(int32_t, uint32_t, CGRect *);
  static BOOL broken;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ get = defi_skylight("SLSGetWindowBounds", "CGSGetWindowBounds"); });
  if (get && !broken && !get(defi_connection(), window, out) && usable(*out)) return YES;
  BOOL exists = NO, found = publicBounds(window, out, &exists);
  if (get && found) broken = YES;
  return found;
}

/// A place Defi asked for, until WindowServer shows it.
@interface Written : NSObject { @public CGPoint from, to; double at; BOOL readBack, seen; }
@end
@implementation Written
@end

static os_unfair_lock dueLock = OS_UNFAIR_LOCK_INIT;
/// Windows to look at, and writes to take in, at the next turn of the main queue. Guarded by `dueLock`.
static NSMutableIndexSet *due;
static NSMutableDictionary<NSNumber *, Written *> *dueWrites;
/// Main thread from here on.
static NSMutableDictionary<NSNumber *, Written *> *writes;
static NSMutableDictionary<NSNumber *, Ring *> *rings;
/// Hidden rings of windows gone, kept for the next ones: making panels during a motion costs the overlay about half of
/// its frames.
static NSMutableArray<Ring *> *spares;

static BOOL apart(CGPoint a, CGPoint b) { return fabs(a.x - b.x) >= 1 || fabs(a.y - b.y) >= 1; }

/// WindowServer can report a slow app's previous place for a few frames after its write returned.
static CGRect afterWrite(Written *w, CGRect shown, double now) {
  if (!w || w->seen || now - w->at >= WRITE_FRESH) return shown;
  // Once the app confirmed the place, only the one it left is late news.
  if (apart(shown.origin, w->to) && (!w->readBack || !apart(shown.origin, w->from))) return (CGRect){w->to, shown.size};
  w->seen = YES;
  return shown;
}

static BOOL liveFrame(uint32_t window, CGRect *out) {
  if (!serverBounds(window, out)) return NO;
  *out = afterWrite(writes[@(window)], *out, defi_now());
  return YES;
}

#pragma mark Corner radii

@interface Corner : NSObject { @public double radius, squareSince, keptAt; }
@end
@implementation Corner
@end

static os_unfair_lock cornerLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, Corner *> *corners;

/// -1 when macOS does not say.
static double readCorner(uint32_t window) {
  static void *(*query)(int32_t, CFArrayRef, uint32_t), *(*result)(void *);
  static bool (*advance)(void *);
  static CFArrayRef (*radii)(void *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    query = defi_skylight("SLSWindowQueryWindows", NULL);
    result = defi_skylight("SLSWindowQueryResultCopyWindows", NULL);
    advance = defi_skylight("SLSWindowIteratorAdvance", NULL);
    radii = defi_skylight("SLSWindowIteratorGetCornerRadii", NULL);
  });
  if (!query || !result || !advance || !radii) return -1;
  void *asked = query(defi_connection(), (__bridge CFArrayRef)@[@(window)], 0), *rows = asked ? result(asked) : NULL;
  double radius = -1;
  if (rows && advance(rows)) {
    NSArray<NSNumber *> *all = CFBridgingRelease(radii(rows));
    if (all.count) radius = all[0].doubleValue;
  }
  if (rows) CFRelease(rows);
  if (asked) CFRelease(asked);
  return isfinite(radius) ? radius : -1;
}

/// The radius to use after a read of `native` at `now`. A window also reads as square until its first frame reaches
/// WindowServer: it is square only once that lasts.
static double settleCorner(Corner *c, double native, double now) {
  c->keptAt = now;
  if (native > 0) return c->radius = native;
  if (native < 0) return CORNER;
  if (c->squareSince < 0) c->squareSince = now;
  return now - c->squareSince >= 1 ? 0 : CORNER;
}

static double cornerOf(uint32_t window) {
  os_unfair_lock_lock(&cornerLock);
  Corner *c = corners[@(window)];
  os_unfair_lock_unlock(&cornerLock);
  if (c && c->radius > 0) return c->radius;
  double native = readCorner(window);
  if (!c) { c = [Corner new]; c->squareSince = -1; }
  os_unfair_lock_lock(&cornerLock);
  double radius = settleCorner(c, native, defi_now());
  corners[@(window)] = c;
  os_unfair_lock_unlock(&cornerLock);
  return radius;
}

double defi_corner_radius(uint32_t window) {
  os_unfair_lock_lock(&cornerLock);
  Corner *c = corners[@(window)];
  double radius = !c ? CORNER : c->radius > 0 ? c->radius : c->squareSince >= 0 && c->keptAt - c->squareSince >= 1 ? 0 : CORNER;
  os_unfair_lock_unlock(&cornerLock);
  return radius;
}

/// Windows of another workspace come back: their radius outlives them for a while.
static void keepCorners(NSSet<NSNumber *> *windows, double now) {
  os_unfair_lock_lock(&cornerLock);
  for (NSNumber *id in corners.allKeys) {
    if ([windows containsObject:id]) corners[id]->keptAt = now; else if (now - corners[id]->keptAt >= 120) [corners removeObjectForKey:id];
  }
  os_unfair_lock_unlock(&cornerLock);
}

#pragma mark The plan

@interface Row : NSObject { @public CGRect frame; uint32_t ring; float dim; }
@end
@implementation Row
@end

@interface Plan : NSObject { @public NSDictionary<NSNumber *, Row *> *rows; uint32_t active; double width; int options; }
@end
@implementation Plan
@end

/// `latest` is the brain's last word; `drawn` is what the rings show, behind it while windows move.
static Plan *latest, *drawn;
static uint32_t active;
/// The brain saw it in front with the keyboard: the rings of the next plans light at once.
static uint32_t cleared;
/// What stands over the focused window, as last read.
static uint32_t stackTarget;
static NSInteger stackLevel, stackUpper;
static NSMutableDictionary<NSNumber *, NSNumber *> *closingUntil;
static NSMutableDictionary<NSNumber *, NSSet<NSNumber *> *> *movingOn;
/// Windows a landed motion left out of view, with the frame they left: the plan of their old place can arrive after it.
static NSMutableDictionary<NSNumber *, NSObject *> *departures;
static NSSet<NSNumber *> *moving, *hiddenNow, *suspended;
static id spaceObserver;
static uint32_t pulseWindow;
static double pulseAt;
static uint64_t settling, geometryUpdates;
static BOOL dragMoves;
static double dragAt;

static BOOL isClosing(NSNumber *id) { return closingUntil[id].doubleValue > defi_now(); }

typedef struct { double visible, allocated, opacity, pixels, updates; } Status;
static os_unfair_lock statusLock = OS_UNFAIR_LOCK_INIT;
static Status status;

static void updateStatus(void) {
  Status s = {.allocated = rings.count + spares.count, .updates = geometryUpdates};
  for (Ring *r in rings.allValues) {
    if (r->visible) s.visible++;
    if (r->window == active) s.opacity = r.shownRing;
    for (int i = 0; i < EDGES; i++) s.pixels += r->edges[i].pixels;
    s.pixels += r->shade.pixels;
  }
  os_unfair_lock_lock(&statusLock);
  status = s;
  os_unfair_lock_unlock(&statusLock);
}

static void adopt(Ring *ring, uint32_t window) {
  [ring setHidden:[hiddenNow containsObject:@(window)]];
  [ring setSuspended:[suspended containsObject:@(window)]];
  rings[@(window)] = ring;
}

static void spare(NSNumber *id) {
  Ring *ring = rings[id];
  [rings removeObjectForKey:id];
  // Hidden, a spare cannot fade in: it leaves Mission Control now.
  [ring setSuspended:NO];
  [ring spaceSettled];
  [spares addObject:ring];
}

static Ring *ringFor(uint32_t window, NSSet<NSNumber *> *reserved) {
  if (rings[@(window)]) return rings[@(window)];
  Ring *ring = nil;
  for (NSNumber *id in rings) {
    if (rings[id]->visible || [reserved containsObject:id]) continue;
    ring = rings[id];
    [rings removeObjectForKey:id];
    break;
  }
  if (!ring && spares.count) {
    ring = spares.lastObject;
    [spares removeLastObject];
  }
  if (ring) [ring retarget:window backed:NO keeping:NO]; else ring = [[Ring alloc] initFor:window];
  adopt(ring, window);
  return ring;
}

static void stackActive(Ring *ring, uint32_t window) {
  BOOL known = window == active && stackTarget == window;
  [ring setLevel:known ? stackLevel : 0 below:known ? stackUpper : 0];
}

static void commit(void) { for (Ring *ring in rings.allValues) [ring repair]; }

/// Between two floating windows: the lit ring moves to the new one, in front of everything, before macOS raises it. With a dim
/// both keep one, so they trade.
static void raiseRing(Plan *p, uint32_t before) {
  Row *next = p->rows[@(active)], *left = p->rows[@(before)];
  Ring *ring = rings[@(before)], *other = rings[@(active)];
  if (other && !other->visible) { spare(@(active)); other = nil; }
  [rings removeObjectForKey:@(before)];
  [rings removeObjectForKey:@(active)];
  [ring retarget:active backed:YES keeping:YES];
  adopt(ring, active);
  if (other) {
    [other retarget:before backed:YES keeping:YES];
    adopt(other, before);
    [other unlight];
    [other setLevel:0 below:0];
    [other setDim:left->dim fades:NO];
    CGRect frame = left->frame;
    liveFrame(before, &frame);
    [other place:frame width:p->width corner:cornerOf(before) options:p->options];
  }
  [ring setDim:0 fades:NO];
  stackTarget = active;
  stackLevel = IN_FRONT;
  stackUpper = 0;
  [ring setLevel:stackLevel below:0];
  CGRect frame = next->frame;
  liveFrame(active, &frame);
  [ring place:frame width:p->width corner:cornerOf(active) options:p->options];
  [ring light:next->ring later:NO];
  cleared = active;
}

/// Moves the focus ring at once, before the windows have settled.
static void choose(Plan *p) {
  if (active == p->active) return;
  uint32_t before = active;
  active = p->active;
  cleared = 0;
  pulseWindow = pulseWindow == active ? pulseWindow : 0;
  Row *next = p->rows[@(active)], *left = p->rows[@(before)];
  Ring *old = rings[@(before)], *ring = rings[@(active)];
  uint32_t color = next ? next->ring : 0;
  BOOL handed = NO, kept = NO, fades = !defi_ring_skips_fades();
  if (p->options & RAISES && old && old->visible && old.shownRing > 0 && next && left && color && !isClosing(@(active))) return raiseRing(p, before);
  if (old && old->visible) {
    if ((p->options & REUSES || !left) && color && !(ring && ring->visible)) {
      if (ring) spare(@(active));
      // A tab switch keeps the ring at the column's frame instead of blinking off.
      kept = !left && old.shownRing > 0 && old->framed && sameFrame(old->frame, next->frame);
      [rings removeObjectForKey:@(before)];
      [old retarget:active backed:YES keeping:kept];
      if (kept) {
        [old light:color later:NO];
        if (stackTarget == before) stackTarget = active;
      }
      adopt(old, active);
      handed = YES;
    } else if (!left) {
      [old hide];
    } else {
      [old setLevel:0 below:0];
      if (left->ring) [old light:left->ring later:NO]; else if (p->options & DIMS) [old unlight]; else [old hide];
      [old setDim:left->dim fades:fades];
    }
  }
  [rings[@(active)] setDim:0 fades:NO];
  if (kept || !color || isClosing(@(active))) return;
  ring = ringFor(active, nil);
  // A ring handed off stays transparent until the new window's stacking is read: restacking it in between cost every
  // panel two level changes and orders.
  if (!handed) [ring setLevel:0 below:0];
  CGRect frame = next->frame;
  liveFrame(active, &frame);
  [ring place:frame width:p->width corner:cornerOf(active) options:p->options];
  [ring light:color later:YES];
}

static void updateHidden(void) {
  NSMutableSet *moves = [NSMutableSet new];
  for (NSSet *windows in movingOn.allValues) [moves unionSet:windows];
  moving = moves;
  NSMutableSet *hidden = [moves mutableCopy];
  [hidden addObjectsFromArray:departures.allKeys];
  if ([hidden isEqual:hiddenNow]) return;
  hiddenNow = hidden;
  BOOL shows = NO;
  for (NSNumber *id in rings) {
    Ring *ring = rings[id];
    BOOL hide = [hidden containsObject:id];
    if (ring->hidden == hide) continue;
    [ring setHidden:hide];
    shows = shows || ring->visible;
  }
  if (shows) [CATransaction flush];
}

static void pulse(void) {
  uint32_t window = pulseWindow;
  Ring *ring = rings[@(window)];
  // A pulse still waiting for its ring after the flash would have ended is dropped.
  if (!window || suppressed || defi_now() - pulseAt >= 0.5 || window != active || !ring || ring->hidden) { pulseWindow = 0; return; }
  if (ring->pending >= 0) return;
  pulseWindow = 0;
  [ring pulse];
}

static void light(void) {
  if (suppressed || (active && cleared != active)) return;
  for (Ring *ring in rings.allValues) if (ring->visible) [ring reveal];
  pulse();
}

/// Shows the whole plan.
static void draw(Plan *p) {
  choose(p);
  drawn = p;
  double now = defi_now();
  for (NSNumber *id in departures.allKeys) {
    Row *row = p->rows[id];
    // One the plan drops or places elsewhere, such as on another display, shows again.
    if (!row || ([departures[id] isKindOfClass:NSValue.class] && !CGRectEqualToRect(((NSValue *)departures[id]).rectValue, row->frame))) [departures removeObjectForKey:id];
  }
  updateHidden();
  for (NSNumber *id in closingUntil.allKeys) if (closingUntil[id].doubleValue <= now || !p->rows[id]) [closingUntil removeObjectForKey:id];
  for (NSNumber *id in writes.allKeys) if (now - writes[id]->at >= WRITE_FRESH) [writes removeObjectForKey:id];
  NSMutableSet *wanted = [NSMutableSet new];
  // With a dim, the focused window keeps its panels too: focus then only changes opacities.
  for (NSNumber *id in p->rows) if ((p->options & DIMS || p->rows[id]->ring) && !closingUntil[id]) [wanted addObject:id];
  keepCorners([wanted setByAddingObjectsFromArray:rings.allKeys], now);
  if (!(p->options & DIMS)) {
    for (Ring *ring in rings.allValues) [ring dropShade];
    for (Ring *ring in spares) [ring dropShade];
  }
  // First, so the workspace shown now takes over the panels of the one that left.
  for (NSNumber *id in rings.allKeys) {
    if ([wanted containsObject:id] || p->rows[id]) continue;
    if (rings[id]->visible) [rings[id] hide];
    spare(id);
  }
  BOOL fades = !defi_ring_skips_fades();
  for (NSNumber *id in wanted) {
    uint32_t window = id.unsignedIntValue;
    Row *row = p->rows[id];
    Ring *ring = ringFor(window, wanted);
    stackActive(ring, window);
    BOOL shown = ring->visible;
    CGRect frame = row->frame;
    liveFrame(window, &frame);
    if (ring->ringed != (row->ring != 0)) { ring->ringed = row->ring != 0; ring->stale = YES; }
    if ([ring place:frame width:p->width corner:cornerOf(window) options:p->options]) geometryUpdates++;
    if (row->ring) [ring light:row->ring later:NO]; else [ring orderIn];
    // Until the next read of the stack, Defi's own windows decide: an arriving window's app brought forward must not
    // lift the window over a dim just above it.
    if (ring->raised < 0) {
      BOOL covered = NO;
      for (NSNumber *other in p->rows) covered = covered || (![other isEqual:id] && overlap(p->rows[other]->frame, frame));
      [ring setRaised:!covered];
    }
    [ring setDim:row->dim fades:shown && fades];
  }
  for (NSNumber *id in rings) if (![wanted containsObject:id] && rings[id]->visible) [rings[id] hide];
  // A workspace shows a handful of borders; spares beyond that are released.
  while (spares.count > 4) {
    [spares.lastObject close];
    [spares removeLastObject];
  }
  commit();
  light();
  updateStatus();
}

static void drawLatest(BOOL landing) {
  if (!latest || suppressed || latest == drawn || (!landing && !(latest->options & READY)) || leftIsDown()) return;
  draw(latest);
}

#pragma mark Following

/// Whether every display shows no more of `frame` than the sliver of a parked window.
static BOOL isSliver(CGRect frame) {
  const Screens *s = screens();
  for (int i = 0; i < s->count; i++) {
    CGRect d = defi_ring_flipped(s->frames[i]);
    if (MIN(CGRectGetMaxX(frame), CGRectGetMaxX(d)) - MAX(frame.origin.x, d.origin.x) > 2
      && MIN(CGRectGetMaxY(frame), CGRectGetMaxY(d)) - MAX(frame.origin.y, d.origin.y) > 2) return NO;
  }
  return s->count > 0;
}

/// Puts each visible ring on its window; nil for all of them. Rings an overlay draws wait for its landing, unless
/// `landing`. Returns whether one moved.
static BOOL followWindows(NSIndexSet *windows, BOOL landing) {
  if (suppressed || !latest) return NO;
  BOOL changed = NO;
  for (NSNumber *id in rings.allKeys) {
    Ring *ring = rings[id];
    if (!ring->visible || (windows && ![windows containsIndex:id.unsignedIntegerValue]) || (!landing && [moving containsObject:id])) continue;
    CGRect frame;
    if (!liveFrame(id.unsignedIntValue, &frame)) continue;
    // A ring handed to an incoming tab stays at its column instead of jumping to the tab's old parking spot.
    Row *row = latest->rows[id];
    if (row && ring->framed && sameFrame(ring->frame, row->frame) && isSliver(frame)) continue;
    if ([ring place:frame width:latest->width corner:cornerOf(id.unsignedIntValue) options:latest->options]) { changed = YES; geometryUpdates++; }
  }
  if (changed) { commit(); updateStatus(); }
  return changed;
}

/// Keeps the rings on the real frames for a moment: an app can still clamp, round or move its window after a landing.
static void settle(uint64_t turn, int step, int quiet) {
  if (turn != settling || step >= 45) return;
  BOOL changed = followWindows(nil, NO), writing = NO;
  double now = defi_now();
  for (NSNumber *id in writes) writing = writing || (rings[id] && !writes[id]->seen && now - writes[id]->at < WRITE_FRESH);
  quiet = changed || writing ? 0 : quiet + 1;
  if (quiet >= 2) return;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 33 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ settle(turn, step + 1, quiet); });
}

static void takeDue(void) {
  os_unfair_lock_lock(&dueLock);
  NSIndexSet *windows = due;
  NSDictionary<NSNumber *, Written *> *fresh = dueWrites;
  due = nil;
  dueWrites = nil;
  os_unfair_lock_unlock(&dueLock);
  for (NSNumber *id in fresh) writes[id] = fresh[id];
  __block BOOL raised = NO;
  for (Ring *ring in rings.allValues) raised = raised || (ring->raised == 1 && ring->visible);
  if (raised) [windows enumerateIndexesUsingBlock:^(NSUInteger id, BOOL *stop) {
    CGRect frame;
    if (!liveFrame((uint32_t)id, &frame)) return;
    // A dim above every window goes down the moment another window comes over its own.
    for (Ring *ring in rings.allValues) if (ring->window != id && ring->raised == 1 && ring->framed && overlap(frame, ring->frame)) [ring setRaised:0];
  }];
  if (followWindows(windows, NO) && leftIsDown()) dragMoves = YES;
}

static void later(uint32_t window, Written *write) {
  if (!window) return;
  os_unfair_lock_lock(&dueLock);
  BOOL first = !due;
  if (first) { due = [NSMutableIndexSet new]; dueWrites = [NSMutableDictionary new]; }
  [due addIndex:window];
  if (write) dueWrites[@(window)] = write;
  os_unfair_lock_unlock(&dueLock);
  if (first) dispatch_async(dispatch_get_main_queue(), ^{ takeDue(); });
}

void defi_borders_follow(uint32_t window) { later(window, nil); }

void defi_borders_wrote(uint32_t window, CGPoint from, CGPoint to, BOOL readBack) {
  Written *w = [Written new];
  w->from = from;
  w->to = to;
  w->readBack = readBack;
  w->at = defi_now();
  later(window, w);
}

void defi_borders_press(NSEventType type) {
  double now = defi_now();
  if (type == NSEventTypeLeftMouseDown) { dragMoves = NO; dragAt = -INFINITY; return; }
  // Selecting text moves no window: a drag that moved none yet is looked at less often.
  if (type == NSEventTypeLeftMouseDragged && !dragMoves && now - dragAt < SPLIT) return;
  dragAt = now;
  if (followWindows(nil, NO)) dragMoves = YES;
  if (type == NSEventTypeLeftMouseUp) dispatch_async(dispatch_get_main_queue(), ^{ drawLatest(NO); });
}

static void hideClosing(NSNumber *id) {
  // shortcut: a window wrongly reported closed gets its ring back only with the next plan after 1 s; track destroyed
  // elements if one ever stays.
  closingUntil[id] = @(defi_now() + 1);
  Ring *ring = rings[id];
  if (!ring || !ring->visible) return;
  [ring hide];
  // The next plan draws it again even if nothing else changed.
  drawn = nil;
  [CATransaction flush];
}

void defi_borders_closing(uint32_t window) {
  if (window) dispatch_async(dispatch_get_main_queue(), ^{ hideClosing(@(window)); });
}

static BOOL isMinimized(uint32_t window) {
  static void *(*query)(int32_t, CFArrayRef, uint32_t), *(*result)(void *);
  static bool (*advance)(void *);
  static uint64_t (*tags)(void *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    query = defi_skylight("SLSWindowQueryWindows", NULL);
    result = defi_skylight("SLSWindowQueryResultCopyWindows", NULL);
    advance = defi_skylight("SLSWindowIteratorAdvance", NULL);
    tags = defi_skylight("SLSWindowIteratorGetTags", NULL);
  });
  if (!query || !result || !advance || !tags) return NO;
  void *asked = query(defi_connection(), (__bridge CFArrayRef)@[@(window)], 0), *rows = asked ? result(asked) : NULL;
  BOOL minimized = rows && advance(rows) && tags(rows) & (1ull << 60);
  if (rows) CFRelease(rows);
  if (asked) CFRelease(asked);
  return minimized;
}

/// A minimizing window's ring goes with it into the Dock: Accessibility reports it only once it has landed there.
void defi_borders_animates(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    for (NSNumber *id in rings.allKeys) if (rings[id]->visible && isMinimized(id.unsignedIntValue)) hideClosing(id);
  });
}

#pragma mark The stack of windows

static uint64_t asked;
static void (^waitingRead)(void);

static void appendRow(NSMutableString *out, NSDictionary *w) {
  CGRect f;
  CFDictionaryRef bounds = (__bridge CFDictionaryRef)w[(id)kCGWindowBounds];
  if (!bounds || !CGRectMakeWithDictionaryRepresentation(bounds, &f)) return;
  char row[64];
  snprintf(row, sizeof row, "\x1e%u\x1f%d\x1f%d\x1f", [w[(id)kCGWindowNumber] unsignedIntValue], [w[(id)kCGWindowOwnerPID] intValue], [w[(id)kCGWindowLayer] intValue]);
  [out appendString:@(row)];
  [out appendString:defi_frame(f)];
}

/// `borders-stack`: the request, then a row for each window on screen from front to back: number, process, layer, frame.
/// Without `all`, only `target` and those above it.
void defi_borders_ask(uint64_t request, uint64_t target, uint64_t all) {
  dispatch_async(dispatch_get_main_queue(), ^{
    asked = request;
    for (Ring *ring in rings.allValues) if (ring->visible) [ring each:^(Band *b) { b->restacked = YES; }];
    waitingRead = ^{
      if (asked != request) return;
      // On the main thread: elsewhere this read contends with border geometry inside SkyLight, and stalls both.
      CGWindowListOption which = all ? kCGWindowListOptionOnScreenOnly : kCGWindowListOptionOnScreenAboveWindow | kCGWindowListOptionIncludingWindow;
      NSArray *list = defi_window_list(which | kCGWindowListExcludeDesktopElements, all ? kCGNullWindowID : (CGWindowID)target);
      NSMutableString *out = [NSMutableString stringWithFormat:@"borders-stack\x1f%llu", request];
      for (NSDictionary *w in list) appendRow(out, w);
      defi_post(out);
    };
    // The read waits on WindowServer, which would stall a motion; the hidden rings can wait for its landing.
    if (moving.count) return;
    dispatch_block_t read = waitingRead;
    waitingRead = nil;
    read();
  });
}

/// What stands over the focused window, and the windows whose dim may rise above the others.
void defi_borders_stack(uint64_t request, uint64_t target, uint64_t level, uint64_t upper, const uint64_t *ids, size_t count) {
  NSMutableSet *raised = [NSMutableSet new];
  for (size_t i = 0; i < count; i++) [raised addObject:@((uint32_t)ids[i])];
  dispatch_async(dispatch_get_main_queue(), ^{
    // A list the brain already had answers without an `ask`.
    if (request < asked || target != active) return;
    asked = request;
    stackTarget = (uint32_t)target;
    stackLevel = (NSInteger)level;
    stackUpper = (NSInteger)upper;
    if (rings[@(active)]) stackActive(rings[@(active)], active);
    for (NSNumber *id in rings) [rings[id] setRaised:[raised containsObject:id]];
  });
}

/// Lights the rings waiting for the focused window to be in front with the keyboard.
void defi_borders_reveal(uint64_t window) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (suppressed || window != active) return;
    cleared = active;
    commit();
    light();
    updateStatus();
  });
}

/// Flashes the ring's sides: a resize hit a limit. Opacity only, so Reduce Motion keeps it.
void defi_borders_pulse(uint64_t window) {
  dispatch_async(dispatch_get_main_queue(), ^{ pulseWindow = (uint32_t)window; pulseAt = defi_now(); pulse(); });
}

/// These windows were just raised, over their dims too.
void defi_borders_raised(const uint64_t *ids, size_t count) {
  NSMutableArray *all = [NSMutableArray new];
  for (size_t i = 0; i < count; i++) [all addObject:@((uint32_t)ids[i])];
  dispatch_async(dispatch_get_main_queue(), ^{
    for (NSNumber *id in all) { Ring *ring = rings[id]; if (ring && ring->visible && ring->shade && ring->shade->ordered) [ring->shade order]; }
  });
}

#pragma mark What the brain sends

static void hideAll(void) {
  // Kept as a pool: making the panels again stalled the Overview and workspace motions.
  for (Ring *ring in rings.allValues) [ring hide];
  active = stackTarget = cleared = 0;
  drawn = latest = nil;
  updateStatus();
}

/// Watches the grant while rings show: revoked, focus changes stop arriving and the dims would stay on whatever windows
/// they covered. `borders-trust` says it changed.
static void watchTrust(BOOL on) {
  static NSTimer *timer;
  static id hint;
  static BOOL trusted = YES;
  if (on == (timer != nil)) return;
  NSNotificationCenter *center = NSDistributedNotificationCenter.defaultCenter;
  if (!on) {
    [timer invalidate];
    timer = nil;
    [center removeObserver:hint];
    // The rings of a revoked grant are off already: only a look brings them back.
    if (!trusted) watchTrust(YES);
    return;
  }
  timer = [NSTimer timerWithTimeInterval:30 repeats:YES block:^(NSTimer *t) {
    BOOL now = AXIsProcessTrusted();
    if (now == trusted) return;
    trusted = now;
    defi_post([NSString stringWithFormat:@"borders-trust\x1f%d", now]);
  }];
  timer.tolerance = 1;
  [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
  // Undocumented, and it can come before the grant changes: it only brings the look forward.
  hint = [center addObserverForName:@"com.apple.accessibility.api" object:nil queue:NSOperationQueue.mainQueue
                         usingBlock:^(NSNotification *n) { timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:1]; }];
}

/// `borders-contrast` now and at each change: whether the Mac asks for more contrast. Returns Defi's own process.
uint64_t defi_borders_start(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    rings = [NSMutableDictionary new];
    spares = [NSMutableArray new];
    writes = [NSMutableDictionary new];
    closingUntil = [NSMutableDictionary new];
    movingOn = [NSMutableDictionary new];
    departures = [NSMutableDictionary new];
    corners = [NSMutableDictionary new];
    moving = hiddenNow = suspended = [NSSet new];
    dispatch_block_t post = ^{ defi_post([NSString stringWithFormat:@"borders-contrast\x1f%d", NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast]); };
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil
                                                                 queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { post(); }];
    post();
  });
  return (uint64_t)getpid();
}

/// A plan: the focused window, options, the ring's width, then for each window its number and its frame, ring colour and
/// dim. Without READY only the focus moves now; the rest waits for `defi_borders_ready` or a landing.
void defi_borders_show(uint64_t focused, uint64_t options, double width, const uint64_t *ids, size_t count, const double *numbers, size_t length) {
  Plan *p = [Plan new];
  p->active = (uint32_t)focused;
  p->options = (int)options;
  p->width = width;
  NSMutableDictionary *rows = [NSMutableDictionary dictionaryWithCapacity:count];
  for (size_t i = 0; i < count && i * 6 + 5 < length; i++) {
    const double *n = numbers + i * 6;
    Row *row = [Row new];
    row->frame = CGRectMake(n[0], n[1], n[2], n[3]);
    row->ring = (uint32_t)n[4];
    row->dim = (float)n[5];
    rows[@((uint32_t)ids[i])] = row;
  }
  p->rows = rows;
  dispatch_async(dispatch_get_main_queue(), ^{
    animated = p->options & FADES;
    watchTrust(p->options & DRAWS);
    if (suppressed) return;
    latest = p;
    choose(p);
    if (p->options & READY && !leftIsDown()) draw(p); else followWindows(nil, NO);
    updateStatus();
  });
}

/// The writes of the last plan are done.
void defi_borders_ready(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!latest) return;
    latest->options |= READY;
    drawLatest(NO);
  });
}

void defi_borders_clear(void) { dispatch_async(dispatch_get_main_queue(), ^{ hideAll(); }); }

/// Hides every ring for as long as the Overview shows.
void defi_borders_suppress(uint64_t on) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (suppressed == (on != 0)) return;
    suppressed = on != 0;
    if (suppressed) hideAll();
  });
}

static void spaceSettled(void) {
  for (Ring *ring in rings.allValues) [ring spaceSettled];
  if (suspended.count || !spaceObserver) return;
  [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:spaceObserver];
  spaceObserver = nil;
}

/// The windows of displays showing a fullscreen Space. Their panels stay on the desktop Space and slide back with it;
/// only their ordering waits.
void defi_borders_suspend(const uint64_t *ids, size_t count) {
  NSMutableSet *next = [NSMutableSet new];
  for (size_t i = 0; i < count; i++) [next addObject:@((uint32_t)ids[i])];
  dispatch_async(dispatch_get_main_queue(), ^{
    if ([next isEqual:suspended]) return;
    BOOL released = NO, desktop = YES;
    // Before lifting suspension, whose pending order could join the fullscreen Space.
    for (NSNumber *id in suspended) {
      if ([next containsObject:id] || !rings[id]) continue;
      released = YES;
      desktop = desktop && rings[id].onActiveSpace;
    }
    suspended = next;
    for (NSNumber *id in rings) [rings[id] setSuspended:[next containsObject:id]];
    if (next.count && !spaceObserver) {
      spaceObserver = [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { spaceSettled(); }];
    }
    // The brain sees the desktop return before or after the switch lands: settle once it shows.
    if (released && desktop) spaceSettled();
  });
}

#pragma mark With the motion overlay

void defi_borders_hide(uint32_t display, NSSet<NSNumber *> *windows, BOOL departed, BOOL landed) {
  dispatch_async(dispatch_get_main_queue(), ^{
    BOOL over = departed || landed || !windows.count;
    if (over) {
      // Rings shown again sit on the real frames from their first frame, and a window the motion brought in has none yet.
      followWindows(nil, YES);
      drawLatest(YES);
      [movingOn removeObjectForKey:@(display)];
    } else {
      movingOn[@(display)] = windows;
    }
    for (NSNumber *id in windows) {
      Row *row = latest ? latest->rows[id] : nil;
      if (departed) departures[id] = row ? [NSValue valueWithRect:row->frame] : NSNull.null; else [departures removeObjectForKey:id];
    }
    updateHidden();
    defi_tabs_hide(display, over ? [NSSet new] : windows);
    settling++;
    // A landing settles every ring on real frames, others still moving included.
    if (over) settle(settling, 0, 0);
    if (!moving.count && waitingRead) {
      dispatch_block_t read = waitingRead;
      waitingRead = nil;
      read();
    }
  });
}

void defi_borders_when_shown(uint32_t ring, NSSet<NSNumber *> *windows, void (^answer)(BOOL shown)) {
  dispatch_async(dispatch_get_main_queue(), ^{
    // Suppressed rings never come back on their own: nothing to wait for.
    if (suppressed || !latest) { answer(YES); return; }
    BOOL shown = YES;
    if (ring) {
      Row *row = latest->rows[@(ring)];
      Ring *lit = rings[@(ring)];
      shown = latest->active == ring && row && (!row->ring || (active == ring && lit && lit->visible && !lit->hidden && lit.shownRing > 0));
    }
    for (NSNumber *id in windows) {
      Row *row = latest->rows[id];
      if (row && row->dim > 0 && !isClosing(id)) shown = shown && rings[id].showsDim;
    }
    answer(shown);
  });
}

#pragma mark Lines over parked slivers

static NSMutableArray<NSPanel *> *lines;

/// A black line along both side edges of every display. It never changes with the windows, so it never blinks.
static void drawLines(BOOL on) {
  NSMutableArray<NSValue *> *frames = [NSMutableArray new];
  // Below the menu bar, where parked windows stay. No display ever adjoins a side edge: the staircase leaves displays
  // touching at corners only.
  if (on) for (NSScreen *screen in NSScreen.screens) {
    CGRect f = screen.frame;
    double height = NSMaxY(screen.visibleFrame) - NSMinY(f);
    [frames addObject:[NSValue valueWithRect:NSMakeRect(NSMinX(f), NSMinY(f), 1, height)]];
    [frames addObject:[NSValue valueWithRect:NSMakeRect(NSMaxX(f) - 1, NSMinY(f), 1, height)]];
  }
  if (!lines) lines = [NSMutableArray new];
  while (lines.count < frames.count) {
    // Above parked windows, which their app raises with it, and above the motion overlay, which draws their slivers too.
    // Not a fullscreen auxiliary: a fullscreen Space shows no sliver.
    NSPanel *line = plainPanel(RAISED_DIM + 2, NSWindowSharingReadOnly,
      NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle);
    line.title = @"Defi Edge Line";
    line.opaque = YES;
    line.backgroundColor = NSColor.blackColor;
    [lines addObject:line];
  }
  while (lines.count > frames.count) {
    [lines.lastObject orderOut:nil];
    [lines removeLastObject];
  }
  for (NSUInteger i = 0; i < frames.count; i++) {
    CGRect to = frames[i].rectValue;
    if (!CGRectEqualToRect(lines[i].frame, to)) [lines[i] setFrame:to display:NO];
    if (lines[i].visible) continue;
    [lines[i] orderFrontRegardless];
    defi_ring_clear_event_shape(lines[i]);
  }
}

void defi_borders_edges(uint64_t on) {
  dispatch_async(dispatch_get_main_queue(), ^{
    static BOOL wanted;
    static id observer;
    if (wanted == (on != 0)) return;
    wanted = on != 0;
    if (!observer) observer = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil
      queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { if (wanted) drawLines(YES); }];
    drawLines(wanted);
  });
}

void defi_add_ring_surfaces(NSMutableIndexSet *windows) {
  void (^add)(NSPanel *) = ^(NSPanel *p) { if (p.windowNumber > 0) [windows addIndex:(NSUInteger)p.windowNumber]; };
  for (Ring *ring in [rings.allValues arrayByAddingObjectsFromArray:spares ?: @[]]) [ring each:^(Band *b) { add(b->panel); }];
  for (NSPanel *line in lines) add(line);
}

#pragma mark For status and the audit

/// Visible rings, rings made, the focused one's opacity, pixels of their surfaces, and moves followed.
void defi_borders_status(double *out, size_t count) {
  os_unfair_lock_lock(&statusLock);
  Status s = status;
  os_unfair_lock_unlock(&statusLock);
  memcpy(out, &s, MIN(count * sizeof(double), sizeof s));
}

/// A row for each edge on screen: its window, where it should be around that window, and where WindowServer has it.
uint64_t defi_borders_audit(void) {
  NSMutableArray *rows = [NSMutableArray new];
  defi_on_main(^{
    for (NSNumber *id in rings) {
      Ring *ring = rings[id];
      CGRect window, edge;
      if (!ring->visible || !ring->ringed || ring->width <= 0 || !serverBounds(id.unsignedIntValue, &window)) continue;
      double out = ring->options & OUTSIDE ? ring->width : 0;
      Piece pieces[EDGES];
      piecesOf(CGRectInset(window, -out, -out), ring->width, ring->corner + out, pieces);
      for (int i = 0; i < EDGES; i++) {
        if (!pieces[i].there || !ring->edges[i]->placed || !serverBounds((uint32_t)ring->edges[i]->panel.windowNumber, &edge)) continue;
        [rows addObject:[@[id.stringValue, defi_frame(pieces[i].frame), defi_frame(edge)] componentsJoinedByString:FIELD]];
      }
    }
  });
  return defi_answer([rows componentsJoinedByString:ROW]);
}
