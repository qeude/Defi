// Defi's own updates: GitHub's answers, the check of a downloaded app, the swap, and the update panel. Also the
// user's defaults, for the Blood side.
#import "chrome.h"
#import <Security/Security.h>
__asm__(".linker_option \"-framework\", \"Security\"");

/// What macOS already granted Defi for: an app signed otherwise would prompt again.
static NSString *const RELEASE = @"identifier \"com.qeude.defi\" and certificate leaf = H\"b81a903423676253b0eff36c4cdfbe3351742b68\"";

#pragma mark Defaults

uint64_t defi_prefs_flag(const uint8_t *key, size_t count, uint64_t fallback) {
  @autoreleasepool {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:defi_string(key, count)];
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback;
  }
}
void defi_prefs_set_flag(const uint8_t *key, size_t count, uint64_t on) {
  @autoreleasepool { [NSUserDefaults.standardUserDefaults setBool:on != 0 forKey:defi_string(key, count)]; }
}
uint64_t defi_prefs_text(const uint8_t *key, size_t count) {
  @autoreleasepool { return defi_answer([NSUserDefaults.standardUserDefaults stringForKey:defi_string(key, count)] ?: @""); }
}
void defi_prefs_set_text(const uint8_t *key, size_t count, const uint8_t *value, size_t valueCount) {
  @autoreleasepool { [NSUserDefaults.standardUserDefaults setObject:defi_string(value, valueCount) forKey:defi_string(key, count)]; }
}

#pragma mark Network

uint64_t defi_update_eligible(void) {
  if (!defi_runs_from_app()) return 0;
  SecCodeRef code = NULL;
  SecRequirementRef requirement = NULL;
  BOOL valid = SecCodeCopySelf(kSecCSDefaultFlags, &code) == errSecSuccess
    && SecRequirementCreateWithString((__bridge CFStringRef)RELEASE, kSecCSDefaultFlags, &requirement) == errSecSuccess
    && SecCodeCheckValidity(code, kSecCSDefaultFlags, requirement) == errSecSuccess;
  if (code) CFRelease(code);
  if (requirement) CFRelease(requirement);
  return valid;
}

void defi_update_fetch(const uint8_t *tag, size_t tagCount, const uint8_t *url, size_t count, double seconds) {
  @autoreleasepool {
    NSString *name = defi_string(tag, tagCount);
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:defi_string(url, count)]
      cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:seconds];
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
      NSInteger code = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
      NSString *body = error ? error.localizedDescription : [[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding];
      defi_post([@[@"fetched", name, @(error ? 0 : code).stringValue, defi_field(body)] componentsJoinedByString:FIELD]);
    }] resume];
  }
}

#pragma mark Installing

/// Extracts an archive into `directory` and takes the app only with this signature and version: nil, and why. Nothing
/// outside `directory` changes.
NSURL *defi_update_stage(NSURL *archive, NSURL *directory, NSString *version, NSString *signature, NSString **why) {
  NSTask *ditto = [NSTask new];
  ditto.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ditto"];
  ditto.arguments = @[@"-x", @"-k", archive.path, directory.path];
  ditto.standardError = NSFileHandle.fileHandleWithNullDevice;
  NSError *error;
  if (![ditto launchAndReturnError:&error]) { *why = error.localizedDescription; return nil; }
  [ditto waitUntilExit];
  NSURL *app = [directory URLByAppendingPathComponent:@"Defi.app"];
  if (ditto.terminationStatus || ![NSFileManager.defaultManager fileExistsAtPath:app.path]) {
    *why = defi_say(@"The downloaded archive could not be read.");
    return nil;
  }
  SecRequirementRef requirement = NULL;
  SecStaticCodeRef code = NULL;
  BOOL valid = SecRequirementCreateWithString((__bridge CFStringRef)signature, kSecCSDefaultFlags, &requirement) == errSecSuccess
    && SecStaticCodeCreateWithPath((__bridge CFURLRef)app, kSecCSDefaultFlags, &code) == errSecSuccess
    && SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate, requirement) == errSecSuccess;
  if (requirement) CFRelease(requirement);
  if (code) CFRelease(code);
  if (!valid) { *why = defi_say(@"The downloaded app is not signed by Defi's release certificate."); return nil; }
  NSString *staged = [[NSBundle bundleWithURL:app] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
  if ([staged isEqual:version]) return app;
  *why = defi_say_with(@"The downloaded app has version %@.", @[[staged isKindOfClass:NSString.class] ? staged : defi_say(@"unknown")]);
  return nil;
}

