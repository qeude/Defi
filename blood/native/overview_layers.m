// What the Overview draws: the cards of each display, where they are at any time, and the zoom to and from the desktop.
#import "overview.h"
#import <CoreImage/CoreImage.h>
#import <IOSurface/IOSurface.h>
#import <os/lock.h>
__asm__(".linker_option \"-framework\", \"QuartzCore\"");
__asm__(".linker_option \"-framework\", \"CoreImage\"");
__asm__(".linker_option \"-framework\", \"IOSurface\"");

const double OVERVIEW_FADE = 0.16, OVERVIEW_DISSOLVE = 0.1;
static const double GAP = 28, DIMMED = 0.3, PICTURE_FADE = 0.45, TITLE_SIZE = 13, TITLE_WIDTH = 1200;
static const NSUInteger TITLE_BYTES = 4 << 20;
static const CGRect WHOLE = {{0, 0}, {1, 1}};

OverviewShown *overviewShown;

#pragma mark Where the cards are

static CGRect rectOf(NSString *text) {
  double v[4] = {0};
  const char *p = text.UTF8String;
  for (int i = 0; i < 4 && p && *p; i++) {
    char *end;
    v[i] = strtod(p, &end);
    p = *end == ',' ? end + 1 : end;
  }
  return CGRectMake(v[0], v[1], v[2], v[3]);
}

@implementation OverviewCard @end
@implementation OverviewStrip @end
@implementation OverviewMotion
- (instancetype)init { self = [super init]; zoom = 0.5; strips = [NSMutableData new]; return self; }
@end

@implementation OverviewBoard
+ (OverviewBoard *)read:(NSString *)text {
  OverviewBoard *board = [OverviewBoard new];
  NSMutableArray<OverviewStrip *> *strips = [NSMutableArray new];
  NSMutableArray<OverviewCard *> *cards = nil;
  for (NSString *row in [text componentsSeparatedByString:ROW]) {
    NSArray<NSString *> *f = [row componentsSeparatedByString:FIELD];
    if (f.count == 6) {
      board->display = (uint32_t)f[0].longLongValue;
      board->area = rectOf(f[1]);
      board->zoom = f[2].doubleValue;
      board->active = f[3].integerValue;
      board->start = f[4].doubleValue;
      board->overlay = strtoull(f[5].UTF8String, NULL, 10);
    } else if (f.count == 7) {
      if (strips.count) strips.lastObject->cards = cards;
      OverviewStrip *strip = [OverviewStrip new];
      strip->label = f[1];
      strip->rest = rectOf(f[2]);
      strip->restShown = rectOf(f[3]);
      strip->width = f[4].doubleValue;
      strip->from = f[5].length ? rectOf(f[5]) : CGRectNull;
      strip->fromShown = rectOf(f[6]);
      cards = [NSMutableArray new];
      [strips addObject:strip];
    } else if (f.count == 8) {
      OverviewCard *card = [OverviewCard new];
      card->window = strtoull(f[1].UTF8String, NULL, 10);
      card->kind = [f[2] characterAtIndex:0];
      card->column = f[3].length ? f[3].integerValue : -1;
      card->rest = rectOf(f[4]);
      card->fullscreen = f[5].length > 0;
      NSMutableArray *tabs = [NSMutableArray new];
      for (NSString *tab in f[6].length ? [f[6] componentsSeparatedByString:@","] : @[]) [tabs addObject:@(strtoull(tab.UTF8String, NULL, 10))];
      card->tabs = tabs;
      card->from = f[7].length ? rectOf(f[7]) : CGRectNull;
      [cards addObject:card];
    }
  }
  if (strips.count) strips.lastObject->cards = cards;
  board->strips = strips;
  return board;
}

- (OverviewCard *)card:(uint64_t)window {
  for (OverviewStrip *strip in strips) for (OverviewCard *card in strip->cards) if (card->window == window) return card;
  return nil;
}
@end

/// The strip's own spring, as `Glide.at` in overview_view.blood.
static double along(OverviewAxis a, OverviewMotion *m, double t, BOOL *moving) {
  if (a.from == a.to || m->stiffness <= 0) return a.to;
  double omega = sqrt(m->stiffness), damping = m->damping, v = MIN(MAX(a.speed / (a.to - a.from), -omega), omega);
  double decay = exp(-damping * omega * t), left, rate;
  if (damping >= 1) {
    left = (1 + (omega - v) * t) * decay;
    rate = (v + omega * (omega - v) * t) * decay;
  } else {
    double w = omega * sqrt(1 - damping * damping), pull = damping * omega;
    left = decay * (cos(w * t) + (pull - v) / w * sin(w * t));
    rate = decay * (v * cos(w * t) + (pull * (pull - v) / w + w) * sin(w * t));
  }
  double travel = fabs(a.to - a.from);
  if (travel * fabs(left) >= 0.0005 || travel * fabs(rate) >= 0.0005 * omega) *moving = YES;
  return a.to - (a.to - a.from) * left;
}

static CGRect mixed(CGRect a, CGRect b, double t) {
  return CGRectMake(a.origin.x + (b.origin.x - a.origin.x) * t, a.origin.y + (b.origin.y - a.origin.y) * t,
                    a.size.width + (b.size.width - a.size.width) * t, a.size.height + (b.size.height - a.size.height) * t);
}

BOOL overviewPlace(OverviewBoard *board, OverviewMotion *m, double time) {
  CGRect area = board->area;
  double ribbon = MAX((area.size.height - 2 * GAP) * m->zoom, 1), stride = ribbon + GAP;
  double k = ribbon / MAX((area.size.height - 2 * GAP) * board->zoom, 1), t = MAX(time - m->start, 0);
  double done = m->morphs && board->start > 0 ? MIN(MAX((time - board->start) / OVERVIEW_FADE, 0), 1) : 1;
  double share = 1 - pow(1 - done, 3);
  BOOL moving = done < 1;
  double row = along(m->row, m, t, &moving), pan = along(m->pan, m, t, &moving);
  const OverviewAxis *axes = m->strips.bytes;
  NSUInteger count = m->strips.length / sizeof *axes;
  for (NSUInteger i = 0; i < board->strips.count; i++) {
    OverviewStrip *s = board->strips[i];
    double middle = CGRectGetMidY(area) + ((double)i - board->active - row) * stride, width = s->restShown.size.width * k;
    s->now = CGRectMake(area.origin.x, middle - ribbon / 2, area.size.width, ribbon);
    s->shown = CGRectMake(area.origin.x + (area.size.width - width) / 2 - pan * width, middle - ribbon / 2, width, ribbon);
    double scrolled = i < count ? along(axes[i], m, t, &moving) * s->width * k : 0;
    CGPoint origin = s->shown.origin;
    if (done < 1 && !CGRectIsNull(s->from)) {
      s->now = mixed(s->from, s->now, share);
      s->shown = mixed(s->fromShown, s->shown, share);
    }
    s->near = done < 1 || (CGRectGetMaxY(s->now) > area.origin.y - stride && s->now.origin.y < CGRectGetMaxY(area) + stride);
    s->before = s->after = 0;
    for (OverviewCard *c in s->cards) {
      c->now = CGRectMake(origin.x + (c->rest.origin.x - s->restShown.origin.x) * k - (c->kind == 't' ? scrolled : 0),
                          origin.y + (c->rest.origin.y - s->restShown.origin.y) * k, c->rest.size.width * k, c->rest.size.height * k);
      if (done < 1 && !CGRectIsNull(c->from)) c->now = mixed(c->from, c->now, share);
      if (c->kind == 'f') continue;
      if (CGRectGetMaxX(c->now) <= s->now.origin.x) s->before++;
      if (c->now.origin.x >= CGRectGetMaxX(s->now)) s->after++;
    }
  }
  return moving;
}

#pragma mark Small tools

CAFrameRateRange overviewRates(void) { return CAFrameRateRangeMake(80, 120, 120); }

void overviewQuietly(dispatch_block_t work) {
  [CATransaction begin];
  CATransaction.disableActions = YES;
  work();
  [CATransaction commit];
}

CAMediaTimingFunction *overviewEase(void) {
  static CAMediaTimingFunction *ease;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ ease = [CAMediaTimingFunction functionWithControlPoints:0.33 :1 :0.68 :1]; });
  return ease;
}

