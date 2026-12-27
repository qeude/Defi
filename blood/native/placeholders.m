// The cards that stand in the strip for native fullscreen windows, the keyboard they take, and the way back from a
// fullscreen Space. macOS moves panels and focus between Spaces on its own time, so all of it lives here.
#import "borders.h"
#import <os/lock.h>

static const CGFloat BADGE_ROOM = 20, CARD_CORNER = 12;

#pragma mark Drawing a card

@interface AppFace : NSObject { @public NSString *name; NSImage *icon; }
@end
@implementation AppFace
@end

/// The pictures of a window's card: both looks of its badge, so neither a selection nor a workspace switch draws anything.
@interface CardPictures : NSObject {
 @public
  NSString *badge, *whole;
  CGSize size;
  id surface, looks[2], cards[2];
}
@end
@implementation CardPictures
@end

static os_unfair_lock cardLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, AppFace *> *faces;
static NSMutableDictionary<NSNumber *, CardPictures *> *pictures;

/// LaunchServices takes milliseconds to answer, so each app is asked about once.
static AppFace *faceOf(NSString *bundle) {
  if (!faces) faces = [NSMutableDictionary new];
  AppFace *face = faces[bundle];
  if (face) return face;
  face = [AppFace new];
  NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].firstObject;
  NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle];
  face->name = app.localizedName ?: url.URLByDeletingPathExtension.lastPathComponent ?: bundle;
  face->icon = app.icon ?: (url ? [NSWorkspace.sharedWorkspace iconForFile:url.path] : nil);
  faces[bundle] = face;
  return face;
}

static CGColorSpaceRef cardSpace(void) {
  static CGColorSpaceRef space;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
  return space;
}

