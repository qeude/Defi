import DefiModel
import Testing

@testable import DefiMacOS

struct TabIndicatorLabelTests {
  @Test func focusedSwitchShowsAndDismissesOnMatchingGeneration() {
    var state = TabLabelState()
    let tab1 = WindowID(rawValue: 1)
    let tab2 = WindowID(rawValue: 2)

    let first = state.placementsUpdated(
      visibleFocusedWindowIDs: [tab1],
      switchedFocusedWindowID: tab1,
      isHovered: false)
    #expect(first == .showSwitch(tab1, generation: 1))

    let second = state.placementsUpdated(
      visibleFocusedWindowIDs: [tab2],
      switchedFocusedWindowID: tab2,
      isHovered: false)
    #expect(second == .showSwitch(tab2, generation: 2))

    let staleDismiss = state.dismissTimerFired(generation: 1)
    #expect(staleDismiss == .none)
    #expect(state.source == .tabSwitch(tab2))

    let currentDismiss = state.dismissTimerFired(generation: 2)
    #expect(currentDismiss == .hide(animated: true))
    #expect(state.source == nil)
  }

  @Test func pointerHoverTakesOverAndDoesNotResurrectSwitchLabel() {
    var state = TabLabelState()
    let tab1 = WindowID(rawValue: 1)
    let tab2 = WindowID(rawValue: 2)

    let show = state.placementsUpdated(
      visibleFocusedWindowIDs: [tab1],
      switchedFocusedWindowID: tab1,
      isHovered: false)
    #expect(show == .showSwitch(tab1, generation: 1))

    let entered = state.hoverChanged(isHovering: true)
    #expect(entered)
    #expect(state.source == .hover)
    let staleDismiss = state.dismissTimerFired(generation: 1)
    #expect(staleDismiss == .none)

    // Clicking a tab while hovered keeps hover ownership.
    let whileHovered = state.placementsUpdated(
      visibleFocusedWindowIDs: [tab2],
      switchedFocusedWindowID: tab2,
      isHovered: true)
    #expect(whileHovered == .none)
    #expect(state.source == .hover)

    let exited = state.hoverChanged(isHovering: false)
    #expect(exited)
    #expect(state.source == nil)
    let redundantExit = state.hoverChanged(isHovering: false)
    #expect(!redundantExit)
  }

  @Test func switchLabelTracksUpdatesAndHidesWhenUnfocusedOrHidden() {
    var state = TabLabelState()
    let tab1 = WindowID(rawValue: 1)
    let other = WindowID(rawValue: 9)

    let show = state.placementsUpdated(
      visibleFocusedWindowIDs: [tab1],
      switchedFocusedWindowID: tab1,
      isHovered: false)
    #expect(show == .showSwitch(tab1, generation: 1))

    let update = state.placementsUpdated(
      visibleFocusedWindowIDs: [tab1],
      switchedFocusedWindowID: nil,
      isHovered: false)
    #expect(update == .updateSwitch(tab1))
    #expect(state.generation == 1)

    let unfocused = state.placementsUpdated(
      visibleFocusedWindowIDs: [other],
      switchedFocusedWindowID: nil,
      isHovered: false)
    #expect(unfocused == .hide(animated: false))
    #expect(state.source == nil)
  }
}
