# Graph Report - quik-term  (2026-08-04)

## Corpus Check
- 228 files · ~312,859 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 4342 nodes · 11446 edges · 192 communities (170 shown, 22 thin omitted)
- Extraction: 86% EXTRACTED · 14% INFERRED · 0% AMBIGUOUS · INFERRED: 1602 edges (avg confidence: 0.8)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `fc39d1c5`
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

## God Nodes (most connected - your core abstractions)
1. `ControlFailure` - 207 edges
2. `AppDelegate` - 182 edges
3. `PtySession` - 121 edges
4. `RemoteBroker` - 120 edges
5. `TabManager` - 95 edges
6. `GhosttySurfaceView` - 91 edges
7. `XCTest` - 84 edges
8. `QuikTermCore` - 79 edges
9. `BrowserPaneView` - 73 edges
10. `RemoteClientMessage` - 69 edges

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

## Communities (192 total, 22 thin omitted)

### Community 0 - "ConnectionHandler"
Cohesion: 0.08
Nodes (26): Error, GhosttyError, appFailed, configFailed, HTTPRequest, Data, String, ConnectionHandler (+18 more)

### Community 1 - "ControlServer"
Cohesion: 0.13
Nodes (16): ControlServer, ControlServerError, bind, chmod, listen, pathTooLong, socket, DispatchSourceRead (+8 more)

### Community 2 - "RemoteServerTests"
Cohesion: 0.08
Nodes (21): maskedClientFrame(), RawSocketClient, RemoteServerTests, ServerFakeFacade, Bool, Data, Double, Int (+13 more)

### Community 3 - "PtySession"
Cohesion: 0.05
Nodes (28): DispatchSourceProcess, PtySession, PtySessionError, forkpty, listener, socketPathTooLong, Bool, Data (+20 more)

### Community 4 - "remote-e2e.py"
Cohesion: 0.06
Nodes (54): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+46 more)

### Community 5 - "AIActivityMonitor"
Cohesion: 0.05
Nodes (31): mach_timebase_info_data_t, AIActivity, AIActivityMonitor, AIPaneState, AIProcess, Info, Phase, busy (+23 more)

### Community 6 - "RemoteBroker"
Cohesion: 0.09
Nodes (12): RemoteBroker, Frame, binary, text, RemoteBrokerTests, Data, StaticString, TimeInterval (+4 more)

### Community 7 - "PaneLayoutSession"
Cohesion: 0.08
Nodes (27): CodingKey, DispatchWorkItem, FileManager, Key, leaf, split, Key, leaf (+19 more)

### Community 8 - "RemoteServerMessage"
Cohesion: 0.10
Nodes (19): RemoteClientMessage, attach, auth, closeTab, createTab, detach, fsCd, fsList (+11 more)

### Community 9 - ".parse"
Cohesion: 0.06
Nodes (9): AppOpener, Bool, String, URL, Double, URL, AIConfigTests, AppOpenerTests (+1 more)

### Community 10 - "FileBrowserView"
Cohesion: 0.08
Nodes (23): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+15 more)

### Community 11 - "QuikPathsTests"
Cohesion: 0.20
Nodes (6): QuikTermMain, Date, String, URL, CrashLogTests, URL

### Community 12 - "TabInfo"
Cohesion: 0.09
Nodes (18): Codable, ControlCodec, ControlErrorCode, ambiguous, badRequest, notFound, paneBusy, waitTimeout (+10 more)

### Community 13 - "TabItemView"
Cohesion: 0.14
Nodes (3): Harness, RemoteTabControllerTests, Int

### Community 14 - "app.js"
Cohesion: 0.06
Nodes (51): activeTab(), activeTabIndex(), appEl, applyLatchedCtrl(), closeOverlay(), createTerminal(), cycleFocusedPane(), cycleTab() (+43 more)

### Community 15 - "XCTest"
Cohesion: 0.08
Nodes (3): AppKit, QuikTermCore, XCTest

### Community 16 - "Connection"
Cohesion: 0.13
Nodes (13): AppFacade, Connection, ReplayGate, Stream, Bool, Data, Double, String (+5 more)

### Community 17 - "CommandPaletteView"
Cohesion: 0.10
Nodes (22): NSTextField, NSTextFieldDelegate, NSVisualEffectView, CommandPaletteView, FlippedContentView, FlippedEffectView, PaletteAction, PaletteEntry (+14 more)

