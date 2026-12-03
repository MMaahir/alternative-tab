/// Tracks windows in most-recently-used order, including focus reported before metadata.
public struct RecentList: Sendable {
    private struct Entry: Sendable {
        let id: WindowID
        let window: WindowInfo?
    }

    private var entries: [Entry] = []

    public init() {}

    /// Moves the identifier to the front. Unknown identifiers stay hidden until
    /// the next reconcile supplies metadata. If that snapshot omits one, it is dropped.
    public mutating func recordFocus(of id: WindowID) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            guard index > 0 else { return }
            let focused = entries.remove(at: index)
            entries.insert(focused, at: 0)
        } else {
            entries.insert(Entry(id: id, window: nil), at: 0)
        }
    }

    /// Updates metadata and keeps the order of identifiers present in the snapshot.
    /// Drops absent identifiers and appends newly seen identifiers in catalog order.
    public mutating func reconcile(with windows: [WindowInfo]) {
        var remaining = Dictionary(
            windows.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let retained = entries.compactMap { remaining.removeValue(forKey: $0.id) }
        let added = windows.compactMap { remaining.removeValue(forKey: $0.id) }
        entries = (retained + added).map { Entry(id: $0.id, window: $0) }
    }

    /// Returns windows from most to least recently used.
    public var orderedWindows: [WindowInfo] {
        entries.compactMap(\.window)
    }
}
