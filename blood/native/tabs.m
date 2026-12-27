// The rails of app icons beside tabbed columns, the name of the tab under the pointer, and the list a tab switch opens.
// The brain sends the rails; everything the pointer or time does to them happens here.
#import "borders.h"
#import <os/lock.h>

static const double WIDE = 20, RESERVE = 24, ICON = 14, ICON_GAP = 4, INSET = 3, DISC = 18;
/// Room around the rail that still takes the pointer.
static const double HIT = 4;
static const double LABEL_HEIGHT = 28, SWITCH_LASTS = 0.8;
static const NSWindowCollectionBehavior DESKTOP_ONLY =
  NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorTransient;

static NSPanel *railPanel(NSWindowLevel level, Class class) {
  NSPanel *panel = [[class alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered defer:NO];
  // Recordings and screen sharing show it, as they show the overlay that draws it in motion.
  return defi_ring_panel(panel, level, NSWindowSharingReadOnly, DESKTOP_ONLY);
}

static CGImageRef iconOf(pid_t pid) {
  static NSCache<NSNumber *, id> *icons;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ icons = [NSCache new]; });
  id kept = [icons objectForKey:@(pid)];
  if (kept) return (__bridge CGImageRef)kept;
  CGRect size = CGRectMake(0, 0, 64, 64);
  CGImageRef icon = [[NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon CGImageForProposedRect:&size context:nil hints:nil];
  if (icon) [icons setObject:(__bridge id)icon forKey:@(pid)];
  return icon;
}

#pragma mark Drawing a rail

/// The colours of the current appearance: each is a grey and its opacity.
typedef struct { double fill, solid, edge, line, shadow, label, disc, quietDisc, dot, icon; } Look;

static os_unfair_lock lookLock = OS_UNFAIR_LOCK_INIT;
static Look shared;
static BOOL hasLook;

