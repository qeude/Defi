// The controls of the Settings pages, their rows and their cards.
#import "settings.h"

#pragma mark Data, colors, text

NSString *defi_text_of(NSDictionary *data, NSString *key) {
  id value = data[key];
  return [value isKindOfClass:NSString.class] ? value : @"";
}
double defi_number_of(NSDictionary *data, NSString *key) {
  id value = data[key];
  return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0;
}
void defi_settings_edit(NSString *edit, NSString *subject, NSString *value) {
  if (edit.length) defi_settings_send(@[@"edit", edit, subject ?: @"", value ?: @""]);
}
BOOL defi_still(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }
BOOL defi_dark(NSView *view) {
  return [[view.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
}

NSColor *defi_color_named(NSString *name) {
  static NSDictionary *colors;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    colors = @{@"gray": NSColor.systemGrayColor, @"teal": NSColor.systemTealColor, @"blue": NSColor.systemBlueColor, @"purple": NSColor.systemPurpleColor,
      @"cyan": NSColor.systemCyanColor, @"indigo": NSColor.systemIndigoColor, @"orange": NSColor.systemOrangeColor, @"green": NSColor.systemGreenColor,
      @"red": NSColor.systemRedColor, @"mint": NSColor.systemMintColor, @"pink": NSColor.systemPinkColor, @"yellow": NSColor.systemYellowColor};
  });
  return colors[name] ?: NSColor.systemGrayColor;
}

NSColor *defi_rgb(uint32_t hex, CGFloat alpha) {
  return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:alpha];
}
NSColor *defi_color_hex(NSString *text) {
  unsigned value = 0;
  NSScanner *scanner = [NSScanner scannerWithString:text];
  scanner.charactersToBeSkipped = [NSCharacterSet characterSetWithCharactersInString:@"#"];
  [scanner scanHexInt:&value];
  return defi_rgb(value & 0xffffff, (value >> 24) / 255.0);
}
static NSString *hexOf(NSColor *color) {
  NSColor *c = [color colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace] ?: color;
  return [NSString stringWithFormat:@"#%02X%02X%02X%02X", (int)lround(c.alphaComponent * 255), (int)lround(c.redComponent * 255),
    (int)lround(c.greenComponent * 255), (int)lround(c.blueComponent * 255)];
}

NSImage *defi_symbol(NSString *name, CGFloat size, NSFontWeight weight) {
  NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
  return [image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:size weight:weight]] ?: image;
}

@implementation DefiText { CGSize natural; }
+ (instancetype)size:(CGFloat)size weight:(NSFontWeight)weight color:(NSColor *)color {
  DefiText *label = [self wrappingLabelWithString:@""];
  label.selectable = NO;
  label.font = defi_system_font(size, weight);
  label.textColor = color ?: NSColor.labelColor;
  return label;
}
- (NSString *)text { return self.stringValue; }
- (void)setText:(NSString *)text {
  if (![text isEqual:self.stringValue]) self.stringValue = text;
}
- (void)setStringValue:(NSString *)value { [super setStringValue:value]; natural = CGSizeZero; }
- (void)setAttributedStringValue:(NSAttributedString *)value { [super setAttributedStringValue:value]; natural = CGSizeZero; }
- (void)setFont:(NSFont *)font { [super setFont:font]; natural = CGSizeZero; }
- (CGSize)within:(CGFloat)width {
  if (natural.height == 0) {
    CGSize one = [self.cell cellSizeForBounds:CGRectMake(0, 0, 100000, 100000)];
    natural = CGSizeMake(MAX(ceil(one.width) - 4, 0), ceil(one.height));
  }
  if (natural.width <= width || self.maximumNumberOfLines == 1) return CGSizeMake(MIN(natural.width, MAX(width, 0)), natural.height);
  CGSize many = [self.cell cellSizeForBounds:CGRectMake(0, 0, MAX(width, 20) + 4, 100000)];
  return CGSizeMake(MIN(ceil(many.width) - 4, width), ceil(many.height));
}
- (void)put:(CGFloat)x y:(CGFloat)y size:(CGSize)size { self.frame = CGRectMake(x - 2, y, size.width + 4, size.height); }
@end

/// The drawn part of a symbol, without the margins AppKit keeps around it.
static CGRect inkOf(NSImage *symbol) {
  int wide = ceil(symbol.size.width), high = ceil(symbol.size.height), left = wide, right = 0, low = high, top = 0;
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  NSMutableData *alpha = [NSMutableData dataWithLength:wide * high * 4];
  CGContextRef c = CGBitmapContextCreate(alpha.mutableBytes, wide, high, 8, wide * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if (!c) return CGRectMake(0, 0, wide, high);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
  [symbol drawInRect:CGRectMake(0, 0, symbol.size.width, symbol.size.height)];
  [NSGraphicsContext restoreGraphicsState];
  CGContextRelease(c);
  const uint8_t *seen = alpha.bytes;
  for (int y = 0; y < high; y++) for (int x = 0; x < wide; x++) if (seen[(y * wide + x) * 4 + 3] > 60) {
    left = MIN(left, x); right = MAX(right, x + 1);
    low = MIN(low, high - 1 - y); top = MAX(top, high - y);
  }
  return right > left ? CGRectMake(left, low, right - left, top - low) : CGRectMake(0, 0, wide, high);
}

@implementation DefiBadge { NSImage *picture; NSColor *tint; CGRect ink; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.wantsLayer = YES;
  self.accessibilityElement = NO;
  return self;
}
- (void)symbol:(NSString *)symbol color:(NSColor *)color {
  tint = color;
  picture = [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]
    imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:40 weight:NSFontWeightRegular]
      configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]]];
  ink = inkOf(picture);
  self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
  NSColor *base = [tint colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  CGFloat side = self.bounds.size.height, radius = side / 4, inner = side * 0.62;
  // The system's gradient of a color: lighter at the top.
  [[[NSGradient alloc] initWithStartingColor:base endingColor:[base blendedColorWithFraction:0.24 ofColor:NSColor.whiteColor]]
    drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:radius yRadius:radius] angle:90];
  CGFloat scale = inner / MAX(MAX(ink.size.width, ink.size.height), 1);
  [picture drawInRect:CGRectMake(side / 2 - CGRectGetMidX(ink) * scale, side / 2 - CGRectGetMidY(ink) * scale, picture.size.width * scale, picture.size.height * scale)];
}
@end

#pragma mark Popovers

static NSPopover *popover;
void defi_close_popover(void) { [popover close]; popover = nil; }
void defi_popover(NSView *content, NSView *from, NSRectEdge edge) {
  defi_close_popover();
  NSViewController *controller = [NSViewController new];
  controller.view = content;
  popover = [NSPopover new];
  popover.behavior = NSPopoverBehaviorTransient;
  popover.contentViewController = controller;
  popover.contentSize = content.frame.size;
  [popover showRelativeToRect:from.bounds ofView:from preferredEdge:edge];
}

static void showInfo(NSString *info, NSString *note, NSView *from) {
  DefiText *body = [DefiText size:13 weight:NSFontWeightRegular color:nil], *more = [DefiText size:13 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  body.text = info; more.text = note;
  body.selectable = more.selectable = YES;
  CGSize a = [body within:280], b = note.length ? [more within:280] : CGSizeZero;
  DefiFlipped *box = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, 312, 32 + a.height + (note.length ? 8 + b.height : 0))];
  [body put:16 y:16 size:CGSizeMake(280, a.height)];
  [box addSubview:body];
  if (note.length) { [more put:16 y:24 + a.height size:CGSizeMake(280, b.height)]; [box addSubview:more]; }
  defi_popover(box, from, NSRectEdgeMaxX);
}

@implementation DefiPlain
+ (instancetype)symbol:(NSString *)symbol size:(CGFloat)size color:(NSColor *)color press:(dispatch_block_t)press {
  DefiPlain *button = [self title:@"" press:press];
  button.bordered = NO;
  button.imagePosition = NSImageOnly;
  button.image = defi_symbol(symbol, size, NSFontWeightRegular);
  button.contentTintColor = color;
  return button;
}
@end

#pragma mark Parts

@implementation DefiPreview
@end

@implementation DefiPart { double quiet; }
- (void)setData:(NSDictionary *)data {
  if ([_data isEqual:data]) return;
  _data = [data copy];
  if (defi_now() >= quiet) [self show];
}
- (void)show {}
- (CGFloat)fit:(CGFloat)width { return 0; }
- (void)touch {
  quiet = defi_now() + 0.4;
  __weak DefiPart *weak = self;
  defi_after(0.45, ^{
    DefiPart *part = weak;
    if (part && defi_now() >= part->quiet) [part show];
  });
}
@end

/// One native control and the edit it sends.
@interface DefiControl : DefiPart <NSTextFieldDelegate>
/// The size it wants when it can have `room`.
- (CGSize)want:(CGFloat)room;
/// Takes all the room the row leaves.
- (BOOL)stretches;
@end

/// Shows numbers as Swift's `0...2` fraction digits do.
static NSString *shownNumber(double value, int places) {
  static NSNumberFormatter *formats[3];
  if (!formats[places]) {
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.numberStyle = NSNumberFormatterDecimalStyle;
    f.maximumFractionDigits = places;
    f.roundingMode = NSNumberFormatterRoundHalfEven;
    formats[places] = f;
  }
  return [formats[places] stringFromNumber:@(value)];
}
static NSNumber *typedNumber(NSString *text) {
  shownNumber(0, 2);
  static NSNumberFormatter *reads;
  if (!reads) {
    reads = [NSNumberFormatter new];
    reads.numberStyle = NSNumberFormatterDecimalStyle;
    reads.lenient = YES;
  }
  return [reads numberFromString:[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
}
static NSString *sent(double value) { return [NSString stringWithFormat:@"%.17g", value]; }

static NSMenu *choicesMenu(NSArray<NSDictionary *> *choices, id target, SEL action) {
  NSMenu *menu = [NSMenu new];
  menu.autoenablesItems = NO;
  for (NSDictionary *choice in choices) {
    NSString *value = defi_text_of(choice, @"value");
    if ([value isEqual:@"-"]) { [menu addItem:NSMenuItem.separatorItem]; continue; }
    NSMenuItem *item = [menu addItemWithTitle:defi_text_of(choice, @"title") action:action keyEquivalent:@""];
    item.target = target;
    item.representedObject = value;
    item.enabled = !choice[@"off"];
  }
  return menu;
}

@interface DefiPopup : DefiControl @end
@implementation DefiPopup { NSPopUpButton *button; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  button = [NSPopUpButton new];
  [self addSubview:button];
  return self;
}
- (NSString *)value { return defi_text_of(self.data, @"value"); }
- (void)show {
  NSMenu *menu = choicesMenu(self.data[@"choices"], self, @selector(chosen:));
  NSInteger now = [menu indexOfItemWithRepresentedObject:self.value];
  // The closed button leaves out why a choice is taken.
  NSString *title = defi_text_of(self.data, @"title");
  button.pullsDown = title.length > 0;
  if (title.length) {
    [menu itemAtIndex:MAX(now, 0)].state = NSControlStateValueOn;
    [menu insertItemWithTitle:title action:NULL keyEquivalent:@"" atIndex:0];
  }
  button.menu = menu;
  if (!title.length) [button selectItemAtIndex:now];
  button.enabled = !self.data[@"off"];
  button.accessibilityLabel = defi_text_of(self.data, @"label");
}
- (void)chosen:(NSMenuItem *)item {
  [self touch];
  if (![item.representedObject isEqual:self.value]) defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), item.representedObject);
}
- (CGSize)want:(CGFloat)room {
  CGSize size = button.intrinsicContentSize;
  if (button.pullsDown) {
    NSPopUpButton *alone = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    [alone addItemWithTitle:defi_text_of(self.data, @"title")];
    size = alone.intrinsicContentSize;
  }
  return CGSizeMake(MIN(size.width, room), size.height);
}
- (CGFloat)fit:(CGFloat)width { button.frame = [button frameForAlignmentRect:CGRectMake(0, 0, width, self.frame.size.height)]; return 0; }
@end

@interface DefiField : NSTextField
@end
@implementation DefiField
/// AppKit focuses a field as the window opens; only input in its own window starts editing.
- (BOOL)becomeFirstResponder {
  NSEvent *event = NSApp.currentEvent;
  return (event && event.window != self.window) ? NO : [super becomeFirstResponder];
}
@end

/// Editing shows what is typed until it ends.
static BOOL editing(NSTextField *field) { return field.currentEditor != nil; }

@interface DefiNumber : DefiControl @end
@implementation DefiNumber { DefiField *field; DefiText *unit; NSStepper *stepper; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  field = [DefiField new];
  field.alignment = NSTextAlignmentRight;
  field.bezelStyle = NSTextFieldRoundedBezel;
  field.delegate = self;
  unit = [DefiText size:13 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  unit.accessibilityElement = NO;
  stepper = [NSStepper new];
  stepper.valueWraps = NO;
  stepper.target = self;
  stepper.action = @selector(stepped);
  for (NSView *view in @[field, unit, stepper]) [self addSubview:view];
  return self;
}
- (void)show {
  double value = defi_text_of(self.data, @"value").doubleValue;
  stepper.minValue = defi_number_of(self.data, @"low");
  stepper.maxValue = defi_number_of(self.data, @"high");
  stepper.increment = defi_number_of(self.data, @"step");
  stepper.doubleValue = value;
  if (!editing(field)) field.stringValue = shownNumber(value, 2);
  unit.text = defi_text_of(self.data, @"unit");
  field.enabled = stepper.enabled = !self.data[@"off"];
  field.accessibilityLabel = stepper.accessibilityLabel = defi_text_of(self.data, @"label");
}
- (void)send:(double)value { defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), sent(value)); }
- (void)stepped {
  field.stringValue = shownNumber(stepper.doubleValue, 2);
  [self touch];
  [self send:stepper.doubleValue];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
  double value = defi_text_of(self.data, @"value").doubleValue;
  NSNumber *typed = typedNumber(field.stringValue);
  // A field left as it was must not write its rounded text over a more precise value.
  if (!typed || [shownNumber(typed.doubleValue, 2) isEqual:shownNumber(value, 2)]) { field.stringValue = shownNumber(value, 2); return; }
  [self touch];
  [self send:typed.doubleValue];
}
- (CGSize)want:(CGFloat)room { return CGSizeMake(88 + 8 + 25 + 8 + stepper.intrinsicContentSize.width, 24); }
- (CGFloat)fit:(CGFloat)width {
  CGSize s = stepper.intrinsicContentSize;
  [stepper setFrame:[stepper frameForAlignmentRect:CGRectMake(width - s.width, (24 - s.height) / 2, s.width, s.height)]];
  CGFloat x = width - s.width - 8 - 25;
  [unit put:x y:4 size:CGSizeMake(25, 16)];
  CGFloat h = field.intrinsicContentSize.height;
  field.frame = [field frameForAlignmentRect:CGRectMake(x - 8 - 88, (24 - h) / 2, 88, h)];
  return 0;
}
@end

