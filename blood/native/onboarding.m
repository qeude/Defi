// The welcome guide: its window, its four steps, and the drawings on their stages.
#import "chrome.h"
#import <objc/runtime.h>

static const CGFloat WIDTH = 572;
static const uint64_t TUTORIAL = 2, MISSIONS = 5;
static const double HOLD = 0.6;

static void tell(NSArray<NSString *> *fields) { defi_post([[@[@"tour"] arrayByAddingObjectsFromArray:fields] componentsJoinedByString:FIELD]); }

static NSColor *rgb(uint32_t hex, CGFloat alpha) {
  return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:alpha];
}
static NSColor *white(CGFloat alpha) { return [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:alpha]; }
static NSColor *black(CGFloat alpha) { return [NSColor colorWithSRGBRed:0 green:0 blue:0 alpha:alpha]; }
static BOOL dark(NSView *view) {
  return [[view.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
}
static NSFont *styled(NSFontTextStyle style, NSFontWeight weight) { return defi_system_font([NSFont preferredFontForTextStyle:style options:@{}].pointSize, weight); }

/// The state Blood sent, as `Onboarding.text` wrote it.
@interface TourState : NSObject {
 @public
  uint64_t step, mission, column, workspace;
  BOOL forward, limited, granted, captures, advances, widened, overview, sheet;
  NSString *held, *access, *detail;
  NSArray<NSArray<NSString *> *> *caps, *rivals;
}
@end
@implementation TourState
- (instancetype)initWithText:(NSString *)text {
  self = [super init];
  NSArray<NSString *> *rows = defi_rows(text), *f = defi_fields(rows[0]);
  step = (uint64_t)f[0].longLongValue; forward = f[1].boolValue;
  limited = [f[2] isEqual:@"limited"]; granted = [f[2] isEqual:@"granted"]; captures = f[3].boolValue;
  mission = (uint64_t)f[4].longLongValue; advances = f[5].boolValue;
  column = (uint64_t)f[6].longLongValue; workspace = (uint64_t)f[7].longLongValue;
  widened = f[8].boolValue; overview = f[9].boolValue; sheet = f[10].boolValue;
  held = f[11]; access = defi_say(f[12]); detail = defi_say(f[13]);
  NSMutableArray *keys = [NSMutableArray new], *others = [NSMutableArray new];
  for (NSUInteger i = 1; i < rows.count; i++) {
    NSArray<NSString *> *row = defi_fields(rows[i]);
    [[row[0] isEqual:@"cap"] ? keys : others addObject:row];
  }
  caps = keys; rivals = others;
  return self;
}
- (BOOL)permits:(TourState *)other { return limited == other->limited && granted == other->granted && captures == other->captures && [rivals isEqual:other->rivals]; }
@end

#pragma mark Boxes and text

/// A stack counts the insets along its axis only.
static void pad(NSStackView *stack, CGFloat y) {
  for (NSView *view in stack.arrangedSubviews) [stack.heightAnchor constraintGreaterThanOrEqualToAnchor:view.heightAnchor constant:2 * y].active = YES;
}

/// A row or a column of views on a filled shape. A `radius` below 0 is a capsule.
@interface Shape : NSStackView
@property (nonatomic) NSColor *fill, *edge;
@property CGFloat radius, edgeWidth;
@end
@implementation Shape
+ (instancetype)of:(NSArray<NSView *> *)views spacing:(CGFloat)spacing x:(CGFloat)x y:(CGFloat)y {
  Shape *box = [self stackViewWithViews:views];
  box.spacing = spacing;
  box.edgeInsets = NSEdgeInsetsMake(y, x, y, x);
  box.radius = -1;
  box.wantsLayer = YES;
  box.layer.cornerCurve = kCACornerCurveContinuous;
  pad(box, y);
  return box;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)setFill:(NSColor *)fill { _fill = fill; self.needsDisplay = YES; }
- (void)setEdge:(NSColor *)edge { _edge = edge; self.needsDisplay = YES; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; self.needsDisplay = YES; }
- (void)updateLayer {
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    self.layer.backgroundColor = self.fill.CGColor;
    self.layer.borderColor = self.edge.CGColor;
  }];
  self.layer.borderWidth = self.edgeWidth;
}
- (void)layout {
  [super layout];
  self.layer.cornerRadius = self.radius < 0 ? self.bounds.size.height / 2 : self.radius;
}
@end

static void shade(NSView *view, CGFloat alpha, CGFloat radius, CGFloat y) {
  view.wantsLayer = YES;
  NSShadow *cast = [NSShadow new];
  cast.shadowColor = black(alpha);
  cast.shadowBlurRadius = radius;
  // AppKit hands the offset to the layer as it is, and a flipped view flips its layer.
  cast.shadowOffset = CGSizeMake(0, view.flipped ? y : -y);
  view.shadow = cast;
}

/// The background of a card, over the window's material.
static Shape *card(NSArray<NSView *> *views, CGFloat padding, CGFloat spacing) {
  Shape *box = [Shape of:views spacing:spacing x:padding y:padding];
  box.orientation = NSUserInterfaceLayoutOrientationVertical;
  box.alignment = NSLayoutAttributeLeading;
  box.distribution = NSStackViewDistributionFill;
  box.radius = 12;
  box.fill = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
    return white([[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua] ? 0.08 : 0.72);
  }];
  box.edge = [NSColor.labelColor colorWithAlphaComponent:0.05];
  box.edgeWidth = 0.5;
  shade(box, 0.05, 2, 1);
  defi_widen(box, WIDTH);
  return box;
}

static NSImageView *symbol(NSString *name, CGFloat size, NSFontWeight weight, NSColor *color) {
  NSImageSymbolConfiguration *shape = [NSImageSymbolConfiguration configurationWithPointSize:size weight:weight];
  NSImageView *view = [NSImageView imageViewWithImage:[[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil] imageWithSymbolConfiguration:shape]];
  view.contentTintColor = color;
  view.accessibilityElement = NO;
  return view;
}

