import CoreGraphics
import SwitcherCore
import Testing
@testable import SwitcherMac

@Test func commandTabOpensAndCyclesUntilCommandIsReleased() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.flagsChanged, keyCode: 55, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.keyUp, keyCode: 48, flags: .maskCommand) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.next, consume: true))
    #expect(translator.handle(.keyUp, keyCode: 48, flags: .maskCommand) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: 48, flags: [.maskCommand, .maskShift]) == .init(.previous, consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 55, flags: .maskShift) == .init(.commit))
    #expect(translator.handle(.keyUp, keyCode: 48, flags: .maskShift) == .init(consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 56, flags: []) == .init())
}

@Test func shiftTabOpensBackwardsAndRepeatsFollowCurrentShiftState() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: [.maskCommand, .maskShift]) == .init(.open(backwards: true), consume: true))
    #expect(translator.handle(.keyDown, keyCode: 48, flags: [.maskCommand, .maskShift], isAutorepeat: true) == .init(.previous, consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 56, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand, isAutorepeat: true) == .init(.next, consume: true))
}

@Test func escapeCancelsAndItsRepeatAndReleaseAreConsumed() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.keyDown, keyCode: 53, flags: .maskCommand) == .init(.cancel, consume: true))
    #expect(translator.handle(.keyDown, keyCode: 53, flags: .maskCommand, isAutorepeat: true) == .init(consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 55, flags: []) == .init())
    #expect(translator.handle(.keyUp, keyCode: 53, flags: []) == .init(consume: true))
    #expect(translator.handle(.keyUp, keyCode: 48, flags: []) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: 53, flags: []) == .init())
    #expect(translator.handle(.keyUp, keyCode: 53, flags: []) == .init())
}

@Test func aHeldTabIsConsumedAfterCommitWithoutReopening() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 55, flags: []) == .init(.commit))
    #expect(translator.handle(.keyDown, keyCode: 48, flags: [], isAutorepeat: true) == .init(consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 55, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand, isAutorepeat: true) == .init(consume: true))
    #expect(translator.handle(.keyUp, keyCode: 48, flags: .maskCommand) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
}

@Test(arguments: [
    (ShortcutConfig.Modifier.command, CGEventFlags.maskCommand, Int64(55), Int64(54)),
    (ShortcutConfig.Modifier.command, CGEventFlags.maskCommand, Int64(54), Int64(55)),
    (ShortcutConfig.Modifier.option, CGEventFlags.maskAlternate, Int64(58), Int64(61)),
    (ShortcutConfig.Modifier.option, CGEventFlags.maskAlternate, Int64(61), Int64(58)),
])
func commitWaitsForLastModifierRelease(
    modifier: ShortcutConfig.Modifier, flag: CGEventFlags, first: Int64, second: Int64
) {
    var translator = ShortcutTranslator(shortcut: ShortcutConfig(modifier: modifier))

    #expect(translator.handle(.flagsChanged, keyCode: first, flags: flag) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: flag) == .init(.open(), consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: second, flags: flag) == .init())
    #expect(translator.handle(.flagsChanged, keyCode: first, flags: flag) == .init())
    #expect(translator.handle(.flagsChanged, keyCode: second, flags: []) == .init(.commit))
}

@Test(arguments: [
    (ShortcutConfig.Modifier.command, CGEventFlags.maskCommand, CGEventFlags.maskAlternate),
    (ShortcutConfig.Modifier.option, CGEventFlags.maskAlternate, CGEventFlags.maskCommand),
])
func otherModifierChordsAndUnrelatedKeysPassThrough(
    modifier: ShortcutConfig.Modifier, flag: CGEventFlags, other: CGEventFlags
) {
    var translator = ShortcutTranslator(shortcut: ShortcutConfig(modifier: modifier))

    #expect(translator.handle(.keyDown, keyCode: 48, flags: other) == .init())
    #expect(translator.handle(.keyUp, keyCode: 48, flags: other) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: [flag, other]) == .init())
    #expect(translator.handle(.keyUp, keyCode: 48, flags: [flag, other]) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: [flag, .maskControl]) == .init())
    #expect(translator.handle(.keyUp, keyCode: 48, flags: [flag, .maskControl]) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: flag) == .init(.open(), consume: true))
    #expect(translator.handle(.keyUp, keyCode: 48, flags: flag) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: 12, flags: flag) == .init())
    #expect(translator.handle(.keyUp, keyCode: 12, flags: flag) == .init())
}

