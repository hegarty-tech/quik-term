# Graph Report - quik-term  (2026-07-30)

## Corpus Check
- 195 files · ~240,435 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 3373 nodes · 8466 edges · 146 communities (127 shown, 19 thin omitted)
- Extraction: 87% EXTRACTED · 13% INFERRED · 0% AMBIGUOUS · INFERRED: 1127 edges (avg confidence: 0.8)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `c7586220`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- ConnectionHandler
- ControlServer
- RemoteServerTests
- PtySession
- remote-e2e.py
- AIActivityMonitor
- RemoteBroker
- PaneLayoutSession
- RemoteServerMessage
- .parse
- FileBrowserView
- QuikPathsTests
- TabInfo
- TabItemView
- app.js
- XCTest
- Connection
- CommandPaletteView
- AppControlFacade
- ControlArgs
- CLICommandTests
- .newTab
- AppDelegate
- HelpView
- RemoteAuth
- PanelController
- XCTestCase
- CommandPaletteViewTests
- RemoteServeRegistrarTests
- ControlFailure
- RemoteFakeFacade
- FakeElement
- GhosttySurfaceView
- NSView
- Edge
- render
- FakeFacade
- .applicationDidFinishLaunching
- RemotePublicURLTests
- .parameters
- SystemDefaultsTests
- SSHDestination
- FilesFakeFacade
- shortcuts.js
- Foundation
- Equatable
- HotkeySpec
- .resolve
- NSEvent
- ClipboardPasteTests
- PaneSplitView
- layout.js
- panes.test.js
- TabManager
- overlay-focus.test.js
- CommandPaletteSavedTabTests
- AppOpenerTests
- .handleShortcut
- .handle
- Global Constraints
- .finalText
- PaneTitleBar
- NSRange
- .upload
- .setUpAIWatch
- AppControlFacade.swift
- .argv
- .parse
- .resolve
- .menu
- .dockIcon
- SavedTabStore
- .makeFacade
- SavedTab
- .refilter
- .build
- PtySessionLifecycleTests
- String
- QuikTermControl
- files.js
- FakeSocket
- .buildMenu
- GhosttyRuntime
- PaneContainer
- TabColor
- GhosttyDefaultsTests
- CommandStore
- RingBuffer
- RemotePaletteTests
- .ghosttyKeyText
- ShortcutTests
- .detect
- ControlIDRegistry
- .makeDelegate
- .dismiss
- ResizeHandleView
- paneDisplayTitle
- .testDragReordersTabs
- .openTab
- Mode
- .update
- ControlIDsTests
- addon-fit.js
- remote/package.json
- client/package.json
- NSBitmapImageRep
- .testHideOnAttachCanBeTurnedOff
- SmokeTests.swift
- Package.swift
- build-ghosttykit.sh
- NotificationPoster.swift
- Remote UI Parity — Design
- SSH Remote Paste — Design
- QuikTerm Control CLI — Design
- Global Constraints
- Global Constraints
- Name-Based Targeting for the QuikTerm Control CLI
- Global Constraints
- Global Constraints
- Edge
- XCTestCase
- TabBarPlacement
- Global Constraints
- .draw
- Remote Access — Known Limitations and Follow-Ups
- AIConfigTests
- .after
- v1.0.10.md
- v1.0.9.md
- .handleKeyEquivalent
- .encode
- PaneSplitView
- .connect
- QuikConfig.swift
- .finalText
- ClipboardPasteTests
- PtySessionLifecycleTests
- .webView
- .run
- SystemDefaultsTests
- .remoteVisibleTabs
- .split
- .testSwitchingToABrowserPaneMovesFocusOffTheOldView
- PaneBrowserAccessor.swift
- TabCustomNameTests
- AppControlFacade.swift

## God Nodes (most connected - your core abstractions)
1. `AppDelegate` - 144 edges
2. `ControlFailure` - 125 edges
3. `PtySession` - 102 edges
4. `RemoteBroker` - 98 edges
5. `GhosttySurfaceView` - 78 edges
6. `TabManager` - 72 edges
7. `BrowserPaneView` - 68 edges
8. `XCTest` - 67 edges
9. `CommandPaletteView` - 65 edges
10. `QuikTermCore` - 62 edges

