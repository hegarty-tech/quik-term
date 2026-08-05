# Graph Report - quik-term  (2026-08-05)

## Corpus Check
- 252 files · ~410,059 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 5433 nodes · 15442 edges · 205 communities (183 shown, 22 thin omitted)
- Extraction: 85% EXTRACTED · 15% INFERRED · 0% AMBIGUOUS · INFERRED: 2269 edges (avg confidence: 0.8)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `b7d60359`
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
- Raw
- TabCustomNameTests
- .makeFacade
- .buildMenu
- Remote tabs — manual verification checklist
- SmokeTests.swift
- .performDragOperation
- .clipboardAction
- .handle
- .run
- StubPeer
- .ghosttyConfigURL
- Phase
- TabBarPlacement
- .resizeActiveDivider
- SmokeTests.swift
- TabCustomNameTests
- Key
- ForegroundSource
- AppControlFacade.swift
- CodingKeys
- BrowserToolbarTests
- Mode
- RemotePaletteTests
- ControlRequest
- .dismiss
- .testHideOnAttachCanBeTurnedOff
- .draggingEntered
- ShortcutTests

## God Nodes (most connected - your core abstractions)
1. `AppDelegate` - 262 edges
2. `ControlFailure` - 238 edges
3. `URL` - 210 edges
4. `RemoteBroker` - 159 edges
5. `PtySession` - 130 edges
6. `TabManager` - 125 edges
7. `GhosttySurfaceView` - 106 edges
8. `RemoteClientMessage` - 102 edges
9. `XCTest` - 99 edges
10. `QuikTermCore` - 94 edges

## Surprising Connections (you probably didn't know these)
- `RemoteMirroredWriteGuardTests` --calls--> `PaletteCommand`  [INFERRED]
  Tests/QuikTermTests/RemoteMirroredWriteGuardTests.swift → Sources/QuikTermCore/Commands/CommandStore.swift
- `BrowserCLIRoutingTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/BrowserCLITests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `ControlRouterTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/ControlRouterTests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `PeerConnectionsTests` --calls--> `Peer`  [INFERRED]
  Tests/QuikTermTests/PeerConnectionsTests.swift → Sources/QuikTermCore/Peer/PeerStore.swift
- `PeerFsRoutingTests` --calls--> `Peer`  [INFERRED]
  Tests/QuikTermTests/RemoteFileBrowserTests.swift → Sources/QuikTermCore/Peer/PeerStore.swift

## Import Cycles
- None detected.

## Communities (205 total, 22 thin omitted)

### Community 0 - "ConnectionHandler"
Cohesion: 0.10
Nodes (21): HTTPRequest, Data, String, ConnectionHandler, RemoteServer, RemoteServerError, badBindAddress, bind (+13 more)

### Community 1 - "ControlServer"
Cohesion: 0.12
Nodes (17): ControlServer, ControlServerError, bind, chmod, listen, pathTooLong, socket, DispatchSourceRead (+9 more)

### Community 2 - "RemoteServerTests"
Cohesion: 0.08
Nodes (20): maskedClientFrame(), RawSocketClient, RemoteServerTests, ServerFakeFacade, Bool, Data, Double, Int (+12 more)

### Community 3 - "PtySession"
Cohesion: 0.05
Nodes (26): DispatchSourceProcess, PtySession, PtySessionError, forkpty, Bool, Data, DispatchSourceRead, DispatchSourceWrite (+18 more)

### Community 4 - "remote-e2e.py"
Cohesion: 0.06
Nodes (54): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+46 more)

### Community 5 - "AIActivityMonitor"
Cohesion: 0.11
Nodes (16): DispatchSourceFileSystemObject, DirectoryChangeWatcher, FileChangeWatching, PeerFileWriteBack, PeerWriteBackReport, refused, saved, Data (+8 more)

### Community 6 - "RemoteBroker"
Cohesion: 0.08
Nodes (15): PeerFileOpening, PeerFileOpeningForPut, PeerFileOpeningForWrite, RemoteBroker, TimeInterval, Frame, binary, text (+7 more)

### Community 7 - "PaneLayoutSession"
Cohesion: 0.09
Nodes (17): PeerFetchProgress, PeerFetchResult, cancelled, failed, file, PeerFileFetch, Data, Double (+9 more)

### Community 8 - "RemoteServerMessage"
Cohesion: 0.07
Nodes (31): LenientJSONString, Raw, RemoteClientMessage, attach, auth, closeTab, createTab, detach (+23 more)

### Community 9 - ".parse"
Cohesion: 0.10
Nodes (4): Double, UInt16, AIConfigTests, QuikConfigTests

### Community 10 - "FileBrowserView"
Cohesion: 0.29
Nodes (4): ResizeHandleView, CGFloat, NSEvent, Void

