# Graph Report - quik-term  (2026-08-04)

## Corpus Check
- 230 files · ~323,043 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 4482 nodes · 11995 edges · 198 communities (177 shown, 21 thin omitted)
- Extraction: 86% EXTRACTED · 14% INFERRED · 0% AMBIGUOUS · INFERRED: 1695 edges (avg confidence: 0.8)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `52b20c5c`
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
- .snapshotSession
- .remoteVisibleTabs
- .split
- .menu
- .buildMenu
- PaneContainer
- PaneBrowserAccessor.swift
- TabColor
- WSTestClient
- AppControlFacade.swift
- .makeDelegate
- SystemDefaultsTests
- .connect
- String
- Error
- HotkeyManager
- .testHideOnAttachCanBeTurnedOff
- .remoteVisibleTabs
- .withSockaddr
- v1.1.0
- TabChordTests
- v1.1.0.md
- BrowserToolbarTests
- .decode
- RemoteServer.swift
- Int
- .parse
- .closeTab
- CodingKeys
- .testHideOnAttachCanBeTurnedOff
- SmokeTests.swift
- .openSavedTab
- TabBarPlacement
- .ghosttyScrollMods
- .tab
- Int
- .draw
- Phase
- TabCustomNameTests
- .makeFacade
- .buildMenu
- Raw
- SmokeTests.swift
- RemotePaneSurfaceTests
- SystemDefaultsTests
- .handle
- HotkeyManager
- StubPeer
- RemotePaletteTests
- BrowserToolbarTests
- UnpairedPeerSender
- .resizeActiveDivider
- SmokeTests.swift
- Mode
- .parse
- ForegroundSource
- AppControlFacade.swift
- .deliver
- .facade

## God Nodes (most connected - your core abstractions)
1. `AppDelegate` - 219 edges
2. `ControlFailure` - 207 edges
3. `PtySession` - 121 edges
4. `RemoteBroker` - 120 edges
5. `TabManager` - 98 edges
6. `GhosttySurfaceView` - 92 edges
7. `XCTest` - 85 edges
8. `QuikTermCore` - 80 edges
9. `TabInfo` - 76 edges
10. `BrowserPaneView` - 72 edges

## Surprising Connections (you probably didn't know these)
- `RemoteMirroredWriteGuardTests` --calls--> `PaletteCommand`  [INFERRED]
  Tests/QuikTermTests/RemoteMirroredWriteGuardTests.swift → Sources/QuikTermCore/Commands/CommandStore.swift
- `BrowserCLIRoutingTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/BrowserCLITests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `ControlRouterTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/ControlRouterTests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `RemoteTransferArgsTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `RemoteTransferUploadTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift

## Import Cycles
- None detected.

## Communities (198 total, 21 thin omitted)

### Community 0 - "ConnectionHandler"
Cohesion: 0.12
Nodes (17): HTTPRequest, String, ConnectionHandler, RemoteServer, AnyObject, Bool, Data, DispatchQueue (+9 more)

### Community 1 - "ControlServer"
Cohesion: 0.13
Nodes (16): ControlServer, ControlServerError, bind, chmod, listen, pathTooLong, socket, DispatchSourceRead (+8 more)

### Community 2 - "RemoteServerTests"
Cohesion: 0.08
Nodes (21): maskedClientFrame(), RawSocketClient, RemoteServerTests, ServerFakeFacade, Bool, Data, Double, Int (+13 more)

### Community 3 - "PtySession"
Cohesion: 0.06
Nodes (27): DispatchSourceProcess, PtySession, PtySessionError, forkpty, listener, socketPathTooLong, Bool, Data (+19 more)

### Community 4 - "remote-e2e.py"
Cohesion: 0.06
Nodes (54): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+46 more)

### Community 5 - "AIActivityMonitor"
Cohesion: 0.05
Nodes (31): mach_timebase_info_data_t, AIActivity, AIActivityMonitor, AIPaneState, AIProcess, Info, Phase, busy (+23 more)

### Community 6 - "RemoteBroker"
Cohesion: 0.12
Nodes (11): RemoteBroker, Frame, binary, text, RemoteBrokerTests, Data, StaticString, TimeInterval (+3 more)

### Community 7 - "PaneLayoutSession"
Cohesion: 0.19
Nodes (8): SessionState, SessionStore, DispatchWorkItem, TimeInterval, URL, TabSession, SessionStoreTests, URL

### Community 8 - "RemoteServerMessage"
Cohesion: 0.09
Nodes (20): RemoteClientMessage, attach, auth, closeTab, createTab, detach, fsCd, fsList (+12 more)