## Surprising Connections (you probably didn't know these)
- `BrowserCLIRoutingTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/BrowserCLITests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `ControlRouterTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/ControlRouterTests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `RemoteTransferArgsTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `RemoteTransferUploadTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `mountTabWithTerminals()` --calls--> `createPaneManager()`  [EXTRACTED]
  Tests/client/layout.test.js → Resources/remote/panes.js

## Import Cycles
- None detected.

## Communities (146 total, 19 thin omitted)

### Community 0 - "ConnectionHandler"
Cohesion: 0.05
Nodes (44): CryptoKit, DispatchQueue, Network, NWConnection, NWListener, HTTPRequest, Data, String (+36 more)

### Community 1 - "ControlServer"
Cohesion: 0.05
Nodes (41): sockaddr, sockaddr_un, socklen_t, ControlServer, ControlServerError, bind, chmod, listen (+33 more)

### Community 2 - "RemoteServerTests"
Cohesion: 0.08
Nodes (20): maskedClientFrame(), RawSocketClient, RemoteServerTests, ServerFakeFacade, Bool, Data, Int, Int32 (+12 more)

### Community 3 - "PtySession"
Cohesion: 0.06
Nodes (22): DispatchSourceProcess, DispatchSourceWrite, PtySession, PtySessionError, forkpty, listener, socketPathTooLong, Bool (+14 more)

### Community 4 - "remote-e2e.py"
Cohesion: 0.06
Nodes (54): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+46 more)

### Community 5 - "AIActivityMonitor"
Cohesion: 0.07
Nodes (25): mach_timebase_info_data_t, AIActivity, AIActivityMonitor, AIPaneState, AIProcess, Info, Phase, busy (+17 more)

### Community 6 - "RemoteBroker"
Cohesion: 0.10
Nodes (12): RemoteBroker, Frame, binary, text, RemoteBrokerTests, Data, StaticString, TimeInterval (+4 more)

### Community 7 - "PaneLayoutSession"
Cohesion: 0.10
Nodes (24): DispatchWorkItem, FileManager, Tab, Key, leaf, split, Leaf, PaneLayoutSession (+16 more)

### Community 8 - "RemoteServerMessage"
Cohesion: 0.05
Nodes (43): Decodable, Encodable, CodingKeys, color, detail, id, name, FsEntry (+35 more)

### Community 9 - ".parse"
Cohesion: 0.14
Nodes (5): CustomStringConvertible, ConfigError, invalidValue, Double, QuikConfigTests

### Community 10 - "FileBrowserView"
Cohesion: 0.08
Nodes (23): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+15 more)

### Community 11 - "QuikPathsTests"
Cohesion: 0.14
Nodes (9): OverrideRejection, controlSocketPathTooLong, notAbsolute, QuikPaths, Int, String, URL, QuikPathsTests (+1 more)

### Community 12 - "TabInfo"
Cohesion: 0.10
Nodes (24): Codable, CodingKey, ControlCodec, ControlErrorCode, ambiguous, badRequest, notFound, paneBusy (+16 more)

### Community 13 - "TabItemView"
Cohesion: 0.07
Nodes (29): NSLayoutConstraint, NSCoder, NSWindow, Bool, NSResponder, Bool, TabBarPlacement, bottom (+21 more)

### Community 14 - "app.js"
Cohesion: 0.07
Nodes (38): appEl, applyLatchedCtrl(), closeOverlay(), createTerminal(), filesState, fillFiles(), fillPalette(), fitAll() (+30 more)

### Community 15 - "XCTest"
Cohesion: 0.09
Nodes (3): QuikTermControl, QuikTermCore, XCTest

### Community 16 - "Connection"
Cohesion: 0.16
Nodes (12): Connection, ReplayGate, SessionAttachment, Stream, Bool, Data, ObjectIdentifier, String (+4 more)

### Community 17 - "CommandPaletteView"
Cohesion: 0.14
Nodes (13): NSTextField, PaletteAction, PaletteEntry, bookmark, command, openTab, saveTab, PaletteRowView (+5 more)

### Community 18 - "AppControlFacade"
Cohesion: 0.12
Nodes (10): AppControlFacade, Bool, Int, NSView, ObjectIdentifier, Result, Set, String (+2 more)

