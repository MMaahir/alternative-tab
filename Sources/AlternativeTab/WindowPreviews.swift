import CoreGraphics
import SwitcherCore
import SwitcherMac

/// Starts and stops live window capture. The Mac adapter streams with ScreenCaptureKit.
@MainActor
protocol WindowFrameCapturing: AnyObject {
    func start(
        windows: [WindowID],
        onAccess: @escaping @MainActor (Bool) -> Void,
        onFrame: @escaping @MainActor (WindowID, CGImage) -> Void
    )
    func stop()
}

extension MacWindowPreviewCapture: WindowFrameCapturing {}

/// Keeps the newest frames for a fixed number of windows.
/// Storing a frame makes its window the most recent. The oldest window is evicted first.
struct PreviewCache {
    let capacity: Int
    private var frames: [WindowID: CGImage] = [:]
    private var order: [WindowID] = []

    init(capacity: Int) {
        self.capacity = max(0, capacity)
    }

    var count: Int { frames.count }

    func frame(for id: WindowID) -> CGImage? {
        frames[id]
    }

    mutating func store(_ frame: CGImage, for id: WindowID) {
        guard capacity > 0 else { return }
        if frames.updateValue(frame, forKey: id) != nil {
            order.removeAll { $0 == id }
        }
        order.append(id)
        while order.count > capacity {
            frames[order.removeFirst()] = nil
        }
    }

    /// Drops frames for windows that are no longer open.
    mutating func retain(_ ids: Set<WindowID>) {
        order.removeAll { !ids.contains($0) }
        frames = frames.filter { ids.contains($0.key) }
    }

    mutating func removeAll() {
        order.removeAll()
        frames.removeAll()
    }
}

/// Owns the preview cache and one capture session per visible panel.
/// Frames from a session that already ended never reach the cache or the panel.
@MainActor
final class WindowPreviews {
    /// The number of tiles, from the front of the recent list, that get live capture.
    static let liveLimit = 16
    /// About 400 KB per frame at the adapter's largest size, so the cache stays under 10 MB.
    static let cacheCapacity = 24

    private let capture: any WindowFrameCapturing
    private var cache = PreviewCache(capacity: cacheCapacity)
    private var session = 0
    private var capturing = false

    /// The last result of the Screen Recording check. The panel uses the icon layout while false.
    private(set) var isAllowed: Bool
    var onAccessChange: ((Bool) -> Void)?

    init(capture: any WindowFrameCapturing, isAllowed: Bool) {
        self.capture = capture
        self.isAllowed = isAllowed
    }

    /// The number of cached frames.
    var cachedFrameCount: Int { cache.count }

    /// Cached frames for the snapshot, or nil to use the icon layout. Reads memory only.
    func cachedFrames(for windows: [WindowInfo]) -> [WindowID: CGImage]? {
        guard isAllowed else { return nil }
        let ids = Set(windows.map(\.id))
        cache.retain(ids)
        var result: [WindowID: CGImage] = [:]
        for id in ids {
            if let frame = cache.frame(for: id) { result[id] = frame }
        }
        return result
    }

    /// Starts live capture for a shown panel. Windows on other Spaces or minimized are skipped.
    func start(for windows: [WindowInfo], onFrame: @escaping @MainActor (WindowID, CGImage) -> Void) {
        stop()
        session += 1
        capturing = true
        let current = session
        let targets = windows.prefix(Self.liveLimit)
            .filter { $0.otherSpace == nil && !$0.isMinimized }
            .map(\.id)
        capture.start(
            windows: targets,
            onAccess: { [weak self] allowed in
                self?.updateAccess(allowed)
            },
            onFrame: { [weak self] id, frame in
                guard let self, self.capturing, self.session == current else { return }
                self.cache.store(frame, for: id)
                onFrame(id, frame)
            }
        )
    }

    /// Ends the current session. The cache keeps the last frames.
    func stop() {
        guard capturing else { return }
        capturing = false
        session += 1
        capture.stop()
    }

    /// Drops frames for windows missing from the recent list. Reads memory only.
    func retain(_ windows: [WindowInfo]) {
        cache.retain(Set(windows.map(\.id)))
    }

    /// Ends the current session and drops every cached frame.
    func clear() {
        stop()
        cache.removeAll()
    }

    /// Records a Screen Recording check. Losing access ends capture and drops every cached frame.
    func updateAccess(_ allowed: Bool) {
        if !allowed { clear() }
        guard allowed != isAllowed else { return }
        isAllowed = allowed
        onAccessChange?(allowed)
    }
}
