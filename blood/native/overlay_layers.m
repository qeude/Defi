// What a window looks like on the overlay, and the springs that move it.
#import "overlay_cards.h"

Look defi_look = {{800, 0.9}};
NSSet<NSNumber *> *defi_look_floating, *defi_look_others;
NSDictionary<NSNumber *, OverlayRail *> *defi_look_rails;

@implementation OverlayCard
@end
@implementation OverlayRoot
@end
@implementation OverlayRail
@end
@implementation OverlayProxy
@end

BOOL defi_layer_shows(CGRect frame, CGRect bounds) {
  CGRect seen = CGRectIntersection(frame, bounds);
  return seen.size.width > 4 && seen.size.height > 4;
}

CGRect defi_overlay_local(CGRect f, CGRect area) {
  return CGRectMake(f.origin.x - area.origin.x, area.origin.y + area.size.height - f.origin.y - f.size.height, f.size.width, f.size.height);
}

CGRect defi_drawn_frame(CALayer *layer) { return (layer.presentationLayer ?: layer).frame; }

static CGPoint middle(CGRect f) { return CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f)); }

#pragma mark Springs

/// Fraction of the travel still ahead `at` seconds after a launch at `velocity`, a fraction of the travel per second as
/// CASpringAnimation takes it; negative past it.
double defi_spring_remaining(double stiffness, double ratio, double at, double velocity) {
  double omega = sqrt(stiffness), decay = exp(-ratio * omega * at);
  if (ratio >= 1) return (1 + (omega - velocity) * at) * decay;
  double damped = omega * sqrt(1 - ratio * ratio);
  return decay * (cos(damped * at) + (ratio * omega - velocity) / damped * sin(damped * at));
}

double defi_spring_rate(double stiffness, double ratio, double at, double velocity) {
  double omega = sqrt(stiffness), decay = exp(-ratio * omega * at);
  if (ratio >= 1) return (velocity + omega * (omega - velocity) * at) * decay;
  double damped = omega * sqrt(1 - ratio * ratio);
  return decay * (velocity * cos(damped * at) + (ratio * omega * (ratio * omega - velocity) / damped + damped) * sin(damped * at));
}

CASpringAnimation *defi_spring(NSString *key, Spring s) {
  CASpringAnimation *a = [CASpringAnimation animationWithKeyPath:key];
  a.mass = 1; a.stiffness = s.stiffness; a.damping = 2 * s.damping * sqrt(s.stiffness);
  a.duration = a.settlingDuration;
  return a;
}

double defi_visual_stop(double travel, double velocity, double stiffness, double ratio) {
  double duration = defi_spring(@"position", (Spring){stiffness, ratio}).duration;
  int step = (int)ceil(duration * 240) - 1;
  while (step >= 0 && fabs(defi_spring_remaining(stiffness, ratio, step / 240.0, velocity)) * travel < 2) step--;
  return MIN(MAX((step + 1) / 240.0, 0.12), duration);
}

CAFrameRateRange defi_frame_rates(double rate) {
  float top = (float)MAX(rate, 1);
  return CAFrameRateRangeMake(MIN(80, top), top, top);
}

static double rateOf(CALayer *layer) {
  // Stops at the overlay's root: the layers above it are AppKit's, off this thread.
  for (CALayer *l = layer; l; l = l.superlayer) if ([l isKindOfClass:OverlayRoot.class]) return ((OverlayRoot *)l)->rate;
  return 120;
}

void defi_start(CAAnimation *animation, CALayer *layer, NSString *key, double at) {
  animation.preferredFrameRateRange = defi_frame_rates(rateOf(layer));
  animation.beginTime = [layer convertTime:at ?: CACurrentMediaTime() fromLayer:nil];
  animation.fillMode = kCAFillModeBackwards;
  [layer addAnimation:animation forKey:key];
}

void defi_quiet(void) {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
}

void defi_commit(void) {
  double start = CACurrentMediaTime();
  DEFI_CAUSE("commit", [CATransaction commit]; [CATransaction flush]);
  int ms = (int)((CACurrentMediaTime() - start) * 1000);
  if (ms > 2) os_log(defi_overlay_log(), "slow-commit ms=%d", ms);
}

void defi_fade(CALayer *layer, NSString *key, double from, double to, double duration, CAMediaTimingFunctionName timing, double at) {
  CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
  a.fromValue = @(from); a.toValue = @(to); a.duration = duration;
  if (timing) a.timingFunction = [CAMediaTimingFunction functionWithName:timing];
  defi_start(a, layer, key, at);
}