### Community 20 - "CLICommandTests"
Cohesion: 0.10
Nodes (9): Array, CLICommand, CLIInvocation, CLIParseError, Bool, Result, String, CLICommandTests (+1 more)

### Community 21 - ".newTab"
Cohesion: 0.15
Nodes (5): FocusView, Bool, NSView, String, TabManagerTests

### Community 22 - "AppDelegate"
Cohesion: 0.08
Nodes (13): NSApplication, NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, AppDelegate, Any, Bool, NSMenu (+5 more)

### Community 23 - "HelpView"
Cohesion: 0.10
Nodes (13): HelpView, Section, Bool, NSAttributedString, NSCoder, NSEvent, NSRect, String (+5 more)

### Community 24 - "RemoteAuth"
Cohesion: 0.14
Nodes (10): RemoteAuth, Bool, Date, Int, String, TimeInterval, URL, RemoteAuthTests (+2 more)

### Community 25 - "PanelController"
Cohesion: 0.11
Nodes (9): RemoteServeBaseCache, String, URL, AppDelegateOwnRemoteTests, OwnRemoteServeBaseSeedTests, RemoteServeBaseCacheTests, String, Tab (+1 more)

### Community 26 - "XCTestCase"
Cohesion: 0.18
Nodes (8): CLIOutput, Bool, Int32, String, ControlData, ControlResponse, CLIOutputTests, ControlProtocolTests

### Community 27 - "CommandPaletteViewTests"
Cohesion: 0.16
Nodes (5): NSControl, NSTextView, Selector, CommandPaletteBookmarkTests, Selector

### Community 28 - "RemoteServeRegistrarTests"
Cohesion: 0.12
Nodes (15): Outcome, alreadyServed, disabled, failed, noCLI, registered, RemoteServeRegistrar, Bool (+7 more)

### Community 29 - "ControlFailure"
Cohesion: 0.17
Nodes (7): ControlFailure, String, PaletteFakeFacade, Bool, Int, Result, String

### Community 30 - "RemoteFakeFacade"
Cohesion: 0.13
Nodes (7): RemoteFakeFacade, Bool, Double, Int, Result, String, Void

### Community 32 - "GhosttySurfaceView"
Cohesion: 0.11
Nodes (11): ghostty_surface_t, NSTextInputClient, GhosttySurfaceView, Int, NSPasteboard, NSPoint, NSSize, pid_t (+3 more)

### Community 33 - "NSView"
Cohesion: 0.13
Nodes (7): PaneContainer, MainQueueScheduler, Double, Notification, NSView, Void, PanelContentView

### Community 34 - "Edge"
Cohesion: 0.07
Nodes (22): CaseIterable, CGRect, NSPanel, NSRunningApplication, NSScreen, NSWindowDelegate, Edge, bottom (+14 more)

### Community 35 - "render"
Cohesion: 0.14
Nodes (23): activeTab(), activeTabIndex(), cycleFocusedPane(), cycleTab(), focusedPaneFor(), layoutNodeFor(), markFocus(), paneAccentHex() (+15 more)

### Community 36 - "FakeFacade"
Cohesion: 0.17
Nodes (5): FakeFacade, Bool, Int, Result, String

### Community 37 - ".applicationDidFinishLaunching"
Cohesion: 0.09
Nodes (20): AI CLI notifications, Alternative: plain LAN, Build, Command palette, Config, Control CLI (for humans and AI agents), File browser, Keyboard shortcuts (browser) (+12 more)

### Community 38 - "RemotePublicURLTests"
Cohesion: 0.05
Nodes (27): LinkDestination, browserTab, external, LinkRouting, Bool, String, URL, RemotePublicURL (+19 more)

### Community 39 - ".parameters"
Cohesion: 0.14
Nodes (9): CommandFilter, CommandParameter, CommandTemplate, PaletteCommand, Bool, String, UUID, CommandFilterTests (+1 more)

### Community 40 - "SystemDefaultsTests"
Cohesion: 0.22
Nodes (6): QuikTermMain, Date, String, URL, CrashLogTests, URL

### Community 41 - "SSHDestination"
Cohesion: 0.15
Nodes (9): Error, Failure, RemoteTransfer, Bool, Int32, String, URL, Void (+1 more)

### Community 42 - "FilesFakeFacade"
Cohesion: 0.16
Nodes (5): FilesFakeFacade, Bool, Int, Result, String

