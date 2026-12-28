// The Settings window: its sidebar, its pages, its subpages and sheets, and what they ask of macOS.
#import "settings.h"
#import <ServiceManagement/ServiceManagement.h>
__asm__(".linker_option \"-framework\", \"QuartzCore\"");
__asm__(".linker_option \"-framework\", \"ServiceManagement\"");

uint64_t defi_permits_accessibility(void);
uint64_t defi_permits_edge_tiling(void);

#pragma mark Messages

void defi_settings_send(NSArray<NSString *> *fields) {
  NSMutableArray *row = [NSMutableArray arrayWithObject:@"settings"];
  for (NSString *field in fields) [row addObject:defi_field(field)];
  defi_post([row componentsJoinedByString:FIELD]);
}
static void failed(NSString *key, NSError *error) { defi_settings_send(@[@"failed", key, error.localizedDescription ?: @""]); }

static NSDictionary<NSString *, NSString *> *preferences(void) {
  return @{@"advanced": @"DefiSettingsShowAdvanced", @"mod": @"displayModSymbol", @"updates": @"automaticallyCheckForUpdates", @"support": @"askForSupportAfterUpdates"};
}

uint64_t defi_settings_words(void) {
  @autoreleasepool {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults registerDefaults:@{@"automaticallyCheckForUpdates": @YES, @"askForSupportAfterUpdates": @YES}];
    NSMutableArray *first = [NSMutableArray arrayWithObject:NSLocale.currentLocale.decimalSeparator ?: @"."];
    for (NSString *name in @[@"advanced", @"mod", @"updates", @"support"]) [first addObject:[defaults boolForKey:preferences()[name]] ? @"1" : @"0"];
    NSMutableArray *rows = [NSMutableArray arrayWithObject:[first componentsJoinedByString:FIELD]];
    NSURL *table = [NSBundle.mainBundle URLForResource:@"Localizable" withExtension:@"strings"];
    NSDictionary *words = table ? [NSDictionary dictionaryWithContentsOfURL:table error:NULL] : nil;
    for (NSString *key in words) if ([words[key] isKindOfClass:NSString.class]) [rows addObject:[@[key, words[key]] componentsJoinedByString:FIELD]];
    return defi_answer([rows componentsJoinedByString:ROW]);
  }
}

void defi_settings_set_preference(const uint8_t *name, size_t count, uint64_t on) {
  @autoreleasepool {
    NSString *key = preferences()[defi_string(name, count)];
    if (key) [NSUserDefaults.standardUserDefaults setBool:on != 0 forKey:key];
  }
}

void defi_settings_wake_in(uint64_t ms) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ms * NSEC_PER_MSEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ defi_settings_send(@[@"wake"]); });
}

#pragma mark What macOS says

/// Reads of macOS that can take a while, one after the other.
static dispatch_queue_t reads(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("defi.settings.reads", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
  return queue;
}

/// Horizontal, then vertical swipes macOS takes for itself.
static NSArray<NSString *> *swipes(int fingers) {
  NSArray *domains = @[@"com.apple.AppleMultitouchTrackpad", @"com.apple.driver.AppleBluetoothMultitouch.trackpad"];
  // System Settings writes the same value for the built-in and the Bluetooth trackpad. A key never written keeps
  // macOS's default: swipes taken, three-finger drag off.
  BOOL (^on)(NSString *, int) = ^BOOL(NSString *key, int other) {
    for (NSString *domain in domains) {
      id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)domain));
      if ([value isKindOfClass:NSNumber.class]) return [value intValue] != 0;
    }
    return other != 0;
  };
  // Drops this process's copy, so a change in System Settings shows up.
  for (NSString *domain in domains) CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
  NSString *name = fingers == 3 ? @"Three" : @"Four";
  BOOL drag = fingers == 3 && on(@"TrackpadThreeFingerDrag", 0);
  NSMutableArray *out = [NSMutableArray new];
  for (NSString *axis in @[@"Horiz", @"Vert"]) [out addObject:drag || on([NSString stringWithFormat:@"Trackpad%@Finger%@SwipeGesture", name, axis], 2) ? @"1" : @"0"];
  return out;
}

static NSURL *commandLine(void) {
  NSURL *tool = [NSBundle.mainBundle.executableURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"defi"];
  return tool && [NSFileManager.defaultManager isExecutableFileAtPath:tool.path] ? tool : nil;
}

static void readStatus(void) {
  NSDictionary *info = NSBundle.mainBundle.infoDictionary;
  NSMutableArray *f = [NSMutableArray arrayWithArray:@[@"status", [NSString stringWithFormat:@"%llu", defi_permits_accessibility()]]];
  BOOL byHand = NO;
  if (@available(macOS 27.3, *)) byHand = YES;
  [f addObject:byHand ? @"1" : @"0"];
  [f addObject:CGPreflightScreenCaptureAccess() ? @"1" : @"0"];
  [f addObject:[NSString stringWithFormat:@"%ld", (long)SMAppService.mainAppService.status]];
  [f addObjectsFromArray:swipes(3)];
  [f addObjectsFromArray:swipes(4)];
  uint64_t tiling = defi_permits_edge_tiling();
  [f addObject:tiling & 1 ? @"1" : @"0"];
  [f addObject:tiling & 2 ? @"1" : @"0"];
  [f addObject:commandLine() ? @"1" : @"0"];
  [f addObject:info[@"CFBundleShortVersionString"] ?: @""];
  [f addObject:info[@"CFBundleVersion"] ?: @""];
  NSMutableArray *apps = [NSMutableArray new];
  for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications)
    if (app.activationPolicy == NSApplicationActivationPolicyRegular && apps.count < 4) [apps addObject:@(app.processIdentifier).stringValue];
  [f addObject:[apps componentsJoinedByString:@","]];
  defi_settings_send(f);
}
void defi_settings_read_status(void) { dispatch_async(reads(), ^{ @autoreleasepool { readStatus(); } }); }

#pragma mark Apps

@interface DefiFound : NSObject { @public NSString *id, *name, *path; int windows; } @end
@implementation DefiFound @end

static DefiFound *foundAt(NSURL *url) {
  NSBundle *bundle = [NSBundle bundleWithURL:url];
  if (!bundle.bundleIdentifier) return nil;
  NSDictionary *info = bundle.localizedInfoDictionary ?: bundle.infoDictionary;
  DefiFound *app = [DefiFound new];
  app->id = bundle.bundleIdentifier;
  app->name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: url.URLByDeletingPathExtension.lastPathComponent;
  app->path = url.path;
  return app;
}

