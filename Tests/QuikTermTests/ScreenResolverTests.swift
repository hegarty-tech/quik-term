import XCTest
@testable import QuikTermCore

final class ScreenResolverTests: XCTestCase {
    // Studio Display at the origin, S27C900P parked to its right.
    let names = ["Studio Display", "S27C900P"]
    let frames = [CGRect(x: 0, y: 0, width: 2560, height: 1440),
                  CGRect(x: 2560, y: 0, width: 2560, height: 1440)]

    func testNamedPicksThatDisplay() {
        XCTAssertEqual(
            ScreenResolver.index(for: .named("S27C900P"), names: names,
                                 frames: frames, mouse: .zero, mainIndex: 0),
            1)
    }

    // Undocked: the config still says "LG HDR 4K", the panel still has to
    // appear somewhere findable.
    func testNamedFallsBackToMainWhenNotConnected() {
        XCTAssertEqual(
            ScreenResolver.index(for: .named("LG HDR 4K"), names: names,
                                 frames: frames, mouse: .zero, mainIndex: 1),
            0)
    }

    func testMousePicksTheScreenUnderTheCursor() {
        XCTAssertEqual(
            ScreenResolver.index(for: .mouse, names: names, frames: frames,
                                 mouse: CGPoint(x: 3000, y: 700), mainIndex: 0),
            1)
    }

    func testMouseOffEveryScreenFallsBackToMain() {
        XCTAssertEqual(
            ScreenResolver.index(for: .mouse, names: names, frames: frames,
                                 mouse: CGPoint(x: -500, y: -500), mainIndex: 0),
            0)
    }

    // NSScreen.main is the screen with the key window, which is not the
    // primary display. The primary display is the one at the origin.
    func testMainPrefersTheZeroOriginFrame() {
        XCTAssertEqual(
            ScreenResolver.index(for: .main, names: names, frames: frames,
                                 mouse: .zero, mainIndex: 1),
            0)
    }

    func testMainFallsBackToMainIndexWhenNoFrameIsAtTheOrigin() {
        let offset = [CGRect(x: -2560, y: 0, width: 2560, height: 1440),
                      CGRect(x: 100, y: 0, width: 2560, height: 1440)]
        XCTAssertEqual(
            ScreenResolver.index(for: .main, names: names, frames: offset,
                                 mouse: .zero, mainIndex: 1),
            1)
    }

    // A config reload must not teleport a "mouse" panel just because the
    // cursor has moved since it was shown.
    func testReframeKeepsTheCurrentScreenWhenTheChoiceDidNotChange() {
        XCTAssertEqual(
            ScreenResolver.reframeFrame(screenChanged: false,
                                        currentFrame: frames[0],
                                        targetFrame: frames[1]),
            frames[0])
    }

    // ...but picking a new display from the menu must actually move it.
    func testReframeMovesToTheTargetWhenTheChoiceChanged() {
        XCTAssertEqual(
            ScreenResolver.reframeFrame(screenChanged: true,
                                        currentFrame: frames[0],
                                        targetFrame: frames[1]),
            frames[1])
    }

    func testReframeFallsBackToTargetWhenThereIsNoCurrentScreen() {
        XCTAssertEqual(
            ScreenResolver.reframeFrame(screenChanged: false,
                                        currentFrame: nil,
                                        targetFrame: frames[1]),
            frames[1])
    }
}
