// The pictures of windows and wallpapers: how each is taken, when, and how many are kept sharp.
#import "overlay.h"
#import <CoreImage/CoreImage.h>
#import <IOSurface/IOSurface.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <VideoToolbox/VideoToolbox.h>
#import <compression.h>
#import <dlfcn.h>
#import <os/lock.h>
#import <signal.h>
#import <sys/mman.h>
__asm__(".linker_option \"-framework\", \"CoreImage\"");
__asm__(".linker_option \"-framework\", \"CoreMedia\"");
__asm__(".linker_option \"-framework\", \"CoreVideo\"");
__asm__(".linker_option \"-framework\", \"IOSurface\"");
__asm__(".linker_option \"-framework\", \"QuartzCore\"");
__asm__(".linker_option \"-framework\", \"ScreenCaptureKit\"");
__asm__(".linker_option \"-framework\", \"VideoToolbox\"");
__asm__(".linker_option \"-lcompression\"");

/// Older than this, the app may have drawn something else.
static const double FRESH = 3, WALLPAPER_AGE = 60;
/// A capture takes tens of milliseconds; one still running past this has stalled.
static const double DEADLINE = 0.25, QUICK_DEADLINE = 0.035;
static const NSUInteger MOST_PER_PASS = 3;
static const NSUInteger BUDGET = 128 * 1024 * 1024;

NSNotificationName const DefiPicturesArrived = @"com.qeude.defi.window-captures-arrived";

@implementation ShownWindow
@end
@implementation WindowNote
@end

static double now(void) { return CACurrentMediaTime(); }
static uint32_t windowNumber(uint64_t window) { return window <= UINT32_MAX ? (uint32_t)window : 0; }


#pragma mark Permission

/// While granted, asking takes macOS 10 to 30 ms: a grant is trusted and checked again elsewhere at most once a second.
/// A refusal is checked at once, so a new grant counts.
BOOL defi_capture_allowed(void) {
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  static BOOL granted, checking;
  static double checkedAt = -INFINITY;
  double at = defi_now();
  os_unfair_lock_lock(&lock);
  BOOL trusted = granted, due = granted && !checking && at - checkedAt >= 1;
  if (due) checking = YES;
  os_unfair_lock_unlock(&lock);
  void (^check)(void) = ^{
    BOOL live = CGPreflightScreenCaptureAccess();
    os_unfair_lock_lock(&lock);
    granted = live; checkedAt = at; checking = NO;
    os_unfair_lock_unlock(&lock);
  };
  if (due) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), check);
  if (trusted) return YES;
  check();
  os_unfair_lock_lock(&lock);
  trusted = granted;
  os_unfair_lock_unlock(&lock);
  return trusted;
}

#pragma mark WindowServer's windows

NSArray<NSDictionary *> *defi_describe(NSArray<NSNumber *> *ids) {
  CFMutableArrayRef wanted = CFArrayCreateMutable(NULL, 0, NULL);
  for (NSNumber *id in ids) {
    uint32_t number = windowNumber(id.unsignedLongLongValue);
    if (number) CFArrayAppendValue(wanted, (void *)(uintptr_t)number);
  }
  NSArray *list = CFArrayGetCount(wanted) ? defi_window_rows(wanted) : nil;
  CFRelease(wanted);
  return list ?: @[];
}

static BOOL boundsOf(NSDictionary *window, CGRect *frame) {
  CFDictionaryRef bounds = (__bridge CFDictionaryRef)window[(id)kCGWindowBounds];
  return bounds && CGRectMakeWithDictionaryRepresentation(bounds, frame);
}

NSArray<ShownWindow *> *defi_shown_windows(void) {
  NSArray<NSDictionary *> *list = defi_window_list(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
  NSMutableArray *out = [NSMutableArray arrayWithCapacity:list.count];
  for (NSDictionary *w in list) {
    CGRect frame;
    NSNumber *alpha = w[(id)kCGWindowAlpha] ?: @1;
    if (!boundsOf(w, &frame) || alpha.doubleValue <= 0.01 || frame.size.width <= 1 || frame.size.height <= 1) continue;
    ShownWindow *shown = [ShownWindow new];
    shown->id = [w[(id)kCGWindowNumber] unsignedLongLongValue];
    shown->pid = [w[(id)kCGWindowOwnerPID] intValue];
    shown->layer = [w[(id)kCGWindowLayer] intValue];
    shown->frame = frame;
    [out addObject:shown];
  }
  return out;
}

NSDictionary<NSNumber *, NSValue *> *defi_native_frames(NSArray<NSNumber *> *ids) {
  NSMutableDictionary *out = [NSMutableDictionary new];
  for (NSDictionary *w in defi_describe(ids)) {
    CGRect frame;
    if (boundsOf(w, &frame)) out[w[(id)kCGWindowNumber]] = @(frame);
  }
  return out;
}

/// None while the window is off screen: what is taken there would be what lies behind it.
static BOOL shownFrame(uint64_t window, CGRect *frame) {
  NSDictionary *w = defi_describe(@[@(window)]).firstObject;
  return [w[(id)kCGWindowIsOnscreen] boolValue] && boundsOf(w, frame);
}

static BOOL within(CGRect frame, CGRect screen, double slack) { return CGRectContainsRect(CGRectInset(screen, -slack, -slack), frame); }

static BOOL fullyOnScreen(CGRect frame) {
  OverlayScreen screen;
  return defi_overlay_screen(frame, &screen) && within(frame, screen.frame, 0.5);
}

/// More of the window than a parked one's sliver shows somewhere.
static BOOL showsSomewhere(CGRect frame, BOOL whole) {
  OverlayScreen screens[32];
  int count = defi_overlay_screens(screens);
  for (int i = 0; i < count; i++) {
    CGRect seen = CGRectIntersection(frame, screens[i].frame);
    if (whole ? within(frame, screens[i].frame, 0) : seen.size.width > 1.01 && seen.size.height > 1.01) return YES;
  }
  return NO;
}

static NSDictionary<NSNumber *, NSNumber *> *parentsOf(NSArray<NSNumber *> *ids) {
  static void *(*query)(int32_t, CFArrayRef, uint32_t), *(*result)(void *);
  static bool (*advance)(void *);
  static uint32_t (*number)(void *), (*parent)(void *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    query = defi_skylight("SLSWindowQueryWindows", NULL);
    result = defi_skylight("SLSWindowQueryResultCopyWindows", NULL);
    advance = defi_skylight("SLSWindowIteratorAdvance", NULL);
    number = defi_skylight("SLSWindowIteratorGetWindowID", NULL);
    parent = defi_skylight("SLSWindowIteratorGetParentID", NULL);
  });
  NSMutableDictionary *out = [NSMutableDictionary new];
  if (!ids.count || !query || !result || !advance || !number || !parent) return out;
  void *asked = query(defi_connection(), (__bridge CFArrayRef)ids, 0), *rows = asked ? result(asked) : NULL;
  while (rows && advance(rows)) {
    uint32_t of = parent(rows);
    if (of) out[@(number(rows))] = @(of);
  }
  if (rows) CFRelease(rows);
  if (asked) CFRelease(asked);
  return out;
}

/// macOS 27 hangs an alert's window from a hidden host window, itself the sheet of the managed one.
NSDictionary<NSNumber *, NSNumber *> *defi_attached_owners(NSArray<NSNumber *> *candidates, NSSet<NSNumber *> *managed) {
  NSMutableDictionary *owners = [NSMutableDictionary new], *pending = [NSMutableDictionary new];
  for (NSNumber *id in candidates) if (windowNumber(id.unsignedLongLongValue)) pending[id] = id;
  for (int depth = 0; depth < 4 && pending.count; depth++) {
    NSDictionary *parents = parentsOf([NSSet setWithArray:pending.allValues].allObjects);
    NSMutableDictionary *next = [NSMutableDictionary new];
    for (NSNumber *id in pending) {
      NSNumber *parent = parents[pending[id]];
      if (parent) ([managed containsObject:parent] ? owners : next)[id] = parent;
    }
    pending = next;
  }
  return owners;
}

#pragma mark Reading pixels

BOOL defi_sizes_match(CGSize captured, CGSize native) {
  return fabs(captured.width - native.width) < 3 && fabs(captured.height - native.height) < 3;
}

static CGContextRef canvas(size_t width, size_t height, CGColorSpaceRef space, uint32_t info) {
  CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, info);
  if (c) CGContextSetInterpolationQuality(c, kCGInterpolationNone);
  return c;
}

/// A grid of single pixels, RGBA. Drawing the whole picture would decode, and map, every pixel of it.
static BOOL sampled(CGImageRef image, int side, uint8_t *pixels) {
  size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
  if (width < (size_t)side || height < (size_t)side) return NO;
  memset(pixels, 0, side * side * 4);
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGContextRef c = CGBitmapContextCreate(pixels, side, side, 8, side * 4, space, (uint32_t)kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if (!c) return NO;
  CGContextSetInterpolationQuality(c, kCGInterpolationNone);
  BOOL read = YES;
  for (int row = 0; row < side && read; row++) {
    for (int column = 0; column < side && read; column++) {
      CGImageRef one = CGImageCreateWithImageInRect(image, CGRectMake((2 * column + 1) * width / (2 * side), (2 * row + 1) * height / (2 * side), 1, 1));
      if (one) CGContextDrawImage(c, CGRectMake(column, row, 1, 1), one); else read = NO;
      CGImageRelease(one);
    }
  }
  CGContextRelease(c);
  return read;
}

/// A fullscreen Space, or the slide to one, shows no wallpaper: taken then, it is all black.
BOOL defi_image_is_black(CGImageRef image) {
  uint8_t pixels[36];
  if (!sampled(image, 3, pixels)) return NO;
  for (int i = 0; i < 36; i++) if (i % 4 != 3 && pixels[i] >= 8) return NO;
  return YES;
}

BOOL defi_image_is_opaque(CGImageRef image) {
  CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
  if (alpha == kCGImageAlphaNone || alpha == kCGImageAlphaNoneSkipFirst || alpha == kCGImageAlphaNoneSkipLast) return YES;
  uint8_t pixels[36];
  if (!sampled(image, 3, pixels)) return YES;
  for (int i = 3; i < 36; i += 4) if (pixels[i] < 128) return NO;
  return YES;
}

/// Whether macOS shows something through the window that its own pixels lack: much of an opaque picture differs from
/// the same window taken with what is under it.
BOOL defi_image_needs_backdrop(CGImageRef direct, CGImageRef composite) {
  uint8_t own[100], under[100];
  if (CGImageGetWidth(direct) != CGImageGetWidth(composite) || CGImageGetHeight(direct) != CGImageGetHeight(composite)
      || !sampled(direct, 5, own) || !sampled(composite, 5, under)) return NO;
  int changed = 0, total = 0;
  for (int i = 0; i < 100; i += 4) {
    // A window with its own alpha already shows the desktop through the overlay.
    if (own[i + 3] < 250) return NO;
    int difference = abs(own[i] - under[i]) + abs(own[i + 1] - under[i + 1]) + abs(own[i + 2] - under[i + 2]);
    total += difference;
    if (difference >= 45) changed++;
  }
  return changed >= 6 && total >= 25 * 12;
}

static const uint32_t BGRA = kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;

/// The composite cut to the window's own alpha: a glass sheet keeps the blur, its shadow margin stays clear.
CGImageRef defi_image_masked(CGImageRef composite, CGImageRef direct) {
  size_t width = CGImageGetWidth(direct), height = CGImageGetHeight(direct);
  if (CGImageGetWidth(composite) != width || CGImageGetHeight(composite) != height) return NULL;
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, BGRA);
  CGColorSpaceRelease(space);
  if (!c) return NULL;
  CGRect whole = CGRectMake(0, 0, width, height);
  CGContextDrawImage(c, whole, composite);
  CGContextSetBlendMode(c, kCGBlendModeDestinationIn);
  CGContextDrawImage(c, whole, direct);
  CGImageRef out = CGBitmapContextCreateImage(c);
  CGContextRelease(c);
  return out;
}

