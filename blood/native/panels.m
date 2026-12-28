// The panels that never take focus: cheatsheet, recent windows, workspace name, the pill of a fullscreen swipe, and
// the alerts and the support panel. Each shows what Blood sends, on the main thread.
#import "chrome.h"
#import <os/lock.h>

/// Blood's `sheet_columns` and `sheet_scale`, over the natural sizes with one column, two, and so on.
uint64_t defi_sheet_columns(const double *sizes, size_t count, double width, double height);
double defi_sheet_scale(const double *sizes, size_t count, uint64_t columns, double width, double height);

static void onMain(dispatch_block_t work) { dispatch_async(dispatch_get_main_queue(), work); }

#pragma mark Cheatsheet

static const CGFloat SHEET_PADDING = 28, COLUMN_GAP = 44, CELL_GAP = 12, ROW_GAP = 8, CAP = 26;

static NSAttributedString *styled(NSString *text, NSFont *font, NSColor *color) {
  return [[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: color}];
}
static CGSize measured(NSAttributedString *text) { CGSize s = text.size; return CGSizeMake(ceil(s.width), ceil(s.height)); }

/// Shortcut keys, drawn as key caps.
@interface Chord : NSObject { @public NSMutableArray<NSAttributedString *> *caps; NSString *spoken; CGFloat width; }
@end
@implementation Chord
+ (Chord *)modifiers:(NSString *)modifiers key:(NSString *)key {
  Chord *chord = [Chord new];
  chord->caps = [NSMutableArray new];
  NSString *said = [key hasPrefix:@"Button "] ? defi_say_with(@"Button %lld", @[[key substringFromIndex:7]]) : key.length > 1 ? defi_say(key) : key;
  for (NSString *label in modifiers.length ? @[modifiers, said] : @[said]) {
    NSAttributedString *cap = defi_key_label(label, 14, NSFontWeightSemibold);
    chord->width += (chord->caps.count ? 4 : 0) + MAX(CAP, measured(cap).width + 14);
    [chord->caps addObject:cap];
  }
  chord->spoken = defi_spoken_key_label([modifiers stringByAppendingFormat:@"%@%@", modifiers.length ? @" " : @"", said]);
  return chord;
}
- (void)drawEndingAt:(CGFloat)right middle:(CGFloat)middle {
  CGFloat x = right - width;
  for (NSAttributedString *cap in caps) {
    CGSize size = measured(cap);
    CGFloat wide = MAX(CAP, size.width + 14);
    [NSColor.quaternaryLabelColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, middle - CAP / 2, wide, CAP) xRadius:6 yRadius:6] fill];
    [cap drawAtPoint:NSMakePoint(x + (wide - size.width) / 2, middle - size.height / 2)];
    x += wide + 4;
  }
}
@end

/// A section title, or a shortcut with the one that adds a modifier to it.
@interface SheetLine : NSObject { @public NSAttributedString *text, *more; Chord *chord, *added; }
@end
@implementation SheetLine
- (NSString *)spoken {
  if (!chord) return text.string;
  NSString *said = [NSString stringWithFormat:@"%@, %@", chord->spoken, text.string];
  return added ? [said stringByAppendingFormat:@", %@, %@", added->spoken, more.string] : said;
}
@end

@interface SheetView : DefiFlipped { @public NSArray<NSArray<SheetLine *> *> *columns; CGFloat scale; NSArray *spoken; }
@end
@implementation SheetView
/// Lays the columns out, and draws them or lists their frames when asked.
- (CGSize)walk:(NSArray<NSArray<SheetLine *> *> *)all draws:(BOOL)draws each:(void (^)(SheetLine *line, CGRect frame))each {
  CGFloat x = SHEET_PADDING, tallest = 0;
  for (NSArray<SheetLine *> *lines in all) {
    CGFloat keys = 0, actions = 0, addedKeys = 0, addedActions = 0;
    for (SheetLine *line in lines) if (line->chord) {
      keys = MAX(keys, line->chord->width);
      actions = MAX(actions, measured(line->text).width);
      if (!line->added) continue;
      addedKeys = MAX(addedKeys, CELL_GAP + line->added->width);
      addedActions = MAX(addedActions, measured(line->more).width);
    }
    CGFloat width = keys + CELL_GAP + actions + (addedKeys ? 2 * CELL_GAP + addedKeys + addedActions : 0), y = SHEET_PADDING;
    for (SheetLine *line in lines) {
      BOOL first = line == lines.firstObject;
      CGSize size = measured(line->text);
      if (!line->chord) {
        CGFloat top = y + (first ? 0 : 16);
        if (draws) [line->text drawAtPoint:NSMakePoint(x, top)];
        if (each) each(line, CGRectMake(x, top, size.width, size.height));
        y = top + size.height + 2 + ROW_GAP;
        continue;
      }
      // A script may hold several lines.
      CGFloat high = MAX(CAP, MAX(size.height, line->added ? measured(line->more).height : 0));
      if (draws) {
        CGFloat middle = y + high / 2;
        [line->chord drawEndingAt:x + keys middle:middle];
        [line->text drawAtPoint:NSMakePoint(x + keys + CELL_GAP, middle - size.height / 2)];
        if (line->added) {
          CGFloat right = x + keys + 2 * CELL_GAP + actions + addedKeys;
          [line->added drawEndingAt:right middle:middle];
          [line->more drawAtPoint:NSMakePoint(right + CELL_GAP, middle - measured(line->more).height / 2)];
        }
      }
      if (each) each(line, CGRectMake(x, y, width, high));
      y += high + ROW_GAP;
    }
    tallest = MAX(tallest, y - ROW_GAP);
    x += width + COLUMN_GAP;
  }
  return CGSizeMake(x - COLUMN_GAP + SHEET_PADDING, tallest + SHEET_PADDING);
}
- (void)drawRect:(NSRect)dirty {
  NSAffineTransform *scaled = [NSAffineTransform transform];
  [scaled scaleBy:scale];
  [scaled concat];
  [self walk:columns draws:YES each:nil];
}
- (NSArray *)accessibilityChildren {
  if (spoken) return spoken;
  NSMutableArray *out = [NSMutableArray new];
  [self walk:columns draws:NO each:^(SheetLine *line, CGRect f) {
    NSAccessibilityElement *element = [NSAccessibilityElement accessibilityElementWithRole:line->chord ? NSAccessibilityStaticTextRole : @"AXHeading"
      frame:NSZeroRect label:line.spoken parent:self];
    CGFloat s = self->scale;
    element.accessibilityFrameInParentSpace = CGRectMake(f.origin.x * s, f.origin.y * s, f.size.width * s, f.size.height * s);
    [out addObject:element];
  }];
  return spoken = out;
}
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityGroupRole; }
- (BOOL)isAccessibilityElement { return YES; }
@end

