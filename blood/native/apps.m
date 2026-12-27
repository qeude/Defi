// Each app is read on its own serial queue, so one that hangs delays nobody else.
#import "borders.h"
#import <dlfcn.h>
#import <libproc.h>
#import <os/lock.h>
#import <stdatomic.h>

static const float SUBSCRIBE_SECONDS = 0.25;
/// A closed window is still told of until Blood has surely dropped it: it keeps one for a few seconds.
static const double FORGOTTEN_AFTER = 10;

@implementation Element
- (void)dealloc { if (ref) CFRelease(ref); }
@end

@implementation App
- (void)dealloc {
  if (observer) CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopCommonModes);
  if (observer) CFRelease(observer);
  if (ref) CFRelease(ref);
  if (elements) CFRelease(elements);
}
@end

static NSMutableDictionary<NSNumber *, App *> *apps;
static atomic_ullong nextToken = 1;

App *defi_app(pid_t pid, BOOL make) {
  @synchronized(apps) {
    App *app = apps[@(pid)];
    if (app || !make) return app;
    app = [App new];
    app->pid = pid;
    app->queue = dispatch_queue_create("defi.app", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INTERACTIVE, 0));
    app->ref = AXUIElementCreateApplication(pid);
    app->elements = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    app->tokens = [NSMutableDictionary new];
    AXUIElementSetMessagingTimeout(app->ref, READ_SECONDS);
    apps[@(pid)] = app;
    return app;
  }
}

static Element *elementOf(App *app, AXUIElementRef ref, BOOL make) {
  @synchronized(app) {
    Element *known = (__bridge Element *)CFDictionaryGetValue(app->elements, ref);
    if (known || !make) return known;
    known = [Element new];
    known->token = atomic_fetch_add(&nextToken, 1);
    known->ref = (AXUIElementRef)CFRetain(ref);
    known->controls = @"";
    AXUIElementSetMessagingTimeout(ref, READ_SECONDS);
    CFDictionarySetValue(app->elements, ref, (__bridge void *)known);
    app->tokens[@(known->token)] = known;
    return known;
  }
}

/// The app of an element, by its token.
Element *defi_element(App *app, uint64_t token) {
  @synchronized(app) { return app->tokens[@(token)]; }
}

/// Every app Defi reads.
NSArray<App *> *defi_apps(void) {
  @synchronized(apps) { return apps.allValues; }
}

#pragma mark Attributes

typedef struct { AXUIElementRef ref; float seconds; } Held;
static Held *held;
static int heldCount, heldRoom;
static os_unfair_lock heldLock = OS_UNFAIR_LOCK_INIT;

static void applyTimeout(AXUIElementRef ref) {
  float longest = 0;
  for (int i = 0; i < heldCount; i++) if (held[i].ref == ref) longest = MAX(longest, held[i].seconds);
  AXUIElementSetMessagingTimeout(ref, longest ?: READ_SECONDS);
}

void defi_hold_timeout(AXUIElementRef ref, float seconds) {
  os_unfair_lock_lock(&heldLock);
  if (heldCount == heldRoom) held = realloc(held, (heldRoom += 16) * sizeof(Held));
  held[heldCount++] = (Held){ref, seconds};
  applyTimeout(ref);
  os_unfair_lock_unlock(&heldLock);
}

void defi_drop_timeout(AXUIElementRef ref, float seconds) {
  os_unfair_lock_lock(&heldLock);
  for (int i = 0; i < heldCount; i++) {
    if (held[i].ref != ref || held[i].seconds != seconds) continue;
    held[i] = held[--heldCount];
    break;
  }
  applyTimeout(ref);
  os_unfair_lock_unlock(&heldLock);
}

id defi_value(AXUIElementRef ref, CFStringRef name, AXError *error) {
  CFTypeRef value = NULL;
  AXError result = AXUIElementCopyAttributeValue(ref, name, &value);
  if (error) *error = result;
  return CFBridgingRelease(value);
}

/// An attribute of a batch, or nil where Accessibility put an error.
static id batchValue(NSArray *values, NSUInteger i) {
  id value = i < values.count ? values[i] : nil;
  if (!value || value == NSNull.null) return nil;
  if (CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID() && AXValueGetType((__bridge AXValueRef)value) == kAXValueTypeAXError) return nil;
  return value;
}