void overviewAnimate(CAAnimation *a, CALayer *layer, NSString *key, double seconds, CAMediaTimingFunction *timing) {
  a.duration = seconds;
  a.timingFunction = timing;
  a.preferredFrameRateRange = overviewRates();
  [layer addAnimation:a forKey:key];
}

CABasicAnimation *overviewFade(CALayer *layer, float to) {
  CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @((layer.presentationLayer ?: layer).opacity);
  layer.opacity = to;
  return fade;
}

/// Unchanged geometry is not set again, so a still card adds nothing to the commit.
static void place(CALayer *layer, CGRect frame) { if (!CGRectEqualToRect(layer.frame, frame)) layer.frame = frame; }

static void show(CALayer *layer, id contents, CGRect frame, CGRect crop) {
  if (layer.contents != contents) layer.contents = contents;
  place(layer, frame);
  if (!CGRectEqualToRect(layer.contentsRect, crop)) layer.contentsRect = crop;
  layer.hidden = contents == nil;
}

static void nest(CALayer *layer, NSArray<CALayer *> *inside) { if (![layer.sublayers ?: @[] isEqualToArray:inside]) layer.sublayers = inside; }

static CGColorRef gray(double white, double alpha) { return (CGColorRef)CFAutorelease(CGColorCreateGenericGray(white, alpha)); }

static CGColorRef colorOf(uint32_t argb) {
  static NSMutableDictionary<NSNumber *, id> *colors;
  if (!colors) colors = [NSMutableDictionary new];
  id color = colors[@(argb)];
  if (!color) {
    color = CFBridgingRelease(CGColorCreateSRGB((argb >> 16 & 255) / 255.0, (argb >> 8 & 255) / 255.0, (argb & 255) / 255.0, (argb >> 24) / 255.0));
    colors[@(argb)] = color;
  }
  return (__bridge CGColorRef)color;
}

/// The part of a picture that fills a card, from its leading edge as the window's own content.
CGRect overviewCrop(CGSize picture, CGSize card) {
  if (picture.width <= 0 || picture.height <= 0 || card.width <= 0 || card.height <= 0) return WHOLE;
  double wide = picture.width / picture.height, shape = card.width / card.height;
  if (wide > shape) return CGRectMake(0, 0, shape / wide, 1);
  return CGRectMake(0, (1 - wide / shape) / 2, 1, wide / shape);
}

CGImageRef overviewBitmap(CGSize size, double scale, void (^draw)(void)) {
  size_t width = ceil(size.width * scale), height = ceil(size.height * scale);
  if (!width || !height || width > 16384 || height > 16384) return NULL;
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if (!c) return NULL;
  CGContextTranslateCTM(c, 0, height);
  CGContextScaleCTM(c, scale, -scale);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:YES];
  draw();
  [NSGraphicsContext restoreGraphicsState];
  CGImageRef image = CGBitmapContextCreateImage(c);
  CGContextRelease(c);
  return image;
}

static double iconSize(CGSize card) { return MIN(24, MAX(card.height * 0.16, 14)); }
/// The blurred band behind a title, a little taller than the title's own.
static double bandHeight(CGSize card) { return MIN(iconSize(card) + 40, card.height); }

static const double SCRIM_STOPS[] = {0, 0.25, 0.5, 0.75, 0.9, 0.97, 1};

static CGGradientRef gradient(const double *alphas, const double *stops, size_t count) CF_RETURNS_RETAINED {
  CGFloat parts[8 * 4] = {0}, places[8];
  for (size_t i = 0; i < count; i++) { parts[i * 4 + 3] = alphas[i]; places[i] = stops[i]; }
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGGradientRef made = CGGradientCreateWithColorComponents(space, parts, places, count);
  CGColorSpaceRelease(space);
  return made;
}

/// Black under the title, darkest at the top, from `top` to `bottom`.
static void drawScrim(CGContextRef c, CGPoint top, CGPoint bottom) {
  double alphas[7];
  for (int i = 0; i < 7; i++) alphas[i] = 0.48 * (1 - SCRIM_STOPS[i]) * (1 - SCRIM_STOPS[i]);
  CGGradientRef scrim = gradient(alphas, SCRIM_STOPS, 7);
  CGContextDrawLinearGradient(c, scrim, top, bottom, 0);
  CGGradientRelease(scrim);
}

static id scrimImage(void) {
  static id image;
  if (!image) {
    image = CFBridgingRelease(overviewBitmap(CGSizeMake(1, 128), 1, ^{
      drawScrim(NSGraphicsContext.currentContext.CGContext, CGPointMake(0.5, 0), CGPointMake(0.5, 128));
    }));
  }
  return image;
}

/// The rows of a picture under a card's title, small, blurred, fading into the sharp picture and darkened: the card then
/// needs no mask, which would be drawn apart, and no scrim. `top` and `height` are shares of the picture's height.
static CGImageRef blurredBand(id contents, double top, double height) CF_RETURNS_RETAINED {
  static CIContext *context;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ context = [CIContext contextWithOptions:@{kCIContextCacheIntermediates: @NO}]; });
  BOOL surface = CFGetTypeID((__bridge CFTypeRef)contents) == IOSurfaceGetTypeID();
  CIImage *source = surface ? [CIImage imageWithIOSurface:(__bridge IOSurfaceRef)contents] : [CIImage imageWithCGImage:(__bridge CGImageRef)contents];
  double scale = MIN(256 / MAX(MAX(source.extent.size.width, source.extent.size.height), 1), 1);
  CIImage *small = [source imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
  CGRect all = CGRectIntegral(small.extent);
  if (all.size.width <= 1 || all.size.height <= 1) return NULL;
  CIImage *blurred = [[small.imageByClampingToExtent imageByApplyingGaussianBlurWithSigma:MAX(all.size.height * 0.04, 3)] imageByCroppingToRect:all];
  double first = floor(all.size.height * top), rows = MIN(MAX(ceil(all.size.height * MIN(top + height, 1)) - first, 1), all.size.height - first);
  // Core Image counts from the bottom.
  CGRect band = CGRectMake(all.origin.x, CGRectGetMaxY(all) - first - rows, all.size.width, rows);
  CGImageRef drawn = [context createCGImage:blurred fromRect:band];
  if (!drawn) return NULL;
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(NULL, band.size.width, rows, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if (c) {
    CGContextDrawImage(c, CGRectMake(0, 0, band.size.width, rows), drawn);
    CGContextSetBlendMode(c, kCGBlendModeDestinationIn);
    CGGradientRef fade = gradient((double[]){1, 1, 0.5, 0}, (double[]){0, 0.35, 0.7, 1}, 4);
    CGContextDrawLinearGradient(c, fade, CGPointMake(0, rows), CGPointZero, 0);
    CGGradientRelease(fade);
    CGContextSetBlendMode(c, kCGBlendModeNormal);
    drawScrim(c, CGPointMake(0, rows), CGPointZero);
  }
  CGImageRelease(drawn);
  CGImageRef image = c ? CGBitmapContextCreateImage(c) : NULL;
  if (c) CGContextRelease(c);
  return image;
}

void overviewBlur(OverviewPicture *picture, uint32_t window, CGSize card, dispatch_block_t done) {
  static NSUInteger under;
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("defi.overview.blur", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INITIATED, 0)); });
  BOOL fits = CGSizeEqualToSize(picture->reused, CGSizeZero) || (fabs(picture->reused.width - card.width) < 1 && fabs(picture->reused.height - card.height) < 1);
  if ((picture->asked && fits) || !picture->contents) return;
  picture->asked = YES;
  picture->reused = CGSizeZero;
  under++;
  id contents = picture->contents;
  CGRect crop = overviewCrop(picture->size, card);
  double share = crop.size.height * bandHeight(card) / MAX(card.height, 1);
  defi_overlay_when_still(^{
    dispatch_async(queue, ^{
      id image = CFBridgingRelease(blurredBand(contents, crop.origin.y, share));
      dispatch_async(dispatch_get_main_queue(), ^{
        if (image) { picture->blur = image; defi_keep_blur(window, contents, image, card); }
        done();
        if (!--under) [NSNotificationCenter.defaultCenter postNotificationName:@"DefiOverviewBlurs" object:nil];
      });
    });
  });
}

#pragma mark What every panel shows

@implementation OverviewWindow
- (BOOL)floats { return floating; }
- (NSString *)label { return title.length ? title : app; }
@end
@implementation OverviewPicture @end

