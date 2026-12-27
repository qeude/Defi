// The drawn rows of the Settings pages: the previews, the spacing editor and the header of About.
#import "settings.h"

#pragma mark Drawing

static CGPathRef rounded(CGRect rect, CGFloat radius) {
  radius = MAX(MIN(radius, MIN(rect.size.width, rect.size.height) / 2), 0);
  return (CGPathRef)CFAutorelease(CGPathCreateWithRoundedRect(CGRectStandardize(rect), radius, radius, NULL));
}
static void fillPath(CGContextRef c, CGPathRef path, NSColor *color) {
  CGContextSetFillColorWithColor(c, color.CGColor);
  CGContextAddPath(c, path);
  CGContextFillPath(c);
}
static void fillRound(CGContextRef c, CGRect rect, CGFloat radius, NSColor *color) { fillPath(c, rounded(rect, radius), color); }
static void fillRect(CGContextRef c, CGRect rect, NSColor *color) {
  CGContextSetFillColorWithColor(c, color.CGColor);
  CGContextFillRect(c, rect);
}
static void fillOval(CGContextRef c, CGRect rect, NSColor *color) {
  CGContextSetFillColorWithColor(c, color.CGColor);
  CGContextFillEllipseInRect(c, rect);
}
static void strokeRound(CGContextRef c, CGRect rect, CGFloat radius, NSColor *color, CGFloat width) {
  CGContextSetStrokeColorWithColor(c, color.CGColor);
  CGContextSetLineWidth(c, width);
  CGContextAddPath(c, rounded(rect, radius));
  CGContextStrokePath(c);
}
static NSColor *white(CGFloat alpha) { return defi_rgb(0xffffff, alpha); }
static NSColor *black(CGFloat alpha) { return defi_rgb(0, alpha); }

static void blendColors(CGContextRef c, NSArray<NSColor *> *colors, CGPoint from, CGPoint to, CGFloat radius) {
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  NSMutableArray *all = [NSMutableArray new];
  for (NSColor *color in colors) [all addObject:(__bridge id)color.CGColor];
  CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)all, NULL);
  if (radius > 0) CGContextDrawRadialGradient(c, gradient, from, 0, from, radius, 0);
  else CGContextDrawLinearGradient(c, gradient, from, to, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
  CGGradientRelease(gradient);
  CGColorSpaceRelease(space);
}

/// Defi's wallpaper: navy lit by the icon's blue. Reading the user's own could ask for access.
@interface StageView : DefiFlipped
@end
@implementation StageView
- (NSViewLayerContentsRedrawPolicy)layerContentsRedrawPolicy { return NSViewLayerContentsRedrawDuringViewResize; }
- (void)drawRect:(NSRect)dirty {
  CGContextRef c = NSGraphicsContext.currentContext.CGContext;
  CGSize s = self.bounds.size;
  blendColors(c, @[defi_rgb(0x0A1024, 1), defi_rgb(0x0C1A3D, 1), defi_rgb(0x0B0A16, 1)], CGPointZero, CGPointMake(s.width, s.height), 0);
  blendColors(c, @[defi_rgb(0x1D4FD8, 0.8), defi_rgb(0x1D4FD8, 0)], CGPointMake(s.width * 0.15, s.height * 1.05), CGPointZero, 340);
  blendColors(c, @[defi_rgb(0x2B6DF2, 0.7), defi_rgb(0x2B6DF2, 0)], CGPointMake(s.width * 0.9, 0), CGPointZero, 300);
  blendColors(c, @[defi_rgb(0x54AFFF, 0.35), defi_rgb(0x54AFFF, 0)], CGPointMake(s.width * 0.62, s.height * 0.62), CGPointZero, 220);
}
@end

/// A dark app window, the same in every preview. A `dot` of 0 follows its height.
static void drawWindow(CGContextRef c, CGRect rect, CGFloat radius, NSColor *tint, BOOL shadow, CGFloat dot) {
  if (rect.size.width <= 0 || rect.size.height <= 0) return;
  CGPathRef shape = rounded(rect, radius);
  CGContextSaveGState(c);
  if (shadow) {
    CGContextSaveGState(c);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -4), 20, black(0.45).CGColor);
    fillPath(c, shape, defi_rgb(0x1E1F24, 1));
    CGContextRestoreGState(c);
  } else fillPath(c, shape, defi_rgb(0x1E1F24, 1));
  CGContextAddPath(c, shape);
  CGContextClip(c);
  CGFloat x = rect.origin.x, y = rect.origin.y, side = rect.size.width * 0.26;
  fillRect(c, CGRectMake(x, y, side, rect.size.height), white(0.05));
  if (dot <= 0) dot = MIN(7, rect.size.height / 14);
  const uint32_t lights[] = {0xFF5F57, 0xFEBC2E, 0x28C840};
  for (int i = 0; i < 3; i++) fillOval(c, CGRectMake(x + dot * 1.3 + i * dot * 1.45, y + dot * 1.3, dot, dot), defi_rgb(lights[i], 1));
  CGFloat top = y + dot * 4, bottom = CGRectGetMaxY(rect);
  for (int i = 0; i < 4; i++) {
    CGRect item = CGRectMake(x + dot * 1.3, top + i * dot * 1.9, side - dot * 2.6, dot * 0.8);
    if (CGRectGetMaxY(item) >= bottom - dot) break;
    fillRound(c, item, dot * 0.4, white(i ? 0.1 : 0.22));
  }
  CGRect content = CGRectMake(x + side + dot * 1.4, top, rect.size.width - side - dot * 2.8, bottom - top - dot);
  CGRect hero = CGRectMake(content.origin.x, top, content.size.width, MIN(dot * 6, content.size.height * 0.4));
  if (hero.size.width > 0 && hero.size.height > 0) fillRound(c, hero, dot * 0.8, [tint colorWithAlphaComponent:0.4]);
  for (int i = 0; i < 3 && content.size.width > 0; i++) {
    CGRect bar = CGRectMake(content.origin.x, CGRectGetMaxY(hero) + dot * 1.4 + i * dot * 1.5, content.size.width * (i == 2 ? 0.55 : 0.9), dot * 0.7);
    if (CGRectGetMaxY(bar) >= CGRectGetMaxY(content)) break;
    fillRound(c, bar, dot * 0.35, white(0.1));
  }
  CGContextRestoreGState(c);
}

static void drawScreen(CGContextRef c, CGRect display, CGFloat radius, CGFloat bezel, CGFloat inner) {
  fillRound(c, display, radius, defi_rgb(0x0D0E12, 1));
  CGRect screen = CGRectInset(display, bezel, bezel);
  CGContextAddPath(c, rounded(screen, inner));
  CGContextClip(c);
  blendColors(c, @[defi_rgb(0x14295F, 1), defi_rgb(0x0B1330, 1)], screen.origin, CGPointMake(CGRectGetMaxX(screen), CGRectGetMaxY(screen)), 0);
}