BOOL defi_read_frame(id position, id size, CGRect *frame) {
  if (!position || !size || CFGetTypeID((__bridge CFTypeRef)position) != AXValueGetTypeID() || CFGetTypeID((__bridge CFTypeRef)size) != AXValueGetTypeID()) return NO;
  return AXValueGetValue((__bridge AXValueRef)position, kAXValueTypeCGPoint, &frame->origin) && AXValueGetValue((__bridge AXValueRef)size, kAXValueTypeCGSize, &frame->size);
}

static BOOL isElement(id value) { return value && CFGetTypeID((__bridge CFTypeRef)value) == AXUIElementGetTypeID(); }
static NSString *asText(id value) { return [value isKindOfClass:NSString.class] ? value : nil; }
/// "1", "0", or "" for an attribute the window does not have.
static NSString *asFlag(id value) { return [value isKindOfClass:NSNumber.class] ? ([value boolValue] ? @"1" : @"0") : @""; }

static BOOL isAbsent(AXError e) { return e == kAXErrorNoValue || e == kAXErrorAttributeUnsupported || e == kAXErrorNotImplemented; }

/// "n" without the button, "1" or "0" when enabled or not, nil when the app did not say.
static NSString *readButton(AXUIElementRef ref, CFStringRef name) {
  AXError error;
  id button = defi_value(ref, name, &error);
  if (error) return isAbsent(error) ? @"n" : nil;
  if (!isElement(button)) return @"n";
  id enabled = defi_value((__bridge AXUIElementRef)button, kAXEnabledAttribute, &error);
  if (error) return isAbsent(error) ? @"1" : nil;
  return [enabled isKindOfClass:NSNumber.class] && ![enabled boolValue] ? @"0" : @"1";
}

/// Close, resizable, fullscreen, zoom: read once per window, "" when the app did not answer everything.
static NSString *readControls(AXUIElementRef ref, BOOL standard) {
  NSString *close = readButton(ref, kAXCloseButtonAttribute);
  if (!close) return @"";
  if (!standard) return [close stringByAppendingString:@",0,n,n"];
  Boolean settable = false;
  AXError error = AXUIElementIsAttributeSettable(ref, kAXSizeAttribute, &settable);
  if (error && error != kAXErrorNoValue && error != kAXErrorAttributeUnsupported) return @"";
  BOOL resizable = !error && settable, grows = resizable && ![close isEqual:@"n"];
  NSString *full = grows ? readButton(ref, kAXFullScreenButtonAttribute) : @"n";
  NSString *zoom = full && grows && ![full isEqual:@"1"] ? readButton(ref, kAXZoomButtonAttribute) : @"n";
  if (!full || !zoom) return @"";
  return [NSString stringWithFormat:@"%@,%d,%@,%@", close, resizable, full, zoom];
}

/// The frames of the tab groups showing two tabs or more, separated by "|".
static NSString *readTabs(AXUIElementRef ref) {
  NSMutableArray *found = [NSMutableArray new];
  AXError error;
  NSArray *children = defi_value(ref, kAXChildrenAttribute, &error);
  if (error == kAXErrorCannotComplete) return nil;
  if (![children isKindOfClass:NSArray.class]) return @"";
  for (id child in children) {
    if (!isElement(child)) continue;
    AXUIElementRef c = (__bridge AXUIElementRef)child;
    AXUIElementSetMessagingTimeout(c, READ_SECONDS);
    id role = defi_value(c, kAXRoleAttribute, &error);
    if (error == kAXErrorCannotComplete) return nil;
    if (![role isEqual:(__bridge NSString *)kAXTabGroupRole]) continue;
    NSArray *tabs = defi_value(c, kAXTabsAttribute, &error);
    if (error == kAXErrorCannotComplete) return nil;
    CGRect frame;
    if (![tabs isKindOfClass:NSArray.class] || tabs.count < 2) continue;
    if (defi_read_frame(defi_value(c, kAXPositionAttribute, NULL), defi_value(c, kAXSizeAttribute, NULL), &frame)) [found addObject:defi_frame(frame)];
  }
  return [found componentsJoinedByString:@"|"];
}