### Community 18 - "AppControlFacade"
Cohesion: 0.10
Nodes (12): AppControlFacade, Bool, Double, Int, NSView, ObjectIdentifier, Result, Set (+4 more)

### Community 20 - "CLICommandTests"
Cohesion: 0.10
Nodes (9): Array, CLICommand, CLIInvocation, CLIParseError, Bool, Result, String, CLICommandTests (+1 more)

### Community 21 - ".newTab"
Cohesion: 0.12
Nodes (5): FocusView, Bool, NSView, String, TabManagerTests

### Community 22 - "AppDelegate"
Cohesion: 0.13
Nodes (13): PeerStatusLineView, PlaceholderPaneView, RemoteTabHost, Bool, CGFloat, NSCoder, NSPoint, NSRect (+5 more)

### Community 23 - "HelpView"
Cohesion: 0.20
Nodes (15): CryptoKit, Frame, Bool, Data, WebSocketCodec, WebSocketFrameDecoder, WSOpcode, binary (+7 more)

### Community 24 - "RemoteAuth"
Cohesion: 0.12
Nodes (10): RemoteAuth, Bool, Date, Int, String, TimeInterval, URL, RemoteAuthTests (+2 more)

### Community 25 - "PanelController"
Cohesion: 0.16
Nodes (13): MirrorOperation, createPane, removePane, reshape, retitlePane, retitleTab, MirrorState, PaneStyle (+5 more)

### Community 26 - "XCTestCase"
Cohesion: 0.17
Nodes (8): CLIOutput, Bool, Int32, String, ControlData, ControlResponse, CLIOutputTests, ControlProtocolTests

### Community 27 - "CommandPaletteViewTests"
Cohesion: 0.25
Nodes (3): FakeRenameClient, RemoteMutationTests, URL

### Community 28 - "RemoteServeRegistrarTests"
Cohesion: 0.12
Nodes (15): Outcome, alreadyServed, disabled, failed, noCLI, registered, RemoteServeRegistrar, Bool (+7 more)

### Community 29 - "ControlFailure"
Cohesion: 0.12
Nodes (6): PaletteFakeFacade, Bool, Double, Int, Result, String

### Community 30 - "RemoteFakeFacade"
Cohesion: 0.15
Nodes (9): ControlFailure, String, RemoteFakeFacade, Bool, Double, Int, Result, String (+1 more)

### Community 32 - "GhosttySurfaceView"
Cohesion: 0.10
Nodes (13): ghostty_surface_t, NSTextInputClient, GhosttySurfaceView, Bool, Int, NSPasteboard, NSPoint, NSSize (+5 more)

### Community 33 - "NSView"
Cohesion: 0.08
Nodes (23): File Structure, Global Constraints, Phase A — Peer-side protocol, Phase B — Client side, Remote Tab Implementation Plan, Self-review notes, Task 10: `PeerStore`, and moving `PeerTokenStore`, Task 11: `RemoteTabController` — wiring a mirrored tab together (+15 more)

### Community 34 - "Edge"
Cohesion: 0.09
Nodes (19): CaseIterable, NSPanel, NSRunningApplication, NSScreen, NSWindowDelegate, Edge, bottom, left (+11 more)

### Community 35 - "render"
Cohesion: 0.23
Nodes (11): paneAccentHex(), applyStripPlacement(), buildTabModel(), labelFor(), OPPOSITE, renderTabStrip(), SIDE_CLASSES, STRIP_COLLAPSE_BELOW_PX (+3 more)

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
Cohesion: 0.12
Nodes (7): Bool, Data, String, UInt8, WebSocketClientCodec, String, WebSocketClientCodecTests

### Community 41 - "SSHDestination"
Cohesion: 0.16
Nodes (8): Failure, RemoteTransfer, Bool, Int32, String, URL, Void, RemoteTransferArgsTests

### Community 42 - "FilesFakeFacade"
Cohesion: 0.13
Nodes (6): FilesFakeFacade, Bool, Double, Int, Result, String

### Community 43 - "shortcuts.js"
Cohesion: 0.19
Nodes (18): renderHelp(), focusOverlayRoot(), createShortcuts(), CTRL_PUNCTUATION, isModifierOnly(), KEY_CODES, leaderBytes(), leaderLabel() (+10 more)

