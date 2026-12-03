import SwitcherCore
import SwitcherFakes
import Testing

@Test func sessionStartsIdle() {
    #expect(SwitcherSession().state == .idle)
}

@Test(arguments: [false, true])
func emptySnapshotLeavesSessionIdle(backwards: Bool) {
    var session = SwitcherSession()

    #expect(session.handle(.open(items: [], backwards: backwards)).isEmpty)
    #expect(session.state == .idle)
}

@Test(arguments: [false, true])
func singleWindowStartsSelected(backwards: Bool) {
    let items = [SampleWindow.make(id: "only")]
    var session = SwitcherSession()

    #expect(session.handle(.open(items: items, backwards: backwards)).isEmpty)
    #expect(session.state == .pending)
    #expect(session.handle(.showDelayElapsed) == [.showPanel(items: items, selectedIndex: 0)])
    #expect(session.state == .showing)
}

@Test(arguments: [2, 3])
func forwardOpenSelectsPreviousWindow(count: Int) {
    let items = (1...count).map { SampleWindow.make(id: "window-\($0)") }
    var session = SwitcherSession()

    #expect(session.handle(.open(items: items)).isEmpty)
    #expect(session.state == .pending)
    #expect(session.handle(.showDelayElapsed) == [.showPanel(items: items, selectedIndex: 1)])
    #expect(session.state == .showing)
}

@Test func backwardOpenSelectsLastWindow() {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second"), SampleWindow.make(id: "third")]
    var session = SwitcherSession()

    #expect(session.handle(.open(items: items, backwards: true)).isEmpty)
    #expect(session.handle(.showDelayElapsed) == [.showPanel(items: items, selectedIndex: 2)])
}

@Test func quickCommitActivatesWithoutShowingPanel() {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second")]
    var session = SwitcherSession()
    #expect(session.handle(.open(items: items)).isEmpty)

    #expect(session.handle(.commit) == [.activate(window: items[1])])
    #expect(session.state == .idle)
}

@Test(arguments: [SwitcherSession.Input.next, .previous])
func pendingNavigationWaitsForDelay(input: SwitcherSession.Input) {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second"), SampleWindow.make(id: "third")]
    var session = SwitcherSession()
    _ = session.handle(.open(items: items))

    #expect(session.handle(input).isEmpty)
    #expect(session.state == .pending)
    let expectedIndex = input == .next ? 2 : 0
    #expect(session.handle(.showDelayElapsed) == [
        .showPanel(items: items, selectedIndex: expectedIndex),
    ])
}

@Test func showingNavigationWrapsAtBothEnds() {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second"), SampleWindow.make(id: "third")]
    var session = SwitcherSession()
    _ = session.handle(.open(items: items))
    _ = session.handle(.showDelayElapsed)

    #expect(session.handle(.next) == [.updateSelection(index: 2)])
    #expect(session.handle(.next) == [.updateSelection(index: 0)])
    #expect(session.handle(.previous) == [.updateSelection(index: 2)])
    #expect(session.handle(.previous) == [.updateSelection(index: 1)])
    #expect(session.state == .showing)
}

@Test func singleWindowNavigationKeepsSelectionAtZero() {
    var session = SwitcherSession()
    _ = session.handle(.open(items: [SampleWindow.make(id: "only")]))
    _ = session.handle(.showDelayElapsed)

    #expect(session.handle(.next) == [.updateSelection(index: 0)])
    #expect(session.handle(.previous) == [.updateSelection(index: 0)])
}

@Test func showingCommitHidesPanelBeforeActivatingCurrentSelection() {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second"), SampleWindow.make(id: "third")]
    var session = SwitcherSession()
    _ = session.handle(.open(items: items))
    _ = session.handle(.showDelayElapsed)
    _ = session.handle(.next)

    #expect(session.handle(.commit) == [.hidePanel, .activate(window: items[2])])
    #expect(session.state == .idle)
}

@Test func hoverSelectsAVisibleTileForModifierCommit() {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second")]
    var session = SwitcherSession()
    #expect(session.handle(.select(index: 0)).isEmpty)
    _ = session.handle(.open(items: items))
    #expect(session.handle(.select(index: 0)).isEmpty)
    #expect(session.handle(.showDelayElapsed) == [.showPanel(items: items, selectedIndex: 1)])

    #expect(session.handle(.select(index: -1)).isEmpty)
    #expect(session.handle(.select(index: 0)) == [.updateSelection(index: 0)])
    #expect(session.handle(.select(index: 0)).isEmpty)
    #expect(session.handle(.commit) == [.hidePanel, .activate(window: items[0])])
}

@Test func clickCommitsTheClickedTileOnlyOnce() {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second")]
    var session = SwitcherSession()
    _ = session.handle(.open(items: items))
    #expect(session.handle(.click(index: 0)).isEmpty)
    _ = session.handle(.showDelayElapsed)

    #expect(session.handle(.click(index: 2)).isEmpty)
    #expect(session.handle(.click(index: 0)) == [.hidePanel, .activate(window: items[0])])
    #expect(session.state == .idle)
    #expect(session.handle(.click(index: 0)).isEmpty)
    #expect(session.handle(.commit).isEmpty)
}

@Test func pendingCancelReturnsToIdleWithoutEffects() {
    var session = SwitcherSession()
    _ = session.handle(.open(items: [SampleWindow.make(id: "only")]))
    #expect(session.state == .pending)

    #expect(session.handle(.cancel).isEmpty)
    #expect(session.state == .idle)
}

@Test func showingCancelOnlyHidesPanel() {
    var session = SwitcherSession()
    _ = session.handle(.open(items: [SampleWindow.make(id: "only")]))
    _ = session.handle(.showDelayElapsed)

    #expect(session.handle(.cancel) == [.hidePanel])
    #expect(session.state == .idle)
}

@Test(arguments: [SwitcherSession.Input.next, .previous, .showDelayElapsed, .commit, .cancel])
func idleIgnoresInputsOtherThanOpen(input: SwitcherSession.Input) {
    var session = SwitcherSession()

    #expect(session.handle(input).isEmpty)
    #expect(session.state == .idle)
}

@Test func openDuringPendingOrShowingKeepsTheOriginalSnapshot() {
    let items = [SampleWindow.make(id: "first"), SampleWindow.make(id: "second")]
    let replacement = SwitcherSession.Input.open(items: [SampleWindow.make(id: "replacement")], backwards: true)
    var session = SwitcherSession()
    _ = session.handle(.open(items: items))

    #expect(session.handle(replacement).isEmpty)
    #expect(session.state == .pending)
    #expect(session.handle(.showDelayElapsed) == [.showPanel(items: items, selectedIndex: 1)])

    #expect(session.handle(replacement).isEmpty)
    #expect(session.handle(.showDelayElapsed).isEmpty)
    #expect(session.state == .showing)
    #expect(session.handle(.commit) == [.hidePanel, .activate(window: items[1])])
}