@interface DefiTextInput : DefiControl @end
@implementation DefiTextInput { DefiField *field; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  field = [DefiField new];
  field.bezelStyle = NSTextFieldRoundedBezel;
  field.cell.scrollable = YES;
  field.delegate = self;
  [self addSubview:field];
  return self;
}
- (BOOL)isSearch { return [defi_text_of(self.data, @"kind") isEqual:@"search"]; }
- (void)show {
  if (!editing(field) || (self.isSearch && !defi_text_of(self.data, @"value").length)) field.stringValue = defi_text_of(self.data, @"value");
  field.placeholderString = defi_text_of(self.data, @"title");
  field.enabled = !self.data[@"off"];
  field.font = [defi_text_of(self.data, @"style") isEqual:@"code"] ? [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular] : defi_system_font(13, NSFontWeightRegular);
  field.accessibilityLabel = defi_text_of(self.data, @"label").length ? defi_text_of(self.data, @"label") : field.placeholderString;
}
- (void)controlTextDidChange:(NSNotification *)note { [self touch]; defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), field.stringValue); }
- (void)controlTextDidEndEditing:(NSNotification *)note { [self touch]; }
- (BOOL)stretches { return !self.isSearch; }
- (CGSize)want:(CGFloat)room { return CGSizeMake(self.isSearch ? MIN(220, room) : room, 24); }
- (CGFloat)fit:(CGFloat)width {
  CGFloat h = field.intrinsicContentSize.height;
  field.frame = [field frameForAlignmentRect:CGRectMake(0, (self.frame.size.height - h) / 2, width, h)];
  return 0;
}
@end

@interface DefiPosition : DefiControl @end
@implementation DefiPosition { DefiField *field; DefiText *title; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  field = [DefiField new];
  field.alignment = NSTextAlignmentRight;
  field.bezelStyle = NSTextFieldRoundedBezel;
  field.delegate = self;
  field.target = self;
  field.action = @selector(commit);
  // Leaving the field keeps the draft, like Return never pressed.
  field.cell.sendsActionOnEndEditing = NO;
  title = [DefiText size:13 weight:NSFontWeightRegular color:nil];
  [self addSubview:title];
  [self addSubview:field];
  return self;
}
- (void)show {
  title.text = field.accessibilityLabel = defi_text_of(self.data, @"title");
  if (!editing(field)) field.stringValue = defi_text_of(self.data, @"value");
}
- (void)commit {
  defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), field.stringValue);
  [self touch];
  [self.window makeFirstResponder:nil];
}
- (CGSize)want:(CGFloat)room { return CGSizeMake([title within:400].width + 8 + 56, 24); }
- (CGFloat)fit:(CGFloat)width {
  CGSize s = [title within:400];
  [title put:0 y:4 size:s];
  CGFloat h = field.intrinsicContentSize.height;
  field.frame = [field frameForAlignmentRect:CGRectMake(width - 56, (24 - h) / 2, 56, h)];
  return 0;
}
@end

/// Every control that is one AppKit view: switch, segmented, color, button, menu, icon, toggle, text, chevron.
@interface DefiSimple : DefiControl @end
/// AppKit sets a button's title closer to its symbol than SwiftUI does, and lower when a bare symbol trails it.
static NSImage *spaced(NSImage *symbol, CGFloat before, CGFloat after) {
  CGSize size = symbol.size;
  NSImage *image = [NSImage imageWithSize:CGSizeMake(before + size.width + after, size.height) flipped:NO drawingHandler:^BOOL(NSRect rect) {
    [symbol drawInRect:CGRectMake(before, 0, size.width, size.height)];
    return YES;
  }];
  image.template = YES;
  return image;
}

@implementation DefiSimple { NSString *kind; NSView *view; }
- (instancetype)initWithKind:(NSString *)name style:(NSString *)style {
  self = [super initWithFrame:NSZeroRect];
  kind = name;
  __weak DefiSimple *weak = self;
  dispatch_block_t press = ^{ [weak press]; };
  if ([kind isEqual:@"switch"]) {
    NSSwitch *control = [NSSwitch new];
    control.target = self;
    control.action = @selector(press);
    view = control;
  } else if ([kind isEqual:@"segmented"]) {
    NSSegmentedControl *control = [NSSegmentedControl new];
    control.trackingMode = NSSegmentSwitchTrackingSelectOne;
    control.target = self;
    control.action = @selector(press);
    view = control;
  } else if ([kind isEqual:@"color"]) {
    NSColorWell *well = [NSColorWell new];
    if (@available(macOS 14, *)) well.supportsAlpha = YES;
    well.continuous = YES;
    well.target = self;
    well.action = @selector(press);
    view = well;
  } else if ([kind isEqual:@"menu"]) {
    NSPopUpButton *button = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    button.bordered = NO;
    button.imagePosition = NSImageOnly;
    view = button;
  } else if ([kind isEqual:@"text"]) {
    BOOL error = [style isEqual:@"error"];
    DefiText *label = [DefiText size:error ? 10 : 13 weight:NSFontWeightRegular color:error ? NSColor.systemRedColor : NSColor.secondaryLabelColor];
    label.alignment = error ? NSTextAlignmentLeft : NSTextAlignmentRight;
    if (error) label.maximumNumberOfLines = 2;
    view = label;
  } else if ([kind isEqual:@"chevron"]) {
    NSImageView *image = [NSImageView new];
    image.contentTintColor = NSColor.tertiaryLabelColor;
    image.accessibilityElement = NO;
    view = image;
  } else {
    BOOL icon = [kind isEqual:@"icon"];
    DefiButton *button = icon ? [DefiPlain symbol:@"plus" size:13 color:nil press:press] : [DefiButton title:@"" press:press];
    if ([kind isEqual:@"toggle"]) [button setButtonType:NSButtonTypePushOnPushOff];
    if ([style isEqual:@"plain"] || [style isEqual:@"faint"]) button.bordered = NO;
    if ([style isEqual:@"faint"]) { button.font = defi_system_font(12, NSFontWeightRegular); button.contentTintColor = NSColor.secondaryLabelColor; }
    if ([style isEqual:@"prominent"]) button.bezelColor = NSColor.controlAccentColor;
    if ([style isEqual:@"pink"]) button.bezelColor = NSColor.systemPinkColor;
    if ([style isEqual:@"default"]) button.keyEquivalent = @"\r";
    if ([style isEqual:@"cancel"]) button.keyEquivalent = @"\e";
    if ([style isEqual:@"destructive"]) button.hasDestructiveAction = YES;
    view = button;
  }
  [self addSubview:view];
  return self;
}
- (void)press {
  NSString *value = @"";
  if ([kind isEqual:@"switch"] || [kind isEqual:@"toggle"]) { value = [(id)view state] == NSControlStateValueOn ? @"1" : @"0"; [self touch]; }
  if ([kind isEqual:@"segmented"]) { value = defi_text_of(self.data[@"choices"][[(NSSegmentedControl *)view selectedSegment]], @"value"); [self touch]; }
  if ([kind isEqual:@"color"]) { value = hexOf([(NSColorWell *)view color]); [self touch]; }
  defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), value);
}
- (void)added:(NSMenuItem *)item { defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), item.representedObject); }
- (void)show {
  NSDictionary *d = self.data;
  NSString *title = defi_text_of(d, @"title"), *symbol = defi_text_of(d, @"symbol"), *label = defi_text_of(d, @"label"), *value = defi_text_of(d, @"value");
  if ([view isKindOfClass:NSControl.class]) [(NSControl *)view setEnabled:!d[@"off"]];
  if ([kind isEqual:@"switch"]) {
    NSControlStateValue on = [value isEqual:@"1"] ? NSControlStateValueOn : NSControlStateValueOff;
    if ([(NSSwitch *)view state] != on) [(NSSwitch *)view setState:on];
  } else if ([kind isEqual:@"segmented"]) {
    NSSegmentedControl *control = (NSSegmentedControl *)view;
    NSArray *choices = d[@"choices"];
    control.segmentCount = choices.count;
    for (NSUInteger i = 0; i < choices.count; i++) {
      [control setLabel:defi_text_of(choices[i], @"title") forSegment:i];
      if ([defi_text_of(choices[i], @"value") isEqual:value]) control.selectedSegment = i;
    }
  } else if ([kind isEqual:@"color"]) {
    NSColorWell *well = (NSColorWell *)view;
    if (![hexOf(well.color) isEqual:value]) well.color = defi_color_hex(value);
  } else if ([kind isEqual:@"menu"]) {
    NSPopUpButton *button = (NSPopUpButton *)view;
    NSMenu *menu = choicesMenu(d[@"choices"], self, @selector(added:));
    NSMenuItem *face = [NSMenuItem new];
    face.title = @"";
    face.image = defi_symbol(@"plus", 13, NSFontWeightRegular);
    [menu insertItem:face atIndex:0];
    button.menu = menu;
  } else if ([kind isEqual:@"text"]) {
    [(DefiText *)view setText:title];
  } else if ([kind isEqual:@"chevron"]) {
    [(NSImageView *)view setImage:defi_symbol(symbol, 10, NSFontWeightRegular)];
  } else {
    NSButton *button = (NSButton *)view;
    if (title.length) {
      button.title = title;
      if (symbol.length) { button.image = spaced(defi_symbol(symbol, button.font.pointSize, NSFontWeightRegular), 0, 5); button.imagePosition = NSImageLeading; }
    } else {
      button.image = defi_symbol(symbol, 13, NSFontWeightRegular);
      if ([symbol isEqual:@"plus"]) button.contentTintColor = NSColor.labelColor;
    }
    if ([kind isEqual:@"toggle"]) button.state = [value isEqual:@"1"] ? NSControlStateValueOn : NSControlStateValueOff;
  }
  if (label.length) view.accessibilityLabel = label;
  else if (!title.length) view.accessibilityLabel = defi_text_of(d, @"help");
}
- (CGSize)want:(CGFloat)room {
  if ([view isKindOfClass:DefiText.class]) return [(DefiText *)view within:room];
  CGSize size = view.intrinsicContentSize;
  // Borderless pictures sit on the row's edge.
  if ([kind isEqual:@"icon"]) size = CGSizeMake(ceil([(NSButton *)view image].size.width), 24);
  return size;
}
- (CGFloat)fit:(CGFloat)width {
  CGRect area = CGRectMake(0, 0, width, self.frame.size.height);
  if ([view isKindOfClass:DefiText.class]) [(DefiText *)view put:0 y:0 size:area.size];
  else view.frame = [view frameForAlignmentRect:area];
  return 0;
}
@end

/// A workspace's icon, with the popover that changes it.
@interface DefiSymbolPicker : DefiControl @end
@implementation DefiSymbolPicker { DefiPlain *button; NSTextField *custom; NSButton *use; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  __weak DefiSymbolPicker *weak = self;
  button = [DefiPlain symbol:@"square.grid.2x2" size:13 color:nil press:^{ [weak open]; }];
  [self addSubview:button];
  return self;
}
- (void)show {
  NSString *name = defi_text_of(self.data, @"value");
  button.image = (name.length ? defi_symbol(name, 13, NSFontWeightRegular) : nil) ?: defi_symbol(@"square.grid.2x2", 13, NSFontWeightRegular);
  button.accessibilityLabel = defi_text_of(self.data, @"label");
}
- (void)choose:(NSString *)symbol {
  defi_close_popover();
  defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), symbol);
}
- (void)open {
  static NSArray<NSString *> *symbols;
  symbols = symbols ?: [@"square.grid.2x2 house desktopcomputer laptopcomputer terminal curlybraces globe safari hammer wrench.and.screwdriver folder doc book pencil "
    "paintbrush photo camera film music.note headphones gamecontroller message envelope calendar checklist chart.bar briefcase cup.and.saucer star heart bolt moon"
    componentsSeparatedByString:@" "];
  CGFloat width = 8 * 32 + 7 * 8;
  DefiFlipped *box = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, width + 32, 286)];
  DefiText *title = [DefiText size:13 weight:NSFontWeightSemibold color:nil];
  title.text = defi_say(@"Workspace icon");
  [title put:16 y:16 size:CGSizeMake(width, 16)];
  [box addSubview:title];
  __weak DefiSymbolPicker *weak = self;
  for (NSUInteger i = 0; i < symbols.count; i++) {
    NSString *symbol = symbols[i];
    DefiPlain *choice = [DefiPlain symbol:symbol size:13 color:nil press:^{ [weak choose:symbol]; }];
    choice.frame = CGRectMake(16 + (i % 8) * 40 + 2, 48 + (i / 8) * 36, 28, 28);
    choice.toolTip = choice.accessibilityLabel = symbol;
    [box addSubview:choice];
  }
  custom = [NSTextField textFieldWithString:defi_text_of(self.data, @"value")];
  custom.placeholderString = defi_say(@"e.g. airplane");
  custom.accessibilityLabel = defi_say(@"SF Symbol name");
  custom.delegate = self;
  custom.target = self;
  custom.action = @selector(useCustom);
  custom.cell.sendsActionOnEndEditing = NO;
  custom.frame = CGRectMake(16, 202, width, 24);
  [box addSubview:custom];
  NSButton *none = [DefiButton title:defi_say(@"No custom icon") press:^{ [weak choose:@""]; }];
  use = [DefiButton title:defi_say(@"Use Symbol") press:^{ [weak useCustom]; }];
  CGSize a = none.intrinsicContentSize, b = use.intrinsicContentSize;
  none.frame = [none frameForAlignmentRect:CGRectMake(16, 242, a.width, a.height)];
  use.frame = [use frameForAlignmentRect:CGRectMake(16 + width - b.width, 242, b.width, b.height)];
  [box addSubview:none];
  [box addSubview:use];
  use.enabled = self.known;
  defi_popover(box, button, NSRectEdgeMinY);
}
- (BOOL)known { return custom.stringValue.length && [NSImage imageWithSystemSymbolName:custom.stringValue accessibilityDescription:nil]; }
- (void)controlTextDidChange:(NSNotification *)note { use.enabled = self.known; }
- (void)useCustom { if (self.known) [self choose:custom.stringValue]; }
- (CGSize)want:(CGFloat)room { return CGSizeMake(20, 20); }
- (CGFloat)fit:(CGFloat)width { button.frame = CGRectMake(0, 0, 20, 20); return 0; }
@end