/// The white symbol on a colored square in front of a row.
@interface Icon : NSView
@end
@implementation Icon { NSColor *tint; CAGradientLayer *face; }
- (instancetype)initWithSymbol:(NSString *)name color:(NSColor *)color side:(CGFloat)side {
  self = [super initWithFrame:CGRectMake(0, 0, side, side)];
  self.wantsLayer = YES;
  tint = color;
  face = [CAGradientLayer layer];
  face.frame = self.bounds;
  face.zPosition = -1;
  face.cornerRadius = side / 4;
  face.cornerCurve = kCACornerCurveContinuous;
  [self.layer addSublayer:face];
  CGFloat inner = side * 0.62;
  NSImageView *picture = symbol(name, 40, NSFontWeightRegular, NSColor.whiteColor);
  picture.imageScaling = NSImageScaleProportionallyUpOrDown;
  // The drawing fills the square: at 40 pt, its image leaves some 9 pt around it.
  CGSize size = picture.image.size;
  CGFloat scale = inner / (MAX(size.width, size.height) - 9);
  picture.frame = defi_centered(CGSizeMake(size.width * scale, size.height * scale), self.bounds);
  [self addSubview:picture];
  defi_widen(self, side);
  [self.heightAnchor constraintEqualToConstant:side].active = YES;
  return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
  NSColor *base = [tint colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  // The system's gradient of a color: lighter at the top.
  face.colors = @[(__bridge id)base.CGColor, (__bridge id)[base blendedColorWithFraction:0.24 ofColor:NSColor.whiteColor].CGColor];
}
@end

static NSTextField *text(NSString *words, NSFont *font, NSColor *color, CGFloat width) {
  NSTextField *label = defi_label(words, font, color);
  if (width) label.preferredMaxLayoutWidth = width;
  return label;
}

static NSStackView *titled(NSView *title, NSString *detail, NSFontTextStyle style, CGFloat spacing, CGFloat width) {
  NSStackView *both = defi_column(@[title, text(detail, styled(style, NSFontWeightRegular), NSColor.secondaryLabelColor, width)], NSLayoutAttributeLeading, spacing);
  defi_widen(both, width);
  return both;
}

static NSStackView *heading(NSString *title, NSString *detail, CGFloat spacing, CGFloat width) {
  return titled(text(title, styled(NSFontTextStyleTitle2, NSFontWeightSemibold), nil, 0), detail, NSFontTextStyleCallout, spacing + 1, width);
}

static NSButton *small(NSString *title, BOOL prominent, dispatch_block_t press) {
  DefiButton *button = [DefiButton title:title press:press];
  button.controlSize = NSControlSizeSmall;
  button.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
  if (prominent) button.bezelColor = NSColor.controlAccentColor;
  // SwiftUI pads a small button less.
  defi_widen(button, button.intrinsicContentSize.width - 4);
  return button;
}

/// An icon, a title over its detail, and what goes at the end.
static NSStackView *row(Icon *icon, NSView *title, NSString *detail, CGFloat spacing, NSView *end, CGFloat y) {
  CGFloat width = WIDTH - 28 - 40 - (end ? [end alignmentRectForFrame:(CGRect){.size = end.fittingSize}].size.width + 32 : 0);
  NSStackView *words = titled(title, detail, NSFontTextStyleCaption1, spacing, width);
  NSStackView *all = [NSStackView stackViewWithViews:end ? @[icon, words, end] : @[icon, words]];
  all.spacing = 12;
  if (end) [all setCustomSpacing:32 afterView:words];
  all.edgeInsets = NSEdgeInsetsMake(y, 14, y, 14);
  pad(all, y);
  defi_widen(all, WIDTH);
  return all;
}

static NSTextField *rowTitle(NSString *title) { return text(title, styled(NSFontTextStyleCallout, NSFontWeightSemibold), nil, 0); }

static NSView *divider(void) {
  Shape *line = [Shape of:@[] spacing:0 x:0 y:0];
  line.radius = 0;
  line.fill = NSColor.separatorColor;
  NSView *room = [NSView new];
  [room addSubview:line];
  line.translatesAutoresizingMaskIntoConstraints = NO;
  defi_widen(room, WIDTH);
  [NSLayoutConstraint activateConstraints:@[[room.heightAnchor constraintEqualToConstant:1], [line.heightAnchor constraintEqualToConstant:1],
    [line.leadingAnchor constraintEqualToAnchor:room.leadingAnchor constant:54], [line.trailingAnchor constraintEqualToAnchor:room.trailingAnchor],
    [line.topAnchor constraintEqualToAnchor:room.topAnchor]]];
  return room;
}

/// Slides and fades by itself, without touching where the view is.
static void slide(NSView *view, CGFloat from, CGFloat to, BOOL enters, double seconds, double damping, dispatch_block_t done) {
  view.wantsLayer = YES;
  BOOL moves = defi_animates(YES);
  CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @(enters ? 0 : 1);
  fade.toValue = @(enters ? 1 : 0);
  fade.duration = moves ? seconds : 0.16;
  fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  fade.fillMode = kCAFillModeForwards;
  fade.removedOnCompletion = enters;
  [CATransaction begin];
  if (done) CATransaction.completionBlock = done;
  [view.layer addAnimation:fade forKey:@"fade"];
  if (moves) {
    CASpringAnimation *spring = [[CASpringAnimation alloc] initWithPerceptualDuration:seconds bounce:1 - damping];
    spring.keyPath = @"transform.translation.x";
    spring.fromValue = @(from);
    spring.toValue = @(to);
    spring.fillMode = kCAFillModeForwards;
    spring.removedOnCompletion = enters;
    [view.layer addAnimation:spring forKey:@"slide"];
  }
  [CATransaction commit];
}

#pragma mark Drawings

/// A picture whose origin is its top left corner. Blurs of shadows count pixels, whatever the scale of the context.
static CGImageRef render(CGSize size, CGFloat scale, void (^draw)(CGContextRef)) {
  static CGColorSpaceRef space;
  if (!space) space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(NULL, (size_t)ceil(size.width * scale), (size_t)ceil(size.height * scale), 8, 0, space, (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little);
  if (!c) return NULL;
  CGContextTranslateCTM(c, 0, ceil(size.height * scale));
  CGContextScaleCTM(c, scale, -scale);
  draw(c);
  CGImageRef image = CGBitmapContextCreateImage(c);
  CGContextRelease(c);
  return (CGImageRef)CFAutorelease(image);
}

static void blit(CGContextRef c, id image, CGRect rect) {
  CGContextSaveGState(c);
  CGContextTranslateCTM(c, 0, 2 * CGRectGetMidY(rect));
  CGContextScaleCTM(c, 1, -1);
  CGContextDrawImage(c, rect, (__bridge CGImageRef)image);
  CGContextRestoreGState(c);
}

static void trace(CGContextRef c, CGRect rect, CGFloat radius) {
  radius = MIN(radius, MIN(rect.size.width, rect.size.height) / 2);
  CGPathRef path = CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
  CGContextAddPath(c, path);
  CGPathRelease(path);
}
static void fill(CGContextRef c, CGRect rect, CGFloat radius, NSColor *color) {
  trace(c, rect, radius);
  CGContextSetFillColorWithColor(c, color.CGColor);
  CGContextFillPath(c);
}
static void ring(CGContextRef c, CGRect rect, CGFloat radius, NSColor *color, CGFloat width) {
  trace(c, rect, radius);
  CGContextSetStrokeColorWithColor(c, color.CGColor);
  CGContextSetLineWidth(c, width);
  CGContextStrokePath(c);
}
static void cast(CGContextRef c, CGFloat scale, CGFloat alpha, CGFloat radius, CGFloat y) {
  CGContextSetShadowWithColor(c, CGSizeMake(0, -y * scale), 2 * radius * scale, black(alpha).CGColor);
}
static void gradient(CGContextRef c, NSArray<NSColor *> *colors, CGPoint from, CGPoint to, CGFloat radius) {
  NSMutableArray *refs = [NSMutableArray new];
  for (NSColor *color in colors) [refs addObject:(__bridge id)color.CGColor];
  CGGradientRef blend = CGGradientCreateWithColors(NULL, (__bridge CFArrayRef)refs, NULL);
  if (radius) CGContextDrawRadialGradient(c, blend, from, 0, to, radius, 0);
  else CGContextDrawLinearGradient(c, blend, from, to, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
  CGGradientRelease(blend);
}

/// A dark app window: traffic lights, a sidebar and a tinted header.
static void mock(CGContextRef c, CGFloat scale, CGRect r, CGFloat radius, NSColor *tint, BOOL casts, CGFloat dot) {
  if (!dot) dot = MIN(7, r.size.height / 14);
  CGContextSaveGState(c);
  if (casts) cast(c, scale, 0.45, 10, 4);
  fill(c, r, radius, rgb(0x1e1f24, 1));
  CGContextRestoreGState(c);
  CGContextSaveGState(c);
  trace(c, r, radius);
  CGContextClip(c);
  CGFloat side = r.size.width * 0.26, left = r.origin.x, top = r.origin.y + dot * 4;
  fill(c, CGRectMake(left, r.origin.y, side, r.size.height), 0, white(0.05));
  uint32_t lights[] = {0xff5f57, 0xfebc2e, 0x28c840};
  for (int i = 0; i < 3; i++) fill(c, CGRectMake(left + dot * 1.3 + i * dot * 1.45, r.origin.y + dot * 1.3, dot, dot), dot / 2, rgb(lights[i], 1));
  for (int i = 0; i < 4; i++) {
    CGRect item = CGRectMake(left + dot * 1.3, top + i * dot * 1.9, side - dot * 2.6, dot * 0.8);
    if (CGRectGetMaxY(item) >= CGRectGetMaxY(r) - dot) break;
    fill(c, item, dot * 0.4, white(i ? 0.1 : 0.22));
  }
  CGRect content = CGRectMake(left + side + dot * 1.4, top, r.size.width - side - dot * 2.8, CGRectGetMaxY(r) - top - dot);
  CGFloat hero = MIN(dot * 6, content.size.height * 0.4);
  fill(c, CGRectMake(content.origin.x, top, content.size.width, hero), dot * 0.8, [tint colorWithAlphaComponent:0.4]);
  for (int i = 0; i < 3; i++) {
    CGRect bar = CGRectMake(content.origin.x, top + hero + dot * 1.4 + i * dot * 1.5, content.size.width * (i == 2 ? 0.55 : 0.9), dot * 0.7);
    if (CGRectGetMaxY(bar) >= CGRectGetMaxY(content)) break;
    fill(c, bar, dot * 0.35, white(0.1));
  }
  CGContextRestoreGState(c);
}

static NSArray<NSColor *> *tints(void) { return @[NSColor.systemGreenColor, NSColor.systemBlueColor, NSColor.systemOrangeColor, NSColor.systemPurpleColor, NSColor.systemPinkColor]; }

/// Draws `frame` for a time, and again on each refresh while `runs` says so and its window is in front.
@interface TourCanvas : DefiFlipped {
 @public
  double clock;
}
@property (copy) void (^draws)(CGContextRef c, CGSize size, CGFloat scale, double clock);
/// Whether another picture follows; none for a still one.
@property (copy) BOOL (^runs)(double seconds);
- (void)wake;
@end
@implementation TourCanvas { CADisplayLink *link; double last; }
- (BOOL)wantsUpdateLayer { return YES; }
- (BOOL)accessibilityElement { return NO; }
- (void)updateLayer {
  CGFloat scale = self.window.backingScaleFactor ?: 2;
  self.layer.contentsScale = scale;
  self.layer.contents = (__bridge id)render(self.bounds.size, scale, ^(CGContextRef c) { self.draws(c, self.bounds.size, scale, self->clock); });
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [link invalidate];
  link = nil;
  [NSNotificationCenter.defaultCenter removeObserver:self];
  if (!self.window) return;
  link = [self displayLinkWithTarget:self selector:@selector(step:)];
  link.paused = YES;
  [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(wake) name:name object:self.window];
  [self wake];
}
- (void)wake {
  last = 0;
  link.paused = !self.runs || !self.window.keyWindow;
}
- (void)step:(CADisplayLink *)now {
  double seconds = last ? MIN(now.targetTimestamp - last, 0.1) : 0;
  last = now.targetTimestamp;
  clock += seconds;
  if (!self.runs(seconds)) link.paused = YES;
  self.needsDisplay = YES;
}
@end

static double smooth(double x, double from, double to) {
  double u = MIN(MAX((x - from) / (to - from), 0), 1);
  return u * u * (3 - 2 * u);
}

/// Fades the strip out at both sides.
static void fadeSides(NSView *view, CGFloat edge) {
  CAGradientLayer *mask = [CAGradientLayer layer];
  mask.frame = view.bounds;
  mask.startPoint = CGPointMake(0, 0.5); mask.endPoint = CGPointMake(1, 0.5);
  id none = (__bridge id)NSColor.clearColor.CGColor, all = (__bridge id)NSColor.blackColor.CGColor;
  mask.colors = @[none, all, all, none];
  mask.locations = @[@0, @(edge), @(1 - edge), @1];
  view.layer.mask = mask;
}

#pragma mark Stages

/// The night sky every drawing stands on, in the dark appearance it needs, inside a luminous edge.
@interface TourStage : DefiFlipped { @public DefiFlipped *inside; }
@end
@implementation TourStage
- (instancetype)initWithHeight:(CGFloat)height light:(CGFloat)light alpha:(CGFloat)alpha rises:(BOOL)rises {
  CGRect all = CGRectMake(0, 0, WIDTH, height);
  self = [super initWithFrame:all];
  self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  self.accessibilityElement = NO;
  shade(self, 0.22, 14, 6);
  CGPathRef path = CGPathCreateWithRoundedRect(all, 16, 16, NULL);
  self.layer.shadowPath = path;
  CGPathRelease(path);
  defi_widen(self, WIDTH);
  [self.heightAnchor constraintEqualToConstant:height].active = YES;
  inside = [[DefiFlipped alloc] initWithFrame:all];
  inside.wantsLayer = YES;
  inside.layer.cornerRadius = 16;
  inside.layer.cornerCurve = kCACornerCurveContinuous;
  inside.layer.masksToBounds = YES;
  [self addSubview:inside];
  TourCanvas *sky = [[TourCanvas alloc] initWithFrame:all];
  sky.wantsLayer = YES;
  sky.draws = ^(CGContextRef c, CGSize s, CGFloat scale, double clock) {
    gradient(c, @[rgb(0x0a1024, 1), rgb(0x0c1a3d, 1), rgb(0x0b0a16, 1)], CGPointZero, CGPointMake(s.width, s.height), 0);
    struct { uint32_t hex; CGFloat alpha, x, y, radius; } glows[] = {{0x1d4fd8, 0.8, 0.15, 1.05, 340}, {0x2b6df2, 0.7, 0.9, 0, 300}, {0x54afff, 0.35, 0.62, 0.62, 220}};
    for (int i = 0; i < 3; i++) {
      CGPoint at = CGPointMake(s.width * glows[i].x, s.height * glows[i].y);
      gradient(c, @[rgb(glows[i].hex, glows[i].alpha), rgb(glows[i].hex, 0)], at, at, glows[i].radius);
    }
  };
  [inside addSubview:sky];
  if (light) {
    NSView *columns = defi_columns_light(WIDTH, light, rises);
    columns.alphaValue = alpha;
    columns.frameOrigin = CGPointMake(0, height - light);
    [inside addSubview:columns];
  }
  TourCanvas *edge = [[TourCanvas alloc] initWithFrame:all];
  edge.wantsLayer = YES;
  edge.draws = ^(CGContextRef c, CGSize s, CGFloat scale, double clock) {
    trace(c, all, 16);
    trace(c, CGRectInset(all, 0.75, 0.75), 15.25);
    CGContextEOClip(c);
    gradient(c, @[white(0.24), white(0.06)], CGPointZero, CGPointMake(0, s.height), 0);
  };
  [self addSubview:edge];
  return self;
}
- (TourCanvas *)canvas:(CGRect)frame draw:(void (^)(CGContextRef, CGSize, CGFloat, double))draw {
  TourCanvas *canvas = [[TourCanvas alloc] initWithFrame:frame];
  canvas.wantsLayer = YES;
  canvas.draws = draw;
  [inside addSubview:canvas];
  return canvas;
}
/// Puts a view of its own size on the stage; `y` counts from the bottom when negative.
- (void)put:(NSView *)view x:(CGFloat)x y:(CGFloat)y {
  view.translatesAutoresizingMaskIntoConstraints = NO;
  [inside addSubview:view];
  [NSLayoutConstraint activateConstraints:@[
    x ? [view.trailingAnchor constraintEqualToAnchor:inside.trailingAnchor constant:-x] : [view.centerXAnchor constraintEqualToAnchor:inside.centerXAnchor],
    y < 0 ? [view.bottomAnchor constraintEqualToAnchor:inside.bottomAnchor constant:y] : y > 0 ? [view.topAnchor constraintEqualToAnchor:inside.topAnchor constant:y] : [view.centerYAnchor constraintEqualToAnchor:inside.centerYAnchor]]];
}
@end

/// The pictures of the windows of a strip, with room for their shadows: only their places change.
static NSArray *mocks(CGSize size, CGFloat radius, CGFloat scale, BOOL casts, CGFloat dot) {
  NSMutableArray *all = [NSMutableArray new];
  CGFloat room = casts ? 32 : 0;
  for (NSColor *tint in tints())
    [all addObject:(__bridge id)render(CGSizeMake(size.width + 2 * room, size.height + 2 * room), scale, ^(CGContextRef c) { mock(c, scale, (CGRect){{room, room}, size}, radius, tint, casts, dot); })];
  return all;
}

static TourStage *welcomeStage(void) {
  const double period = 7;
  TourStage *stage = [[TourStage alloc] initWithHeight:244 light:190 alpha:0.6 rises:YES];
  __block NSArray *windows;
  __block CGFloat drawn = 0;
  TourCanvas *strip = [stage canvas:CGRectMake(0, 20, WIDTH, 204) draw:^(CGContextRef c, CGSize s, CGFloat scale, double clock) {
    CGSize one = CGSizeMake(228, 152);
    if (drawn != scale) { windows = mocks(one, 11, scale, YES, 6.5); drawn = scale; }
    double p = fmod(clock, period) / period, travel = smooth(p, 0.08, 0.24) + smooth(p, 0.35, 0.51) - smooth(p, 0.61, 0.77) - smooth(p, 0.83, 0.96);
    CGFloat pitch = one.width + 14, left = s.width / 2 - one.width / 2 - pitch * (1 + travel);
    for (int i = 0; i < 5; i++) {
      CGRect r = {{left + i * pitch, (s.height - one.height) / 2 - 12}, one};
      if (CGRectGetMaxX(r) <= -24 || r.origin.x >= s.width + 24) continue;
      double focus = MAX(0, 1 - fabs(i - (1 + travel)));
      blit(c, windows[i], CGRectInset(r, -32, -32));
      if (focus > 0.02) ring(c, CGRectInset(r, -2, -2), 13, white(0.95 * focus), 2.2);
      if (focus < 0.98) fill(c, r, 11, black(0.32 * (1 - focus)));
    }
  }];
  fadeSides(strip, 0.09);
  if (defi_animates(YES)) strip.runs = ^BOOL(double seconds) { return YES; };
  NSMutableArray *tags = [NSMutableArray new];
  for (NSArray *tag in @[@[@"rectangle.split.3x1", @"120fps Strip"], @[@"square.stack.3d.up", @"Workspaces"], @[@"hand.draw", @"Keyboard & Trackpad"]]) {
    Shape *pill = [Shape of:@[symbol(tag[0], 10.5, NSFontWeightSemibold, rgb(0x70beff, 1)), text(defi_say(tag[1]), styled(NSFontTextStyleCaption1, NSFontWeightMedium), white(0.88), 0)] spacing:5 x:10 y:5];
    pill.fill = black(0.36);
    pill.edge = white(0.14);
    pill.edgeWidth = 0.75;
    [tags addObject:pill];
  }
  [stage put:[Shape of:tags spacing:8 x:0 y:0] x:0 y:-12];
  return stage;
}

static Shape *permissionBadge(NSString *title, NSString *name, BOOL granted) {
  NSColor *green = NSColor.systemGreenColor;
  Shape *badge = [Shape of:@[symbol(granted ? @"checkmark.circle.fill" : name, 13, NSFontWeightSemibold, granted ? green : white(0.8)),
    text(title, styled(NSFontTextStyleCallout, NSFontWeightMedium), white(granted ? 1 : 0.86), 0)] spacing:7 x:12 y:6];
  badge.fill = granted ? [green colorWithAlphaComponent:0.22] : black(0.32);
  badge.edge = granted ? [green colorWithAlphaComponent:0.6] : white(0.16);
  badge.edgeWidth = 1;
  return badge;
}

static TourStage *permissionsStage(TourState *state, BOOL compact, BOOL rises) {
  TourStage *stage = [[TourStage alloc] initWithHeight:compact ? 116 : 162 light:compact ? 100 : 140 alpha:0.55 rises:rises];
  BOOL waits = !state->granted && defi_animates(YES);
  CGFloat icon = compact ? 48 : 68, halo = compact ? 64 : 82, side = waits ? halo : icon;
  DefiFlipped *middle = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, side, side)];
  middle.wantsLayer = YES;
  defi_widen(middle, side);
  [middle.heightAnchor constraintEqualToConstant:side].active = YES;
  if (waits) {
    // A breath of light while macOS has not granted Accessibility: the blurred shadow of a circle drawn out of sight.
    CGFloat room = halo + 84;
    CALayer *glow = [CALayer layer];
    glow.frame = CGRectMake(-42, -42, room, room);
    glow.contents = (__bridge id)render(CGSizeMake(room, room), 2, ^(CGContextRef c) {
      CGContextSetShadowWithColor(c, CGSizeMake(room * 2, 0), 2 * 14 * 2, rgb(0x2b6df2, 1).CGColor);
      fill(c, CGRectMake(42 - room, 42, halo, halo), halo / 2, NSColor.blackColor);
    });
    glow.opacity = 0.12f;
    CABasicAnimation *breath = [CABasicAnimation animationWithKeyPath:@"opacity"], *swell = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    breath.fromValue = @0.12; breath.toValue = @0.32;
    swell.fromValue = @0.95; swell.toValue = @1.15;
    CAAnimationGroup *pulse = [CAAnimationGroup animation];
    pulse.animations = @[breath, swell];
    pulse.duration = 2.2;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [glow addAnimation:pulse forKey:@"pulse"];
    [middle.layer addSublayer:glow];
  }
  NSImageView *app = defi_app_picture(icon);
  shade(app, 0.38, 14, 5);
  NSImageView *shield = symbol(state->granted && state->captures ? @"checkmark.shield.fill" : @"lock.shield.fill", compact ? 19 : 24, NSFontWeightRegular, nil);
  shield.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor, state->granted ? NSColor.systemGreenColor : rgb(0x2b6df2, 1)]];
  shade(shield, 0.35, 4, 2);
  for (NSView *view in @[app, shield]) { view.translatesAutoresizingMaskIntoConstraints = NO; [middle addSubview:view]; }
  [NSLayoutConstraint activateConstraints:@[[app.trailingAnchor constraintEqualToAnchor:middle.trailingAnchor], [app.bottomAnchor constraintEqualToAnchor:middle.bottomAnchor],
    [shield.trailingAnchor constraintEqualToAnchor:middle.trailingAnchor constant:6], [shield.bottomAnchor constraintEqualToAnchor:middle.bottomAnchor constant:-2]]];
  NSStackView *badges = [NSStackView stackViewWithViews:@[permissionBadge(state->access, @"accessibility", state->granted), permissionBadge(defi_say(@"Screen Recording"), @"record.circle", state->captures)]];
  badges.spacing = 10;
  [stage put:defi_column(@[middle, badges], NSLayoutAttributeCenterX, compact ? 8 : 14) x:0 y:0];
  return stage;
}

