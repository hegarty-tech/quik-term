import Foundation

/// Picks which screen the panel belongs on.
///
/// Pure by design — no AppKit — so the selection rules are testable without a
/// display attached. `PanelController` is the only adapter that feeds it real
/// `NSScreen` data. This mirrors `PanelGeometry`, which keeps the frame maths
/// screen-agnostic for the same reason.
public enum ScreenResolver {
    /// `names` and `frames` are parallel arrays in `NSScreen.screens` order;
    /// `mainIndex` is the last-resort fallback (the caller's `NSScreen.main`).
    /// The result indexes those arrays. With empty arrays there is no valid
    /// answer and the caller must not call this — `PanelController` guards.
    public static func index(
        for choice: ScreenChoice,
        names: [String],
        frames: [CGRect],
        mouse: CGPoint,
        mainIndex: Int
    ) -> Int {
        switch choice {
        case .main:
            return primaryIndex(frames: frames, mainIndex: mainIndex)
        case .mouse:
            return frames.firstIndex { $0.contains(mouse) }
                ?? primaryIndex(frames: frames, mainIndex: mainIndex)
        case .named(let name):
            // Unplugged, asleep, or renamed: fall back rather than fail, so
            // the panel is never somewhere the user cannot find it.
            return names.firstIndex(of: name)
                ?? primaryIndex(frames: frames, mainIndex: mainIndex)
        }
    }

    /// Which visible frame `PanelController.apply()` should re-frame onto.
    ///
    /// Normally the panel stays on the screen it is already on, so reloading
    /// the config cannot teleport a `screen = "mouse"` panel merely because
    /// the cursor moved since it was shown. When the configured choice itself
    /// changes, honouring the current screen would mean a menu-bar display
    /// switch never moved a visible panel at all.
    public static func reframeFrame(
        screenChanged: Bool,
        currentFrame: CGRect?,
        targetFrame: CGRect
    ) -> CGRect {
        screenChanged ? targetFrame : (currentFrame ?? targetFrame)
    }

    /// macOS puts the primary display's frame at the origin. `NSScreen.main`
    /// is the screen holding the key window, which is a different thing and
    /// only a fallback here.
    private static func primaryIndex(frames: [CGRect], mainIndex: Int) -> Int {
        frames.firstIndex { $0.origin == .zero } ?? mainIndex
    }
}