static CGContextRef canvas(CGSize size, CGFloat scale) {
  CGContextRef c = CGBitmapContextCreate(NULL, (size_t)ceil(size.width * scale), (size_t)ceil(size.height * scale), 8, 0, cardSpace(),
    (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
  if (c) CGContextScaleCTM(c, scale, scale);
  return c;
}

static id imageOf(CGContextRef c) {
  id image = CFBridgingRelease(CGBitmapContextCreateImage(c));
  CGContextRelease(c);
  return image;
}

/// A lit dark surface, so the card reads as glass over the desktop. Gradients only: an eighth of the size loses nothing.
static id drawSurface(CGSize size) {
  CGContextRef c = canvas(size, 1.0 / 8);
  if (!c) return nil;
  CGFloat wide = size.width + 8, tall = size.height + 8;
  CGFloat down[] = {25 / 255.0, 27 / 255.0, 34 / 255.0, 1, 16 / 255.0, 17 / 255.0, 23 / 255.0, 1}, glow[] = {1, 1, 1, 0.06, 1, 1, 1, 0};
  CGGradientRef fall = CGGradientCreateWithColorComponents(cardSpace(), down, NULL, 2), light = CGGradientCreateWithColorComponents(cardSpace(), glow, NULL, 2);
  CGContextDrawLinearGradient(c, fall, CGPointMake(wide / 2, tall), CGPointMake(wide / 2, 0), 0);
  CGPoint middle = CGPointMake(wide / 2, tall / 2);
  CGContextDrawRadialGradient(c, light, middle, 0, middle, MAX(wide, tall) * 0.42, 0);
  CGGradientRelease(fall);
  CGGradientRelease(light);
  return imageOf(c);
}

static NSAttributedString *lettering(NSString *text, CGFloat size, NSFontWeight weight, CGFloat alpha) {
  NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
  style.alignment = NSTextAlignmentCenter;
  style.lineBreakMode = NSLineBreakByTruncatingTail;
  return [[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:size weight:weight],
    NSForegroundColorAttributeName: [NSColor.whiteColor colorWithAlphaComponent:alpha], NSParagraphStyleAttributeName: style}];
}

static void roundedPath(CGContextRef c, CGRect rect, CGFloat radius) {
  CGPathRef path = CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
  CGContextAddPath(c, path);
  CGPathRelease(path);
}

/// Icon, title, status and, when selected, a Return keycap, with room around them for the icon's shadow.
static id drawBadge(NSString *bundle, NSString *title, CGFloat wide, CGFloat scale, BOOL selected) {
  AppFace *face = faceOf(bundle);
  NSImage *icon = face->icon ?: [NSImage imageNamed:NSImageNameApplicationIcon];
  NSAttributedString *name = lettering(title.length ? title : face->name, 17, NSFontWeightSemibold, 1);
  NSAttributedString *status = lettering(NSLocalizedString(@"Full Screen", nil), 12, NSFontWeightRegular, 0.68);
  NSAttributedString *key = lettering(NSLocalizedString(@"↩  Open", nil), 12, NSFontWeightMedium, 0.92);
  NSImageSymbolConfiguration *look = [[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium]
    configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[[NSColor.whiteColor colorWithAlphaComponent:0.68]]]];
  NSImage *symbol = [[NSImage imageWithSystemSymbolName:@"arrow.up.left.and.arrow.down.right" accessibilityDescription:nil] imageWithSymbolConfiguration:look];
  const CGFloat side = 72, keycap = 24;
  NSSize statusSize = status.size, symbolSize = symbol ? symbol.size : NSZeroSize;
  CGFloat statusWide = statusSize.width + (symbol ? symbolSize.width + 6 : 0), nameTall = ceil(name.size.height), statusTall = ceil(MAX(statusSize.height, symbolSize.height));
  // With the keycap's room even without one: the rest stays in place when the slot gains or loses the focus.
  CGFloat tall = side + 12 + nameTall + 6 + statusTall + 14 + keycap, middle = BADGE_ROOM + wide / 2, top = BADGE_ROOM + tall;
  CGContextRef c = canvas(CGSizeMake(wide + 2 * BADGE_ROOM, tall + 2 * BADGE_ROOM), scale);
  if (!c) return nil;
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
  CGContextSaveGState(c);
  CGColorRef shadow = CGColorCreateSRGB(0, 0, 0, 0.4);
  CGContextSetShadowWithColor(c, CGSizeMake(0, -4), 12, shadow);
  CGColorRelease(shadow);
  [icon drawInRect:NSMakeRect(round(middle - side / 2), top - side, side, side)];
  CGContextRestoreGState(c);
  top -= side + 12;
  NSStringDrawingOptions cut = NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine;
  [name drawWithRect:NSMakeRect(BADGE_ROOM, top - nameTall, wide, nameTall) options:cut context:nil];
  top -= nameTall + 6;
  CGFloat x = round(middle - statusWide / 2);
  if (symbol) {
    [symbol drawInRect:NSMakeRect(x, top - statusTall + (statusTall - symbolSize.height) / 2, symbolSize.width, symbolSize.height)];
    x += symbolSize.width + 6;
  }
  [status drawWithRect:NSMakeRect(x, top - statusTall, statusSize.width + 1, statusTall) options:cut context:nil];
  top -= statusTall + 14;
  if (selected) {
    NSSize keySize = key.size;
    CGFloat keyWide = MIN(keySize.width + 22, wide), keyTall = ceil(keySize.height);
    CGRect cap = CGRectMake(round(middle - keyWide / 2), top - keycap, keyWide, keycap);
    roundedPath(c, cap, 7);
    CGContextSetRGBFillColor(c, 1, 1, 1, 0.12);
    CGContextFillPath(c);
    roundedPath(c, CGRectInset(cap, 0.5, 0.5), 6.5);
    CGContextSetLineWidth(c, 1);
    CGContextSetRGBStrokeColor(c, 1, 1, 1, 0.22);
    CGContextStrokePath(c);
    [key drawWithRect:NSMakeRect(cap.origin.x, cap.origin.y + (keycap - keyTall) / 2, cap.size.width, keyTall) options:NSStringDrawingUsesLineFragmentOrigin context:nil];
  }
  [NSGraphicsContext restoreGraphicsState];
  return imageOf(c);
}