/// A name renamed in place.
@interface DefiName : DefiControl @end
@implementation DefiName { DefiText *label; NSTextField *field; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  label = [DefiText size:13 weight:NSFontWeightRegular color:nil];
  label.maximumNumberOfLines = 1;
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  [self addSubview:label];
  NSMenu *menu = [NSMenu new];
  [menu addItemWithTitle:defi_say(@"Rename…") action:@selector(rename) keyEquivalent:@""].target = self;
  self.menu = menu;
  __weak DefiName *weak = self;
  label.accessibilityCustomActions = @[[[NSAccessibilityCustomAction alloc] initWithName:defi_say(@"Rename workspace") handler:^BOOL{ [weak rename]; return YES; }]];
  return self;
}
- (NSString *)name { return defi_text_of(self.data, @"value"); }
- (void)show { label.text = self.name; }
- (void)mouseDown:(NSEvent *)event { if (event.clickCount == 2) [self rename]; else [super mouseDown:event]; }
- (NSView *)hitTest:(NSPoint)point { NSView *hit = [super hitTest:point]; return hit == label ? self : hit; }
- (void)rename {
  if (field) return;
  field = [NSTextField textFieldWithString:self.name];
  field.accessibilityLabel = defi_say(@"Workspace name");
  field.delegate = self;
  [self addSubview:field];
  label.hidden = YES;
  [self fit:self.frame.size.width];
  [self.window makeFirstResponder:field];
}
- (void)stop {
  NSTextField *old = field;
  field = nil;
  old.delegate = nil;
  if (old.currentEditor) [self.window makeFirstResponder:nil];
  [old removeFromSuperview];
  label.hidden = NO;
}
/// A refused name stays open to correct; an accepted one replaces this row.
- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
  if (command == @selector(cancelOperation:)) { [self stop]; return YES; }
  if (command != @selector(insertNewline:)) return NO;
  if ([field.stringValue isEqual:self.name]) [self stop];
  else defi_settings_edit(defi_text_of(self.data, @"edit"), defi_text_of(self.data, @"subject"), field.stringValue);
  return YES;
}
- (BOOL)stretches { return YES; }
- (CGSize)want:(CGFloat)room { return CGSizeMake(room, 24); }
- (CGFloat)fit:(CGFloat)width {
  [label put:0 y:4 size:CGSizeMake(width, 16)];
  field.frame = CGRectMake(0, 0, width, 24);
  return 0;
}
@end

#pragma mark Displays of a workspace

static NSPasteboardType const ROW_DRAG = @"dev.defi.settings.row";

