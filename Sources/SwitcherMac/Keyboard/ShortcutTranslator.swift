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

    private enum Arrow: Int64 {
        case left = 123
        case right = 124

        var bit: UInt8 { self == .left ? 1 : 2 }
    }

    private let modifier: CGEventFlags
    private let modifierKeyCodes: (Int64, Int64)
    private(set) var isActive = false
    private var consumedTabDown = false
    private var consumedEscapeDown = false
    private var consumedArrows: UInt8 = 0

    init(shortcut: ShortcutConfig) {
        modifier = shortcut.modifier == .command ? .maskCommand : .maskAlternate
        modifierKeyCodes = shortcut.modifier == .command ? (55, 54) : (58, 61)
    }

    mutating func cancelIfModifierIsUp(_ flags: CGEventFlags) -> ShortcutEvent? {
        guard isActive, !flags.contains(modifier) else { return nil }
        resetInteraction()
        return .cancel
    }

    mutating func resetInteraction() {
        isActive = false
    }

    mutating func handle(
        _ type: CGEventType,
        keyCode: Int64 = 0,
        flags: CGEventFlags = [],
        isAutorepeat: Bool = false,
        canOpen: @autoclosure () -> Bool = true
    ) -> Decision {
        switch type {
        case .flagsChanged:
            // The aggregate flag stays set until both sides of the modifier are up.
            guard let cancellation = cancelIfModifierIsUp(flags) else { return Decision() }
            let releasedModifier = keyCode == modifierKeyCodes.0 || keyCode == modifierKeyCodes.1
            return Decision(releasedModifier ? .commit : cancellation)
        case .keyDown:
            let cancellation = cancelIfModifierIsUp(flags)
            let decision = keyDown(keyCode, flags: flags, isAutorepeat: isAutorepeat, canOpen: canOpen)
            return Decision(cancellation ?? decision.event, consume: decision.consume)
        case .keyUp:
            let cancellation = cancelIfModifierIsUp(flags)
            if keyCode == Self.tab, consumedTabDown {
                consumedTabDown = false
                return Decision(cancellation, consume: true)
            }
            if keyCode == Self.escape, consumedEscapeDown {
                consumedEscapeDown = false
                return Decision(cancellation, consume: true)
            }
            if let arrow = Arrow(rawValue: keyCode), consumedArrows & arrow.bit != 0 {
                consumedArrows &= ~arrow.bit
                return Decision(cancellation, consume: true)
            }
            return Decision(cancellation)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            let event: ShortcutEvent? = isActive ? .cancel : nil
            resetInteraction()
            consumedTabDown = false
            consumedEscapeDown = false
            consumedArrows = 0
            return Decision(event)
        default:
            return Decision()
        }
    }

    private mutating func keyDown(
        _ keyCode: Int64, flags: CGEventFlags, isAutorepeat: Bool, canOpen: () -> Bool
    ) -> Decision {
        switch keyCode {
        case Self.tab:
            if !isAutorepeat { consumedTabDown = false }
            let chord = flags.intersection(Self.chordModifiers)
            let backwards = chord.contains(.maskShift)
            guard chord.subtracting(.maskShift) == modifier,
                  !isAutorepeat || (isActive && consumedTabDown) else {
                return Decision(consume: isAutorepeat && consumedTabDown)
            }
            if isActive {
                consumedTabDown = true
                return Decision(backwards ? .previous : .next, consume: true)
            }
            guard canOpen() else { return Decision() }
            consumedTabDown = true
            consumedEscapeDown = false
            consumedArrows = 0
            isActive = true
            return Decision(.open(backwards: backwards), consume: true)
        case Self.escape:
            if isAutorepeat {
                return Decision(consume: consumedEscapeDown)
            }
            consumedEscapeDown = false
            guard isActive else { return Decision() }
            consumedEscapeDown = true
            resetInteraction()
            return Decision(.cancel, consume: true)
        default:
            guard let arrow = Arrow(rawValue: keyCode) else {
                // Unrelated keys such as Cmd+Q still go to the focused app.
                return Decision()
            }
            let held = consumedArrows & arrow.bit != 0
            if isAutorepeat {
                // Consume repeats of an arrow we consumed, even after the interaction ends.
                guard held else { return Decision() }
                guard isActive else { return Decision(consume: true) }
            } else {
                consumedArrows &= ~arrow.bit
                guard isActive else { return Decision() }
            }
            consumedArrows |= arrow.bit
            return Decision(arrow == .left ? .previous : .next, consume: true)
        }
    }
}
