import SwitcherCore
import SwitcherFakes
import Testing

@Test func recentListStartsEmpty() {
    #expect(RecentList().orderedWindows.isEmpty)
}

@Test func reconcileRetainsOrderAndUpdatesMetadata() {
    let first = SampleWindow.make(id: "first")
    let second = SampleWindow.make(id: "second")
    let removed = SampleWindow.make(id: "removed")
    let renamed = SampleWindow.make(id: "first", title: "Renamed")
    let addedFirst = SampleWindow.make(id: "added-first")
    let addedSecond = SampleWindow.make(id: "added-second")
    var list = RecentList()

    list.reconcile(with: [first, second, removed])
    list.reconcile(with: [addedFirst, second, addedSecond, renamed])

    #expect(list.orderedWindows == [renamed, second, addedFirst, addedSecond])

    list.reconcile(with: [])
    #expect(list.orderedWindows.isEmpty)
}

@Test func recordFocusMovesKnownWindowToFront() {
    let first = SampleWindow.make(id: "first")
    let second = SampleWindow.make(id: "second")
    let third = SampleWindow.make(id: "third")
    var list = RecentList()
    list.reconcile(with: [first, second, third])

    list.recordFocus(of: third.id)
    #expect(list.orderedWindows == [third, first, second])

    list.recordFocus(of: third.id)
    #expect(list.orderedWindows == [third, first, second])
}

@Test func recordFocusPlacesUnknownWindowFirstOnceCatalogSuppliesIt() {
    let first = SampleWindow.make(id: "first")
    let second = SampleWindow.make(id: "second")
    let unknown = SampleWindow.make(id: "unknown")
    var list = RecentList()
    list.reconcile(with: [first, second])

    list.recordFocus(of: unknown.id)
    #expect(list.orderedWindows == [first, second])

    list.reconcile(with: [first, unknown, second])
    #expect(list.orderedWindows == [unknown, first, second])
}

@Test func recordFocusPreservesOrderAcrossKnownAndUnknownWindows() {
    let first = SampleWindow.make(id: "first")
    let second = SampleWindow.make(id: "second")
    let unknown = SampleWindow.make(id: "unknown")
    var list = RecentList()
    list.reconcile(with: [first, second])

    list.recordFocus(of: unknown.id)
    list.recordFocus(of: second.id)

    list.reconcile(with: [first, second, unknown])
    #expect(list.orderedWindows == [second, unknown, first])
}

@Test func reconcileForgetsUnknownFocusWhenWindowIsAbsentFromSnapshot() {
    let first = SampleWindow.make(id: "first")
    let second = SampleWindow.make(id: "second")
    let unknown = SampleWindow.make(id: "unknown")
    var list = RecentList()
    list.reconcile(with: [first, second])

    list.recordFocus(of: unknown.id)
    list.reconcile(with: [first, second])
    #expect(list.orderedWindows == [first, second])

    list.reconcile(with: [unknown, first, second])
    #expect(list.orderedWindows == [first, second, unknown])
}

@Test func reconcileKeepsFirstMetadataForDuplicateWindowIDs() {
    let known = SampleWindow.make(id: "known", title: "Original")
    let updatedKnown = SampleWindow.make(id: "known", title: "Updated")
    let duplicateKnown = SampleWindow.make(id: "known", title: "Duplicate")
    let added = SampleWindow.make(id: "added")
    let duplicateAdded = SampleWindow.make(id: "added", title: "Duplicate")
    var list = RecentList()
    list.reconcile(with: [known])

    list.reconcile(with: [added, updatedKnown, duplicateAdded, duplicateKnown])

    #expect(list.orderedWindows == [updatedKnown, added])
}