static Look lookOf(NSAppearance *appearance) {
  BOOL dark = [[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
  NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
  BOOL contrast = workspace.accessibilityDisplayShouldIncreaseContrast, opaque = contrast || workspace.accessibilityDisplayShouldReduceTransparency;
  return (Look){
    // The rail sits on the wallpaper, so it brings its own backdrop, as a page control does.
    .fill = dark ? 0.17 : 0.985, .solid = opaque ? 1 : 0.93, .edge = dark ? 1 : 0, .line = dark ? (contrast ? 0.5 : 0.13) : contrast ? 0.45 : 0.09,
    .shadow = dark ? 0.45 : 0.16, .label = dark ? 1 : 0, .disc = contrast ? 0.3 : dark ? 0.2 : 0.12, .quietDisc = contrast ? 0.18 : dark ? 0.1 : 0.06,
    .dot = contrast ? 0.45 : 0.25, .icon = contrast ? 0.75 : 0.5,
  };
}

static Look takeLook(NSAppearance *appearance) {
  Look look = lookOf(appearance);
  os_unfair_lock_lock(&lookLock);
  shared = look;
  hasLook = YES;
  os_unfair_lock_unlock(&lookLock);
  return look;
}

static CGColorRef grey(double white, double alpha) { return CGColorCreateGenericGrayGamma2_2(white, alpha); }

static double railHeight(NSUInteger tabs) { return tabs ? 2 * INSET + tabs * ICON + (tabs - 1) * ICON_GAP : 0; }

/// Of each tab, the first on top, from the rail's bottom.
static CGRect iconPlace(NSUInteger tabs, NSUInteger i) { return CGRectMake(INSET, railHeight(tabs) - INSET - ICON - i * (ICON + ICON_GAP), ICON, ICON); }

/// Centred in the room the column keeps left of its window.
CGRect defi_tab_rail_frame(NSUInteger tabs, double height) {
  double tall = MIN(railHeight(tabs), height);
  return CGRectMake(-RESERVE, round((height - tall) / 2), WIDE, tall);
}

static void setColor(CALayer *layer, CGColorRef color, BOOL border) {
  if (border) layer.borderColor = color; else layer.backgroundColor = color;
  CGColorRelease(color);
}

static CALayer *discOf(CALayer *rail) { return rail.sublayers.firstObject; }

static void placeDisc(CALayer *rail, CGRect frame, Look look, double alpha) {
  CALayer *disc = discOf(rail);
  disc.frame = frame;
  disc.cornerRadius = frame.size.width / 2;
  setColor(disc, grey(look.label, alpha), NO);
}

static float strength(NSUInteger i, NSUInteger selected, NSInteger hovered, Look look) { return i == selected ? 1 : (NSInteger)i == hovered ? 0.9 : look.icon; }

/// A capsule with each tab's app icon, and a disc behind the shown one's.
static void drawRail(CALayer *rail, NSArray *icons, NSArray<NSValue *> *places, NSUInteger selected, BOOL focused, NSInteger hovered, Look look) {
  double radius = MIN(rail.bounds.size.width, rail.bounds.size.height) / 2;
  setColor(rail, grey(look.fill, look.solid), NO);
  setColor(rail, grey(look.edge, look.line), YES);
  rail.borderWidth = 0.5;
  rail.cornerRadius = radius;
  rail.cornerCurve = kCACornerCurveContinuous;
  rail.shadowColor = CGColorGetConstantColor(kCGColorBlack);
  rail.shadowOpacity = look.shadow;
  rail.shadowRadius = 3;
  rail.shadowOffset = CGSizeMake(0, -1);
  CGPathRef path = CGPathCreateWithRoundedRect(rail.bounds, radius, radius, NULL);
  rail.shadowPath = path;
  CGPathRelease(path);
  while (rail.sublayers.count > icons.count + 1) [rail.sublayers.lastObject removeFromSuperlayer];
  while (rail.sublayers.count < icons.count + 1) {
    CALayer *layer = [CALayer layer];
    layer.contentsGravity = kCAGravityResizeAspect;
    layer.minificationFilter = kCAFilterTrilinear;
    [rail addSublayer:layer];
  }
  for (NSUInteger i = 0; i < icons.count; i++) {
    CALayer *tab = rail.sublayers[i + 1];
    BOOL none = icons[i] == NSNull.null;
    CGRect at = places ? places[i].rectValue : iconPlace(icons.count, i);
    // An app without an icon has a plain dot.
    if (none) at = CGRectInset(at, at.size.width * 2 / 7, at.size.height * 2 / 7);
    tab.contents = none ? nil : icons[i];
    tab.frame = at;
    tab.cornerRadius = none ? at.size.width / 2 : 0;
    if (none) setColor(tab, grey(look.label, look.dot), NO); else tab.backgroundColor = NULL;
    tab.opacity = strength(i, selected, hovered, look);
  }
  if (selected >= icons.count) return;
  CGRect shown = places ? places[selected].rectValue : iconPlace(icons.count, selected);
  placeDisc(rail, CGRectInset(shown, (ICON - DISC) / 2, (ICON - DISC) / 2), look, focused ? look.disc : look.quietDisc);
}

void defi_tab_rail_draw(CALayer *rail, NSArray *icons, NSArray<NSValue *> *places, NSUInteger selected, BOOL focused, NSInteger hovered) {
  os_unfair_lock_lock(&lookLock);
  Look look = shared;
  BOOL known = hasLook;
  os_unfair_lock_unlock(&lookLock);
  // Before the first rail, the light colours.
  drawRail(rail, icons, places, selected, focused, hovered, known ? look : lookOf([NSAppearance appearanceNamed:NSAppearanceNameAqua]));
}

#pragma mark Springs

typedef struct { double x, v; } Moving;

/// The exact step of a spring, keeping its velocity through a new target.
static Moving spring(Moving m, double to, double response, double damping, double dt) {
  double w = 2 * M_PI / response, dx = m.x - to, decay = exp(-damping * w * dt);
  if (damping >= 1) {
    double c = m.v + w * dx;
    return (Moving){to + (dx + c * dt) * decay, (m.v - c * w * dt) * decay};
  }
  double wd = w * sqrt(1 - damping * damping), a = (m.v + damping * w * dx) / wd, s = sin(wd * dt), c = cos(wd * dt);
  double x = decay * (dx * c + a * s);
  return (Moving){to + x, decay * wd * (a * c - dx * s) - damping * w * x};
}

static BOOL rests(Moving m, double to, double near, double slow) { return fabs(m.x - to) < near && fabs(m.v) < slow; }

/// Calls `step` at each refresh, with the time since the last, until it returns NO.
@interface Ticker : NSObject { @public BOOL (^step)(double dt); CADisplayLink *link; double last; }
@end
@implementation Ticker
+ (Ticker *)on:(NSView *)view step:(BOOL (^)(double))step {
  Ticker *t = [Ticker new];
  t->step = step;
  t->link = [view displayLinkWithTarget:t selector:@selector(tick:)];
  t->link.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
  [t->link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  return t;
}
- (void)tick:(CADisplayLink *)sender {
  // A step can stop its own ticker.
  __attribute__((objc_precise_lifetime, unused)) Ticker *kept = self;
  double now = sender.targetTimestamp > 0 ? sender.targetTimestamp : CACurrentMediaTime();
  double dt = last ? MIN(MAX(now - last, 1.0 / 240), 1.0 / 30) : 1.0 / 120;
  last = now;
  if (!step(dt)) [self stop];
}
- (void)stop { CADisplayLink *running = link; link = nil; [running invalidate]; }
@end

#pragma mark A rail beside its column

@interface Rail : NSObject {
 @public
  CGRect frame;
  BOOL focused;
  NSUInteger selected;
  NSArray<NSNumber *> *tabs, *pids;
  NSArray<NSString *> *titles;
}
@end
@implementation Rail
- (BOOL)isEqual:(Rail *)o {
  return [o isKindOfClass:Rail.class] && CGRectEqualToRect(frame, o->frame) && focused == o->focused && selected == o->selected
    && [tabs isEqual:o->tabs] && [pids isEqual:o->pids] && [titles isEqual:o->titles];
}
- (NSUInteger)hash { return tabs.hash; }
- (NSNumber *)shown { return tabs[selected]; }
/// What a tab is called: its title, else its app's name.
- (NSString *)nameOf:(NSUInteger)i { return titles[i].length ? titles[i] : [NSRunningApplication runningApplicationWithProcessIdentifier:pids[i].intValue].localizedName ?: @""; }
@end

@class RailView;
static void hoverChanged(RailView *view);

@interface RailView : NSView { @public CALayer *rail; Rail *shown; NSInteger hovered; Ticker *slide; Moving disc, *icons; NSUInteger iconCount; double discFrom, discAlpha, discTime; }
@end

@implementation RailView
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  hovered = -1;
  rail = [CALayer layer];
  // Layer-hosting: a layer-backed view has no layer yet here.
  self.layer = [CALayer layer];
  self.wantsLayer = YES;
  [self.layer addSublayer:rail];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
    options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
  return self;
}
- (void)dealloc { free(icons); }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)stop { [slide stop]; slide = nil; }

- (void)redraw {
  [self stop];
  if (!shown) return;
  Look look = takeLook(self.effectiveAppearance);
  NSMutableArray *pictures = [NSMutableArray new];
  for (NSNumber *pid in shown->pids) [pictures addObject:(__bridge id)iconOf(pid.intValue) ?: NSNull.null];
  defi_ring_quietly(^{
    self->rail.frame = CGRectMake(HIT, HIT, WIDE, railHeight(self->shown->tabs.count));
    drawRail(self->rail, pictures, nil, self->shown->selected, self->shown->focused, self->hovered, look);
  });
}

/// Slides the disc from the tab shown before to the new one.
- (void)slideOn {
  Look look = takeLook(self.effectiveAppearance);
  NSUInteger count = shown->tabs.count;
  if (!slide) {
    if (iconCount != count) { free(icons); icons = calloc(count, sizeof(Moving)); iconCount = count; }
    disc = (Moving){discOf(rail).frame.origin.y, 0};
    discAlpha = CGColorGetAlpha(discOf(rail).backgroundColor);
    for (NSUInteger i = 0; i < count; i++) icons[i] = (Moving){rail.sublayers[i + 1].opacity, 0};
  }
  discFrom = discAlpha;
  discTime = 0;
  double y = iconPlace(count, shown->selected).origin.y - (DISC - ICON) / 2, alpha = shown->focused ? look.disc : look.quietDisc;
  __unsafe_unretained RailView *me = self;
  BOOL (^step)(double) = ^BOOL(double dt) {
    // Response 0.18 s: quick enough for rapid switches, without overshoot.
    me->disc = spring(me->disc, y, 0.18, 1, dt);
    BOOL done = rests(me->disc, y, 0.05, 0.5);
    for (NSUInteger i = 0; i < count; i++) {
      double to = strength(i, me->shown->selected, me->hovered, look);
      me->icons[i] = spring(me->icons[i], to, 0.18, 1, dt);
      done = done && rests(me->icons[i], to, 0.004, 0.02);
    }
    me->discTime = MIN(me->discTime + dt / 0.14, 1);
    done = done && me->discTime >= 1;
    me->discAlpha = me->discFrom + (alpha - me->discFrom) * me->discTime;
    defi_ring_quietly(^{
      placeDisc(me->rail, CGRectMake((WIDE - DISC) / 2, done ? y : me->disc.x, DISC, DISC), look, me->discAlpha);
      for (NSUInteger i = 0; i < count; i++) me->rail.sublayers[i + 1].opacity = done ? strength(i, me->shown->selected, me->hovered, look) : MIN(MAX(me->icons[i].x, 0), 1);
    });
    if (done) me->slide = nil;
    return !done;
  };
  if (slide) slide->step = step; else slide = [Ticker on:self step:step];
}

- (void)show:(Rail *)next sliding:(BOOL)slides {
  Rail *before = shown;
  if (!before || ![before->tabs isEqual:next->tabs]) hovered = -1;
  shown = next;
  if (slides && !defi_ring_skips_fades()) [self slideOn]; else [self redraw];
  if (hovered >= 0) hoverChanged(self);
}

- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self redraw];
}