@interface Sheet : NSObject { @public
  NSString *text;
  NSArray<NSArray<SheetLine *> *> *groups;
  /// For one column, two, and so on: where each starts, and the natural size.
  NSArray<NSArray<NSNumber *> *> *cuts;
  double sizes[8];
  DefiPanel *panel, *closing, *idle;
  CGRect frame;
  NSString *shown;
  uint64_t turn;
}
@end
@implementation Sheet
+ (Sheet *)shared { static Sheet *one; if (!one) one = [Sheet new]; return one; }

- (NSArray<NSArray<SheetLine *> *> *)split:(NSUInteger)count {
  NSArray<NSNumber *> *starts = cuts[count - 1];
  NSMutableArray *out = [NSMutableArray new];
  for (NSUInteger i = 0; i < starts.count; i++) {
    NSUInteger from = starts[i].unsignedIntegerValue, to = i + 1 < starts.count ? starts[i + 1].unsignedIntegerValue : groups.count;
    NSMutableArray *column = [NSMutableArray new];
    for (NSUInteger g = from; g < to; g++) [column addObjectsFromArray:groups[g]];
    [out addObject:column];
  }
  return out;
}

- (void)take:(NSString *)given {
  if ([text isEqual:given]) return;
  text = given;
  NSArray<NSString *> *rows = defi_rows(given);
  NSFont *heading = defi_system_font(15, NSFontWeightSemibold), *body = defi_system_font(15, NSFontWeightRegular);
  NSString *(^action)(NSString *, NSString *) = ^(NSString *label, NSString *argument) {
    return argument.length ? defi_say_with(@"%@ %@", @[defi_say(label), argument]) : defi_say(label);
  };
  NSMutableArray *all = [NSMutableArray new], *starts = [NSMutableArray new];
  for (NSString *list in defi_fields(rows.firstObject ?: @"")) {
    NSMutableArray *one = [NSMutableArray new];
    for (NSString *at in [list componentsSeparatedByString:@","]) [one addObject:@(at.integerValue)];
    [starts addObject:one];
  }
  for (NSUInteger i = 1; i < rows.count; i++) {
    NSArray<NSString *> *f = defi_fields(rows[i]);
    SheetLine *line = [SheetLine new];
    if (f.count == 1) {
      line->text = styled(defi_say(f[0]), heading, NSColor.labelColor);
      [all addObject:[NSMutableArray new]];
    } else {
      line->chord = [Chord modifiers:f[0] key:f[1]];
      line->text = styled(action(f[2], f[3]), body, NSColor.labelColor);
      if (f.count > 4) {
        line->added = [Chord modifiers:f[4] key:f[1]];
        line->more = styled(action(f[5], f[6]), body, NSColor.labelColor);
      }
    }
    [all.lastObject addObject:line];
  }
  groups = all;
  cuts = all.count ? starts : @[];
  SheetView *ruler = [SheetView new];
  for (NSUInteger i = 0; i < cuts.count; i++) {
    CGSize size = [ruler walk:[self split:i + 1] draws:NO each:nil];
    sizes[2 * i] = size.width; sizes[2 * i + 1] = size.height;
  }
}

- (CGSize)sizeIn:(CGSize)room columns:(uint64_t *)columns whole:(CGSize *)whole {
  *columns = defi_sheet_columns(sizes, 2 * cuts.count, room.width, room.height);
  double scale = defi_sheet_scale(sizes, 2 * cuts.count, *columns, room.width, room.height);
  *whole = CGSizeMake(sizes[2 * *columns - 2] * scale, sizes[2 * *columns - 1] * scale);
  return CGSizeMake(MIN(whole->width, room.width), MIN(whole->height, room.height));
}

