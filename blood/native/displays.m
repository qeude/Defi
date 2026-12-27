// The display arrangement, the pointer that follows the desk across it, and System Settings' Displays pane.
#import "mac.h"
#import <os/lock.h>

#pragma mark Arrangement

/// A row for each active display: number, main, mirrored, hardware name, frame.
static NSArray<NSString *> *activeDisplays(void) {
  uint32_t count = 0;
  CGDirectDisplayID displays[32];
  NSMutableArray *rows = [NSMutableArray new];
  if (CGGetActiveDisplayList(32, displays, &count) != kCGErrorSuccess) return rows;
  for (uint32_t i = 0; i < count; i++) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displays[i]);
    NSString *hardware = uuid ? CFBridgingRelease(CFUUIDCreateString(NULL, uuid)) : @"";
    if (uuid) CFRelease(uuid);
    [rows addObject:[@[@(displays[i]).stringValue, CGMainDisplayID() == displays[i] ? @"1" : @"0", CGDisplayIsInMirrorSet(displays[i]) ? @"1" : @"0",
      hardware, defi_frame(CGDisplayBounds(displays[i]))] componentsJoinedByString:FIELD]];
  }
  return rows;
}

uint64_t defi_displays_read(void) {
  @autoreleasepool { return defi_answer([activeDisplays() componentsJoinedByString:ROW]); }
}

typedef struct { CGDirectDisplayID id; CGRect frame; } Placed;

/// `text`: rows of a display number and its frame, in ascending order.
static size_t placedIn(NSString *text, Placed *out) {
  size_t count = 0;
  for (NSString *row in [text componentsSeparatedByString:ROW]) {
    NSArray<NSString *> *f = [row componentsSeparatedByString:FIELD];
    NSArray<NSString *> *n = [f.lastObject componentsSeparatedByString:@","];
    if (f.count != 2 || n.count != 4 || count == 32) continue;
    out[count++] = (Placed){(CGDirectDisplayID)f[0].longLongValue, CGRectMake(n[0].doubleValue, n[1].doubleValue, n[2].doubleValue, n[3].doubleValue)};
  }
  return count;
}

static CGError place(const Placed *displays, size_t count, CGConfigureOption scope) {
  CGDisplayConfigRef transaction = NULL;
  CGError error = CGBeginDisplayConfiguration(&transaction);
  if (error || !transaction) return error;
  for (size_t i = 0; i < count; i++) {
    CGPoint at = displays[i].frame.origin;
    error = !(fabs(at.x) <= INT32_MAX && fabs(at.y) <= INT32_MAX) ? kCGErrorRangeCheck
      : CGConfigureDisplayOrigin(transaction, displays[i].id, (int32_t)at.x, (int32_t)at.y);
    if (error) { CGCancelDisplayConfiguration(transaction); return error; }
  }
  return CGCompleteDisplayConfiguration(transaction, scope);
}

static BOOL shows(const Placed *displays, size_t count) {
  uint32_t active = 0;
  CGGetActiveDisplayList(0, NULL, &active);
  if (active != count) return NO;
  for (size_t i = 0; i < count; i++) if (!CGDisplayIsActive(displays[i].id) || !CGRectEqualToRect(CGDisplayBounds(displays[i].id), displays[i].frame)) return NO;
  return YES;
}

void defi_displays_arrange(const uint8_t *wanted, size_t wantedCount, const uint8_t *current, size_t currentCount) {
  @autoreleasepool {
    NSString *next = defi_string(wanted, wantedCount), *last = defi_string(current, currentCount);
    dispatch_async(dispatch_get_main_queue(), ^{
      Placed to[32], from[32];
      size_t count = placedIn(next, to), before = placedIn(last, from);
      // `ForAppOnly` lets WindowServer put the desk back after a crash.
      CGError error = place(to, count, kCGConfigureForAppOnly);
      NSArray *seen = activeDisplays();
      if ((error || !shows(to, count)) && !shows(from, before)) place(from, before, kCGConfigureForAppOnly);
      NSString *head = [@[@"arranged", @(error).stringValue, @(seen.count).stringValue] componentsJoinedByString:FIELD];
      defi_post([[[@[head] arrayByAddingObjectsFromArray:seen] arrayByAddingObjectsFromArray:activeDisplays()] componentsJoinedByString:ROW]);
    });
  }
}

