// The run loop, the queue of events Blood reads, displays and WindowServer's windows.
#import "mac.h"
#import <ColorSync/ColorSync.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <os/lock.h>
#import <pthread.h>
#import <xlocale.h>
__asm__(".linker_option \"-framework\", \"AppKit\"");
__asm__(".linker_option \"-framework\", \"ApplicationServices\"");
__asm__(".linker_option \"-framework\", \"ColorSync\"");

static os_unfair_lock queueLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSData *> *queued;
static int wakes[2] = {-1, -1};
/// The answer to the last question, read by the thread that asked.
static NSData *answer;

/// A question to WindowServer, answered aside while Blood hears of windows that open.
static pthread_mutex_t askLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t askTurn = PTHREAD_COND_INITIALIZER;
static BOOL asking;
static NSData *asked;

double defi_now(void) { return NSProcessInfo.processInfo.systemUptime; }

NSString *defi_string(const uint8_t *bytes, size_t count) {
  return [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding] ?: @"";
}

void defi_on_main(dispatch_block_t work) {
  if (NSThread.isMainThread) work(); else dispatch_sync(dispatch_get_main_queue(), work);
}

// AppKit answers Accessibility on Defi's own windows (Settings, a column) on the calling thread, and moving an
// NSWindow off the main thread traps. The wait is bounded: a main thread waiting for a write queue never deadlocks,
// and a write that has not started by then is dropped.
AXError defi_ax_write(AXUIElementRef ref, AXError (^write)(void)) {
  pid_t pid = 0;
  if (NSThread.isMainThread || AXUIElementGetPid(ref, &pid) || pid != getpid()) return write();
  __block AXError result = kAXErrorCannotComplete;
  __block atomic_flag taken = ATOMIC_FLAG_INIT;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  dispatch_async(dispatch_get_main_queue(), ^{
    if (atomic_flag_test_and_set(&taken)) return;
    result = write();
    dispatch_semaphore_signal(done);
  });
  if (!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4))) return result;
  // One already running still reads what the caller holds.
  if (atomic_flag_test_and_set(&taken)) dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
  return result;
}

NSString *defi_field(NSString *text) {
  static NSCharacterSet *marks;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ marks = [NSCharacterSet characterSetWithCharactersInString:@"\x1e\x1f"]; });
  if (!text) return @"";
  if ([text rangeOfCharacterFromSet:marks].location == NSNotFound) return text;
  return [[text componentsSeparatedByCharactersInSet:marks] componentsJoinedByString:@" "];
}

/// Writes a number at `at`, which has room for 32 bytes, and returns where it ends. Most are whole, and printf is slow.
static char *putNumber(char *at, double v) {
  if (!(fabs(v) < 1e15) || v != (double)(int64_t)v) return at + snprintf_l(at, 32, NULL, "%.17g", v);
  int64_t whole = (int64_t)v;
  if (whole < 0) { *at++ = '-'; whole = -whole; }
  char digits[20];
  int n = 0;
  do digits[n++] = '0' + whole % 10; while (whole /= 10);
  while (n) *at++ = digits[--n];
  return at;
}

static char *putFrame(char *at, CGRect f) {
  double v[4] = {f.origin.x, f.origin.y, f.size.width, f.size.height};
  for (int i = 0; i < 4; i++) {
    if (i) *at++ = ',';
    at = putNumber(at, v[i]);
  }
  return at;
}

NSString *defi_frame(CGRect f) {
  char text[132];
  return [[NSString alloc] initWithBytes:text length:putFrame(text, f) - text encoding:NSASCIIStringEncoding];
}

void defi_post(NSString *message) {
  NSData *data = [message dataUsingEncoding:NSUTF8StringEncoding];
  os_unfair_lock_lock(&queueLock);
  BOOL first = queued.count == 0;
  [queued addObject:data];
  os_unfair_lock_unlock(&queueLock);
  if (first) { char one = 1; (void)write(wakes[1], &one, 1); }
  pthread_mutex_lock(&askLock);
  if (asking) pthread_cond_signal(&askTurn);
  pthread_mutex_unlock(&askLock);
}