/// Draws what the window's card misses. The caller holds `cardLock`.
static CardPictures *picturesOf(uint32_t window, NSString *bundle, NSString *title, CGSize size, CGFloat scale, BOOL selected) {
  if (!pictures) pictures = [NSMutableDictionary new];
  CardPictures *p = pictures[@(window)];
  if (!p) p = pictures[@(window)] = [CardPictures new];
  CGFloat wide = MAX(MIN(size.width - 48, 420), 1);
  NSString *badge = [NSString stringWithFormat:@"%g %g %@ %@", wide, scale, bundle, title];
  if (![badge isEqual:p->badge]) { p->badge = badge; p->looks[0] = p->looks[1] = nil; p->whole = nil; }
  if (!CGSizeEqualToSize(size, p->size)) { p->size = size; p->surface = nil; p->whole = nil; }
  if (!p->surface) p->surface = drawSurface(size);
  if (!p->looks[selected]) p->looks[selected] = drawBadge(bundle, title, wide, scale, selected);
  return p->surface && p->looks[selected] ? p : nil;
}

/// AppKit rounds a panel's size up to whole points: rounded alike, a slot of the layout gives the same card.
static CGSize wholePoints(CGSize s) { return CGSizeMake(ceil(s.width), ceil(s.height)); }

static CGRect badgePlace(id badge, CGFloat scale, CGSize size) {
  CGFloat wide = CGImageGetWidth((__bridge CGImageRef)badge) / scale, tall = CGImageGetHeight((__bridge CGImageRef)badge) / scale;
  // On whole points, so its text stays sharp.
  return CGRectMake(round((size.width - wide) / 2), round((size.height - tall) / 2), wide, tall);
}

static CGColorRef edgeColor(uint32_t accent, BOOL selected) { return selected ? defi_ring_color(accent, 1) : CGColorCreateSRGB(1, 1, 1, 0.14); }

BOOL defi_placeholder_dress(CALayer *card, CALayer *badge, NSString *bundle, NSString *title, CGFloat scale, uint32_t accent, uint32_t window, BOOL selected) {
  CGSize size = wholePoints(card.bounds.size);
  if (size.width <= 0 || size.height <= 0) return NO;
  os_unfair_lock_lock(&cardLock);
  CardPictures *p = picturesOf(window, bundle, title, size, scale, selected);
  id surface = p ? p->surface : nil, look = p ? p->looks[selected] : nil;
  os_unfair_lock_unlock(&cardLock);
  if (!look) return NO;
  if (card.contents != surface) card.contents = surface;
  card.contentsGravity = kCAGravityResize;
  card.cornerRadius = CARD_CORNER;
  card.masksToBounds = YES;
  card.borderWidth = selected ? 2 : 1;
  CGColorRef edge = edgeColor(accent, selected);
  card.borderColor = edge;
  CGColorRelease(edge);
  if (badge.contents != look) badge.contents = look;
  badge.contentsScale = scale;
  badge.frame = badgePlace(look, scale, card.bounds.size);
  return YES;
}

CGImageRef defi_placeholder_card(NSString *bundle, NSString *title, CGSize asked, CGFloat scale, uint32_t accent, uint32_t window, BOOL selected) {
  CGSize size = wholePoints(asked);
  if (size.width <= 0 || size.height <= 0 || scale <= 0) return NULL;
  os_unfair_lock_lock(&cardLock);
  CardPictures *p = picturesOf(window, bundle, title, size, scale, selected);
  id card = nil;
  if (p) {
    NSString *whole = [NSString stringWithFormat:@"%x", accent];
    if (![whole isEqual:p->whole]) { p->whole = whole; p->cards[0] = p->cards[1] = nil; }
    CGContextRef c = p->cards[selected] ? NULL : canvas(size, scale);
    if (c) {
      CGRect all = {CGPointZero, size};
      roundedPath(c, all, CARD_CORNER);
      CGContextClip(c);
      CGContextDrawImage(c, all, (__bridge CGImageRef)p->surface);
      CGContextDrawImage(c, badgePlace(p->looks[selected], scale, size), (__bridge CGImageRef)p->looks[selected]);
      CGFloat line = selected ? 2 : 1;
      roundedPath(c, CGRectInset(all, line / 2, line / 2), CARD_CORNER - line / 2);
      CGColorRef edge = edgeColor(accent, selected);
      CGContextSetStrokeColorWithColor(c, edge);
      CGColorRelease(edge);
      CGContextSetLineWidth(c, line);
      CGContextStrokePath(c);
      p->cards[selected] = imageOf(c);
    }
    card = p->cards[selected];
  }
  os_unfair_lock_unlock(&cardLock);
  return card ? (CGImageRef)CFAutorelease(CFBridgingRetain(card)) : NULL;
}