### Community 44 - "Foundation"
Cohesion: 0.11
Nodes (8): Carbon.HIToolbox, Darwin, Foundation, Never, Security, fail(), String, RemotePaste

### Community 45 - "Equatable"
Cohesion: 0.19
Nodes (16): Equatable, CandidateInfo, ControlNameResolver, ResolvedTarget, pane, tab, ResolveFailure, ambiguous (+8 more)

### Community 46 - "HotkeySpec"
Cohesion: 0.29
Nodes (5): HotkeySpec, Int, String, UInt32, HotkeySpecTests

### Community 47 - ".resolve"
Cohesion: 0.21
Nodes (3): ControlNameResolverTests, Result, String

### Community 48 - "NSEvent"
Cohesion: 0.15
Nodes (7): ghostty_input_action_e, ghostty_input_mouse_button_e, ghostty_input_mouse_state_e, ghostty_input_scroll_mods_t, ghostty_input_mods_e, Int32, NSEvent

### Community 49 - "ClipboardPasteTests"
Cohesion: 0.13
Nodes (10): NSBitmapImageRep, ClipboardPaste, Item, Data, NSPasteboard, String, ClipboardPasteRemoteHelpersTests, ClipboardPasteTests (+2 more)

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
Cohesion: 0.12
Nodes (15): AnyObject, PeerSending, PeerStreamPool, Set, UInt8, RemoteTabController, RemoteTabPaneFactory, Bool (+7 more)

### Community 54 - "overlay-focus.test.js"
Cohesion: 0.23
Nodes (12): caretOf(), focusField(), buildSections(), clampIndex(), filterEntries(), flattenSections(), paletteRunMessage(), renderPalette() (+4 more)

### Community 55 - "CommandPaletteSavedTabTests"
Cohesion: 0.11
Nodes (15): RemotePaneSession, RemotePaneSessionError, listener, socketPathTooLong, Bool, Data, DispatchSourceRead, DispatchSourceWrite (+7 more)

### Community 56 - "AppOpenerTests"
Cohesion: 0.11
Nodes (18): Architecture, Deferred, Error handling, Goal, `gridPriority`, Hiding from this Mac's own remotes, Mirror model, `muxSession` stays nil (+10 more)

### Community 57 - ".handleShortcut"
Cohesion: 0.21
Nodes (10): MuxFrame, data, MuxFrameCodec, MuxFrameDecoder, Data, UInt16, UInt32, MuxFrameTests (+2 more)

### Community 58 - ".handle"
Cohesion: 0.24
Nodes (3): FilePathClickTests, Set, String

### Community 59 - "Global Constraints"
Cohesion: 0.11
Nodes (18): Global Constraints, Plan Self-Review (performed while writing), Remote Access Implementation Plan, Task 10: HTTP request parsing + WebSocket codec, Task 11: Remote protocol messages, Task 12: RemoteBroker + facade session lookup, Task 13: Static web client, Task 14: RemoteServer — NWListener, HTTP static, WS bridge (+10 more)

### Community 60 - ".finalText"
Cohesion: 0.23
Nodes (5): PeerTokenURL, Bool, String, URL, PeerTokenURLTests

### Community 61 - "PaneTitleBar"
Cohesion: 0.18
Nodes (8): PaneTitleBar, CGFloat, NSCoder, NSEvent, NSMenu, NSRect, Void, PaneTitleBarTests

### Community 62 - "NSRange"
Cohesion: 0.18
Nodes (6): NSRange, NSRangePointer, NSAttributedString, NSCoder, NSRect, Void

### Community 63 - ".upload"
Cohesion: 0.24
Nodes (7): Runner, Result, FakeRunner, RemoteTransferUploadTests, Int32, String, Void

### Community 64 - ".setUpAIWatch"
Cohesion: 0.14
Nodes (12): NSObject, NotificationPoster, Bool, String, UUID, Void, UNNotification, UNNotificationPresentationOptions (+4 more)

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
Cohesion: 0.19
Nodes (9): Locked, RemotePaneSessionTests, Bool, Data, Int32, String, T, TimeInterval (+1 more)

### Community 69 - ".menu"
Cohesion: 0.14
Nodes (4): PeerFakeFacade, Bool, Result, String