/// Makes the queue; returns the descriptor that turns readable when it holds something, or -1.
int32_t defi_mac_open(void) {
  queued = [NSMutableArray new];
  if (pipe(wakes)) return -1;
  for (int i = 0; i < 2; i++) {
    fcntl(wakes[i], F_SETFL, O_NONBLOCK);
    fcntl(wakes[i], F_SETFD, FD_CLOEXEC);
  }
  return wakes[0];
}

/// The size of the next message, or 0 when none waits.
uint64_t defi_mac_next(void) {
  os_unfair_lock_lock(&queueLock);
  answer = queued.firstObject;
  if (answer) [queued removeObjectAtIndex:0];
  if (queued.count == 0) { char rest[16]; while (read(wakes[0], rest, sizeof rest) > 0) {} }
  os_unfair_lock_unlock(&queueLock);
  return answer.length;
}

/// Copies the message or answer whose size was just returned.
uint64_t defi_mac_take(uint8_t *out, size_t room) {
  size_t count = MIN(answer.length, room);
  if (count) memcpy(out, answer.bytes, count);
  answer = nil;
  return count;
}

static uint64_t answerBytes(NSData *bytes) {
  answer = bytes;
  return answer.length;
}

uint64_t defi_answer(NSString *text) {
  answer = [text dataUsingEncoding:NSUTF8StringEncoding];
  return answer.length;
}

static pthread_mutex_t turnLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t turnOver = PTHREAD_COND_INITIALIZER;
/// The main thread is awake: it may hold window changes it has not committed.
static BOOL inTurn;
static int windowReads;

/// Longer waits would cost more than the stall they avoid.
static void waitWhile(BOOL (^busy)(void)) {
  struct timespec most = {0, 100 * NSEC_PER_MSEC};
  while (busy() && !pthread_cond_timedwait_relative_np(&turnOver, &turnLock, &most)) {}
}

static void watchTurns(void) {
  void (^watch)(CFRunLoopActivity, CFIndex, BOOL) = ^(CFRunLoopActivity when, CFIndex order, BOOL awake) {
    CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(NULL, when, true, order, ^(CFRunLoopObserverRef o, CFRunLoopActivity a) {
      pthread_mutex_lock(&turnLock);
      inTurn = awake;
      if (awake) waitWhile(^{ return (BOOL)(windowReads > 0); }); else pthread_cond_broadcast(&turnOver);
      pthread_mutex_unlock(&turnLock);
    });
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
    CFRelease(observer);
  };
  watch(kCFRunLoopEntry | kCFRunLoopAfterWaiting, LONG_MIN, YES);
  // Last: the commits run in this phase too. AppKit leaves the loop with changes still to commit, and enters it again.
  watch(kCFRunLoopBeforeWaiting, LONG_MAX, NO);
}

/// SkyLight holds, while it reads windows, the lock the main thread needs to commit its own, and waits for that commit:
/// both threads stand still for half a second. So a read starts between two turns of the main thread, and a turn starts
/// between two reads.
static id readWindows(CFTypeRef (^read)(void)) {
  if (NSThread.isMainThread) return CFBridgingRelease(read());
  pthread_mutex_lock(&turnLock);
  waitWhile(^{ return inTurn; });
  windowReads++;
  pthread_mutex_unlock(&turnLock);
  id found = CFBridgingRelease(read());
  pthread_mutex_lock(&turnLock);
  if (!--windowReads) pthread_cond_broadcast(&turnOver);
  pthread_mutex_unlock(&turnLock);
  return found;
}

NSArray<NSDictionary *> *defi_window_list(CGWindowListOption which, CGWindowID window) {
  return readWindows(^CFTypeRef { return CGWindowListCopyWindowInfo(which, window); });
}

