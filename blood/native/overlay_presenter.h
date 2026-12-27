// One presenter for each display: it draws that display's motions and lands them. Only the overlay's queue touches it.
#import "overlay_cards.h"

typedef NSMutableDictionary<NSNumber *, NSValue *> Frames;
typedef NSDictionary<NSNumber *, NSValue *> FrozenFrames;

/// What Blood planned for one display.
@interface OverlayMotion : NSObject {
 @public
  uint32_t display;
  NSArray<OverlayProxy *> *windows;
  /// The layout it belongs to: a newer one may retarget it.
  uint64_t layout;
  /// Where each native window must end, and what was asked of its app.
  FrozenFrames *targets, *requested;
  uint64_t selected;
  /// The window under the pointer, or 0.
  uint64_t carried;
  NSSet<NSNumber *> *managed, *hidden, *borders;
  /// Windows off screen are drawn too: the pointer or the fingers bring them in.
  BOOL whole;
  /// Drawn still, waiting for the layout of a window that opens.
  BOOL holds;
  /// The pointer or the fingers hold it: its transaction stays open for the caller, and nothing lands.
  BOOL held;
  /// A change of the layout itself: a spring without overshoot, so the gaps between columns never breathe.
  BOOL transform;
}
@end

typedef enum { DRAG_NONE, DRAG_CARRY, DRAG_STRETCH, DRAG_HOST, DRAG_DROP, DRAG_PAN } Drag;

/// The slide of a card, so a retarget keeps its position and its velocity.
@interface OverlaySlide : NSObject {
 @public
  CGRect from, to;
  double start;
  Launch launch;
}
@end

@class OverlayLanding;

@interface OverlayPresenter : NSObject {
 @public
  uint32_t display;
  /// The overlay's surface, once the main thread made it.
  OverlayRoot *root;
  CALayer *backing, *backdrop, *warmth;
  double warmUntil;
  BOOL cooling;
  CGRect area;
  NSMutableDictionary<NSNumber *, OverlayCard *> *cards;
  NSMutableDictionary<NSNumber *, OverlaySlide *> *slides;
  BOOL presenting;
  /// Changes with every motion, landing and end: what was scheduled for an older one does nothing.
  _Atomic uint64_t token;
  uint64_t layout;
  Spring spring;
  uint64_t selected;
  FrozenFrames *targets, *requested;

  Drag drag;
  uint64_t dragged;
  /// Where the held window goes back, where its drop would put it, and the mark shown for that drop.
  CGRect ownSlot, previewSlot, previewHint;
  CALayer *placeholder, *rejection;
  /// The velocity of a gesture just released, in layer space: the next motion starts from the drawn strip at that speed.
  BOOL releasesPan;
  CGPoint panVelocity;
  /// One window of the gesture and where it rests: how far the fingers drew the stack, and what brings it back.
  CALayer *panCard;
  CGPoint panRest, panReturn;