/// A new window grows in at its place, with Niri's open curve. The fade is shorter: a longer one blends it with the
/// neighbour sliding out beneath.
void defi_open(CALayer *layer, double at) {
  CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
  grow.fromValue = @0.9; grow.toValue = @1; grow.duration = 0.2;
  grow.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.16 :1 :0.3 :1];
  defi_start(grow, layer, @"transform.scale", at);
  defi_fade(layer, @"opacity", 0, 1, 0.1, kCAMediaTimingFunctionEaseOut, at);
}

#pragma mark Moving

/// The absolute motion and everything stacked on it; a gesture keeps the drift across its axis.
void defi_drop_position(CALayer *layer, BOOL keepsDrift) {
  for (NSString *key in layer.animationKeys) {
    if ([key isEqual:@"position"] || [key hasPrefix:@"retarget."] || (!keepsDrift && [key isEqual:@"drift"])) [layer removeAnimationForKey:key];
  }
}

/// A velocity projected on its travel, as CASpringAnimation takes it.
static double launch(double vx, double vy, double dx, double dy, double omega) {
  double squared = dx * dx + dy * dy;
  return squared > 1 ? MIN(MAX((vx * dx + vy * dy) / squared, -omega), omega) : 0;
}

static double spring(CALayer *layer, NSString *key, NSValue *from, NSValue *to, double velocity, Spring s, double at) {
  CASpringAnimation *a = defi_spring(key, s);
  a.fromValue = from; a.toValue = to;
  a.initialVelocity = velocity;
  a.duration = a.settlingDuration;
  defi_start(a, layer, key, at);
  return velocity;
}

Launch defi_move(CALayer *layer, CGRect from, CGRect to, CGPoint velocity, CGSize sizeVelocity, Spring s, double at) {
  Launch out = {0};
  layer.frame = to;
  defi_drop_position(layer, NO);
  // A still layer gets no spring: a part animated in place under its moving window made the compositor redraw the whole
  // tree each frame, about three dropped frames per motion.
  double omega = sqrt(s.stiffness);
  CGPoint start = middle(from), end = middle(to);
  if (!CGPointEqualToPoint(start, end)) {
    out.position = spring(layer, @"position", @(start), @(end), launch(velocity.x, velocity.y, end.x - start.x, end.y - start.y, omega), s, at);
  }
  // An unchanged size is not animated: the compositor then only moves the layer.
  if (CGSizeEqualToSize(from.size, to.size)) [layer removeAnimationForKey:@"bounds.size"];
  else {
    double speed = launch(sizeVelocity.width, sizeVelocity.height, to.size.width - from.size.width, to.size.height - from.size.height, omega);
    out.size = spring(layer, @"bounds.size", @(from.size), @(to.size), speed, s, at);
  }
  return out;
}

static void add(CALayer *layer, NSString *key, CGPoint offset, double velocity) {
  CASpringAnimation *a = defi_spring(@"position", defi_look.spring);
  a.additive = YES;
  a.fromValue = @(offset); a.toValue = @(CGPointZero);
  a.initialVelocity = velocity;
  a.duration = a.settlingDuration;
  defi_start(a, layer, key, 0);
}

void defi_retarget(CALayer *layer, CGRect to, double shift) {
  static uint64_t count;
  CALayer *shown = layer.presentationLayer ?: layer;
  CGPoint start = layer.position;
  // A layout's own motion runs from absolute values: it goes on from where it shows.
  if ([layer animationForKey:@"position"]) {
    start = shown.position;
    defi_drop_position(layer, NO);
  }
  CGSize size = shown.bounds.size;
  [layer removeAnimationForKey:@"bounds.size"];
  layer.frame = to;
  CGPoint offset = CGPointMake(start.x + shift - layer.position.x, start.y - layer.position.y);
  if (hypot(offset.x, offset.y) >= 0.5) add(layer, [NSString stringWithFormat:@"retarget.%llu", ++count], offset, 0);
  if (!CGSizeEqualToSize(size, to.size)) spring(layer, @"bounds.size", @(size), @(to.size), 0, defi_look.spring, 0);
}

void defi_drift(CALayer *layer, CGPoint offset, CGPoint velocity) {
  if (hypot(offset.x, offset.y) >= 1) add(layer, @"drift", offset, launch(velocity.x, velocity.y, -offset.x, -offset.y, sqrt(defi_look.spring.stiffness)));
}