- (NSView *)content:(uint64_t)count whole:(CGSize)whole size:(CGSize)size {
  SheetView *view = [[SheetView alloc] initWithFrame:(CGRect){.size = whole}];
  view->columns = [self split:count];
  view->scale = whole.width / sizes[2 * count - 2];
  NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:(CGRect){.size = size}];
  scroll.drawsBackground = NO;
  scroll.horizontalScrollElasticity = whole.width > size.width ? NSScrollElasticityAutomatic : NSScrollElasticityNone;
  scroll.verticalScrollElasticity = whole.height > size.height ? NSScrollElasticityAutomatic : NSScrollElasticityNone;
  scroll.documentView = view;
  return [[DefiSurface alloc] initWithContent:scroll radius:20 fade:1];
}

- (void)fadeIn:(DefiPanel *)opened from:(float)from animates:(BOOL)animates {
  defi_fade_to(opened.contentView.layer, from, 1, animates ? 0.15 : 0, kCAMediaTimingFunctionEaseOut, 0, opened.screen);
  if (animates) defi_motion_span("cheatsheet", 0.15, 0);
}

- (void)show:(uint64_t)monitor animates:(BOOL)animates {
  NSScreen *screen = defi_screen(monitor, NO);
  if (!screen || !cuts.count) return;
  [panel close];
  panel = nil;
  CGRect area = screen.visibleFrame;
  CGSize whole;
  uint64_t columns;
  CGSize size = [self sizeIn:CGSizeMake(area.size.width - 48, area.size.height - 48) columns:&columns whole:&whole];
  CGRect wanted = defi_centered(size, area);
  BOOL same = [shown isEqual:text] && CGRectEqualToRect(frame, wanted);
  // Reopened during its closing fade: the same panel fades back from where it is.
  if (closing && same) {
    panel = closing; closing = nil; turn++;
    [self fadeIn:panel from:-1 animates:animates];
    return;
  }
  [self finishClosing];
  shown = text; frame = wanted; turn++;
  if (idle && same) {
    panel = idle; idle = nil;
  } else {
    [idle close];
    idle = nil;
    panel = [[DefiPanel alloc] initWithTitle:@"Defi keyboard shortcuts" label:defi_say(@"Defi keyboard shortcuts") style:NSWindowStyleMaskBorderless];
    [panel setFrame:wanted display:NO];
    panel.contentView = [self content:columns whole:whole size:size];
    [panel displayIfNeeded];
  }
  [self fadeIn:panel from:0 animates:animates];
  [panel orderFrontRegardless];
}

- (void)close:(BOOL)animates {
  if (!panel) return;
  DefiPanel *old = panel;
  panel = nil;
  if (!animates) { [old close]; return; }
  [self finishClosing];
  closing = old;
  // Started at once, the closing fade skipped its second and third frames.
  double lead = 2.0 / MAX(old.screen.maximumFramesPerSecond ?: 60, 1);
  defi_fade_to(old.contentView.layer, -1, 0, 0.12, kCAMediaTimingFunctionEaseIn, lead, old.screen);
  defi_motion_span("cheatsheet", 0.12, lead);
  uint64_t mine = ++turn;
  defi_after(0.12 + lead, ^{ if (self->turn == mine) [self finishClosing]; });
}

/// Keeps the closed panel for the next opening, and frees it after half a minute.
- (void)finishClosing {
  if (!closing) return;
  [closing orderOut:nil];
  [idle close];
  idle = closing;
  closing = nil;
  uint64_t mine = ++turn;
  defi_after(30, ^{ if (self->turn == mine) { [self->idle close]; self->idle = nil; } });
}
@end

void defi_sheet_set(const uint8_t *text, size_t count) {
  NSString *given = defi_string(text, count);
  onMain(^{ [Sheet.shared take:given]; });
}
void defi_sheet_show(uint64_t monitor, uint64_t animates) { onMain(^{ [Sheet.shared show:monitor animates:defi_animates(animates)]; }); }
void defi_sheet_close(uint64_t animates) { onMain(^{ [Sheet.shared close:defi_animates(animates)]; }); }

#pragma mark Recent windows

static const CGFloat PREVIEW_WIDTH = 176, PREVIEW_HEIGHT = 110, CARD = PREVIEW_WIDTH + 16, CARD_GAP = 8, RECENT_PADDING = 20, CARD_RADIUS = 14, CARD_HEIGHT = PREVIEW_HEIGHT + 40;