  double holdUntil, holdStart;
  /// Landed under a hold: it lifts when the hold ends.
  BOOL landsAfterHold;
  /// New windows off the overlay until their app draws them at their slot's size, with the size each had.
  Frames *openings;
  /// New windows whose opening another motion cut short, off the overlay until they have a picture.
  NSMutableSet<NSNumber *> *unopened;
  /// Resized windows that wait for their redrawn picture, those shown by an icon, by an old picture, by a reduced one.
  NSMutableSet<NSNumber *> *resizing, *veiled, *refreshing, *standIns;
  BOOL resizedInView;
  double startedAt;
  /// Outgoing windows not yet seen off screen: a quick next motion still waits for them.
  NSMutableSet<NSNumber *> *unsettled;
  /// Windows this motion takes out of view, and those that end in view.
  NSSet<NSNumber *> *departing, *remaining;
  /// Windows Defi managed while on screen: one gone from the layout closed, and is never drawn as a still.
  NSSet<NSNumber *> *known;
  BOOL still;
  FrozenFrames *landedNative;
  NSSet<NSNumber *> *hiddenBorders;
  uint64_t borderRestore;
  NSArray<WindowNote *> *landedNotes, *stills;
  NSMutableArray<CALayer *> *closing, *pinCovers;
}
+ (OverlayPresenter *)on:(uint32_t)display;
+ (NSArray<OverlayPresenter *> *)all;
- (BOOL)begin:(OverlayMotion *)m;
- (void)land:(uint64_t)motion timedOut:(BOOL)timedOut;
- (void)cancel:(const char *)reason;
- (void)warm;
- (void)reveal:(NSSet<NSNumber *> *)opened;
- (void)retire;
- (void)hold:(OverlayMotion *)m opening:(uint64_t)opening since:(double)since;
- (void)releaseHold;
- (void)extendHold:(double)seconds;
- (BOOL)coversScreen;
- (BOOL)isHolding;
- (BOOL)isRetargetedBy:(FrozenFrames *)assigned layout:(uint64_t)newer;
- (void)fade;
- (void)velocityOf:(NSNumber *)window at:(double)at position:(CGPoint *)position size:(CGSize *)size;
- (void)slide:(NSNumber *)window from:(CGRect)from to:(CGRect)to at:(double)at launch:(Launch)launch;
- (BOOL)seen:(CGRect)frame;
- (CGRect)local:(CGRect)frame;
@end

/// How far a pinned column lets the strip follow its inner edge, as `PinReach` in Blood.
typedef struct { BOOL pinned, left; double maximum, before, after; } Reach;
/// A scroll gesture: the strip rests in `bounds`, and meets a rubber band past them.
typedef struct { uint64_t id; BOOL vertical; double scale, low, high, dimension, stiffness; } Swipe;

@interface OverlayPresenter (Drag)
- (void)showSlotFollowing:(double)shift;
- (void)removePlaceholder;
- (void)removeRejection;
- (void)releaseTrack;
/// The pointer moves a window, or one of its edges between two widths.
- (void)carry:(OverlayMotion *)m stretches:(BOOL)stretches low:(double)low high:(double)high reach:(Reach)reach haptics:(BOOL)haptics slot:(CGRect)slot grab:(const CGPoint *)grab;
- (BOOL)host:(OverlayMotion *)m;
- (BOOL)isCarrying;
/// Every other window where the drop would lay it, on the overlay only.
- (void)preview:(FrozenFrames *)frames held:(uint64_t)held rejected:(CGRect)rejected hint:(CGRect)hint scrolled:(NSSet<NSNumber *> *)scrolled by:(double)shift;
- (void)endDrag;
- (BOOL)release:(uint64_t)window to:(CGRect)target;
- (void)landDropAfter:(uint64_t)window reaches:(CGRect)target;
/// How far from rest the strip is drawn as the fingers take it; NO when the overlay cannot draw it.
- (BOOL)pan:(OverlayMotion *)m strip:(NSSet<NSNumber *> *)strip swipe:(Swipe)swipe shift:(double *)shift;
- (void)endPan:(double)velocity vertical:(BOOL)vertical;
@end

/// A motion moved the layers the pointer or the fingers hold: the next refresh places them again.
void defi_track_redraw(void);
/// Runs on the overlay's queue after `delay`, unless the presenter moved on from `motion`.
void defi_overlay_later(OverlayPresenter *p, uint64_t motion, double delay, dispatch_block_t work);
/// Reads native frames on the main thread: elsewhere, SkyLight waits for the main thread's pending commit while holding
/// the lock that commit needs, stalling both for half a second.
void defi_overlay_frames(NSArray<NSNumber *> *ids, void (^then)(FrozenFrames *frames));
/// One window taken now, away from the presenter's queue, even while moving.
void defi_capture_soon(OverlayProxy *window);
double defi_seen_area(CGRect frame, CGRect area);
/// From the viewport along the strip: 0 in view, far for a sliver or another row.
double defi_strip_distance(CGRect frame, CGRect area);

BOOL defi_landed(FrozenFrames *native, FrozenFrames *targets);
BOOL defi_positioned(FrozenFrames *native, FrozenFrames *targets, FrozenFrames *starts);