### Community 10 - "FileBrowserView"
Cohesion: 0.08
Nodes (23): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+15 more)

### Community 11 - "QuikPathsTests"
Cohesion: 0.13
Nodes (10): QuikTermMain, Date, String, URL, UserDefaults, CrashLogTests, URL, String (+2 more)

### Community 12 - "TabInfo"
Cohesion: 0.11
Nodes (16): Key, leaf, split, LayoutNode, leaf, split, Leaf, PaneInfo (+8 more)

### Community 13 - "TabItemView"
Cohesion: 0.07
Nodes (11): FakePaneFactory, Harness, Double, Int, String, RemoteTabControllerTests, Bool, Int (+3 more)

### Community 14 - "app.js"
Cohesion: 0.07
Nodes (38): appEl, applyLatchedCtrl(), closeOverlay(), createTerminal(), filesState, fillFiles(), fillPalette(), fitAll() (+30 more)

### Community 15 - "XCTest"
Cohesion: 0.07
Nodes (4): QuikTermControl, QuikTermCore, QuikTermMuxShared, XCTest

### Community 16 - "Connection"
Cohesion: 0.15
Nodes (12): AppFacade, Connection, ReplayGate, Stream, Bool, Data, Double, String (+4 more)

### Community 17 - "CommandPaletteView"
Cohesion: 0.12
Nodes (14): NSTextFieldDelegate, NSVisualEffectView, CommandPaletteView, FlippedContentView, FlippedEffectView, PaletteHeaderView, PaletteRowView, Bool (+6 more)

### Community 18 - "AppControlFacade"
Cohesion: 0.09
Nodes (13): AppControlFacade, paneCustomTitle(), Bool, Double, Int, NSView, ObjectIdentifier, Result (+5 more)

### Community 20 - "CLICommandTests"
Cohesion: 0.10
Nodes (9): Array, CLICommand, CLIInvocation, CLIParseError, Bool, Result, String, CLICommandTests (+1 more)

### Community 21 - ".newTab"
Cohesion: 0.13
Nodes (5): FocusView, Bool, NSView, String, TabManagerTests

### Community 22 - "AppDelegate"
Cohesion: 0.11
Nodes (15): PeerStatusLineView, PlaceholderPaneView, RemoteTabHost, Bool, CGFloat, Data, NSCoder, NSPoint (+7 more)

### Community 23 - "HelpView"
Cohesion: 0.20
Nodes (15): CryptoKit, Frame, Bool, Data, WebSocketCodec, WebSocketFrameDecoder, WSOpcode, binary (+7 more)

### Community 24 - "RemoteAuth"
Cohesion: 0.11
Nodes (11): RemoteAuth, Bool, Date, Int, String, TimeInterval, URL, RemoteAuthTests (+3 more)

### Community 25 - "PanelController"
Cohesion: 0.13
Nodes (15): UInt16, MirrorOperation, createPane, removePane, reshape, retitlePane, retitleTab, MirrorState (+7 more)

### Community 26 - "XCTestCase"
Cohesion: 0.13
Nodes (12): CLIOutput, Bool, Int32, String, CandidateInfo, ControlCodec, ControlData, ControlRequest (+4 more)

### Community 27 - "CommandPaletteViewTests"
Cohesion: 0.23
Nodes (3): FakeRenameClient, RemoteMutationTests, URL

### Community 28 - "RemoteServeRegistrarTests"
Cohesion: 0.12
Nodes (15): Outcome, alreadyServed, disabled, failed, noCLI, registered, RemoteServeRegistrar, Bool (+7 more)

### Community 29 - "ControlFailure"
Cohesion: 0.10
Nodes (8): PaletteFakeFacade, RemotePaletteEntriesDestructiveActionsTests, Bool, Double, Int, Result, String, URL

### Community 30 - "RemoteFakeFacade"
Cohesion: 0.14
Nodes (9): ControlFailure, String, RemoteFakeFacade, Bool, Double, Int, Result, String (+1 more)

### Community 32 - "GhosttySurfaceView"
Cohesion: 0.10
Nodes (13): ghostty_surface_t, NSTextInputClient, GhosttySurfaceView, Bool, Int, NSPasteboard, NSPoint, NSSize (+5 more)

### Community 33 - "NSView"
Cohesion: 0.08
Nodes (23): File Structure, Global Constraints, Phase A — Peer-side protocol, Phase B — Client side, Remote Tab Implementation Plan, Self-review notes, Task 10: `PeerStore`, and moving `PeerTokenStore`, Task 11: `RemoteTabController` — wiring a mirrored tab together (+15 more)

