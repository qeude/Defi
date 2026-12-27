// The Overview's panels: they carry out the brain's orders, draw every frame by themselves, and tell what the pointer
// and the keyboard do. `overview_panel.blood` says which orders and which events.
#import "overview.h"
#import <Metal/Metal.h>
#import <os/lock.h>
__asm__(".linker_option \"-framework\", \"Metal\"");

static const double FIELD_HEIGHT = 36, FIELD_SPACE = 20, ZOOM = 800, RELEASE = 560;

@class OverviewPanel, OverviewView, OverviewField;
static NSMutableDictionary<NSNumber *, OverviewPanel *> *panels;
/// What the last `prepare` said of each display.
static NSArray<NSArray<NSString *> *> *displays;
static uint64_t session;
static BOOL isOpen, held;
/// The app that had the keyboard, given back on a cancel.
static pid_t previousApp;
/// The filter field takes the keys: the event tap leaves them alone.
static atomic_bool typing;
static NSMutableSet<NSNumber *> *asked, *uncovered;
/// No display had a zoom to follow the fingers that opened the Overview: their release covers them.
static BOOL coveredByHand;
static CGPoint dragPoint;
static double openedAt, firstPicture, lastPicture;
static NSMutableArray<NSString *> *history;
static struct { NSUInteger frames, intervals, late, received, zooms, fallbacks, closings; double seconds, spent, gap; } counts;

static CGRect globalFrame(CGRect frame) {
  frame.origin.y = NSMaxY(NSScreen.screens.firstObject.frame) - CGRectGetMaxY(frame);
  return frame;
}

static CGPoint pointerNow(void) {
  CGPoint p = NSEvent.mouseLocation;
  return CGPointMake(p.x, NSMaxY(NSScreen.screens.firstObject.frame) - p.y);
}

static void note(uint32_t display, NSString *what) {
  [history addObject:[NSString stringWithFormat:@"session:%llu,monitor:%u,ms:%d,%@", session, display, (int)MAX((CACurrentMediaTime() - openedAt) * 1000, 0), what]];
  if (history.count > 8) [history removeObjectAtIndex:0];
}

#pragma mark What happened, for the brain

enum { MOVED, LEFT_DOWN, LEFT_DRAGGED, LEFT_UP, RIGHT_DRAGGED, SCROLLED, BADGE, FRAME };
enum { PRECISE = 1, COMMAND = 2, STARTS = 4, ENDS = 8, MOMENTUM = 16 };
/// What happened, where in global points, two numbers, a window, flags, when.
typedef struct { double event, x, y, a, b, window, flags, at; } Input;

static os_unfair_lock inputLock = OS_UNFAIR_LOCK_INIT;
static Input inputs[256];
static size_t waiting;

/// Keeps one event of each kind of motion: the brain reads the newest, and the sum of what scrolled.
static void tell(Input e) {
  os_unfair_lock_lock(&inputLock);
  Input *last = waiting ? &inputs[waiting - 1] : NULL;
  BOOL same = last && last->event == e.event && last->flags == e.flags;
  BOOL sums = e.event == RIGHT_DRAGGED || (e.event == SCROLLED && !((int)e.flags & (STARTS | ENDS))) || e.event == FRAME;
  BOOL wakes = waiting == 0;
  if (same && (sums || e.event == MOVED || e.event == LEFT_DRAGGED)) {
    if (sums) { e.a += last->a; e.b += last->b; }
    *last = e;
  } else if (waiting < 256) {
    inputs[waiting++] = e;
  }
  os_unfair_lock_unlock(&inputLock);
  if (wakes) defi_post(@"overview-input");
}

/// Copies what happened since the last call, eight numbers each; returns how many it holds.
uint64_t defi_overview_inputs(double *out, size_t room) {
  os_unfair_lock_lock(&inputLock);
  size_t count = MIN(waiting, room / 8);
  memcpy(out, inputs, count * sizeof(Input));
  waiting = 0;
  os_unfair_lock_unlock(&inputLock);
  return count;
}

static void key(NSString *name) { defi_post([@"overview-key" FIELD stringByAppendingString:name]); }

uint64_t defi_overview_typing(void) { return atomic_load(&typing); }

#pragma mark The filter field

/// The query, or a hint while it is empty. Input methods compose in it as in any text field.
@interface OverviewField : NSView <NSTextInputClient>
@end
@implementation OverviewField {
  NSImageView *_icon;
  NSTextField *_label, *_count;
  NSView *_content, *_glass;
  NSString *_query;
  NSAttributedString *_marked;
  NSRange _selected;
  BOOL _shown, _composed, _chord;
 @public
  /// As wide as its text needs, without the band.
  BOOL compact;
  void (^composes)(void);
}

static NSFont *fieldFont(void) { return [NSFont systemFontOfSize:15 weight:NSFontWeightMedium]; }

- (instancetype)init {
  self = [super initWithFrame:NSZeroRect];
  _shown = YES;
  _query = @"";
  _marked = [NSAttributedString new];
  _content = [NSView new];
  self.wantsLayer = YES;
  // Above the cards and the band's shade.
  self.layer.zPosition = 1000;
  self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  if (@available(macOS 26, *)) {
    NSGlassEffectView *glass = [NSGlassEffectView new];
    glass.cornerRadius = FIELD_HEIGHT / 2;
    glass.contentView = _content;
    _glass = glass;
    [self addSubview:glass];
  } else {
    self.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.14].CGColor;
    self.layer.borderWidth = 0.5;
    self.layer.cornerRadius = FIELD_HEIGHT / 2;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_content];
  }
  _icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil]];
  _icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
  _label = [NSTextField labelWithString:@""];
  _label.font = fieldFont();
  _label.lineBreakMode = NSLineBreakByTruncatingHead;
  _count = [NSTextField labelWithString:@""];
  _count.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
  _count.textColor = NSColor.tertiaryLabelColor;
  for (NSView *view in @[_icon, _label, _count]) [_content addSubview:view];
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityStaticTextRole;
  self.accessibilityLabel = @"Filter";
  self.accessibilityHelp = @"Type to filter windows";
  [self refresh];
  return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
// A click on it must not reach the card beneath.
- (void)mouseDown:(NSEvent *)event {
  if (!self.window.canBecomeKeyWindow) return;
  [self.window makeKeyWindow];
  [self.window makeFirstResponder:self];
}
- (void)mouseUp:(NSEvent *)event {}
- (void)rightMouseDown:(NSEvent *)event {}

- (void)keyDown:(NSEvent *)event {
  _composed = self.hasMarkedText;
  _chord = (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) != 0;
  [self interpretKeyEvents:@[event]];
  _composed = _chord = NO;
}

- (void)doCommandBySelector:(SEL)selector {
  if (_composed || self.hasMarkedText) {
    // A dead key can send Escape without ending the composition first.
    if (selector == @selector(cancelOperation:) && self.hasMarkedText) [self discard];
    return;
  }
  if (_chord) return;
  static NSDictionary<NSString *, NSString *> *names;
  if (!names) names = @{@"deleteBackward:": @"delete", @"deleteWordBackward:": @"delete-word", @"insertTab:": @"next", @"insertBacktab:": @"previous",
    @"insertNewline:": @"select", @"insertNewlineIgnoringFieldEditor:": @"select", @"cancelOperation:": @"escape", @"moveLeft:": @"left",
    @"moveRight:": @"right", @"moveUp:": @"up", @"moveDown:": @"down"};
  NSString *name = names[NSStringFromSelector(selector)];
  if (name) key(name);
}

- (void)discard {
  [self.inputContext discardMarkedText];
  [self clearMarked];
}

- (void)clearMarked {
  if (!_marked.length) return;
  _marked = [NSAttributedString new];
  _selected = NSMakeRange(0, 0);
  [self refresh];
  if (composes) composes();
}

- (NSSize)countSize { return NSMakeSize(ceil(_count.cell.cellSize.width), ceil(_count.cell.cellSize.height)); }
- (double)countWidth { return _count.stringValue.length ? 10 + self.countSize.width : 0; }

- (NSSize)fittingSize {
  return NSMakeSize(MAX(34 + MIN(ceil(_label.cell.cellSize.width), 280) + self.countWidth + 12, compact ? 120 : 360), FIELD_HEIGHT);
}

- (void)layout {
  [super layout];
  NSRect b = self.bounds;
  _glass.frame = _content.frame = b;
  if (!_glass) self.layer.backgroundColor = [NSColor colorWithWhite:0.08 alpha:NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ? 1 : 0.6].CGColor;
  _icon.frame = NSMakeRect(12, (b.size.height - 16) / 2, 16, 16);
  NSSize count = self.countSize;
  _count.frame = NSMakeRect(b.size.width - 12 - count.width, (b.size.height - count.height) / 2, count.width, count.height);
  double height = _label.intrinsicContentSize.height;
  _label.frame = NSMakeRect(34, (b.size.height - height) / 2, MAX(b.size.width - 12 - self.countWidth - 34, 0), height);
}

- (void)refresh {
  _query = overviewShown->query ?: @"";
  if (!_query.length && !_marked.length) {
    _label.stringValue = @"Type to filter";
    _label.textColor = NSColor.secondaryLabelColor;
    _icon.contentTintColor = NSColor.tertiaryLabelColor;
    _count.stringValue = @"";
    self.accessibilityValue = @"";
  } else {
    NSDictionary *look = @{NSFontAttributeName: fieldFont(), NSForegroundColorAttributeName: NSColor.labelColor};
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:_query attributes:look], *marked = _marked.mutableCopy;
    NSRange all = NSMakeRange(0, marked.length);
    [marked addAttributes:look range:all];
    [marked enumerateAttribute:NSUnderlineStyleAttributeName inRange:all options:0 usingBlock:^(id value, NSRange range, BOOL *stop) {
      if (!value) [marked addAttribute:NSUnderlineStyleAttributeName value:@(NSUnderlineStyleSingle) range:range];
    }];
    [text appendAttributedString:marked];
    _label.attributedStringValue = text;
    _icon.contentTintColor = NSColor.secondaryLabelColor;
    NSUInteger matches = overviewShown->matches;
    _count.stringValue = !_query.length ? @"" : matches ? @(matches).stringValue : @"No matches";
    self.accessibilityValue = text.string;
  }
  self.needsLayout = YES;
}

