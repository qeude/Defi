// Shared by the small surfaces: menu bar, panels, onboarding, updater.
#import "mac.h"
#import <QuartzCore/QuartzCore.h>

/// The user's language for one of the English texts of `Localizable.xcstrings`.
NSString *defi_say(NSString *key);
/// The same, with each `%@` or `%lld` filled in order.
NSString *defi_say_with(NSString *key, NSArray<NSString *> *arguments);
NSArray<NSString *> *defi_fields(NSString *row);
NSArray<NSString *> *defi_rows(NSString *text);
BOOL defi_runs_from_app(void);

/// The screen of a display, or the main one; none without the main one for `exact`.
NSScreen *defi_screen(uint64_t display, BOOL exact);
CGRect defi_centered(CGSize size, CGRect area);
BOOL defi_animates(uint64_t wanted);
/// From what shows when `from` is negative. A `seconds` of 0 sets it at once.
void defi_fade_to(CALayer *layer, float from, float to, double seconds, CAMediaTimingFunctionName timing, double lead, NSScreen *screen);
void defi_after(double seconds, dispatch_block_t work);
/// For work that waits for the user: from the main queue, it would hold everything else queued there.
void defi_modal(dispatch_block_t work);

/// Floats over everything, on every Space, and never takes focus by appearing.
@interface DefiPanel : NSPanel
- (instancetype)initWithTitle:(NSString *)title label:(NSString *)label style:(NSWindowStyleMask)style;
@property BOOL allowsKey;
@end

/// The surface of Defi's floating panels: solid at the top, fading into glass.
@interface DefiSurface : NSView
/// `fade` is how many heights the fade spans: a short panel keeps a taller panel's fade, cut off.
- (instancetype)initWithContent:(NSView *)content radius:(CGFloat)radius fade:(CGFloat)fade;
@end

/// Counts from the top, like the frames Blood sends.
@interface DefiFlipped : NSView
@end

/// Presses at the first click, while another app is active.
@interface DefiButton : NSButton
+ (instancetype)title:(NSString *)title press:(dispatch_block_t)press;
@end

NSTextField *defi_label(NSString *text, NSFont *font, NSColor *color);
NSFont *defi_system_font(CGFloat size, NSFontWeight weight);
/// A shortcut label, its sides as small gray letters.
NSAttributedString *defi_key_label(NSString *label, CGFloat size, NSFontWeight weight);
NSString *defi_spoken_key_label(NSString *label);
NSImageView *defi_app_picture(CGFloat side);
NSButton *defi_capsule(NSString *title, NSString *symbol, BOOL prominent, dispatch_block_t press);
NSStackView *defi_column(NSArray<NSView *> *views, NSLayoutAttribute alignment, CGFloat spacing);
void defi_widen(NSView *view, CGFloat width);
/// Defi's columns as light rising from the bottom, as on the landing page.
NSView *defi_columns_light(CGFloat width, CGFloat height, BOOL rises);
NSArray<NSImage *> *defi_bar_images(uint64_t item, uint64_t frames, const double *numbers, NSArray<NSString *> *texts);
void defi_visit(NSString *url);

// Given by the overlay; `chrome.m` stands in for them while it is not linked.
id defi_app_icon(pid_t pid, BOOL load);
id defi_picture(uint64_t window);
extern NSNotificationName const DefiPicturesArrived;
BOOL defi_capture_allowed(void);
BOOL defi_overlay_moving(void);
void defi_overlay_when_still(dispatch_block_t work);
void defi_motion_span(const char *kind, double seconds, double lead);
CAFrameRateRange defi_frame_rates(double rate);
