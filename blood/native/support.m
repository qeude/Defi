// What an update brought, and how to support Defi: one glass panel, centered like an alert.
#import "chrome.h"
#import <CoreImage/CoreImage.h>
__asm__(".linker_option \"-framework\", \"CoreImage\"");

static NSString *const AFTER_UPDATES = @"askForSupportAfterUpdates";
static const CGFloat WIDTH = 344;

static DefiPanel *panel;

static void dismiss(void) { [panel close]; panel = nil; }
static void leaveFor(NSString *url) { defi_visit(url); dismiss(); }

/// Defi's columns as light rising from the bottom, as on the landing page: preset widths, 8 pt gaps, the focused one
/// brighter. They rise once as they appear.
@interface ColumnsLight : NSView
@end
@implementation ColumnsLight { CALayer *light; BOOL rises; }
- (instancetype)initWithFrame:(NSRect)frame rises:(BOOL)animates {
  self = [super initWithFrame:frame];
  rises = animates;
  self.wantsLayer = YES;
  CAGradientLayer *mask = [CAGradientLayer layer];
  mask.frame = self.bounds;
  mask.startPoint = CGPointMake(0.5, 1); mask.endPoint = CGPointMake(0.5, 0);
  mask.colors = @[(__bridge id)NSColor.clearColor.CGColor, (__bridge id)NSColor.blackColor.CGColor];
  mask.locations = @[@0, @0.6];
  self.layer.mask = mask;
  light = [CALayer layer];
  light.frame = self.bounds;
  light.contents = (__bridge id)[self image];
  [self.layer addSublayer:light];
  return self;
}
- (BOOL)accessibilityElement { return NO; }
- (CGImageRef)image {
  CGFloat widths[] = {64, 40, 64, 104, 64, 40, 64}, x = (self.bounds.size.width - 440 - 6 * 8) / 2, scale = 2, height = self.bounds.size.height;
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(NULL, (size_t)(self.bounds.size.width * scale), (size_t)(height * scale), 8, 0, space, (uint32_t)kCGImageAlphaPremultipliedLast);
  CGContextScaleCTM(context, scale, scale);
  for (int i = 0; i < 7; i++) {
    BOOL focused = i == 3;
    CGFloat colors[] = {0x54 / 255.0, 0xaf / 255.0, 1, focused ? 0.9 : 0.5, 0x2b / 255.0, 0x6d / 255.0, 0xf2 / 255.0, focused ? 0.4 : 0.2, 0, 0, 0, 0};
    CGGradientRef gradient = CGGradientCreateWithColorComponents(space, colors, NULL, 3);
    CGContextSaveGState(context);
    CGPathRef path = CGPathCreateWithRoundedRect(CGRectMake(x, -16, widths[i], height + 16), 16, 16, NULL);
    CGContextAddPath(context, path);
    CGContextClip(context);
    CGContextDrawLinearGradient(context, gradient, CGPointZero, CGPointMake(0, height), 0);
    CGContextRestoreGState(context);
    CGPathRelease(path);
    CGGradientRelease(gradient);
    x += widths[i] + 8;
  }
  CGImageRef sharp = CGBitmapContextCreateImage(context);
  CIImage *image = [CIImage imageWithCGImage:sharp], *blurred = [image imageByApplyingGaussianBlurWithSigma:12 * scale];
  CGImageRef out = [[CIContext context] createCGImage:blurred fromRect:image.extent];
  CGImageRelease(sharp);
  CGContextRelease(context);
  CGColorSpaceRelease(space);
  return (CGImageRef)CFAutorelease(out);
}
- (void)viewDidMoveToWindow {
  if (!self.window || !defi_animates(rises)) return;
  CABasicAnimation *up = [CABasicAnimation animationWithKeyPath:@"position.y"], *in = [CABasicAnimation animationWithKeyPath:@"opacity"];
  up.fromValue = @(light.position.y - 64);
  in.fromValue = @0;
  CAAnimationGroup *both = [CAAnimationGroup animation];
  both.animations = @[up, in];
  both.duration = 0.25;
  both.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  [light addAnimation:both forKey:@"rise"];
}
@end

NSView *defi_columns_light(CGFloat width, CGFloat height, BOOL rises) {
  return [[ColumnsLight alloc] initWithFrame:CGRectMake(0, 0, width, height) rises:rises];
}