static double smooth(double x) { return x * x * (3 - 2 * x); }
static double within(double x, double low, double high) { return MIN(MAX(x, low), high); }
static double window(double phase, double from, double to) { return within((phase - from) / (to - from), 0, 1); }

/// How far a spring without bounce got after `t` seconds.
static double settled(double t, double duration) {
  double w = 2 * M_PI / duration * t;
  return w > 14 ? 1 : 1 - (1 + w) * exp(-w);
}

#pragma mark Stages

enum { MOST = 96 };
typedef struct { double at[MOST]; int count; } Values;
static void push(Values *v, double value) { if (v->count < MOST) v->at[v->count++] = value; }
static void pushRect(Values *v, NSDictionary *rect) { for (NSString *key in @[@"x", @"y", @"width", @"height"]) push(v, defi_number_of(rect, key)); }
static void pushColor(Values *v, NSString *text) {
  NSColor *color = defi_color_hex(text);
  push(v, color.redComponent); push(v, color.greenComponent); push(v, color.blueComponent); push(v, color.alphaComponent);
}
static CGRect rectAt(const Values *v, int i) { return CGRectMake(v->at[i], v->at[i + 1], v->at[i + 2], v->at[i + 3]); }
static NSColor *colorAt(const Values *v, int i, double alpha) { return [NSColor colorWithSRGBRed:v->at[i] green:v->at[i + 1] blue:v->at[i + 2] alpha:v->at[i + 3] * alpha]; }

@class Stage;
@interface Canvas : DefiFlipped { @public __weak Stage *stage; }
@end

/// Eases the numbers of its data from one push to the next, crossfades between scenes, and plays loops.
@interface Stage : DefiPreview {
 @public
  Canvas *canvas;
  Values from, now, to;
  double start;
  NSDictionary *before;
  NSString *scene;
  double sceneStart;
}
- (CGFloat)height;
- (double)ease;
/// Seconds of a loop, or 0 without one; `rest` is where it stands when motion is reduced.
- (double)period;
- (double)rest;
/// What to ease; a value that appears starts where `arrive:` puts it.
- (void)measure:(Values *)v;
- (void)arrive:(Values *)old at:(const Values *)next;
/// What to crossfade between.
- (NSString *)sceneOf:(NSDictionary *)data;
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase;
- (void)moved;
- (void)retarget;
- (void)render:(CGRect)bounds;
@end