- (void)show:(BOOL)show animated:(BOOL)animated {
  if (show == _shown) return;
  _shown = show;
  if (!animated) {
    self.alphaValue = show;
    [self hide:!show];
    return;
  }
  self.hidden = NO;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  CATransaction.completionBlock = ^{ if (!self->_shown) [self hide:YES]; };
  double seconds = show ? OVERVIEW_FADE : OVERVIEW_DISSOLVE;
  CABasicAnimation *fade = overviewFade(self.layer, show);
  self.alphaValue = show;
  overviewAnimate(fade, self.layer, @"shown", seconds, overviewEase());
  [CATransaction commit];
  defi_motion_span("overview-filter", seconds, 0);
}

/// AppKit takes the keys from a view it hides; the hidden field still wants them.
- (void)hide:(BOOL)hide {
  BOOL first = self.window.firstResponder == self;
  self.hidden = hide;
  if (first && self.window.firstResponder != self) [self.window makeFirstResponder:self];
}

static NSString *plainText(id string) { return [string isKindOfClass:NSAttributedString.class] ? [string string] : string ?: @""; }

static BOOL isPrintable(NSString *text) {
  static NSCharacterSet *others;
  if (!others) {
    NSMutableCharacterSet *set = [NSMutableCharacterSet characterSetWithRange:NSMakeRange(0, 32)];
    [set addCharactersInRange:NSMakeRange(127, 1)];
    // The arrows and function keys, as AppKit types them.
    [set addCharactersInRange:NSMakeRange(0xF700, 0x200)];
    others = set;
  }
  return [text rangeOfCharacterFromSet:others].location == NSNotFound;
}

- (void)insertText:(id)string replacementRange:(NSRange)range {
  NSString *text = plainText(string);
  [self clearMarked];
  if (!isPrintable(text)) return;
  if (range.location != NSNotFound) {
    // An empty range past the end must insert there: NSIntersectionRange moves it to the start.
    NSUInteger start = MIN(range.location, _query.length);
    NSRange kept = NSMakeRange(start, MIN(range.length, _query.length - start));
    defi_post([@"overview-set" FIELD stringByAppendingString:defi_field([_query stringByReplacingCharactersInRange:kept withString:text])]);
  } else if (text.length) {
    defi_post([@"overview-text" FIELD stringByAppendingString:defi_field(text)]);
  }
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selected replacementRange:(NSRange)range {
  _marked = [string isKindOfClass:NSAttributedString.class] ? string : [[NSAttributedString alloc] initWithString:plainText(string)];
  _selected = selected;
  [self refresh];
  if (composes) composes();
}

- (void)unmarkText {
  NSString *text = _marked.string;
  if (!text.length) return;
  [self clearMarked];
  if (isPrintable(text)) defi_post([@"overview-text" FIELD stringByAppendingString:defi_field(text)]);
}

- (NSRange)selectedRange {
  if (!_marked.length) return NSMakeRange(_query.length, 0);
  NSUInteger at = MIN(_selected.location, _marked.length);
  return NSMakeRange(_query.length + at, MIN(_selected.length, _marked.length - at));
}
- (NSRange)markedRange { return _marked.length ? NSMakeRange(_query.length, _marked.length) : NSMakeRange(NSNotFound, 0); }
- (BOOL)hasMarkedText { return _marked.length > 0; }
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText {
  return @[NSUnderlineStyleAttributeName, NSUnderlineColorAttributeName, NSBackgroundColorAttributeName, NSMarkedClauseSegmentAttributeName];
}
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }

- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual {
  NSString *all = [_query stringByAppendingString:_marked.string];
  NSRange kept = range.location == NSNotFound ? NSMakeRange(0, 0) : NSIntersectionRange(range, NSMakeRange(0, all.length));
  if (!kept.length) return nil;
  if (actual) *actual = kept;
  return [[NSAttributedString alloc] initWithString:[all substringWithRange:kept]];
}

- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
  NSString *all = [_query stringByAppendingString:_marked.string];
  NSUInteger at = MIN(range.location, all.length);
  if (actual) *actual = NSMakeRange(at, MIN(range.length, all.length - at));
  double x = MIN([[all substringToIndex:at] sizeWithAttributes:@{NSFontAttributeName: fieldFont()}].width, MAX(_label.bounds.size.width - 1, 0));
  return [self.window convertRectToScreen:[_label convertRect:NSMakeRect(x, 0, 1, _label.bounds.size.height) toView:nil]];
}
@end

#pragma mark One display

/// Takes the keyboard for the filter without activating Defi's other windows.
@interface OverviewKeyPanel : NSPanel { @public BOOL allowsKey; }
@end
static void noteTyping(void);
@implementation OverviewKeyPanel
- (BOOL)canBecomeKeyWindow { return allowsKey; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)becomeKeyWindow { [super becomeKeyWindow]; noteTyping(); }
- (void)resignKeyWindow { [super resignKeyWindow]; noteTyping(); }
// Command shortcuts stop here; Control chords belong to input methods.
- (BOOL)performKeyEquivalent:(NSEvent *)event { return (event.modifierFlags & NSEventModifierFlagCommand) != 0; }
@end

@interface OverviewPart : NSAccessibilityElement { @public uint64_t window; }
@end
@implementation OverviewPart
- (BOOL)accessibilityPerformPress {
  defi_post([NSString stringWithFormat:@"overview-press\x1f%llu", window]);
  return YES;
}
@end

/// Reports when the panel's next frame is on screen, through a drawable of one pixel.
@interface OverviewProbe : NSObject
@end
@implementation OverviewProbe { CAMetalLayer *_layer; }
static id<MTLCommandQueue> probeQueue(void) {
  static id<MTLCommandQueue> queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = [MTLCreateSystemDefaultDevice() newCommandQueue]; });
  return queue;
}
- (instancetype)initOn:(CALayer *)host {
  self = [super init];
  if (!probeQueue()) return nil;
  _layer = [CAMetalLayer layer];
  _layer.device = probeQueue().device;
  _layer.opaque = NO;
  _layer.drawableSize = CGSizeMake(1, 1);
  _layer.frame = CGRectMake(0, 0, 1, 1);
  [host addSublayer:_layer];
  return self;
}
- (BOOL)whenShown:(dispatch_block_t)work {
  id<CAMetalDrawable> drawable = [_layer nextDrawable];
  id<MTLCommandBuffer> buffer = drawable ? [probeQueue() commandBuffer] : nil;
  if (!buffer) return NO;
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = drawable.texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
  [drawable addPresentedHandler:^(id<MTLDrawable> shown) { dispatch_async(dispatch_get_main_queue(), work); }];
  [buffer presentDrawable:drawable];
  [buffer commit];
  return YES;
}
@end

@interface OverviewView : NSView <NSViewToolTipOwner> { @public __weak OverviewPanel *panel; }
@end

@interface OverviewPanel : NSObject {
 @public
  uint32_t display;
  /// In global points, y down; `visible` leaves out the menu bar and the Dock.
  CGRect frame, visible;
  /// The windows stay behind a picture of the desktop.
  BOOL covers;
  OverviewBoard *board;
  OverviewMotion *motion;
  OverviewCanvas *canvas;
  OverviewView *view;
  OverviewField *field;
  OverviewKeyPanel *window;
  BOOL ticks, rebuilt, moved;
  NSArray<NSArray *> *tips;
}
- (instancetype)initWith:(NSArray<NSString *> *)row;
- (BOOL)draw:(double)time;
- (void)open:(BOOL)byHand;
- (void)reopen;
- (void)close:(NSArray<NSString *> *)how lands:(NSDictionary<NSNumber *, NSValue *> *)lands moving:(NSSet<NSNumber *> *)moving active:(NSInteger)active;
- (BOOL)lift:(NSArray<NSString *> *)how lands:(NSDictionary<NSNumber *, NSValue *> *)lands moving:(NSSet<NSNumber *> *)moving active:(NSInteger)active;
- (void)hold:(double)progress;
- (void)finish:(OverviewSpring)spring lead:(double)lead;
- (void)restore:(OverviewSpring)spring;
- (void)dropZoom:(NSString *)why;
- (void)startWhenShown;
- (void)fadeOut;
- (void)yield;
- (void)hide;
- (void)placeField:(BOOL)animated;
- (void)showDesktop;
- (void)filter;
- (void)arrived:(uint64_t)picture;
- (float)rate;
@end

static void askPictures(void);

static void noteTyping(void) {
  BOOL now = NO;
  if (isOpen && NSApp.active) for (OverviewPanel *p in panels.allValues) now = now || (p->window.keyWindow && p->window.firstResponder == p->field);
  atomic_store(&typing, now);
}

static void resignFields(void) {
  for (OverviewPanel *p in panels.allValues) {
    [p->field discard];
    p->window->allowsKey = NO;
    if (p->window.keyWindow) [p->window resignKeyWindow];
  }
  noteTyping();
}

@implementation OverviewView {
  NSMutableDictionary<NSNumber *, OverviewPart *> *_parts;
  CGPoint _right;
  /// The arrow pressed, whose release turns a page: its strip and its way.
  NSInteger _pressed, _way;
  BOOL _tracked;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)layout { [super layout]; [panel placeField:NO]; }

- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  if (_tracked) return;
  _tracked = YES;
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}

- (CGPoint)at:(NSEvent *)event { return [self convertPoint:event.locationInWindow fromView:nil]; }

- (void)tell:(int)what event:(NSEvent *)event a:(double)a b:(double)b window:(uint64_t)window flags:(int)flags {
  CGPoint p = [self at:event];
  tell((Input){what, p.x + panel->frame.origin.x, p.y + panel->frame.origin.y, a, b, window, flags, event.timestamp});
}

/// The arrow over a strip's hidden windows at `p`: its strip, and which way it leads; 0 for none.
- (NSInteger)arrowAt:(CGPoint)p strip:(NSInteger *)strip {
  NSArray<OverviewStrip *> *strips = panel->board->strips;
  for (NSInteger i = strips.count - 1; i >= 0; i--) {
    for (int leading = 1; leading >= 0; leading--) {
      CGRect badge = [panel->canvas badge:strips[i] leading:leading];
      if (CGRectIsNull(badge) || !CGRectContainsPoint(badge, p)) continue;
      *strip = i;
      return leading ? -1 : 1;
    }
  }
  return 0;
}

