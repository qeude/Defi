// The two menu bar items. Blood sends every frame as numbers; the render server plays them.
#import "chrome.h"
#import <objc/runtime.h>

static const CGFloat HEIGHT = 18;

typedef struct { const double *at; NSArray<NSString *> *texts; } Reader;
static double next(Reader *in) { return *in->at++; }
static CGRect nextRect(Reader *in) { double x = next(in), y = next(in), w = next(in), h = next(in); return CGRectMake(x, y, w, h); }
static NSString *nextText(Reader *in) { double i = next(in); return i < 0 ? nil : in->texts[(NSUInteger)i]; }

static NSColor *black(CGFloat alpha) { return [NSColor.blackColor colorWithAlphaComponent:alpha]; }

static NSDictionary *labelStyle(CGFloat alpha) {
  return @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: black(alpha)};
}

/// Unknown symbols, such as one this macOS version lacks, fall back to a grid.
static NSImage *symbol(NSString *name) {
  static NSCache<NSString *, NSImage *> *known;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ known = [NSCache new]; });
  NSImage *image = [known objectForKey:name];
  if (image) return image;
  image = [([NSImage imageWithSystemSymbolName:name accessibilityDescription:nil] ?: [NSImage imageWithSystemSymbolName:@"square.grid.2x2" accessibilityDescription:nil])
    imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightSemibold]];
  [known setObject:image forKey:name];
  return image;
}

double defi_bar_label_width(const uint8_t *text, size_t count) { return [defi_string(text, count) sizeWithAttributes:labelStyle(1)].width; }
double defi_bar_icon_width(const uint8_t *name, size_t count) { return symbol(defi_string(name, count)).size.width; }

#pragma mark Workspaces

static void drawContent(Reader *in, CGRect rect) {
  NSString *label = nextText(in), *name = nextText(in);
  CGFloat alpha = next(in);
  BOOL knockout = next(in) > 0;
  if (alpha <= 0.01) return;
  NSImage *icon = name ? symbol(name) : nil;
  CGSize text = label ? [label sizeWithAttributes:labelStyle(alpha)] : CGSizeZero;
  CGFloat gap = icon && text.width > 0 ? 3 : 0, x = CGRectGetMidX(rect) - (icon.size.width + text.width + gap) / 2;
  [NSGraphicsContext saveGraphicsState];
  NSRectClip(rect);
  NSCompositingOperation how = knockout ? NSCompositingOperationDestinationOut : NSCompositingOperationSourceOver;
  CGContextSetBlendMode(NSGraphicsContext.currentContext.CGContext, knockout ? kCGBlendModeDestinationOut : kCGBlendModeNormal);
  if (icon) {
    [icon drawInRect:CGRectMake(x, CGRectGetMidY(rect) - icon.size.height / 2, icon.size.width, icon.size.height) fromRect:CGRectZero operation:how fraction:alpha];
    x += icon.size.width + 3;
  }
  [label drawAtPoint:CGPointMake(x, CGRectGetMidY(rect) - text.height / 2) withAttributes:labelStyle(alpha)];
  [NSGraphicsContext restoreGraphicsState];
}