static void findApps(NSArray<NSString *> *ids, BOOL all) {
  NSMutableDictionary<NSString *, DefiFound *> *found = [NSMutableDictionary new];
  if (all) {
    NSCountedSet *windows = [NSCountedSet new];
    for (NSDictionary *w in defi_window_list(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID))
      if ([w[(id)kCGWindowLayer] intValue] == 0 && w[(id)kCGWindowOwnerPID]) [windows addObject:w[(id)kCGWindowOwnerPID]];
    for (NSRunningApplication *running in NSWorkspace.sharedWorkspace.runningApplications) {
      if (!running.bundleIdentifier || !running.localizedName || !running.bundleURL) continue;
      DefiFound *app = [DefiFound new];
      app->id = running.bundleIdentifier;
      app->name = running.localizedName;
      app->path = running.bundleURL.path;
      app->windows = (int)[windows countForObject:@(running.processIdentifier)];
      found[app->id] = app;
    }
    NSFileManager *files = NSFileManager.defaultManager;
    for (NSString *root in @[@"/Applications", @"/System/Applications", @"/System/Library/CoreServices/Applications", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]]) {
      NSDirectoryEnumerator<NSURL *> *walk = [files enumeratorAtURL:[NSURL fileURLWithPath:root isDirectory:YES] includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants errorHandler:^BOOL(NSURL *url, NSError *error) { return YES; }];
      for (NSURL *url in walk) {
        if (![url.pathExtension isEqual:@"app"]) continue;
        [walk skipDescendants];
        @autoreleasepool {
          DefiFound *app = foundAt(url);
          if (app && !found[app->id]) found[app->id] = app;
        }
      }
    }
  }
  // An app outside those folders, such as one inside Xcode, still has a name and an icon.
  for (NSString *id in ids) {
    if (!id.length || found[id]) continue;
    NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:id];
    if (!url) continue;
    DefiFound *app = [DefiFound new];
    app->id = id;
    app->name = url.URLByDeletingPathExtension.lastPathComponent;
    app->path = url.path;
    found[id] = app;
  }
  NSArray<DefiFound *> *sorted = [found.allValues sortedArrayUsingComparator:^NSComparisonResult(DefiFound *a, DefiFound *b) {
    if ((a->windows > 0) != (b->windows > 0)) return a->windows > 0 ? NSOrderedAscending : NSOrderedDescending;
    return [a->name localizedStandardCompare:b->name];
  }];
  NSMutableArray *rows = [NSMutableArray arrayWithObject:[@[@"settings", @"apps", all ? @"1" : @"0"] componentsJoinedByString:FIELD]];
  for (DefiFound *app in sorted) [rows addObject:[@[defi_field(app->id), defi_field(app->name), defi_field(app->path), @(app->windows).stringValue] componentsJoinedByString:FIELD]];
  defi_post([rows componentsJoinedByString:ROW]);
}
void defi_settings_find_apps(const uint8_t *ids, size_t count, uint64_t all) {
  NSArray *names = [defi_string(ids, count) componentsSeparatedByString:@"\n"];
  dispatch_async(reads(), ^{ @autoreleasepool { findApps(names, all != 0); } });
}

#pragma mark What a button opens

static void openConfiguration(NSString *path) {
  NSError *error = nil;
  NSFileManager *files = NSFileManager.defaultManager;
  BOOL there = [files createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error]
    && ([files fileExistsAtPath:path] || [NSData.data writeToFile:path options:NSDataWritingAtomic error:&error]);
  if (there) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
  else failed(@"Could not open the configuration file: %@", error);
}

static void openLogs(void) {
  NSError *error = nil;
  NSURL *folder = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/Defi/Diagnostics"] isDirectory:YES];
  if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:&error]) failed(@"Could not open the logs folder: %@", error);
  else if (![NSWorkspace.sharedWorkspace openURL:folder]) failed(@"Could not open the logs folder in Finder.", nil);
}

/// Opening a `.command` file runs it in the user's terminal, with their login PATH, and needs no Automation permission.
static void startTriage(void) {
  NSURL *tool = commandLine();
  if (!tool) return;
  NSString *quoted = [tool.path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
  NSURL *file = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:[NSString stringWithFormat:@"defi-triage-%@.command", NSUUID.UUID.UUIDString]];
  NSError *error = nil;
  NSString *script = [NSString stringWithFormat:@"#!/bin/sh\nrm -f \"$0\"\nexec '%@' triage\n", quoted], *why = @"";
  if (![script writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error]
    || ![NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0700} ofItemAtPath:file.path error:&error]) {
    why = defi_say_with(@"Could not start triage: %@", @[error.localizedDescription ?: @""]);
  } else if (![NSWorkspace.sharedWorkspace openURL:file]) {
    [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
    why = defi_say(@"Could not open a terminal. Run defi triage from one instead.");
  }
  defi_settings_send(@[@"triage-failed", why]);
}

static void setLogin(BOOL on) {
  SMAppService *item = SMAppService.mainAppService;
  NSError *error = nil;
  if (on && item.status == SMAppServiceStatusRequiresApproval) [SMAppService openSystemSettingsLoginItems];
  else if (on) [item registerAndReturnError:&error];
  else if (item.status != SMAppServiceStatusNotRegistered) [item unregisterAndReturnError:&error];
  if (error) failed(@"Could not change Launch at Login: %@", error);
  readStatus();
}

/// `url` with its address, `configuration` with its path, `logs`, `triage`, `login` with 1 or 0, and `status`, read
/// again once what was just asked had time to happen.
void defi_settings_do(const uint8_t *what, size_t count, const uint8_t *subject, size_t size) {
  @autoreleasepool {
    NSString *name = defi_string(what, count), *with = defi_string(subject, size);
    if ([name isEqual:@"login"]) dispatch_async(reads(), ^{ setLogin([with isEqual:@"1"]); });
    else if ([name isEqual:@"status"]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), reads(), ^{ readStatus(); });
    else dispatch_async(dispatch_get_main_queue(), ^{
      if ([name isEqual:@"url"]) defi_visit(with);
      else if ([name isEqual:@"configuration"]) openConfiguration(with);
      else if ([name isEqual:@"logs"]) openLogs();
      else if ([name isEqual:@"triage"]) startTriage();
    });
  }
}

#pragma mark Typing

/// SETTINGS_TEXT of `Taps.modes`: the taps leave a text field its keys.
static void setTyping(BOOL on) {
  static BOOL typing;
  if (on == typing) return;
  typing = on;
  defi_input_mode(64, on);
}

@interface DefiSettingsWindow : NSWindow
@property (copy) BOOL (^leaves)(void);
@end
@implementation DefiSettingsWindow
- (void)cancelOperation:(id)sender { if (!self.leaves()) [super cancelOperation:sender]; }
- (void)keyDown:(NSEvent *)event { if (event.keyCode != 53 || !self.leaves()) [super keyDown:event]; }
@end

/// Follows the keyboard into the text fields of the window, its sheets and its popovers.
@interface DefiTyping : NSObject @end
@implementation DefiTyping { NSWindow *followed; }
+ (void)start:(NSWindow *)window {
  static DefiTyping *one;
  if (one) return;
  one = [DefiTyping new];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserver:one selector:@selector(key:) name:NSWindowDidBecomeKeyNotification object:nil];
  [center addObserver:one selector:@selector(rest:) name:NSWindowDidResignKeyNotification object:nil];
  if (window.isKeyWindow) [one follow:window];
}
- (void)follow:(NSWindow *)window {
  [followed removeObserver:self forKeyPath:@"firstResponder"];
  followed = window;
  [window addObserver:self forKeyPath:@"firstResponder" options:NSKeyValueObservingOptionInitial context:NULL];
  if (!window) setTyping(NO);
}
- (void)key:(NSNotification *)note {
  NSWindow *window = note.object;
  BOOL own = NO;
  for (NSWindow *up = window; up && !own; up = up.sheetParent ?: up.parentWindow) own = [up isKindOfClass:DefiSettingsWindow.class];
  [self follow:own ? window : nil];
}
- (void)rest:(NSNotification *)note { if (note.object == followed) [self follow:nil]; }
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
  NSResponder *first = followed.firstResponder;
  setTyping([first isKindOfClass:NSTextView.class] && ((NSTextView *)first).editable);
}
@end

#pragma mark Menus

static NSString *systemWord(NSString *key) {
  // SwiftUI holds the menu titles every app gets, in the user's language.
  NSBundle *words = [NSBundle bundleWithPath:@"/System/Library/Frameworks/SwiftUI.framework"];
  return [words localizedStringForKey:key value:key table:@"MainMenu"] ?: key;
}
static NSString *systemWordNamed(NSString *key) { return [systemWord(key) stringByReplacingOccurrencesOfString:@"%@" withString:@"Defi"]; }