@interface DefiDisplays : DefiControl <NSTableViewDataSource, NSTableViewDelegate> @end
@implementation DefiDisplays {
  DefiButton *button;
  NSDictionary *list;
  DefiFlipped *box;
  NSTableView *table;
  DefiText *caption, *empty;
  NSPopUpButton *add;
  NSButton *remove;
  NSString *selected;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  __weak DefiDisplays *weak = self;
  button = [DefiButton title:@"" press:^{ [weak open]; }];
  button.imagePosition = NSImageTrailing;
  button.image = spaced(defi_symbol(@"chevron.up.chevron.down", 10, NSFontWeightRegular), 2, 0);
  [self addSubview:button];
  return self;
}
- (NSString *)name { return defi_text_of(self.data, @"subject"); }
- (NSArray<NSDictionary *> *)rows { return list[@"rows"]; }
- (void)show {
  NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:defi_text_of(self.data, @"title") attributes:@{NSFontAttributeName: button.font}];
  NSString *more = defi_text_of(self.data, @"value");
  if (more.length) [title appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:more]
    attributes:@{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular], NSForegroundColorAttributeName: NSColor.secondaryLabelColor}]];
  button.attributedTitle = title;
  button.accessibilityLabel = defi_text_of(self.data, @"label");
  button.accessibilityValue = defi_text_of(self.data, @"symbol");
  list = [NSJSONSerialization JSONObjectWithData:[defi_text_of(self.data, @"unit") dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
  if (box.window) [self fill];
}
- (void)edit:(NSString *)what value:(NSString *)value {
  defi_settings_edit(defi_text_of(self.data, @"edit"), [NSString stringWithFormat:@"%@|%@", what, self.name], value);
}
- (void)open {
  box = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, 360, 260)];
  DefiText *title = [DefiText size:13 weight:NSFontWeightSemibold color:nil];
  title.text = defi_text_of(list, @"title");
  title.maximumNumberOfLines = 1;
  [title put:16 y:16 size:CGSizeMake(328, 16)];
  [box addSubview:title];
  caption = [DefiText size:12 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  [box addSubview:caption];
  NSScrollView *scroll = [NSScrollView new];
  scroll.drawsBackground = NO;
  scroll.hasVerticalScroller = YES;
  scroll.identifier = @"list";
  table = [NSTableView new];
  table.style = NSTableViewStylePlain;
  table.headerView = nil;
  table.backgroundColor = NSColor.clearColor;
  table.rowHeight = 34;
  [table addTableColumn:[NSTableColumn new]];
  table.dataSource = self;
  table.delegate = self;
  [table registerForDraggedTypes:@[ROW_DRAG]];
  scroll.documentView = table;
  empty = [DefiText size:13 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  empty.text = defi_say(@"Automatic");
  add = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
  add.bordered = NO;
  add.imagePosition = NSImageOnly;
  [(NSPopUpButtonCell *)add.cell setArrowPosition:NSPopUpNoArrow];
  add.accessibilityLabel = defi_say(@"Add display");
  add.toolTip = defi_say(@"Add a display");
  __weak DefiDisplays *weak = self;
  remove = [DefiPlain symbol:@"minus" size:13 color:nil press:^{ [weak removeSelected]; }];
  remove.accessibilityLabel = defi_say(@"Remove display");
  remove.toolTip = defi_say(@"Remove the selected display");
  NSBox *frame = [NSBox new];
  frame.boxType = NSBoxCustom;
  frame.cornerRadius = 6;
  frame.borderColor = NSColor.separatorColor;
  frame.fillColor = NSColor.textBackgroundColor;
  frame.contentViewMargins = NSZeroSize;
  frame.identifier = @"frame";
  NSBox *line = [NSBox new], *split = [NSBox new];
  line.boxType = split.boxType = NSBoxSeparator;
  line.identifier = @"line"; split.identifier = @"split";
  for (NSView *view in @[frame, scroll, line, split, empty, add, remove]) [box addSubview:view];
  selected = nil;
  [self fill];
  defi_popover(box, button, NSRectEdgeMinY);
}
- (void)fill {
  caption.text = defi_text_of(list, @"caption");
  CGSize size = [caption within:328];
  [caption put:16 y:40 size:CGSizeMake(328, size.height)];
  CGFloat y = 48 + size.height;
  for (NSView *view in box.subviews) {
    if ([view.identifier isEqual:@"frame"]) view.frame = CGRectMake(16, y, 328, 160);
    if ([view.identifier isEqual:@"list"]) view.frame = CGRectMake(17, y + 1, 326, 134);
    if ([view.identifier isEqual:@"line"]) view.frame = CGRectMake(17, y + 135, 326, 1);
    if ([view.identifier isEqual:@"split"]) view.frame = CGRectMake(44, y + 141, 1, 14);
  }
  add.frame = CGRectMake(20, y + 138, 24, 20);
  remove.frame = CGRectMake(45, y + 138, 24, 20);
  CGSize none = [empty within:300];
  [empty put:180 - none.width / 2 y:y + 68 - none.height / 2 size:none];
  empty.hidden = self.rows.count > 0;
  [box setFrameSize:CGSizeMake(360, y + 176)];
  if (popover.contentViewController.view == box) popover.contentSize = box.frame.size;

  NSMenu *menu = choicesMenu(list[@"add"], self, @selector(added:));
  if (!menu.numberOfItems) [menu addItemWithTitle:defi_say(@"Every connected display is listed") action:NULL keyEquivalent:@""].enabled = NO;
  [menu addItem:NSMenuItem.separatorItem];
  NSMenu *positions = [NSMenu new];
  for (int i = 1; i <= (int)defi_number_of(list, @"positions"); i++) {
    NSString *number = [NSString stringWithFormat:@"%d", i];
    NSMenuItem *item = [positions addItemWithTitle:defi_say_with(@"Position %lld", @[number]) action:@selector(positioned:) keyEquivalent:@""];
    item.target = self;
    item.representedObject = number;
  }
  [menu addItemWithTitle:defi_say(@"Display Position") action:NULL keyEquivalent:@""].submenu = positions;
  NSMenuItem *face = [NSMenuItem new];
  face.title = @"";
  face.image = defi_symbol(@"plus", 13, NSFontWeightRegular);
  [menu insertItem:face atIndex:0];
  add.menu = menu;

  NSString *keep = selected;
  [table reloadData];
  NSUInteger at = [self.rows indexOfObjectPassingTest:^BOOL(NSDictionary *row, NSUInteger i, BOOL *stop) { return [defi_text_of(row, @"id") isEqual:keep]; }];
  if (keep && at != NSNotFound) [table selectRowIndexes:[NSIndexSet indexSetWithIndex:at] byExtendingSelection:NO];
  remove.enabled = table.selectedRow >= 0;
}
- (void)added:(NSMenuItem *)item { selected = item.representedObject; [self edit:@"add" value:selected]; }
- (void)positioned:(NSMenuItem *)item { selected = @"position"; [self edit:@"position" value:item.representedObject]; }
- (void)removeSelected {
  NSInteger row = table.selectedRow;
  if (row < 0) return;
  NSString *id = defi_text_of(self.rows[row], @"id");
  selected = nil;
  if ([id isEqual:@"position"]) [self edit:@"position" value:@""];
  else [self edit:@"remove" value:id];
}
- (void)deleteBackward:(id)sender { [self removeSelected]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)view { return self.rows.count; }
- (void)tableViewSelectionDidChange:(NSNotification *)note {
  remove.enabled = table.selectedRow >= 0;
  if (table.selectedRow >= 0) selected = defi_text_of(self.rows[table.selectedRow], @"id");
}
- (NSView *)tableView:(NSTableView *)view viewForTableColumn:(NSTableColumn *)column row:(NSInteger)at {
  NSDictionary *row = self.rows[at];
  BOOL placed = [defi_text_of(row, @"id") isEqual:@"position"], offset = [defi_text_of(self.rows[0], @"id") isEqual:@"position"];
  NSTableCellView *cell = [[NSTableCellView alloc] initWithFrame:CGRectMake(0, 0, 320, 34)];
  void (^image)(NSString *, CGFloat, NSColor *) = ^(NSString *symbol, CGFloat x, NSColor *color) {
    NSImageView *view = [NSImageView imageViewWithImage:defi_symbol(symbol, 13, NSFontWeightRegular)];
    view.contentTintColor = color;
    view.frame = CGRectMake(x, 7, 20, 20);
    view.accessibilityElement = NO;
    if ([symbol isEqual:@"line.3.horizontal"]) view.toolTip = defi_say(@"Drag to reorder");
    [cell addSubview:view];
  };
  if (!placed) image(@"line.3.horizontal", 0, NSColor.tertiaryLabelColor);
  DefiText *number = [DefiText size:12 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  number.text = placed ? @"" : [NSString stringWithFormat:@"%ld", (long)at + (offset ? 0 : 1)];
  number.alignment = NSTextAlignmentRight;
  [number put:24 y:10 size:CGSizeMake(12, 15)];
  [cell addSubview:number];
  image(defi_text_of(row, @"symbol"), 44, [row[@"active"] boolValue] ? NSColor.controlAccentColor : NSColor.secondaryLabelColor);
  DefiText *title = [DefiText size:13 weight:NSFontWeightRegular color:nil], *subtitle = [DefiText size:10 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  title.text = defi_text_of(row, @"title"); subtitle.text = defi_text_of(row, @"subtitle");
  title.maximumNumberOfLines = subtitle.maximumNumberOfLines = 1;
  title.lineBreakMode = NSLineBreakByTruncatingMiddle;
  [title put:72 y:15 size:CGSizeMake(236, 16)];
  [subtitle put:72 y:2 size:CGSizeMake(236, 13)];
  [cell addSubview:title];
  [cell addSubview:subtitle];
  cell.accessibilityElement = YES;
  cell.accessibilityRole = NSAccessibilityStaticTextRole;
  cell.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", title.text, subtitle.text];
  if (!placed) {
    __weak DefiDisplays *weak = self;
    NSString *id = defi_text_of(row, @"id");
    cell.accessibilityCustomActions = @[
      [[NSAccessibilityCustomAction alloc] initWithName:defi_say(@"Move earlier") handler:^BOOL{ [weak edit:@"earlier" value:id]; return YES; }],
      [[NSAccessibilityCustomAction alloc] initWithName:defi_say(@"Move later") handler:^BOOL{ [weak edit:@"later" value:id]; return YES; }]];
  }
  return cell;
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)view pasteboardWriterForRow:(NSInteger)row {
  if ([defi_text_of(self.rows[row], @"id") isEqual:@"position"]) return nil;
  NSPasteboardItem *item = [NSPasteboardItem new];
  [item setString:defi_text_of(self.rows[row], @"id") forType:ROW_DRAG];
  return item;
}
- (NSDragOperation)tableView:(NSTableView *)view validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
  return info.draggingSource == view && operation == NSTableViewDropAbove ? NSDragOperationMove : NSDragOperationNone;
}
- (BOOL)tableView:(NSTableView *)view acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)to dropOperation:(NSTableViewDropOperation)operation {
  NSString *moved = [info.draggingPasteboard stringForType:ROW_DRAG];
  NSMutableArray *order = [NSMutableArray new];
  for (NSUInteger i = 0; i <= self.rows.count; i++) {
    if ((NSInteger)i == to) [order addObject:moved];
    if (i == self.rows.count) break;
    NSString *id = defi_text_of(self.rows[i], @"id");
    if (![id isEqual:moved] && ![id isEqual:@"position"]) [order addObject:id];
  }
  [self edit:@"order" value:[order componentsJoinedByString:@","]];
  return YES;
}
- (CGSize)want:(CGFloat)room { CGSize s = button.intrinsicContentSize; return CGSizeMake(MIN(s.width, room), s.height); }
- (CGFloat)fit:(CGFloat)width { button.frame = [button frameForAlignmentRect:CGRectMake(0, 0, width, self.frame.size.height)]; return 0; }
@end

@implementation DefiControl
- (CGSize)want:(CGFloat)room { return CGSizeZero; }
- (BOOL)stretches { return NO; }
@end

static DefiControl *controlFor(NSDictionary *data) {
  NSString *kind = defi_text_of(data, @"kind");
  NSDictionary *own = @{@"popup": DefiPopup.class, @"number": DefiNumber.class, @"field": DefiTextInput.class, @"search": DefiTextInput.class,
    @"position": DefiPosition.class, @"symbol": DefiSymbolPicker.class, @"name": DefiName.class, @"displays": DefiDisplays.class};
  Class class = own[kind];
  return class ? [class new] : [[DefiSimple alloc] initWithKind:kind style:defi_text_of(data, @"style")];
}

/// Controls side by side, kept while their kinds stay the same.
@implementation DefiStrip { NSString *shape; }
- (void)take:(NSArray<NSDictionary *> *)data in:(NSView *)parent named:(NSString *)title help:(NSString *)help {
  NSMutableString *next = [NSMutableString new];
  for (NSDictionary *d in data) [next appendFormat:@"%@.%@.%@ ", defi_text_of(d, @"kind"), defi_text_of(d, @"style"), defi_text_of(d, @"subject")];
  if (![next isEqual:shape]) {
    shape = next;
    for (NSView *view in items) [view removeFromSuperview];
    NSMutableArray *made = [NSMutableArray new];
    for (NSDictionary *d in data) {
      DefiControl *control = controlFor(d);
      [parent addSubview:control];
      [made addObject:control];
    }
    items = made;
  }
  for (NSUInteger i = 0; i < items.count; i++) {
    NSDictionary *d = data[i];
    if (!defi_text_of(d, @"label").length && title.length && [@[@"switch", @"popup", @"number", @"segmented", @"color", @"field"] containsObject:defi_text_of(d, @"kind")]) {
      NSMutableDictionary *named = [d mutableCopy];
      named[@"label"] = title;
      d = named;
    }
    items[i].data = d;
    items[i].toolTip = defi_text_of(d, @"help").length ? defi_text_of(d, @"help") : nil;
  }
}
/// Buttons that toggle parts of one value stand closer together.
- (CGFloat)gapAfter:(NSUInteger)i {
  if (i + 1 >= items.count) return 0;
  return [defi_text_of(items[i].data, @"kind") isEqual:@"toggle"] && [defi_text_of(items[i + 1].data, @"kind") isEqual:@"toggle"] ? 4 : gap;
}
- (CGFloat)gaps { CGFloat total = 0; for (NSUInteger i = 0; i < items.count; i++) total += [self gapAfter:i]; return total; }
- (CGFloat)width:(CGFloat)room {
  CGFloat total = self.gaps;
  for (DefiControl *c in items) total += [c want:room].width;
  return total;
}
- (BOOL)stretches { for (DefiControl *c in items) if (c.stretches) return YES; return NO; }
- (CGFloat)height:(CGFloat)room { CGFloat most = 0; for (DefiControl *c in items) most = MAX(most, [c want:room].height); return most; }
- (void)put:(CGFloat)x middle:(CGFloat)middle width:(CGFloat)width {
  CGFloat others = 0;
  for (DefiControl *c in items) if (!c.stretches) others += [c want:width].width;
  CGFloat spare = width - others - self.gaps;
  for (NSUInteger i = 0; i < items.count; i++) {
    DefiControl *c = items[i];
    CGSize size = [c want:c.stretches ? spare : width];
    c.frame = CGRectMake(round(x * 2) / 2, round((middle - size.height / 2) * 2) / 2, size.width, size.height);
    [c fit:size.width];
    x += size.width + [self gapAfter:i];
  }
}
@end

#pragma mark Rows

static const CGFloat SIDE = 12, PAD = 8, LEAST = 26;

/// A title with its captions on the left, controls on the right. A row with an edit is one button.
@interface DefiRow : DefiPart {
 @public
  DefiStrip *strip;
  DefiText *title;
  NSMutableArray<DefiText *> *lines;
  NSView *icon;
  DefiPlain *info;
  NSImageView *chevron;
}
- (NSString *)style;
@end

static NSImage *brand(NSString *name) {
  NSString *svg = [name isEqual:@"github"]
    ? @"<svg viewBox=\"0 0 1024 1024\" xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" fill=\"none\"><path fill=\"#1b1f23\" fill-rule=\"evenodd\" d=\"M512 0C229.12 0 0 229.12 0 512c0 226.56 146.56 417.92 350.08 485.76 25.6 4.48 35.2-10.88 35.2-24.32 0-12.16-.64-52.48-.64-95.36-128.64 23.68-161.92-31.36-172.16-60.16-5.76-14.72-30.72-60.16-52.48-72.32-17.92-9.6-43.52-33.28-.64-33.92 40.32-.64 69.12 37.12 78.72 52.48 46.08 77.44 119.68 55.68 149.12 42.24 4.48-33.28 17.92-55.68 32.64-68.48-113.92-12.8-232.96-56.96-232.96-252.8 0-55.68 19.84-101.76 52.48-137.6-5.12-12.8-23.04-65.28 5.12-135.68 0 0 42.88-13.44 140.8 52.48 40.96-11.52 84.48-17.28 128-17.28s87.04 5.76 128 17.28c97.92-66.56 140.8-52.48 140.8-52.48 28.16 70.4 10.24 122.88 5.12 135.68 32.64 35.84 52.48 81.28 52.48 137.6 0 196.48-119.68 240-233.6 252.8 18.56 16 34.56 46.72 34.56 94.72 0 68.48-.64 123.52-.64 140.8 0 13.44 9.6 29.44 35.2 24.32C877.44 929.92 1024 737.92 1024 512 1024 229.12 794.88 0 512 0\" clip-rule=\"evenodd\"/></svg>"
    : @"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1200\" height=\"1227\" fill=\"none\" viewBox=\"0 0 1200 1227\"><path fill=\"#000\" d=\"M714.163 519.284 1160.89 0h-105.86L667.137 450.887 357.328 0H0l468.492 681.821L0 1226.37h105.866l409.625-476.152 327.181 476.152H1200L714.137 519.284h.026ZM569.165 687.828l-47.468-67.894-377.686-540.24h162.604l304.797 435.991 47.468 67.894 396.2 566.721H892.476L569.165 687.854v-.026Z\"/></svg>";
  NSImage *image = [[NSImage alloc] initWithData:[svg dataUsingEncoding:NSUTF8StringEncoding]];
  image.template = YES;
  return image;
}

@implementation DefiRow { BOOL down; NSTrackingArea *hover; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  strip = [DefiStrip new];
  strip->gap = 8;
  lines = [NSMutableArray new];
  return self;
}
- (NSString *)style { return defi_text_of(self.data, @"style"); }
- (BOOL)is:(NSString *)style { return [self.style isEqual:style]; }
- (NSString *)edit { return defi_text_of(self.data, @"edit"); }
/// The add row of a menu opens it from anywhere on the row.
- (BOOL)addsFromMenu { return [self is:@"add"] && [self.data[@"controls"] count]; }
- (BOOL)isButton { return self.edit.length || self.addsFromMenu; }

- (void)show {
  NSDictionary *d = self.data;
  NSString *text = defi_text_of(d, @"title"), *about = defi_text_of(d, @"info");
  BOOL small = [self is:@"note"] || [self is:@"warning"], add = [self is:@"add"], medium = add || [self is:@"medium"];
  if (!title) {
    NSColor *color = [self is:@"note"] || [self is:@"faint"] || [self is:@"advanced"] ? NSColor.secondaryLabelColor : add ? NSColor.controlAccentColor : nil;
    title = [DefiText size:small ? 10 : 13 weight:[self is:@"support"] ? NSFontWeightBold : medium ? NSFontWeightMedium : NSFontWeightRegular color:color];
    [self addSubview:title];
  }
  title.text = text;
  if (about.length && !info) {
    __weak DefiRow *weak = self;
    info = [DefiPlain symbol:@"info.circle" size:13 color:NSColor.secondaryLabelColor press:^{
      DefiRow *row = weak;
      if (row) showInfo(defi_text_of(row.data, @"info"), defi_text_of(row.data, @"note"), row->info);
    }];
    [self addSubview:info];
  }
  info.hidden = !about.length;
  info.accessibilityLabel = text.length ? defi_say_with(@"About %@", @[text]) : defi_say(@"More information");

  NSArray<NSString *> *captions = d[@"lines"] ?: @[];
  while (lines.count > captions.count) { [lines.lastObject removeFromSuperview]; [lines removeLastObject]; }
  while (lines.count < captions.count) {
    DefiText *line = [DefiText size:[self is:@"support"] ? 13 : 10 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
    if ([defi_text_of(d, @"icon") hasPrefix:@"file:"]) {
      line.selectable = YES;
      if (!lines.count) { line.maximumNumberOfLines = 1; line.lineBreakMode = NSLineBreakByTruncatingMiddle; }
    }
    [lines addObject:line];
    [self addSubview:line];
  }
  for (NSUInteger i = 0; i < captions.count; i++) lines[i].text = captions[i];

  [self showIcon:defi_text_of(d, @"icon")];
  NSString *first = defi_text_of([d[@"controls"] firstObject], @"kind");
  strip->gap = [self is:@"link"] || [self is:@"app"] ? 12 : [self is:@"medium"] ? 10 : [first isEqual:@"text"] && [defi_text_of([d[@"controls"] lastObject], @"kind") isEqual:@"switch"] ? 32 : 8;
  [strip take:self.addsFromMenu ? @[] : d[@"controls"] ?: @[] in:self named:text help:defi_text_of(d, @"help")];
  BOOL opens = [self is:@"open"] || [self is:@"advanced"] || [self is:@"disclosure"] || (add && !self.addsFromMenu);
  if (opens && !chevron) {
    chevron = [NSImageView imageViewWithImage:defi_symbol(@"chevron.forward", 10, NSFontWeightSemibold)];
    chevron.contentTintColor = NSColor.tertiaryLabelColor;
    chevron.accessibilityElement = NO;
    chevron.wantsLayer = YES;
    [self addSubview:chevron];
  }
  if ([self is:@"advanced"] || [self is:@"disclosure"])
    chevron.image = defi_symbol([d[@"data"] boolValue] ? @"chevron.down" : @"chevron.forward", 10, NSFontWeightSemibold);

  NSArray<NSDictionary *> *menu = d[@"menu"] ?: @[];
  NSMenu *shown = menu.count ? [NSMenu new] : nil;
  shown.autoenablesItems = NO;
  NSMutableArray *actions = [NSMutableArray new];
  for (NSDictionary *entry in menu) {
    NSMenuItem *item = [shown addItemWithTitle:defi_text_of(entry, @"title") action:@selector(picked:) keyEquivalent:@""];
    item.target = self;
    item.representedObject = entry;
    item.enabled = !entry[@"off"];
    if (item.enabled) [actions addObject:[[NSAccessibilityCustomAction alloc] initWithName:item.title handler:^BOOL{
      defi_settings_edit(defi_text_of(entry, @"edit"), defi_text_of(entry, @"subject"), @"");
      return YES;
    }]];
  }
  // A workspace moves by dragging; its menu is for VoiceOver.
  self.menu = [self is:@"workspace"] ? nil : shown;
  self.accessibilityCustomActions = actions.count ? actions : nil;
  self.toolTip = defi_text_of(d, @"help").length ? defi_text_of(d, @"help") : nil;
  self.accessibilityElement = self.isButton;
  self.accessibilityRole = self.isButton ? NSAccessibilityButtonRole : actions.count ? NSAccessibilityGroupRole : nil;
  self.accessibilityLabel = defi_text_of(d, @"label").length && self.isButton ? defi_text_of(d, @"label") : text;
  if (actions.count && !self.isButton) self.accessibilityElement = YES;
}

- (void)showIcon:(NSString *)name {
  NSString *kind = [self is:@"add"] ? @"plus" : [self is:@"warning"] ? @"warning" : [self is:@"workspace"] ? @"handle" : name;
  if ([icon.identifier isEqual:kind]) return;
  [icon removeFromSuperview];
  icon = nil;
  if (!kind.length) return;
  NSImageView *view = [NSImageView new];
  view.accessibilityElement = NO;
  view.imageScaling = NSImageScaleProportionallyUpOrDown;
  if ([kind isEqual:@"plus"]) {
    view.image = [defi_symbol(@"plus.circle.fill", 17, NSFontWeightRegular) imageWithSymbolConfiguration:
      [[NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightRegular] configurationByApplyingConfiguration:
        [NSImageSymbolConfiguration configurationWithHierarchicalColor:NSColor.controlAccentColor]]];
  } else if ([kind isEqual:@"warning"]) {
    view.image = defi_symbol(@"exclamationmark.triangle", 10, NSFontWeightRegular);
  } else if ([kind isEqual:@"handle"]) {
    view.image = defi_symbol(@"line.3.horizontal", 13, NSFontWeightRegular);
    view.contentTintColor = NSColor.tertiaryLabelColor;
    view.toolTip = defi_say(@"Drag to reorder");
  } else if ([kind hasPrefix:@"file:"] || [kind hasPrefix:@"app:"]) {
    view.image = [NSWorkspace.sharedWorkspace iconForFile:[kind substringFromIndex:[kind rangeOfString:@":"].location + 1]];
  } else if ([kind hasPrefix:@"brand:"]) {
    view.image = brand([kind substringFromIndex:6]);
  } else {
    view.image = defi_symbol(kind, [self is:@"app"] ? 23 : [self is:@"support"] ? 17 : 13, NSFontWeightRegular);
    if ([self is:@"app"]) view.contentTintColor = NSColor.secondaryLabelColor;
  }
  if ([self is:@"link"]) view.contentTintColor = NSColor.labelColor;
  icon = view;
  if ([self is:@"support"]) {
    view.contentTintColor = NSColor.systemPinkColor;
    view.wantsLayer = YES;
    view.layer.cornerRadius = 10;
    view.layer.backgroundColor = [NSColor.systemPinkColor colorWithAlphaComponent:0.15].CGColor;
    view.imageScaling = NSImageScaleNone;
  }
  if ([self is:@"app"]) {
    view.accessibilityElement = YES;
    view.accessibilityLabel = defi_text_of(self.data, @"label");
  }
  icon.identifier = kind;
  [self addSubview:icon];
}

- (CGSize)iconSize {
  if (!icon) return CGSizeZero;
  if ([self is:@"support"]) return CGSizeMake(40, 40);
  if ([self is:@"app"]) return CGSizeMake(28, 28);
  if ([self is:@"link"]) return [icon.identifier hasPrefix:@"brand:"] ? CGSizeMake(15, 15) : CGSizeMake(20, 16);
  if ([icon.identifier hasPrefix:@"file:"]) return CGSizeMake(32, 32);
  return [(NSImageView *)icon image].size;
}

- (CGFloat)fit:(CGFloat)width {
  NSString *style = self.style;
  CGFloat right = width - SIDE, x = SIDE;
  if ([style isEqual:@"note"]) {
    CGSize size = [title within:right - x];
    [title put:x y:-4 size:size];
    return size.height + 4;
  }
  CGFloat extra = [style isEqual:@"app"] || [style isEqual:@"support"] ? 4 : 0;
  CGSize glyph = self.iconSize;
  CGFloat column = [style isEqual:@"link"] ? 20 : [defi_text_of(self.data, @"id") isEqual:@"addAppRule"] ? 28 : glyph.width;
  CGFloat gap = [style isEqual:@"app"] || [style isEqual:@"link"] || [style isEqual:@"support"] ? 12 : [style isEqual:@"warning"] ? 5 : [style isEqual:@"workspace"] ? 8 : 10;
  CGFloat start = icon ? x + column + gap : x;
  CGFloat middle, height;
  if ([style isEqual:@"buttons"]) {
    // Buttons lead, then what explains the last of them.
    height = MAX(LEAST, [strip height:right - x]);
    middle = PAD + height / 2;
    CGFloat room = right - x - 22;
    [strip put:x middle:middle width:MIN([strip width:room], room)];
    CGFloat at = x;
    for (DefiControl *c in strip->items) {
      if ([defi_text_of(c.data, @"kind") isEqual:@"text"]) { at += 22; [c setFrameOrigin:CGPointMake(at, c.frame.origin.y)]; }
      at = CGRectGetMaxX(c.frame) + 6;
      if (![defi_text_of(c.data, @"kind") isEqual:@"text"]) info.frame = CGRectMake(at, middle - 8, 16, 16);
    }
    title.frame = CGRectZero;
    return height + 2 * PAD;
  }
  CGFloat closes = chevron ? 8 + ceil(chevron.image.size.width) : 0, asks = info && !info.hidden ? 20 : 0;
  CGFloat room = right - start - closes;
  CGFloat controls;
  if (strip.stretches) {
    CGFloat name = title.text.length ? MIN([title within:room / 2].width + asks + SIDE, room) : 0;
    controls = room - name;
  } else controls = strip->items.count ? MIN([strip width:room - 40], room - 40) : 0;
  CGFloat words = MAX(room - controls - (controls ? 8 : 0), 40);
  CGSize head = title.text.length ? [title within:words - asks] : CGSizeZero;
  CGFloat between = [style isEqual:@"app"] ? 3 : icon && [icon.identifier hasPrefix:@"file:"] ? 1 : 2;
  CGFloat tall = head.height;
  NSMutableArray<NSValue *> *sizes = [NSMutableArray new];
  for (DefiText *line in lines) {
    CGSize size = [line within:words];
    [sizes addObject:[NSValue valueWithSize:size]];
    tall += between + size.height;
  }
  height = MAX(MAX(LEAST, tall), MAX([strip height:room], glyph.height));
  middle = PAD + extra + height / 2;
  CGFloat y = middle - tall / 2;
  [title put:start y:y size:head];
  if (asks) info.frame = CGRectMake(start + head.width + 4, y + head.height / 2 - 8, 16, 16);
  y += head.height;
  for (NSUInteger i = 0; i < lines.count; i++) {
    CGSize size = sizes[i].sizeValue;
    [lines[i] put:start y:y + between size:size];
    y += between + size.height;
  }
  // A warning's picture stands on its first line.
  CGFloat glyphMiddle = [style isEqual:@"warning"] ? middle - tall / 2 + 6.5 : middle;
  icon.frame = CGRectMake(x + (column - glyph.width) / 2, glyphMiddle - glyph.height / 2, glyph.width, glyph.height);
  if (chevron) {
    CGSize s = chevron.image.size;
    chevron.frame = CGRectMake(right - 8 + (8 - s.width) / 2 - 1, middle - s.height / 2, s.width, s.height);
  }
  if (controls) [strip put:right - closes - controls middle:middle width:controls];
  return height + 2 * (PAD + extra);
}

#pragma mark A row as a button

- (void)press {
  if (self.addsFromMenu) {
    NSDictionary *control = [self.data[@"controls"] firstObject];
    [choicesMenu(control[@"choices"], self, @selector(added:)) popUpMenuPositioningItem:nil atLocation:CGPointMake(SIDE, self.bounds.size.height) inView:self];
    return;
  }
  defi_settings_edit(self.edit, defi_text_of(self.data, @"subject"), @"");
}
- (void)added:(NSMenuItem *)item {
  NSDictionary *control = [self.data[@"controls"] firstObject];
  defi_settings_edit(defi_text_of(control, @"edit"), defi_text_of(control, @"subject"), item.representedObject);
}
- (void)picked:(NSMenuItem *)item { defi_settings_edit(defi_text_of(item.representedObject, @"edit"), defi_text_of(item.representedObject, @"subject"), @""); }
- (void)setDown:(BOOL)on {
  down = on;
  if (![self is:@"link"]) self.alphaValue = on ? 0.55 : 1;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return self.isButton; }
- (NSView *)hitTest:(NSPoint)point {
  NSView *hit = [super hitTest:point];
  return self.isButton && ([hit isKindOfClass:DefiText.class] || [hit isKindOfClass:NSImageView.class] || [hit isKindOfClass:DefiControl.class]) ? self : hit;
}
- (void)mouseDown:(NSEvent *)event {
  if (self.isButton) self.down = YES; else [super mouseDown:event];
}
- (void)mouseDragged:(NSEvent *)event {
  if (self.isButton) self.down = [self mouse:[self convertPoint:event.locationInWindow fromView:nil] inRect:self.bounds]; else [super mouseDragged:event];
}
- (void)mouseUp:(NSEvent *)event {
  if (!self.isButton) return [super mouseUp:event];
  if (down) { self.down = NO; [self press]; }
}
- (BOOL)canBecomeKeyView { return self.isButton && NSApp.fullKeyboardAccessEnabled && !self.isHiddenOrHasHiddenAncestor; }
- (BOOL)acceptsFirstResponder { return self.isButton && NSApp.fullKeyboardAccessEnabled; }
- (void)keyDown:(NSEvent *)event {
  if (self.isButton && ([event.charactersIgnoringModifiers isEqual:@" "] || event.keyCode == 36)) return [self press];
  [super keyDown:event];
}
- (NSRect)focusRingMaskBounds { return CGRectInset(self.bounds, 4, 4); }
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithRoundedRect:self.focusRingMaskBounds xRadius:6 yRadius:6] fill]; }
- (BOOL)accessibilityPerformPress { if (!self.isButton) return NO; [self press]; return YES; }

- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  if (hover) { [self removeTrackingArea:hover]; hover = nil; }
  if (!defi_text_of(self.data, @"demo").length) return;
  hover = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
  [self addTrackingArea:hover];
}
- (void)mouseEntered:(NSEvent *)event {
  for (id<DefiPlays> view in self.superview.subviews) if ([(id)view conformsToProtocol:@protocol(DefiPlays)]) [view play:defi_text_of(self.data, @"demo")];
}
@end

#pragma mark Rows of their own

/// The two permissions, side by side.
@interface DefiTiles : DefiPart @end
@implementation DefiTiles
- (void)show {
  for (NSView *view in self.subviews.copy) [view removeFromSuperview];
  for (NSDictionary *tile in self.data[@"data"]) {
    BOOL granted = [tile[@"granted"] boolValue];
    NSBox *box = [NSBox new];
    box.boxType = NSBoxCustom;
    box.borderWidth = 0;
    box.cornerRadius = 10;
    box.contentViewMargins = NSZeroSize;
    box.fillColor = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
      BOOL dark = [[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
      return [NSColor colorWithGenericGamma22White:dark ? 1 : 0 alpha:dark ? 0.1 : 0.05];
    }];
    box.contentView = [DefiFlipped new];
    NSImageView *image = [NSImageView imageViewWithImage:defi_symbol(defi_text_of(tile, @"symbol"), 17, NSFontWeightRegular)];
    image.contentTintColor = granted ? NSColor.systemGreenColor : NSColor.systemOrangeColor;
    image.accessibilityElement = NO;
    DefiText *title = [DefiText size:13 weight:NSFontWeightMedium color:nil], *purpose = [DefiText size:10 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
    title.text = defi_text_of(tile, @"title"); purpose.text = defi_text_of(tile, @"purpose");
    NSView *end;
    if (granted) {
      NSImageView *check = [NSImageView imageViewWithImage:defi_symbol(@"checkmark.circle.fill", 15, NSFontWeightRegular)];
      check.contentTintColor = NSColor.systemGreenColor;
      check.accessibilityLabel = defi_say(@"Granted");
      end = check;
    } else {
      NSString *url = defi_text_of(tile, @"url");
      DefiButton *button = [DefiButton title:defi_text_of(tile, @"button") press:^{ defi_settings_edit(@"url", url, @""); }];
      button.controlSize = NSControlSizeSmall;
      button.font = defi_system_font(NSFont.smallSystemFontSize, NSFontWeightRegular);
      button.bezelColor = NSColor.controlAccentColor;
      button.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", title.text, button.title];
      end = button;
    }
    for (NSView *view in @[image, title, purpose, end]) [box.contentView addSubview:view];
    [self addSubview:box];
  }
}
- (CGFloat)fit:(CGFloat)width {
  NSArray<NSBox *> *boxes = self.subviews;
  if (!boxes.count) return 0;
  CGFloat each = (width - 2 * SIDE - 10 * (boxes.count - 1)) / boxes.count, most = LEAST;
  CGFloat heights[8] = {0};
  for (NSUInteger pass = 0; pass < 2; pass++) for (NSUInteger i = 0; i < MIN(boxes.count, 8); i++) {
    NSArray<NSView *> *parts = boxes[i].contentView.subviews;
    DefiText *title = (DefiText *)parts[1], *purpose = (DefiText *)parts[2];
    CGSize end = parts[3].intrinsicContentSize;
    CGFloat room = each - 20 - 30 - 10 - 10 - 6 - 10 - end.width;
    CGSize a = [title within:room], b = [purpose within:room];
    CGFloat tall = a.height + 1 + b.height;
    if (pass == 0) { heights[i] = tall + 20; most = MAX(most, heights[i]); continue; }
    boxes[i].frame = CGRectMake(SIDE + i * (each + 10), PAD + (most - heights[i]) / 2, each, heights[i]);
    boxes[i].contentView.frame = boxes[i].bounds;
    CGFloat middle = heights[i] / 2;
    CGSize glyph = parts[0].intrinsicContentSize;
    parts[0].frame = [parts[0] frameForAlignmentRect:CGRectMake(10 + (30 - glyph.width) / 2, middle - glyph.height / 2, glyph.width, glyph.height)];
    [title put:50 y:10 size:a];
    [purpose put:50 y:11 + a.height size:b];
    parts[3].frame = [parts[3] frameForAlignmentRect:CGRectMake(each - 10 - end.width, middle - end.height / 2, end.width, end.height)];
  }
  return most + 2 * PAD;
}
@end

/// One preset; a click edits it.
@interface DefiChip : DefiFlipped @end
@interface DefiChips : DefiPart
- (void)edit:(NSUInteger)index from:(NSView *)chip;
- (void)hover:(NSInteger)index;
@end
@implementation DefiChip {
 @public
  DefiText *label;
  NSUInteger index;
  BOOL lit;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.wantsLayer = YES;
  label = [DefiText size:13 weight:NSFontWeightMedium color:nil];
  label.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
  label.accessibilityElement = NO;
  [self addSubview:label];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityButtonRole;
  self.accessibilityHelp = defi_say(@"Edit");
  return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
  self.layer.cornerRadius = self.bounds.size.height / 2;
  self.layer.backgroundColor = lit ? [NSColor.controlAccentColor colorWithAlphaComponent:0.25].CGColor : [NSColor.labelColor colorWithAlphaComponent:0.1].CGColor;
}
- (NSView *)hitTest:(NSPoint)point { return [super hitTest:point] ? self : nil; }
- (void)press { [(DefiChips *)self.superview edit:index from:self]; }
- (void)mouseDown:(NSEvent *)event {}
- (void)mouseUp:(NSEvent *)event { if ([self mouse:[self convertPoint:event.locationInWindow fromView:nil] inRect:self.bounds]) [self press]; }
- (void)light:(BOOL)on { lit = on; self.needsDisplay = YES; [(DefiChips *)self.superview hover:on ? (NSInteger)index : -1]; }
- (void)mouseEntered:(NSEvent *)event { [self light:YES]; }
- (void)mouseExited:(NSEvent *)event { [self light:NO]; }
- (BOOL)acceptsFirstResponder { return NSApp.fullKeyboardAccessEnabled; }
- (void)keyDown:(NSEvent *)event { if ([event.charactersIgnoringModifiers isEqual:@" "]) [self press]; else [super keyDown:event]; }
- (NSRect)focusRingMaskBounds { return self.bounds; }
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:self.bounds.size.height / 2 yRadius:self.bounds.size.height / 2] fill]; }
- (BOOL)accessibilityPerformPress { [self press]; return YES; }
@end