/// For the session: an app's own arrangement is undone at exit, back to whatever the session keeps.
int64_t defi_displays_restore(const uint8_t *frames, size_t length) {
  @autoreleasepool {
    __block CGError error = 0;
    NSString *text = defi_string(frames, length);
    defi_on_main(^{
      Placed to[32];
      error = place(to, placedIn(text, to), kCGConfigureForSession);
    });
    return error;
  }
}

#pragma mark Pointer

uint64_t defi_pointer_destination(const double *at, size_t atCount, const double *maps, size_t mapsCount, uint64_t count, double *out, size_t outCount);

/// The technical map, then the desk: a number and a frame for each display. Guarded by `mapLock`.
static double maps[2 * 32 * 5];
static size_t mapped, desked;
static BOOL differs;
static uint64_t warps;
static os_unfair_lock mapLock = OS_UNFAIR_LOCK_INIT;
static BOOL active = YES;
static void (*routingChanged)(BOOL);

static void setRouting(void (^change)(void)) {
  os_unfair_lock_lock(&mapLock);
  BOOL before = active && differs;
  change();
  if ((active && differs) != before && routingChanged) routingChanged(!before);
  os_unfair_lock_unlock(&mapLock);
}

void defi_displays_map(const double *technical, size_t technicalCount, const double *desk, size_t deskCount) {
  if (technicalCount > 32 * 5 || deskCount > 32 * 5) return;
  setRouting(^{
    memcpy(maps, technical, technicalCount * sizeof(double));
    memcpy(maps + technicalCount, desk, deskCount * sizeof(double));
    mapped = technicalCount / 5;
    desked = deskCount / 5;
    differs = technicalCount != deskCount || memcmp(maps, maps + technicalCount, deskCount * sizeof(double)) != 0;
  });
}

void defi_displays_route_active(uint64_t on) { setRouting(^{ active = on != 0; }); }

uint64_t defi_displays_warps(void) {
  os_unfair_lock_lock(&mapLock);
  uint64_t count = warps;
  os_unfair_lock_unlock(&mapLock);
  return count;
}

/// `heard` runs now and on every change, under the lock: without a staircase no move needs the tap.
void defi_displays_on_routing(void (*heard)(BOOL)) {
  os_unfair_lock_lock(&mapLock);
  routingChanged = heard;
  heard(active && differs);
  os_unfair_lock_unlock(&mapLock);
}

/// Whether the pointer is well inside a display, or stays inside it: nearly every move ends here.
static BOOL staysInside(CGPoint at, double dx, double dy) {
  for (size_t i = 0; i < mapped; i++) {
    const double *m = maps + 5 * i;
    double x = at.x - m[1], y = at.y - m[2];
    if (x < 0 || y < 0 || x >= m[3] || y >= m[4]) continue;
    return !((x < 1 && x + dx < 0) || (x >= m[3] - 1 && x + dx > m[3] - 1) || (y < 1 && y + dy < 0) || (y >= m[4] - 1 && y + dy > m[4] - 1));
  }
  return NO;
}

/// Moves a pointer event across a desk edge the staircase opened. For the tap's own thread.
BOOL defi_displays_route(CGEventRef event) {
  static CGEventSourceRef source;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    // A warp otherwise freezes the pointer for 0.25 s; the source sets it for the process as long as it lives.
    source = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
    if (source) CGEventSourceSetLocalEventsSuppressionInterval(source, 0);
  });
  CGPoint at = CGEventGetLocation(event);
  double move[4] = {at.x, at.y, CGEventGetDoubleValueField(event, kCGMouseEventDeltaX), CGEventGetDoubleValueField(event, kCGMouseEventDeltaY)};
  double to[2];
  // The warp stays under the lock, so a new map never waits behind a crossing of the old one.
  os_unfair_lock_lock(&mapLock);
  BOOL crossed = active && differs && !staysInside(at, move[2], move[3])
    && defi_pointer_destination(move, 4, maps, 5 * (mapped + desked), mapped, to, 2)
    && CGWarpMouseCursorPosition(CGPointMake(to[0], to[1])) == kCGErrorSuccess;
  if (crossed) {
    CGAssociateMouseAndMouseCursorPosition(true);
    CGEventSetLocation(event, CGPointMake(to[0], to[1]));
    warps++;
  }
  os_unfair_lock_unlock(&mapLock);
  return crossed;
}

#pragma mark The Displays pane

