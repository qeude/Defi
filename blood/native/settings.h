// Shared by the files of the Settings window. Blood sends each page as data; these files only draw it.
#import "chrome.h"

/// Of the event taps.
void defi_input_mode(uint64_t mode, uint64_t on);

/// Tells Blood what a control did.
void defi_settings_send(NSArray<NSString *> *fields);
void defi_settings_edit(NSString *edit, NSString *subject, NSString *value);

NSString *defi_text_of(NSDictionary *data, NSString *key);
double defi_number_of(NSDictionary *data, NSString *key);
NSColor *defi_color_named(NSString *name);
/// From `#AARRGGBB`.
NSColor *defi_color_hex(NSString *text);
NSColor *defi_rgb(uint32_t hex, CGFloat alpha);
NSImage *defi_symbol(NSString *name, CGFloat size, NSFontWeight weight);
BOOL defi_still(void);
BOOL defi_dark(NSView *view);

/// Text that knows its height at a width, and measures one line only once.
@interface DefiText : NSTextField
+ (instancetype)size:(CGFloat)size weight:(NSFontWeight)weight color:(NSColor *)color;
@property (nonatomic, copy) NSString *text;
- (CGSize)within:(CGFloat)width;
/// Puts its letters at `x`; the cell pads both sides.
- (void)put:(CGFloat)x y:(CGFloat)y size:(CGSize)size;
@end

/// The colored square in front of a card's or a page's title.
@interface DefiBadge : NSView
- (void)symbol:(NSString *)symbol color:(NSColor *)color;
@end

/// A part of a page. It keeps its views from one push to the next.
@interface DefiPart : DefiFlipped
@property (nonatomic, copy) NSDictionary *data;
/// Draws `data`.
- (void)show;
/// Lays out at this width and gives the height.
- (CGFloat)fit:(CGFloat)width;
/// What the user just did stays shown until Blood answers.
- (void)touch;
@end

/// Fills its card from side to side, on Defi's wallpaper.
@interface DefiPreview : DefiPart
@end
/// A custom row by its style, or nil.
DefiPart *defi_settings_preview(NSString *style);
/// Singles out one preset, or none with -1.
@protocol DefiHolds
- (void)hold:(NSInteger)index;
@end
@protocol DefiPlays
- (void)play:(NSString *)demo;
@end

@class DefiControl;
/// Controls side by side.
@interface DefiStrip : NSObject {
 @public
  NSArray<DefiControl *> *items;
  CGFloat gap;
}
- (void)take:(NSArray<NSDictionary *> *)data in:(NSView *)parent named:(NSString *)title help:(NSString *)help;
- (CGFloat)width:(CGFloat)room;
/// From `x`, centered on `middle`; one that stretches takes what the others leave of `width`.
- (void)put:(CGFloat)x middle:(CGFloat)middle width:(CGFloat)width;
@end

/// A button that looks like nothing: its picture or text.
@interface DefiPlain : DefiButton
+ (instancetype)symbol:(NSString *)symbol size:(CGFloat)size color:(NSColor *)color press:(dispatch_block_t)press;
@end

/// The cards of a page, in their scroll view.
@interface DefiCards : NSScrollView
/// Eases rows that come and go.
@property BOOL eases;
- (void)take:(NSArray<NSDictionary *> *)cards;
- (void)reveal:(NSString *)anchor top:(BOOL)top;
@end

void defi_popover(NSView *content, NSView *from, NSRectEdge edge);
void defi_close_popover(void);

/// A shortcut recorder took what was pressed, or not.
void defi_settings_recorded(BOOL taken, BOOL kept);
void defi_settings_stop_recording(void);
