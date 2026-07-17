import AppKit

public final class SlidePanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
            // Deliberately NOT .nonactivatingPanel: a nonactivating panel can
            // be key while another app stays the OS frontmost application, so
            // tools that paste into the frontmost app (Raycast dictation,
            // clipboard managers) would miss us. An activating panel makes
            // QuikTerm frontmost when focused, so those pastes land here.
            styleMask: [.borderless],
            backing: .buffered, defer: false)
        isRestorable = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        hasShadow = true
        backgroundColor = .windowBackgroundColor
    }
}