#pragma mark Panels

/// Takes keys without activating Defi: Return opens the fullscreen window, every other key is dropped.
@interface CardPanel : NSPanel { @public dispatch_block_t onReturn; }
@end
@implementation CardPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)keyDown:(NSEvent *)event { if ((event.keyCode == 36 || event.keyCode == 76) && onReturn) onReturn(); }
- (BOOL)performKeyEquivalent:(NSEvent *)event { return YES; }
@end

static void opened(uint32_t window) { defi_post([NSString stringWithFormat:@"card-opened\x1f%u", window]); }

@interface CardView : NSView { @public uint32_t window, accent; NSString *bundle, *title; BOOL selected; CALayer *badge; }
@end
@implementation CardView
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.wantsLayer = YES;
  self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
  badge = [CALayer layer];
  [self.layer addSublayer:badge];
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityGroupRole;
  return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
/// A click selects the slot as it would a window; a second one opens it, as Return does.
- (void)mouseDown:(NSEvent *)event {
  if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift)) return;
  if (event.clickCount == 1) defi_post([NSString stringWithFormat:@"card-picked\x1f%u", window]);
  if (event.clickCount == 2) opened(window);
}
- (void)updateLayer {
  defi_ring_quietly(^{
    defi_placeholder_dress(self.layer, self->badge, self->bundle, self->title, self.window ? self.window.backingScaleFactor : 2, self->accent, self->window, self->selected);
  });
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; self.needsDisplay = YES; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; self.needsDisplay = YES; }
- (void)setBundle:(NSString *)app title:(NSString *)name {
  if ([bundle isEqual:app] && [title isEqual:name]) return;
  bundle = app;
  title = name;
  self.needsDisplay = YES;
  os_unfair_lock_lock(&cardLock);
  NSString *called = faceOf(app)->name;
  os_unfair_lock_unlock(&cardLock);
  self.toolTip = name.length ? name : called;
  self.accessibilityLabel = name.length ? [NSString localizedStringWithFormat:NSLocalizedString(@"%@, %@, macOS Full Screen", nil), called, name]
    : [NSString localizedStringWithFormat:NSLocalizedString(@"%@, macOS Full Screen", nil), called];
}
- (void)setSelected:(BOOL)on accent:(uint32_t)color {
  if (selected == on && accent == color) return;
  self.accessibilityHelp = on ? NSLocalizedString(@"Press Return to open", nil) : nil;
  selected = on;
  accent = color;
  self.needsDisplay = YES;
}
@end

