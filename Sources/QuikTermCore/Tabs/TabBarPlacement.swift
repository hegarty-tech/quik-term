public enum TabBarPlacement: Equatable {
    case top, bottom, left, right

    /// Tab bar sits opposite the slide-in edge. A future user-facing
    /// `tab_position` config key maps straight onto this enum.
    public static func resolve(edge: Edge) -> TabBarPlacement {
        switch edge {
        case .top: return .bottom
        case .bottom: return .top
        case .left: return .right
        case .right: return .left
        }
    }

    public var isHorizontal: Bool { self == .top || self == .bottom }
}
