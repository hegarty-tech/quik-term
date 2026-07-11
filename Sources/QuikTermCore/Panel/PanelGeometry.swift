import Foundation

public enum PanelGeometry {
    public static let minThickness: CGFloat = 150
    public static let maxFraction: CGFloat = 0.9

    public static func onscreenFrame(
        edge: Edge, visibleFrame vf: CGRect, thickness: CGFloat
    ) -> CGRect {
        switch edge {
        case .top:
            return CGRect(x: vf.minX, y: vf.maxY - thickness,
                          width: vf.width, height: thickness)
        case .bottom:
            return CGRect(x: vf.minX, y: vf.minY,
                          width: vf.width, height: thickness)
        case .left:
            return CGRect(x: vf.minX, y: vf.minY,
                          width: thickness, height: vf.height)
        case .right:
            return CGRect(x: vf.maxX - thickness, y: vf.minY,
                          width: thickness, height: vf.height)
        }
    }

    public static func offscreenFrame(
        edge: Edge, visibleFrame vf: CGRect, thickness: CGFloat
    ) -> CGRect {
        var f = onscreenFrame(edge: edge, visibleFrame: vf, thickness: thickness)
        switch edge {
        case .top: f.origin.y = vf.maxY
        case .bottom: f.origin.y = vf.minY - thickness
        case .left: f.origin.x = vf.minX - thickness
        case .right: f.origin.x = vf.maxX
        }
        return f
    }

    public static func clampThickness(
        _ t: CGFloat, edge: Edge, visibleFrame vf: CGRect
    ) -> CGFloat {
        let limit = (edge.isHorizontal ? vf.height : vf.width) * maxFraction
        return min(max(t, minThickness), limit)
    }
}