/// The tab whose icon is nearest, along the rail.
- (NSInteger)tabAt:(NSEvent *)event {
  double y = [self convertPoint:event.locationInWindow fromView:nil].y - HIT;
  NSInteger best = -1;
  double least = INFINITY;
  for (NSUInteger i = 0; i < shown->tabs.count; i++) {
    double off = fabs(CGRectGetMidY(iconPlace(shown->tabs.count, i)) - y);
    if (off < least) { least = off; best = (NSInteger)i; }
  }
  return best;
}
- (void)mouseMoved:(NSEvent *)event {
  NSInteger tab = shown ? [self tabAt:event] : -1;
  if (tab == hovered) return;
  hovered = tab;
  [self redraw];
  hoverChanged(self);
}
- (void)clearHover {
  if (hovered < 0) return;
  hovered = -1;
  hoverChanged(self);
}
- (void)mouseExited:(NSEvent *)event {
  if (hovered < 0) return;
  [self clearHover];
  [self redraw];
}
- (void)mouseDown:(NSEvent *)event {
  NSInteger tab = shown ? [self tabAt:event] : -1;
  if (tab < 0 || (shown->focused && (NSUInteger)tab == shown->selected)) return;
  defi_post([NSString stringWithFormat:@"tab-picked\x1f%@", shown->tabs[(NSUInteger)tab]]);
}
@end