NSArray<NSDictionary *> *defi_window_rows(CFArrayRef windows) {
  return readWindows(^CFTypeRef { return CGWindowListCreateDescriptionFromArray(windows); });
}

/// Runs the app on the main thread until `defi_mac_quit`.
void defi_mac_run(void) {
  @autoreleasepool {
    watchTurns();
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    defi_apps_start();
    defi_events_start();
    [NSApp run];
  }
}

void defi_mac_quit(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    [NSApp stop:nil];
    // `stop:` takes effect after the next event.
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                    windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
  });
}

void *objc_autoreleasePoolPush(void);
void objc_autoreleasePoolPop(void *);

/// Frees what the shims left on the calling thread since its last call. Blood's threads have no pool of their own.
void defi_mac_drain(void) {
  static _Thread_local void *pool;
  if (pool) objc_autoreleasePoolPop(pool);
  pool = objc_autoreleasePoolPush();
}

double defi_mac_now(void) { return defi_now(); }

void *defi_skylight(const char *first, const char *second) {
  static void *library;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL); });
  if (!library) return NULL;
  void *found = dlsym(library, first);
  return found || !second ? found : dlsym(library, second);
}

int32_t defi_connection(void) {
  static int32_t (*connection)(void);
  static dispatch_once_t once;
  dispatch_once(&once, ^{ connection = defi_skylight("SLSMainConnectionID", "CGSMainConnectionID"); });
  return connection ? connection() : 0;
}

static NSString *stableID(CGDirectDisplayID display) {
  CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(display);
  if (!uuid) return @"";
  NSString *text = CFBridgingRelease(CFUUIDCreateString(NULL, uuid));
  CFRelease(uuid);
  return text;
}

/// A row for each display: number, stable identifier, usable frame, whole frame, notch, refresh rate, name.
uint64_t defi_mac_displays(void) {
  @autoreleasepool {
    NSMutableArray *rows = [NSMutableArray new];
    defi_on_main(^{
      double top = NSMaxY(NSScreen.screens.firstObject.frame);
      for (NSScreen *screen in NSScreen.screens) {
        NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
        if (!number) continue;
        CGRect visible = screen.visibleFrame, whole = screen.frame;
        visible.origin.y = top - CGRectGetMaxY(visible);
        whole.origin.y = top - CGRectGetMaxY(whole);
        [rows addObject:[@[number.stringValue, stableID(number.unsignedIntValue), defi_frame(visible), defi_frame(whole),
          [NSString stringWithFormat:@"%.17g", screen.safeAreaInsets.top], @(screen.maximumFramesPerSecond).stringValue,
          defi_field(screen.localizedName)] componentsJoinedByString:FIELD]];
      }
    });
    return defi_answer([rows componentsJoinedByString:ROW]);
  }
}

static double numberOf(CFDictionaryRef w, CFStringRef key, double missing) {
  CFTypeRef value = CFDictionaryGetValue(w, key);
  double out = missing;
  if (value && CFGetTypeID(value) == CFBooleanGetTypeID()) return CFBooleanGetValue(value);
  if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberDoubleType, &out);
  return out;
}

/// `defi_field` of a name, as bytes.
static void appendField(NSMutableData *out, CFStringRef text) {
  if (!text) return;
  uint8_t bytes[512];
  CFIndex length = CFStringGetLength(text), used = 0;
  if (CFStringGetBytes(text, CFRangeMake(0, length), kCFStringEncodingUTF8, 0, false, bytes, sizeof bytes, &used) != length) {
    [out appendData:[defi_field((__bridge NSString *)text) dataUsingEncoding:NSUTF8StringEncoding]];
    return;
  }
  for (CFIndex i = 0; i < used; i++) if (bytes[i] == 0x1e || bytes[i] == 0x1f) bytes[i] = ' ';
  [out appendBytes:bytes length:used];
}

