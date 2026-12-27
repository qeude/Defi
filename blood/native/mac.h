// Shared by the files of the shim. Blood owns every decision; these files only carry macOS's threads.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <stdatomic.h>

/// Between the fields of a row, and between the rows of a message.
#define FIELD @"\x1f"
#define ROW @"\x1e"

/// Queues a message for Blood and wakes it.
void defi_post(NSString *message);
NSString *defi_field(NSString *text);
NSString *defi_frame(CGRect frame);
NSString *defi_string(const uint8_t *bytes, size_t count);
/// Keeps the answer to a question of Blood; returns its size.
uint64_t defi_answer(NSString *text);
/// Runs on the main thread, at once when already there.
void defi_on_main(dispatch_block_t work);
double defi_now(void);
/// Where the pointer is. A press kept from its app keeps its motions too, and the position macOS reports stays behind.
CGPoint defi_pointer(void);
/// A private symbol, or NULL: Defi never depends on one.
void *defi_skylight(const char *first, const char *second);
int32_t defi_connection(void);
/// What WindowServer says of windows: the public lists, once `defi_windows_settled`.
NSArray<NSDictionary *> *defi_window_list(CGWindowListOption which, CGWindowID window);
NSArray<NSDictionary *> *defi_window_rows(CFArrayRef windows);
/// Off the main thread, waits until that one handed over the changes to its own windows. A read made meanwhile waits for
/// them inside SkyLight while it holds the lock they need, and both threads stand still for half a second.
void defi_windows_settled(void);
/// The displays showing a native fullscreen Space, or nil when macOS does not say.
NSSet<NSNumber *> *defi_fullscreen_displays(void);

void defi_apps_start(void);
void defi_events_start(void);

/// A read that takes longer counts as no answer.
static const float READ_SECONDS = 0.05;

/// A window as Accessibility names it, kept while its app lists it.
@interface Element : NSObject {
 @public
  uint64_t token;
  AXUIElementRef ref;
  uint32_t window;
  BOOL watched;
  /// Its app listed it once.
  BOOL listed;
  /// A menu or popover its app draws itself: not managed, but it holds the keyboard.
  BOOL popup;
  /// Since when it no longer exists for macOS, or 0.
  double invalidSince;
  /// Buttons and resizability, read once: "" until an app answered.
  NSString *controls;
  NSString *tabs;
  /// The newest write asked for: an older one is skipped.
  atomic_ullong wanted;
  /// Where the last write left it, and its size. Only its app's queue touches them.
  CGPoint at;
  CGSize extent;
  BOOL placed, sized;
}
@end

@interface App : NSObject {
 @public
  pid_t pid;
  /// Everything asked of the app goes through it, one question at a time.
  dispatch_queue_t queue;
  AXUIElementRef ref;
  AXObserverRef observer;
  BOOL watched;
  /// Elements by reference and by token, guarded by `self`.
  CFMutableDictionaryRef elements;
  NSMutableDictionary<NSNumber *, Element *> *tokens;
  /// A read waits already: one more would read the same thing.
  atomic_bool waiting;
  /// Forgotten: the answer to a read under way names elements nobody finds again.
  atomic_bool gone;
  /// Its own window animation is off until `rests` stays the same for a moment. Only its queue touches them.
  BOOL still;
  uint64_t rests;
}
@end

App *defi_app(pid_t pid, BOOL make);
Element *defi_element(App *app, uint64_t token);
NSArray<App *> *defi_apps(void);
/// The window's WindowServer number through the private lookup, or 0.
uint32_t defi_window_number(AXUIElementRef ref);
id defi_value(AXUIElementRef ref, CFStringRef name, AXError *error);
/// The time an element's app has to answer, until as many `defi_drop_timeout`. Two queues can ask the same element at
/// once, and it carries one time only: the longest.
void defi_hold_timeout(AXUIElementRef ref, float seconds);
void defi_drop_timeout(AXUIElementRef ref, float seconds);
BOOL defi_read_frame(id position, id size, CGRect *frame);
/// Tells a focus write that newer input came; `asks` when it asked for something else, `switches` when it can ask for
/// another window.
void defi_note_input(double at, BOOL asks, BOOL switches);
/// An app made a window, or WindowServer shows one: the overlay holds the screen still for it. Main thread.
void defi_opening_created(pid_t pid, AXUIElementRef ref);
void defi_opening_shown(uint32_t window);
