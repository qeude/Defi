// Shared by the Overview's panels (overview.m) and by what they draw (overview_layers.m). Main thread only.
// Frames are in the panel's points, y down, unless a comment says otherwise.
#import "mac.h"
#import <QuartzCore/QuartzCore.h>

#pragma mark Given by the captures and the borders

/// Calls `ready` on the main thread: at once with the picture kept of the window, then with a newer one when it comes.
/// NULL without a picture or a permission. `target` is the size it shows at, in points; zero only keeps a picture ready.
void defi_capture_picture(uint32_t window, CGSize target, void (^ready)(CGImageRef image));
/// The picture kept of a window, a CGImage or an IOSurface, and the blurred band kept with it for a card of that size.
id defi_kept_picture(uint32_t window, id *blur, CGSize *card);
/// Keeps the band as long as the picture it was made of.
void defi_keep_blur(uint32_t window, id contents, id blur, CGSize card);
/// Rows of windows to take: number, process, app, frame, how far from view; then the displays. `defi_capture_picture` gives them.
void defi_capture_overview(const uint8_t *text, size_t count, const uint8_t *displays, size_t displayCount, uint32_t landing);
/// The picture of a display's desktop, or nil.
id defi_background(uint32_t display);
extern NSNotificationName const DefiPicturesArrived;
/// Pictures are not taken while something moves.
typedef enum { MOVES_STRIP, MOVES_ZOOM, MOVES_OVERVIEW } Moves;
void defi_overlay_set_moving(BOOL moving, uint32_t display, Moves what);
BOOL defi_overlay_strip_moves(uint32_t display);
void defi_overlay_when_still(dispatch_block_t work);
void defi_motion_span(const char *kind, double seconds, double lead);
CGImageRef defi_placeholder_card(NSString *bundle, NSString *title, CGSize size, CGFloat scale, uint32_t accent, uint32_t window, BOOL selected);
void defi_tab_rail_draw(CALayer *rail, NSArray *icons, NSArray<NSValue *> *places, NSUInteger selected, BOOL focused, NSInteger hovered);

#pragma mark What the brain told

typedef struct {
  double radius, width;
  uint32_t active, floating, inactive;
  float dim;
  BOOL animates, searchBar, previews, bordered, outside;
} OverviewStyle;

@interface OverviewWindow : NSObject {
 @public
  pid_t pid;
  NSString *app, *title;
  BOOL floating;
}
- (NSString *)label;
- (BOOL)floats;
@end

/// The last picture of a window. A layer shows either a CGImage or an IOSurface.
@interface OverviewPicture : NSObject {
 @public
  id contents;
  /// Of the picture before until its own is there.
  id blur;
  BOOL asked;
  /// The card a band of an earlier opening was made for, else zero.
  CGSize reused;
  /// In pixels.
  CGSize size;
}
@end

/// What every panel shows.
@interface OverviewShown : NSObject {
 @public
  OverviewStyle style;
  NSDictionary<NSNumber *, OverviewWindow *> *windows;
  NSMutableDictionary<NSNumber *, OverviewPicture *> *pictures;
  uint32_t selectedDisplay;
  uint64_t selected, carried;
  CGSize carriedSize;
  NSString *query;
  NSUInteger matches;
  NSSet<NSNumber *> *dimmed;
}
- (BOOL)moves;
- (NSImage *)iconOf:(OverviewWindow *)window;
@end
extern OverviewShown *overviewShown;

@interface OverviewCard : NSObject {
 @public
  uint64_t window;
  /// `t` tiled, `p` pinned, `f` floating.
  unichar kind;
  NSInteger column;
  /// At rest, then where a change of places started, then now.
  CGRect rest, from, now;
  BOOL fullscreen;
  NSArray<NSNumber *> *tabs;
}
@end

@interface OverviewStrip : NSObject {
 @public
  NSString *label;
  CGRect rest, restShown, from, fromShown, now, shown;
  double width;
  NSArray<OverviewCard *> *cards;
  NSUInteger before, after;
  /// Near enough to the view to draw.
  BOOL near;
}
@end

@interface OverviewBoard : NSObject {
 @public
  uint32_t display;
  CGRect area;
  double zoom, start;
  NSInteger active;
  uint64_t overlay;
  NSArray<OverviewStrip *> *strips;
}
+ (OverviewBoard *)read:(NSString *)text;
- (OverviewCard *)card:(uint64_t)window;
@end

typedef struct { double from, to, speed; } OverviewAxis;

/// How a display's view moves; `strips` follows the board's.
@interface OverviewMotion : NSObject {
 @public
  double zoom, start, stiffness, damping;
  BOOL morphs;
  OverviewAxis row, pan;
  NSMutableData *strips;
}
@end