static NSImage *appImage(pid_t pid) {
  static NSCache<NSNumber *, NSImage *> *images;
  if (!images) { images = [NSCache new]; images.countLimit = 64; }
  NSImage *image = [images objectForKey:@(pid)] ?: [NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon;
  if (image) [images setObject:image forKey:@(pid)];
  return image;
}

static NSImageView *imageView(NSImage *image, CGRect frame) {
  NSImageView *view = [[NSImageView alloc] initWithFrame:frame];
  view.image = image;
  view.imageScaling = NSImageScaleProportionallyUpOrDown;
  return view;
}

@interface RecentCard : DefiFlipped { @public uint64_t window; BOOL pictured; }
@property (nonatomic) BOOL selected;
@end
@implementation RecentCard
- (instancetype)initWithRow:(NSArray<NSString *> *)row previews:(BOOL)previews at:(NSUInteger)index {
  self = [super initWithFrame:CGRectMake(RECENT_PADDING + index * (CARD + CARD_GAP), RECENT_PADDING, CARD, CARD_HEIGHT)];
  self.wantsLayer = YES;
  self.layer.cornerRadius = CARD_RADIUS;
  self.layer.cornerCurve = kCACornerCurveContinuous;
  window = (uint64_t)row[0].longLongValue;
  pid_t pid = row[1].intValue;
  NSString *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName ?: @"", *title = row[2].length ? row[2] : app;
  NSTextField *label = [NSTextField labelWithString:title];
  label.font = defi_system_font(13, NSFontWeightMedium);
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  label.alignment = NSTextAlignmentCenter;
  CGFloat line = ceil(label.fittingSize.height);
  label.frame = CGRectMake(6, PREVIEW_HEIGHT + 16, PREVIEW_WIDTH + 4, line);
  CGRect box = CGRectMake(8, 8, PREVIEW_WIDTH, PREVIEW_HEIGHT);
  id picture = previews ? defi_picture(window) : nil;
  CGSize size = picture ? [[picture valueForKey:@"size"] sizeValue] : CGSizeZero;
  pictured = size.width > 0 && size.height > 0;
  if (pictured) {
    double scale = MIN(MIN(PREVIEW_WIDTH / size.width, PREVIEW_HEIGHT / size.height), 1);
    NSView *shot = [[NSView alloc] initWithFrame:defi_centered(CGSizeMake(size.width * scale, size.height * scale), box)];
    shot.wantsLayer = YES;
    shot.layer.contents = [picture valueForKey:@"contents"];
    shot.layer.contentsGravity = kCAGravityResizeAspect;
    // At a twelfth of its size, linear filtering skips most pixels and breaks text into dots.
    shot.layer.minificationFilter = kCAFilterTrilinear;
    shot.layer.cornerRadius = 6;
    shot.layer.cornerCurve = kCACornerCurveContinuous;
    shot.layer.masksToBounds = YES;
    [self addSubview:shot];
    [self addSubview:imageView(appImage(pid), CGRectMake(NSMinX(shot.frame) - 6, NSMaxY(shot.frame) - 32 + 6, 32, 32))];
  } else [self addSubview:imageView(appImage(pid), defi_centered(CGSizeMake(64, 64), box))];
  [self addSubview:label];
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityButtonRole;
  self.accessibilityLabel = !app.length || [app isEqual:title] ? title : [NSString stringWithFormat:@"%@, %@", title, app];
  self.accessibilityChildren = @[];
  return self;
}
- (void)setSelected:(BOOL)selected { _selected = selected; self.accessibilitySelected = selected; self.needsDisplay = YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer { self.layer.backgroundColor = self.selected ? [NSColor.labelColor colorWithAlphaComponent:0.13].CGColor : nil; }
@end

/// How many windows lie past a side.
static NSView *badge(void) {
  NSTextField *label = [NSTextField labelWithString:@"0"];
  label.font = defi_system_font(14, NSFontWeightSemibold);
  label.textColor = [NSColor colorWithWhite:1 alpha:0.92];
  label.alignment = NSTextAlignmentCenter;
  NSView *view = [[NSView alloc] initWithFrame:CGRectMake(0, 0, 46, 30)];
  view.wantsLayer = YES;
  view.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.72].CGColor;
  view.layer.cornerRadius = 15;
  CGFloat height = ceil(label.fittingSize.height);
  label.frame = CGRectMake(0, (30 - height) / 2, 46, height);
  label.accessibilityElement = NO;
  [view addSubview:label];
  return view;
}

@interface RecentView : NSView { @public NSScrollView *scroll; NSArray<RecentCard *> *cards; NSView *before, *after; NSUInteger selection; }
@end
@implementation RecentView
- (instancetype)initWithSize:(CGSize)size rows:(NSArray<NSString *> *)rows previews:(BOOL)previews {
  self = [super initWithFrame:(CGRect){.size = size}];
  NSMutableArray *made = [NSMutableArray new];
  for (NSString *row in rows) [made addObject:[[RecentCard alloc] initWithRow:defi_fields(row) previews:previews at:made.count]];
  cards = made;
  DefiFlipped *strip = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, made.count * (CARD + CARD_GAP) - CARD_GAP + 2 * RECENT_PADDING, size.height)];
  strip.subviews = made;
  scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
  scroll.drawsBackground = NO;
  scroll.documentView = strip;
  [self addSubview:scroll];
  before = badge(); after = badge();
  before.frameOrigin = CGPointMake(12, (size.height - 30) / 2);
  after.frameOrigin = CGPointMake(size.width - 58, (size.height - 30) / 2);
  [self addSubview:before]; [self addSubview:after];
  scroll.contentView.postsBoundsChangedNotifications = YES;
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(count) name:NSViewBoundsDidChangeNotification object:scroll.contentView];
  return self;
}
/// Whether a card shows an icon although its window now has a picture.
- (BOOL)lacksPicture {
  for (RecentCard *card in cards) if (!card->pictured && defi_picture(card->window)) return YES;
  return NO;
}
/// Cards not fully in view on each side.
- (void)count {
  CGFloat left = NSMinX(scroll.contentView.bounds) - RECENT_PADDING, right = NSMaxX(scroll.contentView.bounds) - RECENT_PADDING;
  NSUInteger hidden[2] = {0, 0};
  for (NSUInteger i = 0; i < cards.count; i++) {
    CGFloat start = i * (CARD + CARD_GAP);
    hidden[0] += start < left - 0.5;
    hidden[1] += start + CARD > right + 0.5;
  }
  ((NSTextField *)before.subviews[0]).stringValue = [NSString stringWithFormat:@"\u2190 %lu", hidden[0]];
  ((NSTextField *)after.subviews[0]).stringValue = [NSString stringWithFormat:@"%lu \u2192", hidden[1]];
  before.hidden = !hidden[0]; after.hidden = !hidden[1];
}
/// Centered, so the selection never sits under a badge.
- (void)select:(NSUInteger)index animates:(BOOL)animates {
  if (index >= cards.count) return;
  if (selection < cards.count) cards[selection].selected = NO;
  selection = index;
  cards[index].selected = YES;
  CGFloat width = scroll.contentView.bounds.size.width;
  CGFloat x = MAX(0, MIN(NSMidX(cards[index].frame) - width / 2, scroll.documentView.frame.size.width - width));
  if (animates) [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
    context.duration = 0.2;
    context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1];
    self->scroll.contentView.animator.boundsOrigin = CGPointMake(x, 0);
  }];
  else scroll.contentView.boundsOrigin = CGPointMake(x, 0);
  [self count];
}
@end