/// The window's WindowServer number through the private lookup, or 0.
uint32_t defi_window_number(AXUIElementRef ref) {
  static AXError (*lookup)(AXUIElementRef, CGWindowID *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{ lookup = dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow"); });
  CGWindowID number = 0;
  return lookup && lookup(ref, &number) == kAXErrorSuccess ? number : 0;
}

#pragma mark Notifications

static void heard(AXObserverRef observer, AXUIElementRef ref, CFStringRef name, void *context) {
  pid_t pid = (pid_t)(intptr_t)context;
  App *app = defi_app(pid, NO);
  if (!app) return;
  if (CFEqual(name, kAXWindowCreatedNotification)) defi_opening_created(pid, ref);
  Element *known = elementOf(app, ref, NO);
  if (known && known->window) {
    if (CFEqual(name, kAXMovedNotification) || CFEqual(name, kAXResizedNotification)) defi_borders_follow(known->window);
    if (CFEqual(name, kAXUIElementDestroyedNotification)) defi_borders_closing(known->window);
  }
  defi_post([NSString stringWithFormat:@"note\x1f%d\x1f%llu\x1f%@\x1f%.6f", pid, known ? known->token : 0, name, defi_now()]);
}

/// Subscribes to all of `names`, or to none when the app did not answer. Refusals it always gives count as done.
static BOOL subscribe(App *app, AXUIElementRef ref, NSArray<NSString *> *names) {
  defi_hold_timeout(ref, SUBSCRIBE_SECONDS);
  BOOL done = YES;
  for (NSString *name in names) {
    AXError e = AXObserverAddNotification(app->observer, ref, (__bridge CFStringRef)name, (void *)(intptr_t)app->pid);
    if (!e || e == kAXErrorNotificationAlreadyRegistered || e == kAXErrorNotificationUnsupported || e == kAXErrorNotImplemented) continue;
    done = NO;
    break;
  }
  defi_drop_timeout(ref, SUBSCRIBE_SECONDS);
  return done;
}

static BOOL watchApp(App *app) {
  if (app->watched) return YES;
  if (!app->observer) {
    if (AXObserverCreate(app->pid, heard, &app->observer) != kAXErrorSuccess) return NO;
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(app->observer), kCFRunLoopCommonModes);
  }
  // A native tab switch changes only the main window.
  app->watched = subscribe(app, app->ref, @[(id)kAXFocusedWindowChangedNotification, (id)kAXMainWindowChangedNotification, (id)kAXWindowCreatedNotification]);
  return app->watched;
}

#pragma mark Reading

static NSString *readWindowHeld(App *app, Element *e, BOOL *silent) {
  static NSArray *names;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ names = @[(id)kAXMinimizedAttribute, (id)kAXPositionAttribute, (id)kAXSizeAttribute, (id)kAXTitleAttribute, (id)kAXRoleAttribute,
    (id)kAXSubroleAttribute, (id)kAXModalAttribute, (id)kAXParentAttribute, @"AXSheets"]; });
  CFArrayRef copied = NULL;
  AXError error = AXUIElementCopyMultipleAttributeValues(e->ref, (__bridge CFArrayRef)names, 0, &copied);
  NSArray *values = CFBridgingRelease(copied);
  if (error == kAXErrorCannotComplete) *silent = YES;
  if ((error && error != kAXErrorCannotComplete && error != kAXErrorInvalidUIElement) || (!error && values.count != names.count)) {
    // This app cannot answer several questions at once.
    NSMutableArray *each = [NSMutableArray new];
    error = kAXErrorSuccess;
    for (NSString *name in names) {
      AXError one;
      id value = defi_value(e->ref, (__bridge CFStringRef)name, &one);
      if (one == kAXErrorCannotComplete) { *silent = YES; error = one; break; }
      [each addObject:value ?: NSNull.null];
    }
    values = each;
  }
  CGRect frame;
  BOOL placed = !error && defi_read_frame(batchValue(values, 1), batchValue(values, 2), &frame);
  NSString *role = asText(batchValue(values, 4)), *subrole = asText(batchValue(values, 5));
  BOOL standard = [subrole isEqual:(id)kAXStandardWindowSubrole];
  if (subrole) e->popup = [subrole isEqual:(id)kAXSystemDialogSubrole] || [subrole isEqual:(id)kAXSystemFloatingWindowSubrole];
  if (!*silent && placed) {
    if (!e->window) e->window = defi_window_number(e->ref);
    if (!e->controls.length && [role isEqual:(id)kAXWindowRole] && (standard || [subrole isEqual:(id)kAXDialogSubrole])) e->controls = readControls(e->ref, standard);
    if (!e->tabs) e->tabs = readTabs(e->ref);
    if (!e->watched) e->watched = subscribe(app, e->ref, @[(id)kAXUIElementDestroyedNotification, (id)kAXWindowMiniaturizedNotification,
      (id)kAXWindowDeminiaturizedNotification, (id)kAXMovedNotification, (id)kAXResizedNotification]);
  }
  id parent = batchValue(values, 7);
  Element *owner = isElement(parent) ? elementOf(app, (__bridge AXUIElementRef)parent, NO) : nil;
  NSMutableArray *sheets = [NSMutableArray new];
  NSArray *listed = batchValue(values, 8);
  if ([listed isKindOfClass:NSArray.class]) for (id sheet in listed) {
    if (isElement(sheet)) [sheets addObject:@(elementOf(app, (__bridge AXUIElementRef)sheet, YES)->token).stringValue];
  }
  return [@[@(e->token).stringValue, @(error).stringValue, @(e->window).stringValue, asFlag(batchValue(values, 0)), placed ? defi_frame(frame) : @"",
    defi_field(asText(batchValue(values, 3))), defi_field(role), defi_field(subrole), asFlag(batchValue(values, 6)), e->controls, e->tabs ?: @"",
    @(owner ? owner->token : 0).stringValue, [sheets componentsJoinedByString:@","], @"1"] componentsJoinedByString:FIELD];
}