/// A regular app without a menu bar loses copy, paste and every other standard shortcut.
static void buildMenus(id quits) {
  if (NSApp.mainMenu) return;
  NSMenu *bar = [NSMenu new];
  NSMenu *(^menu)(NSString *) = ^(NSString *title) {
    NSMenuItem *item = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
    return item.submenu = [[NSMenu alloc] initWithTitle:title];
  };
  NSMenu *app = menu(@"Defi");
  [app addItemWithTitle:systemWordNamed(@"About %@") action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
  [app addItem:NSMenuItem.separatorItem];
  NSMenuItem *services = [app addItemWithTitle:systemWord(@"Services") action:nil keyEquivalent:@""];
  NSApp.servicesMenu = services.submenu = [NSMenu new];
  [app addItem:NSMenuItem.separatorItem];
  [app addItemWithTitle:systemWordNamed(@"Hide %@") action:@selector(hide:) keyEquivalent:@"h"];
  [app addItemWithTitle:systemWord(@"Hide Others") action:@selector(hideOtherApplications:) keyEquivalent:@"h"].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
  [app addItemWithTitle:systemWord(@"Show All") action:@selector(unhideAllApplications:) keyEquivalent:@""];
  [app addItem:NSMenuItem.separatorItem];
  [app addItemWithTitle:systemWordNamed(@"Quit %@") action:@selector(quit) keyEquivalent:@"q"].target = quits;
  NSMenu *edit = menu(systemWord(@"Edit"));
  [edit addItemWithTitle:systemWord(@"Undo") action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"];
  [edit addItemWithTitle:systemWord(@"Redo") action:NSSelectorFromString(@"redo:") keyEquivalent:@"Z"];
  [edit addItem:NSMenuItem.separatorItem];
  [edit addItemWithTitle:systemWord(@"Cut") action:@selector(cut:) keyEquivalent:@"x"];
  [edit addItemWithTitle:systemWord(@"Copy") action:@selector(copy:) keyEquivalent:@"c"];
  [edit addItemWithTitle:systemWord(@"Paste") action:@selector(paste:) keyEquivalent:@"v"];
  [edit addItemWithTitle:systemWord(@"Delete") action:@selector(delete:) keyEquivalent:@""];
  [edit addItemWithTitle:systemWord(@"Select All") action:@selector(selectAll:) keyEquivalent:@"a"];
  [menu(systemWord(@"View")) addItemWithTitle:systemWord(@"Enter Full Screen") action:@selector(toggleFullScreen:) keyEquivalent:@"f"].keyEquivalentModifierMask = NSEventModifierFlagFunction;
  NSMenu *window = menu(systemWord(@"Window"));
  [window addItemWithTitle:systemWord(@"Close") action:@selector(performClose:) keyEquivalent:@"w"];
  [window addItemWithTitle:systemWord(@"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
  [window addItemWithTitle:systemWord(@"Zoom") action:@selector(performZoom:) keyEquivalent:@""];
  [window addItem:NSMenuItem.separatorItem];
  [window addItemWithTitle:systemWord(@"Bring All to Front") action:@selector(arrangeInFront:) keyEquivalent:@""];
  NSApp.windowsMenu = window;
  NSApp.helpMenu = menu(systemWord(@"Help"));
  NSApp.mainMenu = bar;
}

#pragma mark Search fields

/// Sends its text a moment after it changed, so a keystroke draws before the list does.
@interface DefiSearch : NSSearchField <NSSearchFieldDelegate>
@property (copy) void (^sends)(NSString *text);
@property (copy) BOOL (^down)(void);
@property double delay;
/// Each text sent comes back through `shows:`.
@property BOOL answered;
/// Shows a text without sending it.
- (void)shows:(NSString *)text;
/// Empties the field, what was typed and not sent yet included.
- (void)clear;
@end
@implementation DefiSearch { NSString *sent; NSMutableArray<NSString *> *unanswered; uint64_t turn; }
+ (instancetype)prompt:(NSString *)prompt {
  DefiSearch *field = [self new];
  field.placeholderString = defi_say(prompt);
  field.accessibilityLabel = defi_say(prompt);
  field.sendsSearchStringImmediately = YES;
  field.delegate = field;
  field.target = field;
  field.action = @selector(changed);
  field.delay = 0.03;
  field->sent = @"";
  field->unanswered = [NSMutableArray new];
  return field;
}
/// Editing suspends Defi's shortcuts. AppKit focuses the field as the window opens, during the menu click or key that
/// opened it; only input in its own window, or code outside any event, starts editing.
- (BOOL)becomeFirstResponder {
  NSEvent *event = NSApp.currentEvent;
  return (event && event.window != self.window) ? NO : [super becomeFirstResponder];
}
- (void)shows:(NSString *)text {
  // The answer to a text sent earlier: the field may hold a newer one.
  NSUInteger answered = [unanswered indexOfObject:text];
  if (answered != NSNotFound) { [unanswered removeObjectsInRange:NSMakeRange(0, answered + 1)]; return; }
  [unanswered removeAllObjects];
  if ([text isEqual:sent]) return;
  turn++;
  sent = text;
  if (![self.stringValue isEqual:text]) self.stringValue = text;
}
- (void)clear {
  turn++;
  sent = self.stringValue = @"";
}
- (void)changed {
  uint64_t now = ++turn;
  __weak DefiSearch *weak = self;
  dispatch_block_t send = ^{
    DefiSearch *field = weak;
    if (!field || field->turn != now || [field->sent isEqual:field.stringValue]) return;
    field->sent = field.stringValue;
    if (field.answered) [field->unanswered addObject:field->sent];
    field.sends(field->sent);
  };
  if (self.delay > 0 && self.stringValue.length) defi_after(self.delay, send); else send();
}
- (void)controlTextDidChange:(NSNotification *)note { [self changed]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
  return command == @selector(moveDown:) && self.down && self.down();
}
@end

#pragma mark Sidebar

@interface DefiSideRow : NSTableCellView @end
@implementation DefiSideRow {
 @public
  DefiBadge *badge;
  DefiText *title, *context, *detail;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  title = [DefiText size:13 weight:NSFontWeightRegular color:nil];
  title.maximumNumberOfLines = 2;
  [self addSubview:title];
  return self;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center removeObserver:self];
  if (!self.window) return;
  for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
    [center addObserver:self selector:@selector(tone) name:name object:self.window];
  [self tone];
}
- (void)tone { title.textColor = !badge || self.window.isKeyWindow ? NSColor.labelColor : [NSColor.labelColor colorWithAlphaComponent:0.35]; }
- (BOOL)isFlipped { return YES; }
- (void)layout {
  [super layout];
  CGFloat width = self.bounds.size.width, tall = self.bounds.size.height;
  if (badge) {
    badge.frame = CGRectMake(0.5, (tall - 24) / 2, 24, 24);
    CGSize s = [title within:width - 30.5];
    [title put:30.5 y:(tall - s.height) / 2 size:s];
    return;
  }
  CGFloat y = 4;
  for (DefiText *text in @[title, context, detail]) {
    if (!text.text.length) continue;
    CGSize s = [text within:width];
    CGFloat height = MIN(s.height, ceil(text.font.ascender - text.font.descender + text.font.leading) * 2 + 1);
    [text put:0 y:y size:CGSizeMake(width, height)];
    y += height + 3;
  }
}
@end

@interface DefiSideTable : NSTableView @end
@implementation DefiSideTable
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
@end

@interface DefiSidebar : NSViewController <NSTableViewDataSource, NSTableViewDelegate>
@property (copy) void (^picks)(NSString *target);
@end
@implementation DefiSidebar {
 @public
  DefiSearch *search;
  DefiSideTable *table;
  NSScrollView *scroll;
  NSView *mark;
  NSTextField *none, *noneMore;
  /// Rows to show: `title` alone for a group, `badge` for a page, `context` for a result.
  NSArray<NSDictionary *> *pages, *rows;
  NSString *chosen;
  BOOL quiet;
  NSInteger justPicked;
}
- (void)loadView {
  DefiFlipped *view = [[DefiFlipped alloc] initWithFrame:CGRectMake(0, 0, 215, 680)];
  search = [DefiSearch prompt:@"Search settings"];
  search.sends = ^(NSString *text) { defi_settings_send(@[@"search", text]); };
  __weak DefiSidebar *weak = self;
  search.down = ^BOOL{ return [weak first]; };
  table = [DefiSideTable new];
  table.style = NSTableViewStyleSourceList;
  table.headerView = nil;
  table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
  table.floatsGroupRows = NO;
  table.backgroundColor = NSColor.clearColor;
  table.intercellSpacing = CGSizeMake(17, 0);
  table.allowsTypeSelect = YES;
  table.dataSource = self;
  table.delegate = self;
  table.target = self;
  table.action = @selector(clicked);
  table.accessibilityLabel = defi_say(@"Settings");
  NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"row"];
  column.resizingMask = NSTableColumnAutoresizingMask;
  [table addTableColumn:column];
  mark = [NSView new];
  mark.wantsLayer = YES;
  mark.layer.cornerRadius = 8;
  mark.layer.cornerCurve = kCACornerCurveContinuous;
  mark.hidden = YES;
  [table addSubview:mark positioned:NSWindowBelow relativeTo:nil];
  table.postsFrameChangedNotifications = YES;
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(moved) name:NSViewFrameDidChangeNotification object:table];
  scroll = [NSScrollView new];
  scroll.drawsBackground = NO;
  scroll.hasVerticalScroller = YES;
  scroll.autohidesScrollers = YES;
  scroll.automaticallyAdjustsContentInsets = NO;
  scroll.documentView = table;
  none = defi_label(defi_say(@"No matching settings"), defi_system_font(13, NSFontWeightBold), nil);
  noneMore = defi_label(defi_say(@"Try another term or clear Search."), defi_system_font(13, NSFontWeightRegular), NSColor.secondaryLabelColor);
  for (NSTextField *text in @[none, noneMore]) { text.alignment = NSTextAlignmentCenter; text.hidden = YES; }
  for (NSView *each in @[scroll, search, none, noneMore]) [view addSubview:each];
  justPicked = -1;
  self.view = view;
}
- (void)viewDidLayout {
  [super viewDidLayout];
  CGSize size = self.view.bounds.size;
  CGFloat top = self.view.safeAreaInsets.top;
  search.frame = CGRectMake(8, top + 8, size.width - 16, 24);
  scroll.frame = CGRectMake(0, top + 40, size.width, size.height - top - 40);
  [table sizeLastColumnToFit];
  CGFloat width = size.width - 32, tall = [noneMore.cell cellSizeForBounds:CGRectMake(0, 0, width, 1000)].height, y = top + 40 + (size.height - top - 40 - 22 - tall) / 2;
  none.frame = CGRectMake(16, y, width, 16);
  noneMore.frame = CGRectMake(16, y + 22, width, tall);
}
- (void)take:(NSArray<NSDictionary *> *)groups {
  NSMutableArray *all = [NSMutableArray new];
  for (NSDictionary *group in groups) {
    if (defi_text_of(group, @"title").length) [all addObject:@{@"title": group[@"title"]}];
    for (NSDictionary *page in group[@"pages"]) {
      NSMutableDictionary *row = [page mutableCopy];
      row[@"id"] = [@"page|" stringByAppendingString:defi_text_of(page, @"id")];
      row[@"badge"] = @YES;
      [all addObject:row];
    }
  }
  if ([pages isEqual:all]) return;
  pages = all;
  [self show:all empty:NO];
}
- (void)found:(NSArray<NSDictionary *> *)results query:(NSString *)query {
  BOOL searching = query.length > 0;
  [self show:searching ? results : pages empty:searching && !results.count];
}
- (void)show:(NSArray<NSDictionary *> *)next empty:(BOOL)empty {
  none.hidden = noneMore.hidden = !empty;
  if ([rows isEqual:next]) return;
  rows = next;
  quiet = YES;
  [table reloadData];
  quiet = NO;
  [table addSubview:mark positioned:NSWindowBelow relativeTo:nil];
  [self choose:chosen slides:NO];
}
/// The page or the result shown, without asking for it.
- (void)choose:(NSString *)target slides:(BOOL)slides {
  chosen = target;
  NSInteger row = -1;
  for (NSUInteger i = 0; i < rows.count; i++) if ([defi_text_of(rows[i], @"id") isEqual:target]) row = (NSInteger)i;
  // Without a search only pages show: what a result pointed at marks its page.
  if (row < 0 && rows == pages) return;
  if (table.selectedRow != row) {
    quiet = YES;
    if (row < 0) [table deselectAll:nil];
    else {
      [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
      [table scrollRowToVisible:row];
    }
    quiet = NO;
  }
  [self mark:slides];
}
- (void)moved { [self mark:NO]; }
- (void)mark:(BOOL)slides {
  NSInteger row = table.selectedRow;
  if (rows == pages) [table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *view, NSInteger at) {
    if ([self isGroup:at]) return;
    DefiSideRow *cell = [view viewAtColumn:0];
    cell->title.font = defi_system_font(13, at == row ? NSFontWeightSemibold : NSFontWeightRegular);
    cell.needsLayout = YES;
  }];
  if (row < 0 || row >= table.numberOfRows) { mark.hidden = YES; return; }
  CGRect to = CGRectInset([table rectOfRow:row], 10, 1);
  BOOL hidden = mark.hidden;
  mark.hidden = NO;
  [mark.effectiveAppearance performAsCurrentDrawingAppearance:^{ self->mark.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.1].CGColor; }];
  if (!slides || hidden || CGRectEqualToRect(mark.frame, to) || defi_still()) { mark.frame = to; return; }
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
    context.duration = 0.2;
    context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.25 :1 :0.35 :1];
    self->mark.animator.frame = to;
  }];
  // The render server gets the slide before the main thread draws the new page.
  [CATransaction flush];
}
- (BOOL)first {
  if (rows == pages || !rows.count) return NO;
  [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
  [self.view.window makeFirstResponder:table];
  return YES;
}
- (void)clicked {
  NSInteger row = table.clickedRow, picked = justPicked;
  justPicked = -1;
  // A second click on a result shows it again.
  if (row >= 0 && row != picked && rows != pages) self.picks(defi_text_of(rows[(NSUInteger)row], @"id"));
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)rows.count; }
- (BOOL)isGroup:(NSInteger)row { return !defi_text_of(rows[(NSUInteger)row], @"id").length; }
- (BOOL)tableView:(NSTableView *)t isGroupRow:(NSInteger)row { return [self isGroup:row]; }
- (BOOL)tableView:(NSTableView *)t shouldSelectRow:(NSInteger)row { return ![self isGroup:row]; }
- (NSString *)tableView:(NSTableView *)t typeSelectStringForTableColumn:(NSTableColumn *)column row:(NSInteger)row { return defi_text_of(rows[(NSUInteger)row], @"title"); }
- (void)tableViewSelectionDidChange:(NSNotification *)note {
  if (quiet) return;
  NSInteger row = table.selectedRow;
  if (row < 0) { [self choose:chosen slides:NO]; return; }
  NSEventType type = NSApp.currentEvent.type;
  justPicked = type == NSEventTypeLeftMouseDown || type == NSEventTypeLeftMouseUp ? row : -1;
  [self mark:YES];
  chosen = defi_text_of(rows[(NSUInteger)row], @"id");
  self.picks(chosen);
}
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)row {
  NSDictionary *data = rows[(NSUInteger)row];
  if ([self isGroup:row]) return 19;
  if (data[@"badge"]) return 40;
  static DefiText *big, *small;
  if (!big) {
    big = [DefiText size:13 weight:NSFontWeightRegular color:nil];
    small = [DefiText size:10 weight:NSFontWeightRegular color:nil];
  }
  CGFloat width = table.bounds.size.width - 44, tall = 8;
  big.text = defi_text_of(data, @"title");
  tall += MIN([big within:width].height, 33);
  small.text = defi_text_of(data, @"context");
  tall += 3 + MIN([small within:width].height, 27);
  small.text = defi_text_of(data, @"detail");
  if (small.text.length) tall += 3 + MIN([small within:width].height, 27);
  return tall;
}
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
  NSDictionary *data = rows[(NSUInteger)row];
  if ([self isGroup:row]) {
    NSTableCellView *cell = [NSTableCellView new];
    NSTextField *title = [NSTextField labelWithString:defi_text_of(data, @"title")];
    title.font = defi_system_font(11, NSFontWeightSemibold);
    title.textColor = NSColor.secondaryLabelColor;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:title];
    cell.textField = title;
    [NSLayoutConstraint activateConstraints:@[[title.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:8], [title.bottomAnchor constraintEqualToAnchor:cell.bottomAnchor constant:-2]]];
    return cell;
  }
  DefiSideRow *cell = [DefiSideRow new];
  cell->title.text = defi_text_of(data, @"title");
  if (data[@"badge"]) {
    cell->badge = [DefiBadge new];
    [cell->badge symbol:defi_text_of(data, @"symbol") color:defi_color_named(defi_text_of(data, @"color"))];
    [cell addSubview:cell->badge];
    if (row == t.selectedRow) cell->title.font = defi_system_font(13, NSFontWeightSemibold);
    return cell;
  }
  NSMutableArray *said = [NSMutableArray arrayWithObject:cell->title.text];
  for (NSString *key in @[@"context", @"detail"]) {
    DefiText *text = [DefiText size:10 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor];
    text.text = defi_text_of(data, key);
    text.maximumNumberOfLines = 2;
    [cell addSubview:text];
    if ([key isEqual:@"context"]) cell->context = text; else cell->detail = text;
    if (text.text.length) [said addObject:text.text];
  }
  cell.toolTip = [said componentsJoinedByString:@" · "];
  return cell;
}
@end

