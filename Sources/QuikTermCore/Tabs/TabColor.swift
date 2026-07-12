import AppKit

/// Named accent colors a tab can be tagged with. Stored by name so the
/// session file stays readable and colors track system appearance.
public enum TabColor: String, CaseIterable {
    case red, orange, yellow, green, teal, blue, purple, pink

    public var nsColor: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .teal: return .systemTeal
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        }
    }
}