/// Puts every card where it is at `time`. NO once nothing moves by itself.
BOOL overviewPlace(OverviewBoard *board, OverviewMotion *motion, double time);

#pragma mark Drawing

extern const double OVERVIEW_FADE, OVERVIEW_DISSOLVE;
CAFrameRateRange overviewRates(void);
void overviewQuietly(dispatch_block_t work);
void overviewAnimate(CAAnimation *animation, CALayer *layer, NSString *key, double seconds, CAMediaTimingFunction *timing);
CABasicAnimation *overviewFade(CALayer *layer, float to);
CAMediaTimingFunction *overviewEase(void);
CGRect overviewCrop(CGSize picture, CGSize card);
/// Draws in a bitmap of `size` points, y down.
CGImageRef overviewBitmap(CGSize size, double scale, void (^draw)(void)) CF_RETURNS_RETAINED;
/// Makes the blurred band of a picture off the main thread, unless it has one.
/// `DefiOverviewBlurs` tells when all those asked for are there.
void overviewBlur(OverviewPicture *picture, uint32_t window, CGSize card, dispatch_block_t done);

/// The cards of one display: a retained tree Core Animation composites; a refresh only moves layers.
@interface OverviewCanvas : NSObject {
 @public
  CALayer *root;
  double scale;
  CGRect bounds;
  /// How wide the part of the display its windows are laid out in is.
  double laid;
  id desktop;
  /// Drawn by a zoom above.
  NSSet<NSNumber *> *lifted;
  /// The dragged card's centre, when it is over this display.
  CGPoint pointer;
  BOOL holds;
  /// Where a drop would land: kind, workspace, column, row.
  double hint[4];
}
- (void)showDesktop:(id)picture fades:(BOOL)fades;
/// Draws `board` where `overviewPlace` put it. `rebuilt`: its cards, the windows or the look changed.
- (void)draw:(OverviewBoard *)board rebuilt:(BOOL)rebuilt;
- (void)arrived:(uint64_t)window;
- (void)forget;
/// A still copy of a window's card.
- (CALayer *)copyOf:(uint64_t)window;
/// The tab icons drawn: the card's window, the tab's window, the place.
- (NSArray<NSArray *> *)tabs;
- (CGRect)badge:(OverviewStrip *)strip leading:(BOOL)leading;
@end

/// The zoom's critically damped spring: its start speed never makes it overshoot.
typedef struct { double stiffness, speed, seconds, nearly; } OverviewSpring;
OverviewSpring overviewSpring(double velocity, double left, double stiffness);
CASpringAnimation *overviewSprung(OverviewSpring spring, NSString *key);

@interface OverviewZoomed : NSObject {
 @public
  uint64_t window;
  CALayer *layer, *shade, *cover, *marks;
  CGRect card, native;
  /// The desktop dims it.
  BOOL dimmed;
  /// It has no picture; it has one as sharp as the window.
  BOOL bare, sharp;
}
@end

/// The windows of a display between the desktop and their cards: Core Animation moves textures it already has.
@interface OverviewZoom : NSObject {
 @public
  CALayer *root;
  NSMutableArray<OverviewZoomed *> *items;
  /// The frames its windows had, in global points.
  NSDictionary<NSNumber *, NSValue *> *natives;
  /// An empty workspace zooms its wallpaper to the whole screen.
  BOOL square;
  BOOL carried;
}
/// `lands` holds where the brain puts each window, in global points; nil reads where they are. Nil when they cannot be zoomed.
+ (OverviewZoom *)of:(OverviewStrip *)strip canvas:(OverviewCanvas *)canvas origin:(CGPoint)origin focus:(uint64_t)focus
               lands:(NSDictionary<NSNumber *, NSValue *> *)lands moving:(NSSet<NSNumber *> *)moving parks:(BOOL)parks;
- (NSSet<NSNumber *> *)windows;
/// Lays the cards over the pictures the open Overview does not show.
- (void)cover:(OverviewCanvas *)canvas at:(double)progress;
- (void)hold:(double)progress;
- (void)start:(NSDictionary<NSNumber *, NSValue *> *)frames at:(double)progress;
- (NSDictionary<NSNumber *, NSValue *> *)frames;
- (void)run:(BOOL)opening lead:(double)lead spring:(OverviewSpring)spring;
- (void)focus:(uint64_t)window;
- (void)dim:(BOOL)animated;
/// The stand-ins leave for their cards; returns the windows that stay.
- (NSSet<NSNumber *> *)settle;
- (BOOL)canCarry:(OverviewBoard *)board;
- (void)carry:(OverviewBoard *)board;
- (void)follow:(OverviewBoard *)board;
- (BOOL)landsAsIs;
@end
/// Where WindowServer has windows, in global points.
NSDictionary<NSNumber *, NSValue *> *overviewFramesOf(NSArray<NSNumber *> *windows);
