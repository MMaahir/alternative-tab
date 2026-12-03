import CoreGraphics
import SwitcherCore

struct ShortcutTranslator {
    struct Decision: Equatable {
        let event: ShortcutEvent?
        let consume: Bool

        init(_ event: ShortcutEvent? = nil, consume: Bool = false) {
            self.event = event
            self.consume = consume
        }
    }

    private static let tab: Int64 = 48
    private static let escape: Int64 = 53
    private static let chordModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    private let modifier: CGEventFlags
    private var isActive = false
    private var consumedTabDown = false
    private var consumedEscapeDown = false

    init(shortcut: ShortcutConfig) {
        modifier = shortcut.modifier == .command ? .maskCommand : .maskAlternate
    }

    mutating func handle(
        _ type: CGEventType,
        keyCode: Int64 = 0,
        flags: CGEventFlags = [],
        isAutorepeat: Bool = false
    ) -> Decision {
        switch type {
        case .flagsChanged:
            // The aggregate flag stays set until both sides of the modifier are up.
            guard isActive, !flags.contains(modifier) else { return Decision() }
            isActive = false
            return Decision(.commit)
        case .keyDown:
            return keyDown(keyCode, flags: flags, isAutorepeat: isAutorepeat)
        case .keyUp:
            if keyCode == Self.tab, consumedTabDown {
                consumedTabDown = false
                return Decision(consume: true)
            }
            if keyCode == Self.escape, consumedEscapeDown {
                consumedEscapeDown = false
                return Decision(consume: true)
            }
            return Decision()
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            let event: ShortcutEvent? = isActive ? .cancel : nil
            isActive = false
            consumedTabDown = false
            consumedEscapeDown = false
            return Decision(event)
        default:
            return Decision()
        }
    }

    private mutating func keyDown(_ keyCode: Int64, flags: CGEventFlags, isAutorepeat: Bool) -> Decision {
        switch keyCode {
        case Self.tab:
            let chord = flags.intersection(Self.chordModifiers)
            let backwards = chord.contains(.maskShift)
            guard chord.subtracting(.maskShift) == modifier,
                  !isAutorepeat || (isActive && consumedTabDown) else {
                return Decision(consume: isAutorepeat && consumedTabDown)
            }
            consumedTabDown = true
            if isActive {
                return Decision(backwards ? .previous : .next, consume: true)
            }
            isActive = true
            return Decision(.open(backwards: backwards), consume: true)
        case Self.escape:
            if isAutorepeat {
                return Decision(consume: consumedEscapeDown)
            }
            guard isActive else { return Decision() }
            consumedEscapeDown = true
            isActive = false
            return Decision(.cancel, consume: true)
        default:
            // Unrelated keys such as Cmd+Q still go to the focused app.
            return Decision()
        }
    }
}