static CGContextRef drawn(CGImageRef image, size_t width, size_t height, CGColorSpaceRef space) {
  CGContextRef c = canvas(width, height, space, BGRA);
  if (!c) return NULL;
  CGContextSetBlendMode(c, kCGBlendModeCopy);
  CGContextDrawImage(c, CGRectMake(0, 0, width, height), image);
  return c;
}

/// Rows read along a side.
static const size_t ROWS = 61;

/// Few pixels along a border, still in the picture's own space: Core Graphics converts every pixel of what it draws
/// into another one. Every pixel across it, or a one-pixel frame line would weigh several times its share.
static CGImageRef borderOf(CGImageRef image, CGRect part, BOOL upright) {
  // Prime, so it rarely falls in step with lines of text.
  static const size_t SAMPLES = 251;
  CGImageRef border = CGImageCreateWithImageInRect(image, part);
  if (!border) return NULL;
  CGColorSpaceRef space = CGImageGetColorSpace(border);
  if (CGImageGetBitsPerComponent(border) != 8 || !space || CGColorSpaceGetModel(space) != kCGColorSpaceModelRGB || !CGColorSpaceSupportsOutput(space)) return border;
  size_t width = CGImageGetWidth(border), height = CGImageGetHeight(border);
  CGContextRef c;
  if (upright && height > ROWS) {
    // Thin slices: a picture lies row after row, so drawing a whole side would map every page of it here.
    c = canvas(width, ROWS, space, BGRA);
    if (c) CGContextSetBlendMode(c, kCGBlendModeCopy);
    for (size_t row = 0; c && row < ROWS; row++) {
      CGImageRef slice = CGImageCreateWithImageInRect(border, CGRectMake(0, (2 * row + 1) * height / (2 * ROWS), width, 1));
      if (slice) CGContextDrawImage(c, CGRectMake(0, row, width, 1), slice);
      CGImageRelease(slice);
    }
  } else c = drawn(border, upright ? width : MIN(width, SAMPLES), height, space);
  CGImageRef few = c ? CGBitmapContextCreateImage(c) : NULL;
  if (c) CGContextRelease(c);
  if (!few) return border;
  CGImageRelease(border);
  return few;
}

/// Mean premultiplied sRGB and alpha.
static BOOL meanColor(CGImageRef image, double out[4]) {
  if (!image) return NO;
  size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = drawn(image, width, height, space);
  CGColorSpaceRelease(space);
  uint8_t *data = c ? CGBitmapContextGetData(c) : NULL;
  if (data) {
    size_t stride = CGBitmapContextGetBytesPerRow(c);
    uint64_t sum[4] = {0};
    for (size_t y = 0; y < height; y++) {
      for (size_t x = 0; x < width; x++) for (int k = 0; k < 4; k++) sum[k] += data[y * stride + x * 4 + k];
    }
    double count = 255.0 * width * height;
    out[0] = sum[2] / count; out[1] = sum[1] / count; out[2] = sum[0] / count; out[3] = sum[3] / count;
  }
  if (c) CGContextRelease(c);
  return data != NULL;
}

/// The colour of the right and bottom borders, without the rounded corners: their transparency would let the desktop
/// show through an opaque window's fill. NULL when transparent.
CGColorRef defi_image_edge(CGImageRef image) {
  long width = CGImageGetWidth(image), height = CGImageGetHeight(image);
  long strip = MAX(width / 50, 2), corner = MIN(80, MIN(width / 4, height / 4));
  CGImageRef side = borderOf(image, CGRectMake(width - strip, corner, strip, height - 2 * corner), YES);
  CGImageRef foot = borderOf(image, CGRectMake(corner, height - strip, width - 2 * corner, strip), NO);
  double right[4], bottom[4], mean[4];
  BOOL read = meanColor(side, right) && meanColor(foot, bottom);
  CGImageRelease(side);
  CGImageRelease(foot);
  if (!read) return NULL;
  // The bottom half over the right one, so both weigh the same.
  for (int i = 0; i < 4; i++) mean[i] = bottom[i] * 0.5 + right[i] * (1 - 0.5 * bottom[3]);
  if (mean[3] * 255 < 0.5) return NULL;
  return CGColorCreateSRGB(mean[0] / mean[3], mean[1] / mean[3], mean[2] / mean[3], mean[3]);
}

#pragma mark Pictures

/// What a picture's pixels say, read when first asked and shared by the stand-ins of the same pixels.
@interface PictureLook : NSObject {
 @public
  id image;
  id edge;
  /// The band the Overview draws behind a title.
  id blur;
  CGSize blurCard;
  BOOL edgeRead, opaqueRead, opaque, summed;
  uint64_t sum;
}
@end
@implementation PictureLook
@end

/// A full picture, compressed: a window shrinks tens of times and comes back in about 10 ms.
@interface PackedPixels : NSObject {
 @public
  NSData *data;
  size_t width, height, stride;
  id space;
}
@end
@implementation PackedPixels
@end

@interface WindowPicture () {
 @public
  PictureLook *look;
  /// Keeps the surface under `contents`.
  id buffer;
  PackedPixels *full;
  /// A restored picture's stand-in: reducing it again costs nothing.
  id standIn;
  NSUInteger bytes;
}
@end

@implementation WindowPicture

- (id)copyWithZone:(NSZone *)zone {
  WindowPicture *p = [WindowPicture new];
  p->contents = contents; p->size = size; p->takenAt = takenAt; p->scale = scale; p->composited = composited; p->backdrop = backdrop;
  p->app = app; p->pid = pid; p->reduced = reduced; p->look = look; p->buffer = buffer; p->full = full; p->standIn = standIn; p->bytes = bytes;
  return p;
}

- (CGColorRef)edge {
  @synchronized(look) {
    if (!look->edgeRead) {
      look->edge = look->image ? CFBridgingRelease(defi_image_edge((__bridge CGImageRef)look->image)) : nil;
      look->edgeRead = YES;
      if (look->opaqueRead) look->image = nil;
    }
    return (__bridge CGColorRef)look->edge;
  }
}

- (BOOL)opaque {
  @synchronized(look) {
    if (!look->opaqueRead) {
      look->opaque = !look->image || defi_image_is_opaque((__bridge CGImageRef)look->image);
      look->opaqueRead = YES;
      if (look->edgeRead) look->image = nil;
    }
    return look->opaque;
  }
}

@end

static CGImageRef imageOf(WindowPicture *p) { return p && CFGetTypeID((__bridge CFTypeRef)p->contents) == CGImageGetTypeID() ? (__bridge CGImageRef)p->contents : NULL; }

WindowPicture *defi_new_picture(id contents, id buffer, CGSize size, double scale) {
  WindowPicture *p = [WindowPicture new];
  p->contents = contents; p->buffer = buffer; p->size = size; p->scale = scale; p->takenAt = now(); p->backdrop = -1; p->app = @"";
  p->look = [PictureLook new];
  CGImageRef image = imageOf(p);
  p->look->image = (__bridge id)image;
  p->bytes = buffer ? CVPixelBufferGetBytesPerRow((__bridge CVPixelBufferRef)buffer) * CVPixelBufferGetHeight((__bridge CVPixelBufferRef)buffer)
    : image ? CGImageGetBytesPerRow(image) * CGImageGetHeight(image) : (NSUInteger)(size.width * size.height * scale * scale * 4);
  return p;
}

static id surface(size_t width, size_t height) {
  CVPixelBufferRef out = NULL;
  CVPixelBufferCreate(NULL, width, height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &out);
  return CFBridgingRelease(out);
}

/// Carries the capture's colour space: an untagged surface is read as sRGB and Display P3 windows looked washed out.
static id taggedImage(id buffer) {
  CGImageRef image = NULL;
  VTCreateCGImageFromCVPixelBuffer((__bridge CVPixelBufferRef)buffer, NULL, &image);
  return CFBridgingRelease(image);
}

/// Core Image reads the capture on the GPU: copies through Core Graphics kept the whole picture allocated.
static id surfaceOf(CGImageRef image) {
  static CIContext *context;
  static dispatch_once_t once;
  // No colour management: pixels are copied as captured.
  dispatch_once(&once, ^{ context = [CIContext contextWithOptions:@{kCIContextWorkingColorSpace: NSNull.null, kCIContextOutputColorSpace: NSNull.null, kCIContextCacheIntermediates: @NO}]; });
  size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
  id out = surface(width, height);
  if (out) [context render:[CIImage imageWithCGImage:image] toCVPixelBuffer:(__bridge CVPixelBufferRef)out bounds:CGRectMake(0, 0, width, height) colorSpace:nil];
  return out;
}

/// A quarter of a 5K window still reads as the window, for the few frames a restoration takes and in Overview cards.
static BOOL reducedPixels(CGImageRef image, size_t *width, size_t *height) {
  if (!image) return NO;
  double scale = 1024.0 / MAX(CGImageGetWidth(image), CGImageGetHeight(image));
  if (scale >= 1) return NO;
  *width = MAX((size_t)(CGImageGetWidth(image) * scale), 1);
  *height = MAX((size_t)(CGImageGetHeight(image) * scale), 1);
  return YES;
}

static BOOL reducible(WindowPicture *p) {
  size_t width, height;
  return !p->reduced && reducedPixels(imageOf(p), &width, &height);
}

/// The hardware scaler: Core Image kept hundreds of megabytes of intermediate surfaces, and the CPU was the largest cost.
static id scaledImage(id source, size_t width, size_t height, CGColorSpaceRef space) {
  static VTPixelTransferSessionRef session;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    if (VTPixelTransferSessionCreate(NULL, &session) == noErr) VTSessionSetProperty(session, kVTPixelTransferPropertyKey_DownsamplingMode, kVTDownsamplingMode_Average);
  });
  id out = surface(width, height), image = nil;
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  os_unfair_lock_lock(&lock);
  if (out && session && VTPixelTransferSessionTransferImage(session, (__bridge CVPixelBufferRef)source, (__bridge CVPixelBufferRef)out) == noErr) image = taggedImage(out);
  os_unfair_lock_unlock(&lock);
  if (!image || !space) return image;
  return CFBridgingRelease(CGImageCreateCopyWithColorSpace((__bridge CGImageRef)image, space)) ?: image;
}