### Community 70 - ".dockIcon"
Cohesion: 0.13
Nodes (14): Browser Tab Implementation Plan, Deviation from the spec (deliberate, please note), File Structure, Global Constraints, Self-Review, Task 1: Bookmark model and store, Task 2: Split a peer token out of a URL, Task 3: Keychain store for peer tokens (+6 more)

### Community 71 - "SavedTabStore"
Cohesion: 0.20
Nodes (6): Tab, RemoteTabRestoreTests, Int, String, Tab, URL

### Community 72 - ".makeFacade"
Cohesion: 0.21
Nodes (7): Peer, PeerStore, String, URL, UUID, PeerStoreTests, URL

### Community 73 - "SavedTab"
Cohesion: 0.12
Nodes (8): RemoteServeBaseCache, String, URL, AppDelegateOwnRemoteTests, OwnRemoteServeBaseSeedTests, RemoteServeBaseCacheTests, Tab, URL

### Community 74 - ".refilter"
Cohesion: 0.10
Nodes (4): Notification, CommandPaletteActionTests, CommandPaletteBookmarkTests, String

### Community 75 - ".build"
Cohesion: 0.13
Nodes (7): FakePeerConnection, RecordingPeerClient, Bool, Data, UInt16, UInt8, Void

### Community 76 - "PtySessionLifecycleTests"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 77 - "String"
Cohesion: 0.11
Nodes (7): GridPriorityFakeFacade, Bool, Double, Int, Result, String, Void

### Community 78 - "QuikTermControl"
Cohesion: 0.12
Nodes (19): Endpoint, PeerClient, QueueScheduler, State, connecting, live, refused, retrying (+11 more)

### Community 79 - "files.js"
Cohesion: 0.40
Nodes (8): renderFilesOverlay(), activateMessage(), buildRows(), clampIndex(), joinPath(), parentListMessage(), renderFiles(), sortEntries()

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
Cohesion: 0.10
Nodes (13): HelpView, Section, Bool, NSAttributedString, NSCoder, NSEvent, NSRect, String (+5 more)

### Community 86 - "CommandStore"
Cohesion: 0.23
Nodes (8): Identifiable, Bookmark, BookmarkStore, String, URL, UUID, BookmarkStoreTests, URL

### Community 87 - "RingBuffer"
Cohesion: 0.31
Nodes (4): RingBuffer, Data, Int, RingBufferTests

### Community 88 - "RemotePaletteTests"
Cohesion: 0.12
Nodes (16): Global Constraints, QuikTerm Implementation Plan, Task 10: Tabs — model (TDD), tab bar UI, shortcuts, Task 11: Session persistence wiring, Task 12: Auto-hide on focus loss + pin, Task 13: Drag resize, Task 14: Menu polish — edge picker, reload config, error badge, launch at login, README, Task 1: Repo scaffold + GhosttyKit build (+8 more)

### Community 90 - "ShortcutTests"
Cohesion: 0.12
Nodes (16): App shell (`App/`), Components, Config (`Config/`), Data flow, Error handling, Ghostty wrapper (`Ghostty/`), Goals, Non-goals (v1) (+8 more)

### Community 92 - "ControlIDRegistry"
Cohesion: 0.46
Nodes (4): Object, ControlIDRegistry, String, WeakBox

### Community 94 - ".dismiss"
Cohesion: 0.20
Nodes (4): String, URL, URLBarInput, URLBarInputTests

### Community 96 - "paneDisplayTitle"
Cohesion: 0.36
Nodes (3): paneDisplayTitle(), String, PaneTitleTests

### Community 98 - ".openTab"
Cohesion: 0.15
Nodes (7): CommandStore, URL, CommandStoreTests, URL, RemotePaletteEntriesDestructiveActionsTests, URL, RemoteMuxSessionRefusalTests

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
Cohesion: 0.09
Nodes (17): PaneDirection, down, left, right, up, Bool, NSCoder, PaneDimOverlay (+9 more)

### Community 120 - "XCTestCase"
Cohesion: 0.10
Nodes (9): PaletteSaveTabGateTests, Bool, NSEvent, UInt16, CommandPaletteSavedTabTests, NSEvent, Selector, String (+1 more)