#pragma mark Subpages

static CAAnimation *slide(NSString *key, CGFloat from, CGFloat to) {
  CASpringAnimation *move = [CASpringAnimation animationWithKeyPath:key];
  move.fromValue = @(from);
  move.toValue = @(to);
  move.damping = 35;
  move.stiffness = 300;
  move.mass = 1;
  move.duration = move.settlingDuration;
  move.fillMode = kCAFillModeBoth;
  return move;
}

/// An editor over its page: cards, and its buttons along the bottom.
@interface DefiSubpage : DefiFlipped @end
@implementation DefiSubpage {
 @public
  DefiCards *cards;
  NSString *id;
  NSVisualEffectView *bar;
  NSBox *line;
  DefiStrip *strip;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.wantsLayer = YES;
  self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  cards = [[DefiCards alloc] initWithFrame:self.bounds];
  cards.eases = YES;
  bar = [NSVisualEffectView new];
  bar.material = NSVisualEffectMaterialHeaderView;
  bar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  line = [NSBox new];
  line.boxType = NSBoxSeparator;
  strip = [DefiStrip new];
  strip->gap = 8;
  [self addSubview:cards];
  [self addSubview:bar];
  [bar addSubview:line];
  return self;
}
- (void)take:(NSDictionary *)document {
  [cards take:document[@"cards"]];
  [strip take:document[@"actions"] ?: @[] in:bar named:@"" help:@""];
  self.needsLayout = YES;
}
- (void)layout {
  [super layout];
  CGSize size = self.bounds.size;
  CGFloat tall = 48;
  cards.frame = CGRectMake(0, 0, size.width, size.height - tall);
  bar.frame = CGRectMake(0, size.height - tall, size.width, tall);
  line.frame = CGRectMake(0, tall - 1, size.width, 1);
  CGFloat width = [strip width:size.width - 40];
  [strip put:size.width - 20 - width middle:tall / 2 width:width];
}
- (void)slideIn {
  CGFloat from = defi_still() ? 0 : self.bounds.size.width;
  [self.layer addAnimation:slide(@"transform.translation.x", from, 0) forKey:@"slide"];
  [self.layer addAnimation:slide(@"opacity", 0, 1) forKey:@"fade"];
}
- (void)slideOut {
  CGFloat to = defi_still() ? 0 : self.bounds.size.width;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  CATransaction.completionBlock = ^{ [self removeFromSuperview]; };
  self.layer.opacity = 0;
  [self.layer addAnimation:slide(@"transform.translation.x", 0, to) forKey:@"slide"];
  [self.layer addAnimation:slide(@"opacity", 1, 0) forKey:@"fade"];
  [CATransaction commit];
}
- (NSView *)hitTest:(NSPoint)point { return self.layer.opacity == 0 ? nil : [super hitTest:point]; }
@end