/// Nil when it would not take a quarter of its size (video, photos): the window is then taken again instead.
static PackedPixels *packed(CVPixelBufferRef source, CGColorSpaceRef space) {
  size_t stride = CVPixelBufferGetBytesPerRow(source), height = CVPixelBufferGetHeight(source), length = stride * height, room = length / 4;
  // Our own pages: the allocator would keep a freed block of several megabytes.
  uint8_t *pages = room ? mmap(NULL, room, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0) : MAP_FAILED;
  if (pages == MAP_FAILED) return nil;
  size_t count = compression_encode_buffer(pages, room, CVPixelBufferGetBaseAddress(source), length, NULL, COMPRESSION_LZ4);
  PackedPixels *out = nil;
  if (count) {
    out = [PackedPixels new];
    out->data = [NSData dataWithBytes:pages length:count];
    out->width = CVPixelBufferGetWidth(source); out->height = height; out->stride = stride;
    out->space = (__bridge id)space;
  }
  munmap(pages, room);
  return out;
}

static id unpacked(PackedPixels *packed) {
  id out = surface(packed->width, packed->height);
  CVPixelBufferRef buffer = (__bridge CVPixelBufferRef)out;
  if (!out || CVPixelBufferGetBytesPerRow(buffer) != packed->stride) return nil;
  CVPixelBufferLockBaseAddress(buffer, 0);
  size_t length = packed->stride * packed->height;
  size_t count = compression_decode_buffer(CVPixelBufferGetBaseAddress(buffer), length, packed->data.bytes, packed->data.length, NULL, COMPRESSION_LZ4);
  CVPixelBufferUnlockBaseAddress(buffer, 0);
  if (count != length) return nil;
  if (packed->space) CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, (__bridge CFTypeRef)packed->space, kCVAttachmentMode_ShouldPropagate);
  return out;
}

static WindowPicture *replaced(WindowPicture *p, id contents, id buffer, double width) {
  WindowPicture *out = defi_new_picture(contents, buffer, p->size, width / MAX(p->size.width, 1));
  out->takenAt = p->takenAt; out->composited = p->composited; out->backdrop = p->backdrop; out->app = p->app; out->pid = p->pid; out->full = p->full;
  return out;
}

/// The same window at fewer pixels: everyone draws it unchanged.
WindowPicture *defi_picture_reduced(WindowPicture *p) {
  if (p->standIn && p->full) {
    WindowPicture *out = replaced(p, p->standIn, nil, CGImageGetWidth((__bridge CGImageRef)p->standIn));
    out->reduced = YES; out->look = p->look;
    return out;
  }
  size_t width, height;
  CGImageRef image = imageOf(p);
  if (!reducedPixels(image, &width, &height)) return nil;
  id source = p->buffer ?: surfaceOf(image);
  if (!source) return nil;
  CVPixelBufferRef buffer = (__bridge CVPixelBufferRef)source;
  CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
  id small = scaledImage(source, width, height, CGImageGetColorSpace(image));
  WindowPicture *out = small ? replaced(p, small, nil, width) : nil;
  if (out && !out->full) out->full = packed(buffer, CGImageGetColorSpace(image));
  CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
  if (!out) return nil;
  out->reduced = YES;
  // Keeps what was already read; the stand-in reads the rest from its own few pixels.
  @synchronized(p->look) {
    out->look->edge = p->look->edge; out->look->edgeRead = p->look->edgeRead;
    out->look->opaque = p->look->opaque; out->look->opaqueRead = p->look->opaqueRead;
  }
  return out;
}

WindowPicture *defi_picture_restored(WindowPicture *p) {
  id buffer = p->reduced && p->full ? unpacked(p->full) : nil, image = buffer ? taggedImage(buffer) : nil;
  if (!image) return nil;
  WindowPicture *out = replaced(p, image, buffer, p->full->width);
  out->standIn = (__bridge id)imageOf(p);
  // The same pixels: decoding the full picture to read them again is spared.
  out->look = p->look;
  return out;
}

#pragma mark The pictures kept

static os_unfair_lock storeLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, WindowPicture *> *pictures;
static NSMutableDictionary<NSNumber *, NSNumber *> *shownAt;
static NSMutableSet<NSNumber *> *reducing, *restoring;
static NSMutableDictionary<NSNumber *, id> *backgrounds, *icons;
static NSUInteger limit = BUDGET, fullLimit = BUDGET;
static BOOL budgetDeferred;
static atomic_ullong failures;
static atomic_int passing, slow;

__attribute__((constructor)) static void prepare(void) {
  pictures = [NSMutableDictionary new]; shownAt = [NSMutableDictionary new]; reducing = [NSMutableSet new]; restoring = [NSMutableSet new];
  backgrounds = [NSMutableDictionary new]; icons = [NSMutableDictionary new];
}

/// Reductions run one at a time, each on a surface of the full size.
static dispatch_queue_t pixels(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("com.qeude.defi.capture-pixels", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
  return queue;
}

#define STORED(body) ({ os_unfair_lock_lock(&storeLock); typeof(body) got = (body); os_unfair_lock_unlock(&storeLock); got; })

WindowPicture *defi_picture(uint64_t window) { return STORED(pictures[@(window)]); }
id defi_background(uint32_t display) { return STORED(backgrounds[@(display)]); }

/// What the pictures cost, the most recently shown first: full until the budget, then reduced, and dropped when too small
/// to reduce. Once one is reduced every older one is too, so only recency decides. `what` gets 0, 1 (reduce) or 2 (drop).
void defi_capture_budget(const uint64_t *ids, const uint64_t *bytes, const uint8_t *shrinks, const double *shown, size_t count, uint64_t room, uint8_t *what) {
  NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:count];
  for (size_t i = 0; i < count; i++) [order addObject:@(i)];
  [order sortUsingComparator:^(NSNumber *a, NSNumber *b) {
    size_t i = a.unsignedLongValue, j = b.unsignedLongValue;
    if (shown[i] != shown[j]) return shown[i] > shown[j] ? NSOrderedAscending : NSOrderedDescending;
    return ids[i] < ids[j] ? NSOrderedAscending : NSOrderedDescending;
  }];
  BOOL whole = YES;
  for (NSNumber *n in order) {
    size_t i = n.unsignedLongValue;
    what[i] = (whole || !shrinks[i]) && bytes[i] <= room ? 0 : shrinks[i] ? 1 : 2;
    if (what[i]) whole = NO; else room -= bytes[i];
  }
}

/// The plan for every picture kept, as if the reduced ones that can be restored were full when `restored`. Under the lock.
static NSDictionary<NSNumber *, NSNumber *> *budget(BOOL restored) {
  NSArray<NSNumber *> *keys = pictures.allKeys;
  size_t count = keys.count;
  uint64_t *ids = calloc(count + 1, 8), *bytes = calloc(count + 1, 8);
  uint8_t *shrinks = calloc(count + 1, 1), *what = calloc(count + 1, 1);
  double *shown = calloc(count + 1, 8);
  for (size_t i = 0; i < count; i++) {
    WindowPicture *p = pictures[keys[i]];
    BOOL returns = restored && p->reduced && p->full;
    ids[i] = keys[i].unsignedLongLongValue;
    bytes[i] = returns ? p->full->stride * p->full->height : p->reduced ? 0 : p->bytes;
    shrinks[i] = returns || reducible(p);
    shown[i] = shownAt[keys[i]].doubleValue;
  }
  defi_capture_budget(ids, bytes, shrinks, shown, count, limit, what);
  NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:count];
  for (size_t i = 0; i < count; i++) out[keys[i]] = @(what[i]);
  free(ids); free(bytes); free(shrinks); free(what); free(shown);
  return out;
}

void defi_enforce_budget(void) {
  // A reduction reads and compresses a full picture, on the GPU too: never while the compositor draws a motion.
  if (defi_overlay_moving()) {
    if (STORED(({ BOOL was = budgetDeferred; budgetDeferred = YES; was; }))) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), pixels(), ^{
      (void)STORED(budgetDeferred = NO);
      defi_enforce_budget();
    });
    return;
  }
  NSMutableArray<NSNumber *> *work = [NSMutableArray new];
  NSMutableArray<WindowPicture *> *old = [NSMutableArray new];
  os_unfair_lock_lock(&storeLock);
  NSDictionary<NSNumber *, NSNumber *> *plan = budget(NO);
  for (NSNumber *id in plan) {
    if (plan[id].intValue == 2) [pictures removeObjectForKey:id];
    if (plan[id].intValue != 1 || [reducing containsObject:id]) continue;
    [reducing addObject:id];
    [work addObject:id];
    [old addObject:pictures[id]];
  }
  os_unfair_lock_unlock(&storeLock);
  if (!work.count) return;
  dispatch_async(pixels(), ^{
    BOOL again = NO;
    for (NSUInteger i = 0; i < work.count; i++) {
      if (defi_overlay_moving()) {
        os_unfair_lock_lock(&storeLock);
        for (NSUInteger k = i; k < work.count; k++) [reducing removeObject:work[k]];
        os_unfair_lock_unlock(&storeLock);
        again = YES;
        break;
      }
      WindowPicture *small;
      @autoreleasepool { small = defi_picture_reduced(old[i]); }
      os_unfair_lock_lock(&storeLock);
      [reducing removeObject:work[i]];
      WindowPicture *current = pictures[work[i]];
      // A newer capture replaced it meanwhile: planned again once this batch ends.
      if (!current || current->contents != old[i]->contents) again = YES;
      else {
        // Keeps an expiry made while reducing.
        if (small) small->takenAt = current->takenAt;
        pictures[work[i]] = small;
      }
      os_unfair_lock_unlock(&storeLock);
    }
    if (again) defi_enforce_budget();
    defi_pictures_arrived();
  });
}

void defi_keep_picture(uint64_t window, WindowPicture *picture, WindowNote *note, BOOL enforces) {
  WindowPicture *p = [picture copy];
  p->app = note->app ?: @""; p->pid = note->pid;
  (void)STORED(pictures[@(window)] = p);
  if (enforces) defi_enforce_budget();
}

/// One number for the pixels of an image. A word that changes always changes it. 0 when they cannot be read.
static uint64_t sumOf(CGImageRef image) {
  if (!image || CGImageGetBitsPerPixel(image) != 32) return 0;
  NSData *data = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(image)));
  size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image), stride = CGImageGetBytesPerRow(image);
  if (!height || data.length < stride * (height - 1) + width * 4) return 0;
  typedef uint32_t Lanes __attribute__((ext_vector_type(16)));
  Lanes lanes = 0;
  lanes[0] = (uint32_t)width;
  lanes[1] = (uint32_t)height;
  // Row by row: the padding after a row is not part of the picture.
  for (size_t y = 0; y < height; y++) {
    const uint8_t *row = (const uint8_t *)data.bytes + y * stride;
    for (size_t x = 0; x < width; x += 16) {
      Lanes words = 0;
      if (x + 16 <= width) memcpy(&words, row + x * 4, sizeof words); else memcpy(&words, row + x * 4, (width - x) * 4);
      lanes = (lanes ^ words) * 0x9E3779B1;
      lanes ^= lanes >> 15;
    }
  }
  uint64_t sum = 0;
  for (int i = 0; i < 16; i++) { sum = (sum ^ lanes[i]) * 0x9E3779B97F4A7C15; sum ^= sum >> 32; }
  return sum ?: 1;
}

