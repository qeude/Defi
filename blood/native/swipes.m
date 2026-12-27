// The fingers on the trackpad: AppKit gives their touches to the main thread only, the swipe is recognised on the taps'.
#import "input.h"
#import <os/lock.h>

/// The overlay's, from any thread: where a pan's content goes. The pill's, over a fullscreen window.
void defi_overlay_travel(uint64_t pan, double travel, double at);
void defi_pill_move(int way, double progress, double overpull, double opacity, BOOL armed);

uint64_t defi_detents_size(void);
uint64_t defi_detents_taps(void *detents, double travel, double now);
uint64_t defi_detents_pan(const void *detents, uint64_t *blind);
void defi_detents_pill(const void *detents, double travel, double *out, size_t room);

static os_unfair_lock setupLock = OS_UNFAIR_LOCK_INIT;
static uint64_t stripFingers, overviewFingers;
static BOOL pinches;

#pragma mark Touches

/// A swipe keeps its touches until the last one lifts; before it, fewer fingers wake nothing. Main thread only.
static BOOL swiping;
static double aspect = 1;

/// The fingers touching the trackpad; NO for an event about no touch, such as macOS starting its own scroll mid-swipe, or
/// about too few.
static BOOL readTouches(NSEvent *event, uint64_t least, Contacts *out) {
  NSSet<NSTouch *> *down = [event touchesMatchingPhase:NSTouchPhaseTouching inView:nil];
  if (!swiping) {
    if (down.count < least) return NO;
    swiping = YES;
  } else if (!down.count) {
    if (![event touchesMatchingPhase:NSTouchPhaseAny inView:nil].count) return NO;
    swiping = NO;
  }
  NSSize size = down.anyObject.deviceSize;
  if (size.width > 0 && size.height > 0) aspect = size.height / size.width;
  for (NSTouch *t in down) {
    if (out->count == 12) break;
    out->at[out->count++] = (Contact){(int64_t)[(NSObject *)t.identity hash], t.normalizedPosition.x, t.normalizedPosition.y};
  }
  return YES;
}

void defi_touches(CGEventRef event) {
  os_unfair_lock_lock(&setupLock);
  uint64_t strip = stripFingers >= 3 ? stripFingers : UINT64_MAX, least = MIN(strip, overviewFingers ?: UINT64_MAX);
  BOOL pinch = pinches;
  os_unfair_lock_unlock(&setupLock);
  // Only an open Overview takes a pinch: a closed one wakes the main thread for no touch.
  pinch = pinch && defi_in_overview();
  if (!pinch && least == UINT64_MAX) return;
  __block uint64_t announced = 0;
  defi_step(^(void *t, double *out) { announced = defi_taps_announced(t); return 0ull; });
  CGEventRef copy = CGEventCreateCopy(event);
  if (!copy) return;
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    NSEvent *e = [NSEvent eventWithCGEvent:copy];
    CGPoint at = CGEventGetLocation(copy);
    Contacts now = {0};
    if (pinch && e.type == NSEventTypeMagnify && e.magnification != 0) {
      defi_post([NSString stringWithFormat:@"input\x1f" "31\x1f%.17g\x1f%.17g\x1f%.17g", e.magnification, at.x, at.y]);
    } else if (least != UINT64_MAX && e && readTouches(e, least, &now)) {
      Tapped read = {.at = CGEventGetTimestamp(copy) / 1e9, .clock = defi_event_seconds(copy), .flags = CGEventGetFlags(copy), .x = at.x, .y = at.y};
      double shape = aspect;
      defi_on_taps(^{
        Tapped heard = read;
        heard.now = defi_now();
        const Tapped *event = &heard;
        const Contacts *touches = &now;
        defi_step(^(void *t, double *out) { return defi_taps_touched(t, touches, event, shape, announced, out, TOLD); });
      });
    }
    CFRelease(copy);
  });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

/// Behind the touches the main thread still has to read.
static void waitThen(double delay, uint64_t what, uint64_t step) {
  dispatch_block_t hop = ^{
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      defi_on_taps(^{ defi_step(^(void *t, double *out) { return defi_taps_waited(t, what, step, defi_now(), out, TOLD); }); });
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
  };
  if (delay <= 0) return hop();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), hop);
}

#pragma mark What macOS keeps for itself

static BOOL enabled(NSString *key) {
  static NSString *const domains[] = {@"com.apple.AppleMultitouchTrackpad", @"com.apple.driver.AppleBluetoothMultitouch.trackpad"};
  for (int i = 0; i < 2; i++) {
    id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)domains[i]));
    if ([value isKindOfClass:NSNumber.class]) return [value intValue] != 0;
  }
  // A key never written keeps macOS's default: swipes taken, three-finger drag off.
  return ![key hasSuffix:@"Drag"];
}