#pragma mark The shortcut page

/// Its search field over two lists, of which one shows.
@interface DefiShortcutPage : DefiFlipped @end
@implementation DefiShortcutPage {
 @public
  DefiSearch *search;
  DefiCards *all, *results;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  search = [DefiSearch prompt:@"Search shortcuts"];
  search.sends = ^(NSString *text) { defi_settings_send(@[@"filter", text]); };
  search.answered = YES;
  all = [[DefiCards alloc] initWithFrame:self.bounds];
  results = [[DefiCards alloc] initWithFrame:self.bounds];
  results.hidden = YES;
  for (NSView *view in @[all, results, search]) [self addSubview:view];
  return self;
}
- (void)layout {
  [super layout];
  CGSize size = self.bounds.size;
  CGFloat tall = search.intrinsicContentSize.height;
  search.frame = CGRectMake(20, 10, size.width - 40, tall);
  all.frame = results.frame = CGRectMake(0, tall + 14, size.width, MAX(size.height - tall - 14, 0));
}
@end

#pragma mark Detail

/// The page's icon and name; an open subpage keeps the icon, as a way back, and shows its own name.
@interface DefiHeading : DefiFlipped @end
@implementation DefiHeading {
 @public
  DefiBadge *badge;
  DefiPlain *back;
  DefiText *title;
  NSImageView *chevron;
  NSLayoutConstraint *across;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  badge = [DefiBadge new];
  back = [DefiPlain title:@"" press:^{ defi_settings_edit(@"close-editor", @"", @""); }];
  back.bordered = NO;
  title = [DefiText size:17 weight:NSFontWeightBold color:nil];
  title.maximumNumberOfLines = 1;
  title.lineBreakMode = NSLineBreakByTruncatingTail;
  title.accessibilityRole = @"AXHeading";
  chevron = [NSImageView imageViewWithImage:defi_symbol(@"chevron.forward", 13, NSFontWeightBold)];
  chevron.contentTintColor = NSColor.tertiaryLabelColor;
  chevron.accessibilityElement = NO;
  for (NSView *view in @[badge, back, chevron, title]) [self addSubview:view];
  self.translatesAutoresizingMaskIntoConstraints = NO;
  across = [self.widthAnchor constraintEqualToConstant:100];
  across.active = YES;
  [self.heightAnchor constraintEqualToConstant:36].active = YES;
  return self;
}
- (void)page:(NSDictionary *)page sub:(NSString *)sub room:(CGFloat)room {
  NSString *name = defi_text_of(page, @"title");
  [badge symbol:defi_text_of(page, @"symbol") color:defi_color_named(defi_text_of(page, @"color"))];
  back.hidden = chevron.hidden = !sub;
  back.toolTip = back.accessibilityLabel = defi_say_with(@"Back to %@", @[name]);
  title.text = sub ?: name;
  CGFloat x = 15 + 30 + 8;
  badge.frame = CGRectMake(15, 3, 30, 30);
  back.frame = badge.frame;
  if (sub) { CGSize s = chevron.image.size; chevron.frame = CGRectMake(x, 18 - s.height / 2, s.width, s.height); x += s.width + 8; }
  CGSize size = [title within:MAX(room - x - 20, 60)];
  [title put:x y:18 - size.height / 2 size:size];
  across.constant = x + size.width + 4;
}
@end