### Community 34 - "Edge"
Cohesion: 0.07
Nodes (18): NSApplication, NSPanel, NSRunningApplication, NSScreen, NSWindowDelegate, MainQueueScheduler, Bool, CGFloat (+10 more)

### Community 35 - "render"
Cohesion: 0.14
Nodes (23): activeTab(), activeTabIndex(), cycleFocusedPane(), cycleTab(), focusedPaneFor(), layoutNodeFor(), markFocus(), paneAccentHex() (+15 more)

### Community 36 - "FakeFacade"
Cohesion: 0.15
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
Cohesion: 0.13
Nodes (7): Bool, Data, String, UInt8, WebSocketClientCodec, String, WebSocketClientCodecTests

### Community 41 - "SSHDestination"
Cohesion: 0.16
Nodes (8): Failure, RemoteTransfer, Bool, Int32, String, URL, Void, RemoteTransferArgsTests

### Community 42 - "FilesFakeFacade"
Cohesion: 0.09
Nodes (8): FilesFakeFacade, RemoteFilesFacadeTests, Bool, Double, Int, Result, String, Void

### Community 43 - "shortcuts.js"
Cohesion: 0.19
Nodes (18): fillHelp(), renderHelp(), createShortcuts(), CTRL_PUNCTUATION, isModifierOnly(), KEY_CODES, leaderBytes(), leaderLabel() (+10 more)

### Community 44 - "Foundation"
Cohesion: 0.11
Nodes (7): Carbon.HIToolbox, Darwin, Foundation, Never, Security, fail(), String

### Community 45 - "Equatable"
Cohesion: 0.19
Nodes (14): ControlNameResolver, ResolvedTarget, pane, tab, ResolveFailure, ambiguous, badRequest, notFound (+6 more)

### Community 46 - "HotkeySpec"
Cohesion: 0.15
Nodes (10): EventHandlerRef, EventHotKeyRef, HotkeySpec, Int, String, UInt32, HotkeyManager, Bool (+2 more)

### Community 47 - ".resolve"
Cohesion: 0.21
Nodes (3): ControlNameResolverTests, Result, String

### Community 48 - "NSEvent"
Cohesion: 0.14
Nodes (7): ghostty_input_action_e, ghostty_input_mouse_button_e, ghostty_input_mouse_state_e, ghostty_input_scroll_mods_t, ghostty_input_mods_e, Int32, NSEvent

### Community 49 - "ClipboardPasteTests"
Cohesion: 0.17
Nodes (7): ClipboardPaste, Item, Data, NSPasteboard, String, ClipboardPasteRemoteHelpersTests, NSPasteboard

### Community 50 - "PaneSplitView"
Cohesion: 0.12
Nodes (7): RenameFakeFacade, Bool, Double, Int, Result, String, Void

### Community 51 - "layout.js"
Cohesion: 0.25
Nodes (17): applyRatios(), asLeaf(), asSplit(), clampRatio(), flexValue(), hasVisibleLeaf(), layoutRatios(), layoutStructure() (+9 more)

### Community 52 - "panes.test.js"
Cohesion: 0.14
Nodes (9): createPaneManager(), createStreamPool(), FakeDocument, makeElement(), fakeClient(), fakeTerminals(), setup(), tabA() (+1 more)

### Community 53 - "TabManager"
Cohesion: 0.11
Nodes (17): AnyObject, PeerSending, PeerStreamPool, Set, UInt8, RemoteTabController, RemoteTabPaneFactory, Bool (+9 more)

### Community 54 - "overlay-focus.test.js"
Cohesion: 0.23
Nodes (12): caretOf(), focusField(), buildSections(), clampIndex(), filterEntries(), flattenSections(), paletteRunMessage(), renderPalette() (+4 more)

### Community 55 - "CommandPaletteSavedTabTests"
Cohesion: 0.12
Nodes (15): RemotePaneSession, RemotePaneSessionError, listener, socketPathTooLong, Bool, Data, DispatchSourceRead, DispatchSourceWrite (+7 more)

### Community 56 - "AppOpenerTests"
Cohesion: 0.11
Nodes (18): Architecture, Deferred, Error handling, Goal, `gridPriority`, Hiding from this Mac's own remotes, Mirror model, `muxSession` stays nil (+10 more)

### Community 57 - ".handleShortcut"
Cohesion: 0.16
Nodes (13): MuxFrame, data, MuxFrameCodec, MuxFrameDecoder, Data, UInt16, UInt32, RelayLoop (+5 more)

### Community 58 - ".handle"
Cohesion: 0.24
Nodes (3): FilePathClickTests, Set, String