@implementation Canvas
- (void)drawRect:(NSRect)dirty { [stage render:self.bounds]; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

@implementation Stage { CADisplayLink *link; StageView *wallpaper; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  self.clipsToBounds = YES;
  wallpaper = [StageView new];
  canvas = [Canvas new];
  canvas->stage = self;
  wallpaper.wantsLayer = canvas.wantsLayer = YES;
  [self addSubview:wallpaper];
  [self addSubview:canvas];
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityImageRole;
  return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (CGFloat)height { return 200; }
- (double)ease { return 0.3; }
- (double)period { return 0; }
- (double)rest { return 0; }
- (void)measure:(Values *)v {}
- (void)arrive:(Values *)old at:(const Values *)next { for (int i = old->count; i < next->count; i++) old->at[i] = next->at[i]; old->count = next->count; }
- (NSString *)sceneOf:(NSDictionary *)data { return @""; }
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase {}
- (void)moved {}

- (void)show {
  self.accessibilityLabel = defi_text_of(self.data, @"label");
  NSDictionary *shown = self.data[@"data"];
  NSString *next = [self sceneOf:shown];
  if (scene && ![scene isEqual:next]) sceneStart = CACurrentMediaTime();
  else before = shown;
  scene = next;
  [self retarget];
}
- (void)retarget {
  Values next = {{0}, 0};
  [self measure:&next];
  if (next.count == to.count && !memcmp(next.at, to.at, sizeof(double) * (size_t)next.count)) return [self redraw];
  BOOL first = !to.count && !now.count;
  from = now;
  [self arrive:&from at:&next];
  to = next;
  start = CACurrentMediaTime();
  if (first || defi_still() || !self.isSeen) from = now = to;
  [self redraw];
}
- (void)redraw { [self tick]; }
- (BOOL)isSeen { return self.window.isVisible && !self.isHiddenOrHasHiddenAncestor; }
- (BOOL)loops { return self.period > 0 && !defi_still() && self.window.isKeyWindow; }
- (void)tick {
  double at = CACurrentMediaTime(), done = settled(at - start, self.ease);
  now.count = to.count;
  for (int i = 0; i < to.count; i++) now.at[i] = from.at[i] + (to.at[i] - from.at[i]) * done;
  if (at - sceneStart > 0.3) before = self.data[@"data"];
  canvas.needsDisplay = YES;
  [self moved];
  BOOL runs = self.isSeen && (done < 1 || at - sceneStart < 0.35 || self.loops);
  if (runs && !link) {
    link = [self displayLinkWithTarget:self selector:@selector(tick)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  } else if (!runs) { [link invalidate]; link = nil; }
}
- (void)render:(CGRect)bounds {
  CGContextRef c = NSGraphicsContext.currentContext.CGContext;
  double period = self.period, phase = 0;
  if (period > 0) phase = defi_still() ? self.rest : fmod(NSDate.timeIntervalSinceReferenceDate, period) / period;
  double mix = smooth(within((CACurrentMediaTime() - sceneStart) / 0.3, 0, 1));
  if (mix < 1 && before) {
    [self draw:c size:bounds.size data:before phase:phase];
    CGContextSetAlpha(c, mix);
    CGContextBeginTransparencyLayer(c, NULL);
    [self draw:c size:bounds.size data:self.data[@"data"] phase:phase];
    CGContextEndTransparencyLayer(c);
  } else [self draw:c size:bounds.size data:self.data[@"data"] phase:phase];
}
- (CGFloat)fit:(CGFloat)width {
  CGRect frame = CGRectMake(0, 0, width, self.height);
  if (CGRectEqualToRect(frame, canvas.frame)) return self.height;
  wallpaper.frame = canvas.frame = frame;
  wallpaper.needsDisplay = canvas.needsDisplay = YES;
  [self moved];
  return self.height;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  if (self.window && self.period > 0) for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tick) name:name object:self.window];
  [self tick];
}
- (void)viewDidHide { [super viewDidHide]; [self tick]; }
- (void)viewDidUnhide { [super viewDidUnhide]; [self tick]; }
@end

#pragma mark Columns

/// Windows open at the default width, then focus walks right by the configured rules.
@interface ColumnsStage : Stage @end
@implementation ColumnsStage
typedef struct { double at; int count, focused; } Beat;
static const Beat BEATS[] = {{0, 1, 0}, {0.18, 4, 0}, {0.34, 4, 1}, {0.5, 4, 2}, {0.66, 4, 3}, {0.86, 1, 0}};
- (double)period { return 7; }
- (double)rest { return 0.55; }
- (double)ease { return 0.35; }
- (void)measure:(Values *)v { push(v, defi_number_of(self.data[@"data"], @"width")); }
- (NSString *)sceneOf:(NSDictionary *)data { return [NSString stringWithFormat:@"%@ %@", data[@"centering"], data[@"lone"]]; }
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase {
  CGFloat wide = MIN(size.width * 0.76, (size.height - 28) * 16 / 9);
  CGRect display = CGRectMake((size.width - wide) / 2, 14, wide, size.height - 28), screen = CGRectInset(display, 5, 5);
  CGFloat margin = 6, width = (screen.size.width - 2 * margin) * within(now.at[0], 0.05, 1), pitch = width + 5;
  NSString *centering = data[@"centering"];
  double scrolls[6], scroll = margin;
  for (int i = 0; i < 6; i++) {
    double left = BEATS[i].focused * pitch, middle = (screen.size.width - width) / 2;
    if (BEATS[i].count == 1) scroll = [data[@"lone"] boolValue] ? middle : margin;
    else if ([centering isEqual:@"always"]) scroll = middle - left;
    else if ([centering isEqual:@"on-overflow"]) {
      if (scroll + left < margin - 0.5 || scroll + left + width > screen.size.width - margin + 0.5) scroll = middle - left;
    } else {
      if (scroll + left < margin) scroll = margin - left;
      if (scroll + left + width > screen.size.width - margin) scroll = screen.size.width - margin - width - left;
    }
    scrolls[i] = scroll;
  }
  int beat = 0;
  for (int i = 0; i < 6; i++) if (BEATS[i].at <= phase) beat = i;
  int last = MAX(beat - 1, 0);
  double eased = smooth(within((phase - BEATS[beat].at) / 0.08, 0, 1));
  scroll = scrolls[last] + (scrolls[beat] - scrolls[last]) * eased;
  CGFloat height = screen.size.height - 2 * margin;
  NSColor *tints[] = {NSColor.systemBlueColor, NSColor.systemOrangeColor, NSColor.systemGreenColor, NSColor.systemPurpleColor};
  CGContextSaveGState(c);
  drawScreen(c, display, 10, 5, 6);
  for (int i = 0; i < 4; i++) {
    double was = i < BEATS[last].count, will = i < BEATS[beat].count, shown = was + (will - was) * eased;
    if (shown <= 0.01) continue;
    CGRect rect = CGRectInset(CGRectMake(screen.origin.x + scroll + i * pitch, screen.origin.y + margin, width, height), (1 - shown) * width * 0.08, (1 - shown) * height * 0.08);
    double focus = (BEATS[last].focused == i ? 1 - eased : 0) + (BEATS[beat].focused == i ? eased : 0);
    CGContextSaveGState(c);
    if (shown < 1) { CGContextSetAlpha(c, shown); CGContextBeginTransparencyLayer(c, NULL); }
    drawWindow(c, rect, 6, tints[i], NO, 0);
    if (focus > 0.01) strokeRound(c, CGRectInset(rect, -1.5, -1.5), 7.5, white(focus), 2);
    fillRound(c, rect, 6, black(0.35 * (1 - focus)));
    if (shown < 1) CGContextEndTransparencyLayer(c);
    CGContextRestoreGState(c);
  }
  CGContextRestoreGState(c);
  strokeRound(c, display, 10, white(0.14), 1);
}
@end

#pragma mark Presets

static const double EDGE = 0.03, GAP = 0.02, NEIGHBOR = 0.5 * (1 - 2 * 0.03);

/// One display per preset. Hovering a chip singles its display out.
@interface PresetsStage : Stage <DefiHolds> @end
@implementation PresetsStage { NSInteger held; }
- (instancetype)initWithFrame:(NSRect)frame { self = [super initWithFrame:frame]; held = -1; return self; }
- (CGFloat)height { return 170; }
- (void)hold:(NSInteger)index { held = index; [self retarget]; }
- (BOOL)isWidth { return [self.data[@"data"][@"kind"] isEqual:@"width"]; }
/// Where the strip starts once focus moves from a half-width column onto one of this width.
- (double)scroll:(double)preset {
  double width = preset * (1 - 2 * EDGE), left = NEIGHBOR + GAP, centered = (1 - width) / 2 - left;
  NSString *centering = self.data[@"data"][@"centering"];
  if ([centering isEqual:@"always"]) return centered;
  if (EDGE + left + width <= 1 - EDGE) return EDGE;
  return [centering isEqual:@"on-overflow"] ? centered : 1 - EDGE - width - left;
}
/// Six numbers a display: its preset, scroll, x, width, how much it shows, and whether it is singled out. Places are shares of the
/// stage, so a resized window moves them at once.
- (void)measure:(Values *)v {
  NSArray<NSNumber *> *values = self.data[@"data"][@"values"];
  NSInteger count = MIN((NSInteger)values.count, MOST / 6);
  for (NSInteger i = 0; i < count; i++) {
    double value = values[i].doubleValue;
    push(v, value);
    push(v, self.isWidth ? [self scroll:value] : 0);
    push(v, (double)i - (count - 1) / 2.0);
    push(v, count);
    push(v, held < 0 || held == i ? 1 : 0.4);
    push(v, held == i);
  }
}
- (void)arrive:(Values *)old at:(const Values *)next {
  int had = old->count;
  [super arrive:old at:next];
  for (int i = had; i < next->count; i++) if (i % 6 == 4) old->at[i] = 0;
}
- (void)window:(CGContextRef)c rect:(CGRect)rect tint:(NSColor *)tint dot:(CGFloat)dot {
  if (rect.size.height <= 2) return;
  drawWindow(c, rect, 3, tint ?: NSColor.systemGrayColor, NO, dot);
  if (tint) strokeRound(c, CGRectInset(rect, -1, -1), 4, white(1), 1.5);
  else fillRound(c, rect, 3, black(0.45));
}
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase {
  NSColor *tints[] = {NSColor.systemBlueColor, NSColor.systemIndigoColor, NSColor.systemTealColor, NSColor.systemOrangeColor, NSColor.systemPinkColor, NSColor.systemGreenColor};
  NSArray<NSNumber *> *values = data[@"values"];
  for (int i = 0; i * 6 < now.count; i++) {
    const double *v = now.at + i * 6;
    CGFloat count = MAX(v[3], 1), wide = MIN((size.width - 40 - 16 * (count - 1)) / count, 168), high = wide / 1.6;
    CGRect display = CGRectMake(size.width / 2 + v[2] * (wide + 16) - wide / 2, (size.height - high - 23) / 2, wide, high), screen = CGRectInset(display, 4, 4);
    CGContextSaveGState(c);
    if (v[4] < 1) { CGContextSetAlpha(c, v[4]); CGContextBeginTransparencyLayer(c, NULL); }
    CGContextSaveGState(c);
    drawScreen(c, display, 8, 4, 5);
    fillRect(c, CGRectMake(screen.origin.x, screen.origin.y, screen.size.width, 5), black(0.35));
    CGRect area = CGRectMake(screen.origin.x, screen.origin.y + 9, screen.size.width, screen.size.height - 13);
    CGFloat dot = area.size.height / 22, unit = area.size.width;
    if (self.isWidth) {
      CGRect last = CGRectMake(area.origin.x + v[1] * unit, area.origin.y, NEIGHBOR * unit, area.size.height);
      CGRect own = CGRectMake(CGRectGetMaxX(last) + GAP * unit, area.origin.y, v[0] * (1 - 2 * EDGE) * unit, area.size.height);
      [self window:c rect:last tint:nil dot:dot];
      [self window:c rect:CGRectMake(CGRectGetMaxX(own) + GAP * unit, area.origin.y, NEIGHBOR * unit, area.size.height) tint:nil dot:dot];
      [self window:c rect:own tint:tints[i % 6] dot:dot];
    } else {
      CGFloat width = unit * 0.42, gap = GAP * unit;
      CGRect column = CGRectMake(CGRectGetMidX(area) - width / 2, area.origin.y, width, area.size.height), top = column, bottom = column;
      top.size.height = (area.size.height - gap) * v[0];
      bottom.origin.y = CGRectGetMaxY(top) + gap;
      bottom.size.height = CGRectGetMaxY(column) - bottom.origin.y;
      [self window:c rect:CGRectOffset(column, -width - gap, 0) tint:nil dot:dot];
      [self window:c rect:CGRectOffset(column, width + gap, 0) tint:nil dot:dot];
      [self window:c rect:bottom tint:nil dot:dot];
      [self window:c rect:top tint:tints[i % 6] dot:dot];
    }
    CGContextRestoreGState(c);
    strokeRound(c, CGRectInset(display, 0.5, 0.5), 8, white(0.14 + 0.76 * v[5]), 1 + 0.5 * v[5]);
    NSString *text = [NSString stringWithFormat:@"%d%%", (int)lround((i < (int)values.count ? values[i].doubleValue : v[0]) * 100)];
    NSDictionary *style = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: held < 0 || held == i ? NSColor.labelColor : NSColor.secondaryLabelColor};
    [text drawAtPoint:CGPointMake(CGRectGetMidX(display) - [text sizeWithAttributes:style].width / 2, CGRectGetMaxY(display) + 8) withAttributes:style];
    if (v[4] < 1) CGContextEndTransparencyLayer(c);
    CGContextRestoreGState(c);
  }
}
@end

