// The cards of the overlay, one for each window it draws, and how they move. Their layers live in the overlay's space,
// y up from the bottom of its area; `CGRect`s named `frame`, `from` or `to` in an `OverlayProxy` are global, y down.
#import "overlay.h"

typedef enum { SHADOW, CONTENT, FRESH, ICON, DIM, BORDER, TABS, CARD, PARTS } Part;

@interface OverlayCard : CALayer {
 @public
  CALayer *part[PARTS];
  /// Flashes as a stretched window meets its app's width limit.
  CALayer *limit;
  double radius;
  NSUInteger tabs;
}
@end

/// The layer everything of a display's overlay hangs from.
@interface OverlayRoot : CALayer {
 @public
  /// The display's refresh rate, which every animation under it asks for.
  double rate;
}
@end

typedef struct {
  double width, dim;
  uint32_t active, floating, inactive;
  BOOL enabled, outside, inactiveShown;
} Ring;

/// The tabs of a column: each one's process, and the shown one.
@interface OverlayRail : NSObject {
 @public
  NSArray<NSNumber *> *pids;
  NSUInteger selected;
}
@end

/// How every card looks, set by Blood; only the overlay's queue touches it.
typedef struct { Spring spring; Ring ring; } Look;
extern Look defi_look;
extern NSSet<NSNumber *> *defi_look_floating;
/// Each other monitor's selection, which the native dim leaves lit.
extern NSSet<NSNumber *> *defi_look_others;
extern NSDictionary<NSNumber *, OverlayRail *> *defi_look_rails;

/// A window as a motion moves it.
@interface OverlayProxy : NSObject {
 @public
  uint64_t id;
  pid_t pid;
  /// Empty for a window Defi does not manage.
  NSString *app;
  CGRect from, to;
  /// Just opened: it grows in its slot while its app draws it there under the overlay.
  BOOL appears;
  /// The size macOS gave it: it waits, unseen, for its app to draw it at another one.
  BOOL hasPlaced;
  CGSize placed;
  /// In a pinned column: above the strip scrolling beneath it.
  BOOL pinned;
  /// Just pinned or unpinned: it presses into place, and leans this many points.
  BOOL docks;
  double lean;
  /// A scratchpad sliding in or out: above the strip, as its native window is.
  BOOL floats;
  /// A tab sent behind the shown one: under every other window until the overlay lifts.
  BOOL tucked;
  /// Drawn by Defi (a native fullscreen placeholder): never captured, no native window to land. A CGImage.
  id card;
  /// Visible, not managed by Defi, drawn still.
  BOOL unmanaged;
}
@end

/// More than a sliver shows: parked windows keep one at the screen's edge.
BOOL defi_layer_shows(CGRect frame, CGRect bounds);
CGRect defi_overlay_local(CGRect frame, CGRect area);
CGRect defi_drawn_frame(CALayer *layer);

double defi_spring_remaining(double stiffness, double ratio, double at, double velocity);
double defi_spring_rate(double stiffness, double ratio, double at, double velocity);
/// When a motion last has two points or more left, an overshoot counted: it visibly stops there.
double defi_visual_stop(double travel, double velocity, double stiffness, double ratio);
CASpringAnimation *defi_spring(NSString *key, Spring spring);

/// Layers are committed off the main thread, whose run loop may commit the tree again: an animation without an explicit
/// start would start over then, and windows would jump back. `at` 0 is now.
void defi_start(CAAnimation *animation, CALayer *layer, NSString *key, double at);
void defi_commit(void);
void defi_quiet(void);

/// Launch velocities, each a fraction of its travel per second.
typedef struct { double position, size; } Launch;
Launch defi_move(CALayer *layer, CGRect from, CGRect to, CGPoint velocity, CGSize sizeVelocity, Spring spring, double at);
/// Springs over what is left on top of the motions under way, which keep their velocity; `shift` points follow at once.
void defi_retarget(CALayer *layer, CGRect to, double shift);
/// Finishes the motion `layer` had across a gesture's axis.
void defi_drift(CALayer *layer, CGPoint offset, CGPoint velocity);
void defi_glide(CALayer *layer, CGRect from, CGRect to, double duration, CAMediaTimingFunctionName timing);
void defi_fade(CALayer *layer, NSString *key, double from, double to, double duration, CAMediaTimingFunctionName timing, double at);
void defi_open(CALayer *layer, double at);
void defi_drop_position(CALayer *layer, BOOL keepsDrift);

OverlayCard *defi_card(void);
BOOL defi_part_frame(OverlayCard *card, Part part, CGSize size, CGRect *out);
/// Places every part for a window of `size`, or moves it there.
void defi_place_parts(OverlayCard *card, CGSize size);
void defi_move_parts(OverlayCard *card, CGSize from, CGSize to, CGSize velocity, Spring spring, double at);
/// Returns 1 when the card shows a picture, 2 when it shows the app's icon for want of one.
int defi_style(OverlayCard *card, OverlayProxy *window, BOOL selected, float dimFrom, BOOL leaves, WindowPicture *picture);
void defi_show_picture(WindowPicture *picture, CALayer *content, double dissolve);
/// The fill beyond the picture `content` shows, in a frame of `size`: NULL when nothing of it would show.
CGColorRef defi_edge_fill(WindowPicture *picture, const CGSize *drawn, CGSize size);
BOOL defi_drawn_size(CALayer *content, CGSize *out);
BOOL defi_picture_overflows(WindowPicture *picture, CGSize from, CGSize to);
/// The border's colour, opaque, or the system accent.
CGColorRef defi_accent(void) CF_RETURNS_RETAINED;
CGColorRef defi_srgb(uint32_t argb, double alpha) CF_RETURNS_RETAINED;

static const float RESTING_SHADOW = 0.67f;
static const double DIM_FADE = 0.15;