### Community 59 - "Global Constraints"
Cohesion: 0.11
Nodes (18): Global Constraints, Plan Self-Review (performed while writing), Remote Access Implementation Plan, Task 10: HTTP request parsing + WebSocket codec, Task 11: Remote protocol messages, Task 12: RemoteBroker + facade session lookup, Task 13: Static web client, Task 14: RemoteServer — NWListener, HTTP static, WS bridge (+10 more)

### Community 60 - ".finalText"
Cohesion: 0.20
Nodes (5): PeerTokenURL, Bool, String, URL, PeerTokenURLTests

### Community 61 - "PaneTitleBar"
Cohesion: 0.18
Nodes (8): PaneTitleBar, CGFloat, NSCoder, NSEvent, NSMenu, NSRect, Void, PaneTitleBarTests

### Community 62 - "NSRange"
Cohesion: 0.18
Nodes (5): NSRange, NSRangePointer, Any, NSAttributedString, NSRect

### Community 63 - ".upload"
Cohesion: 0.24
Nodes (7): Runner, Result, FakeRunner, RemoteTransferUploadTests, Int32, String, Void

### Community 64 - ".setUpAIWatch"
Cohesion: 0.12
Nodes (17): CodingKey, FileManager, Tab, Key, leaf, split, Leaf, PaneLayoutSession (+9 more)

### Community 65 - "AppControlFacade.swift"
Cohesion: 0.11
Nodes (18): Architecture, Bookmarks and peer tokens, Browser Tab — Design, Changed, Control, Corrections found during implementation, Error handling, Goal (+10 more)

### Community 66 - ".argv"
Cohesion: 0.11
Nodes (18): Global Constraints, Remote UI Parity Implementation Plan, Self-Review, Task 10: Multi-pane terminals, Task 11: Shortcuts and iOS accessory row, Task 12: Help overlay, Task 13: Command palette overlay, Task 14: File browser overlay (+10 more)

### Community 67 - ".parse"
Cohesion: 0.21
Nodes (5): SSHDestination, pid_t, Set, String, SSHDestinationTests

### Community 68 - ".resolve"
Cohesion: 0.15
Nodes (10): PtySessionTests, Locked, RemotePaneSessionTests, Bool, Data, Int32, String, T (+2 more)

### Community 69 - ".menu"
Cohesion: 0.14
Nodes (4): PeerFakeFacade, Bool, Result, String

### Community 70 - ".dockIcon"
Cohesion: 0.13
Nodes (14): Browser Tab Implementation Plan, Deviation from the spec (deliberate, please note), File Structure, Global Constraints, Self-Review, Task 1: Bookmark model and store, Task 2: Split a peer token out of a URL, Task 3: Keychain store for peer tokens (+6 more)

### Community 71 - "SavedTabStore"
Cohesion: 0.22
Nodes (5): RemoteTabRestoreTests, Int, String, Tab, URL

### Community 72 - ".makeFacade"
Cohesion: 0.23
Nodes (4): PeerStore, URL, PeerStoreTests, URL

### Community 73 - "SavedTab"
Cohesion: 0.16
Nodes (4): AppDelegateOwnRemoteTests, OwnRemoteServeBaseSeedTests, String, Tab

### Community 74 - ".refilter"
Cohesion: 0.18
Nodes (3): Notification, CommandPaletteActionTests, String

### Community 75 - ".build"
Cohesion: 0.16
Nodes (10): NSSplitView, NSSplitViewDelegate, Double, PaneSplitView, Bool, CGFloat, Int, NSCoder (+2 more)

### Community 76 - "PtySessionLifecycleTests"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 77 - "String"
Cohesion: 0.11
Nodes (7): GridPriorityFakeFacade, Bool, Double, Int, Result, String, Void

### Community 78 - "QuikTermControl"
Cohesion: 0.11
Nodes (20): ControlScheduling, Endpoint, PeerClient, QueueScheduler, State, connecting, live, refused (+12 more)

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
Cohesion: 0.24
Nodes (7): ghostty_action_s, ghostty_app_t, ghostty_target_s, GhosttyRuntime, GhosttyRuntimeDelegate, Bool, ghostty_config_t

### Community 83 - "PaneContainer"
Cohesion: 0.33
Nodes (3): BrowserCLIFacadeTests, Bool, URL

### Community 84 - "TabColor"
Cohesion: 0.17
Nodes (7): Section, NSAttributedString, String, HelpViewTests, NSEvent, String, UInt16

### Community 85 - "GhosttyDefaultsTests"
Cohesion: 0.31
Nodes (5): BrowserCLIRoutingTests, String, ManualScheduler, Double, Void