#pragma mark Borders

@interface BordersStage : Stage @end
@implementation BordersStage { CAGradientLayer *fade; }
- (CGFloat)height { return 270; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  // The strip runs past both edges of the display.
  fade = [CAGradientLayer layer];
  fade.startPoint = CGPointMake(0, 0.5); fade.endPoint = CGPointMake(1, 0.5);
  fade.colors = @[(__bridge id)black(0).CGColor, (__bridge id)black(1).CGColor, (__bridge id)black(1).CGColor, (__bridge id)black(0).CGColor];
  fade.locations = @[@0, @0.08, @0.92, @1];
  canvas.layer.mask = fade;
  return self;
}
- (void)moved { [CATransaction begin]; CATransaction.disableActions = YES; fade.frame = canvas.bounds; [CATransaction commit]; }
- (void)measure:(Values *)v {
  NSDictionary *d = self.data[@"data"];
  for (NSString *key in @[@"border", @"inactive", @"dim", @"outside"]) push(v, defi_number_of(d, key));
  pushColor(v, d[@"color"]);
  pushColor(v, d[@"inactiveColor"]);
  for (NSDictionary *rect in d[@"windows"]) pushRect(v, rect);
}
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase {
  int count = (now.count - 12) / 4;
  if (count < 2) return;
  CGFloat scale = size.width / 860, tall = (size.height - 36) / scale;
  CGRect own = rectAt(&now, 16);
  CGFloat shift = size.width / 2 - CGRectGetMidX(own) * scale, radius = 12 * scale, width = now.at[0] * scale, out = within(now.at[3], 0, 1);
  NSColor *tints[] = {NSColor.systemGreenColor, NSColor.systemBlueColor, NSColor.systemOrangeColor, NSColor.systemPurpleColor};
  for (int i = 0; i < count; i++) {
    CGRect f = rectAt(&now, 12 + i * 4);
    // Laid out on a display 330 high.
    CGRect rect = CGRectMake(f.origin.x * scale + shift, 18 + f.origin.y * scale, f.size.width * scale, (f.size.height + tall - 330) * scale);
    drawWindow(c, rect, radius, tints[i % 4], YES, 0);
    if (i != 1 && now.at[2] > 0) fillRound(c, rect, radius, black(MIN(now.at[2], 0.95)));
    double alpha = i == 1 ? 1 : within(now.at[1], 0, 1);
    if (width <= 0.05 || alpha <= 0.01) continue;
    CGFloat outset = width * out;
    strokeRound(c, CGRectInset(rect, width / 2 - outset, width / 2 - outset), radius + outset - width / 2, colorAt(&now, i == 1 ? 4 : 8, alpha), width);
  }
}
@end

#pragma mark Menu bar

