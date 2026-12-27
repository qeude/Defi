// Shared by the overlay that draws every motion and the pictures it draws. Frames are in global points, y down,
// unless a comment says layer space.
#import "mac.h"
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <os/signpost.h>

typedef struct { uint32_t display; CGRect frame, visible; double scale, rate; } OverlayScreen;
typedef struct { double stiffness, damping; } Spring;

os_log_t defi_overlay_log(void);

#pragma mark Screens and motion, readable from any thread

int defi_overlay_screens(OverlayScreen out[32]);
/// The screen holding the centre of `area`.
BOOL defi_overlay_screen(CGRect area, OverlayScreen *out);
/// The screen below its menu bar: a surface under a transparent menu bar would turn it opaque.
CGRect defi_overlay_area(OverlayScreen screen);
/// Something moves on a display: captures load the compositor that draws it, so they wait.
BOOL defi_overlay_moving(void);
typedef enum { MOVES_STRIP, MOVES_ZOOM, MOVES_OVERVIEW } Moves;
void defi_overlay_set_moving(BOOL moving, uint32_t display, Moves what);
BOOL defi_overlay_strip_moves(uint32_t display);
/// The strip of a display moves: a closing zoom above it would hide the motion and show only where it ends.
void defi_overview_yield(uint32_t display);
/// Runs `work` once nothing moves, at once when nothing does.
void defi_overlay_when_still(dispatch_block_t work);
/// Points of Interest, for `script/tools/fluidity_probe`: it judges frames only during motions, and names the work that
/// can cost the compositor one.
os_log_t defi_motion_log(void);
#define DEFI_CAUSE(name, ...) do { \
  os_signpost_id_t cause = os_signpost_enabled(defi_motion_log()) ? os_signpost_id_generate(defi_motion_log()) : OS_SIGNPOST_ID_NULL; \
  if (cause) os_signpost_interval_begin(defi_motion_log(), cause, name); \
  __VA_ARGS__; \
  if (cause) os_signpost_interval_end(defi_motion_log(), cause, name); \
} while (0)
void defi_motion_begin(const char *kind, uint64_t key);
void defi_motion_end(const char *kind, uint64_t key);
void defi_motion_span(const char *kind, double seconds, double lead);
/// Asks for the display's own refresh, at 80 Hz at least where it goes that high.
CAFrameRateRange defi_frame_rates(double rate);

#pragma mark Windows WindowServer shows

@interface ShownWindow : NSObject {
 @public
  uint64_t id;
  pid_t pid;
  int layer;
  CGRect frame;
}
@end

NSArray<NSDictionary *> *defi_describe(NSArray<NSNumber *> *ids);
NSString *defi_traits_rows(NSArray<NSNumber *> *ids);
/// Front to back.
NSArray<ShownWindow *> *defi_shown_windows(void);
/// The list of the last landing or capture pass: a busy WindowServer can hold a new one for tens of milliseconds.
NSArray<ShownWindow *> *defi_known_windows(void);
void defi_set_known_windows(NSArray<ShownWindow *> *windows);
NSDictionary<NSNumber *, NSValue *> *defi_native_frames(NSArray<NSNumber *> *ids);
/// The managed window each candidate hangs from, through its chain of parents.
NSDictionary<NSNumber *, NSNumber *> *defi_attached_owners(NSArray<NSNumber *> *candidates, NSSet<NSNumber *> *managed);

#pragma mark Pictures

/// A window whose picture is wanted.
@interface WindowNote : NSObject {
 @public
  uint64_t id;
  pid_t pid;
  NSString *app;
  CGRect frame;
  /// From the viewport along the strip; 0 in view.
  double distance;
  /// A sheet or a child window: its backdrop moves with it.
  BOOL attached;
}
@end

@interface WindowPicture : NSObject <NSCopying> {
 @public
  /// A CGImage, or an IOSurface that has none.
  id contents;
  CGSize size;
  double takenAt;
  /// Pixels per point.
  double scale;
  /// Taken with what shows through the window: its square corners are clipped.
  BOOL composited;
  /// Whether the window needs its backdrop, or -1 until known.
  int backdrop;
  NSString *app;
  pid_t pid;
  /// Scaled down to fit the budget.
  BOOL reduced;
}
/// Its colour along the right and bottom edges, or NULL when they are transparent.
- (CGColorRef)edge;
- (BOOL)opaque;
@end