static void drawMarks(Reader *in, int dividers, int marks) {
  for (int i = 0; i < dividers; i++) {
    [black(0.3) setFill];
    CGContextFillRect(NSGraphicsContext.currentContext.CGContext, CGRectMake(next(in) - 0.5, (HEIGHT - 10) / 2, 1, 10));
  }
  for (int i = 0; i < marks; i++) {
    CGRect rect = nextRect(in);
    CGFloat radius = MIN(next(in), rect.size.height / 2), fill = next(in), stroke = next(in);
    if (fill > 0) {
      [black(fill) setFill];
      [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
    }
    if (stroke > 0) {
      [black(stroke) setStroke];
      [[NSBezierPath bezierPathWithRoundedRect:CGRectInset(rect, 0.5, 0.5) xRadius:radius - 0.5 yRadius:radius - 0.5] stroke];
    }
    drawContent(in, rect);
    drawContent(in, rect);
  }
}

static const char PAINT;

/// An image that `paint` draws. It keeps the block: AppKit draws an image into a picture of its own first, which
/// costs a frame of a morph more than what it shows.
static NSImage *painted(CGSize size, BOOL flipped, dispatch_block_t paint) {
  NSImage *image = [NSImage imageWithSize:size flipped:flipped drawingHandler:^BOOL(NSRect whole) { paint(); return YES; }];
  dispatch_block_t upright = ^{
    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    CGContextTranslateCTM(context, 0, size.height);
    CGContextScaleCTM(context, 1, -1);
    paint();
  };
  objc_setAssociatedObject(image, &PAINT, flipped ? upright : paint, OBJC_ASSOCIATION_COPY);
  return image;
}

static NSImage *marksImage(Reader *in) {
  const double *start = in->at;
  double width = next(in);
  int dividers = (int)next(in), marks = (int)next(in);
  in->at += dividers + marks * 15;
  // Without a known display, for example before Accessibility is granted, the item must stay findable.
  if (!marks) {
    NSImage *placeholder = symbol(@"square.grid.2x2");
    placeholder.template = YES;
    return placeholder;
  }
  NSData *own = [NSData dataWithBytes:start length:(size_t)(in->at - start) * sizeof(double)];
  NSArray *texts = in->texts;
  NSImage *image = painted(CGSizeMake(width, HEIGHT), NO, ^{
    Reader frame = {(const double *)own.bytes + 3, texts};
    drawMarks(&frame, dividers, marks);
  });
  image.template = YES;
  return image;
}

#pragma mark App icons

/// An app's icon without its transparent margin, which wastes a fifth of a few points, and its main color.
@interface BarIcon : NSObject {
 @public
  id source;
  id image;
  NSColor *color;
  /// How light the icon is overall, from 0 to 1.
  double luminance;
  /// Blending colours costs more than drawing the bar.
  NSColor *plates[8];
}
@end
@implementation BarIcon
- (instancetype)initWithIcon:(CGImageRef)icon {
  self = [super init];
  source = (__bridge id)icon;
  enum { SIDE = 64 };
  static const double GRAY[4] = {1, 0.5, 0.5, 0.5};
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(NULL, SIDE, SIDE, 8, SIDE * 4, space, (uint32_t)kCGImageAlphaPremultipliedLast);
  CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
  CGContextDrawImage(context, CGRectMake(0, 0, SIDE, SIDE), icon);
  const uint8_t *pixels = CGBitmapContextGetData(context);
  int left = SIDE, right = -1, top = SIDE, bottom = -1;
  double light = 0, count = 0;
  // Similar colors count together, vivid ones more: a white glyph's plate names the app.
  double groups[216][4] = {0};
  const double *main = GRAY;
  for (int y = 0; y < SIDE; y++) for (int x = 0; x < SIDE; x++) {
    const uint8_t *pixel = pixels + (y * SIDE + x) * 4;
    // Skips the shadow and the antialiased rim.
    if (pixel[3] <= 200) continue;
    left = MIN(left, x); right = MAX(right, x); top = MIN(top, y); bottom = MAX(bottom, y);
    double red = pixel[0] / 255.0, green = pixel[1] / 255.0, blue = pixel[2] / 255.0;
    light += 0.2126 * red + 0.7152 * green + 0.0722 * blue;
    count++;
    double weight = 0.08 + MAX(red, MAX(green, blue)) - MIN(red, MIN(green, blue));
    double *group = groups[(int)(red * 5) * 36 + (int)(green * 5) * 6 + (int)(blue * 5)];
    group[0] += weight; group[1] += red * weight; group[2] += green * weight; group[3] += blue * weight;
  }
  if (count > 0) for (int i = 0; i < 216; i++) if (main == GRAY || groups[i][0] > main[0]) main = groups[i];
  color = [NSColor colorWithSRGBRed:main[1] / main[0] green:main[2] / main[0] blue:main[3] / main[0] alpha:1];
  luminance = count > 0 ? light / count : 0.5;
  CGImageRef full = CGBitmapContextCreateImage(context), cut = NULL;
  if (count > 0) {
    double width = right - left + 1, height = bottom - top + 1, length = MAX(width, height);
    CGRect square = CGRectIntegral(CGRectMake(left + width / 2 - length / 2, top + height / 2 - length / 2, length, length));
    cut = CGImageCreateWithImageInRect(full, CGRectIntersection(square, CGRectMake(0, 0, SIDE, SIDE)));
  }
  image = (__bridge id)(cut ?: icon);
  CGImageRelease(cut);
  CGImageRelease(full);
  CGContextRelease(context);
  CGColorSpaceRelease(space);
  return self;
}
- (NSColor *)plate:(BOOL)dark focused:(BOOL)focused contrast:(BOOL)contrast {
  int which = (dark ? 1 : 0) | (focused ? 2 : 0) | (contrast ? 4 : 0);
  return plates[which] = plates[which] ?: [self blended:dark focused:focused contrast:contrast];
}
/// The color for the bar behind the icon. A focused bar is opaque, so it moves away from the icon's own color.
- (NSColor *)blended:(BOOL)dark focused:(BOOL)focused contrast:(BOOL)contrast {
  // A black or white icon would vanish into its own color.
  if (color.saturationComponent < 0.2) {
    CGFloat white = !focused ? (dark ? 0.8 : 0.4) : dark ? (contrast ? 1 : 0.92) : (contrast ? 0.3 : 0.33);
    return [NSColor colorWithWhite:white alpha:1];
  }
  // Darkened, yellow turns olive; amber stays warm.
  if (color.hueComponent >= 0.1 && color.hueComponent <= 0.2 && dark != focused)
    return [NSColor colorWithHue:0.115 saturation:color.saturationComponent brightness:!focused ? 1 : contrast ? 0.6 : 0.7 alpha:1];
  if (!focused && !dark) return color;
  CGFloat fraction = !focused ? 0.3 : dark ? (contrast ? 0.8 : 0.65) : (contrast ? 0.6 : 0.38);
  return [color blendedColorWithFraction:fraction ofColor:dark ? NSColor.whiteColor : NSColor.blackColor] ?: color;
}
@end

static BarIcon *barIcon(double process) {
  static NSMutableDictionary<NSNumber *, BarIcon *> *icons;
  if (!icons) icons = [NSMutableDictionary new];
  id source = process >= 0 ? defi_app_icon((pid_t)process, YES) : nil;
  if (!source) return nil;
  BarIcon *icon = icons[@(process)];
  if (icon && icon->source == source) return icon;
  if (icons.count > 64) [icons removeAllObjects];
  return icons[@(process)] = [[BarIcon alloc] initWithIcon:(__bridge CGImageRef)source];
}

#pragma mark Columns

typedef struct { CGRect rect; double top, bottom, alpha, focus, iconSize, iconAlpha, process, column, oldProcess, oldAlpha, progress; } Cell;
typedef struct { double width; int rails, cells; CGRect frame; double left, right; BOOL icons, colors, contrast, moving; } Bars;

/// In a flipped image, where the top is the smallest y.
static NSBezierPath *roundedPath(CGRect rect, CGFloat topLeft, CGFloat topRight, CGFloat bottomRight, CGFloat bottomLeft) {
  if (topLeft == topRight && topRight == bottomRight && bottomRight == bottomLeft) return [NSBezierPath bezierPathWithRoundedRect:rect xRadius:topLeft yRadius:topLeft];
  // A thin slice rounds one side past half its height when the other side leaves the room.
  CGFloat width = rect.size.width, height = rect.size.height;
  CGFloat (^fit)(CGFloat, CGFloat, CGFloat) = ^(CGFloat radius, CGFloat vertical, CGFloat horizontal) {
    return MIN(radius, MIN(MAX(height / 2, height - vertical), MAX(width / 2, width - horizontal)));
  };
  CGPoint corners[] = {{CGRectGetMaxX(rect), rect.origin.y}, {CGRectGetMaxX(rect), CGRectGetMaxY(rect)}, {rect.origin.x, CGRectGetMaxY(rect)}, rect.origin};
  CGFloat start = fit(topLeft, bottomLeft, topRight);
  CGFloat radii[] = {fit(topRight, bottomRight, topLeft), fit(bottomRight, topRight, bottomLeft), fit(bottomLeft, topLeft, bottomRight), start};
  NSBezierPath *path = [NSBezierPath bezierPath];
  [path moveToPoint:CGPointMake(rect.origin.x + start, rect.origin.y)];
  for (int i = 0; i < 4; i++) [path appendBezierPathWithArcFromPoint:corners[i] toPoint:corners[(i + 1) % 4] radius:radii[i]];
  [path closePath];
  return path;
}

/// Slices of 6.5 points would end between pixels without Retina.
static CGRect cellRect(const Cell *cell, const Bars *bars, CGFloat scale) {
  CGRect rect = cell->rect;
  if (!bars->icons || bars->moving) return rect;
  CGFloat top = ceil(rect.origin.y * scale) / scale, bottom = floor(CGRectGetMaxY(rect) * scale) / scale;
  return CGRectMake(rect.origin.x, top, rect.size.width, bottom - top);
}

static CGRect iconRect(const Cell *cell, const Bars *bars, CGFloat scale) {
  CGRect rect = cellRect(cell, bars, scale);
  CGFloat x = CGRectGetMidX(rect) - cell->iconSize / 2, y = CGRectGetMidY(rect) - cell->iconSize / 2;
  if (!bars->moving) { x = round(x * scale) / scale; y = round(y * scale) / scale; }
  return CGRectMake(x, y, cell->iconSize, cell->iconSize);
}

static NSColor *plate(double process, const Cell *cell, const Bars *bars, BOOL dark) {
  BarIcon *icon = bars->colors ? barIcon(process) : nil;
  if (!icon) return NSColor.labelColor;
  NSColor *lit = [icon plate:dark focused:YES contrast:bars->contrast], *quiet = [icon plate:dark focused:NO contrast:bars->contrast];
  return cell->focus <= 0 ? quiet : cell->focus >= 1 ? lit : [quiet blendedColorWithFraction:cell->focus ofColor:lit] ?: lit;
}

static void drawIcon(double process, CGFloat alpha, const Cell *cell, const Bars *bars, BOOL dark, CGFloat scale) {
  BarIcon *icon = alpha > 0 ? barIcon(process) : nil;
  if (!icon) return;
  CGContextRef context = NSGraphicsContext.currentContext.CGContext;
  CGContextSaveGState(context);
  // A black icon on a dark bar, or a white one on a light bar, keeps its outline through a faint halo.
  BOOL onDark = dark != (cell->focus > 0.5);
  if (onDark ? icon->luminance < 0.3 : icon->luminance > 0.7) {
    CGColorRef halo = CGColorCreateGenericGray(onDark ? 1 : 0, onDark ? 0.7 : 0.35);
    // Shadows ignore the drawing scale.
    CGContextSetShadowWithColor(context, CGSizeZero, 1.2 * scale, halo);
    CGColorRelease(halo);
  }
  CGRect rect = iconRect(cell, bars, scale);
  CGContextSetAlpha(context, alpha);
  CGContextTranslateCTM(context, rect.origin.x, CGRectGetMaxY(rect));
  CGContextScaleCTM(context, 1, -1);
  CGContextDrawImage(context, (CGRect){CGPointZero, rect.size}, (__bridge CGImageRef)icon->image);
  CGContextRestoreGState(context);
}

static void drawIconCell(const Cell *cell, const Bars *bars, BOOL dark, CGFloat scale) {
  NSColor *color = plate(cell->process, cell, bars, dark);
  if (cell->progress >= 0 && bars->colors) color = [plate(cell->oldProcess, cell, bars, dark) blendedColorWithFraction:cell->progress ofColor:color] ?: color;
  // On a light bar, a full-strength plate would swallow black icons.
  CGFloat alpha = bars->colors || dark ? cell->alpha : cell->alpha * (1 - 0.25 * cell->focus);
  NSBezierPath *path = roundedPath(cellRect(cell, bars, scale), cell->top, cell->top, cell->bottom, cell->bottom);
  [[color colorWithAlphaComponent:alpha] setFill];
  [path fill];
  [NSGraphicsContext saveGraphicsState];
  CGContextSetInterpolationQuality(NSGraphicsContext.currentContext.CGContext, kCGInterpolationHigh);
  [path addClip];
  if (cell->progress >= 0) drawIcon(cell->oldProcess, cell->oldAlpha, cell, bars, dark, scale);
  drawIcon(cell->process, cell->iconAlpha, cell, bars, dark, scale);
  [NSGraphicsContext restoreGraphicsState];
}

static void strokeFrame(const Cell *cells, const Bars *bars, NSColor *ink, CGFloat scale) {
  [NSGraphicsContext saveGraphicsState];
  if (bars->icons) {
    // The screen edge passes behind the icons of a column half off screen, and between those of a stack.
    for (int i = 0; i < bars->cells;) {
      double column = cells[i].column;
      CGRect covered = CGRectNull;
      do {
        if (cells[i].iconAlpha > 0.5) covered = CGRectUnion(covered, iconRect(&cells[i], bars, scale));
        i++;
      } while (i < bars->cells && !bars->moving && cells[i].column == column);
      if (CGRectIsNull(covered)) continue;
      CGFloat radius = covered.size.width * 0.22;
      NSBezierPath *clip = [NSBezierPath bezierPathWithRect:CGRectMake(0, 0, bars->width, HEIGHT)];
      [clip appendBezierPathWithRoundedRect:covered xRadius:radius yRadius:radius];
      clip.windingRule = NSWindingRuleEvenOdd;
      [clip addClip];
    }
  }
  [[ink colorWithAlphaComponent:bars->icons && !bars->contrast ? 0.5 : 0.9] setStroke];
  NSBezierPath *path = roundedPath(bars->frame, bars->left, bars->right, bars->right, bars->left);
  path.lineWidth = bars->icons ? 1 : 1.2;
  [path stroke];
  [NSGraphicsContext restoreGraphicsState];
}

static NSImage *barsImage(Reader *in) {
  __block Bars bars = {.width = next(in), .rails = (int)next(in), .cells = (int)next(in)};
  bars.frame = nextRect(in);
  bars.left = next(in); bars.right = next(in);
  bars.icons = next(in) > 0; bars.colors = next(in) > 0; bars.contrast = next(in) > 0; bars.moving = next(in) > 0;
  size_t cellsAt = (size_t)bars.rails * 5;
  NSData *own = [NSData dataWithBytes:in->at length:(cellsAt + (size_t)bars.cells * 15) * sizeof(double)];
  in->at += own.length / sizeof(double);
  // Loaded here: the handler may draw while the menu bar waits.
  const Cell *first = (const Cell *)((const double *)own.bytes + cellsAt);
  if (bars.icons) for (int i = 0; i < bars.cells; i++) { barIcon(first[i].process); barIcon(first[i].oldProcess); }
  NSImage *image = painted(CGSizeMake(bars.width, HEIGHT), YES, ^{
    Reader frame = {own.bytes, nil};
    const Cell *cells = (const Cell *)(frame.at + cellsAt);
    CGFloat scale = MAX(fabs(CGContextGetUserSpaceToDeviceSpaceTransform(NSGraphicsContext.currentContext.CGContext).a), 1);
    BOOL dark = [[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
    // A template would flatten the icons to one color, so the rest follows the menu bar's appearance itself.
    NSColor *ink = bars.icons ? NSColor.labelColor : NSColor.blackColor;
    if (bars.icons) strokeFrame(cells, &bars, ink, scale);
    for (int i = 0; i < bars.rails; i++) {
      CGRect rect = nextRect(&frame);
      if (bars.icons && scale < 2) rect.size.width = 1;
      [[ink colorWithAlphaComponent:next(&frame)] setFill];
      [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:0.7 yRadius:0.7] fill];
    }
    for (int i = 0; i < bars.cells; i++) {
      if (bars.icons) { drawIconCell(&cells[i], &bars, dark, scale); continue; }
      [[ink colorWithAlphaComponent:cells[i].alpha] setFill];
      [[NSBezierPath bezierPathWithRoundedRect:cells[i].rect xRadius:cells[i].top yRadius:cells[i].top] fill];
    }
    if (!bars.icons) strokeFrame(cells, &bars, ink, scale);
  });
  image.template = !bars.icons;
  return image;
}

NSArray<NSImage *> *defi_bar_images(uint64_t item, uint64_t frames, const double *numbers, NSArray<NSString *> *texts) {
  Reader in = {numbers, texts};
  NSMutableArray *images = [NSMutableArray new];
  for (uint64_t i = 0; i < frames; i++) [images addObject:item ? barsImage(&in) : marksImage(&in)];
  return images;
}

#pragma mark Frames on a button

/// AppKit draws the button into a layer nested in its own on macOS 26, into its own before.
static CALayer *pixelLayer(NSView *button) {
  for (CALayer *layer in button.layer.sublayers.reverseObjectEnumerator) if (layer.contents) return layer;
  return button.layer;
}

static NSBitmapImageRep *bitmapOf(NSButton *button, dispatch_block_t draw) {
  NSBitmapImageRep *bitmap = [button bitmapImageRepForCachingDisplayInRect:button.bounds];
  NSGraphicsContext *context = bitmap ? [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap] : nil;
  if (!context) return nil;
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = context;
  if (pixelLayer(button).contentsAreFlipped) {
    CGContextTranslateCTM(context.CGContext, 0, button.bounds.size.height);
    CGContextScaleCTM(context.CGContext, 1, -1);
  }
  [button.effectiveAppearance performAsCurrentDrawingAppearance:draw];
  [NSGraphicsContext restoreGraphicsState];
  return bitmap;
}

/// What the button would draw with these images of one size. Its cell draws one solid image, for the menu bar's tint
/// and the place: every frame through it cost three times as much.
NSArray *defi_bar_frames(NSButton *button, NSArray<NSImage *> *images) {
  CGSize size = images.firstObject.size;
  NSButtonCell *cell = [button.cell copy];
  NSImage *solid = [NSImage imageWithSize:size flipped:NO drawingHandler:^BOOL(NSRect rect) {
    [NSColor.blackColor setFill];
    NSRectFill(rect);
    return YES;
  }];
  solid.template = YES;
  cell.image = solid;
  CGRect place = [button backingAlignedRect:[cell imageRectForBounds:button.bounds] options:NSAlignAllEdgesNearest];
  // The cell rounds the size on its own: rounding both edges squeezes the labels by a pixel at 1x.
  place.size = [button backingAlignedRect:(CGRect){CGPointZero, size} options:NSAlignAllEdgesNearest].size;
  NSBitmapImageRep *sample = bitmapOf(button, ^{ [cell drawWithFrame:button.bounds inView:button]; });
  NSColor *tint = [sample colorAtX:sample.pixelsWide / 2 y:sample.pixelsHigh / 2];
  if (tint.alphaComponent <= 0) return @[];
  NSMutableArray *frames = [NSMutableArray new];
  for (NSImage *image in images) {
    CGImageRef frame = bitmapOf(button, ^{
      CGContextRef context = NSGraphicsContext.currentContext.CGContext;
      if (button.flipped) {
        // The cell turns its image over for a flipped view.
        CGContextTranslateCTM(context, 0, 2 * CGRectGetMidY(place));
        CGContextScaleCTM(context, 1, -1);
      }
      dispatch_block_t paint = objc_getAssociatedObject(image, &PAINT);
      if (paint) {
        CGContextSaveGState(context);
        CGContextClipToRect(context, place);
        CGContextTranslateCTM(context, place.origin.x, place.origin.y);
        CGContextScaleCTM(context, place.size.width / size.width, place.size.height / size.height);
        paint();
        CGContextRestoreGState(context);
      } else [image drawInRect:place];
      if (!image.template) return;
      [tint setFill];
      NSRectFillUsingOperation(place, NSCompositingOperationSourceIn);
    }).CGImage;
    if (frame) [frames addObject:(__bridge id)frame];
  }
  return frames;
}

#pragma mark The items

@interface BarItem : NSObject {
 @public
  NSStatusItem *item;
  uint64_t index, drawing;
}
@end

static BarItem *items[2];
static _Atomic uint64_t rates[2];

@implementation BarItem
- (instancetype)initWithIndex:(uint64_t)at name:(NSString *)name visible:(BOOL)visible {
  self = [super init];
  index = at;
  item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
  item.autosaveName = name;
  item.visible = visible;
  item.button.imagePosition = NSImageOnly;
  item.button.target = self;
  item.button.action = @selector(clicked:);
  [item.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
  return self;
}
- (void)clicked:(NSStatusBarButton *)button {
  NSEvent *event = NSApp.currentEvent;
  NSString *place = @"";
  if (event.type == NSEventTypeLeftMouseUp && !(event.modifierFlags & NSEventModifierFlagControl) && button.image && button.window) {
    // The action's event is not always located in the button's window, so read the pointer instead.
    CGPoint pointer = [button convertPoint:[button.window convertPointFromScreen:NSEvent.mouseLocation] fromView:nil];
    place = [NSString stringWithFormat:@"%.3f", pointer.x - (button.bounds.size.width - button.image.size.width) / 2];
  }
  defi_post([NSString stringWithFormat:@"bar-click" FIELD @"%llu" FIELD @"%@", index, place]);
}
- (void)chosen:(NSMenuItem *)choice { defi_post([NSString stringWithFormat:@"bar-do" FIELD @"%@", defi_field(choice.representedObject)]); }
- (void)optionsChanged { defi_post(@"bar-options"); }

/// Shows the final image once and lets the render server play the frames before it: AppKit lays out, redraws and
/// copies a status item for every image it is given, several milliseconds each.
- (void)show:(NSArray<NSImage *> *)images {
  static const double MORPH = 0.2;
  NSStatusBarButton *button = item.button;
  NSImage *final = images.lastObject;
  uint64_t mine = ++drawing;
  [pixelLayer(button) removeAnimationForKey:@"morph"];
  NSScreen *screen = button.window.screen;
  if (images.count == 1 || !screen) button.image = final;
  else {
    NSUInteger count = images.count - 2;
    button.image = images[0];
    [button.window layoutIfNeeded];
    NSArray *frames = defi_bar_frames(button, [images subarrayWithRange:NSMakeRange(1, count)]);
    CALayer *layer = pixelLayer(button);
    if (frames.count != count || !layer) button.image = final;
    else {
      CAKeyframeAnimation *morph = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
      morph.values = frames;
      morph.calculationMode = kCAAnimationDiscrete;
      morph.duration = MORPH;
      float rate = MAX(screen.maximumFramesPerSecond, 60);
      morph.preferredFrameRateRange = CAFrameRateRangeMake(60, rate, rate);
      [layer addAnimation:morph forKey:@"morph"];
      // A morph keeps the widest of both sizes, so the item changes length once, after it.
      if (!CGSizeEqualToSize(images[0].size, final.size)) defi_after(MORPH, ^{ if (self->drawing == mine) button.image = final; });
    }
  }
  rates[index] = (uint64_t)(button.window.screen ?: screen).maximumFramesPerSecond;
}
@end

void defi_bar_start(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    items[0] = [[BarItem alloc] initWithIndex:0 name:@"Defi Workspaces" visible:YES];
    items[1] = [[BarItem alloc] initWithIndex:1 name:@"Defi Columns" visible:NO];
    items[1]->item.button.accessibilityLabel = defi_say(@"Defi columns");
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:items[0] selector:@selector(optionsChanged)
      name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
  });
}

uint64_t defi_bar_options(void) {
  NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
  return (workspace.accessibilityDisplayShouldIncreaseContrast ? 1 : 0) | (workspace.accessibilityDisplayShouldReduceMotion ? 2 : 0) | (defi_overlay_moving() ? 4 : 0);
}

uint64_t defi_bar_rate(uint64_t item) { return rates[item]; }

void defi_bar_visible(uint64_t item, uint64_t visible) { dispatch_async(dispatch_get_main_queue(), ^{ if (items[item]) items[item]->item.visible = visible; }); }

void defi_bar_tip(const uint8_t *name, size_t count, uint64_t update) {
  NSString *workspace = defi_string(name, count);
  dispatch_async(dispatch_get_main_queue(), ^{
    NSString *tip = defi_say_with(update ? @"Defi workspace %@, update available" : @"Defi workspace %@", @[workspace]);
    if (!items[0]) return;
    items[0]->item.button.accessibilityLabel = tip;
    items[0]->item.button.toolTip = tip;
  });
}

void defi_bar_draw(uint64_t item, uint64_t frames, const double *numbers, size_t count, const uint8_t *texts, size_t length) {
  NSData *own = [NSData dataWithBytes:numbers length:count * sizeof(double)];
  NSArray *names = defi_rows(defi_string(texts, length));
  dispatch_async(dispatch_get_main_queue(), ^{ [items[item] show:defi_bar_images(item, frames, own.bytes, names)]; });
}

void defi_bar_wait_still(void) {
  // The spring stops before the landing's 60 ms cross-fade and the workspace border: a morph then shared their frames.
  defi_overlay_when_still(^{ defi_after(0.14, ^{ defi_post(@"bar-still"); }); });
}

NSMenu *defi_bar_menu_of(NSArray<NSString *> *rows, id target) {
  NSMenu *menu = [NSMenu new], *into = menu;
  menu.autoenablesItems = NO;
  for (NSString *row in rows) {
    NSArray<NSString *> *f = defi_fields(row);
    NSString *kind = f[0];
    if ([kind isEqual:@"line"]) { [menu addItem:NSMenuItem.separatorItem]; continue; }
    if ([kind isEqual:@"close"]) { into = menu; continue; }
    BOOL own = [kind isEqual:@"own"] || [kind isEqual:@"on"];
    NSMenuItem *choice = [into addItemWithTitle:own ? f[2] : defi_say_with(f[2], @[f[3]]) action:@selector(chosen:) keyEquivalent:f[4]];
    choice.target = target;
    choice.representedObject = f[1];
    choice.enabled = ![kind isEqual:@"off"];
    if ([kind isEqual:@"on"]) choice.state = NSControlStateValueOn;
    if ([kind isEqual:@"open"]) into = choice.submenu = [NSMenu new];
  }
  return menu;
}

void defi_bar_menu(uint64_t item, const uint8_t *rows, size_t count) {
  NSArray *all = defi_rows(defi_string(rows, count));
  defi_modal(^{
    if (!items[item]) return;
    items[item]->item.menu = defi_bar_menu_of(all, items[item]);
    [items[item]->item.button performClick:nil];
    items[item]->item.menu = nil;
  });
}
