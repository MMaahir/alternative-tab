import AppKit
import SwitcherCore

final class WindowRow: NSView {
    static let size = NSSize(width: 120, height: 94)
    var isSelected = false {
        didSet { needsDisplay = true }
    }
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?

    override var isFlipped: Bool { true }

    init(window: WindowInfo, icon: NSImage?, frame: NSRect) {
        super.init(frame: frame)

        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved],
            owner: self, userInfo: nil
        ))

        let iconSize = min(48, frame.width)
        let iconView = NSImageView()
        iconView.frame = NSRect(x: (frame.width - iconSize) / 2, y: 8, width: iconSize, height: iconSize)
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
        title.frame = NSRect(x: 8, y: 58, width: max(0, frame.width - 16), height: 17)
        addSubview(title)

        var labels: [String] = []
        switch window.otherSpace {
        case .desktop(let number): labels.append("Desktop \(number)")
        case .fullScreen: labels.append("Full Screen")
        case nil: break
        }
        if window.isMinimized { labels.append("Minimized") }

        let badges = labels.map { label in
            let badge = NSTextField(labelWithString: label)
            badge.font = .systemFont(ofSize: 9, weight: .medium)
            badge.textColor = .secondaryLabelColor
            badge.alignment = .center
            badge.lineBreakMode = .byTruncatingTail
            badge.wantsLayer = true
            badge.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            badge.layer?.cornerRadius = 4
            return badge
        }
        let gap: CGFloat = 3
        let totalWidth = badges.reduce(CGFloat.zero) { $0 + $1.fittingSize.width + 6 }
            + gap * CGFloat(max(0, badges.count - 1))
        var x = max(3, (frame.width - totalWidth) / 2)
        for badge in badges {
            let width = min(badge.fittingSize.width + 6, max(0, frame.width - x - 3))
            badge.frame = NSRect(x: x, y: 77, width: width, height: 12)
            addSubview(badge)
            x += width + gap
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WindowRow requires a window snapshot")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The tile handles clicks on its icon, title, and badges.
        super.hitTest(point) == nil ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        onHover?()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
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