/// A menu bar with Defi's items drawn by the code of the real ones, a third larger.
@interface MenuBarStage : Stage @end
@implementation MenuBarStage {
  NSArray<NSNumber *> *drawn[2];
  NSArray<NSImage *> *images[2];
  double morph;
}
- (CGFloat)height { return 76; }
- (void)measure:(Values *)v {
  NSDictionary *d = self.data[@"data"];
  push(v, [d[@"marks"] count] > 0);
  push(v, [d[@"bars"] count] > 0);
  for (int item = 0; item < 2; item++) {
    NSDictionary *own = d[item ? @"bars" : @"marks"];
    NSArray<NSNumber *> *numbers = own[@"numbers"];
    // An item on its way out keeps its last picture.
    if (!numbers.count || [numbers isEqual:drawn[item]]) continue;
    drawn[item] = numbers;
    NSMutableData *all = [NSMutableData dataWithLength:numbers.count * sizeof(double)];
    double *at = all.mutableBytes;
    for (NSNumber *n in numbers) *at++ = n.doubleValue;
    BOOL again = images[item] != nil;
    images[item] = defi_bar_images((uint64_t)item, own[@"frames"] ? [own[@"frames"] unsignedLongLongValue] : 1, all.bytes, own[@"texts"]);
    if (item == 0) morph = again && images[0].count > 1 ? CACurrentMediaTime() : 0;
  }
}
- (void)tick {
  [super tick];
  // The numbers eased here do not say that the item still morphs.
  if (CACurrentMediaTime() - morph < 0.5) { __weak MenuBarStage *weak = self; defi_after(1 / 120.0, ^{ [weak tick]; }); }
}
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase {
  static NSString *clock;
  if (!clock) {
    // A Thursday at 9:41, Apple's demo time, in the user's language.
    NSDateFormatter *format = [NSDateFormatter new];
    [format setLocalizedDateFormatFromTemplate:@"EEEJmm"];
    NSDateComponents *day = [NSDateComponents new];
    day.year = 2026; day.month = 1; day.day = 8; day.hour = 9; day.minute = 41;
    clock = [format stringFromDate:[[NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian] dateFromComponents:day]];
  }
  fillRect(c, CGRectMake(0, 0, size.width, 30), black(0.28));
  CGFloat (^text)(NSString *, NSFontWeight, CGFloat, BOOL) = ^(NSString *words, NSFontWeight weight, CGFloat x, BOOL back) {
    NSDictionary *style = @{NSFontAttributeName: defi_system_font(13, weight), NSForegroundColorAttributeName: NSColor.whiteColor};
    CGSize s = [words sizeWithAttributes:style];
    [words drawAtPoint:CGPointMake(back ? x - s.width : x, 15 - s.height / 2) withAttributes:style];
    return s.width;
  };
  void (^picture)(NSImage *, CGRect, CGFloat) = ^(NSImage *image, CGRect rect, CGFloat alpha) {
    [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:alpha respectFlipped:YES hints:nil];
  };
  NSImage *(^glyph)(NSString *, CGFloat, NSFontWeight) = ^(NSString *name, CGFloat points, NSFontWeight weight) {
    return [defi_symbol(name, points, weight) imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:points weight:weight]
      configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]]];
  };
  CGFloat x = 14, y = 15;
  NSImage *apple = glyph(@"applelogo", 14, NSFontWeightSemibold);
  picture(apple, CGRectMake(x, y - apple.size.height / 2, apple.size.width, apple.size.height), 1);
  x += apple.size.width + 14;
  x += text(@"Finder", NSFontWeightBold, x, NO) + 14;
  for (NSString *menu in @[@"File", @"Edit", @"View"]) x += text(defi_say(menu), NSFontWeightRegular, x, NO) + 14;
  x = size.width - 14;
  x -= text(clock, NSFontWeightRegular, x, YES) + 14;
  for (NSString *name in @[@"battery.75percent", @"wifi"]) {
    NSImage *image = glyph(name, 13, NSFontWeightRegular);
    x -= image.size.width;
    picture(image, CGRectMake(x, y - image.size.height / 2, image.size.width, image.size.height), 1);
    x -= 14;
  }
  for (int item = 0; item < 2; item++) {
    double shown = now.at[item];
    if (shown < 0.01 || !images[item].count) continue;
    NSUInteger last = images[item].count - 1;
    double done = item || defi_still() ? 1 : settled(CACurrentMediaTime() - morph, 0.35);
    NSImage *image = images[item][MIN((NSUInteger)lround(done * last), last)];
    CGSize s = CGSizeMake(image.size.width * 1.35, image.size.height * 1.35);
    x -= s.width * shown;
    CGRect rect = CGRectMake(x + s.width * shown / 2 - s.width * shown / 2, y - s.height * shown / 2, s.width * shown, s.height * shown);
    CGContextSaveGState(c);
    CGContextBeginTransparencyLayerWithRect(c, CGRectInset(rect, -1, -1), NULL);
    picture(image, rect, shown);
    if (image.isTemplate) {
      [NSColor.whiteColor setFill];
      NSRectFillUsingOperation(CGRectInset(rect, -1, -1), NSCompositingOperationSourceIn);
    }
    CGContextEndTransparencyLayer(c);
    CGContextRestoreGState(c);
    x -= 14 * shown;
  }
}
@end

#pragma mark Trackpad