void defi_glide(CALayer *layer, CGRect from, CGRect to, double duration, CAMediaTimingFunctionName timing) {
  layer.frame = to;
  if (CGRectEqualToRect(from, to)) return;
  defi_drop_position(layer, NO);
  [layer removeAnimationForKey:@"bounds.size"];
  void (^glide)(NSString *, NSValue *, NSValue *) = ^(NSString *key, NSValue *start, NSValue *end) {
    if ([start isEqualToValue:end]) return;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:key];
    a.fromValue = start; a.toValue = end; a.duration = duration;
    a.timingFunction = [CAMediaTimingFunction functionWithName:timing];
    defi_start(a, layer, key, 0);
  };
  glide(@"position", @(middle(from)), @(middle(to)));
  glide(@"bounds.size", @(from.size), @(to.size));
}

#pragma mark Colours

CGColorRef defi_srgb(uint32_t argb, double alpha) {
  return CGColorCreateSRGB((argb >> 16 & 255) / 255.0, (argb >> 8 & 255) / 255.0, (argb & 255) / 255.0, alpha < 0 ? (argb >> 24) / 255.0 : alpha);
}

/// The ring a window wears at rest; NO for none.
static BOOL ringColor(BOOL selected, BOOL floating, uint32_t *color) {
  Ring r = defi_look.ring;
  if (!r.enabled || r.width <= 0) return NO;
  if (selected) {
    *color = floating ? r.floating : r.active;
    if (*color >> 24) return YES;
    if (floating) return NO;
  }
  *color = r.inactive;
  return r.inactiveShown && r.inactive >> 24;
}

CGColorRef defi_accent(void) {
  uint32_t color;
  return ringColor(YES, NO, &color) ? defi_srgb(color, 1) : CGColorRetain(NSColor.controlAccentColor.CGColor);
}

#pragma mark Cards

static const double PAD = 36, CORNER = 12;

/// A blurred rounded rectangle, nine-sliced over each window. A live layer shadow cost the compositor a blur per window
/// and per frame, enough to miss 120 Hz on a 5K display.
static id shadowImage(void) {
  static id image;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    double side = 2 * (PAD + CORNER) + 2, scale = 2;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, side * scale, side * scale, 8, 0, space, (uint32_t)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextScaleCTM(c, scale, scale);
    // The shape sits outside the canvas: only its shadow lands inside.
    CGColorRef dark = CGColorCreateGenericGray(0, 0.45), black = CGColorCreateGenericGray(0, 1);
    CGContextSetShadowWithColor(c, CGSizeMake(1000 * scale, 0), 28, dark);
    CGPathRef path = CGPathCreateWithRoundedRect(CGRectMake(PAD - 1000, PAD, side - 2 * PAD, side - 2 * PAD), CORNER, CORNER, NULL);
    CGContextAddPath(c, path);
    CGContextSetFillColorWithColor(c, black);
    CGContextFillPath(c);
    CGPathRelease(path); CGColorRelease(dark); CGColorRelease(black);
    image = CFBridgingRelease(CGBitmapContextCreateImage(c));
    CGContextRelease(c);
  });
  return image;
}

OverlayCard *defi_card(void) {
  OverlayCard *card = [OverlayCard new];
  card->radius = CORNER;
  for (Part p = 0; p < CARD; p++) {
    card->part[p] = [CALayer new];
    [card addSublayer:card->part[p]];
  }
  CALayer *shadow = card->part[SHADOW], *icon = card->part[ICON], *dim = card->part[DIM];
  double side = 2 * (PAD + CORNER) + 2, edge = (PAD + CORNER) / side;
  shadow.contents = shadowImage(); shadow.contentsScale = 2; shadow.contentsCenter = CGRectMake(edge, edge, 2 / side, 2 / side); shadow.opacity = RESTING_SHADOW;
  for (Part p = CONTENT; p <= FRESH; p++) {
    // Never scaled: a smaller frame crops it like the real window, a larger one shows the edge colour beyond it.
    card->part[p].contentsGravity = kCAGravityTopLeft;
    card->part[p].cornerCurve = kCACornerCurveContinuous;
  }
  // Takes the redrawn picture of a resized window over the old one, while its frame still springs.
  card->part[FRESH].masksToBounds = YES; card->part[FRESH].opacity = 0; card->part[FRESH].hidden = YES;
  icon.contentsGravity = kCAGravityResizeAspect;
  icon.shadowColor = CGColorGetConstantColor(kCGColorBlack); icon.shadowOpacity = 0.4; icon.shadowRadius = 10; icon.shadowOffset = CGSizeMake(0, -3);
  // The native dim of unfocused windows, drawn here while the overlay stands in for them.
  dim.backgroundColor = CGColorGetConstantColor(kCGColorBlack); dim.opacity = 0; dim.cornerCurve = kCACornerCurveContinuous;
  card->part[BORDER].cornerCurve = kCACornerCurveContinuous;
  return card;
}