@interface Card : NSObject {
 @public
  CardPanel *panel;
  CardView *view;
  uint32_t display;
  /// Ordered below `under`, or above its own window when `covers`: an HTML video keeps its browser window on the desktop.
  uint32_t under, wantedUnder;
  BOOL covers, wantedCovers, shown;
  double misplacedSince;
}
@end
@implementation Card
- (instancetype)initFor:(uint32_t)window {
  self = [super init];
  panel = [[CardPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
  // Not on every Space: that includes fullscreen ones. It is ordered in from the desktop only.
  defi_ring_panel(panel, NSNormalWindowLevel, NSWindowSharingReadOnly, NSWindowCollectionBehaviorIgnoresCycle);
  panel.ignoresMouseEvents = NO;
  panel->onReturn = ^{ opened(0); };
  view = [CardView new];
  view->window = window;
  panel.contentView = view;
  return self;
}
- (void)orderIn {
  if (shown && under == wantedUnder && covers == wantedCovers) return;
  if (wantedCovers) [panel orderWindow:NSWindowAbove relativeTo:view->window]; else if (wantedUnder) [panel orderWindow:NSWindowBelow relativeTo:wantedUnder]; else [panel orderBack:nil];
  under = wantedUnder;
  covers = wantedCovers;
  shown = YES;
}
/// Ordered in from a fullscreen Space, a panel would land there: as a child it joins the anchor's Space, so the desktop
/// slides in laid out. The next layout stacks it.
- (void)orderInBeside:(NSWindow *)anchor {
  if (shown) return;
  [anchor addChildWindow:panel ordered:NSWindowAbove];
  [anchor removeChildWindow:panel];
  under = 0;
  shown = YES;
}
- (void)orderOut { [panel orderOut:nil]; shown = NO; }
- (void)close { [panel orderOut:nil]; [panel close]; }
@end

/// An unseen point on a display's desktop Space: fronting it leaves a fullscreen Space.
@interface Anchor : NSObject { @public CardPanel *panel; double misplacedSince; uint64_t request; }
@end
@implementation Anchor
@end

#pragma mark Which displays show a fullscreen Space

static NSMutableDictionary<NSNumber *, Card *> *cards;
static NSMutableDictionary<NSNumber *, Anchor *> *anchors;
/// Native fullscreen windows with their process, 0 when unknown.
static NSDictionary<NSNumber *, NSNumber *> *fullscreen;
static NSSet<NSNumber *> *covered;
static uint32_t chosen, wantsKeys;
static double wantedAt, windowsAt;
static BOOL keysTimer, repairTimer;
static NSArray<NSDictionary *> *windowsSeen;

/// The windows on screen, read once for a layout, its focus and Defi's activation: each read waits for WindowServer, busy
/// with the motion that started them.
static NSArray<NSDictionary *> *windowsOnScreen(void) {
  if (windowsSeen && defi_now() - windowsAt < 0.1) return windowsSeen;
  windowsSeen = defi_window_list(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID) ?: @[];
  windowsAt = defi_now();
  return windowsSeen;
}

/// The displays these windows fill. Some apps show their fullscreen content in another window: one of the same process
/// counts too.
static NSMutableSet<NSNumber *> *filledBy(NSDictionary<NSNumber *, NSNumber *> *windows, NSArray<NSDictionary *> *seen) {
  NSMutableSet *out = [NSMutableSet new];
  if (!windows.count) return out;
  NSSet *processes = [NSSet setWithArray:windows.allValues];
  for (NSDictionary *w in seen) {
    CGRect f;
    CGDirectDisplayID display = 0;
    uint32_t count = 0;
    CFDictionaryRef bounds = (__bridge CFDictionaryRef)w[(id)kCGWindowBounds];
    if ([w[(id)kCGWindowLayer] intValue] || !bounds || !CGRectMakeWithDictionaryRepresentation(bounds, &f)
      || CGGetDisplaysWithPoint(CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f)), 1, &display, &count) || count != 1) continue;
    CGRect d = CGDisplayBounds(display);
    BOOL own = windows[w[(id)kCGWindowNumber]] && fabs(f.size.width - d.size.width) <= 2 && fabs(f.size.height - d.size.height) <= 2;
    if (own || (CGRectEqualToRect(CGRectIntegral(f), CGRectIntegral(d)) && [processes containsObject:w[(id)kCGWindowOwnerPID]])) [out addObject:@(display)];
  }
  return out;
}

/// The Space's own type tells from the first frame, before any window list does.
static NSSet<NSNumber *> *displaysInFullscreen(NSArray<NSDictionary *> *seen) {
  NSMutableSet *out = filledBy(fullscreen, seen);
  [out unionSet:defi_fullscreen_displays() ?: [NSSet new]];
  return out;
}