/// A loop in the manner of System Settings' trackpad videos, drawn from the configuration: turning a setting off
/// shows what happens without it.
@interface DemoStage : Stage <DefiPlays> @end
@implementation DemoStage { NSString *plays; NSString *played; }
- (CGFloat)height { return 210; }
- (double)period { return 4; }
- (double)rest { return 0.45; }
- (void)show {
  plays = plays ?: @"swipe";
  [super show];
  self.accessibilityLabel = defi_text_of(self.data[@"data"], [plays isEqual:@"swipe"] ? @"swipeLabel" : @"overviewLabel");
}
- (void)play:(NSString *)demo {
  if ([demo isEqual:plays]) return;
  played = plays;
  plays = demo;
  [self show];
}
- (NSString *)sceneOf:(NSDictionary *)data { return plays; }
- (void)render:(CGRect)bounds {
  // Both sides of a crossfade draw the same settings.
  if (CACurrentMediaTime() - sceneStart >= 0.3) played = plays;
  before = [self.data[@"data"] mutableCopy];
  [(NSMutableDictionary *)before setValue:played forKey:@"demo"];
  [super render:bounds];
}
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase {
  BOOL swipe = [data[@"demo"] ?: plays isEqual:@"swipe"], on = [data[swipe ? @"scrolls" : @"overview"] boolValue], touching;
  double offset = 0, scale = 1;
  CGPoint touch, origin;
  if (swipe) {
    double travel = phase < 0.5 ? smooth(window(phase, 0.08, 0.32)) : 1 - smooth(window(phase, 0.58, 0.82));
    touching = (phase >= 0.08 && phase < 0.32) || (phase >= 0.58 && phase < 0.82);
    if (on) offset = travel * ([data[@"snaps"] boolValue] ? 1 : 0.6);
    touch = CGPointMake(0.7 - travel * 0.4, 0.5);
    origin = CGPointMake(phase < 0.5 ? 0.7 : 0.3, 0.5);
  } else {
    double up = smooth(window(phase, 0.1, 0.35)), down = smooth(window(phase, 0.6, 0.85));
    touching = (phase >= 0.1 && phase < 0.35) || (phase >= 0.6 && phase < 0.85);
    if (on) scale = 1 - 0.42 * up * (1 - down);
    touch = CGPointMake(0.5, phase < 0.5 ? 0.74 - 0.48 * up : 0.26 + 0.48 * down);
    origin = CGPointMake(0.5, phase < 0.5 ? 0.74 : 0.26);
  }
  // A display beside a Magic Trackpad, both at their real proportions.
  CGFloat height = size.height - 44, wide = height * 1.6, tall = height * 0.8, left = (size.width - wide - 40 - tall * 1.42) / 2;
  [self display:c rect:CGRectMake(left, 22, wide, height) offset:offset scale:scale];
  [self trackpad:c rect:CGRectMake(left + wide + 40, 22 + (height - tall) / 2, tall * 1.42, tall)
    fingers:(int)defi_number_of(data, swipe ? @"fingers" : @"overviewFingers") touch:touch from:origin touching:touching alpha:on ? 1 : 0.45];
}
- (void)display:(CGContextRef)c rect:(CGRect)display offset:(double)offset scale:(double)scale {
  CGRect screen = CGRectInset(display, 5, 5);
  CGContextSaveGState(c);
  drawScreen(c, display, 10, 5, 6);
  CGFloat width = screen.size.width * 0.44 * scale, height = (screen.size.height - 16) * scale, pitch = width + 5 * scale;
  CGFloat x = CGRectGetMidX(screen) - width / 2 - pitch * (1 + offset), y = CGRectGetMidY(screen) - height / 2;
  NSColor *tints[] = {NSColor.systemGreenColor, NSColor.systemBlueColor, NSColor.systemOrangeColor, NSColor.systemPurpleColor, NSColor.systemPinkColor};
  int focused = 1 + (int)lround(offset);
  for (int i = 0; i < 5; i++) {
    CGRect rect = CGRectMake(x + i * pitch, y, width, height);
    drawWindow(c, rect, 6 * scale, tints[i], NO, 0);
    if (i == focused) strokeRound(c, CGRectInset(rect, -1.5, -1.5), 7.5 * scale, white(1), 2);
    else fillRound(c, rect, 6 * scale, black(0.35));
  }
  // The Overview shows the next workspace below.
  if (scale < 0.98) fillRound(c, CGRectMake(CGRectGetMidX(screen) - width * 1.6, y + height + 8, width * 3.2, height * 0.45), 5, white(0.12 * (1 - scale) / 0.42));
  CGContextRestoreGState(c);
  strokeRound(c, display, 10, white(0.14), 1);
}
- (void)trackpad:(CGContextRef)c rect:(CGRect)pad fingers:(int)fingers touch:(CGPoint)touch from:(CGPoint)origin touching:(BOOL)touching alpha:(double)alpha {
  CGPathRef shape = rounded(pad, pad.size.height * 0.09);
  CGContextSaveGState(c);
  CGContextSetShadowWithColor(c, CGSizeMake(0, -6), 24, black(0.5).CGColor);
  fillPath(c, shape, defi_rgb(0xC6C8CD, 1));
  CGContextRestoreGState(c);
  CGContextSaveGState(c);
  CGContextAddPath(c, shape);
  CGContextClip(c);
  blendColors(c, @[defi_rgb(0xE9EAED, 1), defi_rgb(0xC6C8CD, 1)], pad.origin, CGPointMake(pad.origin.x, CGRectGetMaxY(pad)), 0);
  CGContextRestoreGState(c);
  strokeRound(c, CGRectInset(pad, 0.5, 0.5), pad.size.height * 0.09, white(0.7), 1);
  int count = MAX(fingers, 1);
  CGFloat spread = pad.size.width * 0.085;
  CGPoint middle = CGPointMake(pad.origin.x + pad.size.width * touch.x, pad.origin.y + pad.size.height * touch.y);
  CGPoint first = CGPointMake(pad.origin.x + pad.size.width * origin.x, pad.origin.y + pad.size.height * origin.y);
  for (int i = 0; i < count; i++) {
    // Fingertips arc like a hand: the outer ones sit a little lower.
    CGFloat offset = i - (count - 1) / 2.0, dx = offset * spread, dy = fabs(offset) * spread * 0.22;
    if (touching) {
      CGContextSetStrokeColorWithColor(c, [NSColor.controlAccentColor colorWithAlphaComponent:0.35 * alpha].CGColor);
      CGContextSetLineWidth(c, spread * 0.62);
      CGContextSetLineCap(c, kCGLineCapRound);
      CGContextMoveToPoint(c, first.x + dx, first.y + dy);
      CGContextAddLineToPoint(c, middle.x + dx, middle.y + dy);
      CGContextStrokePath(c);
      CGContextSetLineCap(c, kCGLineCapButt);
    }
    CGContextSaveGState(c);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -1), 4, black(0.3).CGColor);
    fillOval(c, CGRectMake(middle.x + dx - spread * 0.36, middle.y + dy - spread * 0.36, spread * 0.72, spread * 0.72), defi_rgb(0x2F6BFF, (touching ? 0.95 : 0.55) * alpha));
    CGContextRestoreGState(c);
  }
}
@end

#pragma mark Spacing

@interface SpaceField : NSTextField { @public NSString *zone; }
@end
@implementation SpaceField
- (BOOL)becomeFirstResponder {
  NSEvent *event = NSApp.currentEvent;
  if (event && event.window != self.window) return NO;
  BOOL done = [super becomeFirstResponder];
  if (done) [(Stage *)self.superview retarget];
  return done;
}
- (void)mouseEntered:(NSEvent *)event { [(id)self.superview hover:zone]; }
- (void)mouseExited:(NSEvent *)event { [(id)self.superview hover:nil]; }
- (void)hover:(NSString *)zone {}
@end