@implementation OverviewShown { NSMutableDictionary<NSString *, NSImage *> *_icons; }
- (instancetype)init {
  self = [super init];
  _icons = [NSMutableDictionary new];
  pictures = [NSMutableDictionary new];
  windows = @{};
  dimmed = [NSSet set];
  query = @"";
  return self;
}

- (BOOL)moves { return style.animates && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

static NSImage *smallIcon(NSImage *icon) {
  CGSize size = CGSizeMake(24, 24);
  CGImageRef drawn = overviewBitmap(size, 2, ^{
    [icon drawInRect:(CGRect){CGPointZero, size} fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
               hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
  });
  NSImage *image = drawn ? [[NSImage alloc] initWithCGImage:drawn size:size] : icon;
  CGImageRelease(drawn);
  return image;
}

- (NSImage *)iconOf:(OverviewWindow *)window {
  static NSImage *plain;
  if (!plain) plain = smallIcon([NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil]);
  NSImage *known = _icons[window->app];
  if (known) return known;
  _icons[window->app] = plain;
  NSString *app = window->app;
  pid_t pid = window->pid;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSImage *icon = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon;
    if (!icon) return;
    icon = smallIcon(icon);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_icons[app] = icon;
      [NSNotificationCenter.defaultCenter postNotificationName:@"DefiOverviewIcons" object:nil];
    });
  });
  return plain;
}
@end

static id imageOf(NSImage *icon) { return (__bridge id)[icon CGImageForProposedRect:NULL context:nil hints:nil]; }

#pragma mark Cards

/// One workspace, back to front: the wallpaper, the cards it clips, their borders, the counts of hidden windows.
@interface StripLayers : NSObject { @public CALayer *group, *desktop, *dim, *tiled, *floating, *tiledBorders, *floatingBorders, *leading, *trailing; }
@end
@implementation StripLayers
- (instancetype)init {
  self = [super init];
  CALayer *__strong *all[] = {&group, &desktop, &dim, &tiled, &floating, &tiledBorders, &floatingBorders, &leading, &trailing};
  for (int i = 0; i < 9; i++) *all[i] = [CALayer layer];
  desktop.masksToBounds = tiled.masksToBounds = floating.masksToBounds = tiledBorders.masksToBounds = floatingBorders.masksToBounds = YES;
  desktop.contentsGravity = kCAGravityResizeAspectFill;
  dim.backgroundColor = gray(0, 0.12);
  [desktop addSublayer:dim];
  for (CALayer *count in @[leading, trailing]) {
    count.cornerRadius = 15;
    count.backgroundColor = gray(0, 0.72);
    [count addSublayer:[CALayer layer]];
  }
  group.sublayers = @[desktop, tiled, floating, tiledBorders, floatingBorders, leading, trailing];
  return self;
}
@end

@interface CardLayers : NSObject {
 @public
  CALayer *root, *outgoing, *preview, *blur, *scrim, *icon, *title, *tabs, *border;
  CGSize size;
  /// Something else than its place changed.
  BOOL stale, selected, drawn;
  CGRect frame;
  NSArray<NSValue *> *tabPlaces;
  /// Until when the last picture fades in.
  double fades;
}
@end
@implementation CardLayers
- (instancetype)init {
  self = [super init];
  CALayer *__strong *all[] = {&root, &outgoing, &preview, &blur, &scrim, &icon, &title, &tabs, &border};
  for (int i = 0; i < 9; i++) *all[i] = [CALayer layer];
  root.masksToBounds = YES;
  root.sublayers = @[outgoing, preview, blur, scrim, icon, title, tabs];
  for (CALayer *layer in root.sublayers) layer.hidden = YES;
  stale = YES;
  return self;
}
@end

@interface Label : NSObject { @public NSString *text; id image; CGSize size; double drawn, scale; NSUInteger bytes; }
@end
@implementation Label @end

@implementation OverviewCanvas {
  NSMutableArray<StripLayers *> *_strips;
  NSMutableDictionary<NSNumber *, CardLayers *> *_cards;
  NSMutableDictionary<NSNumber *, Label *> *_labels;
  NSMutableDictionary<NSString *, id> *_counts;
  CALayer *_overlay, *_band, *_line, *_drag, *_dragPicture, *_dragBorder;
  CATextLayer *_dragTitle;
  OverviewBoard *_board;
}

- (instancetype)init {
  self = [super init];
  _strips = [NSMutableArray new];
  _cards = [NSMutableDictionary new];
  _labels = [NSMutableDictionary new];
  _counts = [NSMutableDictionary new];
  root = [CALayer layer];
  _overlay = [CALayer layer];
  _band = [CALayer layer];
  _band.cornerRadius = 10;
  _line = [CALayer layer];
  _drag = [CALayer layer];
  _drag.backgroundColor = [NSColor colorWithCalibratedWhite:0.18 alpha:0.94].CGColor;
  _drag.hidden = YES;
  _dragPicture = [CALayer layer];
  _dragPicture.masksToBounds = YES;
  _dragBorder = [CALayer layer];
  _dragBorder.borderWidth = 3;
  _dragTitle = [CATextLayer layer];
  _dragTitle.wrapped = YES;
  _drag.sublayers = @[_dragPicture, _dragBorder, _dragTitle];
  lifted = [NSSet set];
  scale = 2;
  return self;
}

- (void)showDesktop:(id)picture fades:(BOOL)fades {
  if (picture == desktop) return;
  fades = fades && desktop && picture;
  desktop = picture;
  overviewQuietly(^{
    for (StripLayers *s in self->_strips) [self dress:s fades:fades];
  });
}

static void dissolves(CALayer *layer, NSString *key, double seconds) {
  CATransition *fade = [CATransition animation];
  fade.type = kCATransitionFade;
  overviewAnimate(fade, layer, key, seconds, nil);
}

- (void)dress:(StripLayers *)s fades:(BOOL)fades {
  if (fades) dissolves(s->desktop, @"desktop", 0.25); else [s->desktop removeAnimationForKey:@"desktop"];
  s->desktop.contents = desktop;
  // The colour the glass around gives its views, not the one of the thread's appearance.
  [[NSAppearance appearanceNamed:NSAppearanceNameVibrantDark] performAsCurrentDrawingAppearance:^{
    s->desktop.backgroundColor = self->desktop ? NULL : NSColor.windowBackgroundColor.CGColor;
  }];
}

- (void)arrived:(uint64_t)window {
  CardLayers *c = _cards[@(window)];
  if (!c) return;
  c->stale = YES;
  if (!overviewShown->style.previews || !c->drawn) return;
  double now = CACurrentMediaTime();
  if (now < c->fades || !overviewShown.moves || !CGRectIntersectsRect(c->frame, bounds)) return;
  // The older picture stays under the new one until it is all there.
  id old = c->preview.hidden ? nil : c->preview.contents;
  CGRect crop = c->preview.contentsRect;
  c->fades = now + PICTURE_FADE;
  overviewQuietly(^{
    if (old) show(c->outgoing, old, (CGRect){CGPointZero, c->size}, crop);
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0;
    CAMediaTimingFunction *timing = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    overviewAnimate(fade, c->preview, @"arrives", PICTURE_FADE, timing);
    if (!old) overviewAnimate([fade copy], c->scrim, @"arrives", PICTURE_FADE, timing);
  });
  defi_motion_span("overview-fade", PICTURE_FADE, 0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (PICTURE_FADE + 0.01) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    overviewQuietly(^{ c->outgoing.contents = nil; c->outgoing.hidden = YES; });
  });
}

- (void)forget {
  for (CardLayers *c in _cards.allValues) { [c->root removeFromSuperlayer]; [c->border removeFromSuperlayer]; }
  [_cards removeAllObjects];
  // Drawing the titles again would cost every opening some fifteen milliseconds.
  NSUInteger bytes = 0;
  for (Label *label in _labels.allValues) bytes += label->bytes;
  if (bytes > TITLE_BYTES) [_labels removeAllObjects];
  _drag.hidden = YES;
  _dragPicture.contents = nil;
  _board = nil;
}

- (CALayer *)copyOf:(uint64_t)window {
  CardLayers *c = _cards[@(window)];
  if (!c || c->root.bounds.size.width <= 0 || c->root.bounds.size.height <= 0) return nil;
  CALayer *copy = copied(c->root);
  // The zoom rounds its own corners.
  copy.cornerRadius = 0;
  copy.opacity = 1;
  return copy;
}