/// Those of `displays` that may show a fullscreen Space. Mid-switch the anchor still counts as on the active Space while
/// the fullscreen window shows already, and the reverse on the way back: either means a panel ordered now could land there.
static NSSet<NSNumber *> *awayFromDesktop(NSSet<NSNumber *> *displays, NSSet<NSNumber *> *showing) {
  double now = defi_now();
  for (NSNumber *id in anchors) {
    Anchor *a = anchors[id];
    if ([showing containsObject:id] || a->panel.onActiveSpace) { a->misplacedSince = 0; continue; }
    // For longer than any switch takes: the anchor was ordered in on a fullscreen Space.
    if (!a->misplacedSince) a->misplacedSince = now;
    if (now - a->misplacedSince <= 1) continue;
    [a->panel orderOut:nil];
    [a->panel orderBack:nil];
    a->misplacedSince = 0;
  }
  return [displays objectsPassingTest:^BOOL(NSNumber *id, BOOL *stop) {
    return [showing containsObject:id] || (anchors[id] && !anchors[id]->panel.onActiveSpace);
  }];
}

static NSSet<NSNumber *> *displaysOfCards(void) {
  NSMutableSet *out = [NSMutableSet new];
  for (Card *card in cards.allValues) [out addObject:@(card->display)];
  return out;
}

static void addAnchor(NSNumber *display) {
  if (anchors[display]) return;
  for (NSScreen *screen in NSScreen.screens) {
    if (![screen.deviceDescription[@"NSScreenNumber"] isEqual:display]) continue;
    Anchor *a = [Anchor new];
    // Activating, so the switch it causes leaves Defi active instead of the desktop's last app.
    a->panel = [[CardPanel alloc] initWithContentRect:NSMakeRect(NSMinX(screen.frame), NSMinY(screen.frame), 1, 1) styleMask:NSWindowStyleMaskBorderless
                                              backing:NSBackingStoreBuffered defer:NO];
    defi_ring_panel(a->panel, NSNormalWindowLevel, NSWindowSharingReadOnly, NSWindowCollectionBehaviorIgnoresCycle);
    // macOS can hand it the keyboard after a switch: Return still opens the selected card.
    a->panel->onReturn = ^{ if (chosen) opened(0); };
    // Ordered in once from the desktop and never out, it stays on that Space.
    [a->panel orderBack:nil];
    anchors[display] = a;
    return;
  }
}

#pragma mark The keyboard

static void bringDefiForward(void) {
  // Cooperative activation reports success even when refused; Accessibility's takes effect.
  AXUIElementRef own = AXUIElementCreateApplication(getpid());
  AXUIElementSetAttributeValue(own, kAXFrontmostAttribute, kCFBooleanTrue);
  CFRelease(own);
}

static void after(double seconds, dispatch_block_t work) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), work);
}

static void takeKeys(NSSet<NSNumber *> *known) {
  if (!wantsKeys || defi_now() - wantedAt >= 2) { wantsKeys = 0; return; }
  if (!NSApp.active) bringDefiForward();
  NSSet *showing = known ?: displaysInFullscreen(windowsOnScreen());
  NSSet *away = awayFromDesktop([displaysOfCards() setByAddingObjectsFromArray:anchors.allKeys], showing);
  Card *card = cards[@(wantsKeys)];
  if (card && ![away containsObject:@(card->display)]) {
    // The desktop is active from the start of its slide: a card ordered in now shows during it.
    if (!card->shown) [card orderIn];
    [card->panel makeKeyWindow];
    if (NSApp.active && card->panel.keyWindow) wantsKeys = 0;
  } else if (card && [showing containsObject:@(card->display)] && anchors[@(card->display)] && NSApp.active) {
    // Fronting the anchor leaves the fullscreen Space. Only once Defi is active, else the switch brings back the
    // desktop's last app; and once the card is in the strip, so the desktop slides in laid out.
    [card orderInBeside:anchors[@(card->display)]->panel];
    [anchors[@(card->display)]->panel makeKeyAndOrderFront:nil];
  }
  // Activation and Space switches land in no fixed order: again until the card has the keyboard.
  if (!wantsKeys || keysTimer) return;
  keysTimer = YES;
  after(0.1, ^{ keysTimer = NO; takeKeys(nil); });
}