/// A screen laid out by the real layout engine at actual size. Each value sits outside the screen, joined to its
/// space by a line; the one hovered or edited lights every space it controls.
@interface SpacingStage : Stage <NSTextFieldDelegate> @end
@implementation SpacingStage {
  NSMutableDictionary<NSString *, SpaceField *> *fields;
  NSMutableDictionary<NSString *, DefiText *> *names;
  NSMutableDictionary<NSString *, DefiPlain *> *links;
  NSString *hovered;
}
static const CGFloat WIDE = 400, TALL = 220, REACH = 26, FIELD_WIDTH = 40;
- (CGFloat)height { return TALL + 88 + 28; }
- (NSArray<NSDictionary *> *)zones { return self.data[@"data"][@"zones"]; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.accessibilityElement = NO;
  fields = [NSMutableDictionary new];
  names = [NSMutableDictionary new];
  links = [NSMutableDictionary new];
  return self;
}
static NSString *shownSpace(double value) {
  static NSNumberFormatter *format;
  if (!format) { format = [NSNumberFormatter new]; format.numberStyle = NSNumberFormatterDecimalStyle; format.maximumFractionDigits = 1; }
  return [format stringFromNumber:@(value)];
}
- (void)show {
  for (NSDictionary *zone in self.zones) {
    NSString *id = zone[@"id"];
    SpaceField *field = fields[id];
    if (!field) {
      field = [SpaceField new];
      field->zone = id;
      field.controlSize = NSControlSizeSmall;
      field.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
      field.bezelStyle = NSTextFieldRoundedBezel;
      field.alignment = NSTextAlignmentCenter;
      field.delegate = self;
      field.toolTip = field.accessibilityLabel = zone[@"help"];
      field.identifier = [id hasPrefix:@"reserved"] ? ([id hasSuffix:@"top"] ? @"reservedTop" : @"reservedBottom") : id;
      [field addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:field userInfo:nil]];
      fields[id] = field;
      names[id] = [DefiText size:10 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
      names[id].text = zone[@"name"];
      [self addSubview:names[id]];
      [self addSubview:field];
      BOOL side = [id isEqual:@"left"] || [id isEqual:@"right"];
      if (side || [id isEqual:@"top"] || [id isEqual:@"bottom"]) {
        NSString *subject = side ? @"link sides" : @"link ends";
        __weak SpacingStage *weak = self;
        DefiPlain *link = [DefiPlain symbol:@"link" size:13 color:nil press:^{
          BOOL on = [weak.data[@"data"][side ? @"linksSides" : @"linksEnds"] boolValue];
          defi_settings_edit(@"spacing", subject, on ? @"0" : @"1");
        }];
        link.toolTip = link.accessibilityLabel = defi_say(side ? @"Link left and right edges" : @"Link top and bottom edges");
        links[id] = link;
        [self addSubview:link];
      }
    }
    if (!field.currentEditor) field.stringValue = shownSpace([zone[@"value"] doubleValue]);
  }
  for (NSString *id in links) {
    BOOL on = [self.data[@"data"][[id isEqual:@"left"] || [id isEqual:@"right"] ? @"linksSides" : @"linksEnds"] boolValue];
    links[id].contentTintColor = on ? NSColor.controlAccentColor : [NSColor.secondaryLabelColor colorWithAlphaComponent:0.28];
    links[id].accessibilityValue = defi_say(on ? @"Linked" : @"Not linked");
  }
  [super show];
}
- (void)hover:(NSString *)zone { hovered = zone; [self retarget]; }
- (void)controlTextDidEndEditing:(NSNotification *)note {
  SpaceField *field = note.object;
  double value = 0;
  for (NSDictionary *zone in self.zones) if ([zone[@"id"] isEqual:field->zone]) value = [zone[@"value"] doubleValue];
  NSNumberFormatter *reads = [NSNumberFormatter new];
  reads.numberStyle = NSNumberFormatterDecimalStyle;
  reads.lenient = YES;
  NSNumber *typed = [reads numberFromString:field.stringValue];
  if (!typed || [shownSpace(typed.doubleValue) isEqual:shownSpace(value)]) field.stringValue = shownSpace(value);
  else {
    double most = [field->zone hasPrefix:@"reserved"] ? 512 : 256;
    [self touch];
    defi_settings_edit(@"spacing", field->zone, [NSString stringWithFormat:@"%.17g", within(typed.doubleValue, 0, most)]);
  }
  dispatch_async(dispatch_get_main_queue(), ^{ [self retarget]; });
}
- (BOOL)lights:(NSString *)zone {
  NSString *on = hovered;
  for (NSString *id in fields) if (fields[id].currentEditor) on = id;
  if (!on) return NO;
  if ([on isEqual:zone]) return YES;
  NSDictionary *d = self.data[@"data"];
  NSArray *sides = @[@"left", @"right"], *ends = @[@"top", @"bottom"];
  return ([d[@"linksSides"] boolValue] && [sides containsObject:on] && [sides containsObject:zone])
    || ([d[@"linksEnds"] boolValue] && [ends containsObject:on] && [ends containsObject:zone]);
}
/// The windows, the border, then for each zone the point its line starts from and its spaces.
- (void)measure:(Values *)v {
  NSDictionary *d = self.data[@"data"];
  for (NSDictionary *rect in d[@"windows"]) pushRect(v, rect);
  push(v, defi_number_of(d, @"border"));
  push(v, defi_number_of(d, @"outset"));
  for (NSDictionary *zone in self.zones) {
    push(v, defi_number_of(zone, @"x"));
    push(v, defi_number_of(zone, @"y"));
    for (NSDictionary *rect in zone[@"rects"]) pushRect(v, rect);
  }
}
- (CGPoint)origin { return CGPointMake((canvas.bounds.size.width - WIDE) / 2, 14 + 44); }
/// The line's points from its space, and the middle of the field.
static int leader(NSString *id, CGPoint p, CGPoint *line, CGPoint *field) {
  CGFloat elbow = FIELD_WIDTH / 2 + 8, low = TALL + REACH;
  line[0] = p;
  if ([id isEqual:@"left"]) { *field = CGPointMake(-REACH - elbow, p.y); line[1] = CGPointMake(field->x + FIELD_WIDTH / 2, p.y); return 2; }
  if ([id isEqual:@"right"]) { *field = CGPointMake(WIDE + REACH + elbow, p.y); line[1] = CGPointMake(field->x - FIELD_WIDTH / 2, p.y); return 2; }
  CGFloat y = [id hasSuffix:@"top"] ? -REACH : low;
  CGFloat dx = [id isEqual:@"gap"] ? 20 : [id hasPrefix:@"reserved"] ? 8 : -8;
  line[1] = CGPointMake(p.x, y);
  line[2] = CGPointMake(p.x + dx, y);
  *field = CGPointMake(p.x + dx + (dx < 0 ? -1 : 1) * FIELD_WIDTH / 2, y);
  return 3;
}
- (void)moved {
  CGPoint o = self.origin, line[3], at;
  int i = 14;
  for (NSDictionary *zone in self.zones) {
    if (i + 1 >= now.count) return;
    NSString *id = zone[@"id"];
    leader(id, CGPointMake(now.at[i], now.at[i + 1]), line, &at);
    i += 2 + 4 * (int)[zone[@"rects"] count];
    CGPoint m = CGPointMake(round(o.x + at.x), round(o.y + at.y));
    NSTextField *field = fields[id];
    CGFloat h = field.intrinsicContentSize.height;
    field.frame = [field frameForAlignmentRect:CGRectMake(m.x - FIELD_WIDTH / 2, m.y - h / 2, FIELD_WIDTH, h)];
    CGSize s = [names[id] within:130];
    BOOL side = [id isEqual:@"left"] || [id isEqual:@"right"];
    CGFloat x = side ? m.x - s.width / 2 : m.x + FIELD_WIDTH / 2 + ([id isEqual:@"top"] || [id isEqual:@"bottom"] ? 16 : 8);
    CGFloat y = side ? m.y - h / 2 - 4 - s.height : m.y - s.height / 2;
    [names[id] put:x y:y size:s];
    if (links[id]) links[id].frame = side ? CGRectMake(m.x - 9, m.y + h / 2 + 4, 18, 16) : CGRectMake(x + s.width + 6, m.y - 8, 18, 16);
  }
}
static void drawBar(CGContextRef c, CGRect rect, BOOL used) {
  CGRect band = CGRectInset(rect, 3, 2);
  CGFloat radius = MIN(4, band.size.height / 2);
  if (!used) {
    CGContextSaveGState(c);
    CGContextSetLineDash(c, 0, (CGFloat[]){3, 2}, 2);
    strokeRound(c, band, radius, white(0.3), 0.75);
    CGContextRestoreGState(c);
    return;
  }
  fillRound(c, band, radius, white(0.14));
  CGFloat item = MIN(band.size.height - 4, 6), y = CGRectGetMidY(band) - item / 2;
  for (int i = 0; i < 3; i++) fillOval(c, CGRectMake(band.origin.x + 6 + i * (item + 4), y, item, item), white(i ? 0.3 : 0.7));
  fillRound(c, CGRectMake(CGRectGetMaxX(band) - 6 - item * 4, y, item * 4, item), item / 2, white(0.3));
}
- (void)draw:(CGContextRef)c size:(CGSize)size data:(NSDictionary *)data phase:(double)phase {
  if (now.count < 14) return;
  CGContextTranslateCTM(c, self.origin.x, self.origin.y);
  CGRect screen = CGRectMake(0, 0, WIDE, TALL);
  fillRound(c, screen, 8, black(0.3));
  int i = 14;
  for (int pass = 0; pass < 2; pass++) {
    i = 14;
    for (NSDictionary *zone in self.zones) {
      int count = (int)[zone[@"rects"] count];
      NSString *id = zone[@"id"];
      if (pass == 0 && [id hasPrefix:@"reserved"]) drawBar(c, rectAt(&now, i + 2), [zone[@"value"] doubleValue] > 0);
      if (pass == 1 && [self lights:id]) for (int r = 0; r < count; r++) {
        CGRect rect = rectAt(&now, i + 2 + r * 4);
        if (rect.size.width < 0.5 || rect.size.height < 0.5) continue;
        fillRect(c, rect, [NSColor.controlAccentColor colorWithAlphaComponent:0.35]);
        CGContextSaveGState(c);
        CGContextClipToRect(c, rect);
        for (CGFloat x = rect.origin.x - rect.size.height; x <= CGRectGetMaxX(rect); x += 5) {
          CGContextMoveToPoint(c, x, CGRectGetMaxY(rect));
          CGContextAddLineToPoint(c, x + rect.size.height, rect.origin.y);
        }
        CGContextSetStrokeColorWithColor(c, NSColor.controlAccentColor.CGColor);
        CGContextSetLineWidth(c, 0.75);
        CGContextStrokePath(c);
        CGContextRestoreGState(c);
      }
      i += 2 + 4 * count;
    }
  }
  CGFloat border = now.at[12], outset = now.at[13];
  NSColor *tints[] = {NSColor.systemBlueColor, NSColor.systemOrangeColor, NSColor.systemGreenColor};
  for (int w = 0; w < 3; w++) {
    CGRect rect = rectAt(&now, w * 4);
    drawWindow(c, rect, 5, tints[w], NO, 0);
    if (border > 0.05 && (w == 0 || [data[@"inactive"] boolValue])) {
      strokeRound(c, CGRectInset(rect, border / 2 - outset, border / 2 - outset), 5 + outset - border / 2, defi_color_hex(data[w ? @"inactiveColor" : @"color"]), border);
    } else if (outset > 0) {
      // The space stays kept for a border that only appears on focus.
      CGContextSaveGState(c);
      CGContextSetLineDash(c, 0, (CGFloat[]){2, 2}, 2);
      strokeRound(c, CGRectInset(rect, -outset, -outset), 5 + outset, white(0.3), 0.75);
      CGContextRestoreGState(c);
    }
  }
  strokeRound(c, screen, 8, white(0.3), 1);
  i = 14;
  for (NSDictionary *zone in self.zones) {
    CGPoint line[3], field;
    int count = leader(zone[@"id"], CGPointMake(now.at[i], now.at[i + 1]), line, &field);
    NSColor *color = [self lights:zone[@"id"]] ? NSColor.controlAccentColor : white(0.35);
    CGContextSetStrokeColorWithColor(c, color.CGColor);
    CGContextSetLineWidth(c, 1);
    CGContextAddLines(c, line, (size_t)count);
    CGContextStrokePath(c);
    fillOval(c, CGRectMake(line[0].x - 2, line[0].y - 2, 4, 4), color);
    i += 2 + 4 * (int)[zone[@"rects"] count];
  }
}
@end