### Community 11 - "QuikPathsTests"
Cohesion: 0.15
Nodes (5): FakeTokenStore, MirroredFileBrowsingTests, String, Tab, Void

### Community 13 - "TabItemView"
Cohesion: 0.06
Nodes (11): sessions, FakePaneFactory, Harness, Double, String, RemoteTabControllerTests, Bool, Int (+3 more)

### Community 14 - "app.js"
Cohesion: 0.06
Nodes (51): activeTab(), activeTabIndex(), appEl, applyLatchedCtrl(), closeOverlay(), createTerminal(), cycleFocusedPane(), cycleTab() (+43 more)

### Community 15 - "XCTest"
Cohesion: 0.06
Nodes (4): AppKit, QuikTermControl, QuikTermCore, XCTest

### Community 16 - "Connection"
Cohesion: 0.11
Nodes (17): Connection, Connection, ReplayGate, SessionAttachment, Stream, Bool, Data, Double (+9 more)

### Community 17 - "CommandPaletteView"
Cohesion: 0.12
Nodes (9): PeerFileWriteBrokerTests, PeerFileWriteDiskTests, Bool, Data, Int, StaticString, String, UInt (+1 more)

### Community 18 - "AppControlFacade"
Cohesion: 0.09
Nodes (13): AppControlFacade, paneCustomTitle(), Bool, Double, Int, NSView, ObjectIdentifier, RemoteTabHost (+5 more)

### Community 20 - "CLICommandTests"
Cohesion: 0.10
Nodes (8): Array, CLICommand, CLIParseError, Bool, Result, String, CLICommandTests, String

### Community 21 - ".newTab"
Cohesion: 0.12
Nodes (5): FocusView, Bool, NSView, String, TabManagerTests

### Community 22 - "AppDelegate"
Cohesion: 0.09
Nodes (15): PendingListing, PlaceholderPaneView, RemoteTabHost, Bool, CGFloat, Double, FileChangeWatcherMaking, Int (+7 more)

### Community 23 - "HelpView"
Cohesion: 0.21
Nodes (13): Frame, Bool, Data, WebSocketCodec, WebSocketFrameDecoder, WSOpcode, binary, close (+5 more)

### Community 24 - "RemoteAuth"
Cohesion: 0.14
Nodes (7): RemoteAuth, Bool, Date, Int, String, TimeInterval, RemoteAuthTests

### Community 25 - "PanelController"
Cohesion: 0.11
Nodes (16): S, MirrorOperation, createPane, removePane, reshape, retitlePane, retitleTab, MirrorState (+8 more)

### Community 26 - "XCTestCase"
Cohesion: 0.09
Nodes (24): Codable, CodingKey, CLIInvocation, ControlCodec, ControlErrorCode, ambiguous, badRequest, notFound (+16 more)

### Community 27 - "CommandPaletteViewTests"
Cohesion: 0.17
Nodes (10): Broke, PeerFileReadBrokerTests, ScriptedFile, Sent, binary, text, Data, Int (+2 more)

### Community 28 - "RemoteServeRegistrarTests"
Cohesion: 0.12
Nodes (15): Outcome, alreadyServed, disabled, failed, noCLI, registered, RemoteServeRegistrar, Bool (+7 more)

### Community 29 - "ControlFailure"
Cohesion: 0.14
Nodes (8): ControlFailure, String, PaletteFakeFacade, Bool, Double, Int, Result, String

### Community 30 - "RemoteFakeFacade"
Cohesion: 0.12
Nodes (7): RemoteFakeFacade, Bool, Double, Int, Result, String, Void

### Community 32 - "GhosttySurfaceView"
Cohesion: 0.08
Nodes (17): ghostty_surface_t, NSDraggingInfo, NSDragOperation, NSTextInputClient, GhosttySurfaceView, Bool, Int, NSCoder (+9 more)

### Community 33 - "NSView"
Cohesion: 0.08
Nodes (23): File Structure, Global Constraints, Phase A — Peer-side protocol, Phase B — Client side, Remote Tab Implementation Plan, Self-review notes, Task 10: `PeerStore`, and moving `PeerTokenStore`, Task 11: `RemoteTabController` — wiring a mirrored tab together (+15 more)

### Community 34 - "Edge"
Cohesion: 0.07
Nodes (23): CaseIterable, CGRect, NSPanel, NSRunningApplication, NSScreen, NSWindowDelegate, Edge, bottom (+15 more)

### Community 35 - "render"
Cohesion: 0.23
Nodes (11): paneAccentHex(), applyStripPlacement(), buildTabModel(), labelFor(), OPPOSITE, renderTabStrip(), SIDE_CLASSES, STRIP_COLLAPSE_BELOW_PX (+3 more)