static DefiPanel *recentPanel;
static RecentView *recentView;
static NSString *recentRows, *recentIDs;
static uint64_t recentMonitor;
static BOOL recentPreviews;

NSView *defi_recent_content(NSArray<NSString *> *rows, NSUInteger selection, BOOL previews, CGFloat room, CGSize *size) {
  *size = CGSizeMake(MIN(rows.count * (CARD + CARD_GAP) - CARD_GAP + 2 * RECENT_PADDING, room), CARD_HEIGHT + 2 * RECENT_PADDING);
  recentView = [[RecentView alloc] initWithSize:*size rows:rows previews:previews];
  [recentView select:selection animates:NO];
  // Concentric with the cards, like Command-Tab.
  return [[DefiSurface alloc] initWithContent:recentView radius:CARD_RADIUS + RECENT_PADDING fade:1];
}

static void showRecent(NSString *given, NSUInteger selection, uint64_t monitor, BOOL wanted) {
  NSScreen *screen = defi_screen(monitor, NO);
  if (!screen) return;
  BOOL previews = wanted && defi_capture_allowed(), motion = !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  if (recentPanel.visible && [recentRows isEqual:given] && recentMonitor == monitor && recentPreviews == previews && !(previews && [recentView lacksPicture])) {
    if (recentView->selection != selection) [recentView select:selection animates:motion];
    return;
  }
  NSArray<NSString *> *rows = defi_rows(given);
  NSMutableArray *ids = [NSMutableArray new];
  for (NSString *row in rows) [ids addObject:defi_fields(row)[0]];
  // The same windows keep their place: a title that changes updates where it is.
  BOOL same = recentPanel.visible && [recentIDs isEqual:[ids componentsJoinedByString:@","]];
  CGPoint origin = same ? recentView->scroll.contentView.bounds.origin : CGPointZero;
  CGSize size;
  NSView *content = defi_recent_content(rows, selection, previews, screen.visibleFrame.size.width - 96, &size);
  if (same) {
    recentView->scroll.contentView.boundsOrigin = origin;
    [recentView select:selection animates:motion];
  }
  recentRows = given; recentIDs = [ids componentsJoinedByString:@","]; recentMonitor = monitor; recentPreviews = previews;
  if (!recentPanel) {
    recentPanel = [[DefiPanel alloc] initWithTitle:@"Defi recent windows" label:defi_say(@"Recent windows") style:NSWindowStyleMaskBorderless];
    // Liquid Glass draws its own shadow.
    if (@available(macOS 26, *)) {} else recentPanel.hasShadow = YES;
    // A panel opened before its windows had pictures, as right after Defi starts, shows them as they come.
    [NSNotificationCenter.defaultCenter addObserverForName:DefiPicturesArrived object:nil queue:nil usingBlock:^(NSNotification *note) {
      if (recentPanel.visible && recentPreviews && [recentView lacksPicture]) showRecent(recentRows, recentView->selection, recentMonitor, YES);
    }];
  }
  recentPanel.contentView = content;
  [recentPanel setFrame:defi_centered(size, screen.visibleFrame) display:NO];
  [recentPanel orderFrontRegardless];
}

void defi_recent_show(const uint8_t *text, size_t count, uint64_t selection, uint64_t monitor, uint64_t wanted) {
  NSString *given = defi_string(text, count);
  onMain(^{ showRecent(given, selection, monitor, wanted); });
}

/// Keeps the panel for the next use, without the pictures.
void defi_recent_close(void) {
  onMain(^{
    [recentPanel orderOut:nil];
    recentPanel.contentView = [NSView new];
    recentView = nil;
    recentRows = recentIDs = nil;
  });
}

#pragma mark Workspace name

NSView *defi_name_content(NSString *name) {
  NSTextField *label = [NSTextField labelWithString:name];
  label.font = defi_system_font(28, NSFontWeightSemibold);
  CGSize text = label.fittingSize;
  // A label has two points on each side of its text.
  NSView *view = [[NSView alloc] initWithFrame:CGRectMake(0, 0, MAX(120, ceil(text.width) + 60), ceil(text.height) + 36)];
  label.frame = defi_centered(CGSizeMake(ceil(text.width), ceil(text.height)), view.bounds);
  [view addSubview:label];
  return [[DefiSurface alloc] initWithContent:view radius:20 fade:1.6];
}