/// Where the example strip is on its way: the focused column, how widened, how far into the Overview, the workspace.
static void drawPlayground(CGContextRef c, CGSize s, CGFloat scale, const double *at) {
  double focused = at[0], overview = at[2], shown = at[3], zoom = 1 - 0.36 * overview;
  CGFloat gap = 12 * zoom, base = s.width * 0.42 * zoom, height = (s.height - 46) * zoom, pitch = height + (overview > 0.02 ? 12 : 26);
  CGFloat widths[4], xs[4], top = (s.height - height) / 2 - overview * 14, radius = 10 * zoom;
  for (int i = 0; i < 4; i++) {
    widths[i] = base * (1 + at[1] * 0.42 * MAX(0, 1 - fabs(i - focused)));
    xs[i] = i ? xs[i - 1] + widths[i - 1] + gap : 0;
  }
  int low = (int)MAX(0, MIN(3, floor(focused))), high = (int)MAX(0, MIN(3, ceil(focused)));
  CGFloat a = xs[low] + widths[low] / 2, b = xs[high] + widths[high] / 2, shift = s.width / 2 - (a + (b - a) * (focused - low));
  NSArray *palettes = @[tints(), @[NSColor.systemTealColor, NSColor.systemPinkColor, NSColor.systemIndigoColor, NSColor.systemYellowColor]];
  for (int w = 0; w < 2; w++) {
    CGFloat y = top + (w - shown) * pitch;
    if (y + height <= -10 || y >= s.height + 10) continue;
    double active = MAX(0, 1 - fabs(w - shown));
    for (int i = 0; i < 4; i++) {
      CGRect r = CGRectMake(xs[i] + shift, y, widths[i], height);
      if (CGRectGetMaxX(r) <= -30 || r.origin.x >= s.width + 30) continue;
      double focus = MAX(0, 1 - fabs(i - focused)) * active;
      CGContextSaveGState(c);
      CGContextSetAlpha(c, overview > 0.02 ? MAX(0.65, active) : 1);
      mock(c, scale, r, radius, palettes[(NSUInteger)w][(NSUInteger)i], active > 0.5, 5.5 * zoom);
      if (focus > 0.02) ring(c, CGRectInset(r, -1.8, -1.8), radius + 1.8, white(0.95 * focus), 2);
      if (focus < 0.98) fill(c, r, radius, black(0.32 * (1 - focus)));
      CGContextRestoreGState(c);
    }
  }
}