@interface DefiDetail : DefiFlipped @end
@implementation DefiDetail {
 @public
  DefiFlipped *pages;
  DefiSubpage *sub;
}
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  self.wantsLayer = YES;
  pages = [[DefiFlipped alloc] initWithFrame:self.bounds];
  pages.wantsLayer = YES;
  [self addSubview:pages];
  return self;
}
/// Content under the toolbar would get no clicks.
- (CGRect)below { CGFloat top = self.safeAreaInsets.top; return CGRectMake(0, top, self.bounds.size.width, self.bounds.size.height - top); }
- (void)layout {
  [super layout];
  pages.frame = self.below;
  sub.frame = self.below;
}
- (NSView *)hitTest:(NSPoint)point {
  NSView *hit = [super hitTest:point];
  return sub && [hit isDescendantOf:pages] ? nil : hit;
}
@end

#pragma mark Choosing an app

@interface DefiPicker : NSObject <NSTableViewDataSource, NSTableViewDelegate> @end
@implementation DefiPicker {
 @public
  NSWindow *sheet;
  NSDictionary *data;
  NSTableView *table;
  DefiSearch *search;
  NSArray<NSDictionary *> *rows;
}
- (instancetype)init {
  self = [super init];
  sheet = [[NSWindow alloc] initWithContentRect:CGRectMake(0, 0, 440, 520) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:YES];
  sheet.releasedWhenClosed = NO;
  sheet.minSize = CGSizeMake(440, 520);
  NSTextField *title = defi_label(defi_say(@"Choose Application"), defi_system_font(13, NSFontWeightBold), nil);
  __weak DefiPicker *weak = self;
  search = [DefiSearch prompt:@"Search applications"];
  search.delay = 0;
  search.sends = ^(NSString *text) { [weak filter]; };
  table = [NSTableView new];
  table.headerView = nil;
  table.style = NSTableViewStyleInset;
  table.floatsGroupRows = NO;
  table.backgroundColor = NSColor.clearColor;
  table.dataSource = self;
  table.delegate = self;
  table.target = self;
  table.action = @selector(picked);
  [table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"app"]];
  NSScrollView *scroll = [NSScrollView new];
  scroll.hasVerticalScroller = YES;
  scroll.drawsBackground = NO;
  scroll.documentView = table;
  NSButton *cancel = [DefiButton title:defi_say(@"Cancel") press:^{ defi_settings_edit(@"pick-app", @"", @"cancel"); }];
  cancel.keyEquivalent = @"\x1b";
  NSBox *line = [NSBox new];
  line.boxType = NSBoxSeparator;
  NSView *root = sheet.contentView;
  for (NSView *view in @[title, search, scroll, line, cancel]) { view.translatesAutoresizingMaskIntoConstraints = NO; [root addSubview:view]; }
  [NSLayoutConstraint activateConstraints:@[
    [title.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20], [title.centerYAnchor constraintEqualToAnchor:search.centerYAnchor],
    [search.topAnchor constraintEqualToAnchor:root.topAnchor constant:14], [search.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20],
    [search.widthAnchor constraintEqualToConstant:200],
    [scroll.topAnchor constraintEqualToAnchor:search.bottomAnchor constant:12], [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor], [scroll.bottomAnchor constraintEqualToAnchor:line.topAnchor],
    [line.leadingAnchor constraintEqualToAnchor:root.leadingAnchor], [line.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
    [line.bottomAnchor constraintEqualToAnchor:cancel.topAnchor constant:-12], [cancel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20],
    [cancel.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12]]];
  return self;
}
- (void)take:(NSDictionary *)next { data = next; [self filter]; }
- (void)filter {
  NSString *text = search.stringValue;
  NSMutableArray *all = [NSMutableArray new];
  for (NSString *key in @[@"open_apps", @"installed"]) {
    NSMutableArray *kept = [NSMutableArray new];
    for (NSDictionary *app in data[key])
      if (!text.length || [defi_text_of(app, @"name") localizedCaseInsensitiveContainsString:text] || [defi_text_of(app, @"id") localizedCaseInsensitiveContainsString:text]) [kept addObject:app];
    BOOL installed = [key isEqual:@"installed"];
    if (kept.count || installed) [all addObject:@{@"title": defi_say(installed ? @"Installed applications" : @"Open windows")}];
    [all addObjectsFromArray:kept];
  }
  [all addObject:@{@"id": @"", @"name": defi_say(@"Use a custom bundle identifier…")}];
  rows = all;
  [table reloadData];
}
- (void)picked {
  if (table.clickedRow >= 0) [self takeRow:table.clickedRow];
}
- (void)takeRow:(NSInteger)row {
  NSString *id = rows[(NSUInteger)row][@"id"];
  if (id) defi_settings_edit(@"pick-app", id, @"");
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)rows.count; }
- (BOOL)tableView:(NSTableView *)t isGroupRow:(NSInteger)row { return !rows[(NSUInteger)row][@"id"]; }
- (BOOL)tableView:(NSTableView *)t shouldSelectRow:(NSInteger)row { return rows[(NSUInteger)row][@"id"] != nil; }
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)row { return !rows[(NSUInteger)row][@"id"] ? 26 : [rows[(NSUInteger)row][@"id"] length] ? 40 : 32; }
- (NSString *)tableView:(NSTableView *)t typeSelectStringForTableColumn:(NSTableColumn *)column row:(NSInteger)row { return defi_text_of(rows[(NSUInteger)row], @"name"); }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
  NSDictionary *app = rows[(NSUInteger)row];
  if (!app[@"id"]) {
    NSTextField *title = [NSTextField labelWithString:defi_text_of(app, @"title")];
    title.font = defi_system_font(11, NSFontWeightSemibold);
    title.textColor = NSColor.secondaryLabelColor;
    return title;
  }
  NSString *id = defi_text_of(app, @"id"), *path = defi_text_of(app, @"path");
  NSImageView *icon = [NSImageView imageViewWithImage:id.length ? [NSWorkspace.sharedWorkspace iconForFile:path] : defi_symbol(@"pencil", 13, NSFontWeightRegular)];
  icon.accessibilityElement = NO;
  [icon.widthAnchor constraintEqualToConstant:id.length ? 28 : 16].active = YES;
  [icon.heightAnchor constraintEqualToConstant:id.length ? 28 : 16].active = YES;
  NSMutableArray *lines = [NSMutableArray arrayWithObject:[NSTextField labelWithString:defi_text_of(app, @"name")]];
  if (id.length) {
    NSTextField *more = [NSTextField labelWithString:id];
    more.font = defi_system_font(10, NSFontWeightRegular);
    more.textColor = NSColor.secondaryLabelColor;
    [lines addObject:more];
  }
  NSTextField *open = [NSTextField labelWithString:defi_text_of(app, @"open")];
  open.font = defi_system_font(10, NSFontWeightRegular);
  open.textColor = NSColor.secondaryLabelColor;
  NSStackView *stack = [NSStackView stackViewWithViews:@[icon, defi_column(lines, NSLayoutAttributeLeading, 0)]];
  [stack addView:open inGravity:NSStackViewGravityTrailing];
  stack.spacing = 10;
  return stack;
}
@end

#pragma mark The window