### Community 86 - "CommandStore"
Cohesion: 0.23
Nodes (8): Identifiable, Bookmark, BookmarkStore, String, URL, UUID, BookmarkStoreTests, URL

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
Cohesion: 0.19
Nodes (7): BrowserToolbarTests, String, CommandPaletteIntegrationTests, ControlIDsTests, Thing, SmokeTests, XCTestCase

### Community 92 - "ControlIDRegistry"
Cohesion: 0.46
Nodes (4): Object, ControlIDRegistry, String, WeakBox

### Community 93 - ".makeDelegate"
Cohesion: 0.19
Nodes (3): String, URL, BrowserOwnRemoteRefusalTests

### Community 94 - ".dismiss"
Cohesion: 0.22
Nodes (4): String, URL, URLBarInput, URLBarInputTests

### Community 95 - "ResizeHandleView"
Cohesion: 0.08
Nodes (23): Entry, addPeer, newTab, peer, peerTab, NewPeerTab, ambiguous, identified (+15 more)

### Community 96 - "paneDisplayTitle"
Cohesion: 0.31
Nodes (3): paneDisplayTitle(), String, PaneTitleTests

### Community 98 - ".openTab"
Cohesion: 0.33
Nodes (4): CommandStore, URL, CommandStoreTests, URL

### Community 99 - "Mode"
Cohesion: 0.20
Nodes (8): NSColor, NSImage, NSMenu, NSMenuItem, Void, TabColorMenu, Target, TabColorMenuTests

### Community 100 - ".update"
Cohesion: 0.26
Nodes (5): RemoteGridPriorityTests, StaticString, UInt, UInt16, UInt8

### Community 101 - "ControlIDsTests"
Cohesion: 0.18
Nodes (3): RemoteTabHostTests, String, Tab

### Community 103 - "remote/package.json"
Cohesion: 0.40
Nodes (4): description, name, private, type

### Community 104 - "client/package.json"
Cohesion: 0.40
Nodes (4): description, name, private, type

### Community 105 - "NSBitmapImageRep"
Cohesion: 0.14
Nodes (13): Global Constraints, QuikTerm Control CLI Implementation Plan, Self-Review Notes, Task 10: End-to-end smoke test (manual, scripted), Task 1: QuikTermControl target + protocol types, Task 2: CLI argv → request mapping, Task 3: CLI output formatting + exit codes, Task 4: Stable ID registry (+5 more)

### Community 106 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.22
Nodes (8): 1. Modifier state reaches libghostty, 2. The hovered link is remembered, 3. The context menu, Goal, Out of scope, Problem, Terminal Context Menu and Link Highlighting — Design, Testing

### Community 107 - "SmokeTests.swift"
Cohesion: 0.22
Nodes (8): 1. Clipboard keys from the global key monitor, 2. The refresh button, Clipboard and a Refresh Button — Design, Goal, Out of scope, Problem, Rejected: a hidden `NSApp.mainMenu` Edit menu, Testing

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
Cohesion: 0.15
Nodes (9): PaneDimOverlay, PaneFocusRing, Bool, Int, NSPoint, NSSize, NSView, String (+1 more)

### Community 120 - "XCTestCase"
Cohesion: 0.10
Nodes (8): NSControl, NSTextView, Selector, CommandPaletteBookmarkTests, CommandPaletteViewTests, NSEvent, Selector, UInt16

### Community 121 - "TabBarPlacement"
Cohesion: 0.19
Nodes (6): NSView, Void, TabManager, FakeTitledView, RemoteSessionsPayloadTests, String

### Community 122 - "Global Constraints"
Cohesion: 0.33
Nodes (5): Global Constraints, Remote Keybind Refit + Remote Splits Implementation Plan, Task 1 (Swift): `split` protocol message, Task 2 (client): rebind + split keys, Task 3: docs + verify

### Community 123 - ".draw"
Cohesion: 0.15
Nodes (10): NSBitmapImageRep, Int, write(), AppIcon, CGFloat, NSImage, NSRect, AppIconTests (+2 more)

### Community 124 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

### Community 125 - "AIConfigTests"
Cohesion: 0.29
Nodes (6): Clipboard and Refresh Button Implementation Plan, Global Constraints, Manual verification (after both tasks, by the user), Self-review notes, Task 1: A hidden Edit menu gives the app clipboard keys, Task 2: A refresh button in the browser toolbar

### Community 126 - ".after"
Cohesion: 0.07
Nodes (8): Double, NSEvent, BrowserTabWiringTests, NSEvent, String, Tab, UInt16, URL

### Community 129 - ".handleKeyEquivalent"
Cohesion: 0.14
Nodes (6): Int, RemoteTabPickerTests, Int, String, TimeInterval, URL