static DefiPanel *namePanel;
static uint64_t nameTurn;

void defi_name_show(const uint8_t *bytes, size_t count, uint64_t monitor, uint64_t wanted) {
  NSString *name = defi_string(bytes, count);
  onMain(^{
    NSScreen *screen = defi_screen(monitor, YES);
    if (!screen) return;
    if (!namePanel) {
      namePanel = [[DefiPanel alloc] initWithTitle:@"Defi workspace name" label:defi_say(@"Workspace name") style:NSWindowStyleMaskBorderless];
      namePanel.ignoresMouseEvents = YES;
      namePanel.contentView = [NSView new];
      namePanel.contentView.wantsLayer = YES;
    }
    NSView *content = defi_name_content(name), *root = namePanel.contentView;
    [namePanel setFrame:defi_centered(content.frame.size, screen.visibleFrame) display:NO];
    root.subviews = @[content];
    BOOL animates = defi_animates(wanted), visible = namePanel.visible;
    // A name on screen swaps in place; a new one fades in like a system HUD.
    BOOL entering = !visible || [root.layer animationForKey:@"fade"];
    defi_fade_to(root.layer, visible ? -1 : 0, 1, animates && entering ? 0.12 : 0, kCAMediaTimingFunctionEaseOut, 0, screen);
    if (animates && entering) defi_motion_span("chrome", 0.12, 0);
    [namePanel orderFrontRegardless];
    uint64_t mine = ++nameTurn;
    defi_after(0.8, ^{
      if (nameTurn != mine) return;
      if (animates) {
        defi_fade_to(root.layer, -1, 0, 0.2, kCAMediaTimingFunctionEaseIn, 0, screen);
        defi_motion_span("chrome", 0.2, 0);
      }
      defi_after(animates ? 0.2 : 0, ^{ if (nameTurn == mine) [namePanel orderOut:nil]; });
    });
  });
}

void defi_name_close(void) { onMain(^{ nameTurn++; [namePanel orderOut:nil]; }); }

#pragma mark The pill of a fullscreen swipe

static const CGFloat STAGE_WIDTH = 320, STAGE_HEIGHT = 120, STAGE_PADDING = 24;