static NSString *readWindow(App *app, Element *e, BOOL *silent) {
  defi_hold_timeout(e->ref, READ_SECONDS);
  NSString *row = readWindowHeld(app, e, silent);
  defi_drop_timeout(e->ref, READ_SECONDS);
  return row;
}

/// `read`: process, list error, whether notifications cover the app, its focused window, enhanced user interface,
/// milliseconds, when it ended; then a row for each window.
static void readApp(App *app) {
  double started = defi_now();
  atomic_store(&app->waiting, false);
  BOOL covered = watchApp(app);
  AXError error;
  NSArray *windows = defi_value(app->ref, kAXWindowsAttribute, &error);
  if (error == kAXErrorNoValue) { error = kAXErrorSuccess; windows = @[]; }
  if (!error && ![windows isKindOfClass:NSArray.class]) error = kAXErrorFailure;
  NSMutableArray *rows = [NSMutableArray new];
  NSMutableSet *live = [NSMutableSet new];
  BOOL silent = error == kAXErrorCannotComplete, own = app->pid == getpid();
  if (!error) for (id window in windows) {
    if (!isElement(window)) continue;
    // Of Defi's own windows, only Settings is managed.
    if (own && ![defi_value((__bridge AXUIElementRef)window, kAXIdentifierAttribute, NULL) isEqual:@"defi-settings"]) continue;
    Element *e = elementOf(app, (__bridge AXUIElementRef)window, YES);
    if ([live containsObject:@(e->token)]) continue;
    [live addObject:@(e->token)];
    e->listed = YES;
    e->invalidSince = 0;
    if (silent) {
      [rows addObject:[NSString stringWithFormat:@"%llu\x1f%d\x1f%u\x1f\x1f\x1f\x1f\x1f\x1f\x1f\x1f\x1f" "0" "\x1f\x1f" "1", e->token, kAXErrorCannotComplete, e->window]];
    } else {
      [rows addObject:readWindow(app, e, &silent)];
    }
    if (!e->watched) covered = NO;
  }
  NSArray<Element *> *known;
  @synchronized(app) { known = app->tokens.allValues; }
  // A known window left out of the list is minimized, gone, or late.
  if (!error) for (Element *e in known) {
    if (!e->listed || [live containsObject:@(e->token)]) continue;
    AXError one = kAXErrorCannotComplete;
    id minimized = silent ? nil : defi_value(e->ref, kAXMinimizedAttribute, &one);
    if (one == kAXErrorCannotComplete) silent = YES;
    if (one != kAXErrorInvalidUIElement) e->invalidSince = 0;
    else if (!e->invalidSince) e->invalidSince = started;
    else if (started - e->invalidSince > FORGOTTEN_AFTER) {
      @synchronized(app) {
        [app->tokens removeObjectForKey:@(e->token)];
        CFDictionaryRemoveValue(app->elements, e->ref);
      }
      continue;
    }
    [rows addObject:[NSString stringWithFormat:@"%llu\x1f%d\x1f%u\x1f%@\x1f\x1f\x1f\x1f\x1f\x1f\x1f\x1f" "0" "\x1f\x1f" "0", e->token, one, e->window, asFlag(minimized)]];
  }
  id focused = silent || error ? nil : defi_value(app->ref, kAXFocusedWindowAttribute, NULL);
  Element *key = isElement(focused) ? elementOf(app, (__bridge AXUIElementRef)focused, NO) : nil;
  NSString *enhanced = silent || error ? @"" : asFlag(defi_value(app->ref, CFSTR("AXEnhancedUserInterface"), NULL));
  NSString *head = [NSString stringWithFormat:@"read\x1f%d\x1f%d\x1f%d\x1f%llu\x1f%@\x1f%.3f\x1f%.6f", app->pid, error, covered, key ? key->token : 0, enhanced, (defi_now() - started) * 1000, defi_now()];
  [rows insertObject:head atIndex:0];
  if (!atomic_load(&app->gone)) defi_post([rows componentsJoinedByString:ROW]);
}