/// The tab whose icon is at `p`, unless another card covers it.
- (uint64_t)tabAt:(CGPoint)p {
  for (OverviewStrip *strip in panel->board->strips.reverseObjectEnumerator) {
    if (!CGRectContainsPoint(strip->now, p)) continue;
    for (OverviewCard *card in strip->cards.reverseObjectEnumerator) {
      if (!CGRectContainsPoint(card->now, p)) continue;
      for (NSArray *tab in panel->canvas.tabs) {
        if ([tab[0] unsignedLongLongValue] == card->window && CGRectContainsPoint([tab[2] rectValue], p)) return [tab[1] unsignedLongLongValue];
      }
      return 0;
    }
    return 0;
  }
  return 0;
}

- (void)mouseMoved:(NSEvent *)event { [self tell:MOVED event:event a:0 b:0 window:0 flags:0]; }

- (void)mouseDown:(NSEvent *)event {
  _way = [self arrowAt:[self at:event] strip:&_pressed];
  if (!_way) [self tell:LEFT_DOWN event:event a:0 b:0 window:0 flags:0];
}

- (void)mouseDragged:(NSEvent *)event {
  if (_way) return;
  CGPoint p = [self at:event];
  dragPoint = CGPointMake(p.x + panel->frame.origin.x, p.y + panel->frame.origin.y);
  // The card stays under the pointer without the brain.
  if (overviewShown->carried) for (OverviewPanel *other in panels.allValues) { other->moved = YES; [other draw:CACurrentMediaTime()]; }
  [self tell:LEFT_DRAGGED event:event a:0 b:0 window:0 flags:0];
}

- (void)mouseUp:(NSEvent *)event {
  CGPoint p = [self at:event];
  if (!_way) { [self tell:LEFT_UP event:event a:0 b:0 window:[self tabAt:p] flags:0]; return; }
  NSInteger strip = 0, way = [self arrowAt:p strip:&strip];
  if (way == _way && strip == _pressed) [self tell:BADGE event:event a:strip b:way window:0 flags:0];
  _way = 0;
}

- (void)rightMouseDown:(NSEvent *)event { _right = [self at:event]; }
- (void)rightMouseDragged:(NSEvent *)event {
  CGPoint p = [self at:event];
  [self tell:RIGHT_DRAGGED event:event a:p.x - _right.x b:0 window:0 flags:0];
  _right = p;
}

- (void)scrollWheel:(NSEvent *)event {
  NSEventPhase phase = event.phase, momentum = event.momentumPhase;
  int flags = event.hasPreciseScrollingDeltas ? PRECISE : 0;
  if (phase == NSEventPhaseMayBegin || phase == NSEventPhaseBegan || (!phase && !momentum)) flags |= STARTS;
  if (phase == NSEventPhaseEnded || phase == NSEventPhaseCancelled || momentum == NSEventPhaseEnded) flags |= ENDS;
  if (event.modifierFlags & NSEventModifierFlagCommand) flags |= COMMAND;
  if (momentum) flags |= MOMENTUM;
  [self tell:SCROLLED event:event a:event.scrollingDeltaX b:event.scrollingDeltaY window:0 flags:flags];
}

- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)point userData:(void *)data {
  for (NSArray *tab in panel->tips) if (CGRectContainsPoint([tab[2] rectValue], point)) return overviewShown->windows[tab[1]].label ?: @"";
  return @"";
}

- (NSRect)onScreen:(CGRect)rect { return [self.window convertRectToScreen:[self convertRect:rect toView:nil]]; }

- (NSArray *)accessibilityChildren {
  NSMutableArray *out = [NSMutableArray new];
  NSMutableDictionary *parts = [NSMutableDictionary new];
  for (OverviewStrip *strip in panel->board->strips) {
    NSString *name = [@"Workspace " stringByAppendingString:strip->label];
    NSAccessibilityElement *group = [NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityGroupRole frame:[self onScreen:strip->now] label:name parent:self];
    group.accessibilityEnabled = YES;
    [out addObject:group];
    for (OverviewCard *card in strip->cards) {
      CGRect seen = CGRectIntersection(card->now, strip->now);
      OverviewWindow *w = overviewShown->windows[@(card->window)];
      if (!w || CGRectIsEmpty(seen)) continue;
      // The same element each time, so VoiceOver keeps its place.
      OverviewPart *part = _parts[@(card->window)] ?: [OverviewPart new];
      parts[@(card->window)] = part;
      part->window = card->window;
      part.accessibilityParent = self;
      part.accessibilityRole = NSAccessibilityButtonRole;
      part.accessibilityEnabled = YES;
      part.accessibilityLabel = w.label;
      part.accessibilityHelp = [overviewShown->dimmed containsObject:@(card->window)] ? [name stringByAppendingString:@", does not match the filter"] : name;
      part.accessibilitySelected = overviewShown->selected == card->window;
      part.accessibilityFrame = [self onScreen:seen];
      [out addObject:part];
    }
  }
  _parts = parts;
  if (!panel->field.hidden) [out addObject:panel->field];
  return out;
}

- (NSArray *)accessibilitySelectedChildren {
  (void)self.accessibilityChildren;
  OverviewPart *part = _parts[@(overviewShown->selected)];
  return part ? @[part] : @[];
}

- (void)selectionChanged {
  if (!_parts.count) return;
  for (OverviewPart *part in _parts.allValues) part.accessibilitySelected = part->window == overviewShown->selected;
  NSAccessibilityPostNotification(self, NSAccessibilitySelectedChildrenChangedNotification);
}
@end

@implementation OverviewPanel {
  NSView *_root, *_desktop;
  NSVisualEffectView *_glass;
  CAGradientLayer *_shade;
  OverviewZoom *_zoom, *_leaving;
  OverviewProbe *_probe;
  CADisplayLink *_link, *_chase;
  CALayer *_bars;
  /// A step of an older zoom does nothing.
  uint64_t _step, _still;
  /// The zoom in has not landed; it waits for its first pose to be on screen.
  BOOL _opening, _starts, _moving;
  /// A closing zoom over a transparent panel keeps the glass, which hides the parked windows on their way back.
  BOOL _keepsGlass;
  double _shown, _wanted, _chased, _drawn;
}

- (instancetype)initWith:(NSArray<NSString *> *)row {
  self = [super init];
  display = (uint32_t)row[0].longLongValue;
  NSArray<NSString *> *whole = [row[1] componentsSeparatedByString:@","], *part = [row[2] componentsSeparatedByString:@","];
  frame = CGRectMake(whole[0].doubleValue, whole[1].doubleValue, whole[2].doubleValue, whole[3].doubleValue);
  visible = CGRectMake(part[0].doubleValue, part[1].doubleValue, part[2].doubleValue, part[3].doubleValue);
  covers = row[3].length > 0;
  board = [OverviewBoard new];
  motion = [OverviewMotion new];
  canvas = [OverviewCanvas new];
  CGRect here = {CGPointZero, frame.size};
  window = [[OverviewKeyPanel alloc] initWithContentRect:globalFrame(frame) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
  window.title = @"Defi Overview";
  window.accessibilityLabel = @"Defi Overview";
  window.hasShadow = NO;
  window.hidesOnDeactivate = NO;
  window.releasedWhenClosed = NO;
  window.excludedFromWindowsMenu = YES;
  window.animationBehavior = NSWindowAnimationBehaviorNone;
  window.level = NSStatusWindowLevel;
  window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary
    | NSWindowCollectionBehaviorIgnoresCycle;
  window.sharingType = NSWindowSharingReadOnly;
  _root = [[NSView alloc] initWithFrame:here];
  _root.wantsLayer = YES;
  _desktop = [[NSView alloc] initWithFrame:here];
  _desktop.wantsLayer = YES;
  _desktop.layer.contentsGravity = kCAGravityResizeAspectFill;
  _desktop.layer.masksToBounds = YES;
  view = [[OverviewView alloc] initWithFrame:here];
  view->panel = self;
  view.wantsLayer = YES;
  view.accessibilityElement = YES;
  view.accessibilityRole = NSAccessibilityGroupRole;
  view.accessibilityLabel = @"Defi Overview";
  // Not NSGlassEffectView: a full-screen one held the compositor 100 to 170 ms at each opening and closing.
  _glass = [[NSVisualEffectView alloc] initWithFrame:here];
  _glass.material = NSVisualEffectMaterialHUDWindow;
  _glass.blendingMode = covers ? NSVisualEffectBlendingModeWithinWindow : NSVisualEffectBlendingModeBehindWindow;
  _glass.state = NSVisualEffectStateActive;
  _glass.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  [_glass addSubview:view];
  for (NSView *v in @[_root, _desktop, _glass, view]) v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_root addSubview:_desktop];
  [_root addSubview:_glass];
  window.contentView = _root;
  canvas->bounds = here;
  canvas->laid = visible.size.width;
  canvas->scale = self.screen.backingScaleFactor ?: 2;
  _desktop.layer.contentsScale = canvas->scale;
  [view.layer addSublayer:canvas->root];
  // The cards darken as they pass under the band: a blur there dropped most frames of the zoom.
  _shade = [CAGradientLayer layer];
  _shade.zPosition = 999;
  [view.layer addSublayer:_shade];
  field = [OverviewField new];
  [view addSubview:field];
  __weak OverviewPanel *weak = self;
  field->composes = ^{ [weak placeField:overviewShown.moves]; };
  [self placeField:NO];
  return self;
}

- (void)dealloc { [_link invalidate]; [_chase invalidate]; [window close]; }

- (NSScreen *)screen {
  for (NSScreen *screen in NSScreen.screens) if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == display) return screen;
  return nil;
}

- (float)rate { return self.screen.maximumFramesPerSecond ?: 60; }

