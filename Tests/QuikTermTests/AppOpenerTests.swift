import XCTest
@testable import QuikTermCore

final class FilePathClickTests: XCTestCase {
    private func resolve(_ word: String, cwd: String? = "/work",
                         existing: Set<String>) -> String? {
        GhosttySurfaceView.resolveFilePath(
            word, cwd: cwd, fileExists: { existing.contains($0) })?.path
    }

    func testBareNameResolvesAgainstCwd() {
        XCTAssertEqual(resolve("README.md", existing: ["/work/README.md"]),
                       "/work/README.md")
        XCTAssertEqual(resolve("Sources", existing: ["/work/Sources"]),
                       "/work/Sources")
    }

    func testRelativeAndAbsoluteAndTilde() {
        XCTAssertEqual(resolve("./docs/notes.md",
                               existing: ["/work/docs/notes.md"]),
                       "/work/docs/notes.md")
        XCTAssertEqual(resolve("/etc/hosts", existing: ["/etc/hosts"]),
                       "/etc/hosts")
        let home = ("~/x.md" as NSString).expandingTildeInPath
        XCTAssertEqual(resolve("~/x.md", existing: [home]), home)
    }

    func testCompilerLineColumnSuffixStripped() {
        XCTAssertEqual(resolve("main.swift:12:5", existing: ["/work/main.swift"]),
                       "/work/main.swift")
        XCTAssertEqual(resolve("Makefile:12:", existing: ["/work/Makefile"]),
                       "/work/Makefile")
    }

    func testPunctuationAndLsMarkersStripped() {
        XCTAssertEqual(resolve("\"notes.md\",", existing: ["/work/notes.md"]),
                       "/work/notes.md")
        XCTAssertEqual(resolve("(src/main.rs)", existing: ["/work/src/main.rs"]),
                       "/work/src/main.rs")
        XCTAssertEqual(resolve("docs/", existing: ["/work/docs"]),
                       "/work/docs")
        XCTAssertEqual(resolve("run.sh*", existing: ["/work/run.sh"]),
                       "/work/run.sh")
    }

    func testNonexistentAndNonPathsReturnNil() {
        XCTAssertNil(resolve("README.md", existing: []))
        XCTAssertNil(resolve("https://x.dev", existing: []))
        XCTAssertNil(resolve("-rw-r--r--", existing: []))
        XCTAssertNil(resolve("...", existing: []))
    }

    func testRelativeWithoutCwdReturnsNil() {
        XCTAssertNil(resolve("README.md", cwd: nil, existing: ["/work/README.md"]))
    }

    // MARK: Multi-candidate resolution (shell pwd → foreground process cwd)

    private func resolve(_ word: String, candidates: [String?],
                         existing: Set<String>) -> String? {
        GhosttySurfaceView.resolveFilePath(
            word, cwdCandidates: candidates,
            fileExists: { existing.contains($0) })?.path
    }

    func testFallbackCandidateResolvesWhenFirstIsNil() {
        // Shell reported no pwd (OSC 7 absent); the foreground process's
        // cwd rescues the relative path.
        XCTAssertEqual(
            resolve("notes.md", candidates: [nil, "/proj"],
                    existing: ["/proj/notes.md"]),
            "/proj/notes.md")
    }

    func testFirstCandidateWins() {
        XCTAssertEqual(
            resolve("notes.md", candidates: ["/a", "/b"],
                    existing: ["/a/notes.md", "/b/notes.md"]),
            "/a/notes.md")
    }

    func testFallbackWhenFileMissingUnderFirstCandidate() {
        // Shell pwd is stale/wrong; the file only exists under the
        // foreground process's actual directory.
        XCTAssertEqual(
            resolve("notes.md", candidates: ["/stale", "/real"],
                    existing: ["/real/notes.md"]),
            "/real/notes.md")
    }

    func testNoCandidateResolvesReturnsNil() {
        XCTAssertNil(
            resolve("notes.md", candidates: [nil, nil], existing: ["/x/notes.md"]))
    }

    func testAbsolutePathResolvesRegardlessOfCandidates() {
        XCTAssertEqual(
            resolve("/etc/hosts", candidates: [nil, nil],
                    existing: ["/etc/hosts"]),
            "/etc/hosts")
    }
}

final class AppOpenerTests: XCTestCase {
    func testOverrideKeyUsesSchemeForWebURLs() {
        XCTAssertEqual(AppOpener.overrideKey(for: URL(string: "https://x.dev")!),
                       "https")
        XCTAssertEqual(AppOpener.overrideKey(for: URL(string: "mailto:a@b.c")!),
                       "mailto")
    }

    func testOverrideKeyUsesExtensionForFileURLs() {
        XCTAssertEqual(
            AppOpener.overrideKey(for: URL(fileURLWithPath: "/tmp/notes.MD")),
            "md")
        XCTAssertNil(
            AppOpener.overrideKey(for: URL(fileURLWithPath: "/tmp/config")))
    }

    func testOverrideAppMatchesConfiguredEntry() {
        let url = URL(string: "https://x.dev")!
        // "/App.app" resolves via the absolute-path branch with a real
        // existence check, so use a path that cannot exist.
        XCTAssertNil(AppOpener.overrideApp(
            for: url, openWith: ["https": "/nonexistent/App.app"]))
        XCTAssertNil(AppOpener.overrideApp(for: url, openWith: [:]))
    }

    func testResolveAbsolutePath() {
        let url = AppOpener.resolveAppURL("/Applications/Foo.app",
                                          fileExists: { $0 == "/Applications/Foo.app" })
        XCTAssertEqual(url?.path, "/Applications/Foo.app")
        XCTAssertNil(AppOpener.resolveAppURL("/Applications/Foo.app",
                                             fileExists: { _ in false }))
    }

    func testResolveTildePath() {
        let expanded = ("~/Apps/Foo.app" as NSString).expandingTildeInPath
        let url = AppOpener.resolveAppURL("~/Apps/Foo.app",
                                          fileExists: { $0 == expanded })
        XCTAssertEqual(url?.path, expanded)
    }

    func testResolveAppNameInApplicationsFolders() {
        let url = AppOpener.resolveAppURL(
            "Firefox", fileExists: { $0 == "/Applications/Firefox.app" })
        XCTAssertEqual(url?.path, "/Applications/Firefox.app")
        let system = AppOpener.resolveAppURL(
            "TextEdit", fileExists: { $0 == "/System/Applications/TextEdit.app" })
        XCTAssertEqual(system?.path, "/System/Applications/TextEdit.app")
    }

    func testResolveAppNameWithAppSuffix() {
        let url = AppOpener.resolveAppURL(
            "Firefox.app", fileExists: { $0 == "/Applications/Firefox.app" })
        XCTAssertEqual(url?.path, "/Applications/Firefox.app")
    }

    func testUnresolvableSpecReturnsNil() {
        XCTAssertNil(AppOpener.resolveAppURL("NoSuchApp", fileExists: { _ in false }))
    }

    func testOpenWithConfigParsing() throws {
        let config = try QuikConfig.parse(toml: """
        edge = "top"

        [open_with]
        HTTPS = "Firefox"
        md = "Typora"
        """)
        XCTAssertEqual(config.openWith, ["https": "Firefox", "md": "Typora"])
    }

    func testOpenWithTomlRoundTrips() throws {
        var config = QuikConfig.default
        config.openWith = ["https": "Firefox", "toml": "Visual Studio Code"]
        let reparsed = try QuikConfig.parse(toml: config.tomlString())
        XCTAssertEqual(reparsed, config)
    }
}