static uint64_t pictureSum(WindowPicture *p) {
  @synchronized(p->look) {
    if (!p->look->summed) { p->look->sum = sumOf(imageOf(p)); p->look->summed = YES; }
    return p->look->sum;
  }
}

/// `next`, or the picture kept when both show the same pixels: its card then has nothing to fade in, blur or draw.
static WindowPicture *unlessSame(uint64_t window, WindowPicture *next) {
  WindowPicture *kept = defi_picture(window);
  if (!kept || kept->reduced || kept->scale != next->scale || !CGSizeEqualToSize(kept->size, next->size) || kept->composited != next->composited) return next;
  uint64_t sum = pictureSum(next);
  if (!sum || sum != pictureSum(kept)) return next;
  WindowPicture *same = [kept copy];
  same->takenAt = next->takenAt;
  return same;
}

void defi_pictures_shown(NSArray<NSNumber *> *ids, double at) {
  os_unfair_lock_lock(&storeLock);
  for (NSNumber *id in ids) shownAt[id] = @(at);
  os_unfair_lock_unlock(&storeLock);
}

NSSet<NSNumber *> *defi_pictures_restore(NSArray<NSNumber *> *ids) {
  NSMutableSet *kept = [NSMutableSet new];
  NSMutableArray<NSNumber *> *work = [NSMutableArray new];
  NSMutableArray<WindowPicture *> *old = [NSMutableArray new];
  os_unfair_lock_lock(&storeLock);
  NSDictionary<NSNumber *, NSNumber *> *plan = budget(YES);
  for (NSNumber *id in ids) {
    WindowPicture *p = pictures[id];
    if (!p || !p->reduced || !p->full || plan[id].intValue) continue;
    [kept addObject:id];
    if ([restoring containsObject:id]) continue;
    [restoring addObject:id];
    [work addObject:id];
    [old addObject:p];
  }
  os_unfair_lock_unlock(&storeLock);
  if (!work.count) return kept;
  dispatch_async(pixels(), ^{
    // Together: the windows a motion waits for sharpen within a frame or two.
    dispatch_apply(work.count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
      WindowPicture *sharp;
      @autoreleasepool { sharp = defi_picture_restored(old[i]); }
      os_unfair_lock_lock(&storeLock);
      [restoring removeObject:work[i]];
      WindowPicture *current = pictures[work[i]];
      if (sharp && current && current->contents == old[i]->contents) {
        sharp->takenAt = current->takenAt;
        pictures[work[i]] = sharp;
      }
      os_unfair_lock_unlock(&storeLock);
    });
    defi_enforce_budget();
    defi_pictures_arrived();
  });
  return kept;
}

/// Three screens of the largest display stay sharp: with less, every step on a 5K display reduced and restored pictures.
void defi_keep_displays(OverlayScreen *screens, int count) {
  NSUInteger largest = 0;
  NSMutableSet *ids = [NSMutableSet new];
  for (int i = 0; i < count; i++) {
    OverlayScreen s = screens[i];
    largest = MAX(largest, (NSUInteger)(s.frame.size.width * s.frame.size.height * s.scale * s.scale * 4));
    [ids addObject:@(s.display)];
  }
  NSUInteger fitted = MAX(BUDGET, 3 * largest);
  os_unfair_lock_lock(&storeLock);
  for (NSNumber *id in backgrounds.allKeys) if (![ids containsObject:id]) [backgrounds removeObjectForKey:id];
  BOOL changed = fitted != fullLimit;
  if (limit == fullLimit) limit = fitted;
  fullLimit = fitted;
  os_unfair_lock_unlock(&storeLock);
  if (changed) defi_enforce_budget();
}

void defi_clear_pictures(void) {
  os_unfair_lock_lock(&storeLock);
  [pictures removeAllObjects]; [backgrounds removeAllObjects]; [reducing removeAllObjects];
  os_unfair_lock_unlock(&storeLock);
}

/// Under pressure the budget is a quarter, but never less than twice the displays: the windows in view and those a
/// motion brings in stay sharp.
void defi_capture_pressure(uint32_t level) {
  if (level & DISPATCH_MEMORYPRESSURE_CRITICAL) defi_clear_pictures();
  OverlayScreen screens[32];
  int count = defi_overlay_screens(screens);
  NSUInteger all = 0;
  for (int i = 0; i < count; i++) all += (NSUInteger)(screens[i].frame.size.width * screens[i].frame.size.height * screens[i].scale * screens[i].scale * 4);
  (void)STORED(limit = level & DISPATCH_MEMORYPRESSURE_NORMAL ? fullLimit : MIN(fullLimit, MAX(fullLimit / 4, 2 * all)));
  defi_enforce_budget();
}

id defi_app_icon(pid_t pid, BOOL load) {
  id icon = STORED(icons[@(pid)]);
  if (icon || !load) return icon;
  NSRect rect = NSMakeRect(0, 0, 64, 64);
  icon = (__bridge id)[[NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon CGImageForProposedRect:&rect context:nil hints:nil];
  if (icon) (void)STORED(icons[@(pid)] = icon);
  return icon;
}

static void prepareIcons(NSArray<WindowNote *> *windows) {
  NSMutableSet *missing = [NSMutableSet new];
  for (WindowNote *w in windows) if (!defi_app_icon(w->pid, NO)) [missing addObject:@(w->pid)];
  for (NSNumber *pid in missing) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool { defi_app_icon(pid.intValue, YES); } });
}

#pragma mark Taking a picture

/// macOS can hold a capture for minutes, as after a cold boot. Each one has a thread of its own, left alone past the
/// deadline; while one is stalled the others answer nil at once.
id defi_bounded_capture(atomic_int *stalled, double deadline, id (^work)(void)) {
  if (atomic_load(stalled)) return nil;
  __block id output = nil;
  __block BOOL finished = NO, abandoned = NO;
  NSObject *lock = [NSObject new];
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  NSThread *thread = [[NSThread alloc] initWithBlock:^{
    @autoreleasepool {
      id got = work();
      @synchronized(lock) {
        finished = YES;
        output = got;
        if (abandoned) atomic_fetch_sub(stalled, 1);
      }
      dispatch_semaphore_signal(done);
    }
  }];
  thread.qualityOfService = NSQualityOfServiceUserInitiated;
  [thread start];
  dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(deadline * NSEC_PER_SEC)));
  @synchronized(lock) {
    if (finished) return output;
    abandoned = YES;
    atomic_fetch_add(stalled, 1);
  }
  os_log_error(defi_overlay_log(), "capture-stalled");
  return nil;
}

/// Private, read only: WindowServer's own copy of a window, in tens of milliseconds where ScreenCaptureKit takes a second.
static CFArrayRef (*captureWindows)(int32_t, uint32_t *, uint32_t, uint32_t);
/// Public, but newer SDKs hide it: a window with what is on screen below it, which glass needs.
static CGImageRef (*captureComposite)(CGRect, uint32_t, uint32_t, uint32_t);

static void findCaptures(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    captureWindows = defi_connection() ? defi_skylight("CGSHWCaptureWindowList", "SLSHWCaptureWindowList") : NULL;
    void *graphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
    captureComposite = graphics ? dlsym(graphics, "CGWindowListCreateImage") : NULL;
  });
}

static BOOL canCaptureDirect(void) { findCaptures(); return captureWindows != NULL; }
BOOL defi_can_capture(void) { findCaptures(); return captureWindows || captureComposite; }

/// Only what WindowServer shows: capturing the hidden window of a macOS 27 alert blanks it until it draws again.
static NSArray *captured(NSArray<NSNumber *> *ids, BOOL quick) {
  if (!canCaptureDirect()) return nil;
  static atomic_int stalled, quickStalled;
  return defi_bounded_capture(quick ? &quickStalled : &stalled, quick ? QUICK_DEADLINE : DEADLINE, ^id {
    uint32_t numbers[ids.count + 1], count = 0;
    for (NSDictionary *w in defi_describe(ids)) if ([w[(id)kCGWindowIsOnscreen] boolValue]) numbers[count++] = [w[(id)kCGWindowNumber] unsignedIntValue];
    // Bit 11 ignores the global clip shape, bit 15 keeps what lies beyond the display: a parked window comes whole.
    if (!count) return nil;
    CFArrayRef images;
    DEFI_CAUSE("capture", images = captureWindows(defi_connection(), numbers, count, 1 << 11 | 1 << 15));
    return CFBridgingRelease(images);
  });
}

/// Whether these 4 points across are clear from top to bottom. Its middle answers for nearly every window.
static BOOL isClear(CGImageRef image, CGRect side) {
  size_t height = (size_t)side.size.height, rows = MIN(ROWS, height);
  CGColorSpaceRef space = CGImageGetColorSpace(image), own = NULL;
  if (!space || CGColorSpaceGetModel(space) != kCGColorSpaceModelRGB || !CGColorSpaceSupportsOutput(space)) space = own = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  uint8_t pixels[16];
  CGContextRef c = CGBitmapContextCreate(pixels, 4, 1, 8, sizeof pixels, space, BGRA);
  CGColorSpaceRelease(own);
  if (!c) return NO;
  CGContextSetBlendMode(c, kCGBlendModeCopy);
  size_t sum = 0;
  BOOL clear = YES;
  for (size_t i = 0; clear && i < rows; i++) {
    size_t row = (i + rows / 2) % rows;
    CGImageRef slice = CGImageCreateWithImageInRect(image, CGRectMake(side.origin.x, side.origin.y + (2 * row + 1) * height / (2 * rows), 4, 1));
    if (slice) {
      CGContextDrawImage(c, CGRectMake(0, 0, 4, 1), slice);
      sum += pixels[3] + pixels[7] + pixels[11] + pixels[15];
    }
    clear = slice && sum < 2 * rows;
    CGImageRelease(slice);
  }
  CGContextRelease(c);
  return clear;
}

/// Whether one side of the image is empty from top to bottom, rounded corners aside.
BOOL defi_image_is_cut(CGImageRef image) {
  long width = CGImageGetWidth(image), height = CGImageGetHeight(image), corner = MIN(80, height / 4);
  if (width < 16 || height < 16) return NO;
  return isClear(image, CGRectMake(0, corner, 4, height - 2 * corner)) || isClear(image, CGRectMake(width - 4, corner, 4, height - 2 * corner));
}