static CALayer *copied(CALayer *layer) {
  CALayer *copy = [CALayer layer];
  copy.bounds = layer.bounds;
  copy.anchorPoint = CGPointZero;
  copy.position = layer.frame.origin;
  copy.contents = layer.contents;
  copy.contentsRect = layer.contentsRect;
  copy.contentsGravity = layer.contentsGravity;
  copy.contentsScale = layer.contentsScale;
  copy.backgroundColor = layer.backgroundColor;
  copy.cornerRadius = layer.cornerRadius;
  copy.cornerCurve = layer.cornerCurve;
  copy.borderWidth = layer.borderWidth;
  copy.borderColor = layer.borderColor;
  copy.masksToBounds = layer.masksToBounds;
  copy.shadowColor = layer.shadowColor;
  copy.shadowOpacity = layer.shadowOpacity;
  copy.shadowRadius = layer.shadowRadius;
  copy.shadowOffset = layer.shadowOffset;
  copy.shadowPath = layer.shadowPath;
  copy.opacity = layer.opacity;
  for (CALayer *inside in layer.sublayers) if (!inside.hidden) [copy addSublayer:copied(inside)];
  return copy;
}

- (NSArray<NSArray *> *)tabs {
  NSMutableArray *out = [NSMutableArray new];
  for (OverviewStrip *s in _board->strips) {
    if (!s->near) continue;
    for (OverviewCard *card in s->cards) {
      CardLayers *drawn = _cards[@(card->window)];
      NSArray<NSValue *> *places = drawn ? drawn->tabPlaces : nil;
      for (NSUInteger i = 0; i < MIN(places.count, card->tabs.count); i++) {
        [out addObject:@[@(card->window), card->tabs[i], @(CGRectOffset(places[i].rectValue, card->now.origin.x, card->now.origin.y))]];
      }
    }
  }
  return out;
}

- (CGRect)badge:(OverviewStrip *)s leading:(BOOL)leading {
  if (!(leading ? s->before : s->after)) return CGRectNull;
  return CGRectMake(leading ? s->now.origin.x + 12 : CGRectGetMaxX(s->now) - 58, CGRectGetMidY(s->now) - 15, 46, 30);
}

- (void)draw:(OverviewBoard *)board rebuilt:(BOOL)rebuilt {
  if (board != _board) rebuilt = YES;
  _board = board;
  overviewQuietly(^{
    place(self->root, self->bounds);
    place(self->_overlay, self->bounds);
    if (rebuilt) [self build];
    for (NSUInteger i = 0; i < board->strips.count; i++) [self drawStrip:board->strips[i] layers:self->_strips[i]];
    [self drawDrag];
    [self drawHint];
  });
}

/// Which layer is in which; `drawStrip:` then only moves them.
- (void)build {
  while (_strips.count < _board->strips.count) {
    StripLayers *s = [StripLayers new];
    [self dress:s fades:NO];
    [_strips addObject:s];
  }
  NSMutableArray *groups = [NSMutableArray new], *overlay = [NSMutableArray new];
  NSMutableSet<NSNumber *> *live = [NSMutableSet new];
  for (NSUInteger i = 0; i < _board->strips.count; i++) {
    StripLayers *s = _strips[i];
    [groups addObject:s->group];
    s->desktop.cornerRadius = overviewShown->style.radius;
    NSMutableArray *tiled = [NSMutableArray new], *floating = [NSMutableArray new], *tiledBorders = [NSMutableArray new], *floatingBorders = [NSMutableArray new];
    for (OverviewCard *card in _board->strips[i]->cards) {
      NSNumber *id_ = @(card->window);
      if (!overviewShown->windows[id_]) continue;
      [live addObject:id_];
      CardLayers *c = _cards[id_];
      if (!c) _cards[id_] = c = [CardLayers new];
      c->stale = YES;
      if (card->window == _board->overlay) { [overlay addObjectsFromArray:@[c->root, c->border]]; continue; }
      if (card->window == overviewShown->carried) continue;
      BOOL floats = card->kind == 'f';
      [floats ? floating : tiled addObject:c->root];
      [floats ? floatingBorders : tiledBorders addObject:c->border];
    }
    nest(s->tiled, tiled);
    nest(s->floating, floating);
    nest(s->tiledBorders, tiledBorders);
    nest(s->floatingBorders, floatingBorders);
  }
  for (NSNumber *window in _cards.allKeys) if (![live containsObject:window]) { [_cards[window]->root removeFromSuperlayer]; [_cards[window]->border removeFromSuperlayer]; [_cards removeObjectForKey:window]; }
  for (NSNumber *window in _labels.allKeys) if (!overviewShown->windows[window]) [_labels removeObjectForKey:window];
  nest(_overlay, overlay);
  nest(root, [groups arrayByAddingObjectsFromArray:@[_overlay, _band, _line, _drag]]);
}

- (void)drawStrip:(OverviewStrip *)strip layers:(StripLayers *)s {
  s->group.hidden = !strip->near;
  if (!strip->near) {
    for (OverviewCard *card in strip->cards) { CardLayers *c = _cards[@(card->window)]; if (c) c->drawn = NO; }
    return;
  }
  // The borders keep the size they have on the desktop, at the scale of the cards.
  double width = overviewShown->style.width * strip->shown.size.width / MAX(laid, 1);
  place(s->group, bounds);
  place(s->desktop, strip->shown);
  place(s->dim, (CGRect){CGPointZero, strip->shown.size});
  place(s->tiled, strip->now);
  place(s->floating, strip->shown);
  place(s->tiledBorders, CGRectInset(strip->now, -width, -width));
  place(s->floatingBorders, CGRectInset(strip->shown, -width, -width));
  for (OverviewCard *card in strip->cards) {
    CardLayers *c = _cards[@(card->window)];
    if (!c) continue;
    BOOL overlay = card->window == _board->overlay, floats = card->kind == 'f';
    BOOL seen = overlay || CGRectIntersectsRect(card->now, strip->now);
    BOOL above = [lifted containsObject:@(card->window)];
    c->root.hidden = !seen || above;
    if (!seen) { c->border.hidden = YES; c->drawn = NO; continue; }
    CGPoint home = overlay ? CGPointZero : floats ? strip->shown.origin : strip->now.origin;
    place(c->root, CGRectOffset(card->now, -home.x, -home.y));
    if (c->stale || !CGSizeEqualToSize(c->size, card->now.size)) [self dressCard:card layers:c];
    if (!overlay) home = CGPointMake(home.x - width, home.y - width);
    [self ring:card layers:c home:home width:width];
    c->drawn = YES;
    BOOL out = [overviewShown->dimmed containsObject:@(card->window)];
    for (CALayer *layer in @[c->root, c->border]) {
      float opacity = out ? DIMMED : 1;
      if (layer.opacity == opacity) continue;
      if (overviewShown.moves) overviewAnimate(overviewFade(layer, opacity), layer, @"filter", OVERVIEW_FADE, overviewEase()); else layer.opacity = opacity;
    }
  }
  for (int side = 0; side < 2; side++) {
    CALayer *badge = side ? s->trailing : s->leading;
    NSUInteger hidden = side ? strip->after : strip->before;
    badge.hidden = hidden == 0;
    if (!hidden) continue;
    place(badge, [self badge:strip leading:!side]);
    show(badge.sublayers[0], [self count:hidden trailing:side], CGRectMake(8, 6, 30, 18), WHOLE);
  }
}

- (id)count:(NSUInteger)hidden trailing:(BOOL)trailing {
  NSString *text = trailing ? [NSString stringWithFormat:@"%lu \u2192", hidden] : [NSString stringWithFormat:@"\u2190 %lu", hidden];
  NSString *key = [NSString stringWithFormat:@"%@@%g", text, scale];
  id image = _counts[key];
  if (image) return image;
  NSMutableParagraphStyle *middle = [NSMutableParagraphStyle new];
  middle.alignment = NSTextAlignmentCenter;
  image = CFBridgingRelease(overviewBitmap(CGSizeMake(30, 18), scale, ^{
    [text drawInRect:CGRectMake(0, 0, 30, 18) withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold],
      NSForegroundColorAttributeName: [NSColor.whiteColor colorWithAlphaComponent:0.92], NSParagraphStyleAttributeName: middle}];
  }));
  _counts[key] = image;
  return image;
}