BOOL defi_part_frame(OverlayCard *card, Part part, CGSize size, CGRect *out) {
  double outset;
  if (!card->part[part]) return NO;
  switch (part) {
    // It falls 6 pt below the window, like the system's.
    case SHADOW: *out = CGRectMake(-PAD, -PAD - 6, size.width + 2 * PAD, size.height + 2 * PAD); return YES;
    case ICON: *out = CGRectMake(size.width / 2 - 32, size.height / 2 - 32, 64, 64); return YES;
    case TABS: *out = defi_tab_rail_frame(card->tabs, size.height); return YES;
    // The native ring exactly: outside, it starts at the window's edge.
    case BORDER:
      outset = defi_look.ring.outside ? card->part[BORDER].borderWidth : 0;
      *out = CGRectMake(-outset, -outset, size.width + 2 * outset, size.height + 2 * outset);
      return YES;
    default: *out = CGRectMake(0, 0, size.width, size.height); return YES;
  }
}

void defi_place_parts(OverlayCard *card, CGSize size) {
  CGRect frame;
  for (Part p = 0; p < PARTS; p++) if (defi_part_frame(card, p, size, &frame)) card->part[p].frame = frame;
}

void defi_move_parts(OverlayCard *card, CGSize from, CGSize to, CGSize velocity, Spring s, double at) {
  CGRect start, end;
  for (Part p = 0; p < PARTS; p++) {
    if (!defi_part_frame(card, p, from, &start) || !defi_part_frame(card, p, to, &end)) continue;
    CGPoint speed = CGPointMake(p == TABS ? 0 : velocity.width / 2, velocity.height / 2);
    defi_move(card->part[p], start, end, speed, p == ICON || p == TABS ? CGSizeZero : velocity, s, at);
  }
}

/// Only an opaque picture in a frame larger than it needs a fill: under one that covers it, it is a second full pass the
/// compositor blends for nothing.
CGColorRef defi_edge_fill(WindowPicture *picture, const CGSize *drawn, CGSize size) {
  CGSize shown = drawn ? *drawn : picture->size;
  return (shown.width + 0.5 < size.width || shown.height + 0.5 < size.height) && picture.opaque ? picture.edge : NULL;
}

BOOL defi_drawn_size(CALayer *content, CGSize *out) {
  id image = content.contents;
  if (!image || CFGetTypeID((__bridge CFTypeRef)image) != CGImageGetTypeID() || content.contentsScale <= 0) return NO;
  *out = CGSizeMake(CGImageGetWidth((__bridge CGImageRef)image) / content.contentsScale, CGImageGetHeight((__bridge CGImageRef)image) / content.contentsScale);
  return YES;
}

static BOOL larger(CGSize a, CGSize b) { return a.width > b.width + 0.5 || a.height > b.height + 0.5; }
static CGSize covering(CGSize a, CGSize b) { return CGSizeMake(MAX(a.width, b.width), MAX(a.height, b.height)); }

/// The content is clipped whenever the picture is larger than either end of the motion, or came with square corners.
BOOL defi_picture_overflows(WindowPicture *p, CGSize from, CGSize to) { return p->composited || larger(p->size, to) || larger(p->size, from); }

static void setContents(CALayer *layer, id contents) { if (layer.contents != contents) layer.contents = contents; }