### Community 121 - "TabBarPlacement"
Cohesion: 0.16
Nodes (9): NSView, CustomTitledPane, PaneContainer, paneCustomTitle(), Void, TabManager, FakeTitledView, RemoteSessionsPayloadTests (+1 more)

### Community 122 - "Global Constraints"
Cohesion: 0.33
Nodes (5): Global Constraints, Remote Keybind Refit + Remote Splits Implementation Plan, Task 1 (Swift): `split` protocol message, Task 2 (client): rebind + split keys, Task 3: docs + verify

### Community 123 - ".draw"
Cohesion: 0.16
Nodes (9): Int, write(), AppIcon, CGFloat, NSImage, NSRect, AppIconTests, Int (+1 more)

### Community 124 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

### Community 125 - "AIConfigTests"
Cohesion: 0.29
Nodes (6): Clipboard and Refresh Button Implementation Plan, Global Constraints, Manual verification (after both tasks, by the user), Self-review notes, Task 1: A hidden Edit menu gives the app clipboard keys, Task 2: A refresh button in the browser toolbar

### Community 126 - ".after"
Cohesion: 0.11
Nodes (7): Int, NSEvent, BrowserTabWiringTests, NSEvent, String, Tab, UInt16

### Community 129 - ".handleKeyEquivalent"
Cohesion: 0.26
Nodes (5): NSControl, NSTextView, Selector, CommandPaletteViewTests, Selector

### Community 130 - ".encode"
Cohesion: 0.18
Nodes (11): FsEntry, FsListing, RemoteServerMessage, attached, authed, error, exited, fsListing (+3 more)

### Community 131 - "PaneSplitView"
Cohesion: 0.24
Nodes (7): NSWindow, Bool, NSResponder, Tab, NSEvent, NSPoint, TabBarDragTests

### Community 132 - ".connect"
Cohesion: 0.17
Nodes (3): ghostty_input_key_s, Any, String

### Community 133 - "QuikConfig.swift"
Cohesion: 0.27
Nodes (4): KeychainPeerTokenStore, Any, String, InMemoryPeerTokenStoreTests

### Community 134 - ".finalText"
Cohesion: 0.12
Nodes (14): Network, PeerConnecting, Connection, PeerConnections, Bool, Int, ObjectIdentifier, Set (+6 more)

### Community 135 - "ClipboardPasteTests"
Cohesion: 0.10
Nodes (13): LayoutNode, leaf, split, Decoder, RemoteLocalEditRoutingTests, Bool, Double, NSEvent (+5 more)

### Community 136 - "PtySessionLifecycleTests"
Cohesion: 0.22
Nodes (8): Discoverability and Link Routing Implementation Plan, File Structure, Global Constraints, Self-Review, Task 1: Tab-switch chords in the tab label, Task 2: Menu and palette parity, Task 3: CLI browser verbs, Task 4: Terminal link routing

### Community 137 - ".webView"
Cohesion: 0.08
Nodes (20): NSKeyValueObservation, BrowserPaneView, Bool, CGFloat, Int, NSCoder, URL, Void (+12 more)

### Community 138 - ".run"
Cohesion: 0.22
Nodes (8): 1. Tab-switch chords in the tab label, 2. Menu and palette parity, 3. CLI browser verbs, 4. Terminal link routing, Discoverability and Link Routing — Design, Goal, Out of scope, Problem

### Community 139 - ".snapshotSession"
Cohesion: 0.20
Nodes (6): Bool, Int, NSCoder, NSSize, String, TabChordTests

### Community 140 - ".remoteVisibleTabs"
Cohesion: 0.14
Nodes (17): Behaviour, coalescedFrames, malformedFrame, unauthorized, PeerClientTests, PeerManualScheduler, StubPeer, Double (+9 more)

### Community 141 - ".split"
Cohesion: 0.48
Nodes (3): MenuPaletteParityTests, Bool, String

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

### Community 149 - ".makeDelegate"
Cohesion: 0.14
Nodes (6): PaletteEntryInfo, PalettePayload, Bool, RemotePaletteVisibilityTests, Bool, String

### Community 150 - "SystemDefaultsTests"
Cohesion: 0.18
Nodes (8): pid_t, Result, String, Void, RemotePasteTests, Result, String, Void

### Community 151 - ".connect"
Cohesion: 0.46
Nodes (3): ShortcutTests, NSEvent, UInt16