static void appendWindow(NSMutableData *out, CFDictionaryRef w, uint32_t number) {
  CGRect frame;
  CFDictionaryRef bounds = CFDictionaryGetValue(w, kCGWindowBounds);
  if (!bounds || !CGRectMakeWithDictionaryRepresentation(bounds, &frame)) return;
  double numbers[] = {number, numberOf(w, kCGWindowOwnerPID, 0), numberOf(w, kCGWindowLayer, 0), numberOf(w, kCGWindowIsOnscreen, 0) != 0, numberOf(w, kCGWindowAlpha, 1)};
  char row[320], *at = row;
  if (out.length) *at++ = '\x1e';
  for (int i = 0; i < 5; i++) { at = putNumber(at, numbers[i]); *at++ = '\x1f'; }
  at = putFrame(at, frame);
  *at++ = '\x1f';
  [out appendBytes:row length:at - row];
  appendField(out, CFDictionaryGetValue(w, kCGWindowOwnerName));
  [out appendBytes:"\x1f" length:1];
  appendField(out, CFDictionaryGetValue(w, kCGWindowName));
}

/// A row for each window WindowServer lists: number, process, layer, on screen, alpha, frame, owner, title. Those on
/// screen come first, from front to back: macOS lists them all in no order of its own. Empty when the list cannot be read.
static NSData *surfaceRows(void) {
  @autoreleasepool {
    NSArray *windows = defi_window_list(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!windows) return nil;
    CFArrayRef list = (__bridge CFArrayRef)windows;
    CFIndex count = CFArrayGetCount(list);
    NSMutableData *out = [NSMutableData dataWithCapacity:count * 96], *known = [NSMutableData dataWithLength:(count + 1) * sizeof(uint32_t)];
    // 0 once written, and for a window without a number.
    uint32_t *numbers = known.mutableBytes;
    for (CFIndex i = 0; i < count; i++) numbers[i] = (uint32_t)numberOf(CFArrayGetValueAtIndex(list, i), kCGWindowNumber, 0);
    CFArrayRef front = CGWindowListCreate(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    for (CFIndex k = 0; front && k < CFArrayGetCount(front); k++) {
      uint32_t window = (uint32_t)(uintptr_t)CFArrayGetValueAtIndex(front, k);
      CFIndex i = 0;
      while (i < count && numbers[i] != window) i++;
      if (!window || i == count) continue;
      appendWindow(out, CFArrayGetValueAtIndex(list, i), window);
      numbers[i] = 0;
    }
    if (front) CFRelease(front);
    for (CFIndex i = 0; i < count; i++) if (numbers[i]) appendWindow(out, CFArrayGetValueAtIndex(list, i), numbers[i]);
    return out;
  }
}

static NSData *nextOpening(void) {
  static NSArray<NSData *> *names;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    names = @[[@"overlay-shown" dataUsingEncoding:NSUTF8StringEncoding], [@"overlay-created" dataUsingEncoding:NSUTF8StringEncoding], [@"overlay-opening" dataUsingEncoding:NSUTF8StringEncoding]];
  });
  os_unfair_lock_lock(&queueLock);
  NSData *found = nil;
  for (NSUInteger i = 0; i < queued.count && !found; i++) {
    for (NSData *name in names)
      if (queued[i].length > name.length && !memcmp(queued[i].bytes, name.bytes, name.length)) found = queued[i];
    if (found) [queued removeObjectAtIndex:i];
  }
  os_unfair_lock_unlock(&queueLock);
  return found;
}

/// Waits for the answer to `defi_mac_ask`. The size of a message about a window that opens, or 0 once the answer is there.
uint64_t defi_mac_ask_wait(void) {
  pthread_mutex_lock(&askLock);
  NSData *heard = nextOpening();
  while (!heard && asking) {
    pthread_cond_wait(&askTurn, &askLock);
    heard = nextOpening();
  }
  pthread_mutex_unlock(&askLock);
  answer = heard;
  return heard.length;
}

uint64_t defi_mac_surfaces(void) { return answerBytes(surfaceRows()); }

#pragma mark Private metadata, read only