/// Reads an app soon; the answer comes back as a `read` message.
void defi_mac_read(uint64_t pid) {
  App *app = defi_app((pid_t)pid, YES);
  if (atomic_exchange(&app->waiting, true)) return;
  dispatch_async(app->queue, ^{ readApp(app); });
}

/// Forgets an app that quit.
void defi_mac_forget(uint64_t pid) {
  @synchronized(apps) {
    App *app = apps[@((pid_t)pid)];
    if (app) atomic_store(&app->gone, true);
    [apps removeObjectForKey:@((pid_t)pid)];
  }
}

/// `focus`: the app Accessibility says has the keyboard, its focused window's token, subrole, whether it is modal, and its frame.
void defi_mac_read_focus(uint64_t front) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("defi.focus", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INTERACTIVE, 0)); });
  dispatch_async(queue, ^{
    double asked = defi_now();
    AXUIElementRef system = AXUIElementCreateSystemWide();
    AXUIElementSetMessagingTimeout(system, READ_SECONDS);
    id focused = defi_value(system, kAXFocusedApplicationAttribute, NULL);
    CFRelease(system);
    pid_t pid = 0;
    if (isElement(focused)) AXUIElementGetPid((__bridge AXUIElementRef)focused, &pid);
    pid_t asks = (pid_t)front ?: pid;
    App *app = asks ? defi_app(asks, YES) : nil;
    AXUIElementRef ref = asks ? AXUIElementCreateApplication(asks) : NULL;
    if (ref) AXUIElementSetMessagingTimeout(ref, READ_SECONDS);
    id window = ref ? defi_value(ref, kAXFocusedWindowAttribute, NULL) : nil;
    if (ref) CFRelease(ref);
    Element *known = isElement(window) ? elementOf(app, (__bridge AXUIElementRef)window, NO) : nil;
    NSString *subrole = @"", *modal = @"", *place = @"";
    if (isElement(window) && (!known || known->popup)) {
      AXUIElementRef w = (__bridge AXUIElementRef)window;
      AXUIElementSetMessagingTimeout(w, READ_SECONDS);
      CFArrayRef copied = NULL;
      NSArray *names = @[(id)kAXSubroleAttribute, (id)kAXModalAttribute, (id)kAXPositionAttribute, (id)kAXSizeAttribute];
      AXError failed = AXUIElementCopyMultipleAttributeValues(w, (__bridge CFArrayRef)names, 0, &copied);
      NSArray *values = CFBridgingRelease(copied);
      if (failed && failed != kAXErrorCannotComplete && failed != kAXErrorInvalidUIElement) {
        // This app cannot answer several questions at once.
        NSMutableArray *each = [NSMutableArray new];
        for (NSString *name in names) [each addObject:defi_value(w, (__bridge CFStringRef)name, NULL) ?: NSNull.null];
        values = each;
      }
      CGRect frame;
      subrole = asText(batchValue(values, 0)) ?: @"";
      modal = asFlag(batchValue(values, 1));
      if (defi_read_frame(batchValue(values, 2), batchValue(values, 3), &frame)) place = defi_frame(frame);
    }
    defi_post([@[@"focus", [NSString stringWithFormat:@"%.6f", asked], @(pid).stringValue, @(asks).stringValue, @(known ? known->token : 0).stringValue, defi_field(subrole), modal, place]
      componentsJoinedByString:FIELD]);
  });
}