/// A title is drawn once, then scaled: a pinch draws none again.
- (Label *)labelOf:(NSNumber *)window text:(NSString *)text {
  Label *label = _labels[window];
  if (label && [label->text isEqual:text] && label->scale == scale) return label;
  NSDictionary *look = @{NSFontAttributeName: [NSFont systemFontOfSize:TITLE_SIZE weight:NSFontWeightMedium],
    NSForegroundColorAttributeName: [NSColor.whiteColor colorWithAlphaComponent:0.9]};
  label = [Label new];
  label->text = text;
  label->scale = scale;
  label->size = [text sizeWithAttributes:look];
  label->drawn = MIN(label->size.width, TITLE_WIDTH);
  CGSize size = CGSizeMake(label->drawn, label->size.height);
  label->image = CFBridgingRelease(overviewBitmap(size, scale, ^{ [text drawInRect:(CGRect){CGPointZero, size} withAttributes:look]; }));
  label->bytes = ceil(size.width * scale) * ceil(size.height * scale) * 4;
  _labels[window] = label;
  return label;
}

- (void)dressCard:(OverviewCard *)card layers:(CardLayers *)c {
  CGSize size = card->now.size;
  CGRect all = {CGPointZero, size};
  OverviewWindow *window = overviewShown->windows[@(card->window)];
  if (!window) return;
  c->size = size;
  c->stale = NO;
  c->root.cornerRadius = overviewShown->style.radius;
  c->root.backgroundColor = [NSColor colorWithCalibratedWhite:0.15 alpha:1].CGColor;
  c->tabPlaces = overviewTabs(card, size, c->tabs);
  OverviewPicture *picture = overviewShown->style.previews && !card->fullscreen ? overviewShown->pictures[@(card->window)] : nil;
  if (card->fullscreen) {
    // Drawn at the size it has at rest: a pinch scales it.
    BOOL selected = overviewShown->selected == card->window;
    CGImageRef drawn = defi_placeholder_card(window->app, window.label, card->rest.size, scale, overviewShown->style.active, (uint32_t)card->window, selected);
    if (drawn) {
      show(c->preview, (__bridge id)drawn, all, WHOLE);
      for (CALayer *layer in @[c->outgoing, c->blur, c->scrim, c->icon, c->title]) layer.hidden = YES;
      return;
    }
  }
  CGRect band = CGRectMake(0, 0, size.width, bandHeight(size));
  if (picture && picture->contents) {
    CGRect crop = overviewCrop(picture->size, size);
    show(c->preview, picture->contents, all, crop);
    id blur = picture->blur;
    if (blur && !c->blur.contents && c->drawn && CACurrentMediaTime() >= c->fades && overviewShown.moves) {
      CABasicAnimation *in = [CABasicAnimation animationWithKeyPath:@"opacity"], *away = [CABasicAnimation animationWithKeyPath:@"opacity"];
      in.fromValue = @0;
      away.fromValue = @1;
      overviewAnimate(in, c->blur, @"reveal", 0.2, nil);
      overviewAnimate(away, c->scrim, @"reveal", 0.2, nil);
    }
    show(c->blur, blur, band, CGRectMake(crop.origin.x, 0, crop.size.width, 1));
    // The plain scrim keeps the title readable until the band is there.
    show(c->scrim, scrimImage(), band, WHOLE);
    c->scrim.opacity = blur ? 0 : 1;
    overviewBlur(picture, (uint32_t)card->window, size, ^{ c->stale = YES; });
  } else {
    for (CALayer *layer in @[c->outgoing, c->preview, c->blur, c->scrim]) { layer.hidden = YES; layer.contents = nil; }
  }
  double icon = iconSize(size), middle = (icon + 20) / 2;
  show(c->icon, [overviewShown iconOf:window], CGRectMake(10, middle - icon / 2, icon, icon), WHOLE);
  Label *label = [self labelOf:@(card->window) text:window.label];
  double shrunk = round(MIN(13, MAX(size.height * 0.09, 10)) * 2) / 2 / TITLE_SIZE;
  double width = MIN(label->size.width * shrunk, MAX(size.width - icon - 28, 1)), height = label->size.height * shrunk;
  // A card narrower than its title shows the start of it.
  show(c->title, label->image, CGRectMake(icon + 18, middle - height / 2, width, height), CGRectMake(0, 0, MIN(width / MAX(label->drawn * shrunk, 1), 1), 1));
}

/// Draws the tabs of a tabbed column as the desktop's rail laid flat, at the bottom of its card. Returns their places on
/// it: none for a single window, or a card too narrow.
static NSArray<NSValue *> *overviewTabs(OverviewCard *card, CGSize size, CALayer *rail) {
  rail.hidden = YES;
  NSUInteger shown = [card->tabs indexOfObject:@(card->window)], count = card->tabs.count;
  if (count < 2 || shown == NSNotFound) return @[];
  double icon = MIN(24, MAX(16, round(size.height * 0.06))), grown = icon / 14, gap = 4 * grown, inset = 3 * grown;
  CGSize whole = CGSizeMake(count * icon + (count - 1) * gap + inset * 2, icon + inset * 2);
  CGRect capsule = {{round((size.width - whole.width) / 2), round(size.height - whole.height - inset * 3)}, whole};
  if (capsule.origin.x <= inset) return @[];
  NSMutableArray *icons = [NSMutableArray new], *inside = [NSMutableArray new], *places = [NSMutableArray new];
  for (NSUInteger i = 0; i < count; i++) {
    OverviewWindow *w = overviewShown->windows[card->tabs[i]];
    [icons addObject:w ? imageOf([overviewShown iconOf:w]) : NSNull.null];
    CGRect at = CGRectMake(inset + i * (icon + gap), inset, icon, icon);
    [inside addObject:@(at)];
    [places addObject:@(CGRectOffset(at, capsule.origin.x, capsule.origin.y))];
  }
  rail.hidden = NO;
  place(rail, capsule);
  defi_tab_rail_draw(rail, icons, inside, shown, YES, -1);
  return places;
}

/// The colour of a card's border, 0 for none.
static uint32_t borderColor(BOOL selected, BOOL floats) {
  OverviewStyle s = overviewShown->style;
  if (!s.bordered || s.width <= 0) return 0;
  if (selected) {
    uint32_t active = floats ? s.floating : s.active;
    if (active >> 24 || floats) return active >> 24 ? active : 0;
  }
  return s.inactive >> 24 ? s.inactive : 0;
}

- (void)ring:(OverviewCard *)card layers:(CardLayers *)c home:(CGPoint)home width:(double)width {
  BOOL selected = overviewShown->selected == card->window && overviewShown->selectedDisplay == _board->display;
  CALayer *layer = c->border;
  BOOL moved = c->drawn && !CGRectEqualToRect(c->frame, card->now);
  // A dissolve shows the ring where it stood when it began, which would trail behind a card that moves.
  if (moved) [layer removeAnimationForKey:kCATransition];
  if (c->drawn && c->selected != selected && !moved && overviewShown.moves) dissolves(layer, @"selection", OVERVIEW_DISSOLVE);
  c->selected = selected;
  c->frame = card->now;
  uint32_t color = borderColor(selected, card->kind == 'f');
  layer.hidden = !color;
  if (!color) return;
  double out = overviewShown->style.outside ? width : 0;
  place(layer, CGRectOffset(CGRectInset(card->now, -out, -out), -home.x, -home.y));
  layer.cornerRadius = MAX(overviewShown->style.radius + out - width / 2, 0) + width / 2;
  layer.borderWidth = width;
  layer.borderColor = colorOf(color);
}

- (void)drawDrag {
  uint64_t window = overviewShown->carried;
  OverviewWindow *w = overviewShown->windows[@(window)];
  if (!window || !holds || !w) {
    if (!_drag.hidden) { _drag.hidden = YES; _dragPicture.contents = nil; }
    return;
  }
  CGSize size = overviewShown->carriedSize;
  CGRect all = {CGPointZero, size};
  double radius = overviewShown->style.radius;
  place(_drag, CGRectMake(pointer.x - size.width / 2, pointer.y - size.height / 2, size.width, size.height));
  _drag.cornerRadius = _dragPicture.cornerRadius = radius;
  place(_dragBorder, CGRectInset(all, -1.5, -1.5));
  _dragBorder.cornerRadius = radius + 1.5;
  _dragBorder.borderColor = NSColor.controlAccentColor.CGColor;
  OverviewPicture *picture = overviewShown->style.previews ? overviewShown->pictures[@(window)] : nil;
  show(_dragPicture, picture ? picture->contents : nil, all, picture ? overviewCrop(picture->size, size) : WHOLE);
  _dragTitle.hidden = picture != nil;
  place(_dragTitle, CGRectInset(all, 12, 10));
  if (![[(NSAttributedString *)_dragTitle.string string] isEqual:w.label]) {
    _dragTitle.string = [[NSAttributedString alloc] initWithString:w.label
      attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: NSColor.whiteColor}];
  }
  _dragTitle.contentsScale = scale;
  _drag.hidden = NO;
}