- (void)placeField:(BOOL)animated {
  BOOL band = overviewShown->style.searchBar;
  double top = visible.origin.y - frame.origin.y + FIELD_HEIGHT + FIELD_SPACE * 2, bottom = CGRectGetMaxY(frame) - CGRectGetMaxY(visible);
  field->compact = !band;
  [field show:band || overviewShown->query.length || field.hasMarkedText animated:animated];
  NSSize size = field.fittingSize, all = view.bounds.size;
  field.frame = NSMakeRect((all.width - size.width) / 2, band ? top - FIELD_SPACE - size.height : all.height - bottom - 32 - size.height, size.width, size.height);
  overviewQuietly(^{
    self->_shade.hidden = !band;
    if (!band) return;
    double dark = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ? 0.85 : 0.55;
    self->_shade.frame = CGRectMake(0, 0, all.width, top + 64);
    self->_shade.locations = @[@0, @(top / (top + 64)), @1];
    self->_shade.colors = @[(id)[NSColor.blackColor colorWithAlphaComponent:dark].CGColor, (id)[NSColor.blackColor colorWithAlphaComponent:dark * 0.7].CGColor, (id)NSColor.clearColor.CGColor];
  });
}

- (void)filter {
  [field refresh];
  [self placeField:overviewShown.moves];
  [_zoom dim:overviewShown.moves];
}

#pragma mark Frames

- (void)showDesktop {
  if (!covers) return;
  id picture = defi_background(display);
  if (!picture || picture == _desktop.layer.contents) return;
  BOOL fades = isOpen && overviewShown.moves && _desktop.layer.contents;
  overviewQuietly(^{
    if (fades) {
      CATransition *fade = [CATransition animation];
      overviewAnimate(fade, self->_desktop.layer, @"desktop", 0.25, nil);
    }
    self->_desktop.layer.contents = picture;
  });
  [canvas showDesktop:picture fades:fades];
}

- (void)arrived:(uint64_t)picture { [canvas arrived:picture]; moved = YES; }

/// Puts the cards where they are at `time`. NO once they rest.
- (BOOL)draw:(double)time {
  if (!board->strips.count) return NO;
  double began = CACurrentMediaTime();
  time = _drawn = MAX(time, _drawn);
  BOOL moving = overviewPlace(board, motion, time);
  if (_zoom && !_held(self) && ![self matches:_zoom]) {
    if (_opening && [_zoom canCarry:board]) [_zoom carry:board]; else [self dropZoom:_opening ? @"moved" : @"projection-changed"];
  } else if (_zoom && _held(self)) {
    [_zoom follow:board];
  }
  [_leaving follow:board];
  canvas->pointer = CGPointMake(dragPoint.x - frame.origin.x, dragPoint.y - frame.origin.y);
  canvas->holds = CGRectContainsPoint(frame, dragPoint);
  [canvas draw:board rebuilt:rebuilt];
  rebuilt = moved = NO;
  if (!moving) [self tooltips];
  counts.frames++;
  counts.spent += CACurrentMediaTime() - began;
  return moving;
}

static BOOL _held(OverviewPanel *p) { return held && !p->_starts; }

- (BOOL)matches:(OverviewZoom *)zoom {
  if (zoom->square) return YES;
  for (OverviewZoomed *item in zoom->items) {
    OverviewCard *card = [board card:item->window];
    if (!card || !CGRectEqualToRect(card->now, item->card)) return NO;
  }
  return YES;
}

- (void)tooltips {
  NSArray *now = canvas.tabs;
  if ([now isEqual:tips ?: @[]]) return;
  tips = now;
  [view removeAllToolTips];
  for (NSArray *tab in tips) [view addToolTipRect:[tab[2] rectValue] owner:view userData:NULL];
}

/// Draws at once, or at the refresh under way; then at every refresh until all rests.
- (void)refresh {
  // Closing, the zoom plays alone: a picture that comes late would put the cards back.
  if (!isOpen || (_link && !_link.paused && !rebuilt)) return;
  BOOL runs = [self draw:CACurrentMediaTime()] || ticks;
  [self moves:YES];
  if (!runs) { [self moves:NO]; return; }
  if (!_link) {
    _link = [self.screen displayLinkWithTarget:self selector:@selector(tick:)];
    float rate = self.rate;
    _link.preferredFrameRateRange = CAFrameRateRangeMake(MIN(80, rate), rate, rate);
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    _chased = 0;
  }
  _link.paused = NO;
}

- (void)tick:(CADisplayLink *)link {
  double time = link.targetTimestamp, gap = _chased ? time - _chased : 0, frameTime = 1.0 / self.rate;
  _chased = time;
  if (gap > 0) {
    counts.intervals++;
    counts.seconds += gap;
    counts.gap = MAX(counts.gap, gap);
    if (gap > frameTime * 1.5) counts.late++;
  }
  if (ticks) tell((Input){FRAME, 0, 0, gap ?: frameTime, 0, display, 0, time});
  if ([self draw:time] || ticks) return;
  link.paused = YES;
  _chased = 0;
  [self moves:NO];
}

/// Captures load the compositor that draws the motion: they wait until it rested a moment, so none slips in between two
/// events of the trackpad.
- (void)moves:(BOOL)moving {
  uint64_t step = ++_still;
  if (moving) {
    if (!_moving) defi_overlay_set_moving(YES, display, MOVES_OVERVIEW);
    _moving = YES;
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (self->_still != step || !self->_moving) return;
    self->_moving = NO;
    defi_overlay_set_moving(NO, self->display, MOVES_OVERVIEW);
  });
}

- (void)stopFrames {
  [_link invalidate];
  _link = nil;
  ticks = NO;
  if (_moving) defi_overlay_set_moving(NO, display, MOVES_OVERVIEW);
  _moving = NO;
  _still++;
}

#pragma mark The zoom

/// Runs `work` unless another zoom began meanwhile.
- (void)after:(double)seconds do:(dispatch_block_t)work {
  uint64_t step = _step;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (self->_step == step) work(); });
}

- (NSView *)fading { return _keepsGlass ? view : _glass; }

/// How much of the Overview a zoom under way shows: the glass fades with the cards.
- (double)progress {
  // Without this the presentation is as old as this turn of the main thread.
  [CATransaction flush];
  CALayer *glass = self.fading.layer;
  return (glass.presentationLayer ?: glass).opacity;
}

- (void)fadeGlass:(double)alpha lead:(double)lead spring:(const OverviewSpring *)spring {
  NSView *fading = self.fading;
  CALayer *layer = fading.layer;
  overviewQuietly(^{
    if (!spring) {
      [layer removeAnimationForKey:@"glass"];
      fading.alphaValue = alpha;
      return;
    }
    CASpringAnimation *fade = overviewSprung(*spring, @"opacity");
    fade.fromValue = @((layer.presentationLayer ?: layer).opacity);
    fade.toValue = @(alpha);
    if (lead > 0) {
      fade.beginTime = [layer convertTime:CACurrentMediaTime() + lead fromLayer:nil];
      fade.fillMode = kCAFillModeBackwards;
    }
    fading.alphaValue = alpha;
    [layer addAnimation:fade forKey:@"glass"];
  });
}

/// Leaves the panel without a zoom, its cards at rest.
- (void)cancel:(NSString *)why {
  if (_opening) note(display, [NSString stringWithFormat:@"interrupted(%@)", why]);
  _step++;
  if (_starts) [self covered];
  _opening = _starts = NO;
  defi_overlay_set_moving(NO, display, MOVES_ZOOM);
  [self stopChase];
  if (_zoom) [_zoom->root removeFromSuperlayer];
  _zoom = nil;
  [_bars removeFromSuperlayer];
  _bars = nil;
  canvas->lifted = [NSSet set];
  [_glass.layer removeAllAnimations];
  _glass.alphaValue = 1;
  if (!_keepsGlass) return;
  [view.layer removeAnimationForKey:@"glass"];
  view.alphaValue = 1;
  _keepsGlass = NO;
}

/// Undoes what closing did to the panel. Only before it is shown: later it would flash.
- (void)makeWhole {
  overviewQuietly(^{
    BOOL black = self->covers && self->_desktop.layer.contents;
    self->window.ignoresMouseEvents = NO;
    [self->_root.layer removeAnimationForKey:@"fade"];
    self->_root.layer.opacity = 1;
    // Without a picture yet the real desktop shows, not a black frame.
    self->window.opaque = black;
    self->window.backgroundColor = black ? NSColor.blackColor : NSColor.clearColor;
    self->_root.layer.backgroundColor = self->_desktop.layer.backgroundColor = (black ? NSColor.blackColor : NSColor.clearColor).CGColor;
    self->_desktop.hidden = NO;
  });
}

- (void)present { [window orderFrontRegardless]; }

/// The brain may park the windows once every display is covered.
- (void)covered {
  if (![uncovered containsObject:@(display)]) return;
  [uncovered removeObject:@(display)];
  if (!uncovered.count) defi_post([NSString stringWithFormat:@"overview-covered\x1f%llu", session]);
}

/// The compositor takes some 60 ms to take in the panel, and a zoom started sooner shows them in three frames. On a
/// display that adapts its refresh, a wait that long made it draw the motion at 80 Hz: two frames are enough there.
- (double)lead {
  NSScreen *screen = self.screen;
  double two = 2.0 / self.rate;
  return screen.minimumRefreshInterval == screen.maximumRefreshInterval ? MAX(two, 0.06) : two;
}

- (BOOL)showsPictures { return overviewShown->style.previews && covers; }

/// Takes the place of a panel whose display changed shape.
- (void)reopen {
  [self makeWhole];
  [self showDesktop];
  canvas->scale = self.screen.backingScaleFactor ?: canvas->scale;
  rebuilt = YES;
  [self show:0];
}