/// Runs detached and swaps the bundle once Defi has quit, so two never coexist. A failed swap puts the installed app
/// back and opens it. Arguments: Defi's process, installed app, staged app, staging directory, opener.
NSString *const DefiUpdateSwap =
  @"while kill -0 \"$1\" 2>/dev/null; do\n"
  @"  sleep 0.2\n"
  @"done\n"
  @"mkdir -p \"$4/previous\"\n"
  @"previous=\"$4/previous/$(basename \"$2\")\"\n"
  @"if mv \"$2\" \"$previous\"; then\n"
  @"  mv \"$3\" \"$2\" || mv \"$previous\" \"$2\"\n"
  @"fi\n"
  @"\"$5\" \"$2\"\n"
  @"[ -e \"$2\" ] && rm -rf \"$4\"\n";

static NSString *swap(NSURL *archive, NSString *version, NSURL *installed) {
  NSFileManager *files = NSFileManager.defaultManager;
  NSError *error;
  // On the app's volume, so replacing it is a rename.
  NSURL *staging = [files URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask appropriateForURL:installed create:YES error:&error];
  if (!staging) return error.localizedDescription;
  NSString *why;
  if (![files isWritableFileAtPath:installed.URLByDeletingLastPathComponent.path] || ![files isWritableFileAtPath:installed.path])
    why = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:nil].localizedDescription;
  NSURL *staged = why ? nil : defi_update_stage(archive, staging, version, RELEASE, &why);
  if (staged) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[@"-c", DefiUpdateSwap, @"defi-update", @(getpid()).stringValue, installed.path, staged.path, staging.path, @"/usr/bin/open"];
    task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:&error]) why = error.localizedDescription;
  }
  if (why) [files removeItemAtURL:staging error:NULL];
  return why;
}

void defi_update_install(const uint8_t *url, size_t count, const uint8_t *version, size_t versionCount) {
  @autoreleasepool {
    NSString *announced = defi_string(version, versionCount);
    [[NSURLSession.sharedSession downloadTaskWithURL:[NSURL URLWithString:defi_string(url, count)] completionHandler:^(NSURL *archive, NSURLResponse *response, NSError *error) {
      BOOL answered = [response isKindOfClass:NSHTTPURLResponse.class] && ((NSHTTPURLResponse *)response).statusCode == 200;
      NSString *why = error ? error.localizedDescription : !answered ? defi_say(@"GitHub returned an unexpected response.")
        : swap(archive, announced, NSBundle.mainBundle.bundleURL);
      defi_post([@[@"staged", defi_field(why)] componentsJoinedByString:FIELD]);
    }] resume];
  }
}

#pragma mark The panel

static NSView *button(NSString *title, NSString *press, BOOL primary) {
  DefiButton *button = [DefiButton title:defi_say(title) press:^{ defi_post([@[@"update-press", press] componentsJoinedByString:FIELD]); }];
  if (primary) button.bezelColor = NSColor.controlAccentColor;
  return button;
}