static NSView *miniCap(NSString *label) {
  NSMutableAttributedString *shown = [defi_key_label(label, 11.5, NSFontWeightSemibold) mutableCopy];
  [shown enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, shown.length) options:0 usingBlock:^(NSColor *color, NSRange range, BOOL *stop) {
    if (color == NSColor.labelColor) [shown addAttribute:NSForegroundColorAttributeName value:NSColor.whiteColor range:range];
  }];
  NSTextField *words = defi_label(@"", styled(NSFontTextStyleBody, NSFontWeightRegular), nil);
  words.attributedStringValue = shown;
  Shape *cap = [Shape of:@[words] spacing:0 x:6 y:0];
  cap.radius = 5;
  cap.fill = white(0.16);
  [cap.heightAnchor constraintEqualToConstant:21].active = YES;
  [cap.widthAnchor constraintGreaterThanOrEqualToConstant:22].active = YES;
  return cap;
}

static Shape *miniSheet(NSString *held) {
  NSMutableArray *rows = [NSMutableArray new];
  for (NSArray *line in @[@[@"← →", @"Focus column"], @[@"↑ ↓", @"Switch workspace"], @[@"R", @"Cycle width"], @[@"O", @"Toggle Overview"]]) {
    NSStackView *keys = [NSStackView stackViewWithViews:@[miniCap(held), miniCap(line[0])]];
    keys.spacing = 4;
    [rows addObject:@[keys, text(defi_say(line[1]), styled(NSFontTextStyleCallout, NSFontWeightRegular), white(0.94), 0)]];
  }
  NSGridView *grid = [NSGridView gridViewWithViews:rows];
  grid.rowSpacing = 6.5;
  grid.columnSpacing = 14;
  grid.yPlacement = NSGridCellPlacementCenter;
  [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
  Shape *sheet = [Shape of:@[grid] spacing:0 x:18 y:12];
  sheet.radius = 14;
  sheet.fill = black(0.72);
  sheet.edge = white(0.22);
  sheet.edgeWidth = 0.75;
  shade(sheet, 0.45, 18, 8);
  return sheet;
}

/// How far the three fingers are, and whether they touch.
static double swiping(double phase, BOOL *touches) {
  double from = phase < 0.5 ? 0.08 : 0.58, to = from + 0.24, done = smooth(phase, from, to);
  *touches = phase >= from && phase < to;
  return phase < 0.5 ? done : 1 - done;
}

static void drawFinger(CGContextRef c, CGPoint from, CGPoint at, BOOL touches) {
  if (touches) {
    CGContextSaveGState(c);
    CGContextMoveToPoint(c, from.x, from.y);
    CGContextAddLineToPoint(c, at.x, at.y);
    CGContextSetLineWidth(c, 6);
    CGContextSetLineCap(c, kCGLineCapRound);
    CGContextReplacePathWithStrokedPath(c);
    CGContextClip(c);
    if (from.x != at.x) gradient(c, @[rgb(0x2b6df2, 0), rgb(0x2b6df2, 0.28)], from, at, 0);
    CGContextRestoreGState(c);
  }
  CGFloat halo = touches ? 8.5 : 7, dot = touches ? 4.8 : 4.2;
  CGRect tip = CGRectMake(at.x - dot, at.y - dot, dot * 2, dot * 2);
  fill(c, CGRectMake(at.x - halo, at.y - halo, halo * 2, halo * 2), halo, rgb(0x2b6df2, touches ? 0.22 : 0.12));
  fill(c, tip, dot, rgb(0x2b6df2, touches ? 0.92 : 0.6));
  ring(c, tip, dot, white(0.85), 1);
}

static TourStage *navigationStage(TourState *state, NSImage *bar) {
  const double period = 4.2;
  TourStage *stage = [[TourStage alloc] initWithHeight:176 light:0 alpha:0 rises:NO];
  NSFont *plain = defi_system_font(11, NSFontWeightRegular);
  NSColor *ink = white(0.92);
  NSMutableArray *menus = [NSMutableArray arrayWithObject:symbol(@"applelogo", 11.5, NSFontWeightSemibold, ink)];
  [menus addObject:text(@"Finder", defi_system_font(11, NSFontWeightBold), ink, 0)];
  for (NSString *name in @[@"File", @"Edit"]) [menus addObject:text(defi_say(name), plain, ink, 0)];
  NSImageView *item = [NSImageView imageViewWithImage:bar];
  item.imageScaling = NSImageScaleAxesIndependently;
  item.contentTintColor = ink;
  defi_widen(item, bar.size.width * 1.25);
  [item.heightAnchor constraintEqualToConstant:bar.size.height * 1.25].active = YES;
  Shape *own = [Shape of:@[item] spacing:0 x:6 y:2];
  own.fill = rgb(0x2b6df2, 0.45);
  own.edge = rgb(0x70beff, 0.9);
  own.edgeWidth = 1;
  [own setHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSTextField *time = text(@"9:41", [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular], ink, 0);
  Shape *strip = [Shape of:@[] spacing:12 x:14 y:0];
  strip.radius = 0;
  strip.fill = black(0.36);
  for (NSView *view in menus) [strip addView:view inGravity:NSStackViewGravityLeading];
  for (NSView *view in @[own, symbol(@"wifi", 11, NSFontWeightRegular, ink), symbol(@"battery.75percent", 11, NSFontWeightRegular, ink), time]) [strip addView:view inGravity:NSStackViewGravityTrailing];
  defi_widen(strip, WIDTH);
  [strip.heightAnchor constraintEqualToConstant:27].active = YES;

  Shape *mod = [Shape of:@[text(state->held, defi_system_font(11, NSFontWeightSemibold), NSColor.whiteColor, 0)] spacing:0 x:6 y:2];
  mod.radius = 5;
  NSTextField *swipe = text(defi_say(@"+ swipe"), styled(NSFontTextStyleCaption2, NSFontWeightMedium), nil, 0);
  Shape *badge = [Shape of:@[mod, swipe] spacing:5 x:8 y:4];
  badge.fill = black(0.42);
  badge.edgeWidth = 0.75;
  void (^lit)(BOOL) = ^(BOOL on) {
    mod.fill = on ? rgb(0x2b6df2, 1) : white(0.18);
    swipe.textColor = white(on ? 0.96 : 0.7);
    badge.edge = on ? rgb(0x70beff, 0.8) : white(0.14);
  };
  lit(NO);

  const CGFloat height = 119, gap = 34;
  const CGSize screen = {height * 1.62, height}, pad = {height * 0.78 * 1.42, height * 0.78};
  const CGFloat left = (WIDTH - screen.width - gap - pad.width) / 2;
  const CGRect display = {{left, 14}, screen}, inner = CGRectInset(display, 5, 5), track = {{left + screen.width + gap, 14 + (height - pad.height) / 2 - 4}, pad};
  const CGSize one = {inner.size.width * 0.45, inner.size.height - 14};
  __block NSArray *windows;
  __block id still;
  __block CGFloat drawn = 0;
  __block BOOL was = NO;
  TourCanvas *canvas = [stage canvas:CGRectMake(0, 27, WIDTH, 149) draw:^(CGContextRef c, CGSize s, CGFloat scale, double clock) {
    if (drawn != scale) {
      drawn = scale;
      windows = mocks(one, 5.5, scale, NO, 0);
      still = (__bridge id)render(s, scale, ^(CGContextRef b) {
        CGContextSaveGState(b);
        cast(b, scale, 0.45, 12, 6);
        fill(b, display, 10, rgb(0x0d0e12, 1));
        cast(b, scale, 0.5, 12, 6);
        fill(b, track, pad.height * 0.09, rgb(0xe9eaed, 1));
        CGContextRestoreGState(b);
        CGContextSaveGState(b);
        trace(b, inner, 6);
        CGContextClip(b);
        gradient(b, @[rgb(0x14295f, 1), rgb(0x0b1330, 1)], inner.origin, CGPointMake(CGRectGetMaxX(inner), CGRectGetMaxY(inner)), 0);
        CGContextRestoreGState(b);
        CGContextSaveGState(b);
        trace(b, track, pad.height * 0.09);
        CGContextClip(b);
        gradient(b, @[rgb(0xe9eaed, 1), rgb(0xc6c8cd, 1)], track.origin, CGPointMake(track.origin.x, CGRectGetMaxY(track)), 0);
        CGContextRestoreGState(b);
        ring(b, CGRectInset(track, 0.5, 0.5), pad.height * 0.09, white(0.7), 1);
      });
    }
    blit(c, still, (CGRect){CGPointZero, s});
    double phase = fmod(clock, period) / period;
    BOOL touches;
    double travel = swiping(phase, &touches);
    CGContextSaveGState(c);
    trace(c, inner, 6);
    CGContextClip(c);
    CGFloat pitch = one.width + 5, start = CGRectGetMidX(inner) - one.width / 2 - pitch * (1 + travel);
    for (int i = 0; i < 5; i++) {
      CGRect r = {{start + i * pitch, CGRectGetMidY(inner) - one.height / 2}, one};
      blit(c, windows[i], r);
      if (i == 1 + (int)round(travel)) ring(c, CGRectInset(r, -1.5, -1.5), 7, NSColor.whiteColor, 1.8);
      else fill(c, r, 5.5, black(0.35));
    }
    CGContextRestoreGState(c);
    ring(c, display, 10, white(0.14), 1);
    for (int finger = -1; finger <= 1; finger++) {
      CGFloat spread = pad.width * 0.135, x = track.origin.x + finger * spread, y = track.origin.y + pad.height / 2 + abs(finger) * spread * 0.28;
      drawFinger(c, CGPointMake(x + pad.width * (phase < 0.5 ? 0.7 : 0.3), y), CGPointMake(x + pad.width * (0.7 - travel * 0.4), y), touches);
    }
  }];
  __weak TourCanvas *weak = canvas;
  if (defi_animates(YES)) canvas.runs = ^BOOL(double seconds) {
    TourCanvas *own = weak;
    BOOL touches;
    swiping(fmod(own ? own->clock : 0, period) / period, &touches);
    if (touches != was) lit(touches);
    was = touches;
    return YES;
  };
  else canvas->clock = period * 0.35;
  [stage put:strip x:0 y:0.001];
  [stage put:badge x:20 y:-10];
  return stage;
}

#pragma mark Keycaps

/// Goes down and glows while its key is held.
@interface KeyCap : DefiFlipped { @public uint64_t bits; }
@property (nonatomic) BOOL pressed;
@end
@implementation KeyCap { CAGradientLayer *face; CATextLayer *sign, *name; }
- (instancetype)initWithSymbol:(NSString *)key name:(NSString *)label bits:(uint64_t)flags {
  self = [super initWithFrame:CGRectMake(0, 0, 62, 50)];
  self.wantsLayer = YES;
  bits = flags;
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityStaticTextRole;
  self.accessibilityLabel = label;
  face = [CAGradientLayer layer];
  face.frame = self.bounds;
  face.cornerRadius = 11;
  face.cornerCurve = kCACornerCurveContinuous;
  face.startPoint = CGPointMake(0.5, 0); face.endPoint = CGPointMake(0.5, 1);
  face.shadowColor = NSColor.blackColor.CGColor;
  [self.layer addSublayer:face];
  sign = [self line:key font:defi_system_font(20, NSFontWeightSemibold) top:6 height:24];
  name = [self line:label font:defi_system_font(9.5, NSFontWeightMedium) top:32 height:12];
  defi_widen(self, 62);
  [self.heightAnchor constraintEqualToConstant:50].active = YES;
  return self;
}
- (CATextLayer *)line:(NSString *)words font:(NSFont *)font top:(CGFloat)top height:(CGFloat)height {
  CATextLayer *line = [CATextLayer layer];
  line.string = words;
  line.font = (__bridge CFTypeRef)font;
  line.fontSize = font.pointSize;
  line.alignmentMode = kCAAlignmentCenter;
  line.truncationMode = kCATruncationEnd;
  line.contentsScale = 2;
  line.frame = CGRectMake(1, top, 60, height);
  [face addSublayer:line];
  return line;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
  [CATransaction begin];
  CATransaction.disableActions = YES;
  [self paint];
  [CATransaction commit];
}
- (void)setPressed:(BOOL)pressed {
  if (_pressed == pressed) return;
  _pressed = pressed;
  [CATransaction begin];
  CATransaction.disableActions = NO;
  CATransaction.animationDuration = 0.16;
  CATransaction.animationTimingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{ [self paint]; }];
  [CATransaction commit];
}
- (void)paint {
  BOOL on = self.pressed, night = dark(self);
  NSColor *rest = white(night ? 0.11 : 0.92);
  face.colors = on ? @[(__bridge id)rgb(0x3a7bff, 1).CGColor, (__bridge id)rgb(0x1d4fd8, 1).CGColor] : @[(__bridge id)rest.CGColor, (__bridge id)rest.CGColor];
  face.borderColor = (on ? rgb(0x70beff, 1) : [NSColor.labelColor colorWithAlphaComponent:0.85 * (night ? 0.18 : 0.12)]).CGColor;
  face.borderWidth = on ? 1.5 : 1;
  face.shadowColor = (on ? rgb(0x2b6df2, 1) : NSColor.blackColor).CGColor;
  face.shadowOpacity = on ? 0.45f : night ? 0.35f : 0.12f;
  face.shadowRadius = on ? 8 : 3;
  face.shadowOffset = CGSizeMake(0, on ? 0.5 : 2.5);
  face.transform = on ? CATransform3DConcat(CATransform3DMakeScale(0.96, 0.96, 1), CATransform3DMakeTranslation(0, 2, 0)) : CATransform3DIdentity;
  sign.foregroundColor = (on ? NSColor.whiteColor : NSColor.labelColor).CGColor;
  name.foregroundColor = (on ? white(0.92) : night ? white(0.57) : [NSColor.blackColor colorWithAlphaComponent:0.5]).CGColor;
}
@end

#pragma mark Steps

/// Paints its layers again when the appearance changes.
@interface Foot : DefiFlipped
@property (copy) dispatch_block_t paints;
@end
@implementation Foot
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; if (self.paints) self.paints(); }
@end