@implementation DefiChips { NSMutableArray<DefiChip *> *chips; NSSlider *slider; DefiField *field; NSUInteger open; BOOL removed; }
- (NSArray<NSNumber *> *)values { return self.data[@"data"][@"values"]; }
- (NSString *)subject { return defi_text_of(self.data[@"data"], @"subject"); }
- (BOOL)isHeight { return [self.subject hasPrefix:@"height"]; }
- (void)show {
  chips = chips ?: [NSMutableArray new];
  while (chips.count > self.values.count) { [chips.lastObject removeFromSuperview]; [chips removeLastObject]; }
  while (chips.count < self.values.count) {
    DefiChip *chip = [DefiChip new];
    chip->index = chips.count;
    [chips addObject:chip];
    [self addSubview:chip];
  }
  for (NSUInteger i = 0; i < chips.count; i++) {
    NSString *shown = [NSString stringWithFormat:@"%d", (int)lround(self.values[i].doubleValue * 100)];
    chips[i]->label.text = [shown stringByAppendingString:@"%"];
    chips[i].accessibilityLabel = defi_say_with(@"Preset %lld, %lld percent", @[[NSString stringWithFormat:@"%lu", i + 1], shown]);
  }
  if (slider.window && open < self.values.count) {
    slider.doubleValue = self.values[open].doubleValue * 100;
    if (!editing(field)) field.stringValue = shownNumber(slider.doubleValue, 2);
  }
}
- (CGFloat)fit:(CGFloat)width {
  CGFloat x = SIDE, y = PAD;
  for (DefiChip *chip in chips) {
    CGSize size = [chip->label within:200];
    CGFloat wide = size.width + 24;
    if (x > SIDE && x + wide > width - SIDE) { x = SIDE; y += 34; }
    chip.frame = CGRectMake(x, y, wide, 26);
    [chip->label put:12 y:5 size:size];
    x += wide + 8;
  }
  return y + 26 + PAD;
}
- (void)hover:(NSInteger)index {
  for (id<DefiHolds> view in self.superview.subviews) if ([(id)view conformsToProtocol:@protocol(DefiHolds)]) [view hold:index];
}
- (void)edit:(NSUInteger)index from:(NSView *)chip {
  open = index;
  removed = NO;
  double value = self.values[index].doubleValue * 100;
  NSString *number = [NSString stringWithFormat:@"%lu", index + 1];
  DefiFlipped *box = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, 308, 14 + 16 + 10 + 24 + 10 + 24 + 14)];
  DefiText *title = [DefiText size:13 weight:NSFontWeightSemibold color:nil], *percent = [DefiText size:13 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
  title.text = defi_say_with(@"Preset %lld", @[number]);
  percent.text = @"%";
  [title put:14 y:14 size:CGSizeMake(280, 16)];
  slider = [NSSlider sliderWithValue:value minValue:5 maxValue:self.isHeight ? 95 : 100 target:self action:@selector(slid)];
  slider.accessibilityLabel = defi_say_with(self.isHeight ? @"Preset %lld height" : @"Preset %lld width", @[number]);
  slider.frame = CGRectMake(14, 40, 280 - 56 - 16 - 14, 24);
  field = [DefiField new];
  field.bezelStyle = NSTextFieldRoundedBezel;
  field.alignment = NSTextAlignmentRight;
  field.stringValue = shownNumber(value, 2);
  field.delegate = (id)self;
  field.accessibilityLabel = defi_say(self.isHeight ? @"Height" : @"Width");
  field.frame = CGRectMake(14 + 280 - 56 - 22, 40, 56, 24);
  [percent put:14 + 280 - 14 y:44 size:CGSizeMake(14, 16)];
  __weak DefiChips *weak = self;
  DefiButton *drop = [DefiButton title:defi_say(@"Remove Preset") press:^{ [weak drop]; }];
  drop.image = defi_symbol(@"trash", 13, NSFontWeightRegular);
  drop.imagePosition = NSImageLeading;
  drop.hasDestructiveAction = YES;
  drop.enabled = self.values.count > 1;
  CGSize size = drop.intrinsicContentSize;
  drop.frame = [drop frameForAlignmentRect:CGRectMake(14, 74, size.width, size.height)];
  for (NSView *view in @[title, slider, field, percent, drop]) [box addSubview:view];
  defi_popover(box, chip, NSRectEdgeMaxY);
}
- (void)send:(double)value { defi_settings_edit(@"preset", [NSString stringWithFormat:@"%@|%lu", self.subject, open], sent(value)); }
- (void)drop {
  // Closing the popover ends editing, which must not write the list from before back.
  removed = YES;
  defi_settings_edit(@"preset", [self.subject stringByAppendingString:@"|drop"], [NSString stringWithFormat:@"%lu", open]);
  defi_close_popover();
}
- (void)slid {
  slider.doubleValue = round(slider.doubleValue / 5) * 5;
  if ([shownNumber(slider.doubleValue, 2) isEqual:field.stringValue]) return;
  field.stringValue = shownNumber(slider.doubleValue, 2);
  [self touch];
  [self send:slider.doubleValue];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
  if (removed || open >= self.values.count) return;
  NSNumber *typed = typedNumber(field.stringValue);
  double value = self.values[open].doubleValue * 100;
  if (!typed || [shownNumber(typed.doubleValue, 2) isEqual:shownNumber(value, 2)]) { field.stringValue = shownNumber(value, 2); return; }
  [self touch];
  [self send:typed.doubleValue];
}
@end

#pragma mark Recorders

/// 1 while a key recorder listens, 2 while a mouse one does. The event tap reads it on its own thread.
static _Atomic int listening;
static __weak id recorder;
static id monitor;

@protocol DefiRecords
- (void)key:(uint64_t)code held:(uint64_t)flags again:(BOOL)again;
- (void)button:(uint64_t)number held:(uint64_t)flags;
- (void)answered:(BOOL)taken kept:(BOOL)kept;
- (void)stop;
@end

/// Control, Option, Shift, Command, then their left and right keys.
static NSString *heldBits(uint64_t flags) {
  static const uint64_t FLAGS[] = {NSEventModifierFlagControl, NSEventModifierFlagOption, NSEventModifierFlagShift, NSEventModifierFlagCommand,
    0x1, 0x20, 0x2, 0x8, 0x2000, 0x40, 0x4, 0x10};
  int bits = 0;
  for (int i = 0; i < 12; i++) if (flags & FLAGS[i]) bits |= 1 << i;
  return [NSString stringWithFormat:@"%d", bits];
}

uint64_t defi_settings_key(uint64_t code, uint64_t flags, uint64_t again) {
  if (!listening) return 0;
  dispatch_async(dispatch_get_main_queue(), ^{ [(id<DefiRecords>)recorder key:code held:flags again:again != 0]; });
  return 1;
}
uint64_t defi_settings_mouse(uint64_t button, uint64_t flags) {
  if (listening != 2) return 0;
  dispatch_async(dispatch_get_main_queue(), ^{ [(id<DefiRecords>)recorder button:button held:flags]; });
  return 1;
}
void defi_settings_recorded(BOOL taken, BOOL kept) { [(id<DefiRecords>)recorder answered:taken kept:kept]; }
void defi_settings_stop_recording(void) { [(id<DefiRecords>)recorder stop]; }

static void start_listening(NSView<DefiRecords> *view, int kind) {
  if (recorder != view) [(id<DefiRecords>)recorder stop];
  recorder = view;
  listening = kind;
  // RECORDS_KEYS and RECORDS_BUTTONS of `Taps.modes`: no shortcut runs meanwhile.
  defi_input_mode(16, 1);
  defi_input_mode(32, kind == 2);
  __weak NSView<DefiRecords> *weak = view;
  monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | (kind == 2 ? NSEventMaskOtherMouseDown : 0) handler:^NSEvent *(NSEvent *event) {
    NSView<DefiRecords> *own = weak;
    if (!own || event.window != own.window) return event;
    if (event.type == NSEventTypeKeyDown) [own key:event.keyCode held:event.modifierFlags again:event.isARepeat];
    else [own button:(uint64_t)event.buttonNumber held:event.modifierFlags];
    return nil;
  }];
}
static void stop_listening(NSView *view) {
  if (recorder != view) return;
  recorder = nil;
  listening = 0;
  defi_input_mode(16, 0);
  defi_input_mode(32, 0);
  if (monitor) [NSEvent removeMonitor:monitor];
  monitor = nil;
}

static const double MORPH = 0.5, BOUNCE = 0.3;

static void spring(CALayer *layer, NSString *key, id to, double duration, double bounce) {
  id from = [(layer.presentationLayer ?: layer) valueForKeyPath:key];
  [layer setValue:to forKeyPath:key];
  if (defi_still() || !from || [from isEqual:to]) return;
  CASpringAnimation *move = [[CASpringAnimation alloc] initWithPerceptualDuration:duration bounce:bounce];
  move.keyPath = key;
  move.fromValue = from;
  move.toValue = to;
  move.duration = move.settlingDuration;
  [layer addAnimation:move forKey:key];
}

/// A shortcut's capsule, which grows into "Type keys…" while it records and folds onto the new keys. Plain layers:
/// the Keyboard page shows more than a hundred.
@interface DefiPill : NSView <DefiRecords> {
 @public
  /// Its shortcut, as Blood describes it; none invites one.
  NSDictionary *slot;
  NSString *context;
}
@end
@implementation DefiPill {
  CALayer *capsule, *content, *glyph, *words;
  CAGradientLayer *sheen;
  CAShapeLayer *dashes;
  NSString *shown;
  BOOL recording, saving, changing;
  CGSize box;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.wantsLayer = YES;
  capsule = [CALayer layer];
  capsule.masksToBounds = YES;
  capsule.cornerRadius = 12;
  sheen = [CAGradientLayer layer];
  sheen.colors = @[(__bridge id)defi_rgb(0xffffff, 0.28).CGColor, (__bridge id)defi_rgb(0xffffff, 0).CGColor];
  sheen.startPoint = CGPointMake(0.5, 0); sheen.endPoint = CGPointMake(0.5, 0.5);
  sheen.opacity = 0;
  dashes = [CAShapeLayer layer];
  dashes.fillColor = nil;
  dashes.lineDashPattern = @[@3, @2];
  dashes.opacity = 0;
  content = [CALayer layer];
  glyph = [CALayer layer];
  words = [CALayer layer];
  [self.layer addSublayer:capsule];
  for (CALayer *layer in @[sheen, dashes, content]) [capsule addSublayer:layer];
  [content addSublayer:glyph];
  [content addSublayer:words];
  self.toolTip = defi_say(@"Click to record a shortcut. Escape cancels.");
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityButtonRole;
  return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isLit { return recording || saving; }
- (NSString *)label { return defi_text_of(slot, @"label"); }
- (NSString *)face { return saving ? @"\1saved" : recording ? @"\1recording" : self.label; }
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  if (!self.window) return [self stop];
  for (NSNotificationName name in @[NSWindowDidResignKeyNotification, NSWindowWillCloseNotification])
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stop) name:name object:self.window];
  [self paint:NO];
}
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; shown = nil; [self paint:NO]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; shown = nil; [self paint:NO]; }
- (void)setFrame:(NSRect)frame {
  BOOL moved = !CGSizeEqualToSize(frame.size, self.frame.size);
  [super setFrame:frame];
  if (moved) [self paint:NO];
}
- (void)take:(NSDictionary *)next {
  NSString *old = self.label;
  slot = next;
  self.accessibilityValue = recording ? defi_say(@"Recording") : defi_text_of(slot, @"spoken").length ? defi_text_of(slot, @"spoken") : self.label;
  if ([old isEqual:self.label] && shown) return;
  if (saving) {
    // "Saved" can be read for a moment before the capsule folds onto the new keys.
    __weak DefiPill *weak = self;
    defi_after(0.45, ^{ [weak saved]; });
  } else [self paint:shown != nil];
}
- (void)saved { if (!saving) return; saving = NO; [self paint:YES]; }