@Test func aTabPressedOutsideTheShortcutKeepsPassingThrough() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: []) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand, isAutorepeat: true) == .init())
    #expect(translator.handle(.keyUp, keyCode: 48, flags: .maskCommand) == .init())
}

@Test(arguments: [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput])
func tapInterruptionCancelsAndClearsKeyTracking(reason: CGEventType) {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(reason) == .init(.cancel))
    #expect(translator.handle(.flagsChanged, keyCode: 55, flags: []) == .init())
    #expect(translator.handle(.keyUp, keyCode: 48, flags: []) == .init())
    #expect(translator.handle(reason) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
}

@Test func ordinaryTabCancelsAfterMissedCommandReleaseAndPassesThrough() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.keyDown, keyCode: 48) == .init(.cancel))
    #expect(translator.handle(.keyUp, keyCode: 48) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
}

@Test func unrelatedFlagsChangeWithoutModifierCancelsInsteadOfCommitting() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 56, flags: .maskShift) == .init(.cancel))
}

@Test func freshInteractionForgetsStaleEscapeRelease() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.keyDown, keyCode: 53, flags: .maskCommand) == .init(.cancel, consume: true))
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.keyUp, keyCode: 53, flags: .maskCommand) == .init())
}

@Test func closedGatePassesTheWholeChordAndEscapeThrough() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand, canOpen: false) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand, isAutorepeat: true) == .init())
    #expect(translator.handle(.keyUp, keyCode: 48, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: 53, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyUp, keyCode: 53, flags: .maskCommand) == .init())
    #expect(translator.handle(.flagsChanged, keyCode: 55) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
}

@Test func pollingModifierStateCancelsOnceAndDoesNotConsumeTheNextTab() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    let held = translator.cancelIfModifierIsUp(.maskCommand)
    #expect(held == nil)
    let released = translator.cancelIfModifierIsUp([])
    #expect(released == .cancel)
    let stillUp = translator.cancelIfModifierIsUp([])
    #expect(stillUp == nil)
    #expect(translator.handle(.flagsChanged, keyCode: 55) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48) == .init())
    #expect(translator.handle(.keyUp, keyCode: 48) == .init())
}

@Test func resetDiscardsAnInteractionWithoutCommittingIt() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    translator.resetInteraction()

    #expect(translator.handle(.keyUp, keyCode: 48, flags: .maskCommand) == .init(consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 55) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
}

@Test(arguments: [(Int64(123), ShortcutEvent.previous), (Int64(124), ShortcutEvent.next)])
func horizontalArrowsCycleOnlyDuringAnInteraction(key: Int64, event: ShortcutEvent) {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: key, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.keyDown, keyCode: key, flags: .maskCommand, isAutorepeat: true) == .init())
    #expect(translator.handle(.keyUp, keyCode: key, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: 125, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: 126, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyDown, keyCode: key, flags: .maskCommand) == .init(event, consume: true))
    #expect(translator.handle(.keyDown, keyCode: key, flags: .maskCommand, isAutorepeat: true) == .init(event, consume: true))
    #expect(translator.handle(.keyUp, keyCode: key, flags: .maskCommand) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: key, flags: .maskCommand) == .init(event, consume: true))

    translator.resetInteraction()

    #expect(translator.handle(.keyUp, keyCode: key, flags: .maskCommand) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: key, flags: .maskCommand) == .init())
    #expect(translator.handle(.keyUp, keyCode: key, flags: .maskCommand) == .init())
    #expect(translator.handle(.flagsChanged, keyCode: 55) == .init())
}

@Test func arrowHeldPastCommitKeepsItsRepeatsAndRelease() {
    var translator = ShortcutTranslator(shortcut: .default)

    #expect(translator.handle(.keyDown, keyCode: 48, flags: .maskCommand) == .init(.open(), consume: true))
    #expect(translator.handle(.keyDown, keyCode: 124, flags: .maskCommand) == .init(.next, consume: true))
    #expect(translator.handle(.flagsChanged, keyCode: 55, flags: []) == .init(.commit))
    #expect(translator.handle(.keyDown, keyCode: 124, flags: [], isAutorepeat: true) == .init(consume: true))
    #expect(translator.handle(.keyUp, keyCode: 124, flags: []) == .init(consume: true))
    #expect(translator.handle(.keyDown, keyCode: 124, flags: []) == .init())
}