### Community 43 - "shortcuts.js"
Cohesion: 0.19
Nodes (18): fillHelp(), renderHelp(), createShortcuts(), CTRL_PUNCTUATION, isModifierOnly(), KEY_CODES, leaderBytes(), leaderLabel() (+10 more)

### Community 44 - "Foundation"
Cohesion: 0.09
Nodes (8): Carbon.HIToolbox, Darwin, Foundation, Never, QuikTermMuxShared, fail(), String, TOMLKit

### Community 45 - "Equatable"
Cohesion: 0.15
Nodes (18): Equatable, CandidateInfo, ScreenChoice, mouse, ControlNameResolver, ResolvedTarget, pane, tab (+10 more)

### Community 46 - "HotkeySpec"
Cohesion: 0.15
Nodes (10): EventHandlerRef, EventHotKeyRef, HotkeySpec, Int, String, UInt32, HotkeyManager, Bool (+2 more)

### Community 47 - ".resolve"
Cohesion: 0.21
Nodes (3): ControlNameResolverTests, Result, String

### Community 48 - "NSEvent"
Cohesion: 0.22
Nodes (5): ghostty_input_mouse_button_e, ghostty_input_mouse_state_e, ghostty_input_mods_e, NSEvent, URL

### Community 49 - "ClipboardPasteTests"
Cohesion: 0.13
Nodes (9): ClipboardPaste, Item, Data, NSPasteboard, String, ClipboardPasteRemoteHelpersTests, ClipboardPasteTests, Data (+1 more)

### Community 50 - "PaneSplitView"
Cohesion: 0.12
Nodes (10): NSKeyValueObservation, BrowserPaneView, CGFloat, Int, BrowserPaneResponderTests, FocusableView, Bool, WebKit (+2 more)

### Community 51 - "layout.js"
Cohesion: 0.25
Nodes (17): applyRatios(), asLeaf(), asSplit(), clampRatio(), flexValue(), hasVisibleLeaf(), layoutRatios(), layoutStructure() (+9 more)

### Community 52 - "panes.test.js"
Cohesion: 0.14
Nodes (9): createPaneManager(), createStreamPool(), FakeDocument, makeElement(), fakeClient(), fakeTerminals(), setup(), tabA() (+1 more)

### Community 53 - "TabManager"
Cohesion: 0.24
Nodes (8): Identifiable, Bookmark, BookmarkStore, String, URL, UUID, BookmarkStoreTests, URL

### Community 54 - "overlay-focus.test.js"
Cohesion: 0.23
Nodes (12): caretOf(), focusField(), buildSections(), clampIndex(), filterEntries(), flattenSections(), paletteRunMessage(), renderPalette() (+4 more)

### Community 55 - "CommandPaletteSavedTabTests"
Cohesion: 0.21
Nodes (5): CommandPaletteSavedTabTests, NSEvent, Selector, String, UInt16

### Community 56 - "AppOpenerTests"
Cohesion: 0.14
Nodes (6): Int, NSEvent, NSEvent, String, Tab, UInt16

### Community 57 - ".handleShortcut"
Cohesion: 0.39
Nodes (3): ShortcutTests, NSEvent, UInt16

### Community 58 - ".handle"
Cohesion: 0.30
Nodes (8): AnyObject, AppFacade, ControlScheduling, ControlRouter, Double, Result, String, Void

### Community 59 - "Global Constraints"
Cohesion: 0.11
Nodes (18): Global Constraints, Plan Self-Review (performed while writing), Remote Access Implementation Plan, Task 10: HTTP request parsing + WebSocket codec, Task 11: Remote protocol messages, Task 12: RemoteBroker + facade session lookup, Task 13: Static web client, Task 14: RemoteServer — NWListener, HTTP static, WS bridge (+10 more)

### Community 60 - ".finalText"
Cohesion: 0.21
Nodes (5): PeerTokenURL, Bool, String, URL, PeerTokenURLTests

### Community 61 - "PaneTitleBar"
Cohesion: 0.05
Nodes (33): PaneContainer, Bool, NSCoder, String, Void, PaneTitleBar, Bool, CGFloat (+25 more)

### Community 62 - "NSRange"
Cohesion: 0.18
Nodes (5): NSRange, NSRangePointer, Any, NSAttributedString, NSRect