/// The selected card takes the keyboard, so Return reaches it and not the window left behind. `leaving` asks to come back
/// from the window's own Space; without it, a card never pulls the user out.
void defi_cards_focus(uint64_t window, uint64_t leaving) {
  dispatch_async(dispatch_get_main_queue(), ^{
    uint32_t id = (uint32_t)window;
    if (!leaving && filledBy(@{@(id): @(-1)}, windowsOnScreen()).count) { wantsKeys = 0; return; }
    wantsKeys = id;
    wantedAt = defi_now();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      // Activation lands late, and a Space switch brings the desktop's last app back: the card asks again after either.
      [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification *n) { takeKeys(nil); }];
      [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { windowsSeen = nil; takeKeys(nil); }];
    });
    takeKeys(nil);
  });
}

static void leave(NSNumber *display, uint64_t request, double since) {
  Anchor *a = anchors[display];
  if (!a || a->request != request || defi_now() - since >= 2) return;
  windowsSeen = nil;
  if (![displaysInFullscreen(windowsOnScreen()) containsObject:display]) return;
  if (NSApp.active) { [a->panel makeKeyAndOrderFront:nil]; return; }
  bringDefiForward();
  after(0.05, ^{ leave(display, request, since); });
}

/// After a workspace switch on a display: `leaves` its fullscreen Space for the desktop, when the workspace has no window
/// to focus. A newer switch cancels a leave still waiting for Defi to come forward.
void defi_cards_leave(uint64_t display, uint64_t leaves) {
  dispatch_async(dispatch_get_main_queue(), ^{
    Anchor *a = anchors[@(display)];
    if (!a) return;
    a->request++;
    if (leaves) leave(@(display), a->request, defi_now());
  });
}

#pragma mark Showing the cards

/// A panel ordered in mid-switch lands on the fullscreen Space, over the app there. Once that outlasts any switch, it is
/// ordered out, and in again from the desktop.
static void repairCards(NSSet<NSNumber *> *away) {
  double now = defi_now();
  BOOL waits = NO;
  for (Card *card in cards.allValues) {
    BOOL off = [away containsObject:@(card->display)];
    if (!card->shown || card->panel.onActiveSpace != off) { card->misplacedSince = 0; continue; }
    if (!card->misplacedSince) card->misplacedSince = now;
    if (now - card->misplacedSince <= 1) { waits = YES; continue; }
    [card orderOut];
    card->misplacedSince = 0;
    if (!off) [card orderIn];
  }
  // No layout may come soon.
  if (!waits || repairTimer) return;
  repairTimer = YES;
  after(1.1, ^{ repairTimer = NO; windowsSeen = nil; repairCards(awayFromDesktop(displaysOfCards(), displaysInFullscreen(windowsOnScreen()))); });
}

static NSArray<NSString *> *entriesOf(NSString *text) { return text.length ? [text componentsSeparatedByString:@","] : @[]; }