/// The step that shows, and the parts a new state changes in place.
@interface Tour : NSObject <NSWindowDelegate> {
 @public
  NSWindow *window;
  DefiFlipped *root, *body;
  Foot *foot;
  NSImage *bar;
  TourState *state;
  // The tutorial's.
  TourCanvas *strip;
  double at[4], speed[4], goal[4];
  NSView *header, *mission, *veil;
  NSArray<KeyCap *> *caps;
  CALayer *filled;
  // The hold of the modifier: 0 while there is none.
  uint64_t hold, holds;
  BOOL opened;
  NSArray<CALayer *> *dots;
  CALayer *here;
  NSTimer *timer;
  id trusted;
  NSArray *monitors;
}
@end

static Tour *tour;

static NSView *missionView(Tour *t) {
  TourState *s = t->state;
  if (s->mission == MISSIONS) {
    NSStackView *words = titled(rowTitle(defi_say(@"You've got the basics")), defi_say(@"Keep playing with the strip above, or continue when you're ready."), NSFontTextStyleCaption1, 2, WIDTH - 32 - 44);
    Shape *done = [Shape of:@[[[Icon alloc] initWithSymbol:@"checkmark" color:NSColor.systemGreenColor side:32], words] spacing:12 x:0 y:10];
    t->caps = @[];
    t->filled = nil;
    return done;
  }
  NSArray *says = @[@[@"Hold to open the cheatsheet", @"Hold %@ briefly to see every shortcut anytime."], @[@"Glide between columns", @"Use Left or Right arrow while holding %@."],
    @[@"Switch workspaces", @"Use Up or Down arrow while holding %@ to move between workspaces."], @[@"Cycle column width", @"Press R while holding %@ to expand or shrink a column."],
    @[@"Zoom out to Overview", @"Press O while holding %@ to see all workspaces."]][s->mission];
  NSArray *keys = @[@[], @[@"←", @"left", @"→", @"right"], @[@"↑", @"up", @"↓", @"down"], @[@"R", @"resize"], @[@"O", @"overview"]][s->mission];
  NSMutableArray *held = [NSMutableArray new];
  for (NSArray<NSString *> *cap in s->caps) {
    NSString *name = defi_say(cap[2]);
    [held addObject:[[KeyCap alloc] initWithSymbol:cap[1] name:cap[3].length ? defi_say_with(cap[3], @[name]) : name bits:(uint64_t)cap[4].longLongValue]];
  }
  NSStackView *line = [NSStackView stackViewWithViews:held];
  line.spacing = 8;
  if (keys.count) {
    NSImageView *plus = symbol(@"plus", 12, NSFontWeightSemibold, NSColor.secondaryLabelColor);
    [line addArrangedSubview:plus];
    [line setCustomSpacing:10 afterView:held.lastObject];
    [line setCustomSpacing:10 afterView:plus];
  }
  for (NSUInteger i = 0; i < keys.count; i += 2) [line addArrangedSubview:[[KeyCap alloc] initWithSymbol:keys[i] name:defi_say(keys[i + 1]) bits:0]];
  t->caps = held;
  // Always there, so holding the modifier never moves anything.
  Shape *track = [Shape of:@[] spacing:0 x:0 y:0];
  track.fill = [NSColor.secondaryLabelColor colorWithAlphaComponent:0.09];
  track.alphaValue = keys.count ? 0 : 1;
  defi_widen(track, 132);
  [track.heightAnchor constraintEqualToConstant:4].active = YES;
  CALayer *filled = [CALayer layer];
  filled.cornerRadius = 2;
  filled.anchorPoint = CGPointZero;
  filled.bounds = CGRectMake(0, 0, 0, 4);
  filled.backgroundColor = NSColor.controlAccentColor.CGColor;
  [track.layer addSublayer:filled];
  t->filled = filled;
  NSStackView *keysAndHold = defi_column(@[line, track], NSLayoutAttributeCenterX, 8);
  defi_widen(keysAndHold, WIDTH - 32);
  return defi_column(@[titled(rowTitle(defi_say(says[0])), defi_say_with(says[1], @[s->held]), NSFontTextStyleCaption1, 2, WIDTH - 32), keysAndHold], NSLayoutAttributeLeading, 12);
}