### Community 63 - ".upload"
Cohesion: 0.24
Nodes (7): Runner, Result, FakeRunner, RemoteTransferUploadTests, Int32, String, Void

### Community 64 - ".setUpAIWatch"
Cohesion: 0.13
Nodes (12): NSObject, NotificationPoster, Bool, String, UUID, Void, UNNotification, UNNotificationPresentationOptions (+4 more)

### Community 65 - "AppControlFacade.swift"
Cohesion: 0.11
Nodes (18): Architecture, Bookmarks and peer tokens, Browser Tab — Design, Changed, Control, Corrections found during implementation, Error handling, Goal (+10 more)

### Community 66 - ".argv"
Cohesion: 0.11
Nodes (18): Global Constraints, Remote UI Parity Implementation Plan, Self-Review, Task 10: Multi-pane terminals, Task 11: Shortcuts and iOS accessory row, Task 12: Help overlay, Task 13: Command palette overlay, Task 14: File browser overlay (+10 more)

### Community 67 - ".parse"
Cohesion: 0.23
Nodes (5): SSHDestination, pid_t, Set, String, SSHDestinationTests

### Community 68 - ".resolve"
Cohesion: 0.24
Nodes (3): FilePathClickTests, Set, String

### Community 69 - ".menu"
Cohesion: 0.22
Nodes (5): UInt16, PtySessionWinsizeTests, StaticString, UInt, UInt16

### Community 70 - ".dockIcon"
Cohesion: 0.13
Nodes (14): Browser Tab Implementation Plan, Deviation from the spec (deliberate, please note), File Structure, Global Constraints, Self-Review, Task 1: Bookmark model and store, Task 2: Split a peer token out of a URL, Task 3: Keychain store for peer tokens (+6 more)

### Community 71 - "SavedTabStore"
Cohesion: 0.20
Nodes (8): SavedTab, SavedTabStore, String, URL, UUID, SavedBrowserTabPaletteEndsTests, SavedTabStoreTests, URL

### Community 72 - ".makeFacade"
Cohesion: 0.29
Nodes (3): RemoteFilesFacadeTests, URL, Void

### Community 73 - "SavedTab"
Cohesion: 0.16
Nodes (9): NSTextFieldDelegate, NSVisualEffectView, CommandPaletteView, FlippedContentView, FlippedEffectView, PaletteHeaderView, Bool, CGFloat (+1 more)

### Community 74 - ".refilter"
Cohesion: 0.14
Nodes (3): Notification, CommandPaletteActionTests, String

### Community 75 - ".build"
Cohesion: 0.21
Nodes (5): ShellEnvironment, Bool, String, URL, ShellEnvironmentTests

### Community 76 - "PtySessionLifecycleTests"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 77 - "String"
Cohesion: 0.16
Nodes (6): ghostty_input_key_s, NSDraggingInfo, NSDragOperation, NSCoder, String, Void

### Community 78 - "QuikTermControl"
Cohesion: 0.18
Nodes (5): AppOpener, Bool, String, URL, AppOpenerTests

### Community 79 - "files.js"
Cohesion: 0.36
Nodes (9): renderFilesOverlay(), activateMessage(), buildRows(), clampIndex(), joinPath(), parentListMessage(), renderFiles(), sortEntries() (+1 more)

### Community 80 - "FakeSocket"
Cohesion: 0.23
Nodes (3): connect(), readToken(), FakeSocket

### Community 81 - ".buildMenu"
Cohesion: 0.23
Nodes (8): action, CoalescingTrigger, TimeInterval, Void, CoalescingTriggerTests, ManualClock, TimeInterval, Void

### Community 82 - "GhosttyRuntime"
Cohesion: 0.18
Nodes (10): ghostty_action_s, ghostty_app_t, ghostty_target_s, GhosttyError, appFailed, configFailed, GhosttyRuntime, GhosttyRuntimeDelegate (+2 more)

### Community 83 - "PaneContainer"
Cohesion: 0.33
Nodes (3): BrowserCLIFacadeTests, Bool, URL

### Community 84 - "TabColor"
Cohesion: 0.22
Nodes (6): ForegroundCommand, pid_t, Set, String, UInt64, ForegroundCommandTests

### Community 85 - "GhosttyDefaultsTests"
Cohesion: 0.31
Nodes (5): BrowserCLIRoutingTests, String, ManualScheduler, Double, Void