int defi_style(OverlayCard *card, OverlayProxy *w, BOOL selected, float dimFrom, BOOL leaves, WindowPicture *picture) {
  CALayer *const *part = card->part, *fresh = part[FRESH], *content = part[CONTENT], *dim = part[DIM], *border = part[BORDER], *tabs = part[TABS];
  fresh.hidden = YES; fresh.opacity = 0; fresh.contents = nil; fresh.backgroundColor = NULL;
  if (w->card) {
    if (!part[CARD]) [card addSublayer:card->part[CARD] = [CALayer new]];
    setContents(part[CARD], w->card);
    // It draws its own selection, and its panel has no shadow.
    for (Part p = 0; p < CARD; p++) part[p].hidden = YES;
    return 1;
  }
  if (part[CARD]) {
    [part[CARD] removeFromSuperlayer];
    card->part[CARD] = nil;
    for (Part p = CONTENT; p <= DIM; p++) if (p != FRESH) part[p].hidden = NO;
  }
  OverlayRail *rail = defi_look_rails[@(w->id)];
  tabs.hidden = !rail;
  if (rail) {
    card->tabs = rail->pids.count;
    tabs.bounds = (CGRect){CGPointZero, defi_tab_rail_frame(card->tabs, w->to.size.height).size};
    NSMutableArray *icons = [NSMutableArray new];
    for (NSNumber *pid in rail->pids) [icons addObject:defi_app_icon(pid.intValue, NO) ?: NSNull.null];
    defi_tab_rail_draw(tabs, icons, nil, rail->selected, selected, -1);
  }
  // A transparent picture has no shadow of its own: the filled card behind it would darken what lies behind the window.
  part[SHADOW].hidden = picture && !picture.opaque;
  // Any picture reads as the window. An icon over an old or reduced one popped at every workspace switch, then faded.
  BOOL badged = !w->unmanaged && w->app.length && !picture;
  card->radius = defi_corner_radius((uint32_t)w->id);
  content.cornerRadius = fresh.cornerRadius = dim.cornerRadius = card->radius;
  setContents(content, picture ? picture->contents : nil);
  content.masksToBounds = picture && defi_picture_overflows(picture, w->from.size, w->to.size);
  content.contentsScale = picture ? picture->scale : 1;
  if (w->unmanaged) content.backgroundColor = NULL;
  else if (picture) content.backgroundColor = defi_edge_fill(picture, NULL, covering(w->from.size, w->to.size));
  else {
    CGColorRef grey = CGColorCreateGenericGray(0.16, 1);
    content.backgroundColor = grey;
    CGColorRelease(grey);
  }
  setContents(part[ICON], badged ? defi_app_icon(w->pid, NO) : nil);
  part[ICON].opacity = 1;
  NSNumber *key = @(w->id);
  if (w->unmanaged) dim.opacity = 0;
  else {
    // Starts as the desktop shows the window, then darkens like the native dim: the card losing focus stays lit while the
    // next one slides in. One leaving the screen keeps its look: darkened on its way out, it left a frame with no lit window.
    BOOL lit = selected || [defi_look_floating containsObject:key] || [defi_look_others containsObject:key];
    float target = leaves ? dimFrom : lit ? 0 : defi_look.ring.dim;
    dim.opacity = target;
    if (target > dimFrom) defi_fade(dim, @"dim", dimFrom, target, DIM_FADE, kCAMediaTimingFunctionEaseInEaseOut, 0);
  }
  uint32_t argb;
  border.hidden = w->unmanaged || !ringColor(selected, [defi_look_floating containsObject:key], &argb);
  if (!border.hidden) {
    CGColorRef color = defi_srgb(argb, -1);
    border.borderColor = color;
    CGColorRelease(color);
    border.borderWidth = defi_look.ring.width;
  }
  border.cornerRadius = card->radius + (defi_look.ring.outside ? border.borderWidth : 0);
  return badged ? 2 : picture ? 1 : 0;
}

/// Dissolves the whole card, its fill included. Animating `contents` alone faded the fill out while the picture was still
/// see-through, and drew the outgoing picture at the scale of the incoming one.
void defi_show_picture(WindowPicture *picture, CALayer *content, double dissolve) {
  defi_quiet();
  if (dissolve > 0) {
    CATransition *fade = [CATransition new];
    fade.type = kCATransitionFade; fade.duration = dissolve;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    defi_start(fade, content, kCATransition, 0);
  }
  content.contents = picture->contents;
  content.contentsScale = picture->scale;
  CGSize shown = (content.presentationLayer ?: content).bounds.size, whole = content.bounds.size;
  content.backgroundColor = defi_edge_fill(picture, NULL, covering(shown, whole));
  // A slot-sized picture arriving while the window still grows is cropped by it.
  if (defi_picture_overflows(picture, shown, whole)) content.masksToBounds = YES;
  [CATransaction commit];
}