/// A slide between Spaces lasts less; a window empty along a side for longer is made that way.
static double const CUT_SECONDS = 1.5;
static atomic_uint cuts;

/// While macOS slides to another Space, it draws only what shows of a window: such an image is refused.
static id capturedOne(uint64_t window, BOOL quick) {
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  static NSMutableDictionary<NSNumber *, NSNumber *> *since;
  NSArray *images = captured(@[@(window)], quick);
  // Out of sight, a window's next slide is another one.
  BOOL cut = images.count == 1 && defi_image_is_cut((__bridge CGImageRef)images[0]);
  os_unfair_lock_lock(&lock);
  if (!since) since = [NSMutableDictionary new];
  if (!cut) [since removeObjectForKey:@(window)];
  else if (!since[@(window)]) since[@(window)] = @(now());
  BOOL refused = cut && now() - since[@(window)].doubleValue < CUT_SECONDS;
  os_unfair_lock_unlock(&lock);
  if (refused) atomic_fetch_add(&cuts, 1);
  return refused || images.count != 1 ? nil : images[0];
}

/// Its size in points, whatever the display's scale; 0 when the image is not of a window that large.
double defi_captured_scale(size_t width, size_t height, CGSize native) {
  for (NSNumber *scale in @[@2, @1, @3]) {
    double s = scale.doubleValue;
    if (defi_sizes_match(CGSizeMake(width / s, height / s), native)) return s;
  }
  return 0;
}

static double scaleOf(id image, CGSize native) {
  return image ? defi_captured_scale(CGImageGetWidth((__bridge CGImageRef)image), CGImageGetHeight((__bridge CGImageRef)image), native) : 0;
}

/// An image of a window, and where the window was.
@interface CapturedShot : NSObject {
 @public
  id image;
  CGRect frame;
  BOOL composited;
  int backdrop;
}
@end
@implementation CapturedShot
@end

CapturedShot *defi_shot(id image, CGRect frame, BOOL composited) {
  CapturedShot *s = [CapturedShot new];
  s->image = image; s->frame = frame; s->composited = composited; s->backdrop = -1;
  return s;
}

/// Apps move and resize in two steps, so the frame is read again after the image and must not have changed.
CapturedShot *defi_steady_composite(BOOL (^frameNow)(CGRect *), id (^take)(CGRect)) {
  for (int attempt = 0; attempt < 2; attempt++) {
    CGRect before, after;
    if (!frameNow(&before) || before.size.width < 1 || before.size.height < 1) continue;
    id image = take(before);
    if (!image || !frameNow(&after) || !scaleOf(image, before.size)) continue;
    if (fabs(before.origin.x - after.origin.x) <= 0.5 && fabs(before.origin.y - after.origin.y) <= 0.5
        && fabs(before.size.width - after.size.width) <= 0.5 && fabs(before.size.height - after.size.height) <= 0.5) return defi_shot(image, before, YES);
  }
  return nil;
}

static CapturedShot *compositeOf(uint64_t window) {
  static atomic_int stalled;
  findCaptures();
  if (!captureComposite) return nil;
  return defi_steady_composite(^(CGRect *frame) { return (BOOL)(shownFrame(window, frame) && fullyOnScreen(*frame)); }, ^id (CGRect frame) {
    return defi_bounded_capture(&stalled, DEADLINE, ^id { return CFBridgingRelease(captureComposite(frame, 1 << 2 | 1 << 3, windowNumber(window), 1 << 0 | 1 << 3)); });
  });
}

static BOOL sameSize(CapturedShot *a, CapturedShot *b) {
  return CGImageGetWidth((__bridge CGImageRef)a->image) == CGImageGetWidth((__bridge CGImageRef)b->image)
    && CGImageGetHeight((__bridge CGImageRef)a->image) == CGImageGetHeight((__bridge CGImageRef)b->image);
}

/// A window by its own pixels, or with what lies behind it when its app needs that; the previous picture says which.
/// Nil with `kept` set when that picture stays the best one.
CapturedShot *defi_take(WindowPicture *previous, CapturedShot *taken, CapturedShot *(^direct)(void), CapturedShot *(^composite)(void), BOOL *kept) {
  *kept = NO;
  CapturedShot *shot = nil;
  if (previous && previous->backdrop >= 0) {
    shot = previous->backdrop ? composite() : taken ?: direct() ?: composite();
    if (shot) shot->backdrop = previous->backdrop; else *kept = YES;
    return shot;
  }
  shot = taken ?: direct();
  if (!shot) {
    shot = composite();
    *kept = !shot && previous;
    return shot;
  }
  CGImageRef image = (__bridge CGImageRef)shot->image;
  if (!defi_image_is_opaque(image)) {
    shot->backdrop = 0;
    return shot;
  }
  CapturedShot *under = composite(), *again = under && sameSize(under, shot) ? direct() : nil;
  if (!again || !sameSize(again, shot)) return shot;
  // Content that changed between the two direct captures would read as a backdrop.
  BOOL needs = !defi_image_needs_backdrop(image, (__bridge CGImageRef)again->image) && defi_image_needs_backdrop(image, (__bridge CGImageRef)under->image);
  CapturedShot *out = needs ? under : shot;
  out->backdrop = needs;
  return out;
}

static CapturedShot *takeWindow(uint64_t window, pid_t pid, CGRect fallback, id taken, BOOL quick, BOOL *kept) {
  WindowPicture *previous = defi_picture(window);
  if (previous && previous->pid != pid) previous = nil;
  return defi_take(previous, taken ? defi_shot(taken, fallback, NO) : nil, ^CapturedShot * {
    id image = capturedOne(window, quick);
    CGRect frame = fallback;
    if (!image) return nil;
    shownFrame(window, &frame);
    return defi_shot(image, frame, NO);
  }, ^CapturedShot * { return quick ? nil : compositeOf(window); }, kept);
}

/// `scale` 0 asks for an image the size of its window. Otherwise macOS may still grow it in, a few points off.
static WindowPicture *pictured(CapturedShot *shot, double scale) {
  if (!shot) return nil;
  if (!scale) scale = scaleOf(shot->image, shot->frame.size);
  if (!scale) return nil;
  CGImageRef image = (__bridge CGImageRef)shot->image;
  WindowPicture *p = defi_new_picture(shot->image, nil, CGSizeMake(CGImageGetWidth(image) / scale, CGImageGetHeight(image) / scale), scale);
  p->composited = shot->composited; p->backdrop = shot->backdrop;
  return p;
}

/// Keeps an image at the scale of the screen it was taken on.
static void keepShot(CapturedShot *shot, WindowNote *note, double scale) {
  OverlayScreen screen;
  if (defi_overlay_screen(shot->frame, &screen)) scale = screen.scale;
  defi_keep_picture(note->id, pictured(shot, scale), note, YES);
}

BOOL defi_capture_window(WindowNote *note, BOOL quick) {
  if (!defi_capture_allowed() || !(quick ? canCaptureDirect() : defi_can_capture()) || !windowNumber(note->id)) return NO;
  __block CGRect frame = note->frame;
  if (!quick) {
    // On the main thread: elsewhere, SkyLight waits for its pending commit while holding the lock that commit needs.
    __block BOOL found = NO;
    defi_on_main(^{
      NSValue *native = defi_native_frames(@[@(note->id)])[@(note->id)];
      found = native != nil;
      frame = native.rectValue;
    });
    if (!found) return NO;
  }
  OverlayScreen screen;
  if (!defi_overlay_screen(frame, &screen)) return NO;
  BOOL kept;
  CapturedShot *shot = takeWindow(note->id, note->pid, frame, nil, quick, &kept);
  if (shot) keepShot(shot, note, screen.scale);
  return shot || (kept && defi_picture(note->id));
}

/// Whether an app gave its window another size. macOS zooms a window it opens by about 1 %, in its frame and its
/// picture alike: both sides then change by the same ratio.
BOOL defi_was_resized(CGSize old, CGSize new, BOOL opening) {
  if (fabs(new.width - old.width) < 2 && fabs(new.height - old.height) < 2) return NO;
  if (!opening) return YES;
  double across = new.width / MAX(old.width, 1), down = new.height / MAX(old.height, 1);
  return fabs(across - 1) > 0.05 || fabs(across - down) > 0.004;
}