/// Names where the swipe goes. Its place on the stage is fixed: only layers move under the fingers.
@interface PillView : DefiFlipped { @public
  NSString *way;
  DefiFlipped *scaled;
  DefiSurface *surface;
  NSView *track;
  NSView *line;
  CALayer *bar;
  NSImageView *chevron, *symbol;
  NSTextField *label;
  double progress, overpull, opacity;
  BOOL armed, visible;
}
@end
@implementation PillView
- (instancetype)initWithWay:(NSString *)direction label:(NSString *)text process:(pid_t)pid {
  self = [super initWithFrame:CGRectMake(0, 0, STAGE_WIDTH, STAGE_HEIGHT)];
  self.wantsLayer = YES;
  way = direction;
  chevron = [NSImageView imageViewWithImage:[[NSImage imageWithSystemSymbolName:[@"chevron." stringByAppendingString:way] accessibilityDescription:nil]
    imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightBold]]];
  NSImage *icon = pid ? appImage(pid) : nil;
  if (!pid) symbol = [NSImageView imageViewWithImage:[[NSImage imageWithSystemSymbolName:@"rectangle.stack" accessibilityDescription:nil]
    imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightSemibold]]];
  label = [NSTextField labelWithString:text];
  label.font = defi_system_font(15, NSFontWeightSemibold);
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  NSMutableArray<NSView *> *parts = [NSMutableArray new];
  if (icon) [parts addObject:imageView(icon, CGRectMake(0, 0, 24, 24))];
  else if (symbol) [parts addObject:symbol];
  [parts addObject:label];
  [parts insertObject:chevron atIndex:[way isEqual:@"left"] ? 0 : parts.count];
  CGFloat x = 18, tall = 0;
  for (NSView *part in parts) {
    CGSize size = icon && part == parts[[way isEqual:@"left"] ? 1 : 0] ? CGSizeMake(24, 24) : part.fittingSize;
    if (part == label) {
      // Two points on each side of its text.
      size.width = MIN(ceil(size.width) - 4, 190);
      part.frame = CGRectMake(x - 2, 0, size.width + 4, size.height);
    } else part.frame = (CGRect){{x, 0}, size};
    x += size.width + 10;
    tall = MAX(tall, size.height);
  }
  DefiFlipped *content = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, x - 10 + 18, 12 + tall + 7 + 3.5 + 12)];
  for (NSView *part in parts) {
    part.frameOrigin = CGPointMake(part.frame.origin.x, 12 + (tall - part.frame.size.height) / 2);
    [content addSubview:part];
  }
  track = [[DefiFlipped alloc] initWithFrame:CGRectMake(18, 12 + tall + 7, content.frame.size.width - 36, 3.5)];
  track.wantsLayer = YES;
  track.layer.cornerRadius = 1.75;
  track.layer.masksToBounds = YES;
  bar = [CALayer layer];
  bar.cornerRadius = 1.75;
  [track.layer addSublayer:bar];
  [content addSubview:track];
  surface = [[DefiSurface alloc] initWithContent:content radius:22 fade:1.5];
  CGSize size = content.frame.size;
  BOOL across = [way isEqual:@"left"] || [way isEqual:@"right"];
  surface.frame = CGRectMake([way isEqual:@"left"] ? STAGE_PADDING : [way isEqual:@"right"] ? STAGE_WIDTH - STAGE_PADDING - size.width : (STAGE_WIDTH - size.width) / 2,
    across ? (STAGE_HEIGHT - size.height) / 2 : [way isEqual:@"up"] ? STAGE_PADDING : STAGE_HEIGHT - STAGE_PADDING - size.height, size.width, size.height);
  scaled = [[DefiFlipped alloc] initWithFrame:self.bounds];
  scaled.wantsLayer = YES;
  [scaled addSubview:surface];
  line = [[NSView alloc] initWithFrame:surface.frame];
  line.wantsLayer = YES;
  line.layer.cornerRadius = 22;
  line.layer.cornerCurve = kCACornerCurveContinuous;
  [scaled addSubview:line];
  [self addSubview:scaled];
  return self;
}
- (CATransform3D)scaling:(double)scale {
  CGFloat x = NSMidX(surface.frame), y = NSMidY(surface.frame);
  return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), scale, scale, 1), -x, -y, 0);
}
/// Sets what the fingers ask for now; `seconds` lets arming spring and leaving fade.
- (void)place:(double)seconds spring:(BOOL)spring {
  double travel = 20 * progress + 10 * overpull - 12, scale = !visible ? 0.92 : armed ? 1.04 : 0.95 + 0.05 * progress;
  CATransform3D slide = [way isEqual:@"left"] ? CATransform3DMakeTranslation(travel, 0, 0) : [way isEqual:@"right"] ? CATransform3DMakeTranslation(-travel, 0, 0)
    : [way isEqual:@"up"] ? CATransform3DMakeTranslation(0, travel, 0) : CATransform3DMakeTranslation(0, -travel, 0);
  NSColor *accent = NSColor.controlAccentColor;
  CGFloat width = track.bounds.size.width, filled = MAX(0.001, progress) * width;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  float clear = visible ? armed ? 1 : (float)opacity : 0;
  CATransform3D wanted = [self scaling:scale];
  if (seconds > 0) {
    CABasicAnimation *(^toward)(NSString *) = ^CABasicAnimation *(NSString *path) {
      CABasicAnimation *a = spring ? [[CASpringAnimation alloc] initWithPerceptualDuration:seconds bounce:0.28] : [CABasicAnimation animation];
      if (!spring) { a.duration = seconds; a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]; }
      a.keyPath = path;
      return a;
    };
    CABasicAnimation *size = toward(@"sublayerTransform"), *fade = toward(@"opacity");
    size.fromValue = [NSValue valueWithCATransform3D:(scaled.layer.presentationLayer ?: scaled.layer).sublayerTransform];
    fade.fromValue = @((scaled.layer.presentationLayer ?: scaled.layer).opacity);
    [scaled.layer addAnimation:size forKey:@"size"];
    [scaled.layer addAnimation:fade forKey:@"fade"];
  }
  self.layer.sublayerTransform = slide;
  scaled.layer.sublayerTransform = wanted;
  scaled.layer.opacity = clear;
  bar.frame = CGRectMake([way isEqual:@"left"] ? 0 : [way isEqual:@"right"] ? width - filled : (width - filled) / 2, 0, filled, 3.5);
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    self->track.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.14].CGColor;
    self->bar.backgroundColor = (self->armed ? accent : [NSColor.labelColor colorWithAlphaComponent:0.55]).CGColor;
    self->line.layer.borderColor = (self->armed ? [accent colorWithAlphaComponent:0.65] : [NSColor.labelColor colorWithAlphaComponent:0.1]).CGColor;
  }];
  line.layer.borderWidth = armed ? 1.5 : 0.75;
  chevron.contentTintColor = armed ? accent : NSColor.secondaryLabelColor;
  label.textColor = symbol.contentTintColor = armed ? NSColor.labelColor : NSColor.secondaryLabelColor;
  [CATransaction commit];
}
@end

typedef struct { int way; double progress, overpull, opacity; BOOL armed; } PillState;
static os_unfair_lock pillLock = OS_UNFAIR_LOCK_INIT;
static PillState pillWanted;
static BOOL pillQueued;
static DefiPanel *pillPanel;
static PillView *pills[2];
static uint64_t pillMonitor, pillTurn;