### Community 152 - "String"
Cohesion: 0.38
Nodes (3): Selector, ClipboardShortcutTests, String

### Community 154 - "HotkeyManager"
Cohesion: 0.13
Nodes (14): CustomStringConvertible, ConfigError, invalidValue, RemoteConfig, ResizePolicy, hiddenOnly, localWins, remoteWins (+6 more)

### Community 155 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.26
Nodes (4): CGRect, PanelGeometry, CGFloat, PanelGeometryTests

### Community 156 - ".remoteVisibleTabs"
Cohesion: 0.20
Nodes (6): GuardTestClient, RemoteMirroredWriteGuardTests, Bool, String, Tab, URL

### Community 157 - ".withSockaddr"
Cohesion: 0.19
Nodes (5): InMemoryPeerTokenStore, BrowserTabModelTests, BrowserPaneResponderTests, FocusableView, Bool

### Community 158 - "v1.1.0"
Cohesion: 0.22
Nodes (8): Browser tabs, Changelog, Everywhere else, Links, Notable fixes, Remote access, Upgrading, v1.1.0

### Community 159 - "TabChordTests"
Cohesion: 0.40
Nodes (5): CodingKeys, color, detail, id, name

### Community 160 - "v1.1.0.md"
Cohesion: 0.25
Nodes (7): Browser tabs, Cut, copy and paste everywhere, Fixes worth calling out, Links open where you want them, Reach your session from a browser, Smaller things, Upgrading

### Community 163 - "RemoteServer.swift"
Cohesion: 0.29
Nodes (6): Bool, TabBarPlacement, bottom, left, right, top

### Community 164 - "Int"
Cohesion: 0.17
Nodes (4): sessions, FakePaneFactory, Double, String

### Community 165 - ".parse"
Cohesion: 0.21
Nodes (4): Bool, Int32, String, TimeInterval

### Community 166 - ".closeTab"
Cohesion: 0.17
Nodes (11): sockaddr, sockaddr_un, socklen_t, String, T, UnixSocketAddress, PtySessionRelayTests, Data (+3 more)

### Community 167 - "CodingKeys"
Cohesion: 0.30
Nodes (5): Connection, SessionAttachment, ObjectIdentifier, Set, UInt16

### Community 168 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.21
Nodes (8): NSSplitView, NSSplitViewDelegate, Double, PaneSplitView, CGFloat, Int, NSEvent, Void

### Community 169 - "SmokeTests.swift"
Cohesion: 0.17
Nodes (8): NSButton, CGFloat, NSEvent, NSMenu, NSPoint, NSRect, Void, TabItemView

### Community 170 - ".openSavedTab"
Cohesion: 0.14
Nodes (10): SavedTab, SavedTabStore, String, URL, UUID, SavedBrowserTabPaletteEndsTests, CommandPaletteIntegrationTests, SavedTabStoreTests (+2 more)

### Community 171 - "TabBarPlacement"
Cohesion: 0.23
Nodes (5): ShellEnvironment, Bool, String, URL, ShellEnvironmentTests

### Community 172 - ".ghosttyScrollMods"
Cohesion: 0.36
Nodes (3): SSHDetectTests, pid_t, String

### Community 173 - ".tab"
Cohesion: 0.12
Nodes (7): NSLayoutConstraint, PanelContentView, NSCoder, TabBarView, String, URL, SavedTabIntegrationTests

### Community 174 - "Int"
Cohesion: 0.06
Nodes (18): NSApplication, NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, PaneContainer, AppDelegate, MainQueueScheduler, PaneLaunch (+10 more)

### Community 175 - ".draw"
Cohesion: 0.50
Nodes (4): ForegroundSource, mirror, mux, surface

### Community 176 - "Phase"
Cohesion: 0.67
Nodes (3): UnbuiltReason, sessionFailure, streamCap

### Community 178 - ".makeFacade"
Cohesion: 0.29
Nodes (3): RemoteFilesFacadeTests, URL, Void

### Community 179 - ".buildMenu"
Cohesion: 0.30
Nodes (3): NSMenu, NSMenuItem, RemoteMenuTests

### Community 180 - "Raw"
Cohesion: 0.30
Nodes (7): LenientJSONString, Raw, Decoder, Encoder, Int, String, UInt8