/// The darkest component of `part` when it is one flat colour, -1 when something is drawn there.
static int flatColor(CGImageRef image, CGRect part) {
  part = CGRectIntegral(CGRectIntersection(part, CGRectMake(0, 0, CGImageGetWidth(image), CGImageGetHeight(image))));
  enum { COLUMNS = 64, ROWS = 24 };
  if (CGRectIsNull(part) || part.size.width < 4 || part.size.height < 4) return -1;
  static uint8_t const flat = 6;
  uint8_t pixels[COLUMNS * 4];
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGContextRef c = CGBitmapContextCreate(pixels, COLUMNS, 1, 8, COLUMNS * 4, space, (uint32_t)kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if (!c) return -1;
  CGContextSetInterpolationQuality(c, kCGInterpolationLow);
  // An empty row must not keep the one before it.
  CGContextSetBlendMode(c, kCGBlendModeCopy);
  // Thin slices: Core Graphics converts every pixel it is given, 16 ms for half a 5K screen.
  uint8_t low[3] = {255, 255, 255}, high[3] = {0};
  BOOL varied = NO;
  for (int row = 0; row < ROWS && !varied; row++) {
    double y = part.origin.y + round((part.size.height - 2) * row / (ROWS - 1));
    CGImageRef slice = CGImageCreateWithImageInRect(image, CGRectMake(part.origin.x, y, part.size.width, 2));
    varied = !slice;
    if (slice) CGContextDrawImage(c, CGRectMake(0, 0, COLUMNS, 1), slice);
    CGImageRelease(slice);
    for (int i = 0; i < COLUMNS * 4 && !varied; i++) {
      int k = i % 4;
      if (k == 3) continue;
      low[k] = MIN(low[k], pixels[i]);
      high[k] = MAX(high[k], pixels[i]);
      varied = high[k] - low[k] > flat;
    }
  }
  CGContextRelease(c);
  return varied ? -1 : MIN(low[0], MIN(low[1], low[2]));
}

/// Judged below its toolbar.
BOOL defi_light_and_empty(CGImageRef image, double scale) {
  size_t half = CGImageGetHeight(image) / 2;
  return flatColor(image, CGRectInset(CGRectMake(0, half, CGImageGetWidth(image), half), 12 * scale, 12 * scale)) > 200;
}

/// Launched in dark mode, an app can draw its window light and empty before its dark content.
BOOL defi_drawn_light(CGImageRef image, double scale) {
  return [[NSUserDefaults.standardUserDefaults stringForKey:@"AppleInterfaceStyle"] isEqual:@"Dark"] && defi_light_and_empty(image, scale);
}

/// Whether a resized window is painted: AppKit grows its buffer about 30 ms before Chromium paints the new strip, flat
/// until then. Flat for twice that long is content.
BOOL defi_resize_painted(CGImageRef image, CGSize from, CGSize to, double scale, double resizedFor, BOOL opening) {
  double pixelsWide = CGImageGetWidth(image), pixelsHigh = CGImageGetHeight(image), width = pixelsWide / scale, height = pixelsHigh / scale;
  if (!defi_was_resized(from, CGSizeMake(width, height), opening)) return NO;
  if (resizedFor >= 0.06) return YES;
  double inset = 12 * scale;
  if (width > from.width + 8) {
    double x = MIN(from.width, to.width) * scale + inset, w = pixelsWide - inset - x;
    // Below the title bar, which AppKit widens before the app paints under it.
    double top = MAX(inset, MIN(64 * scale, pixelsHigh / 4)), h = pixelsHigh - inset - top;
    if (w >= 8 && h >= 8 && flatColor(image, CGRectMake(x, top, w, h)) >= 0) return NO;
  }
  if (height > from.height + 8) {
    double y = MIN(from.height, to.height) * scale + inset, h = pixelsHigh - inset - y, w = pixelsWide - 2 * inset;
    if (w >= 8 && h >= 8 && flatColor(image, CGRectMake(inset, y, w, h)) >= 0) return NO;
  }
  return YES;
}

NSSet<NSNumber *> *defi_capture_redrawn(NSArray<WindowNote *> *windows, NSArray<NSValue *> *olds, NSArray<NSValue *> *slots, double until, double every,
                                        BOOL opening, BOOL (^current)(void)) {
  NSMutableSet *painted = [NSMutableSet new];
  NSMutableDictionary<NSNumber *, NSArray *> *sizes = [NSMutableDictionary new];
  NSMutableArray *ids = [NSMutableArray new];
  for (WindowNote *w in windows) [ids addObject:@(w->id)];
  while (now() < until && current()) {
    @autoreleasepool {
      __block NSDictionary<NSNumber *, NSValue *> *frames;
      defi_on_main(^{ frames = defi_native_frames(ids); });
      BOOL waiting = NO;
      for (NSUInteger i = 0; i < windows.count; i++) {
        WindowNote *w = windows[i];
        if ([painted containsObject:ids[i]]) continue;
        CGRect frame = frames[ids[i]].rectValue;
        CGSize old = olds[i].sizeValue;
        // Opened at its slot's size, it only waits for its app's drawing.
        BOOL sized = opening && defi_sizes_match(old, slots[i].sizeValue);
        if (!frames[ids[i]] || !(sized || defi_was_resized(old, frame.size, opening))) { waiting = YES; continue; }
        OverlayScreen screen;
        id image = defi_overlay_screen(frame, &screen) ? capturedOne(w->id, NO) : nil;
        // Without WindowServer's capture, the new size alone ends the wait.
        if (!image) continue;
        CGImageRef pixels = (__bridge CGImageRef)image;
        NSValue *size = @(CGSizeMake(CGImageGetWidth(pixels), CGImageGetHeight(pixels)));
        if (![sizes[ids[i]][0] isEqual:size]) sizes[ids[i]] = @[size, @(now())];
        if ((opening && defi_drawn_light(pixels, screen.scale))
            || !(sized || defi_resize_painted(pixels, old, slots[i].sizeValue, screen.scale, now() - [sizes[ids[i]][1] doubleValue], opening))) { waiting = YES; continue; }
        BOOL kept;
        CapturedShot *shot = takeWindow(w->id, w->pid, frame, image, NO, &kept);
        if (shot) keepShot(shot, w, screen.scale);
        if (shot || kept) [painted addObject:ids[i]]; else waiting = YES;
      }
      if (!waiting) break;
    }
    usleep((useconds_t)(every * 1e6));
  }
  return painted;
}

#pragma mark When

/// One pass at a time. Everything below runs on it; it may wait for the main thread, which never waits for it.
static dispatch_queue_t passes(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("com.qeude.defi.capture", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
  return queue;
}

static NSArray<WindowNote *> *noted;
static NSMutableArray<WindowNote *> *stills;
/// Aged pictures on screen, for the next pass.
static NSSet<NSNumber *> *aged;
static NSMutableSet<NSNumber *> *wantedBackgrounds, *forcedBackgrounds, *agedBackgrounds;
static NSMutableDictionary<NSNumber *, NSNumber *> *backgroundAt;
/// Displays showing a fullscreen Space: their desktop comes out black.
static NSSet<NSNumber *> *fullscreenDisplays;
/// Overview cards in view: ScreenCaptureKit takes them once each time it opens, and nothing else that is only old.
static NSMutableSet<NSNumber *> *overviewCards;
/// Asked by the open Overview: the same pixels again are not another picture.
static NSMutableSet<NSNumber *> *compared;
/// Where ScreenCaptureKit failed: skipped until the window changes, so the others never wait behind it.
static NSMutableDictionary<NSNumber *, NSValue *> *refused;
/// `owed`: a pass found the slow captures busy, and what it wanted from them still waits.
static BOOL landed, warming, owed;
static double passDue;
static uint64_t passToken;
static atomic_bool parked;

static void schedule(double delay, BOOL landing);

static void after(double delay, dispatch_block_t work) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), passes(), work); }

static void onPasses(dispatch_block_t work) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    noted = @[]; stills = [NSMutableArray new]; aged = [NSSet set]; fullscreenDisplays = [NSSet set];
    wantedBackgrounds = [NSMutableSet new]; forcedBackgrounds = [NSMutableSet new]; agedBackgrounds = [NSMutableSet new]; overviewCards = [NSMutableSet new]; compared = [NSMutableSet new];
    backgroundAt = [NSMutableDictionary new]; refused = [NSMutableDictionary new];
    // Light and dark mode draw every window again: the pictures stay as stand-ins until each is taken again in view.
    [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"AppleInterfaceThemeChangedNotification" object:nil queue:nil usingBlock:^(NSNotification *n) {
      dispatch_async(passes(), ^{
        os_unfair_lock_lock(&storeLock);
        BOOL any = pictures.count > 0;
        for (NSNumber *window in pictures.allKeys) {
          WindowPicture *old = [pictures[window] copy];
          old->takenAt = 0; old->backdrop = -1;
          pictures[window] = old;
        }
        os_unfair_lock_unlock(&storeLock);
        if (!any) return;
        OverlayScreen screens[32];
        int count = defi_overlay_screens(screens);
        for (int i = 0; i < count; i++) {
          [wantedBackgrounds addObject:@(screens[i].display)];
          [forcedBackgrounds addObject:@(screens[i].display)];
        }
        schedule(0.3, NO);
      });
    }];
  });
  dispatch_async(passes(), work);
}

static double sinceInput(void) { return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType); }

/// While someone uses the Mac, what shows is taken again now and then, so the next motion starts from a recent picture.
/// Parks after a pause, until the next input.
static void keepWarm(void) {
  if (warming) return;
  warming = YES;
  after(2.5, ^{
    warming = NO;
    if (!defi_overlay_enabled()) return;
    if (sinceInput() >= FRESH) { atomic_store(&parked, true); return; }
    double at = now();
    if (defi_capture_allowed() && canCaptureDirect() && !defi_overlay_moving()) {
      BOOL due = NO;
      // Nothing signals a change of wallpaper. Aged from the attempt, so one that fails is not tried at every turn.
      for (NSNumber *display in backgroundAt.allKeys) {
        if (at - backgroundAt[display].doubleValue <= WALLPAPER_AGE) continue;
        [wantedBackgrounds addObject:display];
        [agedBackgrounds addObject:display];
        backgroundAt[display] = @(at);
        due = YES;
      }
      NSMutableSet *shown = [NSMutableSet new], *old = [NSMutableSet new];
      for (ShownWindow *w in defi_known_windows()) if (showsSomewhere(w->frame, NO)) [shown addObject:@(w->id)];
      pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
      for (WindowNote *w in noted) {
        WindowPicture *p = defi_picture(w->id);
        // The app worked in stays fresh; still windows beside it age longer.
        if ([shown containsObject:@(w->id)] && p && at - p->takenAt > (w->pid == front ? 2.5 : 6)) [old addObject:@(w->id)];
      }
      if (due || old.count) {
        aged = old;
        schedule(0, NO);
      }
    }
    keepWarm();
  });
}

void defi_capture_wake(void) {
  if (!atomic_load_explicit(&parked, memory_order_relaxed) || !atomic_exchange(&parked, false)) return;
  onPasses(^{ keepWarm(); });
}

typedef struct { BOOL again, soon, blocked; } PassEnd;
static PassEnd pass(BOOL landing);

/// Throttled, not put off: quick navigation must not postpone captures for ever. A sooner request replaces a pass that
/// still waits.
static void schedule(double delay, BOOL landing) {
  keepWarm();
  landed = landed || landing;
  double due = now() + delay;
  if (passDue && due >= passDue) return;
  passDue = due;
  uint64_t token = ++passToken;
  atomic_store(&passing, 1);
  after(delay, ^{
    if (token != passToken) return;
    passDue = 0;
    BOOL landing = landed;
    landed = NO;
    PassEnd end;
    @autoreleasepool { end = pass(landing); }
    atomic_store(&passing, 0);
    // A pass a motion turned away took nothing.
    if (!end.blocked) defi_pictures_arrived();
    // A landing's fade still counts as moving: soon, or quick navigation postpones every pass.
    if (end.again) schedule(end.blocked ? 0.05 : end.soon ? 0 : 0.5, NO);
  });
}

static NSArray<NSNumber *> *idsOf(NSArray<WindowNote *> *windows, BOOL inView) {
  NSMutableArray *out = [NSMutableArray new];
  for (WindowNote *w in windows) if (!inView || w->distance == 0) [out addObject:@(w->id)];
  return out;
}

/// Layouts carry only the windows they move: merged, so every window stays known until it closes.
static NSArray<WindowNote *> *merged(NSArray<WindowNote *> *first, NSArray<WindowNote *> *rest) {
  NSSet *ids = [NSSet setWithArray:idsOf(first, NO)];
  NSMutableArray *out = [first mutableCopy];
  for (WindowNote *w in rest) if (![ids containsObject:@(w->id)]) [out addObject:w];
  return out;
}

void defi_note_windows(NSArray<WindowNote *> *windows, BOOL landing) {
  defi_overlay_refresh_screens();
  if (!defi_overlay_enabled()) return;
  onPasses(^{
    if (!defi_capture_allowed()) return;
    // A neighbour comes in at the next step: sharp, right behind the windows in view.
    NSMutableArray *next = [NSMutableArray new];
    for (WindowNote *w in windows) if (w->distance > 0 && w->distance < w->frame.size.width) [next addObject:@(w->id)];
    defi_pictures_shown(next, now() - 1);
    defi_pictures_shown(idsOf(windows, YES), now());
    defi_pictures_restore(next);
    noted = merged(windows, noted);
    for (WindowNote *w in windows) {
      OverlayScreen screen;
      if (w->distance == 0 && defi_overlay_screen(w->frame, &screen)) [wantedBackgrounds addObject:@(screen.display)];
    }
    prepareIcons(windows);
    schedule(landing ? 0.05 : 0.5, landing);
  });
}

