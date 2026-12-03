import AppKit
import SwitcherCore

/// Displays a window list without taking focus from the current app.
@MainActor
public final class SwitcherPanel {
    private static let padding: CGFloat = 16
    private static let gap: CGFloat = 6

    private let panel: OverlayPanel
    private let scrollView = NSScrollView()
    private let grid = TileGrid()
    private let icons = AppIconCache()
    private var tiles: [WindowRow] = []
    private var selectedIndex: Int?

    public var onHover: ((Int) -> Void)?
    public var onClick: ((Int) -> Void)?

    public init() {
        panel = OverlayPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications,
            .transient, .ignoresCycle,
        ]
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 22
        background.layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = grid
        scrollView.autoresizingMask = [.width, .height]
        background.addSubview(scrollView)
        panel.contentView = background
    }

    /// Shows the snapshot centered on the display under the pointer.
    /// Pass `previews` to use preview tiles with any cached frames. Nil keeps the icon layout.
    public func show(items: [WindowInfo], selectedIndex: Int, previews: [WindowID: CGImage]? = nil) {
        let pointer = NSEvent.mouseLocation
        guard !items.isEmpty,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
        else {
            hide()
            return
        }

        let available = screen.visibleFrame
        let padding = Self.padding
        let gap = Self.gap
        let maxWidth = floor(available.width * 0.9)
        let tileSize = previews == nil ? WindowRow.size : WindowRow.previewSize
        let tileWidth = min(tileSize.width, max(1, maxWidth - 2 * padding))
        let columns = max(1, min(items.count, Int((maxWidth - 2 * padding + gap) / (tileWidth + gap))))
        let tileHeight = tileSize.height
        let rows = (items.count - 1) / columns + 1
        let width = CGFloat(columns) * (tileWidth + gap) - gap + 2 * padding
        let gridHeight = CGFloat(rows) * (tileHeight + gap) - gap + 2 * padding
        let height = min(gridHeight, available.height)

        tiles.forEach { $0.removeFromSuperview() }
        self.selectedIndex = nil
        grid.setFrameSize(NSSize(width: width, height: gridHeight))
        tiles = items.enumerated().map { index, window in
            let rowStart = index / columns * columns
            let rowColumns = min(columns, items.count - rowStart)
            let inset = padding + CGFloat(columns - rowColumns) * (tileWidth + gap) / 2
            let tile = WindowRow(
                window: window,
                icon: icons.icon(for: window.pid),
                frame: NSRect(
                    x: inset + CGFloat(index % columns) * (tileWidth + gap),
                    y: padding + CGFloat(index / columns) * (tileHeight + gap),
                    width: tileWidth,
                    height: tileHeight
                ),
                showsPreview: previews != nil,
                preview: previews?[window.id]
            )
            tile.onHover = { [weak self] in self?.onHover?(index) }
            tile.onClick = { [weak self] in self?.onClick?(index) }
            grid.addSubview(tile)
            return tile
        }

        panel.setFrame(
            NSRect(
                x: floor(available.midX - width / 2),
                y: floor(available.midY - height / 2),
                width: width,
                height: height
            ),
            display: false
        )
        scrollView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        scrollView.contentView.scroll(to: .zero)
        applySelection(index: selectedIndex)
        panel.orderFrontRegardless()
    }

    /// Moves the highlight to an index in the visible snapshot.
    public func updateSelection(index: Int) {
        guard panel.isVisible else { return }
        applySelection(index: index)
    }

    /// Replaces the preview of a visible tile with a newer frame.
    public func updatePreview(_ image: CGImage, for id: WindowID) {
        guard panel.isVisible else { return }
        for tile in tiles where tile.windowID == id {
            tile.setPreview(image)
        }
    }

    /// Removes the panel from the screen and drops its tiles, so no window frames stay in memory.
    public func hide() {
        panel.orderOut(nil)
        tiles.forEach { $0.removeFromSuperview() }
        tiles = []
        selectedIndex = nil
    }

    private func applySelection(index: Int) {
        guard tiles.indices.contains(index), index != selectedIndex else { return }
        if let selectedIndex {
            tiles[selectedIndex].isSelected = false
        }
        selectedIndex = index
        let tile = tiles[index]
        tile.isSelected = true
        if !grid.visibleRect.contains(tile.frame) {
            grid.scrollToVisible(tile.frame.insetBy(dx: 0, dy: -Self.padding))
        }
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class TileGrid: NSView {
    override var isFlipped: Bool { true }
}