/// First the selected window, the one the cards lie under, the accent colour, the displays the brain knows covered, and
/// `window:process` for each fullscreen window; then a row for each card: window, display, frame, bundle, title.
void defi_cards_show(const uint8_t *text, size_t count) {
  NSArray<NSString *> *rows = [defi_string(text, count) componentsSeparatedByString:ROW];
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!cards) { cards = [NSMutableDictionary new]; anchors = [NSMutableDictionary new]; covered = [NSSet new]; }
    NSArray<NSString *> *head = [rows[0] componentsSeparatedByString:FIELD];
    uint32_t selected = (uint32_t)head[0].longLongValue, under = (uint32_t)head[1].longLongValue, accent = (uint32_t)head[2].longLongValue;
    NSMutableDictionary *windows = [NSMutableDictionary new];
    for (NSString *pair in entriesOf(head[4])) {
      NSArray<NSString *> *p = [pair componentsSeparatedByString:@":"];
      windows[@((uint32_t)p[0].longLongValue)] = @(p[1].intValue);
    }
    fullscreen = windows;
    NSMutableDictionary<NSNumber *, NSArray<NSString *> *> *wanted = [NSMutableDictionary new];
    NSMutableSet *displays = [NSMutableSet new], *here = [NSMutableSet new], *told = [NSMutableSet new];
    for (NSUInteger i = 1; i < rows.count; i++) {
      NSArray<NSString *> *f = [rows[i] componentsSeparatedByString:FIELD];
      wanted[@((uint32_t)f[0].longLongValue)] = f;
      [displays addObject:@((uint32_t)f[1].longLongValue)];
    }
    for (NSScreen *screen in NSScreen.screens) if (screen.deviceDescription[@"NSScreenNumber"]) [here addObject:screen.deviceDescription[@"NSScreenNumber"]];
    // A Space switch reaches the brain a beat late, and a panel ordered in meanwhile lands on the fullscreen Space: where
    // there is an anchor, it answers instead.
    NSArray *seen = wanted.count || fullscreen.count ? windowsOnScreen() : @[];
    NSSet *showing = displaysInFullscreen(seen), *away = awayFromDesktop([displays setByAddingObjectsFromSet:here], showing);
    for (NSString *id in entriesOf(head[3])) if (!anchors[@((uint32_t)id.longLongValue)]) [told addObject:@((uint32_t)id.longLongValue)];
    // Every display showing its desktop gets one, so a first fullscreen Space has a way back.
    for (NSNumber *id in here) if (![away containsObject:id] && ![told containsObject:id]) addAnchor(id);
    NSMutableSet *off = [away mutableCopy];
    [off intersectSet:displays];
    [off unionSet:told];
    os_unfair_lock_lock(&cardLock);
    for (NSNumber *id in pictures.allKeys) if (!windows[id] && !wanted[id]) [pictures removeObjectForKey:id];
    os_unfair_lock_unlock(&cardLock);
    for (NSNumber *id in cards.allKeys) if (!wanted[id]) { [cards[id] close]; [cards removeObjectForKey:id]; }
    NSMutableSet *hosts = [NSMutableSet new];
    for (NSDictionary *w in seen) if (![w[(id)kCGWindowLayer] intValue]) [hosts addObject:w[(id)kCGWindowNumber]];
    for (NSNumber *id in wanted) {
      NSArray<NSString *> *f = wanted[id], *at = [f[2] componentsSeparatedByString:@","];
      Card *card = cards[id] ?: [[Card alloc] initFor:id.unsignedIntValue];
      cards[id] = card;
      card->display = (uint32_t)f[1].longLongValue;
      CGRect to = defi_ring_flipped(CGRectMake(at[0].doubleValue, at[1].doubleValue, at[2].doubleValue, at[3].doubleValue));
      if (!CGRectEqualToRect(card->panel.frame, to)) [card->panel setFrame:to display:NO];
      [card->view setBundle:f[3] title:f[4]];
      [card->view setSelected:id.unsignedIntValue == selected accent:accent];
      card->wantedUnder = under;
      card->wantedCovers = [hosts containsObject:id];
      // Panels already in stay on the desktop, out of sight: ordered out mid-switch, their slots showed the wallpaper.
      if (![off containsObject:@(card->display)]) [card orderIn];
    }
    repairCards(off);
    if (![off isEqual:covered]) defi_post([@"cards-covered\x1f" stringByAppendingString:[off.allObjects componentsJoinedByString:@","]]);
    covered = off;
    chosen = cards[@(selected)] ? selected : 0;
    if (wantsKeys != selected) wantsKeys = 0;
    if (wantsKeys) takeKeys(showing);
  });
}

void defi_cards_hide(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    for (Card *card in cards.allValues) [card close];
    for (Anchor *a in anchors.allValues) [a->panel close];
    [cards removeAllObjects];
    [anchors removeAllObjects];
  });
}

void defi_add_card_surfaces(NSMutableIndexSet *windows) {
  for (Card *card in cards.allValues) if (card->shown && card->panel.windowNumber > 0) [windows addIndex:(NSUInteger)card->panel.windowNumber];
  for (Anchor *a in anchors.allValues) if (a->panel.windowNumber > 0) [windows addIndex:(NSUInteger)a->panel.windowNumber];
}