### Community 86 - "CommandStore"
Cohesion: 0.25
Nodes (4): CommandStore, URL, RemotePaletteEntriesDestructiveActionsTests, URL

### Community 87 - "RingBuffer"
Cohesion: 0.36
Nodes (4): RingBuffer, Data, Int, RingBufferTests

### Community 88 - "RemotePaletteTests"
Cohesion: 0.12
Nodes (16): Global Constraints, QuikTerm Implementation Plan, Task 10: Tabs — model (TDD), tab bar UI, shortcuts, Task 11: Session persistence wiring, Task 12: Auto-hide on focus loss + pin, Task 13: Drag resize, Task 14: Menu polish — edge picker, reload config, error badge, launch at login, README, Task 1: Repo scaffold + GhosttyKit build (+8 more)

### Community 90 - "ShortcutTests"
Cohesion: 0.12
Nodes (16): App shell (`App/`), Components, Config (`Config/`), Data flow, Error handling, Ghostty wrapper (`Ghostty/`), Goals, Non-goals (v1) (+8 more)

### Community 91 - ".detect"
Cohesion: 0.36
Nodes (3): SSHDetectTests, pid_t, String

### Community 92 - "ControlIDRegistry"
Cohesion: 0.46
Nodes (4): Object, ControlIDRegistry, String, WeakBox

### Community 94 - ".dismiss"
Cohesion: 0.22
Nodes (4): String, URL, URLBarInput, URLBarInputTests

### Community 95 - "ResizeHandleView"
Cohesion: 0.29
Nodes (4): ResizeHandleView, CGFloat, NSEvent, Void

### Community 96 - "paneDisplayTitle"
Cohesion: 0.31
Nodes (3): paneDisplayTitle(), String, PaneTitleTests

### Community 98 - ".openTab"
Cohesion: 0.24
Nodes (3): InMemoryPeerTokenStore, BrowserTabModelTests, InMemoryPeerTokenStoreTests

### Community 99 - "Mode"
Cohesion: 0.33
Nodes (6): Mode, edit, list, params, saveTab, UUID

### Community 100 - ".update"
Cohesion: 0.16
Nodes (5): PaneInfo, TabInfo, RemoteAddressabilityTests, RemoteVisibilityTests, String

### Community 103 - "remote/package.json"
Cohesion: 0.40
Nodes (4): description, name, private, type

### Community 104 - "client/package.json"
Cohesion: 0.40
Nodes (4): description, name, private, type

### Community 105 - "NSBitmapImageRep"
Cohesion: 0.14
Nodes (13): Global Constraints, QuikTerm Control CLI Implementation Plan, Self-Review Notes, Task 10: End-to-end smoke test (manual, scripted), Task 1: QuikTermControl target + protocol types, Task 2: CLI argv → request mapping, Task 3: CLI output formatting + exit codes, Task 4: Stable ID registry (+5 more)

### Community 107 - "SmokeTests.swift"
Cohesion: 0.33
Nodes (4): Security, KeychainPeerTokenStore, Any, String

### Community 110 - "NotificationPoster.swift"
Cohesion: 0.15
Nodes (12): Architecture: SessionMux, Constraint that shaped the design, Error handling, Goal, Knock-on changes, Protocol (v1, versioned), Remote Access — Design, RemoteServer (+4 more)

### Community 111 - "Remote UI Parity — Design"
Cohesion: 0.15
Nodes (12): Client architecture, Error handling, Filesystem API, Goal, Multiplexed attach, Palette API, Problem, Protocol v2 (+4 more)

### Community 112 - "SSH Remote Paste — Design"
Cohesion: 0.17
Nodes (11): 1. `SSHSession` (new, detection), 2. `RemoteTransfer` (new, transfer), 3. `ClipboardPaste` integration, Architecture, Decisions (from brainstorming), Error handling, Goal, Out of scope (+3 more)

### Community 113 - "QuikTerm Control CLI — Design"
Cohesion: 0.17
Nodes (11): Addressing, Architecture, Commands, Decisions made, Out of scope (v1), Protocol, Purpose, QuikTerm Control CLI — Design (+3 more)