- (void)open:(BOOL)byHand {
  double before = _zoom ? self.progress : 0;
  BOOL glassStays = before > 0 && _keepsGlass;
  [self cancel:@"replaced"];
  [self makeWhole];
  [self showDesktop];
  canvas->scale = self.screen.backingScaleFactor ?: canvas->scale;
  overviewQuietly(^{
    self->rebuilt = YES;
    [self draw:CACurrentMediaTime()];
    [self placeField:NO];
  });
  OverviewStrip *strip = board->active < (NSInteger)board->strips.count ? board->strips[board->active] : nil;
  _zoom = overviewShown.moves && strip ? [OverviewZoom of:strip canvas:canvas origin:frame.origin focus:overviewShown->selected lands:nil moving:nil parks:!covers] : nil;
  if (!_zoom) {
    counts.fallbacks++;
    note(display, @"fallback");
    [self show:overviewShown->style.animates ? overviewShown.moves ? 0.14 : OVERVIEW_FADE : 0];
    [uncovered removeObject:@(display)];
    return;
  }
  counts.zooms++;
  _opening = YES;
  defi_overlay_set_moving(YES, display, MOVES_ZOOM);
  note(display, [NSString stringWithFormat:@"started(windows:%lu)", _zoom->items.count]);
  overviewQuietly(^{
    [self->_zoom cover:self->canvas at:before];
    [self->_zoom dim:NO];
    self->canvas->lifted = self->_zoom.windows;
    [self->canvas draw:self->board rebuilt:NO];
    self->_keepsGlass = glassStays;
    // Not 0: the glass and the cards are then drawn once under the still first pose, not in the zoom's first frame.
    self.fading.alphaValue = MAX(before, 0.002);
    [self->_zoom hold:before];
    [self->_root.layer addSublayer:self->_zoom->root];
  });
  [self chaseFrom:before];
  window.alphaValue = 1;
  [self present];
  [window displayIfNeeded];
  _starts = YES;
  if (before > 0 && !byHand) {
    // A closing zoom had it on screen already.
    [self covered];
    [self finish:overviewSpring(0, 1, ZOOM) lead:0];
    note(display, @"zoom(resumed)");
  }
}

- (void)show:(double)seconds {
  window.alphaValue = 1;
  if (seconds > 0) {
    BOOL opaque = window.opaque;
    NSColor *back = window.backgroundColor;
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0;
    overviewAnimate(fade, _root.layer, @"fade", seconds, [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]);
    [self after:seconds do:^{ self->window.opaque = opaque; self->window.backgroundColor = back; }];
  }
  [self present];
}

/// Starts the zoom once its first pose is on screen: a new panel can take several frames to appear, and a clock running
/// meanwhile would show only the end.
- (void)startWhenShown {
  if (!_starts) return;
  uint64_t step = _step;
  double at = CACurrentMediaTime();
  dispatch_block_t start = ^{
    if (self->_step != step || !self->_starts) return;
    note(self->display, [NSString stringWithFormat:@"presented(ms:%d)", (int)((CACurrentMediaTime() - at) * 1000)]);
    [self covered];
    [self finish:overviewSpring(0, 1, ZOOM) lead:self.lead];
  };
  if (!_probe) _probe = [[OverviewProbe alloc] initOn:_root.layer];
  if (![_probe whenShown:start]) { start(); return; }
  // A report that never comes holds nothing.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.3 * NSEC_PER_SEC), dispatch_get_main_queue(), start);
}

/// Plays the rest of the opening from the pose on screen.
- (void)finish:(OverviewSpring)spring lead:(double)lead {
  if (!_opening) return;
  if (_starts) [self covered];
  _starts = NO;
  _step++;
  [self stopChase];
  [_zoom run:YES lead:lead spring:spring];
  [self fadeGlass:1 lead:lead spring:&spring];
  defi_motion_span("overview-zoom", spring.seconds, lead);
  [self after:spring.seconds + lead do:^{
    // One commit: the cards draw in the frame their pictures leave.
    overviewQuietly(^{
      self->_opening = NO;
      defi_overlay_set_moving(NO, self->display, MOVES_ZOOM);
      note(self->display, @"completed");
      self->_glass.alphaValue = 1;
      BOOL slid = self->_zoom->carried;
      self->canvas->lifted = [self->_zoom settle];
      if (slid || !self->_zoom->items.count) { [self->_zoom->root removeFromSuperlayer]; self->_zoom = nil; self->canvas->lifted = [NSSet set]; }
      else if (!self.showsPictures) [self->_zoom->root removeFromSuperlayer];
      self->rebuilt = YES;
      [self draw:CACurrentMediaTime()];
    });
    askPictures();
  }];
}

/// Hands the zoom's windows back to the cards, which gain their titles: its pictures dissolve into them.
- (void)dropZoom:(NSString *)why {
  OverviewZoom *old = _zoom;
  if (!old) return;
  if (!_opening) note(display, [NSString stringWithFormat:@"dropped(%@)", why]);
  BOOL seen = old->root.superlayer != nil;
  BOOL opened = _opening;
  [self cancel:why];
  if (!seen) return;
  _leaving = old;
  overviewQuietly(^{
    [self->_root.layer addSublayer:old->root];
    [old follow:self->board];
    overviewAnimate(overviewFade(old->root, 0), old->root, @"leaves", OVERVIEW_DISSOLVE, nil);
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, OVERVIEW_DISSOLVE * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [old->root removeFromSuperlayer];
    if (self->_leaving == old) self->_leaving = nil;
  });
  if (opened) askPictures();
}

/// Lays a zoom over the cards it takes to the desktop: the one the Overview opened with while its windows are where it
/// left them, or a new one. Returns whether one is there; `shown` is how much of the Overview it leaves from.
- (BOOL)liftTo:(NSArray<NSString *> *)how lands:(NSDictionary<NSNumber *, NSValue *> *)lands moving:(NSSet<NSNumber *> *)moving active:(NSInteger)active shown:(double *)shown {
  BOOL returns = how[1].length > 0, parks = how[5].length > 0;
  uint64_t focus = strtoull(how[3].UTF8String, NULL, 10);
  BOOL runs = _opening || (_zoom && _zoom->root.superlayer && self.fading.layer.animationKeys.count);
  *shown = runs ? self.progress : 1;
  if (_zoom && !_zoom->square && returns && !_zoom->carried && (parks || [_zoom landsAsIs])) {
    [_zoom focus:focus];
    note(display, @"close(surface)");
  } else {
    if (active >= (NSInteger)board->strips.count) return NO;
    NSDictionary *from = runs ? _zoom.frames : nil;
    OverviewZoom *next = [OverviewZoom of:board->strips[active] canvas:canvas origin:frame.origin focus:focus lands:lands moving:moving parks:parks];
    if (!next) return NO;
    BOOL kept = _keepsGlass;
    double was = *shown;
    [self cancel:@"exit"];
    _zoom = next;
    if (from) {
      [next start:from at:was];
      _keepsGlass = kept;
      self.fading.alphaValue = was;
    }
    counts.closings++;
    note(display, [NSString stringWithFormat:@"close(preview,surface:%@)", returns ? @"moved" : @"none"]);
  }
  _opening = _starts = NO;
  overviewQuietly(^{
    if (!self->covers && !self->_keepsGlass) {
      // The glass goes on coming in until it hides the parked windows; only the cards leave.
      OverviewSpring rest = overviewSpring(0, 1, ZOOM);
      if (runs) [self fadeGlass:1 lead:0 spring:&rest];
      self->_keepsGlass = YES;
      self->view.alphaValue = *shown;
    }
    if (!self->_zoom->root.superlayer) [self->_zoom cover:self->canvas at:*shown];
    self->canvas->lifted = self->_zoom.windows;
    [self->canvas draw:self->board rebuilt:NO];
    [self->_root.layer addSublayer:self->_zoom->root];
  });
  return YES;
}

- (BOOL)lift:(NSArray<NSString *> *)how lands:(NSDictionary<NSNumber *, NSValue *> *)lands moving:(NSSet<NSNumber *> *)moving active:(NSInteger)active {
  double shown = 1;
  if (_opening || ![self liftTo:how lands:lands moving:moving active:active shown:&shown]) return NO;
  _step++;
  [self chaseFrom:shown];
  return YES;
}

- (void)close:(NSArray<NSString *> *)how lands:(NSDictionary<NSNumber *, NSValue *> *)lands moving:(NSSet<NSNumber *> *)moving active:(NSInteger)active {
  double shown = 1;
  BOOL byHand = held, animates = how[2].length > 0;
  if (byHand && !_opening && _zoom) {
    // The fingers' own zoom goes on: its windows were read when they lifted them.
    shown = 0;
  } else if (!how[0].length || defi_overlay_strip_moves(display) || ![self liftTo:how lands:lands moving:moving active:active shown:&shown]) {
    // A strip already on its way: a zoom would land where its windows no longer are, over their motion.
    note(display, animates ? @"close(dissolve)" : @"close(cut)");
    if (animates) [self fadeOut]; else [self hide];
    return;
  }
  OverviewSpring spring = byHand ? overviewSpring(how[6].doubleValue, how[7].doubleValue, RELEASE) : overviewSpring(0, 1, ZOOM);
  // After a few seconds open the compositor holds a zoom's first frame for 40 to 70 ms; one that already moves goes on.
  double lead = shown == 1 && !byHand ? self.lead : 0;
  _step++;
  _opening = _starts = NO;
  [self stopChase];
  [_zoom run:NO lead:lead spring:spring];
  [self fadeGlass:0 lead:lead spring:&spring];
  defi_motion_span("overview-zoom", spring.seconds, lead);
  defi_overlay_set_moving(YES, display, MOVES_ZOOM);
  uint32_t here = display;
  uint64_t step = _step;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (spring.seconds + lead) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (self->_step == step) defi_overlay_set_moving(NO, here, MOVES_ZOOM);
  });
  BOOL dissolves = _keepsGlass || _zoom->square;
  [self after:(_keepsGlass ? spring.nearly : spring.seconds) + lead do:^{ if (dissolves) [self dissolve]; else [self fadeBars]; }];
}