@interface RailPanel : NSObject { @public NSPanel *panel; RailView *view; }
@end
@implementation RailPanel
- (instancetype)init {
  self = [super init];
  panel = railPanel(NSNormalWindowLevel, NSPanel.class);
  panel.ignoresMouseEvents = NO;
  panel.becomesKeyOnlyIfNeeded = YES;
  view = [RailView new];
  panel.contentView = view;
  return self;
}

/// Returns whether the focused column switched tabs.
- (BOOL)show:(Rail *)next {
  Rail *before = view->shown;
  // The same rail keeps its running slide: an overlay motion hides and shows rails over and over.
  if (panel.visible && [before isEqual:next]) return NO;
  BOOL sameTabs = before && [before->tabs isEqual:next->tabs], switched = sameTabs && before->selected != next->selected;
  CGRect window = defi_ring_flipped(next->frame), rail = defi_tab_rail_frame(next->tabs.count, window.size.height);
  CGRect target = CGRectInset(CGRectOffset(rail, window.origin.x, window.origin.y), -HIT, -HIT);
  if (!CGRectEqualToRect(panel.frame, target)) [panel setFrame:target display:NO];
  if (switched && !([before->pids isEqual:next->pids] && [before->titles isEqual:next->titles])) {
    // Draws the new icons under the disc of the old tab.
    NSUInteger to = next->selected;
    BOOL focus = next->focused;
    next->selected = before->selected;
    next->focused = before->focused;
    view->shown = next;
    [view redraw];
    next->selected = to;
    next->focused = focus;
  }
  [view show:next sliding:switched];
  if (!sameTabs || !panel.visible) [panel orderWindow:NSWindowAbove relativeTo:next.shown.integerValue];
  return switched && next->focused;
}

- (void)hide {
  if (!view->shown) return;
  [view clearHover];
  // Off screen the slide would never end.
  [view stop];
  view->shown = nil;
  [self setRailHidden:NO];
  [panel orderOut:nil];
}
- (void)close { [view stop]; [panel close]; }
- (void)setRailHidden:(BOOL)hidden { defi_ring_quietly(^{ self->view->rail.hidden = hidden; }); }
- (CGRect)railOnScreen { return CGRectInset(panel.frame, HIT, HIT); }
@end