/// The picture of a face's text, shared by every capsule with the same keys.
+ (NSImage *)words:(NSString *)face dark:(BOOL)dark {
  static NSCache<NSString *, NSImage *> *all;
  if (!all) all = [NSCache new];
  NSString *key = [NSString stringWithFormat:@"%d%@", dark, face];
  NSImage *image = [all objectForKey:key];
  if (image) return image;
  NSMutableAttributedString *text;
  if ([face hasPrefix:@"\1"]) text = [[NSMutableAttributedString alloc] initWithString:defi_say([face isEqual:@"\1saved"] ? @"Saved" : @"Type keys…")
    attributes:@{NSFontAttributeName: defi_system_font(12, NSFontWeightSemibold), NSForegroundColorAttributeName: NSColor.whiteColor}];
  else if (!face.length) text = [[NSMutableAttributedString alloc] initWithString:defi_say(@"Add")
    attributes:@{NSFontAttributeName: defi_system_font(12, NSFontWeightRegular), NSForegroundColorAttributeName: NSColor.secondaryLabelColor}];
  else {
    text = [defi_key_label(face, 13, NSFontWeightMedium) mutableCopy];
    [text enumerateAttribute:NSFontAttributeName inRange:NSMakeRange(0, text.length) options:0 usingBlock:^(NSFont *font, NSRange range, BOOL *stop) {
      [text addAttribute:NSFontAttributeName value:[NSFont monospacedSystemFontOfSize:font.pointSize weight:NSFontWeightMedium] range:range];
    }];
  }
  CGSize size = text.size;
  image = [NSImage imageWithSize:CGSizeMake(ceil(size.width), 16) flipped:YES drawingHandler:^BOOL(NSRect rect) {
    [text drawAtPoint:CGPointMake(0, (16 - size.height) / 2)];
    return YES;
  }];
  [all setObject:image forKey:key];
  return image;
}
- (void)put:(NSString *)face {
  shown = face;
  CGFloat scale = self.window.backingScaleFactor ?: 2;
  BOOL dark = defi_dark(self);
  __block NSImage *text, *symbol;
  __block id letters, picture;
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    text = [DefiPill words:face dark:dark];
    letters = [text layerContentsForContentsScale:scale];
    if (![face hasPrefix:@"\1"]) return;
    symbol = [defi_symbol([face isEqual:@"\1saved"] ? @"checkmark" : @"keyboard", 12, NSFontWeightSemibold) imageWithSymbolConfiguration:
      [[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightSemibold] configurationByApplyingConfiguration:
        [NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]]];
    picture = [symbol layerContentsForContentsScale:scale];
  }];
  CGFloat x = symbol ? symbol.size.width + 5 : 0;
  glyph.contents = picture;
  glyph.frame = CGRectMake(0, (16 - symbol.size.height) / 2, symbol.size.width, symbol.size.height);
  words.contents = letters;
  words.contentsScale = glyph.contentsScale = scale;
  words.frame = CGRectMake(x, 0, text.size.width, 16);
  content.bounds = CGRectMake(0, 0, x + text.size.width, 16);
  [glyph removeAnimationForKey:@"pulse"];
  if ([face isEqual:@"\1recording"] && !defi_still()) {
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.toValue = @0.35;
    pulse.duration = 0.75;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [glyph addAnimation:pulse forKey:@"pulse"];
  }
}
- (void)paint:(BOOL)eases {
  if (!slot || !self.bounds.size.width) return;
  NSString *face = self.face;
  BOOL lit = self.isLit, unset = !lit && !self.label.length;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  // The capsule springs to the size of the new face at once, while the old one fades out and only then the new
  // one blooms: the two never overlap.
  CGFloat width = ceil([DefiPill words:face dark:defi_dark(self)].size.width);
  if (lit) width += 5 + ceil(defi_symbol(saving ? @"checkmark" : @"keyboard", 12, NSFontWeightSemibold).size.width);
  box = CGSizeMake(width + (lit ? 24 : 20), 24);
  __block CGColorRef fill, stroke;
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    fill = CGColorRetain((lit ? NSColor.controlAccentColor : unset ? [NSColor.controlAccentColor colorWithAlphaComponent:0] : [NSColor.labelColor colorWithAlphaComponent:0.1]).CGColor);
    stroke = CGColorRetain([NSColor.secondaryLabelColor colorWithAlphaComponent:0.6 * NSColor.secondaryLabelColor.alphaComponent].CGColor);
  }];
  CGPoint middle = CGPointMake(self.bounds.size.width - box.width / 2, self.bounds.size.height / 2);
  CGPathRef path = CGPathCreateWithRoundedRect(CGRectMake(0.5, 0.5, box.width - 1, 23), 11.5, 11.5, NULL);
  NSArray *changes = @[
    @[capsule, @"bounds", [NSValue valueWithRect:CGRectMake(0, 0, box.width, 24)]], @[capsule, @"position", [NSValue valueWithPoint:middle]],
    @[capsule, @"transform.scale", @(lit ? 1.05 : 1)], @[capsule, @"backgroundColor", (__bridge id)fill], @[sheen, @"opacity", @(lit ? 1 : 0)],
    @[dashes, @"opacity", @(unset ? 1 : 0)], @[dashes, @"path", (__bridge id)path], @[content, @"position", [NSValue valueWithPoint:CGPointMake(box.width / 2, 12)]]];
  for (NSArray *change in changes) {
    if (eases) spring(change[0], change[1], change[2], MORPH, BOUNCE);
    else { [change[0] removeAnimationForKey:change[1]]; [change[0] setValue:change[2] forKeyPath:change[1]]; }
  }
  sheen.frame = CGRectMake(0, 0, 400, 24);
  dashes.strokeColor = stroke;
  CGPathRelease(path);
  CGColorRelease(fill);
  CGColorRelease(stroke);
  if (!eases || defi_still()) { [content removeAllAnimations]; content.opacity = 1; content.transform = CATransform3DIdentity; [self put:face]; }
  else if (!changing && ![shown isEqual:face]) [self change];
  [CATransaction commit];
}
- (void)change {
  changing = YES;
  CABasicAnimation *out = [CABasicAnimation animationWithKeyPath:@"opacity"];
  out.duration = 0.1;
  out.fromValue = @1;
  out.toValue = @0;
  content.opacity = 0;
  [content addAnimation:out forKey:@"out"];
  __weak DefiPill *weak = self;
  defi_after(0.1, ^{
    DefiPill *own = weak;
    if (!own) return;
    own->changing = NO;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    [own put:own.face];
    own->content.transform = CATransform3DMakeScale(0.85, 0.85, 1);
    [CATransaction commit];
    [CATransaction flush];
    [CATransaction begin];
    CATransaction.disableActions = YES;
    spring(own->content, @"opacity", @1, 0.3, 0.2);
    spring(own->content, @"transform.scale", @1, 0.3, 0.2);
    [CATransaction commit];
  });
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)canBecomeKeyView { return NSApp.fullKeyboardAccessEnabled && !self.isHiddenOrHasHiddenAncestor; }
- (CGRect)place { return CGRectMake(self.bounds.size.width - box.width, (self.bounds.size.height - 24) / 2, box.width, 24); }
- (NSRect)focusRingMaskBounds { return recording ? NSZeroRect : self.place; }
- (void)drawFocusRingMask { if (!recording) [[NSBezierPath bezierPathWithRoundedRect:self.place xRadius:12 yRadius:12] fill]; }
- (NSView *)hitTest:(NSPoint)point { return [self mouse:[self convertPoint:point fromView:self.superview] inRect:self.place] ? self : nil; }
- (void)mouseDown:(NSEvent *)event {}
- (void)mouseUp:(NSEvent *)event { if ([self mouse:[self convertPoint:event.locationInWindow fromView:nil] inRect:self.place]) [self begin]; }
- (BOOL)accessibilityPerformPress { [self begin]; return YES; }
- (NSRect)accessibilityFrame { return [self.window convertRectToScreen:[self convertRect:self.place toView:nil]]; }
- (void)begin {
  if (recording) return [self stop];
  if (![self.window makeFirstResponder:self]) return;
  recording = YES;
  start_listening(self, 1);
  self.accessibilityValue = defi_say(@"Recording");
  [self noteFocusRingMaskChanged];
  [self paint:YES];
}
- (void)stop {
  if (!recording) return;
  recording = NO;
  stop_listening(self);
  self.accessibilityValue = defi_text_of(slot, @"spoken").length ? defi_text_of(slot, @"spoken") : self.label;
  [self noteFocusRingMaskChanged];
  [self paint:YES];
}
- (BOOL)resignFirstResponder { [self stop]; return [super resignFirstResponder]; }
- (void)keyDown:(NSEvent *)event { if ([event.charactersIgnoringModifiers isEqual:@" "]) [self begin]; else [super keyDown:event]; }
- (void)key:(uint64_t)code held:(uint64_t)flags again:(BOOL)again {
  if (!recording || again) return;
  if (code == 53) return [self stop];
  defi_settings_send(@[@"key", context, [NSString stringWithFormat:@"%llu", code], heldBits(flags)]);
}
- (void)button:(uint64_t)number held:(uint64_t)flags {}
- (void)answered:(BOOL)taken kept:(BOOL)kept {
  if (!recording) return;
  if (!taken) {
    self.accessibilityValue = defi_say(@"Use ⌃, ⌥ or ⌘ + key");
    NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
    return NSBeep();
  }
  if (!kept) return [self stop];
  saving = YES;
  [self stop];
  // The label may not change, such as for the same keys.
  __weak DefiPill *weak = self;
  defi_after(0.9, ^{ [weak saved]; });
}
@end

/// An action with a capsule for each of its shortcuts.
@interface DefiShortcuts : DefiPart @end
/// One shortcut: its capsule or "Disabled", then the button that removes it.
@interface DefiSlot : DefiFlipped {
 @public
  DefiPill *pill;
  DefiPlain *drop;
  NSImageView *lock;
  DefiText *off;
  DefiButton *restore;
  NSDictionary *data;
}
@end
@implementation DefiSlot @end
@implementation DefiShortcuts { DefiText *title; NSMutableArray<DefiSlot *> *slots; }
- (NSArray<NSDictionary *> *)list { return self.data[@"data"]; }
- (NSString *)command { return defi_text_of(self.data, @"subject"); }
- (BOOL)isDraft { return !self.command.length; }
- (void)show {
  if (!title) {
    title = [DefiText size:13 weight:NSFontWeightRegular color:nil];
    [self addSubview:title];
    slots = [NSMutableArray new];
  }
  title.text = defi_text_of(self.data, @"title");
  while (slots.count > self.list.count) { [slots.lastObject removeFromSuperview]; [slots removeLastObject]; }
  // By place, not by keys: a new shortcut morphs the same capsule instead of replacing it.
  while (slots.count < self.list.count) {
    DefiSlot *slot = [DefiSlot new];
    slot->pill = [DefiPill new];
    [slot addSubview:slot->pill];
    [slots addObject:slot];
    [self addSubview:slot];
  }
  for (NSUInteger i = 0; i < slots.count; i++) [self fill:slots[i] with:self.list[i]];
}
- (void)fill:(DefiSlot *)slot with:(NSDictionary *)data {
  if ([slot->data isEqual:data]) return;
  slot->data = data;
  NSString *keys = defi_text_of(data, @"keys"), *pause = defi_text_of(data, @"pause");
  BOOL off = [data[@"off"] boolValue];
  __weak DefiSlot *weak = slot;
  if (keys.length && !self.isDraft && !slot->drop) {
    slot->drop = [DefiPlain symbol:@"minus.circle" size:13 color:NSColor.secondaryLabelColor press:^{
      DefiSlot *own = weak;
      if (own) defi_settings_edit(@"remove-shortcut", defi_text_of(own->data, @"keys"), @"");
    }];
    slot->drop.accessibilityLabel = defi_say_with(@"Remove shortcut for %@", @[self.command]);
    [slot addSubview:slot->drop];
  }
  slot->drop.hidden = !keys.length;
  slot->drop.enabled = !off;
  if (pause.length && !slot->lock) {
    slot->lock = [NSImageView imageViewWithImage:defi_symbol(@"lock.fill", 10, NSFontWeightRegular)];
    slot->lock.contentTintColor = NSColor.secondaryLabelColor;
    [slot addSubview:slot->lock];
  }
  slot->lock.hidden = !pause.length || off;
  slot->lock.toolTip = slot->lock.accessibilityLabel = pause;
  if (off && !slot->off) {
    slot->off = [DefiText size:13 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
    slot->off.text = defi_say(@"Disabled");
    slot->restore = [DefiButton title:defi_say(@"Reset to Default") press:^{
      DefiSlot *own = weak;
      if (own) defi_settings_edit(@"restore-shortcut", defi_text_of(own->data, @"keys"), @"");
    }];
    [slot addSubview:slot->off];
    [slot addSubview:slot->restore];
  }
  slot->off.hidden = slot->restore.hidden = !off;
  slot->pill.hidden = off;
  slot->pill->context = self.isDraft ? @"draft" : [NSString stringWithFormat:@"%@|%@", keys, self.command];
  slot->pill.accessibilityLabel = defi_text_of(self.data, @"label");
  slot->pill.menu = keys.length && !self.isDraft && !off ? [self menuOf:data] : nil;
  [slot->pill take:data];
}
- (NSMenu *)menuOf:(NSDictionary *)data {
  NSMenu *menu = [NSMenu new];
  menu.autoenablesItems = NO;
  for (NSDictionary *side in data[@"sides"]) {
    NSMenu *own = choicesMenu(side[@"choices"], self, @selector(sided:));
    own.title = defi_text_of(side, @"subject");
    for (NSMenuItem *item in own.itemArray) item.state = [item.representedObject isEqual:defi_text_of(side, @"value")] ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItemWithTitle:defi_text_of(side, @"title") action:NULL keyEquivalent:@""].submenu = own;
  }
  if ([data[@"restores"] boolValue]) {
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *item = [menu addItemWithTitle:defi_say(@"Reset to Default") action:@selector(restored:) keyEquivalent:@""];
    item.target = self;
    item.representedObject = defi_text_of(data, @"keys");
  }
  return menu.numberOfItems ? menu : nil;
}
- (void)sided:(NSMenuItem *)item { defi_settings_edit(@"shortcut-side", item.menu.title, item.representedObject); }
- (void)restored:(NSMenuItem *)item { defi_settings_edit(@"restore-shortcut", item.representedObject, @""); }
- (CGFloat)fit:(CGFloat)width {
  if (self.isDraft) {
    DefiSlot *slot = slots.firstObject;
    slot.frame = CGRectMake(SIDE, PAD, width - 2 * SIDE, 26);
    slot->pill.frame = CGRectMake(0, -1, width - 2 * SIDE, 28);
    return 26 + 2 * PAD;
  }
  CGFloat tall = MAX(slots.count * 31.0 - 3, LEAST), wide = 260;
  CGSize size = [title within:width - 2 * SIDE - 170 - 24];
  [title put:SIDE y:PAD + (tall - size.height) / 2 size:size];
  for (NSUInteger i = 0; i < slots.count; i++) {
    DefiSlot *slot = slots[i];
    slot.frame = CGRectMake(width - SIDE - wide, PAD + i * 31, wide, 28);
    slot->drop.frame = CGRectMake(wide - 15, 6, 15, 16);
    slot->pill.frame = CGRectMake(wide - 23 - 170, 0, 170, 28);
    if (slot->restore) {
      CGSize b = slot->restore.intrinsicContentSize, t = [slot->off within:100];
      slot->restore.frame = [slot->restore frameForAlignmentRect:CGRectMake(wide - 23 - b.width, (28 - b.height) / 2, b.width, b.height)];
      [slot->off put:wide - 23 - b.width - 8 - t.width y:6 size:t];
    }
    [self placeLock:slot];
  }
  return tall + 2 * PAD;
}
- (void)placeLock:(DefiSlot *)slot {
  CGSize s = slot->lock.image.size;
  slot->lock.frame = CGRectMake(CGRectGetMinX([slot convertRect:slot->pill.place fromView:slot->pill]) - 6 - s.width, 14 - s.height / 2, s.width, s.height);
}
@end

/// Records a mouse button for the editor.
@interface DefiMouseRecorder : DefiPart <DefiRecords> @end
@interface DefiMouseButton : DefiButton @end
@implementation DefiMouseButton
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)resignFirstResponder { [(DefiMouseRecorder *)self.superview stop]; return [super resignFirstResponder]; }
@end
@implementation DefiMouseRecorder { DefiMouseButton *button; BOOL recording; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  __weak DefiMouseRecorder *weak = self;
  button = [DefiMouseButton title:@"" press:^{ [weak begin]; }];
  [self addSubview:button];
  return self;
}
- (void)show {
  button.title = recording ? defi_say(@"Press mouse button…") : defi_text_of(self.data, @"title");
  button.accessibilityLabel = defi_text_of(self.data, @"label");
  button.accessibilityValue = button.title;
}
- (void)begin {
  if (recording) return [self stop];
  if (![self.window makeFirstResponder:button]) return;
  recording = YES;
  start_listening(self, 2);
  [self show];
}
- (void)stop {
  if (!recording) return;
  recording = NO;
  stop_listening(self);
  [self show];
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  if (!self.window) return [self stop];
  for (NSNotificationName name in @[NSWindowDidResignKeyNotification, NSWindowWillCloseNotification])
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stop) name:name object:self.window];
}
- (void)key:(uint64_t)code held:(uint64_t)flags again:(BOOL)again { if (code == 53) [self stop]; }
- (void)button:(uint64_t)number held:(uint64_t)flags {
  if (recording) defi_settings_send(@[@"button", @"draft", [NSString stringWithFormat:@"%llu", number], heldBits(flags)]);
}
- (void)answered:(BOOL)taken kept:(BOOL)kept { if (taken) [self stop]; }
- (CGFloat)fit:(CGFloat)width {
  CGSize s = button.intrinsicContentSize;
  button.frame = [button frameForAlignmentRect:CGRectMake(SIDE, PAD + (LEAST - s.height) / 2, width - 2 * SIDE, s.height)];
  return LEAST + 2 * PAD;
}
@end

#pragma mark Cards