### Community 36 - "FakeFacade"
Cohesion: 0.11
Nodes (7): BrowserCLIFacadeTests, Bool, FakeFacade, Bool, Int, Result, String

### Community 37 - ".applicationDidFinishLaunching"
Cohesion: 0.09
Nodes (21): AI CLI notifications, Alternative: plain LAN, Build, Command palette, Config, Control CLI (for humans and AI agents), File browser, Keyboard shortcuts (browser) (+13 more)

### Community 38 - "RemotePublicURLTests"
Cohesion: 0.05
Nodes (25): LinkDestination, browserTab, external, LinkRouting, Bool, String, RemotePublicURL, ServeDetection (+17 more)

### Community 39 - ".parameters"
Cohesion: 0.15
Nodes (7): CommandFilter, CommandParameter, CommandTemplate, Bool, String, CommandFilterTests, CommandTemplateTests

### Community 40 - "SystemDefaultsTests"
Cohesion: 0.11
Nodes (8): Bool, Data, Int, String, UInt8, WebSocketClientCodec, String, WebSocketClientCodecTests

### Community 41 - "SSHDestination"
Cohesion: 0.13
Nodes (7): PeerCapabilityGatingTests, NSMenu, RemoteTabHost, StaticString, String, Tab, UInt

### Community 42 - "FilesFakeFacade"
Cohesion: 0.09
Nodes (8): FilesFakeFacade, RemoteFilesFacadeTests, Bool, Double, Int, Result, String, Void

### Community 43 - "shortcuts.js"
Cohesion: 0.19
Nodes (18): renderHelp(), focusOverlayRoot(), createShortcuts(), CTRL_PUNCTUATION, isModifierOnly(), KEY_CODES, leaderBytes(), leaderLabel() (+10 more)

### Community 44 - "Foundation"
Cohesion: 0.08
Nodes (7): Darwin, Foundation, Never, QuikTermMuxShared, Security, fail(), String

### Community 45 - "Equatable"
Cohesion: 0.19
Nodes (16): Equatable, CandidateInfo, ControlNameResolver, ResolvedTarget, pane, tab, ResolveFailure, ambiguous (+8 more)

### Community 46 - "HotkeySpec"
Cohesion: 0.12
Nodes (11): Carbon.HIToolbox, EventHandlerRef, EventHotKeyRef, HotkeySpec, Int, String, UInt32, HotkeyManager (+3 more)

### Community 47 - ".resolve"
Cohesion: 0.21
Nodes (3): ControlNameResolverTests, Result, String

### Community 48 - "NSEvent"
Cohesion: 0.15
Nodes (7): ghostty_input_action_e, ghostty_input_mouse_button_e, ghostty_input_mouse_state_e, ghostty_input_scroll_mods_t, ghostty_input_mods_e, Int32, NSEvent

### Community 49 - "ClipboardPasteTests"
Cohesion: 0.16
Nodes (5): Data, NSPasteboard, ClipboardPasteTests, Data, NSPasteboard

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
Nodes (17): PeerSending, PeerStreamPool, Set, UInt8, RemoteTabController, RemoteTabPaneFactory, Bool, Data (+9 more)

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
Cohesion: 0.16
Nodes (13): MuxFrame, data, MuxFrameCodec, MuxFrameDecoder, Data, UInt16, UInt32, RelayLoop (+5 more)

### Community 58 - ".handle"
Cohesion: 0.24
Nodes (3): FilePathClickTests, Set, String

### Community 59 - "Global Constraints"
Cohesion: 0.11
Nodes (18): Global Constraints, Plan Self-Review (performed while writing), Remote Access Implementation Plan, Task 10: HTTP request parsing + WebSocket codec, Task 11: Remote protocol messages, Task 12: RemoteBroker + facade session lookup, Task 13: Static web client, Task 14: RemoteServer — NWListener, HTTP static, WS bridge (+10 more)

### Community 60 - ".finalText"
Cohesion: 0.19
Nodes (4): PeerTokenURL, Bool, String, PeerTokenURLTests

### Community 61 - "PaneTitleBar"
Cohesion: 0.18
Nodes (8): PaneTitleBar, CGFloat, NSCoder, NSEvent, NSMenu, NSRect, Void, PaneTitleBarTests

### Community 62 - "NSRange"
Cohesion: 0.16
Nodes (8): RemoteTabHost, Tab, RemoteTabRestoreTests, Bool, Int, RemoteTabHost, String, Tab

### Community 63 - ".upload"
Cohesion: 0.16
Nodes (8): Error, Failure, RemoteTransfer, Bool, Int32, String, Void, RemoteTransferArgsTests