### Community 130 - ".encode"
Cohesion: 0.21
Nodes (9): RemoteServerMessage, attached, authed, error, exited, fsListing, hello, palette (+1 more)

### Community 131 - "PaneSplitView"
Cohesion: 0.24
Nodes (7): NSWindow, Bool, NSResponder, Tab, NSEvent, NSPoint, TabBarDragTests

### Community 132 - ".connect"
Cohesion: 0.27
Nodes (5): Connection, SessionAttachment, ObjectIdentifier, Set, UInt16

### Community 133 - "QuikConfig.swift"
Cohesion: 0.54
Nodes (3): KeychainPeerTokenStore, Any, String

### Community 134 - ".finalText"
Cohesion: 0.14
Nodes (13): PeerConnecting, Connection, PeerBrowse, PeerConnections, Bool, ObjectIdentifier, Set, String (+5 more)

### Community 135 - "ClipboardPasteTests"
Cohesion: 0.11
Nodes (9): RemoteLocalEditRoutingTests, Bool, Double, NSEvent, NSMenu, String, Tab, UInt16 (+1 more)

### Community 136 - "PtySessionLifecycleTests"
Cohesion: 0.22
Nodes (8): Discoverability and Link Routing Implementation Plan, File Structure, Global Constraints, Self-Review, Task 1: Tab-switch chords in the tab label, Task 2: Menu and palette parity, Task 3: CLI browser verbs, Task 4: Terminal link routing

### Community 137 - ".webView"
Cohesion: 0.09
Nodes (9): NSKeyValueObservation, BrowserPaneView, CGFloat, Int, BrowserPaneViewBookmarkTests, BrowserTabModelTests, WebKit, WKNavigationDelegate (+1 more)

### Community 138 - ".run"
Cohesion: 0.22
Nodes (8): 1. Tab-switch chords in the tab label, 2. Menu and palette parity, 3. CLI browser verbs, 4. Terminal link routing, Discoverability and Link Routing — Design, Goal, Out of scope, Problem

### Community 139 - ".snapshotSession"
Cohesion: 0.14
Nodes (13): NSButton, NSLayoutConstraint, NSCoder, Bool, CGFloat, Int, NSCoder, NSSize (+5 more)

### Community 140 - ".remoteVisibleTabs"
Cohesion: 0.14
Nodes (17): Behaviour, coalescedFrames, malformedFrame, unauthorized, PeerClientTests, PeerManualScheduler, StubPeer, Double (+9 more)

### Community 141 - ".split"
Cohesion: 0.20
Nodes (5): AppOpener, Bool, String, URL, AppOpenerTests

### Community 142 - ".menu"
Cohesion: 0.33
Nodes (5): GhosttyDefaultsTests, Bool, ghostty_config_t, ghostty_input_mods_e, UInt32

### Community 143 - ".buildMenu"
Cohesion: 0.21
Nodes (6): PaneContainer, Bool, NSCoder, NSMenu, String, Void

### Community 144 - "PaneContainer"
Cohesion: 0.14
Nodes (12): Bool, String, NSColor, TabColor, blue, green, orange, pink (+4 more)

### Community 145 - "PaneBrowserAccessor.swift"
Cohesion: 0.50
Nodes (3): NSView, Bool, Tab

### Community 146 - "TabColor"
Cohesion: 0.29
Nodes (4): ResizeHandleView, CGFloat, NSEvent, Void

### Community 147 - "WSTestClient"
Cohesion: 0.13
Nodes (9): OverrideRejection, controlSocketPathTooLong, notAbsolute, QuikPaths, Int, String, URL, QuikPathsTests (+1 more)

### Community 148 - "AppControlFacade.swift"
Cohesion: 0.07
Nodes (4): AppKit, GhosttyKit, ServiceManagement, UserNotifications

### Community 149 - ".makeDelegate"
Cohesion: 0.16
Nodes (4): PalettePayload, RemotePaletteVisibilityTests, Bool, String

### Community 150 - "SystemDefaultsTests"
Cohesion: 0.15
Nodes (9): RemotePaste, pid_t, Result, String, Void, RemotePasteTests, Result, String (+1 more)

### Community 151 - ".connect"
Cohesion: 0.39
Nodes (3): ShortcutTests, NSEvent, UInt16

### Community 152 - "String"
Cohesion: 0.38
Nodes (3): Selector, ClipboardShortcutTests, String

### Community 153 - "Error"
Cohesion: 0.17
Nodes (7): FakePeerConnection, RecordingPeerClient, Bool, Data, UInt16, UInt8, Void

