// Test-only: holds one extra virtual display until TERM, for the two-display tests. Prints "ready" once it is
// active, and exits only once the desktop has lost it. With "auto", a Mac that has two displays gets none.
// A Mac without any display gets two: macOS drops the placeholder it draws there once another display appears.
// DEFI_DISPLAY_HZ=120 makes it a 1920x1080 display at that rate, and only one on a Mac without any.
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)w height:(NSUInteger)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic) unsigned int hiDPI;
@property (retain, nonatomic) NSArray *modes;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide, maxPixelsHigh, vendorID, productID, serialNum;
@property (nonatomic) CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property (readonly, nonatomic) unsigned int displayID;
@end
static BOOL listed(CGDirectDisplayID display) {
  CGDirectDisplayID displays[16];
  uint32_t count = 0;
  if (CGGetActiveDisplayList(16, displays, &count) != kCGErrorSuccess) return NO;
  for (uint32_t i = 0; i < count; i++) if (displays[i] == display) return YES;
  return NO;
}
static BOOL waitUntilListed(BOOL expected, CGDirectDisplayID display) {
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
  while (listed(display) != expected) {
    if (deadline.timeIntervalSinceNow < 0) return NO;
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
  }
  return YES;
}
static CGVirtualDisplay *makeDisplay(unsigned int serial, int hz) {
  unsigned int width = hz ? 1920 : 1280, height = hz ? 1080 : 800;
  CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
  d.queue = dispatch_get_main_queue(); d.name = @"Defi Test Display";
  d.maxPixelsWide = width; d.maxPixelsHigh = height; d.sizeInMillimeters = CGSizeMake(340, 210);
  d.vendorID = 0xDEF1; d.productID = 1; d.serialNum = serial;
  CGVirtualDisplay *v = [[CGVirtualDisplay alloc] initWithDescriptor:d];
  CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
  s.hiDPI = 0; s.modes = @[[[CGVirtualDisplayMode alloc] initWithWidth:width height:height refreshRate:hz ?: 60]];
  return [v applySettings:s] ? v : nil;
}
int main(int argc, char **argv) { @autoreleasepool {
  uint32_t active = 0;
  if (argc > 1 && !strcmp(argv[1], "auto") && CGGetActiveDisplayList(0, NULL, &active) == kCGErrorSuccess && active > 1) {
    puts("not needed");
    return 0;
  }
  __block BOOL stopped = NO;
  signal(SIGTERM, SIG_IGN);
  dispatch_source_t term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(term, ^{ stopped = YES; });
  dispatch_resume(term);
  [NSApplication sharedApplication];
  BOOL placeholder = CGDisplayVendorNumber(CGMainDisplayID()) == 'unkn';
  NSMutableArray<CGVirtualDisplay *> *held = [NSMutableArray new];
  NSMutableArray<NSNumber *> *ids = [NSMutableArray new];
  int hz = atoi(getenv("DEFI_DISPLAY_HZ") ?: "0");
  for (unsigned int serial = 1; serial <= (placeholder && !hz ? 2 : 1); serial++) {
    CGVirtualDisplay *v = makeDisplay(serial, hz);
    if (!v || !waitUntilListed(YES, v.displayID)) return 1;
    [held addObject:v]; [ids addObject:@(v.displayID)];
  }
  puts("ready"); fflush(stdout);
  while (!stopped) @autoreleasepool { [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]]; }
  held = nil;
  for (NSNumber *display in ids) waitUntilListed(NO, display.unsignedIntValue);
} return 0; }