### Community 64 - ".setUpAIWatch"
Cohesion: 0.19
Nodes (8): Mode, edit, list, params, saveTab, UUID, PaletteCommand, UUID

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
Cohesion: 0.20
Nodes (7): Locked, RemotePaneSessionTests, Data, String, T, TimeInterval, Void

### Community 69 - ".menu"
Cohesion: 0.14
Nodes (4): PeerFakeFacade, Bool, Result, String

### Community 70 - ".dockIcon"
Cohesion: 0.13
Nodes (14): Browser Tab Implementation Plan, Deviation from the spec (deliberate, please note), File Structure, Global Constraints, Self-Review, Task 1: Bookmark model and store, Task 2: Split a peer token out of a URL, Task 3: Keychain store for peer tokens (+6 more)

### Community 71 - "SavedTabStore"
Cohesion: 0.06
Nodes (29): FileManager, RemoteServeBaseCache, String, Key, leaf, split, Leaf, PaneLayoutSession (+21 more)

### Community 72 - ".makeFacade"
Cohesion: 0.12
Nodes (10): PeerFileWriteBackTests, PeerFileWriteBackUnitTests, Skip, Data, Int, RemoteTabHost, StaticString, UInt (+2 more)

### Community 73 - "SavedTab"
Cohesion: 0.14
Nodes (11): PeerEditRescue, PeerTransferTemp, Bool, Date, TimeInterval, PeerEditRescuePruneTests, PeerTransferTempPruneTests, Bool (+3 more)

### Community 74 - ".refilter"
Cohesion: 0.16
Nodes (9): CLIOutput, Bool, Int32, String, ControlData, ControlResponse, Bool, CLIOutputTests (+1 more)

### Community 75 - ".build"
Cohesion: 0.05
Nodes (22): NSApplication, NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, PaneContainer, AppDelegate, MainQueueScheduler, PaneLaunch (+14 more)

### Community 76 - "PtySessionLifecycleTests"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 77 - "String"
Cohesion: 0.11
Nodes (7): GridPriorityFakeFacade, Bool, Double, Int, Result, String, Void

### Community 78 - "QuikTermControl"
Cohesion: 0.09
Nodes (24): DispatchSemaphore, Network, NWPath, Endpoint, NetworkPathWatching, PeerClient, QueueScheduler, State (+16 more)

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
Cohesion: 0.18
Nodes (10): ghostty_action_s, ghostty_app_t, ghostty_target_s, GhosttyError, appFailed, configFailed, GhosttyRuntime, GhosttyRuntimeDelegate (+2 more)

### Community 83 - "PaneContainer"
Cohesion: 0.14
Nodes (15): DispatchTime, FakePathWatcher, PeerClientTests, PeerManualScheduler, StubPeer, DispatchQueue, Double, Int (+7 more)

### Community 84 - "TabColor"
Cohesion: 0.10
Nodes (13): HelpView, Section, Bool, NSAttributedString, NSCoder, NSEvent, NSRect, String (+5 more)

### Community 85 - "GhosttyDefaultsTests"
Cohesion: 0.31
Nodes (5): BrowserCLIRoutingTests, String, ManualScheduler, Double, Void

### Community 86 - "CommandStore"
Cohesion: 0.28
Nodes (6): Identifiable, Bookmark, BookmarkStore, String, UUID, BookmarkStoreTests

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
Cohesion: 0.14
Nodes (5): OverrideRejection, controlSocketPathTooLong, notAbsolute, Int, QuikPathsTests

### Community 92 - "ControlIDRegistry"
Cohesion: 0.46
Nodes (4): Object, ControlIDRegistry, String, WeakBox

### Community 94 - ".dismiss"
Cohesion: 0.22
Nodes (3): String, URLBarInput, URLBarInputTests

### Community 95 - "ResizeHandleView"
Cohesion: 0.07
Nodes (24): DispatchWorkItem, Entry, addPeer, newTab, peer, peerTab, NewPeerTab, ambiguous (+16 more)

### Community 96 - "paneDisplayTitle"
Cohesion: 0.31
Nodes (3): paneDisplayTitle(), String, PaneTitleTests

### Community 97 - ".testDragReordersTabs"
Cohesion: 0.08
Nodes (12): CryptoKit, RemoteBinaryChannel, RemoteFeature, RemoteFileTransfer, RunningDigest, Bool, Data, Int (+4 more)

### Community 98 - ".openTab"
Cohesion: 0.25
Nodes (3): PeerFsRoutingTests, RemoteTabHost, UInt8

### Community 99 - "Mode"
Cohesion: 0.20
Nodes (8): NSColor, NSImage, NSMenu, NSMenuItem, Void, TabColorMenu, Target, TabColorMenuTests