void defi_note_stills(NSArray<WindowNote *> *windows) {
  if (!defi_overlay_enabled()) return;
  onPasses(^{
    stills = [windows mutableCopy];
    if (windows.count) schedule(0, YES);
  });
}

/// The Overview opening counts as a landing. Without one, only missing, resized or expired pictures are taken.
void defi_overview_refresh(NSArray<WindowNote *> *windows, NSArray<NSNumber *> *displays, BOOL landing) {
  defi_overlay_refresh_screens();
  onPasses(^{
    if (!defi_capture_allowed()) return;
    NSArray<NSNumber *> *inView = idsOf(windows, YES);
    defi_pictures_shown(inView, now());
    if (landing) [compared addObjectsFromArray:inView];
    if (landing && !canCaptureDirect()) {
      [overviewCards addObjectsFromArray:inView];
      [refused removeObjectsForKeys:inView];
    }
    // Idle warming adds only windows the strip did not note, whose distances decide every landing's refresh.
    noted = landing ? merged(windows, noted) : merged(noted, windows);
    [wantedBackgrounds addObjectsFromArray:displays];
    schedule(landing ? 0 : 0.5, landing);
  });
}

void defi_request_background(OverlayScreen screen, BOOL force) {
  onPasses(^{
    [wantedBackgrounds addObject:@(screen.display)];
    if (force) [forcedBackgrounds addObject:@(screen.display)];
    schedule(0, NO);
  });
}

static NSArray<NSNumber *> *numbersIn(const uint8_t *text, size_t count) {
  NSMutableArray *out = [NSMutableArray new];
  for (NSString *part in count ? [defi_string(text, count) componentsSeparatedByString:@","] : @[]) [out addObject:@(strtoull(part.UTF8String, NULL, 10))];
  return out;
}

/// The displays showing a fullscreen Space, comma separated.
void defi_capture_fullscreen(const uint8_t *displays, size_t count) {
  NSSet *next = [NSSet setWithArray:numbersIn(displays, count)];
  onPasses(^{
    NSMutableSet *back = [fullscreenDisplays mutableCopy];
    [back minusSet:next];
    fullscreenDisplays = next;
    if (!back.count) return;
    [wantedBackgrounds unionSet:back];
    [forcedBackgrounds unionSet:back];
    // After the Space slid away, so the wallpaper alone is taken.
    schedule(1, NO);
  });
}

#pragma mark One pass

/// The wallpaper and the desktop's icons, in one image. Nil unless it covers the whole screen.
static id desktopImage(CGRect area) {
  NSArray<NSDictionary *> *list = defi_window_list(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
  NSMutableArray *ids = [NSMutableArray new];
  for (NSDictionary *w in list) {
    CGRect frame;
    if ([w[(id)kCGWindowLayer] intValue] < 0 && boundsOf(w, &frame) && CGRectContainsRect(area, frame)) [ids addObject:w[(id)kCGWindowNumber]];
  }
  NSArray *images = ids.count ? captured(ids, NO) : nil;
  if (images.count != 1) return nil;
  size_t width = CGImageGetWidth((__bridge CGImageRef)images[0]), height = CGImageGetHeight((__bridge CGImageRef)images[0]);
  double scale = round(width / area.size.width);
  return scale >= 1 && width == (size_t)(area.size.width * scale) && height == (size_t)(area.size.height * scale) ? images[0] : nil;
}

static BOOL backgroundFits(OverlayScreen s) {
  id background = defi_background(s.display);
  return background && CGImageGetWidth((__bridge CGImageRef)background) == (size_t)(s.frame.size.width * s.scale)
    && CGImageGetHeight((__bridge CGImageRef)background) == (size_t)(s.frame.size.height * s.scale);
}

static void slowCaptures(NSArray<NSValue *> *displays, NSArray<WindowNote *> *requests, BOOL backlog);

static PassEnd pass(BOOL landing) {
  PassEnd end = {0};
  if (defi_overlay_moving()) {
    landed = landed || landing;
    return (PassEnd){.again = YES, .blocked = YES};
  }
  NSSet *warm = aged;
  aged = [NSSet set];
  // One list gives native frames, order and liveness at once. Hidden and minimized windows are alive but not in it.
  __block NSArray<ShownWindow *> *onScreen;
  NSMutableSet<NSNumber *> *known = [NSMutableSet setWithArray:idsOf(noted, NO)];
  [known addObjectsFromArray:STORED(pictures.allKeys)];
  NSMutableDictionary<NSNumber *, ShownWindow *> *native = [NSMutableDictionary new];
  NSMutableSet *alive = [NSMutableSet new];
  defi_on_main(^{
    onScreen = defi_shown_windows();
    for (ShownWindow *w in onScreen) if (!native[@(w->id)]) native[@(w->id)] = w;
    [alive addObjectsFromArray:native.allKeys];
    NSMutableSet *away = [known mutableCopy];
    [away minusSet:alive];
    [alive addObjectsFromArray:defi_native_frames(away.allObjects).allKeys];
  });
  defi_set_known_windows(onScreen);
  os_unfair_lock_lock(&storeLock);
  for (NSNumber *window in pictures.allKeys) if (![alive containsObject:window]) [pictures removeObjectForKey:window];
  for (NSNumber *window in shownAt.allKeys) if (![alive containsObject:window]) [shownAt removeObjectForKey:window];
  // Kept by process: a quit app's icon would stay for the whole session.
  for (NSNumber *pid in icons.allKeys) if (kill(pid.intValue, 0) && errno != EPERM) [icons removeObjectForKey:pid];
  os_unfair_lock_unlock(&storeLock);
  noted = [noted filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(WindowNote *w, id unused) { return [alive containsObject:@(w->id)]; }]];

  // A sheet opened since the last landing gets its picture before it first slides.
  NSSet *managed = [NSSet setWithArray:idsOf(noted, NO)], *stillIds = [NSSet setWithArray:idsOf(stills, NO)];
  NSMutableSet *owners = [NSMutableSet new];
  for (WindowNote *w in noted) [owners addObject:@(w->pid)];
  NSMutableArray<ShownWindow *> *unseen = [NSMutableArray new];
  NSMutableArray<NSNumber *> *unseenIds = [NSMutableArray new];
  for (ShownWindow *w in onScreen) {
    NSNumber *window = @(w->id);
    if (w->layer || ![owners containsObject:@(w->pid)] || [managed containsObject:window] || !showsSomewhere(w->frame, NO) || defi_picture(w->id)
        || [stillIds containsObject:window]) continue;
    [unseen addObject:w];
    [unseenIds addObject:window];
  }
  NSDictionary *attached = unseen.count ? defi_attached_owners(unseenIds, managed) : @{};
  for (ShownWindow *w in unseen) {
    if (!attached[@(w->id)]) continue;
    WindowNote *sheet = [WindowNote new];
    sheet->id = w->id; sheet->pid = w->pid; sheet->app = @""; sheet->frame = w->frame; sheet->attached = YES;
    [stills addObject:sheet];
  }

  double at = now();
  uint32_t cutsBefore = atomic_load(&cuts);
  BOOL direct = canCaptureDirect();
  NSMutableArray<WindowNote *> *requests = [NSMutableArray new];
  for (WindowNote *w in noted) {
    WindowPicture *p = defi_picture(w->id);
    BOOL missing = !p || !defi_sizes_match(p->size, w->frame.size) || p->takenAt == 0;
    // Reduced to fit the budget: taken again once shown, not at every landing.
    if (!missing && p->reduced && w->distance > 0) continue;
    if (missing || [overviewCards containsObject:@(w->id)] || (landing && at - p->takenAt > (w->distance == 0 ? FRESH : 60)) || [warm containsObject:@(w->id)]) [requests addObject:w];
  }
  [requests sortWithOptions:NSSortStable usingComparator:^(WindowNote *a, WindowNote *b) {
    return a->distance < b->distance ? NSOrderedAscending : a->distance > b->distance ? NSOrderedDescending : NSOrderedSame;
  }];

  // Every motion waits for the wallpaper, so it comes first. ScreenCaptureKit lights the recording indicator and is
  // only its fallback; a wallpaper merely old is never worth it.
  OverlayScreen screens[32];
  int count = defi_overlay_screens(screens);
  NSMutableArray<NSValue *> *displays = [NSMutableArray new];
  for (int i = 0; i < count; i++) {
    OverlayScreen s = screens[i];
    NSNumber *display = @(s.display);
    if (![wantedBackgrounds containsObject:display] || [fullscreenDisplays containsObject:display]) continue;
    BOOL old = [agedBackgrounds containsObject:display] && ![forcedBackgrounds containsObject:display];
    if (![forcedBackgrounds containsObject:display] && !old && backgroundFits(s)) continue;
    if (direct && defi_overlay_moving()) {
      end.again = end.soon = YES;
      landed = landed || landing;
      continue;
    }
    [forcedBackgrounds removeObject:display];
    [agedBackgrounds removeObject:display];
    id image = direct ? desktopImage(s.frame) : nil;
    if (image && CGImageGetWidth((__bridge CGImageRef)image) == (size_t)(s.frame.size.width * s.scale)) {
      id before = defi_background(s.display);
      // A black wallpaper stays black; a black image of a lit one is of a fullscreen Space.
      if (!before || !defi_image_is_black((__bridge CGImageRef)image) || defi_image_is_black((__bridge CGImageRef)before)) (void)STORED(backgrounds[display] = image);
      backgroundAt[display] = @(now());
    } else if (!old || !backgroundFits(s)) {
      [displays addObject:[NSValue value:&s withObjCType:@encode(OverlayScreen)]];
    }
  }

  // Native frames, not targets: a window still resizing is taken at its real size.
  NSMutableArray<WindowNote *> *visible = [NSMutableArray new], *rest = [NSMutableArray new];
  for (WindowNote *w in requests) {
    ShownWindow *here = native[@(w->id)];
    CGRect frame = here ? here->frame : w->frame;
    // A number macOS gave to another app's window must not show it.
    if ((!here || here->pid == w->pid) && (direct || (here && showsSomewhere(here->frame, YES)))) {
      WindowNote *v = [WindowNote new];
      v->id = w->id; v->pid = w->pid; v->app = w->app; v->frame = frame; v->distance = w->distance;
      [visible addObject:v];
      if (direct) continue;
    }
    NSNumber *window = @(w->id);
    if (refused[window] && CGRectEqualToRect(refused[window].rectValue, w->frame)) continue;
    WindowPicture *p = defi_picture(w->id);
    if ((!direct && [overviewCards containsObject:window]) || !p || p->takenAt == 0 || !defi_sizes_match(p->size, frame.size)) [rest addObject:w];
  }
  // Short passes, so what shows never waits behind slow captures of parked windows.
  BOOL backlog = rest.count > MOST_PER_PASS;
  if (backlog) [rest removeObjectsInRange:NSMakeRange(MOST_PER_PASS, rest.count - MOST_PER_PASS)];

  // One call per window: one for several returns a single image whose extent did not match their frames.
  if (defi_can_capture()) {
    for (WindowNote *w in visible) {
      if (defi_overlay_moving()) {
        end.again = end.soon = YES;
        landed = landed || landing;
        break;
      }
      if (!windowNumber(w->id)) continue;
      @autoreleasepool {
        BOOL kept;
        WindowPicture *p = pictured(takeWindow(w->id, w->pid, w->frame, nil, NO, &kept), 0);
        if (p && [compared containsObject:@(w->id)]) p = unlessSame(w->id, p);
        [compared removeObject:@(w->id)];
        if (p) defi_keep_picture(w->id, p, w, NO); else if (!kept) atomic_fetch_add(&failures, 1);
      }
    }
  }
  for (WindowNote *still in direct ? [stills copy] : @[]) {
    WindowPicture *p = defi_picture(still->id);
    if (p && (!landing || at - p->takenAt < 2) && defi_sizes_match(p->size, still->frame.size)) continue;
    // A sheet is only whole on screen: its own pixels are grey glass.
    if (still->attached && !fullyOnScreen(still->frame)) continue;
    if (defi_overlay_moving()) {
      end.again = end.soon = YES;
      landed = landed || landing;
      break;
    }
    @autoreleasepool {
      id image = windowNumber(still->id) ? capturedOne(still->id, NO) : nil;
      CapturedShot *shot = image ? defi_shot(image, still->frame, NO) : nil;
      if (shot && still->attached) {
        CapturedShot *below = compositeOf(still->id);
        id masked = below ? CFBridgingRelease(defi_image_masked((__bridge CGImageRef)below->image, (__bridge CGImageRef)image)) : nil;
        shot = masked ? defi_shot(masked, below->frame, NO) : nil;
      }
      WindowPicture *next = pictured(shot, 0);
      os_log(defi_overlay_log(), "capture-still id=%llu ok=%d attached=%d", still->id, next != nil, still->attached);
      // Gone or no longer capturable: the next motion reports it again if it still shows.
      if (next) defi_keep_picture(still->id, next, still, NO); else [stills removeObject:still];
    }
  }
  if (atomic_load(&cuts) != cutsBefore) {
    end.again = YES;
    landed = landed || landing;
  }
  defi_enforce_budget();
  // It can stall for seconds, while macOS asks for the permission: it runs apart.
  if (displays.count || rest.count) {
    if (atomic_exchange(&slow, 1)) {
      owed = YES;
      for (NSValue *value in displays) {
        OverlayScreen s;
        [value getValue:&s];
        [forcedBackgrounds addObject:@(s.display)];
      }
    } else {
      owed = NO;
      slowCaptures(displays, rest, backlog);
    }
  }
  return end;
}