static NSView *headerView(TourState *s) {
  BOOL done = s->mission == MISSIONS;
  NSStackView *words = heading(defi_say(@"Try Defi right here"), defi_say(done ? @"All core moves unlocked." : @"Press each shortcut on your keyboard to control the strip above."), 2, WIDTH - 110);
  NSStackView *line = [NSStackView new];
  [line addView:words inGravity:NSStackViewGravityLeading];
  if (!done) {
    DefiButton *skip = [DefiButton title:@"" press:^{ tell(@[@"skip"]); }];
    skip.bordered = NO;
    skip.attributedTitle = [[NSAttributedString alloc] initWithString:defi_say(@"Skip tutorial") attributes:@{NSFontAttributeName: styled(NSFontTextStyleCaption1, NSFontWeightMedium), NSForegroundColorAttributeName: NSColor.secondaryLabelColor}];
    [line addView:skip inGravity:NSStackViewGravityTrailing];
  }
  line.edgeInsets = NSEdgeInsetsMake(0, 0, 0, -2);
  defi_widen(line, WIDTH);
  return line;
}

/// Swaps the only view of a holder that keeps its place in a column.
static void fillHolder(NSView *holder, NSView *view, CGFloat inset) {
  [holder.subviews.copy makeObjectsPerformSelector:@selector(removeFromSuperview)];
  view.translatesAutoresizingMaskIntoConstraints = NO;
  [holder addSubview:view];
  [NSLayoutConstraint activateConstraints:@[[view.topAnchor constraintEqualToAnchor:holder.topAnchor constant:inset], [view.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor constant:inset],
    [holder.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:inset], [holder.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:inset]]];
}

static NSView *permissionRow(NSString *name, NSColor *color, NSString *title, NSString *badge, NSString *detail, BOOL granted, NSString *button, NSString *event) {
  NSStackView *head = [NSStackView stackViewWithViews:@[rowTitle(title)]];
  head.spacing = 6;
  NSView *end;
  if (granted) {
    NSColor *green = NSColor.systemGreenColor;
    Shape *pill = [Shape of:@[text(defi_say(@"Granted"), styled(NSFontTextStyleCaption1, NSFontWeightSemibold), green, 0)] spacing:0 x:9 y:4];
    pill.fill = [green colorWithAlphaComponent:0.14];
    end = pill;
  } else {
    Shape *pill = [Shape of:@[text(defi_say(badge), styled(NSFontTextStyleCaption2, NSFontWeightMedium), NSColor.secondaryLabelColor, 0)] spacing:0 x:6 y:1.5];
    pill.fill = NSColor.quaternaryLabelColor;
    [head addArrangedSubview:pill];
    end = small(defi_say(button), YES, ^{ tell(@[event]); });
  }
  return row([[Icon alloc] initWithSymbol:granted ? @"checkmark" : name color:granted ? NSColor.systemGreenColor : color side:28], head, detail, 2.5, end, 11);
}

static NSView *rivalsCard(TourState *s) {
  NSMutableArray *names = [NSMutableArray new];
  for (NSArray *rival in s->rivals) [names addObject:rival[2]];
  BOOL one = names.count == 1;
  NSStackView *quits = [NSStackView new];
  quits.spacing = 6;
  for (NSArray *rival in [s->rivals subarrayWithRange:NSMakeRange(0, MIN(names.count, 2))])
    [quits addArrangedSubview:small(one ? defi_say(@"Quit") : defi_say_with(@"Quit %@", @[rival[2]]), NO, ^{ tell(@[@"quit", rival[1]]); })];
  NSString *title = defi_say_with(one ? @"%@ is running" : @"%@ are running", @[[NSListFormatter localizedStringByJoiningStrings:names]]);
  return card(@[row([[Icon alloc] initWithSymbol:@"exclamationmark.triangle.fill" color:NSColor.systemOrangeColor side:28], rowTitle(title),
    defi_say(@"Another window manager can fight Defi over window sizes and shortcuts. Quit it while using Defi to avoid layout glitches."), 2, quits, 9)], 0, 0);
}

@implementation Tour
- (instancetype)initWithBar:(NSImage *)image {
  self = [super init];
  bar = image;
  root = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, 620, 528)];
  root.wantsLayer = YES;
  body = [[DefiFlipped alloc] initWithFrame:CGRectMake(24, 22, WIDTH, 446)];
  foot = [[Foot alloc] initWithFrame:CGRectMake(24, 484, WIDTH, 28)];
  for (NSView *view in @[body, foot]) { view.wantsLayer = YES; [root addSubview:view]; }
  [self addDots];
  __weak Tour *me = self;
  foot.paints = ^{ [me paintDots:NO]; };
  return self;
}