### Community 154 - "HotkeyManager"
Cohesion: 0.10
Nodes (17): CustomStringConvertible, ConfigError, invalidValue, QuikConfig, RemoteConfig, ResizePolicy, hiddenOnly, localWins (+9 more)

### Community 155 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.23
Nodes (4): CGRect, PanelGeometry, CGFloat, PanelGeometryTests

### Community 156 - ".remoteVisibleTabs"
Cohesion: 0.20
Nodes (6): GuardTestClient, RemoteMirroredWriteGuardTests, Bool, String, Tab, URL

### Community 157 - ".withSockaddr"
Cohesion: 0.21
Nodes (8): PaletteAction, PaletteEntry, bookmark, command, openTab, saveTab, String, Void

### Community 158 - "v1.1.0"
Cohesion: 0.22
Nodes (8): Browser tabs, Changelog, Everywhere else, Links, Notable fixes, Remote access, Upgrading, v1.1.0

### Community 159 - "TabChordTests"
Cohesion: 0.40
Nodes (5): CodingKeys, color, detail, id, name

### Community 160 - "v1.1.0.md"
Cohesion: 0.25
Nodes (7): Browser tabs, Cut, copy and paste everywhere, Fixes worth calling out, Links open where you want them, Reach your session from a browser, Smaller things, Upgrading

### Community 161 - "BrowserToolbarTests"
Cohesion: 0.17
Nodes (6): ghostty_input_key_s, NSDraggingInfo, NSDragOperation, NSCoder, String, Void

### Community 163 - "RemoteServer.swift"
Cohesion: 0.29
Nodes (6): Bool, TabBarPlacement, bottom, left, right, top

### Community 165 - ".parse"
Cohesion: 0.14
Nodes (11): Bool, NSCoder, Void, WKFrameInfo, WKNavigation, WKNavigationAction, WKNavigationActionPolicy, WKPreferences (+3 more)

### Community 166 - ".closeTab"
Cohesion: 0.28
Nodes (5): RemoteServeBaseCache, String, URL, RemoteServeBaseCacheTests, URL

### Community 167 - "CodingKeys"
Cohesion: 0.17
Nodes (7): CaseIterable, Edge, bottom, left, right, top, CGFloat

### Community 170 - ".openSavedTab"
Cohesion: 0.19
Nodes (8): SavedTab, SavedTabStore, String, URL, UUID, SavedBrowserTabPaletteEndsTests, SavedTabStoreTests, URL

### Community 171 - "TabBarPlacement"
Cohesion: 0.21
Nodes (5): ShellEnvironment, Bool, String, URL, ShellEnvironmentTests

### Community 172 - ".ghosttyScrollMods"
Cohesion: 0.36
Nodes (3): SSHDetectTests, pid_t, String

### Community 173 - ".tab"
Cohesion: 0.10
Nodes (13): NSObject, PaneContainer, NotificationPoster, Bool, String, UUID, Void, PanelContentView (+5 more)

### Community 174 - "Int"
Cohesion: 0.07
Nodes (18): NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, AppDelegate, PaneLaunch, Any, DispatchWorkItem, Int (+10 more)

### Community 176 - "Phase"
Cohesion: 0.30
Nodes (3): NSMenu, NSMenuItem, RemoteMenuTests

### Community 178 - ".makeFacade"
Cohesion: 0.18
Nodes (5): CommandPaletteSavedTabTests, NSEvent, Selector, String, UInt16

### Community 179 - ".buildMenu"
Cohesion: 0.36
Nodes (3): MenuPaletteParityTests, Bool, String

### Community 180 - "Raw"
Cohesion: 0.25
Nodes (12): Codable, Equatable, FsEntry, FsListing, LenientJSONString, PaletteEntryInfo, Raw, Bool (+4 more)

### Community 181 - "SmokeTests.swift"
Cohesion: 0.33
Nodes (6): Mode, edit, list, params, saveTab, UUID

### Community 182 - "RemotePaneSurfaceTests"
Cohesion: 0.21
Nodes (5): CallbackCounter, RemotePaneSurfaceTests, Int, Int32, String

### Community 183 - "SystemDefaultsTests"
Cohesion: 0.20
Nodes (6): HelpView, Bool, NSCoder, NSEvent, NSRect, Void

### Community 184 - ".handle"
Cohesion: 0.42
Nodes (5): ControlRouter, Double, Result, String, Void

### Community 186 - "StubPeer"
Cohesion: 0.22
Nodes (5): InMemoryPeerTokenStore, BrowserPaneResponderTests, FocusableView, Bool, InMemoryPeerTokenStoreTests