#pragma mark The name under the pointer

/// Liquid Glass where macOS has it.
static NSView *glassAround(NSView *content, double radius, NSVisualEffectMaterial material) {
  if (@available(macOS 26, *)) {
    NSGlassEffectView *glass = [NSGlassEffectView new];
    glass.cornerRadius = radius;
    glass.contentView = content;
    return glass;
  }
  NSVisualEffectView *view = [NSVisualEffectView new];
  view.material = material;
  view.state = NSVisualEffectStateActive;
  view.wantsLayer = YES;
  view.layer.cornerRadius = radius;
  view.layer.cornerCurve = kCACornerCurveContinuous;
  view.layer.masksToBounds = YES;
  [view addSubview:content];
  return view;
}

static void setGlassRadius(NSView *glass, double radius) {
  if (@available(macOS 26, *)) { ((NSGlassEffectView *)glass).cornerRadius = radius; return; }
  glass.layer.cornerRadius = radius;
}

static NSImageView *iconView(NSImage *image) {
  NSImageView *view = [NSImageView new];
  view.imageScaling = NSImageScaleProportionallyUpOrDown;
  view.image = image;
  return view;
}

static NSPanel *namePanel;
static NSView *nameGlass, *nameContent;
static NSImageView *nameIcon;
static NSTextField *nameText;

static void showName(RailView *over) {
  Rail *rail = over->shown;
  NSUInteger tab = (NSUInteger)over->hovered;
  NSString *name = [rail nameOf:tab];
  if (!name.length) { [namePanel orderOut:nil]; return; }
  if (!namePanel) {
    // A tooltip: at the normal level the hovered app covered it when it raised its window.
    namePanel = railPanel(NSPopUpMenuWindowLevel, NSPanel.class);
    nameText = [NSTextField labelWithString:@""];
    nameText.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    nameText.lineBreakMode = NSLineBreakByTruncatingTail;
    nameIcon = iconView(nil);
    nameContent = [NSView new];
    nameContent.subviews = @[nameIcon, nameText];
    nameGlass = glassAround(nameContent, LABEL_HEIGHT / 2, NSVisualEffectMaterialToolTip);
    namePanel.contentView = [NSView new];
    [namePanel.contentView addSubview:nameGlass];
  }
  nameText.stringValue = name;
  nameIcon.image = [NSRunningApplication runningApplicationWithProcessIdentifier:rail->pids[tab].intValue].icon;
  nameIcon.hidden = !nameIcon.image;
  double left = 12 + (nameIcon.image ? 22 : 0);
  // The fitting size counts the field's own insets; the intrinsic width cut short titles.
  double wide = MIN(ceil(nameText.fittingSize.width) + 2, 320), tall = nameText.intrinsicContentSize.height;
  nameIcon.frame = NSMakeRect(12, (LABEL_HEIGHT - 16) / 2, 16, 16);
  nameText.frame = NSMakeRect(left, (LABEL_HEIGHT - tall) / 2, wide, tall);
  CGRect icon = [over.window convertRectToScreen:CGRectOffset(iconPlace(rail->tabs.count, tab), HIT, HIT)];
  CGRect frame = CGRectMake(NSMaxX(over.window.frame) + 4, round(NSMidY(icon) - LABEL_HEIGHT / 2), left + wide + 12, LABEL_HEIGHT);
  [namePanel setFrame:frame display:YES];
  nameGlass.frame = NSMakeRect(0, 0, frame.size.width, LABEL_HEIGHT);
  nameContent.frame = nameGlass.bounds;
  if (!namePanel.visible) [namePanel orderFrontRegardless];
}

#pragma mark The list a switch opens

/// The rail grown into a list of its tabs' names, and back.
static const double CANVAS = 280, CANVAS_PAD = 16, ROW_HEIGHT = 22, ROW_GAP = 1.5, LIST_PAD = 4, LIST_WIDEST = 218;

@interface TabList : NSObject {
 @public
  NSPanel *panel;
  NSView *root, *glass, *content;
  NSBox *pill;
  NSMutableArray<NSView *> *icons;
  NSMutableArray<NSTextField *> *names;
  Ticker *ticker;
  /// How far it is open, its size, and where the pill is, from its top.
  Moving open, width, height, at;
  double toOpen, toWidth, toHeight, toAt, response, damping, canvas;
  BOOL active;
  uint64_t turn;
}
@end