### Community 100 - ".update"
Cohesion: 0.26
Nodes (5): RemoteGridPriorityTests, StaticString, UInt, UInt16, UInt8

### Community 101 - "ControlIDsTests"
Cohesion: 0.14
Nodes (4): RemoteTabHostTests, RemoteTabHost, String, Tab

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
Cohesion: 0.08
Nodes (25): NSSplitView, NSSplitViewDelegate, PaneDirection, down, left, right, up, PaneSplitView (+17 more)

### Community 120 - "XCTestCase"
Cohesion: 0.14
Nodes (5): NSControl, NSEvent, NSTextView, Selector, Selector

### Community 121 - "TabBarPlacement"
Cohesion: 0.10
Nodes (10): NSView, SavedTabStore, PanelContentView, NSCoder, Void, TabManager, RemoteMuxSessionRefusalTests, FakeTitledView (+2 more)

### Community 122 - "Global Constraints"
Cohesion: 0.33
Nodes (5): Global Constraints, Remote Keybind Refit + Remote Splits Implementation Plan, Task 1 (Swift): `split` protocol message, Task 2 (client): rebind + split keys, Task 3: docs + verify

### Community 123 - ".draw"
Cohesion: 0.16
Nodes (10): NSBitmapImageRep, Int, write(), AppIcon, CGFloat, NSImage, NSRect, AppIconTests (+2 more)

### Community 124 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

### Community 125 - "AIConfigTests"
Cohesion: 0.29
Nodes (6): Clipboard and Refresh Button Implementation Plan, Global Constraints, Manual verification (after both tasks, by the user), Self-review notes, Task 1: A hidden Edit menu gives the app clipboard keys, Task 2: A refresh button in the browser toolbar

### Community 126 - ".after"
Cohesion: 0.09
Nodes (7): Bool, NSEvent, BrowserTabWiringTests, NSEvent, String, Tab, UInt16

### Community 129 - ".handleKeyEquivalent"
Cohesion: 0.19
Nodes (4): RemoteTabPickerTests, Int, String, TimeInterval

### Community 130 - ".encode"
Cohesion: 0.11
Nodes (7): FileTransferFakeFacade, Bool, Double, Result, StaticString, String, UInt

### Community 131 - "PaneSplitView"
Cohesion: 0.14
Nodes (17): mode_t, Dropped, PeerDiskFile, PeerFileDestination, PeerFileReceive, PeerFileWriting, Staged, Bool (+9 more)

### Community 132 - ".connect"
Cohesion: 0.18
Nodes (6): NSMenu, NSMenuItem, MenuPaletteParityTests, Bool, String, RemoteMenuTests

### Community 133 - "QuikConfig.swift"
Cohesion: 0.18
Nodes (4): PaneInfo, TabInfo, RemoteAddressabilityTests, RemoteMirroredAddressabilityTests

### Community 134 - ".finalText"
Cohesion: 0.08
Nodes (21): PeerConnecting, Connection, PeerBrowse, PeerConnections, Bool, DispatchTime, ObjectIdentifier, RemoteTabHost (+13 more)

### Community 135 - "ClipboardPasteTests"
Cohesion: 0.07
Nodes (13): RecordingPeerClient, RemoteLocalEditRoutingTests, Bool, Double, Int32, NSEvent, NSMenu, RemoteTabHost (+5 more)

### Community 136 - "PtySessionLifecycleTests"
Cohesion: 0.22
Nodes (8): Discoverability and Link Routing Implementation Plan, File Structure, Global Constraints, Self-Review, Task 1: Tab-switch chords in the tab label, Task 2: Menu and palette parity, Task 3: CLI browser verbs, Task 4: Terminal link routing

### Community 138 - ".run"
Cohesion: 0.22
Nodes (8): 1. Tab-switch chords in the tab label, 2. Menu and palette parity, 3. CLI browser verbs, 4. Terminal link routing, Discoverability and Link Routing — Design, Goal, Out of scope, Problem

### Community 140 - ".remoteVisibleTabs"
Cohesion: 0.16
Nodes (5): MirroredFileFetchTests, Int, RemoteTabHost, String, UInt32

### Community 141 - ".split"
Cohesion: 0.19
Nodes (12): Handle, PeerDiskFile, PeerFileReading, PeerFileSend, PeerFileSendSignals, Data, FileHandle, Int (+4 more)

### Community 142 - ".menu"
Cohesion: 0.26
Nodes (6): ghostty_input_key_s, GhosttyDefaultsTests, Bool, ghostty_config_t, ghostty_input_mods_e, UInt32

### Community 143 - ".buildMenu"
Cohesion: 0.20
Nodes (6): PaneContainer, Bool, NSCoder, NSMenu, String, Void