static DefiPart *rowFor(NSDictionary *data) {
  NSString *style = defi_text_of(data, @"style");
  if ([style isEqual:@"permissions"]) return [DefiTiles new];
  if ([style isEqual:@"chips"]) return [DefiChips new];
  if ([style isEqual:@"shortcut"] || [style isEqual:@"mouse"]) return [style isEqual:@"mouse"] ? [DefiMouseRecorder new] : [DefiShortcuts new];
  return defi_settings_preview(style) ?: [DefiRow new];
}

@interface DefiCard : DefiFlipped
@property (nonatomic) BOOL eases;
- (CGFloat)fit:(CGFloat)width;
@end
@implementation DefiCard {
 @public
  NSDictionary *data;
  NSMutableDictionary<NSString *, DefiPart *> *rows;
  NSArray<NSString *> *order;
  NSMutableArray<NSView *> *dividers;
  DefiFlipped *body;
  CALayer *back;
  DefiBadge *badge;
  DefiText *title, *footer;
  NSBox *tag;
  DefiPlain *info;
  DefiStrip *strip;
  CGFloat height;
  DefiRow *carried;
  CGFloat grab, from;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.wantsLayer = YES;
  rows = [NSMutableDictionary new];
  dividers = [NSMutableArray new];
  strip = [DefiStrip new];
  strip->gap = 10;
  back = [CALayer layer];
  back.cornerRadius = 12;
  back.cornerCurve = kCACornerCurveContinuous;
  back.borderWidth = 0.5;
  back.shadowOpacity = 0.05;
  back.shadowRadius = 2;
  back.shadowOffset = CGSizeMake(0, 1);
  back.zPosition = -1;
  [self.layer addSublayer:back];
  body = [DefiFlipped new];
  body.wantsLayer = YES;
  body.layer.cornerCurve = kCACornerCurveContinuous;
  [self addSubview:body];
  return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
  back.backgroundColor = [NSColor colorWithGenericGamma22White:1 alpha:defi_dark(self) ? 0.08 : 0.72].CGColor;
  back.borderColor = [NSColor.labelColor colorWithAlphaComponent:0.06].CGColor;
}
- (void)take:(NSDictionary *)next {
  if ([data isEqual:next]) return;
  data = next;
  NSString *name = defi_text_of(data, @"title"), *symbol = defi_text_of(data, @"symbol"), *about = defi_text_of(data, @"info"), *mark = defi_text_of(data, @"badge"), *foot = defi_text_of(data, @"footer");
  if (name.length && !title) {
    title = [DefiText size:13 weight:NSFontWeightMedium color:nil];
    title.accessibilityRole = @"AXHeading";
    [body addSubview:title];
  }
  title.text = name;
  if (symbol.length && !badge) { badge = [DefiBadge new]; [body addSubview:badge]; }
  if (symbol.length) [badge symbol:symbol color:defi_color_named(defi_text_of(data, @"color"))];
  if (about.length && !info) {
    __weak DefiCard *weak = self;
    info = [DefiPlain symbol:@"info.circle" size:13 color:NSColor.secondaryLabelColor press:^{
      DefiCard *card = weak;
      if (card) showInfo(defi_text_of(card->data, @"info"), @"", card->info);
    }];
    info.accessibilityLabel = defi_say_with(@"About %@", @[name]);
    [body addSubview:info];
  }
  if (mark.length && !tag) {
    tag = [NSBox new];
    tag.boxType = NSBoxCustom;
    tag.borderWidth = 0;
    tag.cornerRadius = 7.5;
    tag.contentViewMargins = NSZeroSize;
    tag.fillColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.14];
    tag.contentView = [DefiFlipped new];
    [tag.contentView addSubview:[DefiText size:10 weight:NSFontWeightMedium color:NSColor.controlAccentColor]];
    [body addSubview:tag];
  }
  tag.hidden = !mark.length;
  if (mark.length) [(DefiText *)tag.contentView.subviews[0] setText:mark];
  if (foot.length && !footer) {
    footer = [DefiText size:10 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
    [self addSubview:footer];
  }
  footer.text = foot;
  [strip take:data[@"controls"] ?: @[] in:body named:name help:@""];

  NSMutableArray *ids = [NSMutableArray new];
  NSMutableDictionary *kept = [NSMutableDictionary new];
  for (NSDictionary *row in data[@"rows"]) {
    // A row keeps its views while it keeps its name and its style.
    NSString *id = [NSString stringWithFormat:@"%@\n%@", defi_text_of(row, @"id"), defi_text_of(row, @"style")];
    DefiPart *view = rows[id];
    if (!view) {
      view = rowFor(row);
      view.identifier = defi_text_of(row, @"id");
      [body addSubview:view];
      view.alphaValue = self.eases ? 0 : 1;
    }
    view.data = row;
    kept[id] = view;
    [ids addObject:id];
  }
  for (NSString *id in rows) if (!kept[id]) [rows[id] removeFromSuperview];
  rows = kept;
  order = ids;
}
- (BOOL)isEdge:(DefiPart *)row { return [row isKindOfClass:DefiPreview.class]; }
- (NSView *)divider:(NSUInteger)index {
  while (dividers.count <= index) {
    NSBox *line = [NSBox new];
    line.boxType = NSBoxCustom;
    line.borderWidth = 0;
    line.fillColor = NSColor.separatorColor;
    line.accessibilityElement = NO;
    [body addSubview:line];
    [dividers addObject:line];
  }
  return dividers[index];
}
- (void)place:(NSView *)view at:(CGRect)frame {
  if (self.eases && view.alphaValue > 0) view.animator.frame = frame;
  else view.frame = frame;
  if (view.alphaValue == 0) view.animator.alphaValue = 1;
}
- (CGFloat)fit:(CGFloat)width {
  CGFloat y = 0;
  NSUInteger lines = 0;
  BOOL clips = NO;
  if (title.text.length) {
    CGFloat middle = PAD + LEAST / 2, x = SIDE;
    if (badge) { badge.frame = CGRectMake(x, middle - 12, 24, 24); x += 34; }
    CGFloat controls = [strip width:width - 2 * SIDE];
    CGSize size = [title within:width - x - SIDE - controls - 24];
    [title put:x y:middle - size.height / 2 size:size];
    x += size.width;
    if (info) { info.frame = CGRectMake(x + 4, middle - 8, 16, 16); x += 20; }
    if (tag && !tag.hidden) {
      DefiText *text = tag.contentView.subviews[0];
      CGSize s = [text within:200];
      tag.frame = CGRectMake(x + 8, middle - s.height / 2 - 1, s.width + 14, s.height + 2);
      tag.contentView.frame = tag.bounds;
      [text put:7 y:1 size:s];
    }
    if (controls) [strip put:width - SIDE - controls middle:middle width:controls];
    y = 2 * PAD + LEAST;
    if (order.count) { [self divider:lines++].frame = CGRectMake(SIDE, y, width - SIDE, 1); y += 1; }
  }
  for (NSUInteger i = 0; i < order.count; i++) {
    DefiPart *row = rows[order[i]];
    BOOL edge = [self isEdge:row], note = [defi_text_of(row.data, @"style") isEqual:@"note"];
    if (edge) clips = YES;
    else if (!note && i > 0) { [self place:[self divider:lines++] at:CGRectMake(SIDE, y, width - SIDE, 1)]; y += 1; }
    CGFloat tall = [row fit:width];
    if (row != carried) [self place:row at:CGRectMake(0, y, width, tall)];
    y += tall;
  }
  for (NSUInteger i = 0; i < dividers.count; i++) dividers[i].hidden = i >= lines;
  height = y;
  // Masking draws offscreen while scrolling; only a card with an edge-to-edge row needs it.
  body.layer.masksToBounds = clips;
  body.layer.cornerRadius = clips ? 12 : 0;
  CGRect frame = CGRectMake(0, 0, width, y);
  body.frame = frame;
  [CATransaction begin];
  CATransaction.disableActions = !self.eases;
  back.frame = frame;
  CGPathRef path = CGPathCreateWithRoundedRect(frame, 12, 12, NULL);
  back.shadowPath = path;
  CGPathRelease(path);
  [CATransaction commit];
  if (footer.text.length) {
    CGSize size = [footer within:width - 2 * SIDE];
    [footer put:SIDE y:y + 6 size:size];
    y += 6 + size.height;
  }
  return y;
}

#pragma mark Dragging a row among its group

- (NSArray<DefiPart *> *)group:(DefiRow *)row {
  NSMutableArray *out = [NSMutableArray new];
  for (NSString *id in order) if ([defi_text_of(rows[id].data, @"drag") isEqual:defi_text_of(row.data, @"drag")]) [out addObject:rows[id]];
  return out;
}
- (void)mouseDown:(NSEvent *)event {
  carried = nil;
  CGPoint at = [body convertPoint:event.locationInWindow fromView:nil];
  for (NSString *id in order) {
    DefiPart *row = rows[id];
    if (!CGRectContainsPoint(row.frame, at) || !defi_text_of(row.data, @"drag").length) continue;
    [self carry:(DefiRow *)row from:at.y];
    return;
  }
  [super mouseDown:event];
}
- (void)carry:(DefiRow *)row from:(CGFloat)y {
  grab = y;
  from = row.frame.origin.y;
  BOOL moving = NO;
  NSArray<DefiPart *> *group = [self group:row];
  NSUInteger start = [group indexOfObject:row], to = start;
  NSMutableArray<NSNumber *> *tops = [NSMutableArray new];
  for (DefiPart *each in group) [tops addObject:@(each.frame.origin.y)];
  while (YES) {
    NSEvent *event = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
    CGFloat now = [body convertPoint:event.locationInWindow fromView:nil].y;
    if (event.type == NSEventTypeLeftMouseUp) break;
    if (!moving && fabs(now - grab) < 4) continue;
    if (!moving) {
      moving = YES;
      carried = row;
      row.wantsLayer = YES;
      row.layer.zPosition = 10;
      row.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
      row.layer.shadowOpacity = 0.2;
      row.layer.shadowRadius = 6;
    }
    CGFloat top = MIN(MAX(from + now - grab, tops.firstObject.doubleValue), tops.lastObject.doubleValue);
    [row setFrameOrigin:CGPointMake(0, top)];
    [row autoscroll:event];
    NSUInteger next = 0;
    for (NSUInteger i = 0; i < tops.count; i++) if (top > tops[i].doubleValue - row.frame.size.height / 2) next = i;
    if (next == to) continue;
    to = next;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
      context.duration = defi_still() ? 0 : 0.2;
      for (NSUInteger i = 0; i < group.count; i++) {
        if (i == start) continue;
        NSUInteger place = i > start && i <= to ? i - 1 : i < start && i >= to ? i + 1 : i;
        [group[i].animator setFrameOrigin:CGPointMake(0, tops[place].doubleValue)];
      }
    }];
  }
  if (!moving) return;
  carried = nil;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
    context.duration = defi_still() ? 0 : 0.2;
    [row.animator setFrameOrigin:CGPointMake(0, tops[to].doubleValue)];
  } completionHandler:^{
    row.layer.zPosition = 0;
    row.layer.backgroundColor = nil;
    row.layer.shadowOpacity = 0;
  }];
  if (to == start) return;
  // It goes before the row now below it, or last.
  NSUInteger after = to > start ? to + 1 : to;
  NSString *subject = [NSString stringWithFormat:@"%@|%@", defi_text_of(row.data, @"drag"), defi_text_of(row.data, @"subject")];
  defi_settings_edit(@"move", subject, after < group.count ? defi_text_of(group[after].data, @"subject") : @"");
}
@end

@implementation DefiCards { DefiFlipped *sheet; NSMutableDictionary<NSString *, DefiCard *> *cards; NSArray<NSString *> *order; CGFloat laid; NSString *aim; BOOL aimTop; }
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.drawsBackground = NO;
  self.hasVerticalScroller = YES;
  self.autohidesScrollers = YES;
  cards = [NSMutableDictionary new];
  sheet = [DefiFlipped new];
  self.documentView = sheet;
  return self;
}
- (void)take:(NSArray<NSDictionary *> *)list {
  BOOL ease = self.eases && laid && !defi_still() && !self.isHiddenOrHasHiddenAncestor && self.window.isVisible;
  NSMutableArray *ids = [NSMutableArray new];
  NSMutableDictionary *kept = [NSMutableDictionary new];
  void (^fill)(void) = ^{
    for (NSDictionary *data in list) {
      NSString *id = defi_text_of(data, @"id");
      DefiCard *card = self->cards[id];
      if (!card) { card = [DefiCard new]; card.identifier = id; [self->sheet addSubview:card]; }
      card.eases = ease;
      [card take:data];
      kept[id] = card;
      [ids addObject:id];
    }
    for (NSString *id in self->cards) if (!kept[id]) [self->cards[id] removeFromSuperview];
    self->cards = kept;
    self->order = ids;
    [self arrange:ease];
  };
  if (!ease) return fill();
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
    context.duration = 0.3;
    context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.25 :1 :0.35 :1];
    fill();
  } completionHandler:^{ for (DefiCard *card in self->cards.allValues) card.eases = NO; }];
}
- (void)arrange:(BOOL)ease {
  CGFloat width = self.contentSize.width, y = 14;
  if (width < 80) return;
  laid = width;
  for (NSString *id in order) {
    DefiCard *card = cards[id];
    CGFloat height = [card fit:width - 40];
    CGRect frame = CGRectMake(20, y, width - 40, height);
    if (ease) card.animator.frame = frame; else card.frame = frame;
    y += height + 18;
  }
  [sheet setFrameSize:CGSizeMake(width, order.count ? y - 4 : 0)];
  if (aim) [self go];
}
- (void)layout {
  [super layout];
  if (laid != self.contentSize.width) [self arrange:NO];
}
- (void)reveal:(NSString *)anchor top:(BOOL)top { aim = anchor; aimTop = top; [self go]; }
/// A page built just now has no rows yet: the aim waits for them.
- (void)go {
  if (!laid || !cards.count) return;
  NSView *view = cards[aim];
  for (NSString *id in order) for (DefiPart *row in cards[id]->rows.allValues) if (!view && [row.identifier isEqual:aim]) view = row;
  aim = nil;
  if (!view) return;
  CGRect at = [view convertRect:view.bounds toView:sheet];
  CGFloat space = self.contentSize.height, y = aimTop ? at.origin.y : CGRectGetMidY(at) - space / 2;
  y = MIN(MAX(y, 0), MAX(sheet.frame.size.height - space, 0));
  [self.contentView scrollToPoint:CGPointMake(0, y)];
  [self reflectScrolledClipView:self.contentView];
}
@end