- (NSView *)stepAgain:(BOOL)again {
  TourState *s = state;
  if (s->step == 0) {
    NSImageView *app = defi_app_picture(58);
    shade(app, 0.22, 10, 4);
    NSTextField *words = text(defi_say(@"Your windows glide side by side on a continuous scrolling strip, so every app keeps its space."), styled(NSFontTextStyleCallout, NSFontWeightRegular), NSColor.secondaryLabelColor, 440);
    words.alignment = NSTextAlignmentCenter;
    NSStackView *said = defi_column(@[text(defi_say(@"Welcome to Defi"), styled(NSFontTextStyleTitle1, NSFontWeightSemibold), nil, 0), words], NSLayoutAttributeCenterX, 5);
    return defi_column(@[defi_column(@[app, said], NSLayoutAttributeCenterX, 10), welcomeStage()], NSLayoutAttributeCenterX, 18);
  }
  if (s->step == 1) {
    BOOL compact = s->rivals.count;
    NSView *words = heading(defi_say(@"Two quick permissions"), defi_say_with(@"%@ lets Defi arrange windows. Screen Recording is optional for smooth 120fps motion and Overview previews.", @[s->access]), 4, WIDTH);
    NSView *rows = card(@[
      permissionRow(@"accessibility", NSColor.systemBlueColor, s->access, s->limited ? @"Limited" : @"Required", s->detail, s->granted, s->limited ? @"Fix…" : @"Grant…", @"accessibility"),
      divider(),
      permissionRow(@"record.circle", NSColor.systemOrangeColor, defi_say(@"Screen Recording"), @"Optional",
        defi_say(@"Used only for 120fps window animations and Overview previews. macOS calls this \"Screen & System Audio Recording\", but Defi never records audio."), s->captures, @"Grant…", @"screen")], 0, 0);
    NSMutableArray *all = [NSMutableArray arrayWithObjects:permissionsStage(s, compact, !again), words, rows, nil];
    if (compact) [all addObject:rivalsCard(s)];
    return defi_column(all, NSLayoutAttributeLeading, compact ? 11 : 16);
  }
  if (s->step == TUTORIAL) return [self tutorial];
  NSString *held = s->held;
  NSButton *settings = small(defi_say(@"Open Settings…"), NO, ^{ tell(@[@"settings"]); });
  NSView *tips = card(@[
    row([[Icon alloc] initWithSymbol:@"hand.draw" color:NSColor.systemTealColor side:28], rowTitle(defi_say_with(@"Trackpad gestures use %@ by default", @[held])),
      defi_say_with(@"Hold %@ while swiping, or set the modifier to None in Mouse & Trackpad.", @[held]), 2, nil, 10),
    divider(),
    row([[Icon alloc] initWithSymbol:@"menubar.rectangle" color:NSColor.systemBlueColor side:28], rowTitle(defi_say(@"Right-click the menu bar for Settings")),
      defi_say(@"Left-click any workspace pill to switch. Right-click for workspaces, Settings (⌘,), or Quit."), 2, nil, 10),
    divider(),
    row([[Icon alloc] initWithSymbol:@"slider.horizontal.3" color:NSColor.systemIndigoColor side:28], rowTitle(defi_say(@"Make it yours")),
      defi_say(@"Customize your shortcuts, Mod key, borders, and trackpad preferences."), 2, settings, 10)], 0, 0);
  return defi_column(@[navigationStage(s, bar), heading(defi_say(@"You're ready to roll"), defi_say(@"A couple of quick tips, then make Defi yours."), 3, WIDTH), tips], NSLayoutAttributeLeading, 14);
}

- (NSView *)tutorial {
  TourStage *stage = [[TourStage alloc] initWithHeight:184 light:140 alpha:0.45 rises:YES];
  __weak Tour *me = self;
  strip = [stage canvas:CGRectMake(0, 0, WIDTH, 184) draw:^(CGContextRef c, CGSize s, CGFloat scale, double clock) {
    Tour *t = me;
    if (t) drawPlayground(c, s, scale, t->at);
  }];
  strip.runs = ^BOOL(double seconds) { return [me advance:seconds]; };
  fadeSides(strip, 0.07);
  Shape *shade = [Shape of:@[] spacing:0 x:0 y:0];
  shade.radius = 0;
  shade.fill = black(0.28);
  shade.translatesAutoresizingMaskIntoConstraints = YES;
  shade.frame = stage->inside.bounds;
  veil = [[DefiFlipped alloc] initWithFrame:stage->inside.bounds];
  veil.wantsLayer = YES;
  [veil addSubview:shade];
  Shape *sheet = miniSheet(state->held);
  sheet.translatesAutoresizingMaskIntoConstraints = NO;
  [veil addSubview:sheet];
  [NSLayoutConstraint activateConstraints:@[[sheet.centerXAnchor constraintEqualToAnchor:veil.centerXAnchor], [sheet.centerYAnchor constraintEqualToAnchor:veil.centerYAnchor]]];
  [stage->inside addSubview:veil];
  veil.hidden = !state->sheet;
  [self aim];
  for (int i = 0; i < 4; i++) { at[i] = goal[i]; speed[i] = 0; }
  header = [NSView new];
  fillHolder(header, headerView(state), 0);
  mission = card(@[], 0, 0);
  fillHolder(mission, missionView(self), 16);
  return defi_column(@[stage, header, mission], NSLayoutAttributeLeading, 14);
}

- (void)aim {
  goal[0] = state->column; goal[1] = state->widened; goal[2] = state->overview; goal[3] = state->workspace;
}
/// One frame of a spring that settles in 0.36 s. Whether it still moves.
- (BOOL)advance:(double)seconds {
  BOOL still = !defi_animates(YES), moves = NO;
  const double pull = pow(2 * M_PI / 0.36, 2), drag = 4 * M_PI * 0.84 / 0.36;
  for (int i = 0; i < 4; i++) {
    for (double left = seconds; left > 0 && !still; left -= 0.001) {
      double dt = MIN(left, 0.001);
      speed[i] += (pull * (goal[i] - at[i]) - drag * speed[i]) * dt;
      at[i] += speed[i] * dt;
    }
    if (still || (fabs(goal[i] - at[i]) < 0.0005 && fabs(speed[i]) < 0.01)) { at[i] = goal[i]; speed[i] = 0; } else moves = YES;
  }
  return moves;
}

- (void)take:(TourState *)next {
  TourState *was = state;
  state = next;
  if (!was || was->step != next->step) {
    NSView *old = body.subviews.lastObject, *new = [self stepAgain:NO];
    [self place:new];
    if (was) {
      CGFloat way = next->forward ? 1 : -1;
      slide(new, way * 24, 0, YES, 0.42, 0.88, nil);
      slide(old, 0, -way * 18, NO, 0.42, 0.88, ^{ [old removeFromSuperview]; });
    }
  } else if (next->step == TUTORIAL && !([next->caps isEqual:was->caps] && [next->held isEqual:was->held])) {
    [body.subviews.copy makeObjectsPerformSelector:@selector(removeFromSuperview)];
    [self place:[self stepAgain:YES]];
  } else if (next->step == 1 && ![next permits:was]) {
    CATransition *fade = [CATransition animation];
    fade.duration = 0.3;
    [body.layer addAnimation:fade forKey:@"permits"];
    [body.subviews.copy makeObjectsPerformSelector:@selector(removeFromSuperview)];
    [self place:[self stepAgain:YES]];
  } else if (next->step == TUTORIAL) [self refreshTutorial:was];
  if (!was || was->step != next->step || was->advances != next->advances || was->granted != next->granted) [self showFoot:was != nil];
}

- (void)place:(NSView *)view {
  view.translatesAutoresizingMaskIntoConstraints = NO;
  [body addSubview:view];
  [NSLayoutConstraint activateConstraints:@[[view.topAnchor constraintEqualToAnchor:body.topAnchor], [view.centerXAnchor constraintEqualToAnchor:body.centerXAnchor]]];
}

- (void)refreshTutorial:(TourState *)was {
  [self aim];
  [strip wake];
  if (was->sheet != state->sheet) {
    BOOL shows = state->sheet;
    float now = veil.hidden ? 0 : (veil.layer.presentationLayer ?: veil.layer).opacity;
    veil.hidden = NO;
    defi_fade_to(veil.layer, now, shows ? 1 : 0, defi_animates(YES) ? 0.2 : 0.1, kCAMediaTimingFunctionEaseOut, 0, window.screen);
  }
  if (was->mission == state->mission) return;
  if (state->mission == MISSIONS) fillHolder(header, headerView(state), 0);
  fillHolder(mission, missionView(self), 16);
  [self pressCaps:NSEvent.modifierFlags];
  slide(mission.subviews[0], 16, 0, YES, 0.36, 0.85, nil);
}

#pragma mark Footer

static CGRect dotFrame(uint64_t i, uint64_t step) { return CGRectMake(WIDTH / 2 - 31 + i * 14 + (i > step ? 13 : 0), 10.5, i == step ? 20 : 7, 7); }