NSButton *defi_capsule(NSString *title, NSString *symbol, BOOL prominent, dispatch_block_t press) {
  DefiButton *button = [DefiButton title:defi_say(title) press:press];
  button.controlSize = NSControlSizeLarge;
  [button.heightAnchor constraintEqualToConstant:28].active = YES;
  if (symbol) {
    button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    button.imagePosition = NSImageLeading;
    button.imageHugsTitle = YES;
    button.accessibilityLabel = button.title;
    // As far from the symbol as in a SwiftUI label.
    button.title = [@"  " stringByAppendingString:button.title];
  }
  if (@available(macOS 26, *)) {
    button.bezelStyle = NSBezelStyleGlass;
    button.borderShape = NSControlBorderShapeCapsule;
    if (prominent) button.tintProminence = NSTintProminencePrimary;
  }
  if (prominent) button.bezelColor = NSColor.controlAccentColor;
  return button;
}

@interface AfterUpdates : NSButton
@end
@implementation AfterUpdates
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
/// Settings changes it too.
- (void)follow {
  id asks = [NSUserDefaults.standardUserDefaults objectForKey:AFTER_UPDATES];
  self.state = asks && ![asks boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
}
- (void)changed:(NSNotification *)note { dispatch_async(dispatch_get_main_queue(), ^{ [self follow]; }); }
- (void)toggled { [NSUserDefaults.standardUserDefaults setBool:self.state != NSControlStateValueOn forKey:AFTER_UPDATES]; }
@end

NSStackView *defi_column(NSArray<NSView *> *views, NSLayoutAttribute alignment, CGFloat spacing) {
  NSStackView *stack = [NSStackView stackViewWithViews:views];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = alignment;
  stack.distribution = NSStackViewDistributionFill;
  stack.spacing = spacing;
  return stack;
}

void defi_widen(NSView *view, CGFloat width) { [view.widthAnchor constraintEqualToConstant:width].active = YES; }

/// `rows` is empty, or the version, how many more changes there are, and each change.
NSView *defi_support_content(NSArray<NSString *> *rows) {
  const CGFloat inner = WIDTH - 48;
  NSFont *callout = [NSFont preferredFontForTextStyle:NSFontTextStyleCallout options:@{}];
  NSFont *large = defi_system_font([NSFont preferredFontForTextStyle:NSFontTextStyleTitle3 options:@{}].pointSize, NSFontWeightSemibold);
  NSColor *quiet = NSColor.secondaryLabelColor;
  NSTextField *words = defi_label(defi_say(@"Defi is free and open source, built in my spare time. If you enjoy it, a star or a sponsorship is a nice way to say thanks."), callout, quiet);
  // Without it, a label counts one line until its first layout.
  words.preferredMaxLayoutWidth = inner;
  defi_widen(words, inner);
  NSStackView *top;
  if (rows.count) {
    NSTextField *title = defi_label(defi_say_with(@"What's New in Defi %@", @[rows[0]]), large, nil);
    NSStackView *head = [NSStackView stackViewWithViews:@[defi_app_picture(48), title]];
    head.spacing = 12;
    NSMutableArray *changes = [NSMutableArray new];
    for (NSUInteger i = 2; i < rows.count; i++) {
      NSTextField *dot = defi_label(@"•", callout, nil), *change = defi_label(rows[i], callout, nil);
      change.preferredMaxLayoutWidth = inner - 6 - dot.fittingSize.width;
      dot.accessibilityElement = NO;
      [dot setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
      [dot setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
      NSStackView *line = [NSStackView stackViewWithViews:@[dot, change]];
      line.alignment = NSLayoutAttributeFirstBaseline;
      line.spacing = 6;
      defi_widen(line, inner);
      [changes addObject:line];
    }
    NSString *page = [@"https://github.com/qeude/Defi/releases/tag/v" stringByAppendingString:rows[0]];
    DefiButton *link = [DefiButton title:@"" press:^{ defi_visit(page); }];
    link.bordered = NO;
    link.attributedTitle = [[NSAttributedString alloc] initWithString:defi_say(@"Full Changelog") attributes:@{NSFontAttributeName: callout, NSForegroundColorAttributeName: NSColor.linkColor}];
    link.accessibilityRole = NSAccessibilityLinkRole;
    [link setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *foot = [NSStackView new];
    foot.alignment = NSLayoutAttributeFirstBaseline;
    if (rows[1].length) [foot addView:defi_label(rows[1], callout, quiet) inGravity:NSStackViewGravityLeading];
    [foot addView:link inGravity:NSStackViewGravityTrailing];
    defi_widen(foot, inner);
    NSBox *rule = [NSBox new];
    rule.boxType = NSBoxSeparator;
    defi_widen(rule, inner);
    top = defi_column(@[head, defi_column(changes, NSLayoutAttributeLeading, 8), foot, rule, words], NSLayoutAttributeLeading, 12);
    [top setCustomSpacing:16 afterView:foot];
    [top setCustomSpacing:16 afterView:rule];
  } else {
    words.alignment = NSTextAlignmentCenter;
    NSImageView *icon = defi_app_picture(72);
    top = defi_column(@[icon, defi_label(defi_say(@"Support Defi"), large, nil), words], NSLayoutAttributeCenterX, 8);
  }
  NSButton *sponsor = defi_capsule(@"Sponsor…", @"heart.fill", YES, ^{ leaveFor(@"https://github.com/sponsors/qeude"); });
  NSButton *star = defi_capsule(@"Star on GitHub…", @"star", NO, ^{ leaveFor(@"https://github.com/qeude/Defi"); });
  NSButton *later = defi_capsule(@"Not Now", nil, NO, ^{ dismiss(); });
  sponsor.keyEquivalent = @"\r";
  later.keyEquivalent = @"\e";
  for (NSButton *button in @[sponsor, star, later]) defi_widen(button, inner);
  AfterUpdates *silence = [AfterUpdates checkboxWithTitle:@"" target:nil action:@selector(toggled)];
  silence.target = silence;
  silence.attributedTitle = [[NSAttributedString alloc] initWithString:defi_say(@"Don't show after updates") attributes:@{NSFontAttributeName: callout, NSForegroundColorAttributeName: quiet}];
  [silence follow];
  [NSNotificationCenter.defaultCenter addObserver:silence selector:@selector(changed:) name:NSUserDefaultsDidChangeNotification object:nil];
  NSStackView *buttons = defi_column(@[sponsor, star, later, silence], NSLayoutAttributeCenterX, 8);
  [buttons setCustomSpacing:16 afterView:later];
  NSStackView *all = defi_column(@[top, buttons], NSLayoutAttributeCenterX, 24);
  all.edgeInsets = NSEdgeInsetsMake(24, 24, 16, 24);
  defi_widen(all, WIDTH);
  NSView *content = [[NSView alloc] initWithFrame:(CGRect){.size = {WIDTH, ceil(all.fittingSize.height)}}];
  content.wantsLayer = YES;
  content.layer.cornerRadius = 20;
  content.layer.cornerCurve = kCACornerCurveContinuous;
  content.layer.masksToBounds = YES;
  [content addSubview:defi_columns_light(WIDTH, 200, YES)];
  all.translatesAutoresizingMaskIntoConstraints = NO;
  [content addSubview:all];
  [NSLayoutConstraint activateConstraints:@[[all.topAnchor constraintEqualToAnchor:content.topAnchor], [all.leadingAnchor constraintEqualToAnchor:content.leadingAnchor]]];
  return [[DefiSurface alloc] initWithContent:content radius:20 fade:1];
}

void defi_support_show(const uint8_t *text, size_t count) {
  NSString *given = defi_string(text, count);
  dispatch_async(dispatch_get_main_queue(), ^{
    NSScreen *screen = NSScreen.mainScreen;
    if (panel || !screen) return;
    NSView *content = defi_support_content(defi_rows(given));
    panel = [[DefiPanel alloc] initWithTitle:defi_say(@"Support Defi") label:nil style:NSWindowStyleMaskBorderless];
    panel.allowsKey = YES;
    // Without a title bar to drag, everything but the buttons moves it.
    panel.movableByWindowBackground = YES;
    CGSize size = content.frame.size;
    panel.contentView = content;
    [panel setContentSize:size];
    [panel center];
    [panel orderFrontRegardless];
  });
}