#pragma mark About

@interface AboutHeader : DefiPreview @end
@implementation AboutHeader {
  NSView *light;
  NSImageView *icon;
  DefiText *name, *version, *status, *tagline;
  NSBox *pill;
  DefiButton *button;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage ?: [NSImage imageNamed:NSImageNameApplicationIcon]];
  icon.imageScaling = NSImageScaleProportionallyUpOrDown;
  icon.accessibilityElement = NO;
  name = [DefiText size:26 weight:NSFontWeightBold color:nil];
  name.text = @"Defi";
  version = [DefiText size:12 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  version.selectable = YES;
  status = [DefiText size:12 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  tagline = [DefiText size:13 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  status.alignment = tagline.alignment = NSTextAlignmentCenter;
  pill = [NSBox new];
  pill.boxType = NSBoxCustom;
  pill.borderWidth = 0;
  pill.fillColor = NSColor.quaternaryLabelColor;
  __weak AboutHeader *weak = self;
  button = [DefiButton title:@"" press:^{ defi_settings_edit(defi_text_of(weak.data[@"data"], @"edit"), @"", @""); }];
  for (NSView *view in @[icon, name, pill, version, button, status, tagline]) [self addSubview:view];
  return self;
}
- (void)show {
  NSDictionary *d = self.data[@"data"];
  version.text = defi_text_of(d, @"version");
  tagline.text = defi_text_of(d, @"tagline");
  status.text = defi_text_of(d, @"status");
  button.title = defi_text_of(d, @"button");
  button.hidden = !button.title.length;
  button.enabled = ![d[@"busy"] boolValue];
}
- (CGFloat)fit:(CGFloat)width {
  __block CGFloat y = 24;
  CGFloat middle = width / 2;
  icon.frame = CGRectMake(middle - 48, y, 96, 96);
  y += 96 + 12;
  void (^text)(DefiText *) = ^(DefiText *label) {
    CGSize s = [label within:width - 24];
    [label put:middle - s.width / 2 y:y size:s];
    y += s.height;
  };
  text(name);
  y += 12 + 4;
  text(version);
  pill.frame = CGRectInset(version.frame, -10, -4);
  pill.cornerRadius = pill.frame.size.height / 2;
  y += 4 + 12;
  if (!button.hidden) {
    CGSize s = button.intrinsicContentSize;
    button.frame = [button frameForAlignmentRect:CGRectMake(middle - s.width / 2, y, s.width, s.height)];
    y += s.height + 12;
    if (status.text.length) { y -= 6; text(status); y += 12; }
  }
  y += 8;
  text(tagline);
  y += 24;
  if (light.frame.size.width != width) {
    [light removeFromSuperview];
    light = defi_columns_light(width, 200, !light);
    [self addSubview:light positioned:NSWindowBelow relativeTo:nil];
  }
  light.frame = CGRectMake(0, y - 200, width, 200);
  return y;
}
@end

DefiPart *defi_settings_preview(NSString *style) {
  Class class = @{@"columns": ColumnsStage.class, @"presets": PresetsStage.class, @"borders": BordersStage.class, @"menubar": MenuBarStage.class,
    @"demo": DemoStage.class, @"spacing": SpacingStage.class, @"about": AboutHeader.class}[style];
  return [class new];
}