- (void)drawHint {
  _band.hidden = _line.hidden = YES;
  int kind = hint[0];
  NSInteger at = hint[1], column = hint[2], row = hint[3], count = _board->strips.count;
  if (!kind) return;
  NSColor *accent = NSColor.controlAccentColor;
  _band.backgroundColor = [accent colorWithAlphaComponent:0.18].CGColor;
  _line.backgroundColor = accent.CGColor;
  if (kind == 3) {
    // A bar across three quarters of the strip, in the middle of the gap.
    OverviewStrip *above = at > 0 && at <= count ? _board->strips[at - 1] : nil, *below = at < count ? _board->strips[at] : nil;
    if (!above && !below) return;
    CGRect strip = (below ?: above)->now;
    double gap = above && below ? below->now.origin.y - CGRectGetMaxY(above->now) : GAP;
    double top = above ? CGRectGetMaxY(above->now) : strip.origin.y - gap, width = strip.size.width * 0.75, x = CGRectGetMidX(strip) - width / 2;
    place(_band, CGRectMake(x, top + gap * 0.1, width, gap * 0.8));
    place(_line, CGRectMake(x + 8, top + gap / 2 - 1.5, width - 16, 3));
    _band.hidden = _line.hidden = NO;
    return;
  }
  if (at >= count) return;
  OverviewStrip *strip = _board->strips[at];
  double left = INFINITY, right = -INFINITY;
  NSMutableArray<NSValue *> *stack = [NSMutableArray new];
  for (OverviewCard *card in strip->cards) {
    if (card->kind == 'f') continue;
    right = MAX(right, CGRectGetMaxX(card->now));
    if (card->column != column) continue;
    left = MIN(left, card->now.origin.x);
    [stack addObject:@(card->now)];
  }
  if (kind == 1) {
    double x = isfinite(left) ? left : isfinite(right) ? right : strip->now.origin.x + 8;
    place(_band, CGRectMake(x - 10, strip->now.origin.y + 8, 20, strip->now.size.height - 16));
    place(_line, CGRectMake(x - 1.5, strip->now.origin.y + 12, 3, strip->now.size.height - 24));
    _band.hidden = _line.hidden = NO;
  } else if (stack.count) {
    CGRect first = stack[0].rectValue;
    double y = row < (NSInteger)stack.count ? stack[row].rectValue.origin.y : CGRectGetMaxY(stack.lastObject.rectValue);
    place(_line, CGRectMake(first.origin.x + 8, y - 2, first.size.width - 16, 4));
    _line.hidden = NO;
  }
}
@end

#pragma mark The zoom

OverviewSpring overviewSpring(double velocity, double left, double stiffness) {
  left = MIN(MAX(left, 0.001), 1);
  double omega = sqrt(stiffness), speed = MIN(MAX(velocity / left, -omega), omega), ends[2], shares[2] = {0.001, 0.01};
  for (int i = 0; i < 2; i++) {
    double t = 0;
    while (t * omega < 24 && (1 + (omega - speed) * t) * exp(-omega * t) > shares[i] / left) t += 0.1 / omega;
    ends[i] = MAX(t, 1.0 / 60);
  }
  return (OverviewSpring){stiffness, speed, ends[0], ends[1]};
}

CASpringAnimation *overviewSprung(OverviewSpring s, NSString *key) {
  CASpringAnimation *spring = [CASpringAnimation animationWithKeyPath:key];
  spring.mass = 1;
  spring.stiffness = s.stiffness;
  spring.damping = 2 * sqrt(s.stiffness);
  spring.initialVelocity = s.speed;
  spring.duration = s.seconds;
  spring.preferredFrameRateRange = overviewRates();
  return spring;
}

NSDictionary<NSNumber *, NSValue *> *overviewFramesOf(NSArray<NSNumber *> *windows) {
  NSMutableDictionary *out = [NSMutableDictionary new];
  if (!windows.count) return out;
  const void **ids = calloc(windows.count, sizeof *ids);
  for (NSUInteger i = 0; i < windows.count; i++) ids[i] = (void *)(uintptr_t)windows[i].unsignedIntValue;
  CFArrayRef list = CFArrayCreate(NULL, ids, windows.count, NULL);
  free(ids);
  NSArray<NSDictionary *> *found = defi_window_rows(list);
  CFRelease(list);
  for (NSDictionary *info in found) {
    CGRect frame;
    NSNumber *window = info[(id)kCGWindowNumber];
    // A window number macOS gave to another app is not the card's window.
    OverviewWindow *known = overviewShown->windows[window];
    if (!known || known->pid != [info[(id)kCGWindowOwnerPID] intValue]) continue;
    if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(id)kCGWindowBounds], &frame)) out[window] = @(frame);
  }
  return out;
}