### Community 145 - "PaneBrowserAccessor.swift"
Cohesion: 0.50
Nodes (3): NSView, Bool, Tab

### Community 146 - "TabColor"
Cohesion: 0.17
Nodes (6): PeerFilePutBrokerTests, PeerFilePutDiskTests, Data, Int, String, UInt32

### Community 147 - "WSTestClient"
Cohesion: 0.29
Nodes (6): NSWindow, Bool, NSResponder, NSEvent, NSPoint, TabBarDragTests

### Community 149 - ".makeDelegate"
Cohesion: 0.15
Nodes (13): RemoteServerMessage, attached, authed, error, exited, fsAck, fsBegin, fsEnd (+5 more)

### Community 150 - "SystemDefaultsTests"
Cohesion: 0.22
Nodes (4): RemotePasteTests, Result, String, Void

### Community 151 - ".connect"
Cohesion: 0.21
Nodes (10): PeerDropResult, failed, PeerFileDrop, Bool, Data, Int, String, TimeInterval (+2 more)

### Community 152 - "String"
Cohesion: 0.11
Nodes (18): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+10 more)

### Community 153 - "Error"
Cohesion: 0.05
Nodes (31): mach_timebase_info_data_t, AIActivity, AIActivityMonitor, AIPaneState, AIProcess, Info, Phase, busy (+23 more)

### Community 154 - "HotkeyManager"
Cohesion: 0.11
Nodes (9): Bool, TabBarPlacement, bottom, left, right, top, RemoteIndicatorTests, RemoteTabHost (+1 more)

### Community 155 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.24
Nodes (3): CommandStore, CommandStoreTests, RemotePaletteEntriesDestructiveActionsTests

### Community 156 - ".remoteVisibleTabs"
Cohesion: 0.13
Nodes (8): GuardTestClient, RemoteMirroredWriteGuardTests, Bool, RemoteTabHost, Result, String, T, Tab

### Community 157 - ".withSockaddr"
Cohesion: 0.38
Nodes (3): Selector, ClipboardShortcutTests, String

### Community 158 - "v1.1.0"
Cohesion: 0.13
Nodes (14): Browser tabs, Changelog, Everywhere else, Fixes, Links, Notable fixes, Peer files, Performance (+6 more)

### Community 159 - "TabChordTests"
Cohesion: 0.11
Nodes (22): NSTextFieldDelegate, NSVisualEffectView, CommandPaletteView, FlippedContentView, FlippedEffectView, PaletteAction, PaletteEntry, bookmark (+14 more)

### Community 160 - "v1.1.0.md"
Cohesion: 0.25
Nodes (7): Browser tabs, Cut, copy and paste everywhere, Fixes worth calling out, Links open where you want them, Reach your session from a browser, Smaller things, Upgrading

### Community 161 - "BrowserToolbarTests"
Cohesion: 0.14
Nodes (8): QuikTermMain, Date, String, UserDefaults, CrashLogTests, String, UserDefaults, SystemDefaultsTests

### Community 162 - ".decode"
Cohesion: 0.28
Nodes (3): CallbackCounter, RemotePaneSurfaceTests, Int

### Community 163 - "RemoteServer.swift"
Cohesion: 0.20
Nodes (6): PeerFileDropTests, Data, Int, RemoteTabHost, String, UInt32

### Community 164 - "Int"
Cohesion: 0.20
Nodes (4): AppOpener, Bool, String, AppOpenerTests

### Community 165 - ".parse"
Cohesion: 0.15
Nodes (5): NSRange, NSRangePointer, Any, NSAttributedString, NSRect

### Community 166 - ".closeTab"
Cohesion: 0.13
Nodes (10): AddPeerOutcome, added, alreadyPaired, unreachableAddress, Peer, PeerStore, String, UUID (+2 more)

### Community 167 - "CodingKeys"
Cohesion: 0.11
Nodes (12): DataFileReader, FakePeerConnection, Full, ScriptedSink, Bool, Data, DispatchTime, Int (+4 more)

### Community 168 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.20
Nodes (8): PeerListingResult, failed, listing, FsEntry, FsListing, ScriptedPeerFs, Bool, Int

### Community 169 - "SmokeTests.swift"
Cohesion: 0.08
Nodes (21): NSButton, NSLayoutConstraint, Bool, CGFloat, Int, NSAttributedString, NSCoder, NSColor (+13 more)

### Community 170 - ".openSavedTab"
Cohesion: 0.15
Nodes (11): SavedTab, String, UUID, Mode, addPeer, peers, tabs, SavedBrowserTabPaletteEndsTests (+3 more)

