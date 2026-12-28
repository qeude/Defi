// What the menu bar, the panels, the onboarding and the updater share.
#import "chrome.h"
__asm__(".linker_option \"-framework\", \"QuartzCore\"");

NSString *defi_say(NSString *key) { return [NSBundle.mainBundle localizedStringForKey:key value:key table:nil]; }

NSString *defi_say_with(NSString *key, NSArray<NSString *> *arguments) {
  NSMutableString *out = [defi_say(key) mutableCopy];
  static NSRegularExpression *holes;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ holes = [NSRegularExpression regularExpressionWithPattern:@"%(?:([0-9]+)\\$)?(?:@|lld)" options:0 error:NULL]; });
  NSArray<NSTextCheckingResult *> *found = [holes matchesInString:out options:0 range:NSMakeRange(0, out.length)];
  for (NSUInteger i = found.count; i-- > 0;) {
    NSRange order = [found[i] rangeAtIndex:1];
    NSUInteger at = order.location == NSNotFound ? i : (NSUInteger)[out substringWithRange:order].integerValue - 1;
    if (at < arguments.count) [out replaceCharactersInRange:found[i].range withString:arguments[at]];
  }
  return out;
}

NSArray<NSString *> *defi_fields(NSString *row) { return [row componentsSeparatedByString:FIELD]; }
NSArray<NSString *> *defi_rows(NSString *text) { return text.length ? [text componentsSeparatedByString:ROW] : @[]; }
BOOL defi_runs_from_app(void) { return [NSBundle.mainBundle.bundleURL.pathExtension isEqual:@"app"]; }
void defi_visit(NSString *url) { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:url]]; }

void defi_after(double seconds, dispatch_block_t work) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), work);
}

void defi_modal(dispatch_block_t work) {
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, work);
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

void defi_announce(const uint8_t *json, size_t count) {
  NSData *data = [NSData dataWithBytes:json length:count];
  dispatch_async(dispatch_get_main_queue(), ^{
    NSDictionary *state = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if ([state isKindOfClass:NSDictionary.class]) [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"com.qeude.defi.workspaceChanged" object:nil userInfo:state deliverImmediately:YES];
  });
}

#pragma mark Screens and motion

NSScreen *defi_screen(uint64_t display, BOOL exact) {
  for (NSScreen *screen in NSScreen.screens) if ([screen.deviceDescription[@"NSScreenNumber"] unsignedLongLongValue] == display) return screen;
  return exact ? nil : NSScreen.mainScreen;
}

CGRect defi_centered(CGSize size, CGRect area) {
  return CGRectMake(CGRectGetMidX(area) - size.width / 2, CGRectGetMidY(area) - size.height / 2, size.width, size.height);
}

BOOL defi_animates(uint64_t wanted) { return wanted && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

void defi_fade_to(CALayer *layer, float from, float to, double seconds, CAMediaTimingFunctionName timing, double lead, NSScreen *screen) {
  if (from < 0) from = (layer.presentationLayer ?: layer).opacity;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  [layer removeAnimationForKey:@"fade"];
  layer.opacity = to;
  if (seconds > 0 && from != to) {
    // The render server runs it: AppKit's window fade steps from the main thread, busy with the first layout.
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(from);
    fade.toValue = @(to);
    fade.duration = seconds;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:timing];
    double rate = screen ? screen.maximumFramesPerSecond : 120;
    fade.preferredFrameRateRange = defi_frame_rates(NSProcessInfo.processInfo.lowPowerModeEnabled ? MIN(rate, 60) : rate);
    if (lead > 0) {
      fade.beginTime = [layer convertTime:CACurrentMediaTime() + lead fromLayer:nil];
      fade.fillMode = kCAFillModeBackwards;
    }
    [layer addAnimation:fade forKey:@"fade"];
  }
  [CATransaction commit];
}

#pragma mark Panels