BOOL defi_sizes_match(CGSize captured, CGSize native);
WindowPicture *defi_picture(uint64_t id);
/// These windows show: they stay sharp the longest.
void defi_pictures_shown(NSArray<NSNumber *> *ids, double at);
/// Sharpens the reduced ones the budget has room for; `defi_pictures_arrived` tells when. Returns those it will.
NSSet<NSNumber *> *defi_pictures_restore(NSArray<NSNumber *> *ids);
id defi_background(uint32_t display);
void defi_request_background(OverlayScreen screen, BOOL force);
/// An app's icon, 64 px, kept: `load` reads it the first time.
id defi_app_icon(pid_t pid, BOOL load);
BOOL defi_image_is_cut(CGImageRef image);
BOOL defi_was_resized(CGSize old, CGSize now, BOOL opening);
/// Not drawn yet, for an app launched in dark mode.
BOOL defi_drawn_light(CGImageRef image, double scale);
BOOL defi_resize_painted(CGImageRef image, CGSize from, CGSize to, double scale, double resizedFor, BOOL opening);
BOOL defi_capture_allowed(void);
BOOL defi_can_capture(void);
/// Blocks for some ten milliseconds. `quick` gives up after 35 ms and takes no backdrop. Returns whether the window
/// has a picture of now, or keeps the one it needs.
BOOL defi_capture_window(WindowNote *note, BOOL quick);
/// Waits until each app drew its window at another size than `olds`, and keeps those pictures.
NSSet<NSNumber *> *defi_capture_redrawn(NSArray<WindowNote *> *windows, NSArray<NSValue *> *olds, NSArray<NSValue *> *slots, double until, double every,
                                        BOOL opening, BOOL (^current)(void));
/// The layout's windows, whose pictures are kept warm; `landing` refreshes those in view.
void defi_note_windows(NSArray<WindowNote *> *windows, BOOL landing);
/// Windows Defi does not manage, drawn still.
void defi_note_stills(NSArray<WindowNote *> *stills);
void defi_overview_refresh(NSArray<WindowNote *> *windows, NSArray<NSNumber *> *displays, BOOL landing);
void defi_keep_displays(OverlayScreen *screens, int count);
void defi_clear_pictures(void);
/// The picture kept of a window, then the next one that comes. Main thread.
void defi_capture_picture(uint32_t window, CGSize target, void (^ready)(CGImageRef image));
/// Input came: an idle Mac stops refreshing pictures until then. Cheap enough for the event tap.
void defi_capture_wake(void);

#pragma mark The overlay

/// Everything of the overlay runs on it; it never waits for the main thread nor for Blood.
dispatch_queue_t defi_overlay_queue(void);
BOOL defi_overlay_enabled(void);
/// The shortcut's modifier went down, or every modifier is up.
void defi_overlay_expect(BOOL matches, BOOL released);
/// Pictures arrived: cards and Overview thumbnails take them.
void defi_pictures_arrived(void);
extern NSNotificationName const DefiPicturesArrived;
void defi_overlay_refresh_screens(void);
/// The overlay's own surfaces, which hit testing skips.
NSSet<NSNumber *> *defi_overlay_surfaces(void);
/// How far the fingers went, from the event tap.
void defi_overlay_travel(uint64_t pan, double travel, double at);
/// The window the native dim leaves lit.
void defi_overlay_dim_focus(uint64_t window);
/// Leaves WindowServer no part of a panel of Defi to send the pointer to.
void defi_clear_event_shape(NSInteger window);

#pragma mark Given by the borders

/// Hides the native borders of the windows a display's overlay draws; an empty set shows them again.
void defi_borders_hide(uint32_t display, NSSet<NSNumber *> *windows, BOOL departed, BOOL landed);
/// Whether the ring of `ring` (0 for none) and the dims of `windows` are on screen.
void defi_borders_when_shown(uint32_t ring, NSSet<NSNumber *> *windows, void (^answer)(BOOL shown));
CGImageRef defi_placeholder_card(NSString *bundle, NSString *title, CGSize size, CGFloat scale, uint32_t accent, uint32_t window, BOOL selected);
void defi_tab_rail_draw(CALayer *rail, NSArray *icons, NSArray<NSValue *> *places, NSUInteger selected, BOOL focused, NSInteger hovered);
CGRect defi_tab_rail_frame(NSUInteger tabs, double height);
/// The corner radius the rings use for a window. Any thread.
double defi_corner_radius(uint32_t window);