### Community 171 - "TabBarPlacement"
Cohesion: 0.23
Nodes (4): ShellEnvironment, Bool, String, ShellEnvironmentTests

### Community 172 - ".ghosttyScrollMods"
Cohesion: 0.36
Nodes (3): SSHDetectTests, pid_t, String

### Community 173 - ".tab"
Cohesion: 0.13
Nodes (12): NSObject, NotificationPoster, Bool, String, UUID, Void, UNNotification, UNNotificationPresentationOptions (+4 more)

### Community 174 - "Int"
Cohesion: 0.23
Nodes (8): Runner, paths, Result, FakeRunner, RemoteTransferUploadTests, Int32, String, Void

### Community 175 - ".draw"
Cohesion: 0.30
Nodes (8): AnyObject, AppFacade, ControlScheduling, ControlRouter, Double, Result, String, Void

### Community 177 - "TabCustomNameTests"
Cohesion: 0.20
Nodes (11): PeerSend, ClipboardPaste, Item, String, RemotePaste, Bool, pid_t, Result (+3 more)

### Community 178 - ".makeFacade"
Cohesion: 0.11
Nodes (8): CommandPaletteViewTests, NSEvent, UInt16, CommandPaletteSavedTabTests, NSEvent, Selector, String, UInt16

### Community 179 - ".buildMenu"
Cohesion: 0.19
Nodes (5): RemoteFileBrowserViewTests, NSEvent, StaticString, UInt, UInt16

### Community 180 - "Remote tabs — manual verification checklist"
Cohesion: 0.13
Nodes (14): 1. Pairing (never once exercised against the real Keychain), 2. Picker layout and keyboard (hand-rolled frames, never once drawn), 3. The "New tab" race (the one branch built to refuse guessing), 4. The mirror itself, 5. Connection state (the status strip has never been drawn), 6. Restore, 7. The sizing trade-off (affects the person at the other desk), 8. Both security boundaries, end to end (+6 more)

### Community 181 - "SmokeTests.swift"
Cohesion: 0.12
Nodes (14): sockaddr, sockaddr_un, socklen_t, String, T, UInt64, UnixSocketAddress, PtySessionRelayTests (+6 more)

### Community 182 - ".performDragOperation"
Cohesion: 0.05
Nodes (26): NSKeyValueObservation, BrowserPaneView, Bool, CGFloat, Int, NSCoder, Void, InMemoryPeerTokenStore (+18 more)

### Community 183 - ".clipboardAction"
Cohesion: 0.24
Nodes (7): RelayFileDescriptor, Bool, Int, Int32, RelayFileDescriptorTests, Bool, Int32

### Community 184 - ".handle"
Cohesion: 0.14
Nodes (13): CustomStringConvertible, ConfigError, invalidValue, RemoteConfig, ResizePolicy, hiddenOnly, localWins, remoteWins (+5 more)

### Community 185 - ".run"
Cohesion: 0.18
Nodes (3): Data, UInt8, UnpairedPeerSender

### Community 186 - "StubPeer"
Cohesion: 0.18
Nodes (10): NSColor, TabColor, blue, green, orange, pink, purple, red (+2 more)

### Community 188 - "Phase"
Cohesion: 0.33
Nodes (6): Behaviour, coalescedFrames, emptyBinaryFrame, malformedFrame, oversizeButTerminatedHandshake, unauthorized

### Community 189 - "TabBarPlacement"
Cohesion: 0.16
Nodes (4): PeerPickerTests, NSEvent, String, UInt16

### Community 191 - "SmokeTests.swift"
Cohesion: 0.60
Nodes (3): Bool, NSAttributedString, String

### Community 192 - "TabCustomNameTests"
Cohesion: 0.20
Nodes (5): FileBrowserTests, Int, NSEvent, String, UInt16

### Community 194 - "ForegroundSource"
Cohesion: 0.50
Nodes (4): ForegroundSource, mirror, mux, surface

### Community 198 - "BrowserToolbarTests"
Cohesion: 0.10
Nodes (4): Notification, CommandPaletteActionTests, CommandPaletteBookmarkTests, String

### Community 201 - "RemotePaletteTests"
Cohesion: 0.10
Nodes (11): CodingKeys, color, detail, id, name, PaletteEntryInfo, PalettePayload, Bool (+3 more)

### Community 202 - "ControlRequest"
Cohesion: 0.54
Nodes (3): KeychainPeerTokenStore, Any, String

### Community 206 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.27
Nodes (5): PromptEventCoalescingTests, Bool, ObjectIdentifier, Tab, TimeInterval

### Community 207 - ".draggingEntered"
Cohesion: 0.22
Nodes (5): PeerStatusLineView, NSCoder, NSEvent, NSPoint, NSRect