@implementation DefiPanel
- (instancetype)initWithTitle:(NSString *)title label:(NSString *)label style:(NSWindowStyleMask)style {
  self = [super initWithContentRect:NSZeroRect styleMask:style | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
  self.title = title;
  if (label) self.accessibilityLabel = label;
  if (!(style & NSWindowStyleMaskTitled)) {
    self.opaque = NO;
    self.backgroundColor = NSColor.clearColor;
    self.hasShadow = NO;
  }
  self.hidesOnDeactivate = NO;
  self.releasedWhenClosed = NO;
  self.excludedFromWindowsMenu = YES;
  self.animationBehavior = NSWindowAnimationBehaviorNone;
  self.level = NSStatusWindowLevel + 1;
  self.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary
    | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
  return self;
}
- (BOOL)canBecomeKeyWindow { return self.allowsKey; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@implementation DefiFlipped
- (BOOL)isFlipped { return YES; }
@end

/// White or black, solid for a quarter then fading along a smoothstep, with no kink where it starts.
@interface FadeView : DefiFlipped
@property CGFloat radius, fade;
@property BOOL plain;
@end
@implementation FadeView
- (CALayer *)makeBackingLayer { return [CAGradientLayer layer]; }
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self paint];
}
// Set at once, not in `updateLayer`: AppKit never asks a view inside the glass for it.
- (void)paint {
  CAGradientLayer *layer = (CAGradientLayer *)self.layer;
  layer.cornerRadius = self.radius;
  layer.cornerCurve = kCACornerCurveContinuous;
  if (self.plain) {
    layer.colors = nil;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{ layer.backgroundColor = NSColor.windowBackgroundColor.CGColor; }];
    return;
  }
  BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
  NSMutableArray *colors = [NSMutableArray new], *stops = [NSMutableArray new];
  for (int step = 0; step <= 10; step++) {
    double t = step / 10.0;
    [colors addObject:(__bridge id)[NSColor colorWithGenericGamma22White:dark ? 0 : 1 alpha:0.94 * (1 - t * t * (3 - 2 * t))].CGColor];
    [stops addObject:@(0.25 + 0.75 * t)];
  }
  layer.backgroundColor = nil;
  layer.colors = colors;
  layer.locations = stops;
  layer.startPoint = CGPointMake(0.5, 0);
  layer.endPoint = CGPointMake(0.5, self.fade);
}
@end

static void fill(NSView *view, NSView *parent) {
  view.frame = parent.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [parent addSubview:view];
}

