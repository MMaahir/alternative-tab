import AppKit
import SwitcherCore

final class WindowRow: NSView {
    static let size = NSSize(width: 120, height: 94)
    static let previewSize = NSSize(width: 200, height: 152)
    private static let previewInset: CGFloat = 8
    private static let previewHeight: CGFloat = 104

    let windowID: WindowID
    var isSelected = false {
        didSet { needsDisplay = true }
    }
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?

    private let previewView: NSView?
    private let largeIcon: NSImageView?

    override var isFlipped: Bool { true }

    /// With `showsPreview`, the tile reserves an area for a window frame.
    /// Without a frame, that area shows the app icon.
    init(window: WindowInfo, icon: NSImage?, frame: NSRect, showsPreview: Bool, preview: CGImage?) {
        windowID = window.id
        if showsPreview {
            let inset = Self.previewInset
            let box = NSRect(x: inset, y: inset, width: max(0, frame.width - 2 * inset), height: Self.previewHeight)
            let view = NSView(frame: box)
            view.wantsLayer = true
            view.layer?.contentsGravity = .resizeAspect
            view.layer?.minificationFilter = .trilinear
            previewView = view
            let iconSize = min(48, box.width)
            let large = NSImageView(frame: NSRect(
                x: box.midX - iconSize / 2, y: box.midY - iconSize / 2, width: iconSize, height: iconSize
            ))
            large.image = icon
            large.imageScaling = .scaleProportionallyUpOrDown
            large.contentTintColor = .secondaryLabelColor
            largeIcon = large
        } else {
            previewView = nil
            largeIcon = nil
        }
        super.init(frame: frame)

        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved],
            owner: self, userInfo: nil
        ))

        let title = NSTextField(labelWithString: window.title.isEmpty ? window.appName : window.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.cell?.usesSingleLineMode = true

        let badgeY: CGFloat
        if let previewView, let largeIcon {
            addSubview(previewView)
            addSubview(largeIcon)
            let titleY = previewView.frame.maxY + 6
            let small = NSImageView(frame: NSRect(x: 10, y: titleY, width: 16, height: 16))
            small.image = icon
            small.imageScaling = .scaleProportionallyUpOrDown
            small.contentTintColor = .secondaryLabelColor
            addSubview(small)
            title.alignment = .left
            title.frame = NSRect(x: 30, y: titleY - 0.5, width: max(0, frame.width - 40), height: 17)
            badgeY = titleY + 20
            setPreview(preview)
        } else {
            let iconSize = min(48, frame.width)
            let iconView = NSImageView()
            iconView.frame = NSRect(x: (frame.width - iconSize) / 2, y: 8, width: iconSize, height: iconSize)
            iconView.image = icon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.contentTintColor = .secondaryLabelColor
            addSubview(iconView)
            title.alignment = .center
            title.frame = NSRect(x: 8, y: 58, width: max(0, frame.width - 16), height: 17)
            badgeY = 77
        }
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
            badge.frame = NSRect(x: x, y: badgeY, width: width, height: 12)
            addSubview(badge)
            x += width + gap
        }
    }

    /// Shows a window frame in the preview area. Nil shows the app icon instead.
    func setPreview(_ image: CGImage?) {
        guard let previewView, let largeIcon else { return }
        previewView.layer?.contents = image
        largeIcon.isHidden = image != nil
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