static NSString *side(double least, double most) {
  double low = isfinite(least) && least > 0 ? least : 0;
  NSString *high = isfinite(most) && most > 0 && most < 100000 ? [NSString stringWithFormat:@"%.17g", MAX(most, low)] : @"";
  return [NSString stringWithFormat:@"%@\x1f%@", low > 0 ? [NSString stringWithFormat:@"%.17g", low] : @"", high];
}

/// A row for each of the windows `ids` (comma separated) WindowServer still knows: number, parent, tags, least and
/// most width, least and most height. Empty when macOS no longer offers them.
NSString *defi_traits_rows(NSArray<NSNumber *> *wanted) {
  @autoreleasepool {
    static void *(*query)(int32_t, CFArrayRef, uint32_t), *(*result)(void *);
    static bool (*advance)(void *);
    static uint32_t (*number)(void *), (*parent)(void *);
    static uint64_t (*tags)(void *);
    static void (*limits)(void *, CGSize *, CGSize *, CGSize *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      query = defi_skylight("SLSWindowQueryWindows", NULL);
      result = defi_skylight("SLSWindowQueryResultCopyWindows", NULL);
      advance = defi_skylight("SLSWindowIteratorAdvance", NULL);
      number = defi_skylight("SLSWindowIteratorGetWindowID", NULL);
      parent = defi_skylight("SLSWindowIteratorGetParentID", NULL);
      tags = defi_skylight("SLSWindowIteratorGetTags", NULL);
      limits = defi_skylight("SLSWindowIteratorGetConstraints", NULL);
    });
    if (!query || !result || !advance || !number || !wanted.count) return @"";
    NSMutableArray *rows = [NSMutableArray new];
    void *asked = query(defi_connection(), (__bridge CFArrayRef)wanted, 0);
    void *rowsRef = asked ? result(asked) : NULL;
    while (rowsRef && advance(rowsRef)) {
      CGSize least = CGSizeZero, most = CGSizeZero, current = CGSizeZero;
      if (limits) limits(rowsRef, &least, &most, &current);
      [rows addObject:[NSString stringWithFormat:@"%u\x1f%u\x1f%llu\x1f%@\x1f%@", number(rowsRef), parent ? parent(rowsRef) : 0,
        tags ? tags(rowsRef) : 0, side(least.width, most.width), side(least.height, most.height)]];
    }
    if (rowsRef) CFRelease(rowsRef);
    if (asked) CFRelease(asked);
    return [rows componentsJoinedByString:ROW];
  }
}

static NSArray<NSNumber *> *numbersIn(NSString *ids) {
  NSMutableArray *out = [NSMutableArray new];
  for (NSString *id in ids.length ? [ids componentsSeparatedByString:@","] : @[]) [out addObject:@((uint32_t)id.longLongValue)];
  return out;
}

uint64_t defi_mac_traits(const uint8_t *ids, size_t count) { return defi_answer(defi_traits_rows(numbersIn(defi_string(ids, count)))); }

static int (*spaceType)(int32_t, uint64_t);