static NSColor *labelTint(double alpha) { return [NSColor.labelColor colorWithAlphaComponent:alpha]; }

static NSBox *tintBox(double radius, double alpha) {
  NSBox *box = [NSBox new];
  box.boxType = NSBoxCustom;
  box.borderWidth = 0;
  box.cornerRadius = radius;
  box.fillColor = labelTint(alpha);
  return box;
}

@implementation TabList
- (instancetype)init {
  self = [super init];
  panel = railPanel(NSPopUpMenuWindowLevel, NSPanel.class);
  content = [NSView new];
  content.wantsLayer = YES;
  content.layer.masksToBounds = YES;
  pill = tintBox(7, 0.11);
  glass = glassAround(content, WIDE / 2, NSVisualEffectMaterialPopover);
  root = [NSView new];
  root.wantsLayer = YES;
  [root addSubview:glass];
  panel.contentView = root;
  return self;
}

/// The names of `rail`, its selected one marked; returns the open list's width.
- (double)fill:(Rail *)rail {
  icons = [NSMutableArray new];
  names = [NSMutableArray new];
  double widest = 0;
  for (NSUInteger i = 0; i < rail->tabs.count; i++) {
    BOOL on = i == rail->selected;
    NSImage *image = [NSRunningApplication runningApplicationWithProcessIdentifier:rail->pids[i].intValue].icon;
    NSView *icon = image ? iconView(image) : tintBox(ICON * 0.225, on ? 0.85 : 0.35);
    if (image) icon.alphaValue = on ? 1 : 0.55;
    NSTextField *name = [NSTextField labelWithString:[rail nameOf:i]];
    name.font = [NSFont systemFontOfSize:12 weight:on ? NSFontWeightSemibold : NSFontWeightRegular];
    name.textColor = on ? NSColor.labelColor : NSColor.secondaryLabelColor;
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    widest = MAX(widest, ceil(name.fittingSize.width));
    [icons addObject:icon];
    [names addObject:name];
  }
  content.subviews = [[@[pill] arrayByAddingObjectsFromArray:icons] arrayByAddingObjectsFromArray:names];
  // A label has 2 points of its own on each side.
  return MIN(widest - 4 + 6 + ICON + 6 + 6 + 2 * LIST_PAD, LIST_WIDEST);
}

- (void)layOut {
  double p = MAX(open.x, 0), wide = width.x, tall = height.x, shown = MIN(p, 1);
  glass.frame = NSMakeRect(CANVAS_PAD, (canvas - tall) / 2, wide, tall);
  setGlassRadius(glass, WIDE / 2 + shown);
  content.frame = glass.bounds;
  double pad = INSET + (LIST_PAD - INSET) * p;
  for (NSUInteger i = 0; i < icons.count; i++) {
    double folded = INSET + i * (ICON + ICON_GAP), opened = LIST_PAD + i * (ROW_HEIGHT + ROW_GAP) + (ROW_HEIGHT - ICON) / 2;
    double top = folded + (opened - folded) * p, left = INSET + (LIST_PAD + 6 - INSET) * p;
    BOOL picture = [icons[i] isKindOfClass:NSImageView.class];
    double side = picture ? ICON : ICON * 0.45, off = (ICON - side) / 2;
    icons[i].frame = NSMakeRect(left + off, tall - top - ICON + off, side, side);
    double line = names[i].intrinsicContentSize.height, x = left + ICON + 6 - 2;
    names[i].frame = NSMakeRect(x, tall - top - ICON / 2 - line / 2, MAX(wide - x - pad - 6 + 2, 0), line);
    names[i].alphaValue = shown;
  }
  pill.frame = NSMakeRect(pad, tall - at.x - ROW_HEIGHT, MAX(wide - 2 * pad, 0), ROW_HEIGHT);
  pill.alphaValue = shown;
}

- (void)jump {
  [ticker stop];
  ticker = nil;
  open = (Moving){toOpen, 0};
  width = (Moving){toWidth, 0};
  height = (Moving){toHeight, 0};
  at = (Moving){toAt, 0};
  [self layOut];
}