@interface DefiSettings : NSObject <NSWindowDelegate, NSToolbarDelegate, NSTextFieldDelegate>
- (void)take:(NSDictionary *)document;
@end
@implementation DefiSettings {
 @public
  DefiSettingsWindow *window;
  DefiSidebar *side;
  DefiDetail *detail;
  DefiHeading *heading;
  NSSplitViewController *split;
  NSArray<NSDictionary *> *order;
  NSMutableDictionary<NSString *, NSView *> *built;
  NSString *page, *subtitle;
  /// Selections sent and not answered: only the last answer counts.
  int asked;
  BOOL open, waits;
  uint64_t building, leaving;
  DefiPicker *picker;
  NSAlert *alert;
  NSButton *confirm;
}
- (void)build {
  if (window) return;
  built = [NSMutableDictionary new];
  side = [DefiSidebar new];
  __weak DefiSettings *weak = self;
  side.picks = ^(NSString *target) {
    DefiSettings *own = weak;
    if (!own) return;
    own->asked++;
    defi_settings_send(@[@"select", target]);
  };
  detail = [[DefiDetail alloc] initWithFrame:CGRectMake(0, 0, 705, 680)];
  NSViewController *right = [NSViewController new];
  right.view = detail;
  split = [NSSplitViewController new];
  NSSplitViewItem *a = [NSSplitViewItem sidebarWithViewController:side], *b = [NSSplitViewItem splitViewItemWithViewController:right];
  a.minimumThickness = 190;
  a.maximumThickness = 280;
  a.canCollapse = NO;
  a.canCollapseFromWindowResize = NO;
  b.minimumThickness = 400;
  b.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
  a.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
  split.splitViewItems = @[a, b];
  split.view.frame = CGRectMake(0, 0, 920, 680);
  window = [[DefiSettingsWindow alloc] initWithContentRect:CGRectMake(0, 0, 920, 680)
    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
    backing:NSBackingStoreBuffered defer:YES];
  window.contentViewController = split;
  window.releasedWhenClosed = NO;
  window.accessibilityIdentifier = @"defi-settings";
  window.tabbingMode = NSWindowTabbingModeDisallowed;
  window.titleVisibility = NSWindowTitleHidden;
  window.titlebarAppearsTransparent = YES;
  window.opaque = NO;
  window.backgroundColor = NSColor.clearColor;
  // What lies behind the window tints it all, under the sidebar too: only the frame view holds both.
  NSView *frame = window.contentView.superview;
  NSVisualEffectView *back = [[NSVisualEffectView alloc] initWithFrame:frame.bounds];
  back.material = NSVisualEffectMaterialPopover;
  back.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  back.state = NSVisualEffectStateFollowsWindowActiveState;
  back.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [frame addSubview:back positioned:NSWindowBelow relativeTo:window.contentView];
  window.toolbarStyle = NSWindowToolbarStyleUnified;
  window.contentMinSize = CGSizeMake(860, 620);
  window.delegate = self;
  window.leaves = ^BOOL{
    DefiSettings *own = weak;
    if (!own || !own->detail->sub) return NO;
    defi_settings_edit(@"close-editor", @"", @"");
    return YES;
  };
  heading = [DefiHeading new];
  NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"settings"];
  toolbar.delegate = self;
  toolbar.displayMode = NSToolbarDisplayModeIconOnly;
  toolbar.allowsUserCustomization = NO;
  window.toolbar = toolbar;
  [split.splitView setPosition:190 ofDividerAtIndex:0];
  [window setContentSize:CGSizeMake(920, 680)];
  if (![window setFrameUsingName:@"DefiSettings"]) [window center];
  window.frameAutosaveName = @"DefiSettings";
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserver:self selector:@selector(activated) name:NSApplicationDidBecomeActiveNotification object:nil];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)bar { return @[NSToolbarSidebarTrackingSeparatorItemIdentifier, @"page"]; }
- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)bar { return [self toolbarDefaultItemIdentifiers:bar]; }
- (NSToolbarItem *)toolbar:(NSToolbar *)bar itemForItemIdentifier:(NSToolbarItemIdentifier)id willBeInsertedIntoToolbar:(BOOL)now {
  if (![id isEqual:@"page"]) return [NSTrackingSeparatorToolbarItem trackingSeparatorToolbarItemWithIdentifier:id splitView:split.splitView dividerIndex:0];
  NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:id];
  item.view = heading;
  item.navigational = YES;
  item.bordered = NO;
  return item;
}

#pragma mark Life

- (void)present {
  waits = NO;
  if (!open) return;
  if (!window.isVisible) defi_settings_send(@[@"shown"]);
  buildMenus(self);
  // Asked while still an accessory: macOS refuses it to an ordinary app in the background.
  [NSApp activateIgnoringOtherApps:YES];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
  [DefiTyping start:window];
  if (window.isMiniaturized) [window deminiaturize:nil];
  [window makeKeyAndOrderFront:nil];
  defi_apps_follow_own();
  [NSApp activate];
}
- (void)quit { defi_settings_edit(@"quit", @"", @""); }
- (void)activated { if (window.isVisible) defi_settings_read_status(); }
- (void)windowDidBecomeKey:(NSNotification *)note {
  leaving++;
  [self buildSoon];
}
- (void)windowWillClose:(NSNotification *)note {
  open = NO;
  building++;
  defi_settings_stop_recording();
  defi_close_popover();
  defi_settings_send(@[@"closed"]);
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  defi_apps_follow_own();
  // Long enough for a window closed by mistake to come back whole.
  uint64_t turn = ++leaving;
  __weak DefiSettings *weak = self;
  defi_after(30, ^{
    DefiSettings *own = weak;
    if (!own || own->leaving != turn) return;
    for (NSString *id in own->built.allKeys) {
      if ([id isEqual:own->page]) continue;
      [own->built[id] removeFromSuperview];
      [own->built removeObjectForKey:id];
      defi_settings_send(@[@"drop", id]);
    }
  });
}

#pragma mark Pages

- (NSView *)make:(NSString *)id {
  NSView *view = built[id];
  if (view) return view;
  CGRect frame = detail->pages.bounds;
  if ([id isEqual:@"keyboard"]) view = [[DefiShortcutPage alloc] initWithFrame:frame];
  else {
    DefiCards *cards = [[DefiCards alloc] initWithFrame:frame];
    cards.eases = [id isEqual:@"input"];
    view = cards;
  }
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  view.hidden = YES;
  [detail->pages addSubview:view];
  built[id] = view;
  defi_settings_send(@[@"hold", id]);
  return view;
}
/// Builds the other pages one at a time while the window idles.
- (void)buildSoon {
  uint64_t turn = ++building;
  [self buildNext:turn after:0.6];
}
- (void)buildNext:(uint64_t)turn after:(double)seconds {
  __weak DefiSettings *weak = self;
  defi_after(seconds, ^{
    DefiSettings *own = weak;
    if (!own || own->building != turn || !own->open) return;
    for (NSDictionary *each in own->order) {
      NSString *id = defi_text_of(each, @"id");
      if (own->built[id]) continue;
      [own make:id];
      [own buildNext:turn after:0.12];
      return;
    }
  });
}
- (void)show:(NSString *)id {
  NSView *next = [self make:id];
  if (![page isEqual:id]) {
    defi_settings_stop_recording();
    defi_close_popover();
    built[page].hidden = YES;
    page = id;
  }
  next.hidden = NO;
  next.frame = detail->pages.bounds;
  [self name];
}
- (void)name {
  for (NSDictionary *each in order) {
    if (![defi_text_of(each, @"id") isEqual:page]) continue;
    [heading page:each sub:subtitle room:detail.bounds.size.width];
    window.title = defi_text_of(each, @"title");
  }
}
- (void)windowDidResize:(NSNotification *)note { [self name]; }
- (DefiCards *)cardsOf:(NSString *)id {
  NSView *view = built[id];
  return [view isKindOfClass:DefiShortcutPage.class] ? ((DefiShortcutPage *)view)->all : (DefiCards *)view;
}