### Community 114 - "Global Constraints"
Cohesion: 0.18
Nodes (10): Deviations / notes for implementers, Global Constraints, SSH Remote Paste Implementation Plan, Task 1: `SSHDestination` argv parsing, Task 2: ssh detection walk up the process tree, Task 3: `ClipboardPaste` refactor — expose items, local paths, substitution, Task 4: `RemoteTransfer` — argument builders, askpass, remote paths, Task 5: `RemoteTransfer.upload` — mkdir, scp, askpass retry (+2 more)

### Community 115 - "Global Constraints"
Cohesion: 0.18
Nodes (10): Global Constraints, Per-Pane Title Strip + Colors Implementation Plan, Self-Review, Task 1: `paneDisplayTitle` pure title resolution, Task 2: Extract shared `TabColorMenu`, Task 3: Persist pane title + color in `PaneLayoutSession`, Task 4: `PaneTitleBar` view, Task 5: `PaneContainer` wrapper (+2 more)

### Community 116 - "Name-Based Targeting for the QuikTerm Control CLI"
Cohesion: 0.18
Nodes (10): Architecture (approach A: server-side resolution), CLI grammar changes, Documentation, Goal, Matching rules, Name-Based Targeting for the QuikTerm Control CLI, Outcomes, Structured candidates for JSON consumers (+2 more)

### Community 117 - "Global Constraints"
Cohesion: 0.22
Nodes (8): Global Constraints, Name-Based CLI Targeting Implementation Plan, Task 1: Protocol additions — `ambiguous` code, `CandidateInfo`, `ControlData.candidates`, Task 2: `ControlNameResolver` — pure name → id resolution, Task 3: CLI grammar — accept bare names and paths, Task 4: Router integration — resolve names before dispatch, Task 5: CLI output — render candidates in text mode, Task 6: Documentation and final suite

### Community 118 - "Global Constraints"
Cohesion: 0.22
Nodes (8): Global Constraints, Remote UX Fixes Implementation Plan, Task 1: `resize_policy` config, Task 2: Enforce the resize policy, Task 3: Ship edge, pane titles and leader key to the client, Task 4: Leader-key shortcuts, Task 5: Vertical tab strip and pane headers, Task 6: Docs and end-to-end

### Community 119 - "Edge"
Cohesion: 0.18
Nodes (7): PaneDimOverlay, PaneFocusRing, Bool, NSPoint, NSView, String, Tab

### Community 120 - "XCTestCase"
Cohesion: 0.09
Nodes (3): AppKit, GhosttyKit, ServiceManagement

### Community 121 - "TabBarPlacement"
Cohesion: 0.22
Nodes (7): NSView, paneCustomTitle(), Void, TabManager, FakeTitledView, RemoteSessionsPayloadTests, String

### Community 122 - "Global Constraints"
Cohesion: 0.33
Nodes (5): Global Constraints, Remote Keybind Refit + Remote Splits Implementation Plan, Task 1 (Swift): `split` protocol message, Task 2 (client): rebind + split keys, Task 3: docs + verify

### Community 123 - ".draw"
Cohesion: 0.17
Nodes (10): NSBitmapImageRep, Int, write(), AppIcon, CGFloat, NSImage, NSRect, AppIconTests (+2 more)

### Community 124 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

### Community 126 - ".after"
Cohesion: 0.13
Nodes (3): String, URL, BrowserTabWiringTests

### Community 129 - ".handleKeyEquivalent"
Cohesion: 0.18
Nodes (5): CommandPaletteViewTests, PaletteSaveTabGateTests, Bool, NSEvent, UInt16

### Community 131 - "PaneSplitView"
Cohesion: 0.13
Nodes (14): NSSplitView, NSSplitViewDelegate, PaneDirection, down, left, right, up, PaneSplitView (+6 more)

### Community 133 - "QuikConfig.swift"
Cohesion: 0.29
Nodes (7): RemoteConfig, ResizePolicy, hiddenOnly, localWins, remoteWins, Bool, UInt16

### Community 134 - ".finalText"
Cohesion: 0.15
Nodes (9): RemotePaste, pid_t, Result, String, Void, RemotePasteTests, Result, String (+1 more)

### Community 136 - "PtySessionLifecycleTests"
Cohesion: 0.22
Nodes (8): Discoverability and Link Routing Implementation Plan, File Structure, Global Constraints, Self-Review, Task 1: Tab-switch chords in the tab label, Task 2: Menu and palette parity, Task 3: CLI browser verbs, Task 4: Terminal link routing