NSSet<NSNumber *> *defi_fullscreen_displays(void) {
  @autoreleasepool {
    static CFArrayRef (*copySpaces)(int32_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      copySpaces = defi_skylight("SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces");
      spaceType = defi_skylight("SLSSpaceGetType", "CGSSpaceGetType");
    });
    NSArray *rows = copySpaces ? readWindows(^{ return (CFTypeRef)copySpaces(defi_connection()); }) : nil;
    if (![rows isKindOfClass:NSArray.class]) return nil;
    NSMutableDictionary<NSString *, NSNumber *> *types = [NSMutableDictionary new];
    for (NSDictionary *row in rows) {
      NSString *uuid = [row isKindOfClass:NSDictionary.class] ? row[@"Display Identifier"] : nil;
      NSDictionary *space = [uuid isKindOfClass:NSString.class] ? row[@"Current Space"] : nil;
      if (![space isKindOfClass:NSDictionary.class]) return nil;
      NSNumber *type = space[@"type"], *id = space[@"id64"] ?: space[@"ManagedSpaceID"];
      if (!type && id && spaceType) type = @(spaceType(defi_connection(), id.unsignedLongLongValue));
      if (!type) return nil;
      types[uuid.uppercaseString] = type;
    }
    CGDirectDisplayID displays[32];
    uint32_t count = 0;
    if (CGGetActiveDisplayList(32, displays, &count)) return nil;
    NSNumber *main = types[@"MAIN"];
    NSMutableSet *out = [NSMutableSet new];
    BOOL matched = NO;
    for (uint32_t i = 0; i < count; i++) {
      NSNumber *type = types[stableID(displays[i]).uppercaseString];
      if (!type && (displays[i] == CGMainDisplayID() || types.count == 1)) type = main;
      if (!type) continue;
      matched = YES;
      if (type.intValue == 4) [out addObject:@(displays[i])];
    }
    return matched ? out : nil;
  }
}

/// Those displays, comma separated after `known`; empty when macOS does not say.
static NSString *fullscreenDisplays(void) {
  NSSet *displays = defi_fullscreen_displays();
  return displays ? [[@[@"known"] arrayByAddingObjectsFromArray:displays.allObjects] componentsJoinedByString:@","] : @"";
}
uint64_t defi_mac_fullscreen_displays(void) { return defi_answer(fullscreenDisplays()); }

/// Which of the windows `ids` live in a native fullscreen Space, comma separated after `known`; empty when unknown.
static NSString *fullscreenWindows(NSArray<NSNumber *> *ids) {
  @autoreleasepool {
    static CFArrayRef (*copySpaces)(int32_t, int32_t, CFArrayRef);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      copySpaces = defi_skylight("SLSCopySpacesForWindows", "CGSCopySpacesForWindows");
      spaceType = defi_skylight("SLSSpaceGetType", "CGSSpaceGetType");
    });
    if (!copySpaces || !spaceType) return @"";
    NSMutableArray *out = [NSMutableArray arrayWithObject:@"known"];
    BOOL any = !ids.count;
    for (NSNumber *id in ids) {
      NSArray *spaces = readWindows(^{ return (CFTypeRef)copySpaces(defi_connection(), 7, (__bridge CFArrayRef)@[id]); });
      if (![spaces isKindOfClass:NSArray.class]) continue;
      any = YES;
      for (NSNumber *space in spaces) {
        if (spaceType(defi_connection(), space.unsignedLongLongValue) == 4) { [out addObject:id]; break; }
      }
    }
    return any ? [out componentsJoinedByString:@","] : @"";
  }
}
uint64_t defi_mac_fullscreen_windows(const uint8_t *ids, size_t count) { return defi_answer(fullscreenWindows(numbersIn(defi_string(ids, count)))); }

/// Asks WindowServer aside: `Question` in Blood. An answer takes up to 20 ms while an app opens a window, and that window
/// must be held within a frame.
void defi_mac_ask(uint64_t question, const uint8_t *ids, size_t count) {
  NSArray<NSNumber *> *windows = numbersIn(defi_string(ids, count));
  pthread_mutex_lock(&askLock);
  asking = YES;
  asked = nil;
  pthread_mutex_unlock(&askLock);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    @autoreleasepool {
      NSData *said = question == 0 ? surfaceRows()
        : [question == 1 ? defi_traits_rows(windows) : question == 2 ? fullscreenDisplays() : fullscreenWindows(windows) dataUsingEncoding:NSUTF8StringEncoding];
      pthread_mutex_lock(&askLock);
      asked = said;
      asking = NO;
      pthread_cond_signal(&askTurn);
      pthread_mutex_unlock(&askLock);
    }
  });
}

uint64_t defi_mac_asked(void) {
  pthread_mutex_lock(&askLock);
  NSData *said = asked;
  asked = nil;
  pthread_mutex_unlock(&askLock);
  return answerBytes(said);
}
