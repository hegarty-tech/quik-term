import XCTest

@testable import QuikTermCore

/// QuikTerm registers system defaults at startup that tune AppKit for a
/// terminal. Each test uses a scratch suite so the runner's own defaults
/// are never touched.
final class SystemDefaultsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "quikterm-test-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testAutoFillHeuristicDisabledByDefault() {
        // Validity guard: absent before registration, so the assertion
        // below can only pass because registration happened.
        XCTAssertNil(defaults.object(forKey: "NSAutoFillHeuristicControllerEnabled"))

        QuikTermMain.registerSystemDefaults(into: defaults)

        XCTAssertEqual(
            defaults.object(forKey: "NSAutoFillHeuristicControllerEnabled") as? Bool,
            false)
    }

    func testUserSetAutoFillPreferenceWins() {
        // registered defaults must not clobber a value the user persisted
        // (someone who wants AutoFill back can re-enable it).
        defaults.set(true, forKey: "NSAutoFillHeuristicControllerEnabled")

        QuikTermMain.registerSystemDefaults(into: defaults)

        XCTAssertTrue(defaults.bool(forKey: "NSAutoFillHeuristicControllerEnabled"))
    }
}