@implementation DefiSurface {
  NSView *content, *backing;
  CGFloat radius, fade;
}
- (instancetype)initWithContent:(NSView *)view radius:(CGFloat)corner fade:(CGFloat)heights {
  self = [super initWithFrame:view.frame];
  self.wantsLayer = YES;
  content = view; radius = corner; fade = heights;
  [self build];
  [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(build)
    name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
  return self;
}
- (void)build {
  BOOL plain = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
  FadeView *tint = [[FadeView alloc] initWithFrame:self.bounds];
  tint.wantsLayer = YES;
  tint.radius = radius; tint.fade = fade; tint.plain = plain;
  [tint paint];
  [content removeFromSuperview];
  [backing removeFromSuperview];
  if (plain) backing = tint;
  else if (@available(macOS 26, *)) {
    NSGlassEffectView *glass = [NSGlassEffectView new];
    glass.cornerRadius = radius;
    glass.contentView = tint;
    backing = glass;
  } else {
    NSVisualEffectView *material = [NSVisualEffectView new];
    material.material = NSVisualEffectMaterialHUDWindow;
    material.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    material.state = NSVisualEffectStateActive;
    material.wantsLayer = YES;
    material.layer.cornerRadius = radius;
    material.layer.cornerCurve = kCACornerCurveContinuous;
    material.layer.masksToBounds = YES;
    fill(tint, material);
    backing = material;
  }
  fill(backing, self);
  fill(content, tint);
}
@end

#pragma mark Controls and text

@implementation DefiButton { dispatch_block_t press; }
+ (instancetype)title:(NSString *)title press:(dispatch_block_t)press {
  DefiButton *button = [self buttonWithTitle:title target:nil action:@selector(pressed)];
  button.target = button;
  button->press = press;
  return button;
}
- (void)pressed { press(); }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
@end

NSFont *defi_system_font(CGFloat size, NSFontWeight weight) { return [NSFont systemFontOfSize:size weight:weight]; }

NSTextField *defi_label(NSString *text, NSFont *font, NSColor *color) {
  NSTextField *label = [NSTextField wrappingLabelWithString:text];
  label.selectable = NO;
  label.font = font;
  label.textColor = color ?: NSColor.labelColor;
  return label;
}

NSAttributedString *defi_key_label(NSString *label, CGFloat size, NSFontWeight weight) {
  NSMutableAttributedString *out = [NSMutableAttributedString new];
  [label enumerateSubstringsInRange:NSMakeRange(0, label.length) options:NSStringEnumerationByComposedCharacterSequences
    usingBlock:^(NSString *one, NSRange a, NSRange b, BOOL *stop) {
      NSString *side = [one isEqual:@"ʟ"] ? @"L" : [one isEqual:@"ʀ"] ? @"R" : nil;
      [out appendAttributedString:[[NSAttributedString alloc] initWithString:side ?: one attributes:@{
        NSFontAttributeName: defi_system_font(side ? size * 0.72 : size, weight),
        NSForegroundColorAttributeName: side ? NSColor.secondaryLabelColor : NSColor.labelColor}]];
    }];
  return out;
}

NSString *defi_spoken_key_label(NSString *label) {
  for (NSArray *said in @[@[@"ʟ", @"Left"], @[@"ʀ", @"Right"], @[@"✧", @"Hyper"]])
    label = [label stringByReplacingOccurrencesOfString:said[0] withString:[defi_say(said[1]) stringByAppendingString:@" "]];
  return label;
}

NSImageView *defi_app_picture(CGFloat side) {
  NSImageView *view = [NSImageView imageViewWithImage:NSApp.applicationIconImage ?: [NSImage imageNamed:NSImageNameApplicationIcon]];
  view.imageScaling = NSImageScaleProportionallyUpOrDown;
  view.accessibilityElement = NO;
  [view.widthAnchor constraintEqualToConstant:side].active = YES;
  [view.heightAnchor constraintEqualToConstant:side].active = YES;
  return view;
}

#pragma mark Stand-ins for the overlay

__attribute__((weak)) id defi_app_icon(pid_t pid, BOOL load) {
  static NSCache *icons;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ icons = [NSCache new]; icons.countLimit = 64; });
  id icon = [icons objectForKey:@(pid)];
  if (icon || !load) return icon;
  NSRect rect = NSMakeRect(0, 0, 64, 64);
  icon = (__bridge id)[[NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon CGImageForProposedRect:&rect context:nil hints:nil];
  if (icon) [icons setObject:icon forKey:@(pid)];
  return icon;
}
__attribute__((weak)) id defi_picture(uint64_t window) { return nil; }
__attribute__((weak)) NSNotificationName const DefiPicturesArrived = @"com.qeude.defi.window-captures-arrived";
__attribute__((weak)) BOOL defi_capture_allowed(void) { return CGPreflightScreenCaptureAccess(); }
__attribute__((weak)) void defi_motion_span(const char *kind, double seconds, double lead) {}
__attribute__((weak)) CAFrameRateRange defi_frame_rates(double rate) {
  rate = MAX(rate, 1);
  return CAFrameRateRangeMake((float)MIN(80, rate), (float)rate, (float)rate);
}
__attribute__((weak)) BOOL defi_overlay_moving(void) { return NO; }
__attribute__((weak)) void defi_overlay_when_still(dispatch_block_t work) { dispatch_async(dispatch_get_main_queue(), work); }