/// The axes macOS leaves free for a swipe with this many fingers: 1 sideways, 2 up and down.
static int freeAxes(uint64_t fingers) {
  if (fingers < 3) return 3;
  NSString *name = fingers == 3 ? @"Three" : @"Four";
  if (fingers == 3 && enabled(@"TrackpadThreeFingerDrag")) return 0;
  return (enabled([NSString stringWithFormat:@"Trackpad%@FingerHorizSwipeGesture", name]) ? 0 : 1)
    | (enabled([NSString stringWithFormat:@"Trackpad%@FingerVertSwipeGesture", name]) ? 0 : 2);
}

/// Off the taps' thread: each read asks another process, which a swipe must never wait for.
static void readSettings(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("defi.trackpad", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_UTILITY, 0)); });
  dispatch_async(queue, ^{
    // Drops this process's copies, so a change in System Settings shows up.
    CFPreferencesAppSynchronize(CFSTR("com.apple.AppleMultitouchTrackpad"));
    CFPreferencesAppSynchronize(CFSTR("com.apple.driver.AppleBluetoothMultitouch.trackpad"));
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication);
    id natural = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("com.apple.swipescrolldirection"), kCFPreferencesAnyApplication));
    BOOL follows = ![natural isKindOfClass:NSNumber.class] || [natural boolValue];
    os_unfair_lock_lock(&setupLock);
    uint64_t strip = stripFingers, overview = overviewFingers;
    os_unfair_lock_unlock(&setupLock);
    int axes = freeAxes(strip), vertical = freeAxes(overview) & 2;
    defi_step(^(void *t, double *out) { defi_taps_trackpad(t, follows, axes & 1, axes & 2, vertical); return 0ull; });
  });
}

void defi_swipes_setup(uint64_t strip, uint64_t overview, BOOL pinch) {
  os_unfair_lock_lock(&setupLock);
  stripFingers = strip; overviewFingers = overview; pinches = pinch;
  os_unfair_lock_unlock(&setupLock);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidDeactivateApplicationNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
      NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
      if ([app.bundleIdentifier isEqual:@"com.apple.systempreferences"]) readSettings();
    }];
  });
  readSettings();
}

#pragma mark Under a pan

static os_unfair_lock panLock = OS_UNFAIR_LOCK_INIT;
/// The pan the brain gave, its latest travel, and whether the main thread will look at it.
static void *detents;
static BOOL follows, taps, waits;
static uint64_t traveller;
static double travelled;

static void feel(void) {
  os_unfair_lock_lock(&panLock);
  waits = NO;
  uint64_t blind = 0;
  BOOL here = follows && defi_detents_pan(detents, &blind) == traveller;
  BOOL tap = here && taps && defi_detents_taps(detents, travelled, defi_now());
  double pill[5];
  if (here && blind) defi_detents_pill(detents, travelled, pill, 5);
  os_unfair_lock_unlock(&panLock);
  // Firmer over a fullscreen window, where nothing else shows the step.
  if (tap) [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:blind ? NSHapticFeedbackPatternGeneric : NSHapticFeedbackPatternAlignment
                                                           performanceTime:NSHapticFeedbackPerformanceTimeNow];
  if (here && blind) defi_pill_move((int)pill[0], pill[1], pill[2], pill[3], pill[4] != 0);
}

/// Call with the lock held.
static void feelSoon(void) {
  uint64_t blind;
  if (waits || !follows || defi_detents_pan(detents, &blind) != traveller) return;
  waits = YES;
  dispatch_async(dispatch_get_main_queue(), ^{ feel(); });
}

void defi_swipes_follow(const void *pan, uint64_t haptics) {
  os_unfair_lock_lock(&panLock);
  if (!detents) detents = malloc(defi_detents_size());
  memcpy(detents, pan, defi_detents_size());
  follows = YES;
  taps = haptics != 0;
  feelSoon();
  os_unfair_lock_unlock(&panLock);
}

void defi_swipes_release(void) {
  os_unfair_lock_lock(&panLock);
  follows = NO;
  os_unfair_lock_unlock(&panLock);
}

BOOL defi_swiped(const double *row) {
  if (row[0] == 30) { waitThen(row[1], row[2], row[3]); return YES; }
  if (row[0] != 21) return NO;
  defi_overlay_travel(row[2], row[3], row[1]);
  os_unfair_lock_lock(&panLock);
  traveller = row[2];
  travelled = row[3];
  feelSoon();
  os_unfair_lock_unlock(&panLock);
  return YES;
}
