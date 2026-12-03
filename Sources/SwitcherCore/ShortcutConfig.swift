/// The modifier held with Tab. Shift reverses the direction in either mode.
public struct ShortcutConfig: Equatable, Sendable {
    public enum Modifier: Equatable, Sendable {
        case command
        case option
    }

    public static let `default` = ShortcutConfig()

    public let modifier: Modifier

    public init(modifier: Modifier = .command) {
        self.modifier = modifier
    }
}