- (void)springWith:(double)r damping:(double)d {
  response = r;
  damping = d;
  if (ticker) return;
  __unsafe_unretained TabList *me = self;
  ticker = [Ticker on:root step:^BOOL(double dt) {
    me->open = spring(me->open, me->toOpen, me->response, me->damping, dt);
    me->width = spring(me->width, me->toWidth, me->response, me->damping, dt);
    me->height = spring(me->height, me->toHeight, me->response, me->damping, dt);
    me->at = spring(me->at, me->toAt, me->response, me->damping, dt);
    if (rests(me->open, me->toOpen, 0.002, 0.02) && rests(me->width, me->toWidth, 0.1, 1) && rests(me->height, me->toHeight, 0.1, 1) && rests(me->at, me->toAt, 0.1, 1)) {
      [me jump];
      return NO;
    }
    [me layOut];
    return YES;
  }];
}

/// Opens over the rail, or follows a new switch. NO when no tab has a name.
- (BOOL)show:(Rail *)rail over:(CGRect)place {
  turn++;
  NSUInteger count = rail->tabs.count;
  BOOL named = NO;
  for (NSUInteger i = 0; i < count; i++) named = named || [rail nameOf:i].length;
  if (!named) { [self hide]; return NO; }
  double wide = [self fill:rail];
  canvas = round(MAX(count * 25.0 + 16, place.size.height) + 32);
  CGRect target = CGRectMake(round(place.origin.x - CANVAS_PAD), round(NSMidY(place) - canvas / 2), CANVAS, canvas);
  if (!CGRectEqualToRect(panel.frame, target)) [panel setFrame:target display:YES];
  root.alphaValue = 1;
  BOOL opening = !active;
  if (opening) {
    active = YES;
    toOpen = 0;
    toWidth = WIDE;
    toHeight = railHeight(count);
    toAt = INSET + rail->selected * (ICON + ICON_GAP) - (ROW_HEIGHT - ICON) / 2;
    [self jump];
  }
  toOpen = 1;
  toWidth = wide;
  toHeight = 2 * LIST_PAD + count * ROW_HEIGHT + (count - 1) * ROW_GAP;
  toAt = LIST_PAD + rail->selected * (ROW_HEIGHT + ROW_GAP);
  if (defi_ring_skips_fades()) [self jump]; else { [self layOut]; [self springWith:opening ? 0.24 : 0.2 damping:opening ? 0.84 : 0.86]; }
  if (opening) [panel orderFrontRegardless];
  return YES;
}

- (void)hide {
  turn++;
  active = NO;
  [ticker stop];
  ticker = nil;
  [panel orderOut:nil];
}

- (void)after:(double)seconds do:(dispatch_block_t)work {
  uint64_t asked = ++turn;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (asked == self->turn) work(); });
}

/// Folds back into the rail, then calls `done`.
- (void)fold:(dispatch_block_t)done {
  if (!active || defi_ring_skips_fades()) { [self hide]; done(); return; }
  toOpen = 0;
  toWidth = WIDE;
  toHeight = railHeight(icons.count);
  [self springWith:0.22 damping:0.88];
  [self after:0.24 do:^{ [self hide]; done(); }];
}

/// Its column moves or lost the focus, and shows its own rail again: the list fades where it stands.
- (void)fade {
  if (!active || defi_ring_skips_fades()) { [self hide]; return; }
  active = NO;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
    c.duration = 0.12;
    c.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    self->root.animator.alphaValue = 0;
  }];
  [self after:0.14 do:^{ [self hide]; }];
}
@end

#pragma mark All rails

static NSArray<Rail *> *wanted;
static NSMutableArray<RailPanel *> *panels;
static NSMutableDictionary<NSNumber *, NSSet<NSNumber *> *> *movedOn;
static BOOL away;
static TabList *list;
/// The rail the list stands for, hidden meanwhile.
static RailPanel *listed;

/// Who shows a tab's name: the pointer, or a switch to `switched`, until `switchTurn` changes.
static enum { NOBODY, POINTER, SWITCH } naming;
static NSNumber *switched;
static uint64_t switchTurn;

static void giveRailBack(void) { [listed setRailHidden:NO]; listed = nil; }

static void openList(RailPanel *over) {
  if (!list) list = [TabList new];
  if (!over || ![list show:over->view->shown over:over.railOnScreen]) {
    if (naming == SWITCH) naming = NOBODY;
    [list hide];
    giveRailBack();
    return;
  }
  if (listed != over) [listed setRailHidden:NO];
  listed = over;
  [over setRailHidden:YES];
}

static void hoverChanged(RailView *view) {
  if (view->hovered >= 0) {
    naming = POINTER;
    switchTurn++;
    [list hide];
    giveRailBack();
    showName(view);
  } else if (naming == POINTER) {
    naming = NOBODY;
    [namePanel orderOut:nil];
  }
}

