// Shared by borders.m, tabs.m and placeholders.m; what the rest of the shim calls is in the first half.
#import "mac.h"
#import <QuartzCore/QuartzCore.h>

/// A window moved or changed size: its ring follows.
void defi_borders_follow(uint32_t window);
/// Defi moved a window from `from` to `to`; `readBack` when its app confirmed the place.
void defi_borders_wrote(uint32_t window, CGPoint from, CGPoint to, BOOL readBack);
/// A left press, drag or release anywhere. Main thread.
void defi_borders_press(NSEventType type);
/// A window's element is gone: its ring goes before macOS's closing animation.
void defi_borders_closing(uint32_t window);
/// A window animation starts, which may take one into the Dock.
void defi_borders_animates(void);
/// The corner radius the rings use for a window. Any thread.
double defi_corner_radius(uint32_t window);
/// While a display's overlay draws `windows`, their rings, dims and rails here are hidden; an empty set ends that.
/// The two flags also end it: `departed` windows left view and stay hidden until the plan drops or moves them,
/// `landed` ones show again.
void defi_borders_hide(uint32_t display, NSSet<NSNumber *> *windows, BOOL departed, BOOL landed);
/// Answers, on the main thread, whether the focused window's ring and the dims of `windows` are on screen.
void defi_borders_when_shown(uint32_t ring, NSSet<NSNumber *> *windows, void (^answer)(BOOL shown));
/// The card of a native fullscreen window at full resolution, +0. Any thread.
CGImageRef defi_placeholder_card(NSString *bundle, NSString *title, CGSize size, CGFloat scale, uint32_t accent, uint32_t window, BOOL selected);
/// The same card on two layers, without a bitmap of the whole slot: `badge` is a sublayer of `card`, whose bounds are set.
BOOL defi_placeholder_dress(CALayer *card, CALayer *badge, NSString *bundle, NSString *title, CGFloat scale, uint32_t accent, uint32_t window, BOOL selected);
/// Defi's surfaces the pointer looks through: rings, dims, edge lines, cards. Main thread.
void defi_add_ring_surfaces(NSMutableIndexSet *windows);
void defi_add_card_surfaces(NSMutableIndexSet *windows);

/// Draws a tab rail filling `rail`'s bounds; `icons` holds a CGImage or NSNull for each tab, at `places` when the rail
/// does not stand beside a column. Any thread, inside the caller's transaction.
void defi_tab_rail_draw(CALayer *rail, NSArray *icons, NSArray<NSValue *> *places, NSUInteger selected, BOOL focused, NSInteger hovered);
/// The rail beside a window `height` tall, from the window's bottom-left corner.
CGRect defi_tab_rail_frame(NSUInteger tabs, double height);

// Between the three files.
NSPanel *defi_ring_panel(NSPanel *panel, NSWindowLevel level, NSWindowSharingType sharing, NSWindowCollectionBehavior behavior);
void defi_ring_clear_event_shape(NSPanel *panel);
CGRect defi_ring_flipped(CGRect frame);
CGColorRef defi_ring_color(uint32_t argb, CGFloat alpha) CF_RETURNS_RETAINED;
void defi_ring_quietly(dispatch_block_t work);
/// Animations are off, in the config or for the whole Mac.
BOOL defi_ring_skips_fades(void);
void defi_tabs_hide(uint32_t display, NSSet<NSNumber *> *windows);