/// `text` is a state, the version, and the detail.
NSView *defi_update_content(NSString *text) {
  NSArray<NSString *> *f = defi_fields(text);
  NSString *state = f[0], *detail = defi_say(f[2]);
  NSString *said = [state isEqual:@"installing"] ? defi_say_with(@"Updating Defi to %@…", @[f[1]])
    : [state isEqual:@"failed"] ? defi_say(@"Defi Update Failed")
    : [state isEqual:@"current"] ? defi_say(@"Defi Is Up to Date") : defi_say_with(@"Defi %@ Is Available", @[f[1]]);
  NSTextField *title = defi_label(said, [NSFont preferredFontForTextStyle:NSFontTextStyleHeadline options:@{}], nil);
  NSFont *callout = [NSFont preferredFontForTextStyle:NSFontTextStyleCallout options:@{}];
  NSTextField *note = defi_label(detail, callout, NSColor.secondaryLabelColor);
  note.maximumNumberOfLines = 2;
  note.toolTip = detail;
  // Every state keeps one height, so the panel never jumps under the pointer.
  [note.heightAnchor constraintEqualToConstant:2 * ceil(callout.ascender - callout.descender + callout.leading)].active = YES;
  NSStackView *row = [NSStackView new];
  if ([state isEqual:@"installing"]) {
    NSProgressIndicator *bar = [NSProgressIndicator new];
    bar.style = NSProgressIndicatorStyleBar;
    bar.indeterminate = YES;
    [bar startAnimation:nil];
    [row addView:bar inGravity:NSStackViewGravityLeading];
  } else if ([state isEqual:@"failed"]) {
    [row addView:button(@"Close", @"later", NO) inGravity:NSStackViewGravityTrailing];
    [row addView:button(@"Open Release Page", @"page", YES) inGravity:NSStackViewGravityTrailing];
  } else if ([state isEqual:@"current"]) {
    [row addView:button(@"OK", @"later", YES) inGravity:NSStackViewGravityTrailing];
  } else {
    [row addView:button(@"Later", @"later", NO) inGravity:NSStackViewGravityTrailing];
    [row addView:button(@"Update", @"install", YES) inGravity:NSStackViewGravityTrailing];
  }
  [row.heightAnchor constraintGreaterThanOrEqualToConstant:24].active = YES;
  NSStackView *lines = [NSStackView stackViewWithViews:@[title, note, row]];
  lines.orientation = NSUserInterfaceLayoutOrientationVertical;
  lines.alignment = NSLayoutAttributeLeading;
  lines.distribution = NSStackViewDistributionFill;
  lines.spacing = 4;
  [lines setCustomSpacing:14 afterView:note];
  NSStackView *all = [NSStackView stackViewWithViews:@[defi_app_picture(56), lines]];
  all.alignment = NSLayoutAttributeTop;
  all.spacing = 14;
  all.edgeInsets = NSEdgeInsetsMake(16, 16, 16, 16);
  [NSLayoutConstraint activateConstraints:@[
    [all.widthAnchor constraintEqualToConstant:380], [row.widthAnchor constraintEqualToAnchor:lines.widthAnchor],
    [note.widthAnchor constraintEqualToAnchor:lines.widthAnchor], [lines.widthAnchor constraintEqualToConstant:380 - 32 - 56 - 14],
    [all.bottomAnchor constraintGreaterThanOrEqualToAnchor:lines.bottomAnchor constant:16],
  ]];
  return all;
}

static DefiPanel *panel;

/// Top right of the main screen, above other windows, and never takes focus by appearing: a keystroke in progress must
/// not press a button.
void defi_update_show_panel(const uint8_t *bytes, size_t count) {
  NSString *text = defi_string(bytes, count);
  dispatch_async(dispatch_get_main_queue(), ^{
    NSScreen *screen = NSScreen.mainScreen;
    if (!screen) return;
    NSView *content = defi_update_content(text);
    BOOL opens = !panel;
    if (opens) {
      panel = [[DefiPanel alloc] initWithTitle:defi_say(@"Defi Update") label:nil style:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView];
      panel.allowsKey = YES;
      panel.titleVisibility = NSWindowTitleHidden;
      panel.titlebarAppearsTransparent = YES;
      panel.movableByWindowBackground = YES;
    }
    NSSize size = content.fittingSize;
    panel.contentView = content;
    if (!opens) return;
    CGRect area = screen.visibleFrame;
    [panel setFrame:CGRectMake(CGRectGetMaxX(area) - size.width - 16, CGRectGetMaxY(area) - size.height - 16, size.width, size.height) display:YES];
    [panel orderFrontRegardless];
  });
}

void defi_update_close_panel(void) {
  dispatch_async(dispatch_get_main_queue(), ^{ [panel close]; panel = nil; });
}

void defi_prefs_adopt_old(void) {
  @autoreleasepool {
    NSUserDefaults *own = NSUserDefaults.standardUserDefaults;
    [[own persistentDomainForName:@"com.quentin.defi"] enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
      if (![own objectForKey:key]) [own setObject:value forKey:key];
    }];
  }
}