### Community 181 - "SmokeTests.swift"
Cohesion: 0.33
Nodes (6): Mode, edit, list, params, saveTab, UUID

### Community 182 - "RemotePaneSurfaceTests"
Cohesion: 0.21
Nodes (5): CallbackCounter, RemotePaneSurfaceTests, Int, Int32, String

### Community 183 - "SystemDefaultsTests"
Cohesion: 0.24
Nodes (4): UserDefaults, String, UserDefaults, SystemDefaultsTests

### Community 184 - ".handle"
Cohesion: 0.19
Nodes (9): ControlScheduling, ControlRouter, Double, Result, String, Void, ManualScheduler, Double (+1 more)

### Community 185 - "HotkeyManager"
Cohesion: 0.28
Nodes (5): EventHandlerRef, EventHotKeyRef, HotkeyManager, Bool, Void

### Community 187 - "RemotePaletteTests"
Cohesion: 0.57
Nodes (3): RelayLoop, Data, Int32

### Community 189 - "UnpairedPeerSender"
Cohesion: 0.40
Nodes (3): Data, UInt8, UnpairedPeerSender

## Knowledge Gaps
- **449 isolated node(s):** `PackageDescription`, `token`, `appEl`, `tabsEl`, `switcherEl` (+444 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **22 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `AppDelegate` connect `Int` to `ConnectionHandler`, `ControlServer`, `AIActivityMonitor`, `.finalText`, `ClipboardPasteTests`, `PaneLayoutSession`, `.webView`, `FileBrowserView`, `QuikConfig.swift`, `QuikPathsTests`, `.split`, `CommandPaletteView`, `AppControlFacade`, `AppControlFacade.swift`, `.newTab`, `.connect`, `String`, `RemoteAuth`, `Edge`, `RemotePublicURLTests`, `.parameters`, `.openSavedTab`, `.tab`, `.buildMenu`, `.handle`, `HotkeyManager`, `.resizeActiveDivider`, `.setUpAIWatch`, `SavedTabStore`, `.makeFacade`, `SavedTab`, `.buildMenu`, `GhosttyRuntime`, `TabColor`, `CommandStore`, `.openTab`, `TabBarPlacement`, `.after`?**
  _High betweenness centrality (0.126) - this node is a cross-community bridge._
- **Why does `ControlFailure` connect `RemoteFakeFacade` to `ConnectionHandler`, `RemoteServerTests`, `RemoteBroker`, `TabInfo`, `Connection`, `AppControlFacade`, `ControlArgs`, `.remoteVisibleTabs`, `ControlFailure`, `FakeFacade`, `FilesFakeFacade`, `Equatable`, `.makeFacade`, `PaneSplitView`, `.handle`, `.menu`, `String`, `PaneContainer`, `GhosttyDefaultsTests`?**
  _High betweenness centrality (0.051) - this node is a cross-community bridge._
- **Why does `GhosttySurfaceView` connect `GhosttySurfaceView` to `PtySession`, `.connect`, `AIActivityMonitor`, `.buildMenu`, `AppControlFacade`, `AppControlFacade.swift`, `.tab`, `Int`, `.draw`, `NSEvent`, `RemotePaneSurfaceTests`, `CommandPaletteSavedTabTests`, `NSRange`, `SavedTabStore`, `.build`, `GhosttyRuntime`, `.ghosttyKeyText`, `ResizeHandleView`, `.openTab`, `TabBarPlacement`?**
  _High betweenness centrality (0.050) - this node is a cross-community bridge._
- **Are the 50 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `BookmarkStore`) actually correct?**
  _`AppDelegate` has 50 INFERRED edges - model-reasoned connections that need verification._
- **Are the 22 inferred relationships involving `PtySession` (e.g. with `.makeTerminalPane()` and `MuxFrameDecoder`) actually correct?**
  _`PtySession` has 22 INFERRED edges - model-reasoned connections that need verification._
- **Are the 65 inferred relationships involving `RemoteBroker` (e.g. with `.attach()` and `.handleBinary()`) actually correct?**
  _`RemoteBroker` has 65 INFERRED edges - model-reasoned connections that need verification._
- **What connects `PackageDescription`, `token`, `appEl` to the rest of the system?**
  _449 weakly-connected nodes found - possible documentation gaps or missing edges._