#pragma mark ScreenCaptureKit

/// Waits at most 5 s: a call that never returns would hold every later one. A refusal lasts until Defi restarts.
static id screenCapture(void (^ask)(void (^)(id, NSError *))) {
  static atomic_bool declined;
  if (atomic_load(&declined)) return nil;
  __block id output = nil;
  __block NSError *failure = nil;
  NSObject *lock = [NSObject new];
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  ask(^(id result, NSError *error) {
    @synchronized(lock) { output = result; failure = error; }
    dispatch_semaphore_signal(done);
  });
  dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  @synchronized(lock) {
    if (failure) {
      os_log_error(defi_overlay_log(), "Capture failed: domain=%{public}@ code=%ld", failure.domain, (long)failure.code);
      if ([failure.domain isEqual:SCStreamErrorDomain] && failure.code == SCStreamErrorUserDeclined) atomic_store(&declined, true);
    }
    return failure ? nil : output;
  }
}

static id screenshot(SCContentFilter *filter, double width, double height) {
  SCStreamConfiguration *c = [SCStreamConfiguration new];
  c.pixelFormat = kCVPixelFormatType_32BGRA;
  c.width = MAX((size_t)round(width), 2);
  c.height = MAX((size_t)round(height), 2);
  c.showsCursor = NO;
  c.capturesAudio = NO;
  c.ignoreShadowsSingleWindow = YES;
  id buffer = screenCapture(^(void (^done)(id, NSError *)) {
    [SCScreenshotManager captureSampleBufferWithFilter:filter configuration:c completionHandler:^(CMSampleBufferRef sample, NSError *error) {
      done(sample ? (__bridge id)CMSampleBufferGetImageBuffer(sample) : nil, error);
    }];
  });
  return buffer && CVPixelBufferGetIOSurface((__bridge CVPixelBufferRef)buffer) ? buffer : nil;
}

static void slowCaptures(NSArray<NSValue *> *displays, NSArray<WindowNote *> *requests, BOOL backlog) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("com.qeude.defi.capture-screen", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)); });
  dispatch_async(queue, ^{
    SCShareableContent *content = screenCapture(^(void (^done)(id, NSError *)) {
      [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:done];
    });
    for (NSValue *value in content ? displays : @[]) {
      OverlayScreen s;
      [value getValue:&s];
      SCDisplay *display = nil;
      for (SCDisplay *d in content.displays) if (d.displayID == s.display) display = d;
      if (!display) continue;
      NSArray *desktop = [content.windows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SCWindow *w, id unused) { return w.windowLayer < 0; }]];
      SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display includingWindows:desktop];
      filter.includeMenuBar = NO;
      id buffer = screenshot(filter, s.frame.size.width * s.scale, s.frame.size.height * s.scale), image = buffer ? taggedImage(buffer) : nil;
      if (image) (void)STORED(backgrounds[@(s.display)] = image);
    }
    NSMutableDictionary<NSNumber *, NSValue *> *attempts = [NSMutableDictionary new];
    for (WindowNote *w in content ? requests : @[]) {
      if (defi_overlay_moving()) break;
      SCWindow *window = nil;
      for (SCWindow *c in content.windows) if (c.windowID == w->id && [c.owningApplication.bundleIdentifier isEqual:w->app]) window = c;
      OverlayScreen s;
      // At the display's own scale, as the other captures: swapped mid-dissolve, a 1x picture made the content zoom.
      double scale = defi_overlay_screen(w->frame, &s) ? s.scale : 2;
      id buffer = window ? screenshot([[SCContentFilter alloc] initWithDesktopIndependentWindow:window], window.frame.size.width * scale, window.frame.size.height * scale) : nil;
      os_log(defi_overlay_log(), "capture-sck id=%llu ok=%d", w->id, buffer != nil);
      attempts[@(w->id)] = buffer ? (NSValue *)NSNull.null : @(w->frame);
      if (window && !buffer) atomic_fetch_add(&failures, 1);
      if (!buffer) continue;
      id contents = taggedImage(buffer) ?: (__bridge id)CVPixelBufferGetIOSurface((__bridge CVPixelBufferRef)buffer);
      defi_keep_picture(w->id, defi_new_picture(contents, buffer, window.frame.size, scale), w, YES);
    }
    atomic_store(&slow, 0);
    onPasses(^{
      for (NSNumber *window in attempts) {
        // One attempt each time the Overview opens, taken or not.
        [overviewCards removeObject:window];
        refused[window] = (id)attempts[window] == NSNull.null ? nil : attempts[window];
      }
      // Without an answer from macOS the rest would only fail again.
      if ((backlog && attempts.count) || owed) schedule(0, NO);
      owed = NO;
    });
    defi_pictures_arrived();
  });
}

#pragma mark For Blood and the other panels

static NSMutableDictionary<NSNumber *, id> *watched;

/// Main thread. `ready` gets the picture kept, if any, then the next one that comes; a later call for the window
/// replaces it. The picture may be an IOSurface, which a layer shows as it is. A zero `target` waits for the next only.
void defi_capture_picture(uint32_t window, CGSize target, void (^ready)(CGImageRef image)) {
  NSNumber *key = @(window);
  WindowPicture *kept = defi_picture(window);
  if (target.width > 0) ready(kept ? (__bridge CGImageRef)kept->contents : NULL);
  // Weak, so that a window closed meanwhile does not keep its last picture.
  __weak WindowPicture *before = kept;
  watched = watched ?: [NSMutableDictionary new];
  if (watched[key]) [NSNotificationCenter.defaultCenter removeObserver:watched[key]];
  watched[key] = [NSNotificationCenter.defaultCenter addObserverForName:DefiPicturesArrived object:nil queue:nil usingBlock:^(NSNotification *n) {
    WindowPicture *now = defi_picture(window);
    if (!now || now == before) return;
    [NSNotificationCenter.defaultCenter removeObserver:watched[key]];
    watched[key] = nil;
    ready((__bridge CGImageRef)now->contents);
  }];
}

id defi_kept_picture(uint32_t window, id *blur, CGSize *card) {
  WindowPicture *kept = defi_picture(window);
  if (blur && kept) @synchronized(kept->look) { *blur = kept->look->blur; *card = kept->look->blurCard; }
  return kept ? kept->contents : nil;
}

void defi_keep_blur(uint32_t window, id contents, id blur, CGSize card) {
  WindowPicture *kept = defi_picture(window);
  if (kept && kept->contents == contents) @synchronized(kept->look) { kept->look->blur = blur; kept->look->blurCard = card; }
}

/// Rows of the windows whose pictures are wanted: number, process, app, frame, distance. Displays are comma separated.
void defi_capture_overview(const uint8_t *text, size_t count, const uint8_t *displays, size_t displayCount, uint32_t landing) {
  @autoreleasepool {
    NSMutableArray *windows = [NSMutableArray new];
    for (NSString *row in count ? [defi_string(text, count) componentsSeparatedByString:ROW] : @[]) {
      NSArray<NSString *> *f = [row componentsSeparatedByString:FIELD];
      if (f.count < 5) continue;
      WindowNote *w = [WindowNote new];
      w->id = strtoull(f[0].UTF8String, NULL, 10); w->pid = f[1].intValue; w->app = f[2]; w->distance = f[4].doubleValue;
      NSArray<NSString *> *n = [f[3] componentsSeparatedByString:@","];
      if (n.count == 4) w->frame = CGRectMake(n[0].doubleValue, n[1].doubleValue, n[2].doubleValue, n[3].doubleValue);
      [windows addObject:w];
    }
    defi_overview_refresh(windows, numbersIn(displays, displayCount), landing != 0);
  }
}

void defi_capture_shown(const uint8_t *ids, size_t count) { @autoreleasepool { defi_pictures_shown(numbersIn(ids, count), now() + 0.001); } }

/// Bytes kept, captures failed, and whether one runs or waits, comma separated.
uint64_t defi_capture_status(void) {
  @autoreleasepool {
    NSUInteger bytes = 0;
    os_unfair_lock_lock(&storeLock);
    for (WindowPicture *p in pictures.allValues) bytes += p->bytes + (p->full ? p->full->data.length : 0);
    os_unfair_lock_unlock(&storeLock);
    return defi_answer([NSString stringWithFormat:@"%lu,%llu,%d", (unsigned long)bytes, atomic_load(&failures), atomic_load(&passing) || atomic_load(&slow)]);
  }
}