### Community 187 - "RemotePaletteTests"
Cohesion: 0.20
Nodes (8): Error, Network, GhosttyError, appFailed, configFailed, RemoteServerError, badBindAddress, bind

### Community 188 - "BrowserToolbarTests"
Cohesion: 0.27
Nodes (6): PaneDirection, down, left, right, up, CGFloat

### Community 190 - ".resizeActiveDivider"
Cohesion: 0.33
Nodes (6): ControlErrorCode, ambiguous, badRequest, notFound, paneBusy, waitTimeout

### Community 191 - "SmokeTests.swift"
Cohesion: 0.17
Nodes (11): sockaddr, sockaddr_un, socklen_t, String, T, UnixSocketAddress, PtySessionRelayTests, Data (+3 more)

### Community 192 - "Mode"
Cohesion: 0.40
Nodes (4): Mode, addPeer, peers, tabs

### Community 194 - "ForegroundSource"
Cohesion: 0.50
Nodes (4): ForegroundSource, mirror, mux, surface

### Community 196 - ".deliver"
Cohesion: 0.50
Nodes (3): Data, UInt8, UnpairedPeerSender

## Knowledge Gaps
- **457 isolated node(s):** `PackageDescription`, `token`, `appEl`, `tabsEl`, `switcherEl` (+452 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **21 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `AppDelegate` connect `Int` to `ConnectionHandler`, `.handleKeyEquivalent`, `ControlServer`, `AIActivityMonitor`, `.finalText`, `QuikConfig.swift`, `PaneLayoutSession`, `.webView`, `FileBrowserView`, `QuikPathsTests`, `ClipboardPasteTests`, `CommandPaletteView`, `AppControlFacade`, `AppControlFacade.swift`, `.newTab`, `.connect`, `String`, `RemoteAuth`, `RemoteServeRegistrarTests`, `Edge`, `RemotePublicURLTests`, `.parameters`, `.closeTab`, `.openSavedTab`, `.tab`, `HotkeySpec`, `Phase`, `.buildMenu`, `SystemDefaultsTests`, `.handle`, `StubPeer`, `UnpairedPeerSender`, `.setUpAIWatch`, `SavedTabStore`, `.makeFacade`, `SavedTab`, `.buildMenu`, `GhosttyRuntime`, `TabColor`, `CommandStore`, `ResizeHandleView`, `.openTab`, `TabBarPlacement`, `.draw`, `.after`?**
  _High betweenness centrality (0.162) - this node is a cross-community bridge._
- **Why does `ControlFailure` connect `RemoteFakeFacade` to `RemoteServerTests`, `FakeFacade`, `.menu`, `FilesFakeFacade`, `String`, `QuikTermControl`, `Connection`, `AppControlFacade`, `ControlArgs`, `Raw`, `GhosttyDefaultsTests`, `PaneContainer`, `PaneSplitView`, `.handle`, `HotkeyManager`, `RemotePaletteTests`, `ControlFailure`, `.resizeActiveDivider`?**
  _High betweenness centrality (0.066) - this node is a cross-community bridge._
- **Why does `PtySession` connect `PtySession` to `ConnectionHandler`, `RemoteServerTests`, `.connect`, `RemoteBroker`, `.remoteVisibleTabs`, `Connection`, `AppControlFacade`, `RemoteAuth`, `.remoteVisibleTabs`, `ControlFailure`, `RemoteFakeFacade`, `GhosttySurfaceView`, `FakeFacade`, `FilesFakeFacade`, `Foundation`, `Int`, `PaneSplitView`, `RemotePaneSurfaceTests`, `.handleShortcut`, `HotkeyManager`, `SmokeTests.swift`, `.resolve`, `.menu`, `String`, `RingBuffer`, `.update`, `ControlIDsTests`?**
  _High betweenness centrality (0.050) - this node is a cross-community bridge._
- **Are the 68 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `BookmarkStore`) actually correct?**
  _`AppDelegate` has 68 INFERRED edges - model-reasoned connections that need verification._
- **Are the 22 inferred relationships involving `PtySession` (e.g. with `.makeTerminalPane()` and `MuxFrameDecoder`) actually correct?**
  _`PtySession` has 22 INFERRED edges - model-reasoned connections that need verification._
- **Are the 65 inferred relationships involving `RemoteBroker` (e.g. with `.attach()` and `.handleBinary()`) actually correct?**
  _`RemoteBroker` has 65 INFERRED edges - model-reasoned connections that need verification._
- **What connects `PackageDescription`, `token`, `appEl` to the rest of the system?**
  _457 weakly-connected nodes found - possible documentation gaps or missing edges._