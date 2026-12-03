/// Processes inputs for a single switcher interaction. The app owns the timer.
public struct SwitcherSession: Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case pending
        case showing
    }

    public enum Input: Equatable, Sendable {
        /// Takes a most-recently-used snapshot and the direction of the first Tab press.
        case open(items: [WindowInfo], backwards: Bool = false)
        case next
        case previous
        case showDelayElapsed
        case select(index: Int)
        case click(index: Int)
        case commit
        case cancel
    }

    public enum Effect: Equatable, Sendable {
        case showPanel(items: [WindowInfo], selectedIndex: Int)
        case updateSelection(index: Int)
        case hidePanel
        case activate(window: WindowInfo)
    }

    public private(set) var state: State = .idle

    private var items: [WindowInfo] = []
    private var selectedIndex = 0

    public init() {}

    /// Returns effects in the order the app should apply them.
    /// Navigation while pending changes the selection without showing the panel.
    public mutating func handle(_ input: Input) -> [Effect] {
        switch (state, input) {
        case (.idle, .open(let items, let backwards)):
            guard !items.isEmpty else { return [] }
            self.items = items
            selectedIndex = backwards ? items.count - 1 : min(1, items.count - 1)
            state = .pending
            return []

        case (.pending, .showDelayElapsed):
            state = .showing
            return [.showPanel(items: items, selectedIndex: selectedIndex)]

        case (.pending, .next), (.pending, .previous),
             (.showing, .next), (.showing, .previous):
            let step = input == .next ? 1 : items.count - 1
            selectedIndex = (selectedIndex + step) % items.count
            return state == .showing ? [.updateSelection(index: selectedIndex)] : []

        case (.showing, .select(let index)):
            guard items.indices.contains(index), index != selectedIndex else { return [] }
            selectedIndex = index
            return [.updateSelection(index: index)]

        case (.showing, .click(let index)):
            guard items.indices.contains(index) else { return [] }
            selectedIndex = index
            return handle(.commit)

        case (.pending, .commit), (.showing, .commit),
             (.pending, .cancel), (.showing, .cancel):
            var effects: [Effect] = []
            if state == .showing {
                effects.append(.hidePanel)
            }
            if input == .commit {
                effects.append(.activate(window: items[selectedIndex]))
            }
            self = SwitcherSession()
            return effects

        default:
            return []
        }
    }
}