- (void)hold:(double)progress {
  if (!_zoom) return;
  if (_starts) { _starts = NO; _step++; [self covered]; }
  _wanted = progress;
  if (_chase) return;
  _chase = [self.screen displayLinkWithTarget:self selector:@selector(chase:)];
  float rate = self.rate;
  _chase.preferredFrameRateRange = CAFrameRateRangeMake(MIN(80, rate), rate, rate);
  [_chase addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)chaseFrom:(double)progress { [self stopChase]; _shown = _wanted = progress; }
- (void)stopChase { [_chase invalidate]; _chase = nil; }

/// Trackpad events come at 60 Hz: drawn as they come, a 120 Hz display would show each pose twice.
- (void)chase:(CADisplayLink *)link {
  if (_shown == _wanted) return;
  double next = _wanted + (_shown - _wanted) * exp(-MAX(link.targetTimestamp - link.timestamp, 0) / 0.014);
  _shown = fabs(next - _wanted) < 0.0005 ? _wanted : next;
  [_zoom hold:_shown];
  [self fadeGlass:_shown lead:0 spring:NULL];
  [CATransaction flush];
}

/// The fingers took a closing back.
- (void)restore:(OverviewSpring)spring {
  if (_opening || !_zoom) return;
  _step++;
  [self stopChase];
  [_zoom run:YES lead:0 spring:spring];
  [self fadeGlass:1 lead:0 spring:&spring];
  defi_motion_span("overview-zoom", spring.seconds, 0);
  [self after:spring.seconds do:^{
    overviewQuietly(^{
      [self cancel:@"restored"];
      self->rebuilt = YES;
      [self draw:CACurrentMediaTime()];
    });
  }];
}

- (void)fadeOut {
  [self cancel:@"fade-out"];
  [self dissolve];
}

/// Fades the whole panel, from what it shows.
- (void)dissolve {
  _step++;
  overviewQuietly(^{
    self->window.opaque = NO;
    self->window.backgroundColor = NSColor.clearColor;
    self->window.ignoresMouseEvents = YES;
    overviewAnimate(overviewFade(self->_root.layer, 0), self->_root.layer, @"fade", OVERVIEW_FADE, [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]);
  });
  [self after:OVERVIEW_FADE do:^{ [self hide]; }];
}

- (void)yield {
  if (_zoom && _zoom->root.superlayer && window.visible) [self dissolve];
}

/// The zoom landed: the windows show at once, and only the menu bar and the Dock fade in. A fade of the whole wallpaper
/// kept still pictures over a strip that a next command already moved.
- (void)fadeBars {
  CALayer *cover = self.barsCover;
  if (!cover) { [self hide]; return; }
  overviewQuietly(^{
    self->window.opaque = NO;
    self->window.backgroundColor = NSColor.clearColor;
    self->window.ignoresMouseEvents = YES;
    self->_root.layer.backgroundColor = NSColor.clearColor.CGColor;
    self->_desktop.hidden = YES;
    [self->_zoom->root removeFromSuperlayer];
    self->_bars = cover;
    [self->_root.layer addSublayer:cover];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    cover.opacity = 0;
    overviewAnimate(fade, cover, @"fade", OVERVIEW_FADE, [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]);
  });
  [self after:OVERVIEW_FADE do:^{ [self hide]; }];
}

/// The wallpaper where macOS keeps the menu bar and the Dock; nil without one, or when a window reaches there: the
/// wallpaper would flash over it.
- (CALayer *)barsCover {
  id wallpaper = covers ? _desktop.layer.contents : nil;
  if (!wallpaper) return nil;
  CGRect all = _root.bounds, inside = CGRectOffset(visible, -frame.origin.x, -frame.origin.y);
  CGRect bars[] = {
    CGRectMake(0, 0, all.size.width, inside.origin.y), CGRectMake(0, CGRectGetMaxY(inside), all.size.width, all.size.height - CGRectGetMaxY(inside)),
    CGRectMake(0, inside.origin.y, inside.origin.x, inside.size.height),
    CGRectMake(CGRectGetMaxX(inside), inside.origin.y, all.size.width - CGRectGetMaxX(inside), inside.size.height),
  };
  CALayer *cover = [CALayer layer];
  cover.frame = all;
  cover.geometryFlipped = YES;
  // The bars do not overlap: each fades by itself, without a pass over the whole screen.
  cover.allowsGroupOpacity = NO;
  for (int i = 0; i < 4; i++) {
    if (bars[i].size.width < 1 || bars[i].size.height < 1) continue;
    for (OverviewZoomed *item in _zoom->items) if (CGRectIntersectsRect(CGRectInset(bars[i], 0.5, 0.5), item->native)) return nil;
    CALayer *clip = [CALayer layer], *picture = [CALayer layer];
    clip.frame = bars[i];
    clip.masksToBounds = YES;
    picture.frame = CGRectOffset(all, -bars[i].origin.x, -bars[i].origin.y);
    picture.contents = wallpaper;
    picture.contentsGravity = kCAGravityResizeAspectFill;
    picture.masksToBounds = YES;
    [clip addSublayer:picture];
    [cover addSublayer:clip];
  }
  return cover.sublayers.count ? cover : nil;
}

- (void)hide {
  [self cancel:@"hide"];
  [self stopFrames];
  _drawn = 0;
  board = [OverviewBoard new];
  [window orderOut:nil];
  overviewQuietly(^{
    [self->canvas forget];
    [self->canvas showDesktop:nil fades:NO];
    self->_desktop.layer.contents = nil;
  });
}
@end

#pragma mark Pictures

/// Has the captures take these windows, and the desktops. `shown`: their cards are in view.
static void wantPictures(NSArray<NSNumber *> *windows, BOOL shown) {
  NSDictionary<NSNumber *, NSValue *> *frames = overviewFramesOf(windows);
  NSMutableArray<NSString *> *rows = [NSMutableArray new];
  for (NSNumber *window in windows) {
    OverviewWindow *w = overviewShown->windows[window];
    if (w && frames[window]) [rows addObject:[@[window.stringValue, @(w->pid).stringValue, w->app, defi_frame(frames[window].rectValue), shown ? @"0" : @"1"] componentsJoinedByString:FIELD]];
  }
  NSData *text = [[rows componentsJoinedByString:ROW] dataUsingEncoding:NSUTF8StringEncoding];
  NSData *on = [[panels.allKeys componentsJoinedByString:@","] dataUsingEncoding:NSUTF8StringEncoding];
  defi_capture_overview(text.bytes, text.length, on.bytes, on.length, shown);
}

/// Whether it is another one than the card had.
static BOOL putPicture(NSNumber *window, id contents) {
  OverviewPicture *old = overviewShown->pictures[window];
  if (old && old->contents == contents) return NO;
  OverviewPicture *picture = [OverviewPicture new];
  picture->contents = contents;
  // A window without a CGImage has an IOSurface.
  CFTypeRef pixels = (__bridge CFTypeRef)contents;
  picture->size = CFGetTypeID(pixels) == IOSurfaceGetTypeID() ? CGSizeMake(IOSurfaceGetWidth((IOSurfaceRef)pixels), IOSurfaceGetHeight((IOSurfaceRef)pixels))
    : CGSizeMake(CGImageGetWidth((CGImageRef)pixels), CGImageGetHeight((CGImageRef)pixels));
  id blur = nil;
  CGSize card = CGSizeZero;
  if (defi_kept_picture(window.unsignedIntValue, &blur, &card) == contents && blur) { picture->blur = blur; picture->asked = YES; picture->reused = card; }
  else picture->blur = old ? old->blur : nil;
  overviewShown->pictures[window] = picture;
  return YES;
}

static void keepPicture(NSNumber *window, id contents) {
  static BOOL draws;
  if (!putPicture(window, contents)) return;
  counts.received++;
  double at = (CACurrentMediaTime() - openedAt) * 1000;
  if (!firstPicture) firstPicture = at;
  lastPicture = at;
  for (OverviewPanel *p in panels.allValues) [p arrived:window.unsignedLongLongValue];
  if (draws) return;
  // Those of one capture come together: one drawing shows them all.
  draws = YES;
  dispatch_async(dispatch_get_main_queue(), ^{
    draws = NO;
    for (OverviewPanel *p in panels.allValues) [p refresh];
  });
}

/// Gives the opening cards the pictures kept, before anything is drawn: later they would fade in over the zoom.
static void putKeptPictures(void) {
  for (OverviewPanel *p in panels.allValues) for (OverviewStrip *strip in p->board->strips) for (OverviewCard *card in strip->cards) {
    id kept = defi_kept_picture((uint32_t)card->window, NULL, NULL);
    if (kept && overviewShown->windows[@(card->window)]) putPicture(@(card->window), kept);
  }
}

/// The cards now shown, and those without a picture. A window is asked for once each time the Overview opens, so none
/// changes under the eye.
static void askPictures(void) {
  if (!isOpen) return;
  uint64_t now = session;
  NSMutableArray<NSNumber *> *wanted = [NSMutableArray new];
  for (OverviewPanel *p in panels.allValues) {
    for (OverviewStrip *strip in p->board->strips) {
      for (OverviewCard *card in strip->cards) {
        NSNumber *window = @(card->window);
        BOOL seen = CGRectIntersectsRect(card->now, CGRectIntersection(strip->now, p->canvas->bounds));
        if ([asked containsObject:window] || (!seen && overviewShown->pictures[window])) continue;
        [asked addObject:window];
        [wanted addObject:window];
        defi_capture_picture((uint32_t)card->window, card->rest.size, ^(CGImageRef image) {
          if (image && session == now && overviewShown->windows[window]) keepPicture(window, (__bridge id)image);
        });
      }
    }
  }
  if (wanted.count) wantPictures(overviewShown->style.previews ? wanted : @[], YES);
}

#pragma mark The app

/// Finds how an app is called: its names, the keywords of its bundle, and the names it gives Siri.
static void nameApp(NSString *app, pid_t pid) {
  NSRunningApplication *running = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
  NSMutableArray<NSString *> *names = [NSMutableArray new], *words = [NSMutableArray new];
  void (^add)(NSMutableArray *, id) = ^(NSMutableArray<NSString *> *to, id text) {
    if (![text isKindOfClass:NSString.class] || ![text length]) return;
    for (NSString *known in to) if ([known.lowercaseString isEqual:[text lowercaseString]]) return;
    [to addObject:defi_field(text)];
  };
  add(names, running.localizedName);
  NSURL *url = running.bundleURL ?: (app.length ? [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:app] : nil);
  add(names, url.URLByDeletingPathExtension.lastPathComponent);
  NSBundle *bundle = url ? [NSBundle bundleWithURL:url] : nil;
  for (NSDictionary *info in @[bundle.localizedInfoDictionary ?: @{}, bundle.infoDictionary ?: @{}]) {
    add(names, info[@"CFBundleDisplayName"]);
    add(names, info[@"CFBundleName"]);
    add(words, info[@"MDItemKeywords"]);
  }
  id others = bundle.infoDictionary[@"INAlternativeAppNames"];
  for (NSDictionary *other in [others isKindOfClass:NSArray.class] ? others : @[]) {
    NSString *name = [other isKindOfClass:NSDictionary.class] ? other[@"INAlternativeAppName"] : nil;
    if ([name isKindOfClass:NSString.class] && name.length) add(words, [bundle localizedStringForKey:name value:@"" table:@"InfoPlist"]);
  }
  defi_post([@[@"overview-names" FIELD, defi_field(app), ROW, [names componentsJoinedByString:FIELD], ROW, [words componentsJoinedByString:FIELD]] componentsJoinedByString:@""]);
}

/// The key window of the active app gets the keys, and input methods with them.
static void focusField(BOOL activate) {
  if (!isOpen) return;
  OverviewPanel *p = panels[@(overviewShown->selectedDisplay)] ?: panels.allValues.firstObject;
  if (!p) return;
  // Over a fullscreen Space, activating would switch to the desktop: the event tap types instead.
  if (activate && !NSApp.active && !defi_fullscreen_displays().count) {
    [NSApp activate];
    AXUIElementRef app = AXUIElementCreateApplication(getpid());
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute, kCFBooleanTrue);
    CFRelease(app);
  }
  for (OverviewPanel *other in panels.allValues) {
    if (other == p) continue;
    [other->field discard];
    other->window->allowsKey = NO;
  }
  p->window->allowsKey = YES;
  [p->window makeKeyAndOrderFront:nil];
  [p->window makeFirstResponder:p->field];
  noteTyping();
}