static void movePill(PillState s) {
  if (!pills[0] && !pills[1]) return;
  PillView *pill = s.way ? pills[s.way > 0] : nil, *shown = pillPanel.contentView.subviews.firstObject;
  if (!pill) {
    if (!shown || !shown->visible) return;
    shown->visible = shown->armed = NO;
    shown->progress = shown->overpull = 0;
    [shown place:0 spring:NO];
    return;
  }
  NSScreen *screen = defi_screen(pillMonitor, YES);
  if (!screen) return;
  pillTurn++;
  if (pill != shown) {
    pillPanel.contentView.subviews = @[pill];
    CGRect all = screen.frame;
    CGFloat x = NSMidX(all) - STAGE_WIDTH / 2, y = NSMidY(all) - STAGE_HEIGHT / 2;
    if ([pill->way isEqual:@"left"]) x = NSMinX(all) + 6;
    if ([pill->way isEqual:@"right"]) x = NSMaxX(all) - STAGE_WIDTH - 6;
    // Below the menu bar and the notch.
    if ([pill->way isEqual:@"up"]) y = NSMaxY(screen.visibleFrame) - STAGE_HEIGHT - 6;
    if ([pill->way isEqual:@"down"]) y = NSMinY(all) + 6;
    [pillPanel setFrame:CGRectMake(x, y, STAGE_WIDTH, STAGE_HEIGHT) display:YES];
  }
  BOOL arms = pill->armed != s.armed && pill->visible;
  pill->progress = s.progress; pill->overpull = s.overpull; pill->opacity = s.opacity; pill->armed = s.armed; pill->visible = YES;
  [pill place:arms && defi_animates(YES) ? 0.24 : 0 spring:YES];
  if (!pillPanel.visible) [pillPanel orderFrontRegardless];
}

/// From any thread, for each move of the fingers: `way` is -1 for the target behind, 1 for the one ahead, 0 for none.
void defi_pill_move(int way, double progress, double overpull, double opacity, BOOL armed) {
  os_unfair_lock_lock(&pillLock);
  pillWanted = (PillState){way, progress, overpull, opacity, armed};
  BOOL queued = pillQueued;
  pillQueued = YES;
  os_unfair_lock_unlock(&pillLock);
  if (queued) return;
  onMain(^{
    os_unfair_lock_lock(&pillLock);
    PillState now = pillWanted;
    pillQueued = NO;
    os_unfair_lock_unlock(&pillLock);
    movePill(now);
  });
}

NSView *defi_pill_view(NSString *row) {
  NSArray<NSString *> *f = defi_fields(row);
  if (!f[0].length) return nil;
  pid_t pid = f[2].intValue;
  NSString *app = pid ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName : nil;
  NSString *name = app.length ? app : f[1].length ? f[1] : defi_say_with(@"Workspace %lld", @[f[3]]);
  return [[PillView alloc] initWithWay:f[0] label:name process:pid];
}

void defi_pill_set(const uint8_t *text, size_t count, uint64_t monitor) {
  NSArray<NSString *> *rows = defi_rows(defi_string(text, count));
  if (rows.count != 2) return;
  onMain(^{
    if (!pillPanel) {
      pillPanel = [[DefiPanel alloc] initWithTitle:@"Defi fullscreen swipe" label:defi_say(@"Fullscreen swipe target") style:NSWindowStyleMaskBorderless];
      pillPanel.ignoresMouseEvents = YES;
      pillPanel.contentView = [NSView new];
      pillPanel.contentView.wantsLayer = YES;
    }
    pillMonitor = monitor;
    for (int i = 0; i < 2; i++) pills[i] = (PillView *)defi_pill_view(rows[i]);
  });
}

void defi_pill_close(void) {
  onMain(^{
    pills[0] = pills[1] = nil;
    if (!pillPanel.visible) return;
    PillView *shown = pillPanel.contentView.subviews.firstObject;
    BOOL fades = defi_animates(YES);
    shown->visible = shown->armed = NO;
    [shown place:fades ? 0.14 : 0 spring:NO];
    uint64_t mine = ++pillTurn;
    defi_after(fades ? 0.14 : 0, ^{
      if (pillTurn != mine) return;
      [pillPanel orderOut:nil];
      pillPanel.contentView.subviews = @[];
    });
  });
}

#pragma mark Alerts

static BOOL ask(NSString *title, NSString *text, NSAlertStyle style, NSArray<NSString *> *buttons) {
  NSAlert *alert = [NSAlert new];
  alert.alertStyle = style;
  alert.messageText = defi_say(title);
  alert.informativeText = defi_say(text);
  for (NSString *button in buttons) [alert addButtonWithTitle:defi_say(button)];
  [NSApp activateIgnoringOtherApps:YES];
  return [alert runModal] == NSAlertFirstButtonReturn;
}

void defi_alert_show(const uint8_t *title, size_t titleCount, const uint8_t *text, size_t count) {
  NSString *said = defi_string(title, titleCount), *why = defi_string(text, count);
  defi_modal(^{ ask(said, why, NSAlertStyleWarning, @[@"OK"]); });
}

void defi_alert_startup(const uint8_t *text, size_t count) {
  if (!defi_runs_from_app()) return;
  NSString *why = defi_string(text, count);
  defi_on_main(^{
    [NSApplication sharedApplication].activationPolicy = NSApplicationActivationPolicyAccessory;
    if (!NSApp.running) [NSApp finishLaunching];
    ask(@"Defi Could Not Start", why, NSAlertStyleWarning, @[@"OK"]);
  });
}

void defi_alert_tiling(void) {
  defi_modal(^{
    if (ask(@"macOS Tiled This Window Too",
      @"macOS also tiles a window you drag to a screen edge or the menu bar, so it resized this one before Defi moved it where you dropped it. Turn off its tiling in Desktop & Dock to drag there smoothly. Defi will not show this again; Settings › Mouse & Trackpad keeps a reminder while it is on.",
      NSAlertStyleWarning, @[@"Open Desktop & Dock", @"Not Now"])) defi_visit(@"x-apple.systempreferences:com.apple.Desktop-Settings.extension");
  });
}