static void render(void) {
  NSMutableSet *hidden = [NSMutableSet new];
  for (NSSet *windows in movedOn.allValues) [hidden unionSet:windows];
  NSMutableArray<RailPanel *> *unused = panels ?: [NSMutableArray new], *used = [NSMutableArray new];
  RailPanel *changed = nil, *still = nil;
  BOOL hovered = NO;
  for (Rail *rail in away ? @[] : wanted) {
    if ([hidden containsObject:rail.shown]) continue;
    // The panel that showed this column keeps it, so a tab switch slides its disc.
    RailPanel *panel = nil;
    NSSet *tabs = [NSSet setWithArray:rail->tabs];
    for (RailPanel *p in unused) if (p->view->shown && [tabs intersectsSet:[NSSet setWithArray:p->view->shown->tabs]]) { panel = p; break; }
    if (!panel) for (RailPanel *p in unused) if (!p->view->shown) { panel = p; break; }
    if (panel) [unused removeObjectIdenticalTo:panel]; else panel = [RailPanel new];
    if ([panel show:rail]) changed = panel;
    if (rail->focused && [rail.shown isEqual:switched]) still = panel;
    hovered = hovered || panel->view->hovered >= 0;
    [used addObject:panel];
  }
  for (RailPanel *panel in unused) [panel hide];
  if (hovered) {
    naming = POINTER;
  } else if (changed) {
    naming = SWITCH;
    switched = changed->view->shown.shown;
    uint64_t turn = ++switchTurn;
    [namePanel orderOut:nil];
    openList(changed);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SWITCH_LASTS * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (turn != switchTurn || naming != SWITCH) return;
      naming = NOBODY;
      [list fold:^{ giveRailBack(); }];
    });
  } else if (naming == SWITCH && still) {
    openList(still);
  } else if (naming != NOBODY) {
    naming = NOBODY;
    switchTurn++;
    [list fade];
    giveRailBack();
    [namePanel orderOut:nil];
  }
  // A handful of tabbed columns show at once: spares beyond that are released.
  while (unused.count > 2) {
    [unused.lastObject close];
    [unused removeLastObject];
  }
  [used addObjectsFromArray:unused];
  panels = used;
}

/// While an overlay motion draws a column, it draws its rail too.
void defi_tabs_hide(uint32_t display, NSSet<NSNumber *> *windows) {
  if ([movedOn[@(display)] ?: [NSSet new] isEqual:windows]) return;
  if (!movedOn) movedOn = [NSMutableDictionary new];
  movedOn[@(display)] = windows.count ? windows : nil;
  render();
}

/// A row for each rail: the frame of its window, whether that has the focus, the shown tab's place, then the number,
/// process and title of each tab.
void defi_tabs_show(const uint8_t *text, size_t count) {
  NSString *rows = defi_string(text, count);
  dispatch_async(dispatch_get_main_queue(), ^{
    // A motion can draw a rail before one ever rested.
    takeLook(NSApp.effectiveAppearance);
    NSMutableArray<Rail *> *next = [NSMutableArray new];
    for (NSString *row in rows.length ? [rows componentsSeparatedByString:ROW] : @[]) {
      NSArray<NSString *> *f = [row componentsSeparatedByString:FIELD], *at = [f[0] componentsSeparatedByString:@","];
      Rail *rail = [Rail new];
      rail->frame = CGRectMake(at[0].doubleValue, at[1].doubleValue, at[2].doubleValue, at[3].doubleValue);
      rail->focused = [f[1] isEqual:@"1"];
      rail->selected = (NSUInteger)f[2].integerValue;
      NSMutableArray *tabs = [NSMutableArray new], *pids = [NSMutableArray new], *titles = [NSMutableArray new];
      for (NSUInteger i = 3; i + 2 < f.count; i += 3) {
        [tabs addObject:@(f[i].longLongValue)];
        [pids addObject:@(f[i + 1].intValue)];
        [titles addObject:f[i + 2]];
      }
      rail->tabs = tabs;
      rail->pids = pids;
      rail->titles = titles;
      if (rail->selected < tabs.count) [next addObject:rail];
    }
    wanted = next;
    render();
  });
}

/// The Overview shows its own.
void defi_tabs_suppress(uint64_t on) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (away == (on != 0)) return;
    away = on != 0;
    render();
  });
}