static void giveBackKeys(void) {
  pid_t app = previousApp;
  previousApp = 0;
  resignFields();
  if (!app || !NSApp.active) return;
  if ([[NSRunningApplication runningApplicationWithProcessIdentifier:app] activateWithOptions:0]) return;
  AXUIElementRef ref = AXUIElementCreateApplication(app);
  AXUIElementSetAttributeValue(ref, kAXFrontmostAttribute, kCFBooleanTrue);
  CFRelease(ref);
}

/// Keeps a panel for each display the brain named.
static void makePanels(void) {
  NSMutableArray<OverviewPanel *> *reshaped = [NSMutableArray new];
  NSMutableDictionary *next = [NSMutableDictionary new];
  for (NSArray<NSString *> *row in displays) {
    OverviewPanel *old = panels[@(row[0].longLongValue)];
    CGRect all = CGRectZero;
    double v[4] = {0};
    if (sscanf(row[1].UTF8String, "%lf,%lf,%lf,%lf", v, v + 1, v + 2, v + 3) == 4) all = CGRectMake(v[0], v[1], v[2], v[3]);
    BOOL same = old && CGRectEqualToRect(old->frame, all) && old->covers == (row[3].length > 0);
    if (same && sscanf(row[2].UTF8String, "%lf,%lf,%lf,%lf", v, v + 1, v + 2, v + 3) == 4) {
      old->visible = CGRectMake(v[0], v[1], v[2], v[3]);
      old->canvas->laid = v[2];
      [old placeField:NO];
    }
    OverviewPanel *panel = same ? old : [[OverviewPanel alloc] initWith:row];
    if (!same && old && isOpen) {
      panel->board = old->board;
      panel->motion = old->motion;
      [reshaped addObject:panel];
    }
    next[@(row[0].longLongValue)] = panel;
  }
  for (NSNumber *display in panels) if (next[display] != panels[display]) [panels[display] hide];
  panels = next;
  for (OverviewPanel *p in reshaped) [p reopen];
  if (reshaped.count) focusField(NO);
}

static void picturesArrived(void) { for (OverviewPanel *p in panels.allValues) [p showDesktop]; }

static void setUp(void) {
  if (panels) return;
  panels = [NSMutableDictionary new];
  overviewShown = [OverviewShown new];
  history = [NSMutableArray new];
  asked = [NSMutableSet new];
  uncovered = [NSMutableSet new];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:DefiPicturesArrived object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { picturesArrived(); }];
  [center addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { focusField(NO); }];
  [center addObserverForName:@"DefiOverviewIcons" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
    if (isOpen) for (OverviewPanel *p in panels.allValues) { p->rebuilt = YES; [p refresh]; }
  }];
  [center addObserverForName:@"DefiOverviewBlurs" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
    if (isOpen) for (OverviewPanel *p in panels.allValues) { p->moved = YES; [p refresh]; }
  }];
  // macOS runs out of memory: a closed Overview keeps nothing, and its next opening makes the panels again.
  static dispatch_source_t pressure;
  pressure = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
  dispatch_source_set_event_handler(pressure, ^{
    if (isOpen) return;
    for (OverviewPanel *p in panels.allValues) [p hide];
    panels = [NSMutableDictionary new];
    [overviewShown->pictures removeAllObjects];
  });
  dispatch_resume(pressure);
  [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil queue:NSOperationQueue.mainQueue
    usingBlock:^(NSNotification *n) { for (OverviewPanel *p in panels.allValues) [p placeField:NO]; }];
}

#pragma mark Orders

/// Orders wait here for `commit`, which draws them in one frame.
static NSMutableArray<dispatch_block_t> *pending;

static void order(dispatch_block_t work) {
  if (!pending) pending = [NSMutableArray new];
  [pending addObject:work];
}

void defi_overview_commit(void) {
  NSArray<dispatch_block_t> *all = pending;
  pending = nil;
  if (!all.count) return;
  dispatch_async(dispatch_get_main_queue(), ^{
    setUp();
    overviewQuietly(^{
      for (dispatch_block_t work in all) work();
      if (isOpen) for (OverviewPanel *p in panels.allValues) if (p->rebuilt || p->moved || p->ticks) [p refresh];
      if (isOpen) askPictures();
    });
  });
}

static void rebuildAll(void) { for (OverviewPanel *p in panels.allValues) p->rebuilt = YES; }

/// macOS's own question; its answer comes with the next options.
void defi_overview_ask_capture(void) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ CGRequestScreenCaptureAccess(); });
}

void defi_overview_prepare(const uint8_t *text, size_t count) {
  NSString *rows = defi_string(text, count);
  order(^{
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *row in rows.length ? [rows componentsSeparatedByString:ROW] : @[]) [out addObject:[row componentsSeparatedByString:FIELD]];
    displays = out;
    makePanels();
    picturesArrived();
  });
}

void defi_overview_windows(const uint8_t *text, size_t count) {
  NSString *rows = defi_string(text, count);
  order(^{
    static NSMutableSet<NSString *> *named;
    if (!named) named = [NSMutableSet new];
    NSMutableDictionary<NSNumber *, OverviewWindow *> *next = [NSMutableDictionary new];
    NSDictionary *known = overviewShown->windows;
    NSMutableArray<NSNumber *> *new = [NSMutableArray new];
    for (NSString *row in rows.length ? [rows componentsSeparatedByString:ROW] : @[]) {
      NSArray<NSString *> *f = [row componentsSeparatedByString:FIELD];
      OverviewWindow *w = [OverviewWindow new];
      w->pid = f[1].intValue;
      w->floating = f[2].length > 0;
      w->app = f[3];
      w->title = f[4];
      NSNumber *window = @(strtoull(f[0].UTF8String, NULL, 10));
      next[window] = w;
      (void)[overviewShown iconOf:w];
      if (!known[window]) [new addObject:window];
      if ([named containsObject:w->app]) continue;
      [named addObject:w->app];
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ nameApp(w->app, w->pid); });
    }
    overviewShown->windows = next;
    // Taken ahead of the opening, which shows what is there.
    if (!isOpen && new.count && overviewShown->style.previews) wantPictures(new, NO);
    for (NSNumber *window in overviewShown->pictures.allKeys) if (!next[window]) [overviewShown->pictures removeObjectForKey:window];
    rebuildAll();
  });
}

void defi_overview_style(const uint8_t *text, size_t count) {
  NSArray<NSString *> *f = [defi_string(text, count) componentsSeparatedByString:FIELD];
  if (f.count != 11) return;
  order(^{
    OverviewStyle s = {
      .radius = MAX(f[0].doubleValue, 0), .animates = f[1].length > 0, .searchBar = f[2].length > 0, .previews = f[3].length > 0, .bordered = f[4].length > 0,
      .width = f[5].doubleValue, .active = (uint32_t)f[6].longLongValue, .floating = (uint32_t)f[7].longLongValue, .inactive = (uint32_t)f[8].longLongValue,
      .dim = f[9].floatValue, .outside = f[10].length > 0,
    };
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast) {
      if (s.active >> 24) s.active |= 0xff000000;
      if (s.floating >> 24) s.floating |= 0xff000000;
      if (s.dim > 0) s.dim = MAX(s.dim, 0.3);
    }
    overviewShown->style = s;
    for (OverviewPanel *p in panels.allValues) [p placeField:NO];
    rebuildAll();
  });
}

void defi_overview_board(const uint8_t *text, size_t count) {
  OverviewBoard *board = [OverviewBoard read:defi_string(text, count)];
  order(^{
    OverviewPanel *p = panels[@(board->display)];
    if (!p) { makePanels(); p = panels[@(board->display)]; }
    if (!p) return;
    p->board = board;
    p->rebuilt = YES;
  });
}

void defi_overview_motion(const double *numbers, size_t count) {
  if (count < 12) return;
  OverviewMotion *m = [OverviewMotion new];
  uint32_t display = (uint32_t)numbers[0];
  m->zoom = numbers[1];
  m->morphs = numbers[2] != 0;
  m->start = numbers[3];
  m->stiffness = numbers[4];
  m->damping = numbers[5];
  memcpy(&m->row, numbers + 6, sizeof m->row);
  memcpy(&m->pan, numbers + 9, sizeof m->pan);
  m->strips = [NSMutableData dataWithBytes:numbers + 12 length:(count - 12) / 3 * sizeof(OverviewAxis)];
  order(^{
    OverviewPanel *p = panels[@(display)];
    if (!p) { makePanels(); p = panels[@(display)]; }
    if (!p) return;
    p->motion = m;
    p->moved = YES;
  });
}