/// The windows of the Spaces shown, by depth: 0 is the front.
static NSDictionary<NSNumber *, NSNumber *> *depths(void) {
  NSArray<NSDictionary *> *list = defi_window_list(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
  NSMutableDictionary *out = [NSMutableDictionary new];
  [list enumerateObjectsUsingBlock:^(NSDictionary *info, NSUInteger i, BOOL *stop) { if (info[(id)kCGWindowNumber]) out[info[(id)kCGWindowNumber]] = @(i); }];
  return out;
}

/// A parked window shows a sliver of itself at most.
static BOOL isParked(CGRect native, CGRect screen) {
  CGRect seen = CGRectIntersection(native, screen);
  return CGRectIsNull(seen) || seen.size.width * seen.size.height < native.size.width * native.size.height * 0.01;
}

static CALayer *ringOf(CGSize size, BOOL floats) {
  uint32_t color = borderColor(YES, floats);
  if (!color) return nil;
  CALayer *holder = [CALayer layer], *ring = [CALayer layer];
  OverviewStyle s = overviewShown->style;
  double out = s.outside ? s.width : 0;
  holder.anchorPoint = CGPointZero;
  holder.bounds = (CGRect){CGPointZero, size};
  ring.frame = CGRectInset(holder.bounds, -out, -out);
  ring.cornerRadius = s.radius + out;
  ring.cornerCurve = kCACornerCurveContinuous;
  ring.borderWidth = s.width;
  ring.borderColor = colorOf(color);
  [holder addSublayer:ring];
  return holder;
}

/// What a layer shows now. At rest its presentation can still be the one from before the last pose.
static CALayer *seen(CALayer *layer) { return layer.animationKeys.count ? layer.presentationLayer ?: layer : layer; }

static CGRect shownFrame(CALayer *layer) {
  CALayer *now = layer.presentationLayer ?: layer;
  return CGRectMake(now.position.x, now.position.y, now.bounds.size.width * now.transform.m11, now.bounds.size.height * now.transform.m22);
}

/// Starts with the zoom's clock; a frame drawn before the commit lands shows the start, not the end.
static void run(CAAnimation *a, CALayer *layer, NSString *key, double seconds, double lead) {
  a.beginTime = [layer convertTime:CACurrentMediaTime() + lead fromLayer:nil];
  a.fillMode = kCAFillModeBackwards;
  overviewAnimate(a, layer, key, seconds, nil);
}

@implementation OverviewZoomed @end

@implementation OverviewZoom {
  CALayer *_ring, *_shade;
  uint64_t _focus;
  double _held;
}

+ (OverviewZoom *)of:(OverviewStrip *)strip canvas:(OverviewCanvas *)canvas origin:(CGPoint)origin focus:(uint64_t)focus
               lands:(NSDictionary<NSNumber *, NSValue *> *)lands moving:(NSSet<NSNumber *> *)moving parks:(BOOL)parks {
  CGRect screen = canvas->bounds;
  OverviewZoom *zoom = [OverviewZoom new];
  zoom->_held = -1;
  zoom->items = [NSMutableArray new];
  zoom->root = [CALayer layer];
  zoom->root.geometryFlipped = YES;
  zoom->root.masksToBounds = YES;
  zoom->root.frame = screen;
  if (lands && !strip->cards.count) {
    if (!canvas->desktop || strip->shown.size.width <= 0) return nil;
    zoom->square = YES;
    OverviewZoomed *item = [OverviewZoomed new];
    item->card = strip->shown;
    item->native = screen;
    item->layer = [CALayer layer];
    item->layer.contents = canvas->desktop;
    item->layer.contentsGravity = kCAGravityResizeAspectFill;
    zoom->_shade = [CALayer layer];
    zoom->_shade.frame = screen;
    zoom->_shade.backgroundColor = gray(0, 0.12);
    [item->layer addSublayer:zoom->_shade];
    [zoom add:item size:strip->shown.size];
    overviewQuietly(^{ [zoom hold:1]; });
    return zoom;
  }

  NSMutableDictionary<NSNumber *, OverviewCard *> *cards = [NSMutableDictionary new];
  NSMutableArray<NSNumber *> *order = [NSMutableArray new];
  if (lands) {
    for (OverviewCard *card in strip->cards) {
      // The Overview may show another tab than the desktop: it lands as the desktop's.
      NSNumber *window = @(card->window);
      for (NSNumber *tab in card->tabs) if (lands[tab]) window = tab;
      if (!lands[window] || !CGRectIntersectsRect(CGRectOffset(lands[window].rectValue, -origin.x, -origin.y), screen)) continue;
      cards[window] = card;
      [order addObject:window];
    }
    NSUInteger wanted = 0;
    for (NSValue *frame in lands.allValues) wanted += CGRectIntersectsRect(CGRectOffset(frame.rectValue, -origin.x, -origin.y), screen);
    if (!order.count || order.count != wanted) return nil;
  } else {
    for (OverviewCard *card in strip->cards) { cards[@(card->window)] = card; [order addObject:@(card->window)]; }
  }
  NSDictionary<NSNumber *, NSValue *> *read = overviewFramesOf(order);
  NSMutableDictionary<NSNumber *, NSValue *> *kept = [NSMutableDictionary new];
  CGRect anchor = CGRectNull, anchorCard = CGRectNull;
  for (NSNumber *window in order.copy) {
    CGRect native = read[window].rectValue, card = cards[window]->now;
    if (lands) {
      CGRect to = lands[window].rectValue;
      if (!read[window] || card.size.width <= 0 || card.size.height <= 0) return nil;
      BOOL there = fabs(native.origin.x - to.origin.x) <= 2 && fabs(native.origin.y - to.origin.y) <= 2;
      BOOL fits = fabs(native.size.width - to.size.width) <= 2 && fabs(native.size.height - to.size.height) <= 2;
      if (!parks && !(fits && (there || [moving containsObject:window]))) return nil;
      kept[window] = @(to);
      continue;
    }
    if (!read[window] || native.size.width <= 0 || native.size.height <= 0) { [order removeObject:window]; continue; }
    kept[window] = @(native);
    CGRect local = CGRectOffset(native, -origin.x, -origin.y);
    if (!isParked(local, screen) && (CGRectIsNull(anchor) || native.size.width * native.size.height > anchor.size.width * anchor.size.height)) {
      anchor = local;
      anchorCard = card;
    }
  }
  if (!lands) {
    NSDictionary<NSNumber *, NSNumber *> *depth = depths();
    [order sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
      BOOL away = isParked(CGRectOffset(kept[a].rectValue, -origin.x, -origin.y), screen), other = isParked(CGRectOffset(kept[b].rectValue, -origin.x, -origin.y), screen);
      if (away != other) return away ? NSOrderedAscending : NSOrderedDescending;
      return [depth[b] ?: @(depth.count) compare:depth[a] ?: @(depth.count)];
    }];
  }
  for (NSNumber *window in order) {
    OverviewCard *card = cards[window];
    CGRect native = CGRectOffset(kept[window].rectValue, -origin.x, -origin.y);
    if (!lands && isParked(native, screen)) {
      // It leaves from its place in the strip, never from where it is parked.
      if (CGRectIsNull(anchor) || anchorCard.size.width <= 0) { [kept removeObjectForKey:window]; continue; }
      double out = anchor.size.width / anchorCard.size.width;
      native.origin = CGPointMake(anchor.origin.x + (card->now.origin.x - anchorCard.origin.x) * out, anchor.origin.y + (card->now.origin.y - anchorCard.origin.y) * out);
    }
    [zoom addWindow:window.unsignedLongLongValue card:card native:native canvas:canvas focus:focus];
  }
  if (!zoom->items.count) return nil;
  zoom->natives = kept;
  [zoom focus:focus];
  overviewQuietly(^{ [zoom hold:lands ? 1 : 0]; });
  zoom->_held = -1;
  return zoom;
}

- (void)add:(OverviewZoomed *)item size:(CGSize)size {
  CALayer *layer = item->layer;
  layer.anchorPoint = CGPointZero;
  layer.bounds = (CGRect){CGPointZero, size};
  layer.cornerCurve = kCACornerCurveContinuous;
  layer.masksToBounds = YES;
  [root addSublayer:layer];
  [items addObject:item];
}

- (void)addWindow:(uint64_t)window card:(OverviewCard *)card native:(CGRect)native canvas:(OverviewCanvas *)canvas focus:(uint64_t)focus {
  OverviewZoomed *item = [OverviewZoomed new];
  item->window = window;
  item->card = card->now;
  item->native = native;
  item->layer = [CALayer layer];
  OverviewPicture *picture = overviewShown->pictures[@(window)];
  item->bare = !picture;
  if (picture) {
    item->sharp = fabs(picture->size.width - native.size.width * canvas->scale) <= 2 * canvas->scale && fabs(picture->size.height - native.size.height * canvas->scale) <= 2 * canvas->scale;
    item->layer.contents = picture->contents;
    if (!item->sharp) item->layer.backgroundColor = gray(0.12, 1);
  }
  item->layer.contentsGravity = kCAGravityResize;
  item->layer.contentsScale = canvas->scale;
  item->dimmed = !overviewShown->windows[@(window)].floats;
  if (overviewShown->style.dim > 0 && !item->bare) {
    item->shade = [CALayer layer];
    item->shade.frame = (CGRect){CGPointZero, native.size};
    item->shade.backgroundColor = gray(0, 1);
    [item->layer addSublayer:item->shade];
  }
  if (overviewShown->style.previews && !item->bare && card->tabs.count > 1) {
    // Drawn at the card's size: at rest the zoom undoes this scale.
    item->marks = [CALayer layer];
    item->marks.anchorPoint = CGPointZero;
    item->marks.bounds = (CGRect){CGPointZero, card->now.size};
    item->marks.transform = CATransform3DMakeScale(native.size.width / card->now.size.width, native.size.height / card->now.size.height, 1);
    item->marks.opacity = 0;
    CALayer *rail = [CALayer layer];
    [item->marks addSublayer:rail];
    overviewTabs(card, card->now.size, rail);
    [item->layer addSublayer:item->marks];
  }
  [self add:item size:native.size];
}

- (NSSet<NSNumber *> *)windows {
  NSMutableSet *out = [NSMutableSet new];
  for (OverviewZoomed *item in items) [out addObject:@(item->window)];
  return out;
}

- (BOOL)isLit:(OverviewZoomed *)item { return item->window == _focus || !item->dimmed; }

- (void)focus:(uint64_t)window {
  _focus = window;
  if (_ring && [_ring.name isEqual:@(window).stringValue]) return;
  [_ring removeFromSuperlayer];
  _ring = nil;
  for (OverviewZoomed *item in items) {
    if (item->window != window || !window) continue;
    overviewQuietly(^{
      CALayer *ring = ringOf(item->native.size, overviewShown->windows[@(window)].floats);
      ring.name = @(window).stringValue;
      ring.position = item->layer.position;
      ring.transform = item->layer.transform;
      ring.opacity = 0;
      if (ring) [self->root insertSublayer:ring above:item->layer];
      self->_ring = ring;
    });
  }
}