uint64_t defi_mac_trusted(void) { return AXIsProcessTrusted(); }

#pragma mark Running apps

/// The bundle identifier of a process AppKit does not know, when it runs from an ordinary app.
static NSString *bundleOf(pid_t pid) {
  char path[PROC_PIDPATHINFO_MAXSIZE];
  if (proc_pidpath(pid, path, sizeof path) <= 0) return nil;
  NSURL *executable = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil].URLByResolvingSymlinksInPath.URLByStandardizingPath;
  NSURL *folder = executable.URLByDeletingLastPathComponent, *app = folder.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
  if (![app.pathExtension isEqual:@"app"] || ![folder.path isEqual:[app.path stringByAppendingPathComponent:@"Contents/MacOS"]]) return nil;
  NSBundle *bundle = [NSBundle bundleWithURL:app];
  if (![[bundle objectForInfoDictionaryKey:@"CFBundlePackageType"] isEqual:@"APPL"]) return nil;
  if ([[bundle objectForInfoDictionaryKey:@"LSUIElement"] isEqual:@YES] || [[bundle objectForInfoDictionaryKey:@"LSBackgroundOnly"] isEqual:@YES]) return nil;
  return bundle.bundleIdentifier;
}

static NSString *describe(NSRunningApplication *app) {
  // For itself, a process knows its policy before macOS does.
  NSApplicationActivationPolicy policy = app.processIdentifier == getpid() ? NSApp.activationPolicy : app.activationPolicy;
  return [@[@(app.processIdentifier).stringValue, policy == NSApplicationActivationPolicyRegular ? @"1" : @"0", app.hidden ? @"1" : @"0",
    app.terminated ? @"1" : @"0", defi_field(app.bundleIdentifier), defi_field(app.localizedName)] componentsJoinedByString:FIELD];
}

/// `app`: why, when, then process, regular, hidden, terminated, bundle, name.
static void postApp(NSString *why, NSRunningApplication *app) {
  defi_post([@[@"app", why, [NSString stringWithFormat:@"%.6f", defi_now()], describe(app)] componentsJoinedByString:FIELD]);
}

/// Defi is an ordinary app while its Settings window is open. NSWorkspace says nothing of it.
void defi_apps_follow_own(void) { postApp(@"found", NSRunningApplication.currentApplication); }

/// Answers for a process that shows windows and that no `app` message named, with an `app` message "found".
void defi_mac_identify(uint64_t pid) {
  dispatch_async(dispatch_get_main_queue(), ^{
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)pid];
    if (app) { postApp(@"found", app); return; }
    NSString *bundle = bundleOf((pid_t)pid);
    defi_post([@[@"app", @"found", [NSString stringWithFormat:@"%.6f", defi_now()], @(pid).stringValue, bundle ? @"1" : @"0", @"0", @"0", defi_field(bundle), @""] componentsJoinedByString:FIELD]);
  });
}

void defi_apps_start(void) {
  apps = [NSMutableDictionary new];
  NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
  NSDictionary<NSString *, NSString *> *reasons = @{
    NSWorkspaceDidActivateApplicationNotification: @"active", NSWorkspaceDidLaunchApplicationNotification: @"launched",
    NSWorkspaceDidHideApplicationNotification: @"hidden", NSWorkspaceDidUnhideApplicationNotification: @"shown",
    NSWorkspaceDidTerminateApplicationNotification: @"quit",
  };
  for (NSString *name in reasons) {
    [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
      NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
      if (app) postApp(reasons[name], app);
    }];
  }
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    if (NSApp.activationPolicy == NSApplicationActivationPolicyRegular) postApp(@"active", NSRunningApplication.currentApplication);
  }];
  for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) postApp(@"running", app);
  NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
  if (front) postApp(@"active", front);
  defi_post(@"ready");
}