void defi_overview_select(uint64_t window, uint64_t display) {
  order(^{
    overviewShown->selected = window;
    overviewShown->selectedDisplay = (uint32_t)display;
    for (OverviewPanel *p in panels.allValues) { [p->view selectionChanged]; p->rebuilt = YES; }
  });
}

void defi_overview_filter(const uint8_t *text, size_t count) {
  NSArray<NSString *> *f = [defi_string(text, count) componentsSeparatedByString:FIELD];
  if (f.count != 4) return;
  order(^{
    BOOL same = [overviewShown->query isEqual:f[0]];
    overviewShown->query = f[0];
    overviewShown->matches = f[1].integerValue;
    NSMutableSet *out = [NSMutableSet new];
    for (NSString *window in f[3].length ? [f[3] componentsSeparatedByString:@","] : @[]) [out addObject:@(strtoull(window.UTF8String, NULL, 10))];
    overviewShown->dimmed = out;
    for (OverviewPanel *p in panels.allValues) { [p filter]; p->moved = YES; }
    OverviewPanel *p = panels[@(f[2].longLongValue)];
    if (same || !isOpen || !p) return;
    NSUInteger matches = overviewShown->matches;
    NSString *said = !f[0].length ? @"Filter cleared" : !matches ? @"No matches" : matches == 1 ? @"1 match" : [NSString stringWithFormat:@"%lu matches", matches];
    NSAccessibilityPostNotificationWithUserInfo(p->view, NSAccessibilityAnnouncementRequestedNotification,
      @{NSAccessibilityAnnouncementKey: said, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh)});
  });
}

void defi_overview_carry(uint64_t window, double width, double height) {
  order(^{
    if (window) for (OverviewPanel *p in panels.allValues) [p dropZoom:@"drag"];
    overviewShown->carried = window;
    overviewShown->carriedSize = CGSizeMake(width, height);
    if (window) dragPoint = pointerNow();
    rebuildAll();
  });
}

void defi_overview_hint(const double *numbers, size_t count) {
  double hint[4] = {0};
  uint32_t display = count == 5 ? (uint32_t)numbers[0] : 0;
  if (count == 5) memcpy(hint, numbers + 1, sizeof hint);
  double a = hint[0], b = hint[1], c = hint[2], d = hint[3];
  order(^{
    for (OverviewPanel *p in panels.allValues) {
      BOOL here = p->display == display;
      double now[4] = {here ? a : 0, b, c, d};
      memcpy(p->canvas->hint, now, sizeof now);
      p->moved = YES;
    }
  });
}

void defi_overview_ticks(uint64_t display, uint64_t on) { order(^{ if (panels[@(display)]) panels[@(display)]->ticks = on != 0; }); }

void defi_overview_open(uint64_t number, uint64_t byHand) {
  order(^{
    session = number;
    makePanels();
    isOpen = YES;
    held = NO;
    openedAt = CACurrentMediaTime();
    firstPicture = lastPicture = 0;
    counts.frames = counts.intervals = counts.late = counts.received = 0;
    counts.seconds = counts.spent = counts.gap = 0;
    [asked removeAllObjects];
    [uncovered addObjectsFromArray:panels.allKeys];
    // The pictures kept show at once; those of the zoomed windows must be there before it is made.
    for (OverviewPanel *p in panels.allValues) if (p->board->strips.count) overviewPlace(p->board, p->motion, CACurrentMediaTime());
    putKeptPictures();
    askPictures();
    for (OverviewPanel *p in panels.allValues) if (p->board->strips.count) [p open:byHand]; else [uncovered removeObject:@(p->display)];
    pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    previousApp = front > 0 && front != getpid() ? front : 0;
    focusField(YES);
    if (byHand) {
      held = YES;
      coveredByHand = !uncovered.count;
      return;
    }
    if (!uncovered.count) defi_post([NSString stringWithFormat:@"overview-covered\x1f%llu", session]);
    // Out of the transaction this runs in, which holds back every flush: a drawable presented before its layer reached
    // the compositor reports half a second late.
    dispatch_async(dispatch_get_main_queue(), ^{
      // New pictures and panels upload before the zoom's clock starts.
      [CATransaction flush];
      for (OverviewPanel *p in panels.allValues) [p startWhenShown];
    });
  });
}

/// What `Overview.closing_text` says: how, then for each display its active workspace and where its windows land.
static void eachLanding(NSString *text, void (^each)(OverviewPanel *, NSArray<NSString *> *how, NSDictionary *lands, NSSet *moving, NSInteger active)) {
  NSArray<NSString *> *rows = [text componentsSeparatedByString:ROW], *how = [rows[0] componentsSeparatedByString:FIELD];
  NSMutableDictionary<NSNumber *, NSArray *> *found = [NSMutableDictionary new];
  NSMutableDictionary *lands = nil;
  NSMutableSet *moving = nil;
  for (NSUInteger i = 1; i < rows.count; i++) {
    NSArray<NSString *> *f = [rows[i] componentsSeparatedByString:FIELD];
    if ([f[0] isEqual:@"m"]) {
      found[@(f[1].longLongValue)] = @[lands = [NSMutableDictionary new], moving = [NSMutableSet new], @(f[2].integerValue)];
      continue;
    }
    NSNumber *window = @(strtoull(f[1].UTF8String, NULL, 10));
    double v[4] = {0};
    sscanf(f[2].UTF8String, "%lf,%lf,%lf,%lf", v, v + 1, v + 2, v + 3);
    lands[window] = @(CGRectMake(v[0], v[1], v[2], v[3]));
    if (f[3].length) [moving addObject:window];
  }
  for (OverviewPanel *p in panels.allValues) {
    NSArray *here = found[@(p->display)];
    each(p, how, here[0] ?: @{}, here[1] ?: [NSSet set], here ? [here[2] integerValue] : NSIntegerMax);
  }
}

void defi_overview_lift(const uint8_t *text, size_t count) {
  NSString *said = defi_string(text, count);
  order(^{
    // Every display follows the fingers, or none does.
    __block BOOL all = isOpen;
    eachLanding(said, ^(OverviewPanel *p, NSArray<NSString *> *how, NSDictionary *lands, NSSet *moving, NSInteger active) {
      all = [p lift:how lands:lands moving:moving active:active] && all;
    });
    held = all;
    if (!all) for (OverviewPanel *p in panels.allValues) { overviewQuietly(^{ [p cancel:@"none"]; p->rebuilt = YES; }); }
  });
}

void defi_overview_hold(double progress) { order(^{ if (held) for (OverviewPanel *p in panels.allValues) [p hold:progress]; }); }

void defi_overview_release(double velocity, double left) {
  order(^{
    if (!held) return;
    held = NO;
    for (OverviewPanel *p in panels.allValues) [p finish:overviewSpring(velocity, left, RELEASE) lead:0];
    if (coveredByHand) defi_post([NSString stringWithFormat:@"overview-covered\x1f%llu", session]);
    coveredByHand = NO;
  });
}

void defi_overview_restore(double velocity, double left) {
  order(^{
    if (!held) return;
    held = NO;
    coveredByHand = NO;
    for (OverviewPanel *p in panels.allValues) [p restore:overviewSpring(velocity, left, RELEASE)];
  });
}

void defi_overview_fade_out(void) { order(^{ for (OverviewPanel *p in panels.allValues) [p fadeOut]; }); }

/// The daemon focuses the window chosen: no other app gets the keys back.
void defi_overview_choose(void) {
  order(^{
    resignFields();
    previousApp = 0;
  });
}

void defi_overview_close(const uint8_t *text, size_t count) {
  NSString *said = defi_string(text, count);
  order(^{
    if (!isOpen) return;
    isOpen = NO;
    coveredByHand = NO;
    giveBackKeys();
    for (OverviewPanel *p in panels.allValues) [p stopFrames];
    eachLanding(said, ^(OverviewPanel *p, NSArray<NSString *> *how, NSDictionary *lands, NSSet *moving, NSInteger active) {
      [p close:how lands:lands moving:moving active:active];
    });
    held = NO;
    // The pictures stay for the zoom out and its fade only.
    uint64_t closed = session;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (overviewSpring(0, 1, ZOOM).seconds + OVERVIEW_FADE + 0.5) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (isOpen || session != closed) return;
      for (OverviewPanel *p in panels.allValues) if (p->window.visible) [p hide];
      [overviewShown->pictures removeAllObjects];
      picturesArrived();
    });
  });
}

void defi_overview_yield(uint32_t display) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (isOpen) return;
    for (OverviewPanel *p in panels.allValues) if (p->display == display) [p yield];
  });
}

/// The pointer, in global points.
void defi_overview_pointer(double *x, double *y) {
  CGEventRef event = CGEventCreate(NULL);
  CGPoint p = CGEventGetLocation(event);
  CFRelease(event);
  *x = p.x;
  *y = p.y;
}

/// What `status` says of the panels.
uint64_t defi_overview_report(void) {
  __block NSString *said;
  defi_on_main(^{
    double hz = counts.seconds > 0 ? counts.intervals / counts.seconds : 0, mean = counts.frames ? counts.spent * 1000 / counts.frames : 0;
    said = [NSString stringWithFormat:@"overviewPanels=%lu overviewRetainedPanels=%lu overviewPreviews=%lu overviewFirstPreviewMs=%@ overviewLastPreviewMs=%@ "
      @"overviewReceivedPreviews=%lu overviewRender=%.1fHz/frames:%lu/late:%lu/maxGapMs:%.2f/meanFrameMs:%.2f overviewSurfaceTransitions=%lu "
      @"overviewSurfaceFallbacks=%lu overviewPreviewClosings=%lu overviewOpenings=%@",
      isOpen ? panels.count : 0, panels.count, overviewShown ? overviewShown->pictures.count : 0, firstPicture ? [NSString stringWithFormat:@"%.0f", firstPicture] : @"none",
      lastPicture ? [NSString stringWithFormat:@"%.0f", lastPicture] : @"none", counts.received, hz, counts.frames, counts.late, counts.gap * 1000, mean,
      counts.zooms, counts.fallbacks, counts.closings, history.count ? [history componentsJoinedByString:@"|"] : @"none"];
  });
  return defi_answer(said);
}