/// A window turns into its plain card on the way in, and back on the way out.
- (void)cover:(OverviewCanvas *)canvas at:(double)progress {
  for (OverviewZoomed *item in items) {
    if (square || (overviewShown->style.previews && !item->bare)) continue;
    [item->cover removeFromSuperlayer];
    item->cover = nil;
    CALayer *card = [canvas copyOf:item->window];
    if (!card) continue;
    CALayer *cover = [CALayer layer];
    cover.anchorPoint = CGPointZero;
    cover.bounds = card.bounds;
    cover.transform = CATransform3DMakeScale(item->layer.bounds.size.width / card.bounds.size.width, item->layer.bounds.size.height / card.bounds.size.height, 1);
    card.position = CGPointZero;
    [cover addSublayer:card];
    cover.opacity = item->bare ? 1 : MIN(MAX(progress, 0), 1);
    [item->layer addSublayer:cover];
    item->cover = cover;
  }
}

/// Puts an item at `frame`, `progress` of the way in.
- (void)pose:(OverviewZoomed *)item frame:(CGRect)frame at:(double)progress {
  double open = MIN(MAX(progress, 0), 1), radius = overviewShown->style.radius;
  CALayer *layer = item->layer;
  layer.position = frame.origin;
  if (square) {
    // The card crops the wallpaper: more room uncovers the rest, where a scale would stretch it.
    layer.bounds = (CGRect){CGPointZero, frame.size};
    layer.cornerRadius = radius * open;
    _shade.opacity = open;
    return;
  }
  CGSize size = item->native.size;
  layer.transform = CATransform3DMakeScale(frame.size.width / size.width, frame.size.height / size.height, 1);
  layer.cornerRadius = radius * size.width / MAX(frame.size.width, 1);
  layer.contentsRect = overviewCrop(size, frame.size);
  item->shade.opacity = [self isLit:item] ? 0 : overviewShown->style.dim * (1 - open);
  item->cover.opacity = item->bare ? 1 : open;
  if (item->window != _focus || !_ring) return;
  _ring.position = layer.position;
  _ring.transform = layer.transform;
  _ring.opacity = 1 - open;
}

- (NSArray<CALayer *> *)moved {
  NSMutableArray *out = [NSMutableArray new];
  for (OverviewZoomed *item in items) {
    [out addObject:item->layer];
    if (item->shade) [out addObject:item->shade];
    if (item->cover) [out addObject:item->cover];
  }
  if (_ring) [out addObject:_ring];
  if (_shade) [out addObject:_shade];
  return out;
}

- (void)hold:(double)progress {
  _held = progress;
  overviewQuietly(^{
    for (CALayer *layer in self.moved) [layer removeAnimationForKey:@"zoom"];
    for (OverviewZoomed *item in self->items) {
      [item->marks removeAnimationForKey:@"marks"];
      item->marks.opacity = 0;
      [self pose:item frame:mixed(item->native, item->card, progress) at:progress];
    }
  });
}

- (void)start:(NSDictionary<NSNumber *, NSValue *> *)frames at:(double)progress {
  overviewQuietly(^{
    for (OverviewZoomed *item in self->items) {
      NSValue *from = frames[@(item->window)];
      [self pose:item frame:from ? from.rectValue : item->card at:progress];
    }
  });
}

- (NSDictionary<NSNumber *, NSValue *> *)frames {
  NSMutableDictionary *out = [NSMutableDictionary new];
  for (OverviewZoomed *item in items) out[@(item->window)] = @(shownFrame(item->layer));
  return out;
}

static NSArray<NSString *> *moves(BOOL square) {
  return square ? @[@"position", @"bounds", @"cornerRadius", @"opacity"] : @[@"position", @"transform", @"cornerRadius", @"contentsRect", @"opacity"];
}

- (void)run:(BOOL)opening lead:(double)lead spring:(OverviewSpring)spring {
  _held = -1;
  if (!opening) [self dimTo:NO seconds:spring.seconds];
  overviewQuietly(^{
    NSArray<CALayer *> *layers = self.moved;
    NSArray<NSString *> *keys = moves(self->square);
    NSMutableArray<NSArray *> *starts = [NSMutableArray new];
    for (CALayer *layer in layers) {
      CALayer *now = [layer animationForKey:@"zoom"] ? seen(layer) : layer;
      NSMutableArray *values = [NSMutableArray new];
      for (NSString *key in keys) [values addObject:[now valueForKey:key]];
      [starts addObject:values];
    }
    for (OverviewZoomed *item in self->items) [self pose:item frame:opening ? item->card : item->native at:opening];
    [layers enumerateObjectsUsingBlock:^(CALayer *layer, NSUInteger i, BOOL *stop) {
      NSMutableArray *parts = [NSMutableArray new];
      [keys enumerateObjectsUsingBlock:^(NSString *key, NSUInteger k, BOOL *done) {
        id end = [layer valueForKey:key];
        if ([end isEqual:starts[i][k]]) return;
        CASpringAnimation *part = overviewSprung(spring, key);
        part.fromValue = starts[i][k];
        part.toValue = end;
        [parts addObject:part];
      }];
      [layer removeAnimationForKey:@"zoom"];
      if (!parts.count) return;
      CAAnimationGroup *group = [CAAnimationGroup animation];
      group.animations = parts;
      run(group, layer, @"zoom", spring.seconds, lead);
    }];
    for (OverviewZoomed *item in self->items) {
      if (!item->marks) continue;
      [item->marks removeAnimationForKey:@"marks"];
      item->marks.opacity = opening;
      if (!opening) continue;
      CABasicAnimation *in = [CABasicAnimation animationWithKeyPath:@"opacity"];
      in.fromValue = @0;
      run(in, item->marks, @"marks", 0.15, lead + spring.seconds);
    }
  });
}

/// The windows the filter leaves out dim as their cards would.
- (void)dim:(BOOL)animated { [self dimTo:YES seconds:animated ? OVERVIEW_FADE : 0]; }

- (void)dimTo:(BOOL)filtered seconds:(double)seconds {
  overviewQuietly(^{
    for (OverviewZoomed *item in self->items) {
      float to = filtered && [overviewShown->dimmed containsObject:@(item->window)] ? DIMMED : 1;
      if (item->layer.opacity == to) continue;
      if (seconds > 0) overviewAnimate(overviewFade(item->layer, to), item->layer, @"filter", seconds, overviewEase()); else item->layer.opacity = to;
    }
  });
}

- (NSSet<NSNumber *> *)settle {
  if (!overviewShown->style.previews) return [NSSet set];
  NSMutableDictionary *kept = natives.mutableCopy;
  for (OverviewZoomed *item in items.copy) {
    if (item->sharp) continue;
    [item->layer removeFromSuperlayer];
    if ([_ring.name isEqual:@(item->window).stringValue]) { [_ring removeFromSuperlayer]; _ring = nil; }
    [items removeObject:item];
    [kept removeObjectForKey:@(item->window)];
  }
  natives = kept;
  return self.windows;
}

/// Whether the zoom under way can slide with these cards: they moved, and kept their size.
- (BOOL)canCarry:(OverviewBoard *)board {
  for (OverviewZoomed *item in items) {
    OverviewCard *card = [board card:item->window];
    if (card && (fabs(card->now.size.width - item->card.size.width) >= 0.5 || fabs(card->now.size.height - item->card.size.height) >= 0.5)) return NO;
  }
  return YES;
}

- (void)carry:(OverviewBoard *)board {
  carried = YES;
  for (OverviewZoomed *item in items) {
    OverviewCard *card = [board card:item->window];
    if (!card) continue;
    NSValue *by = @(CGPointMake(card->now.origin.x - item->card.origin.x, card->now.origin.y - item->card.origin.y));
    for (CALayer *layer in _ring && item->window == _focus ? @[item->layer, _ring] : @[item->layer]) {
      // Added to the zoom's own motion, which keeps its clock.
      CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"position"];
      slide.fromValue = slide.toValue = by;
      slide.additive = YES;
      overviewAnimate(slide, layer, @"carry", 1000, nil);
    }
  }
}

/// Keeps each picture on its card, which moves; while fingers hold the zoom, only where it goes changes.
- (void)follow:(OverviewBoard *)board {
  if (square) return;
  overviewQuietly(^{
    for (OverviewZoomed *item in self->items) {
      OverviewCard *card = [board card:item->window];
      if (card) item->card = card->now;
      if (self->_held >= 0) continue;
      [item->layer removeAnimationForKey:@"carry"];
      [self->_ring removeAnimationForKey:@"carry"];
      item->layer.hidden = !card;
      if (!card) continue;
      [self pose:item frame:card->now at:1];
    }
  });
  if (_held >= 0) [self hold:_held];
}

- (BOOL)landsAsIs { return [overviewFramesOf(natives.allKeys) isEqualToDictionary:natives]; }
@end