- (void)addDots {
  NSMutableArray *all = [NSMutableArray new];
  for (int i = 0; i < 4; i++) {
    CALayer *dot = [CALayer layer];
    dot.cornerRadius = 3.5;
    [foot.layer addSublayer:dot];
    [all addObject:dot];
  }
  dots = all;
  here = [CALayer layer];
  here.cornerRadius = 3.5;
  [foot.layer addSublayer:here];
}

- (void)paintDots:(BOOL)animates {
  if (!state) return;
  uint64_t step = state->step;
  [CATransaction begin];
  CATransaction.disableActions = !animates || !defi_animates(YES);
  CATransaction.animationDuration = 0.36;
  CATransaction.animationTimingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1];
  NSColor *ink = dark(foot) ? NSColor.whiteColor : NSColor.blackColor;
  [foot.effectiveAppearance performAsCurrentDrawingAppearance:^{
    for (uint64_t i = 0; i < 4; i++) {
      CGRect frame = dotFrame(i, step);
      self->dots[i].frame = CGRectMake(CGRectGetMidX(frame) - 3.5, frame.origin.y, 7, 7);
      self->dots[i].opacity = i == step ? 0 : 1;
      self->dots[i].backgroundColor = [ink colorWithAlphaComponent:i <= TUTORIAL || self->state->advances ? 0.18 : 0.045].CGColor;
    }
    self->here.frame = dotFrame(step, step);
    self->here.backgroundColor = NSColor.controlAccentColor.CGColor;
  }];
  [CATransaction commit];
}

- (void)showFoot:(BOOL)animates {
  uint64_t step = state->step;
  [self paintDots:animates];
  [foot.subviews.copy makeObjectsPerformSelector:@selector(removeFromSuperview)];
  for (uint64_t i = 0; i < 4; i++) {
    DefiButton *dot = [DefiButton title:@"" press:^{ tell(@[@"go", @(i).stringValue]); }];
    dot.transparent = YES;
    dot.refusesFirstResponder = YES;
    dot.enabled = i <= TUTORIAL || state->advances;
    dot.accessibilityLabel = defi_say_with(@"Step %lld", @[@(i + 1).stringValue]);
    dot.frame = CGRectInset(dotFrame(i, step), -3.5, -4.5);
    [foot addSubview:dot];
  }
  BOOL first = step == 0, last = step == 3, ready = step == 1 ? state->granted : step == TUTORIAL ? state->advances : YES;
  NSButton *back = defi_capsule(first ? @"Skip" : @"Back", nil, NO, ^{ tell(@[first ? @"finish" : @"back"]); });
  back.focusRingType = NSFocusRingTypeNone;
  if (first) back.keyEquivalent = @"\e";
  NSString *title = first ? @"Get Started" : last ? @"Start Using Defi" : step == 1 && !state->granted ? @"Skip for Now" : @"Continue";
  NSButton *next = defi_capsule(title, nil, ready, ^{ tell(@[last ? @"finish" : @"next"]); });
  next.keyEquivalent = @"\r";
  next.enabled = step != TUTORIAL || state->advances;
  for (NSButton *button in @[back, next]) {
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [foot addSubview:button];
    [button.topAnchor constraintEqualToAnchor:foot.topAnchor].active = YES;
  }
  [back.leadingAnchor constraintEqualToAnchor:foot.leadingAnchor].active = YES;
  [next.trailingAnchor constraintEqualToAnchor:foot.trailingAnchor].active = YES;
}

#pragma mark Keys

- (BOOL)holds:(NSEventModifierFlags)flags {
  const NSEventModifierFlags every = NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift | NSEventModifierFlagCommand;
  uint64_t wanted = 0;
  for (NSArray<NSString *> *cap in state->caps) wanted |= (uint64_t)cap[4].longLongValue;
  return state->step == TUTORIAL && (flags & every) == (wanted & every) && (flags & wanted) == wanted;
}

- (void)letGo {
  hold = 0;
  [filled removeAnimationForKey:@"hold"];
  [CATransaction begin];
  CATransaction.disableActions = YES;
  filled.bounds = CGRectMake(0, 0, 0, 4);
  [CATransaction commit];
}

- (void)pressCaps:(NSEventModifierFlags)flags { for (KeyCap *cap in caps) cap.pressed = (flags & cap->bits) == cap->bits; }

- (void)flags:(NSEventModifierFlags)flags {
  [self pressCaps:flags];
  if (![self holds:flags]) {
    [self letGo];
    if (opened) tell(@[@"released"]);
    opened = NO;
    return;
  }
  if (hold || opened) return;
  uint64_t mine = hold = ++holds;
  CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"bounds.size.width"];
  grow.fromValue = @0;
  grow.toValue = @132;
  grow.duration = HOLD;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  filled.bounds = CGRectMake(0, 0, 132, 4);
  [filled addAnimation:grow forKey:@"hold"];
  [CATransaction commit];
  defi_after(HOLD, ^{
    if (self->hold != mine) return;
    self->hold = 0;
    self->opened = YES;
    tell(@[@"held"]);
  });
}

/// Whether the tutorial took the key: the modifier and one of its keys.
- (BOOL)press:(NSEvent *)event {
  if (![self holds:event.modifierFlags]) return NO;
  [self letGo];
  if (opened) tell(@[@"released"]);
  opened = NO;
  static NSDictionary *codes, *letters;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    codes = @{@123: @"left", @124: @"right", @125: @"down", @126: @"up", @15: @"resize", @31: @"overview"};
    letters = @{@"h": @"left", @"l": @"right", @"j": @"down", @"k": @"up", @"r": @"resize", @"o": @"overview"};
  });
  NSString *key = codes[@(event.keyCode)] ?: letters[event.charactersIgnoringModifiers.lowercaseString ?: @""];
  if (key) tell(@[key]);
  return key != nil;
}

#pragma mark Window

- (void)present {
  window = [[NSWindow alloc] initWithContentRect:root.frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
  window.title = defi_say(@"Welcome to Defi");
  window.titleVisibility = NSWindowTitleHidden;
  window.titlebarAppearsTransparent = YES;
  window.opaque = NO;
  window.backgroundColor = NSColor.clearColor;
  window.movableByWindowBackground = YES;
  window.releasedWhenClosed = NO;
  for (NSNumber *kind in @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton)]) [window standardWindowButton:(NSWindowButton)kind.unsignedIntegerValue].hidden = YES;
  window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace;
  NSVisualEffectView *glass = [[NSVisualEffectView alloc] initWithFrame:root.frame];
  glass.material = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ? NSVisualEffectMaterialWindowBackground : NSVisualEffectMaterialUnderWindowBackground;
  glass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  glass.state = NSVisualEffectStateActive;
  [glass addSubview:root];
  window.contentView = glass;
  [window center];
  void (^look)(void) = ^{ tell(@[@"look"]); };
  timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { look(); }];
  [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
  trusted = [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"com.apple.accessibility.api" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { look(); }];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(activated) name:NSApplicationDidBecomeActiveNotification object:nil];
  __weak Tour *me = self;
  monitors = @[
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^NSEvent *(NSEvent *event) { [me flags:event.modifierFlags]; return event; }],
    // Before the grant macOS sends these only while Defi is in front.
    [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^(NSEvent *event) { [me flags:event.modifierFlags]; }] ?: NSNull.null,
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) { return [me press:event] ? nil : event; }]];
}
- (void)activated { tell(@[@"look"]); }
- (void)front {
  [NSApp activateIgnoringOtherApps:YES];
  [window makeKeyAndOrderFront:nil];
}
- (void)close {
  hold = 0;
  [timer invalidate];
  if (trusted) [NSDistributedNotificationCenter.defaultCenter removeObserver:trusted];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  for (id monitor in monitors) if (monitor != NSNull.null) [NSEvent removeMonitor:monitor];
  [window close];
}
@end

NSView *defi_tour_content(NSString *text, NSImage *bar) {
  Tour *one = [[Tour alloc] initWithBar:bar];
  [one take:[[TourState alloc] initWithText:text]];
  objc_setAssociatedObject(one->root, "tour", one, OBJC_ASSOCIATION_RETAIN);
  return one->root;
}

uint64_t defi_tour_allowed(void) { return defi_runs_from_app() && !NSProcessInfo.processInfo.environment[@"DEFI_E2E"]; }
uint64_t defi_tour_captures(void) { return defi_capture_allowed(); }

void defi_tour_open(const double *numbers, size_t count, const uint8_t *texts, size_t textCount) {
  NSData *own = [NSData dataWithBytes:numbers length:count * sizeof(double)];
  NSArray<NSString *> *names = [defi_string(texts, textCount) componentsSeparatedByString:ROW];
  dispatch_async(dispatch_get_main_queue(), ^{ if (!tour) tour = [[Tour alloc] initWithBar:defi_bar_images(0, 1, own.bytes, names)[0]]; });
}

void defi_tour_show(const uint8_t *text, size_t count) {
  TourState *next = [[TourState alloc] initWithText:defi_string(text, count)];
  dispatch_async(dispatch_get_main_queue(), ^{
    [tour take:next];
    if (!tour || tour->window) return;
    [tour present];
    [tour front];
  });
}
void defi_tour_front(void) { dispatch_async(dispatch_get_main_queue(), ^{ [tour front]; }); }
void defi_tour_close(void) { dispatch_async(dispatch_get_main_queue(), ^{ [tour close]; tour = nil; }); }