- (void)take:(NSDictionary *)d {
  NSString *what = defi_text_of(d, @"what");
  if ([what isEqual:@"open"]) [self open:d];
  else if ([what isEqual:@"recorded"]) defi_settings_recorded([d[@"taken"] boolValue], [d[@"kept"] boolValue]);
  else if (!window) return;
  else if ([what isEqual:@"page"]) {
    NSString *id = defi_text_of(d, @"id");
    if ([id isEqual:@"keyboard results"]) {
      DefiShortcutPage *keyboard = (DefiShortcutPage *)built[@"keyboard"];
      if (keyboard) [keyboard->results take:d[@"cards"]];
    } else [[self cardsOf:id] take:d[@"cards"]];
    if (waits && [id isEqual:page]) [self present];
  }
  else if ([what isEqual:@"filter"]) {
    DefiShortcutPage *keyboard = (DefiShortcutPage *)built[@"keyboard"];
    BOOL active = [d[@"active"] boolValue];
    if (!keyboard) return;
    [keyboard->search shows:defi_text_of(d, @"text")];
    keyboard->results.hidden = !active;
    keyboard->all.hidden = active;
  }
  else if ([what isEqual:@"results"]) [side found:d[@"entries"] query:defi_text_of(d, @"query")];
  else if ([what isEqual:@"select"]) [self select:d];
  else if ([what isEqual:@"editor"]) [self edit:d];
  else if ([what isEqual:@"picker"]) [self pick:d];
  else if ([what isEqual:@"ask"]) [self ask:d];
  else if ([what isEqual:@"message"]) [self say:d];
}
- (void)open:(NSDictionary *)d {
  [self build];
  open = YES;
  asked = 0;
  order = [d[@"groups"] valueForKeyPath:@"@unionOfArrays.pages"];
  if ([d[@"reset"] boolValue]) [side->search clear];
  [side take:d[@"groups"]];
  NSString *id = defi_text_of(d, @"page");
  BOOL ready = built[id] != nil;
  [self show:id];
  [side choose:[@"page|" stringByAppendingString:id] slides:NO];
  if (window.isVisible || ready) return [self present];
  // The window comes with its first page in it; a busy Blood thread must not keep it away.
  waits = YES;
  __weak DefiSettings *weak = self;
  defi_after(0.3, ^{ DefiSettings *own = weak; if (own && own->waits) [own present]; });
}
- (void)select:(NSDictionary *)d {
  if (asked > 0 && --asked > 0) return;
  NSString *to = defi_text_of(d, @"page"), *anchor = defi_text_of(d, @"anchor"), *target = defi_text_of(d, @"target");
  [side choose:side->rows == side->pages ? [@"page|" stringByAppendingString:to] : target slides:YES];
  [self show:to];
  if (!anchor.length) return;
  BOOL top = [@[@"keyboardShortcuts", @"widthPresets", @"heightPresets", @"namedWorkspaces", @"appRules"] containsObject:anchor];
  [[self cardsOf:to] reveal:anchor top:top];
}

#pragma mark Subpages, sheets, alerts

- (void)edit:(NSDictionary *)d {
  NSString *id = [d[@"id"] description];
  DefiSubpage *now = detail->sub;
  if (!id && !now) return;
  subtitle = id ? defi_text_of(d, @"title") : nil;
  if (id && now && [now->id isEqual:id]) { [now take:d]; [self name]; return; }
  defi_settings_stop_recording();
  defi_close_popover();
  if (now) {
    if (window.firstResponder != window) [window makeFirstResponder:nil];
    if (id) [now removeFromSuperview]; else [now slideOut];
    detail->sub = nil;
  }
  if (id) {
    DefiSubpage *next = [[DefiSubpage alloc] initWithFrame:detail.below];
    next->id = id;
    [next take:d];
    [detail addSubview:next];
    detail->sub = next;
    [next layoutSubtreeIfNeeded];
    [next slideIn];
  }
  detail->pages.accessibilityHidden = id != nil;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
    context.duration = 0.3;
    self->detail->pages.animator.alphaValue = id ? 0 : 1;
  }];
  [self name];
}
- (void)pick:(NSDictionary *)d {
  if ([d[@"open"] boolValue]) {
    BOOL fresh = !picker;
    if (fresh) picker = [DefiPicker new];
    [picker take:d];
    if (fresh) [window beginSheet:picker->sheet completionHandler:nil];
  } else if (picker) {
    [window endSheet:picker->sheet];
    [picker->sheet orderOut:nil];
    picker = nil;
  }
}
- (NSAlert *)alertOf:(NSDictionary *)d {
  NSAlert *box = [NSAlert new];
  box.messageText = defi_text_of(d, @"title");
  box.informativeText = defi_text_of(d, @"text");
  for (NSDictionary *each in d[@"buttons"]) {
    NSButton *button = [box addButtonWithTitle:defi_text_of(each, @"title")];
    NSString *style = defi_text_of(each, @"style");
    if ([style isEqual:@"destructive"]) button.hasDestructiveAction = YES;
    if ([style isEqual:@"cancel"]) button.keyEquivalent = [d[@"buttons"] count] == 1 || each == [d[@"buttons"] firstObject] ? @"\r" : @"\x1b";
  }
  return box;
}
- (void)ask:(NSDictionary *)d {
  NSAlert *box = [self alertOf:d];
  NSTextField *field;
  if (d[@"prompt"]) {
    field = [[NSTextField alloc] initWithFrame:CGRectMake(0, 0, 228, 24)];
    field.placeholderString = defi_text_of(d, @"prompt");
    field.accessibilityLabel = defi_text_of(d, @"label");
    field.delegate = self;
    box.accessoryView = field;
    confirm = box.buttons.firstObject;
    confirm.enabled = NO;
    box.window.initialFirstResponder = field;
  }
  [box beginSheetModalForWindow:window completionHandler:^(NSModalResponse answer) {
    NSInteger at = answer - NSAlertFirstButtonReturn;
    NSArray *buttons = d[@"buttons"];
    if (at < 0 || at >= (NSInteger)buttons.count) return;
    NSDictionary *button = buttons[(NSUInteger)at];
    defi_settings_edit(defi_text_of(button, @"edit"), defi_text_of(button, @"subject"), field.stringValue ?: @"");
  }];
}
- (void)controlTextDidChange:(NSNotification *)note {
  confirm.enabled = [[note.object stringValue] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
}
- (void)say:(NSDictionary *)d {
  if (alert) {
    NSAlert *old = alert;
    alert = nil;
    [window endSheet:old.window returnCode:NSModalResponseAbort];
  }
  if (!defi_text_of(d, @"text").length) return;
  NSAlert *box = alert = [self alertOf:d];
  [box beginSheetModalForWindow:window completionHandler:^(NSModalResponse answer) {
    NSInteger at = answer - NSAlertFirstButtonReturn;
    NSArray *buttons = d[@"buttons"];
    if (self->alert == box) self->alert = nil;
    if (at >= 0 && at < (NSInteger)buttons.count) defi_settings_edit(defi_text_of(buttons[(NSUInteger)at], @"edit"), @"", @"");
  }];
}
@end

static DefiSettings *settings(void) {
  static DefiSettings *one;
  if (!one) one = [DefiSettings new];
  return one;
}

void defi_settings_push(const uint8_t *document, size_t count) {
  static dispatch_queue_t parses;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ parses = dispatch_queue_create("defi.settings.pages", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0)); });
  NSData *data = [NSData dataWithBytes:document length:count];
  dispatch_async(parses, ^{
    NSDictionary *parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if ([parsed isKindOfClass:NSDictionary.class]) dispatch_async(dispatch_get_main_queue(), ^{ [settings() take:parsed]; });
  });
}