### Community 137 - ".webView"
Cohesion: 0.11
Nodes (13): Bool, NSCoder, String, URL, Void, WKFrameInfo, WKNavigation, WKNavigationAction (+5 more)

### Community 138 - ".run"
Cohesion: 0.22
Nodes (8): 1. Tab-switch chords in the tab label, 2. Menu and palette parity, 3. CLI browser verbs, 4. Terminal link routing, Discoverability and Link Routing — Design, Goal, Out of scope, Problem

### Community 139 - "SystemDefaultsTests"
Cohesion: 0.28
Nodes (4): UserDefaults, String, UserDefaults, SystemDefaultsTests

### Community 141 - ".split"
Cohesion: 0.36
Nodes (3): MenuPaletteParityTests, Bool, String

### Community 145 - "PaneBrowserAccessor.swift"
Cohesion: 0.50
Nodes (3): NSView, Bool, Tab

### Community 146 - "TabCustomNameTests"
Cohesion: 0.20
Nodes (6): CommandPaletteIntegrationTests, CommandStoreTests, URL, TabCustomNameTests, SmokeTests, XCTestCase

## Knowledge Gaps
- **366 isolated node(s):** `PackageDescription`, `token`, `appEl`, `tabsEl`, `switcherEl` (+361 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **19 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `AppDelegate` connect `AppDelegate` to `ConnectionHandler`, `ControlServer`, `AIActivityMonitor`, `PaneLayoutSession`, `ClipboardPasteTests`, `FileBrowserView`, `.split`, `AppControlFacade`, `.newTab`, `HelpView`, `PanelController`, `NSView`, `Edge`, `RemotePublicURLTests`, `.parameters`, `SystemDefaultsTests`, `HotkeySpec`, `PaneSplitView`, `TabManager`, `AppOpenerTests`, `.handleShortcut`, `.handle`, `.setUpAIWatch`, `SavedTabStore`, `SavedTab`, `.buildMenu`, `GhosttyRuntime`, `CommandStore`, `.makeDelegate`, `SmokeTests.swift`, `XCTestCase`, `TabBarPlacement`, `.after`?**
  _High betweenness centrality (0.135) - this node is a cross-community bridge._
- **Why does `PtySession` connect `PtySession` to `GhosttySurfaceView`, `NSView`, `ConnectionHandler`, `ControlServer`, `FakeFacade`, `.menu`, `RemoteBroker`, `RemoteServerTests`, `.testHideOnAttachCanBeTurnedOff`, `FilesFakeFacade`, `Foundation`, `Connection`, `AppControlFacade`, `RingBuffer`, `RemoteAuth`, `ControlFailure`, `RemoteFakeFacade`?**
  _High betweenness centrality (0.079) - this node is a cross-community bridge._
- **Why does `GhosttySurfaceView` connect `GhosttySurfaceView` to `.setUpAIWatch`, `NSView`, `.testDragReordersTabs`, `.ghosttyKeyText`, `PtySession`, `AIActivityMonitor`, `String`, `.testSwitchingToABrowserPaneMovesFocusOffTheOldView`, `NSEvent`, `AppControlFacade`, `GhosttyRuntime`, `AppDelegate`, `NSRange`, `XCTestCase`, `TabBarPlacement`, `PaneTitleBar`, `.after`?**
  _High betweenness centrality (0.072) - this node is a cross-community bridge._
- **Are the 30 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `BookmarkStore`) actually correct?**
  _`AppDelegate` has 30 INFERRED edges - model-reasoned connections that need verification._
- **Are the 19 inferred relationships involving `PtySession` (e.g. with `.applicationDidFinishLaunching()` and `DispatchQueue`) actually correct?**
  _`PtySession` has 19 INFERRED edges - model-reasoned connections that need verification._
- **Are the 55 inferred relationships involving `RemoteBroker` (e.g. with `.attach()` and `.handleBinary()`) actually correct?**
  _`RemoteBroker` has 55 INFERRED edges - model-reasoned connections that need verification._
- **What connects `PackageDescription`, `token`, `appEl` to the rest of the system?**
  _366 weakly-connected nodes found - possible documentation gaps or missing edges._