# The Blood implementation

Defi's daemon and CLI are written in [Blood](https://github.com/anomalyco/blood),
under `blood/`, with Objective-C in `blood/native` for what macOS only offers
through its own frameworks. `script/build_and_run.sh` builds them. The Swift
implementation in `Sources/` stays as the reference: `DEFI_IMPLEMENTATION=swift`
builds it, and `blood/parity.sh` compares both engines on random cases. A change
of behavior goes into both until the Swift one is removed.

Blood is a pre-release compiler. `script/blood.sh` pins one version by checksum,
and a new version needs a full test, parity, and glitch run before it is taken.

## Shape

- One thread, started in `programs/daemon.blood`, owns the whole state. The main
  thread runs AppKit, event taps, and the overlay, as in
  [runtime isolation](./runtime-isolation.md).
- `Daemon` never calls macOS. It receives events and readings, and pushes values
  of type `Order`. `Brain` carries them out. `sim.blood` carries them out on a
  simulated desktop, with a clock only the test moves. A test there reaches every
  decision of the daemon, so start there for any bug that is not a drawing.
- Each `pub shareable extern service` names the C functions of one native file.
  The compiler checks neither the names nor the argument types against the
  Objective-C side: change both together.
- `native/` keeps no policy. A decision worth a test belongs in Blood.

## Traps

- A Blood thread has no autorelease pool. `Brain.run` calls `Mac.drain` at each turn;
  without it, every Objective-C object a call returns stays until Defi quits.
- WindowServer can take 20 ms to answer while an app opens a window, and that window
  must be held within a frame. The brain asks it through `Brain.ask`, which still
  hears about opening windows meanwhile.
- WindowServer's window list must not be read while the main thread has an
  uncommitted screen change: SkyLight then blocks both threads for half a second
  (see [runtime isolation](./runtime-isolation.md)). Read it only through
  `defi_window_list` and `defi_window_rows`. A read waits for the current turn of the
  main run loop, and a turn waits for the read under way: a main thread that wakes
  during a read stalls the same way. Two run loop observers mark the turn. Its `Exit`
  does not end it, because AppKit leaves and enters the loop again with changes still
  pending.
- An app may still list a window after macOS said it was destroyed, and
  WindowServer shows its surface for about 0.3 s more. `Desktop.dead` holds such a
  window until a look has dropped it. Clearing it at the first reading let a second
  reading of the same app bring the window back.
- During the slide between two Spaces, WindowServer captures only the part of a
  window that shows. `defi_image_is_cut` refuses such a picture.
- `script/strings.sh` reads texts from the Swift sources. A text that exists only in
  Blood must be added to `Support/Localizable.xcstrings` by hand.
- `DesktopE2ETests` test the Swift platform layer in process. On the real desktop,
  the Blood daemon is covered by `script/glitch.sh`.
