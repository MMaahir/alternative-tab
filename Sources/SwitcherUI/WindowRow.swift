import AppKit
import SwitcherCore

final class WindowRow: NSView {
    static let size = NSSize(width: 120, height: 94)
    var isSelected = false {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    init(window: WindowInfo, icon: NSImage?, frame: NSRect) {
        super.init(frame: frame)

        let iconSize = min(48, frame.width)
        let iconView = NSImageView()
        iconView.frame = NSRect(x: (frame.width - iconSize) / 2, y: 12, width: iconSize, height: iconSize)
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.contentTintColor = .secondaryLabelColor
        addSubview(iconView)

        let title = NSTextField(labelWithString: window.title.isEmpty ? window.appName : window.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.alignment = .center
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.cell?.usesSingleLineMode = true
        title.frame = NSRect(x: 8, y: 66, width: max(0, frame.width - 16), height: 17)
        addSubview(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WindowRow requires a window snapshot")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }

        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13)
        let accent = NSColor.controlAccentColor
        accent.withAlphaComponent(0.20).setFill()
        shape.fill()
        accent.setStroke()
        shape.lineWidth = 2
        shape.stroke()
        super.draw(dirtyRect)
    }
}