/// Its name in every language: System Settings can run in its own. Empty when macOS keeps the names elsewhere.
static NSSet<NSString *> *paneNames(void) {
  static NSMutableSet *names;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    names = [NSMutableSet new];
    NSDictionary *table = [NSDictionary dictionaryWithContentsOfFile:@"/System/Library/ExtensionKit/Extensions/DisplaysExt.appex/Contents/Resources/InfoPlist.loctable"];
    for (id strings in table.allValues) {
      id name = [strings isKindOfClass:NSDictionary.class] ? strings[@"CFBundleDisplayName"] : nil;
      if ([name isKindOfClass:NSString.class]) [names addObject:name];
    }
  });
  return names;
}

/// Without names to compare, any pane may be Displays.
BOOL defi_displays_pane_shown(NSArray<NSString *> *titles) {
  return !paneNames().count || [paneNames() intersectsSet:[NSSet setWithArray:titles]];
}

static pid_t settings;
static AXObserverRef settingsObserver;
/// The latest reading wins: an older one, or its retries, says nothing. Main thread.
static uint64_t readings;

static void readPane(uint64_t reading, int attempt);

static void paneChanged(AXObserverRef o, AXUIElementRef e, CFStringRef name, void *context) { readPane(++readings, 1); }

static NSArray<NSString *> *windowTitles(AXUIElementRef app) {
  AXError error = 0;
  NSArray *windows = defi_value(app, kAXWindowsAttribute, &error);
  if (error || ![windows isKindOfClass:NSArray.class]) return nil;
  NSMutableArray *titles = [NSMutableArray new];
  for (id window in windows) {
    AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)window, READ_SECONDS);
    NSString *title = defi_value((__bridge AXUIElementRef)window, kAXTitleAttribute, &error);
    if (error || ![title isKindOfClass:NSString.class]) return nil;
    [titles addObject:title];
  }
  return titles;
}

/// Its source joins the run loop once a first reading succeeds; changes from before wait in it.
static AXObserverRef watchPane(pid_t pid, AXUIElementRef app) {
  AXObserverRef made = NULL;
  if (AXObserverCreate(pid, paneChanged, &made)) return NULL;
  // A window can open with its title already set, which posts no title change.
  if (AXObserverAddNotification(made, app, kAXTitleChangedNotification, NULL) || AXObserverAddNotification(made, app, kAXWindowCreatedNotification, NULL)) {
    CFRelease(made);
    return NULL;
  }
  return made;
}

static void tellPane(BOOL shown) { defi_post(shown ? @"displays-pane\x1f" "1" : @"displays-pane\x1f" "0"); }

static void readPane(uint64_t reading, int attempt) {
  static dispatch_queue_t queue;
  if (!queue) queue = dispatch_queue_create("defi.displays-pane", DISPATCH_QUEUE_SERIAL);
  if (reading != readings || !settings) return;
  pid_t pid = settings;
  AXObserverRef known = settingsObserver ? (AXObserverRef)CFRetain(settingsObserver) : NULL;
  dispatch_async(queue, ^{
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, READ_SECONDS);
    AXObserverRef observer = known ?: watchPane(pid, app);
    NSArray *titles = observer ? windowTitles(app) : nil;
    CFRelease(app);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (reading == readings) {
        if (titles && !settingsObserver) {
          settingsObserver = (AXObserverRef)CFRetain(observer);
          CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopCommonModes);
        }
        // System Settings refuses Accessibility for a moment while it launches; a pane that stays unknown may be Displays.
        if (titles) tellPane(defi_displays_pane_shown(titles));
        else if (attempt >= 20) tellPane(YES);
        else dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ readPane(reading, attempt + 1); });
      }
      if (observer) CFRelease(observer);
    });
  });
}

static void paneAppActive(NSRunningApplication *app) {
  readings++;
  if (settingsObserver) {
    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(settingsObserver), kCFRunLoopCommonModes);
    CFRelease(settingsObserver);
    settingsObserver = NULL;
  }
  settings = [app.bundleIdentifier isEqual:@"com.apple.systempreferences"] ? app.processIdentifier : 0;
  if (settings) readPane(++readings, 1); else tellPane(NO);
}

/// Posts `displays-pane` when the Displays pane comes to the front or leaves it.
void defi_displays_watch_pane(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    static id token;
    if (token) return;
    token = [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil
      queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { paneAppActive(n.userInfo[NSWorkspaceApplicationKey]); }];
    // Defi usually starts right after the Accessibility grant, inside System Settings.
    paneAppActive(NSWorkspace.sharedWorkspace.frontmostApplication);
  });
}