### Community 211 - "ShortcutTests"
Cohesion: 0.39
Nodes (3): ShortcutTests, NSEvent, UInt16

## Knowledge Gaps
- **496 isolated node(s):** `PackageDescription`, `token`, `appEl`, `tabsEl`, `switcherEl` (+491 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **22 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `URL` connect `SavedTab` to `ConnectionHandler`, `ControlServer`, `RemoteServerTests`, `PaneSplitView`, `.handleKeyEquivalent`, `AIActivityMonitor`, `.finalText`, `PaneLayoutSession`, `RemoteBroker`, `.parse`, `.snapshotSession`, `.remoteVisibleTabs`, `QuikPathsTests`, `XCTest`, `CommandPaletteView`, `AppControlFacade`, `TabColor`, `AppDelegate`, `String`, `RemoteAuth`, `.testHideOnAttachCanBeTurnedOff`, `CommandPaletteViewTests`, `.remoteVisibleTabs`, `GhosttySurfaceView`, `BrowserToolbarTests`, `Edge`, `RemoteServer.swift`, `Int`, `FakeFacade`, `RemotePublicURLTests`, `.closeTab`, `.testHideOnAttachCanBeTurnedOff`, `SSHDestination`, `.openSavedTab`, `TabBarPlacement`, `FilesFakeFacade`, `NSEvent`, `Raw`, `.buildMenu`, `.performDragOperation`, `.ghosttyConfigURL`, `.finalText`, `TabBarPlacement`, `.resizeActiveDivider`, `.upload`, `TabCustomNameTests`, `NSRange`, `SavedTabStore`, `.makeFacade`, `.build`, `.testHideOnAttachCanBeTurnedOff`, `PaneContainer`, `CommandStore`, `.detect`, `.makeDelegate`, `.dismiss`, `.openTab`, `TabBarPlacement`, `.after`?**
  _High betweenness centrality (0.160) - this node is a cross-community bridge._
- **Why does `AppDelegate` connect `.build` to `ConnectionHandler`, `ControlServer`, `.handleKeyEquivalent`, `.connect`, `.finalText`, `ClipboardPasteTests`, `QuikPathsTests`, `.remoteVisibleTabs`, `AppControlFacade`, `AppControlFacade.swift`, `.newTab`, `RemoteAuth`, `Error`, `String`, `.testHideOnAttachCanBeTurnedOff`, `.withSockaddr`, `TabChordTests`, `BrowserToolbarTests`, `Edge`, `.closeTab`, `SSHDestination`, `.openSavedTab`, `.tab`, `HotkeySpec`, `.draw`, `.makeFacade`, `.performDragOperation`, `.run`, `.finalText`, `TabBarPlacement`, `NSRange`, `.setUpAIWatch`, `TabCustomNameTests`, `SavedTabStore`, `SavedTab`, `ControlRequest`, `.testHideOnAttachCanBeTurnedOff`, `.buildMenu`, `GhosttyRuntime`, `ShortcutTests`, `TabColor`, `CommandStore`, `ResizeHandleView`, `XCTestCase`, `TabBarPlacement`, `.draw`, `.after`?**
  _High betweenness centrality (0.108) - this node is a cross-community bridge._
- **Why does `ControlFailure` connect `ControlFailure` to `.encode`, `PaneSplitView`, `RemoteServerTests`, `RemoteBroker`, `.split`, `Connection`, `AppControlFacade`, `ControlArgs`, `RemoteAuth`, `XCTestCase`, `CommandPaletteViewTests`, `.remoteVisibleTabs`, `RemoteFakeFacade`, `FakeFacade`, `CodingKeys`, `FilesFakeFacade`, `Equatable`, `.draw`, `PaneSplitView`, `.upload`, `.menu`, `String`, `GhosttyDefaultsTests`?**
  _High betweenness centrality (0.046) - this node is a cross-community bridge._
- **Are the 94 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `BookmarkStore`) actually correct?**
  _`AppDelegate` has 94 INFERRED edges - model-reasoned connections that need verification._
- **Are the 3 inferred relationships involving `ControlFailure` (e.g. with `.testBrowserOpenFailurePropagates()` and `.setUpWithError()`) actually correct?**
  _`ControlFailure` has 3 INFERRED edges - model-reasoned connections that need verification._
- **Are the 59 inferred relationships involving `URL` (e.g. with `.writeConfigBack()` and `.save()`) actually correct?**
  _`URL` has 59 INFERRED edges - model-reasoned connections that need verification._
- **Are the 88 inferred relationships involving `RemoteBroker` (e.g. with `.attach()` and `.handleBinary()`) actually correct?**
  _`RemoteBroker` has 88 INFERRED edges - model-reasoned connections that need verification._