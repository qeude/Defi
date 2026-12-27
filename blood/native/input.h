// Shared by keys.m, swipes.m and cursor.m: the taps' state, which `input.blood` steps.
#import "mac.h"

/// `Tapped`, `Contact` and `Contacts` in Blood.
typedef struct {
  uint64_t kind;
  double at, clock, now;
  uint64_t flags, code, repeats, source, target, window;
  double x, y;
  int64_t phase, momentum;
  double dx, dy;
  int64_t line_x, line_y;
  uint64_t touch, secure, captured, text[4];
} Tapped;
typedef struct { int64_t id; double x, y; } Contact;
typedef struct { uint64_t count; Contact at[12]; } Contacts;
_Static_assert(sizeof(Tapped) == 200 && sizeof(Contacts) == 296, "as input_tests.blood checks");

/// What one event meant, ten numbers a row: see `Heard.row`.
typedef double Told[24][10];
static const size_t TOLD = 240;
/// In what a step returns: the app must not get the event.
static const uint64_t TAKEN = 0x10000;

uint64_t defi_taps_touched(void *taps, const Contacts *now, const Tapped *event, double aspect, uint64_t announced, double *out, size_t room);
uint64_t defi_taps_announced(const void *taps);
uint64_t defi_taps_waited(void *taps, uint64_t what, uint64_t step, double now, double *out, size_t room);
void defi_taps_trackpad(void *taps, uint64_t natural, uint64_t across, uint64_t down, uint64_t overview);

/// Steps the state under its lock, then acts on what it says. `step` returns the count of rows it filled in.
uint64_t defi_step(uint64_t (^step)(void *taps, double *out));
/// Runs on the thread of the taps.
void defi_on_taps(dispatch_block_t work);
double defi_event_seconds(CGEventRef event);
BOOL defi_in_overview(void);
/// The latest input, and the latest motion.
void defi_latest_input(double *input, double *moved);
BOOL defi_left_is_down(void);

/// The touches of a gesture event; the thread of the taps.
void defi_touches(CGEventRef event);
/// A row about the trackpad; whether the brain must not hear of it.
BOOL defi_swiped(const double *row);
/// The fingers the strip and the Overview take, 0 for none, and whether a pinch zooms the open Overview.
void defi_swipes_setup(uint64_t strip, uint64_t overview, BOOL pinch);
