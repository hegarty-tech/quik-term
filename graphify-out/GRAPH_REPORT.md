# Graph Report - quik-term  (2026-08-04)

## Corpus Check
- 225 files · ~303,081 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 4214 nodes · 10991 edges · 191 communities (172 shown, 19 thin omitted)
- Extraction: 86% EXTRACTED · 14% INFERRED · 0% AMBIGUOUS · INFERRED: 1515 edges (avg confidence: 0.8)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `3128fe2e`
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
- MainQueueScheduler
- ControlRequest
- PtySessionLifecycleTests
- SmokeTests.swift
- NotificationPoster.swift
- .buildMenu
- .handle
- .run
- StubPeer
- RemotePaletteTests
- OverrideRejection
- .performDragOperation
- Phase

## God Nodes (most connected - your core abstractions)
1. `ControlFailure` - 206 edges
2. `AppDelegate` - 163 edges
3. `PtySession` - 121 edges
4. `RemoteBroker` - 119 edges
5. `TabManager` - 92 edges
6. `GhosttySurfaceView` - 90 edges
7. `XCTest` - 83 edges
8. `QuikTermCore` - 78 edges
9. `BrowserPaneView` - 73 edges
10. `CommandPaletteView` - 66 edges

## Surprising Connections (you probably didn't know these)
- `RemoteMirroredWriteGuardTests` --calls--> `PaletteCommand`  [INFERRED]
  Tests/QuikTermTests/RemoteMirroredWriteGuardTests.swift → Sources/QuikTermCore/Commands/CommandStore.swift
- `BrowserCLIRoutingTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/BrowserCLITests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `ControlRouterTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/ControlRouterTests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `RemoteTransferUploadTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `mountTabWithTerminals()` --calls--> `createPaneManager()`  [EXTRACTED]
  Tests/client/layout.test.js → Resources/remote/panes.js

## Import Cycles
- None detected.

## Communities (191 total, 19 thin omitted)

### Community 0 - "ConnectionHandler"
Cohesion: 0.08
Nodes (26): Error, GhosttyError, appFailed, configFailed, HTTPRequest, Data, String, ConnectionHandler (+18 more)

### Community 1 - "ControlServer"
Cohesion: 0.14
Nodes (15): ControlServer, ControlServerError, bind, listen, pathTooLong, socket, DispatchSourceRead, Double (+7 more)

### Community 2 - "RemoteServerTests"
Cohesion: 0.08
Nodes (21): maskedClientFrame(), RawSocketClient, RemoteServerTests, ServerFakeFacade, Bool, Data, Double, Int (+13 more)

### Community 3 - "PtySession"
Cohesion: 0.06
Nodes (24): DispatchSourceProcess, chmod, PtySession, PtySessionError, forkpty, listener, socketPathTooLong, Bool (+16 more)

### Community 4 - "remote-e2e.py"
Cohesion: 0.06
Nodes (54): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+46 more)

### Community 5 - "AIActivityMonitor"
Cohesion: 0.21
Nodes (8): mach_timebase_info_data_t, AIProcess, Info, pid_t, Set, String, UInt64, AIProcessNameTests

### Community 6 - "RemoteBroker"
Cohesion: 0.12
Nodes (11): RemoteBroker, Frame, binary, text, RemoteBrokerTests, Data, StaticString, TimeInterval (+3 more)

### Community 7 - "PaneLayoutSession"
Cohesion: 0.09
Nodes (24): DispatchWorkItem, FileManager, Tab, Key, leaf, split, Leaf, PaneLayoutSession (+16 more)

### Community 8 - "RemoteServerMessage"
Cohesion: 0.09
Nodes (21): RemoteClientMessage, attach, auth, closeTab, createTab, detach, fsCd, fsList (+13 more)

### Community 9 - ".parse"
Cohesion: 0.12
Nodes (3): Double, AIConfigTests, QuikConfigTests

### Community 10 - "FileBrowserView"
Cohesion: 0.08
Nodes (23): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+15 more)

### Community 11 - "QuikPathsTests"
Cohesion: 0.13
Nodes (10): QuikTermMain, Date, String, URL, UserDefaults, CrashLogTests, URL, String (+2 more)

### Community 12 - "TabInfo"
Cohesion: 0.10
Nodes (19): Codable, CodingKey, Key, leaf, split, LayoutNode, leaf, split (+11 more)

### Community 13 - "TabItemView"
Cohesion: 0.11
Nodes (7): Harness, RemoteTabControllerTests, Bool, Int, Int32, String, TimeInterval

### Community 14 - "app.js"
Cohesion: 0.06
Nodes (51): activeTab(), activeTabIndex(), appEl, applyLatchedCtrl(), closeOverlay(), createTerminal(), cycleFocusedPane(), cycleTab() (+43 more)

### Community 15 - "XCTest"
Cohesion: 0.07
Nodes (4): AppKit, QuikTermControl, QuikTermCore, XCTest

### Community 16 - "Connection"
Cohesion: 0.13
Nodes (15): AppFacade, Connection, ReplayGate, SessionAttachment, Stream, Bool, Data, Double (+7 more)

### Community 17 - "CommandPaletteView"
Cohesion: 0.15
Nodes (9): NSTextFieldDelegate, NSVisualEffectView, CommandPaletteView, FlippedContentView, FlippedEffectView, PaletteHeaderView, Bool, CGFloat (+1 more)

### Community 18 - "AppControlFacade"
Cohesion: 0.10
Nodes (12): AppControlFacade, Bool, Double, Int, NSView, ObjectIdentifier, Result, Set (+4 more)

### Community 20 - "CLICommandTests"
Cohesion: 0.10
Nodes (9): Array, CLICommand, CLIInvocation, CLIParseError, Bool, Result, String, CLICommandTests (+1 more)

### Community 21 - ".newTab"
Cohesion: 0.12
Nodes (6): Int, FocusView, Bool, NSView, String, TabManagerTests

### Community 22 - "AppDelegate"
Cohesion: 0.12
Nodes (7): AppIcon, CGFloat, NSImage, NSRect, QuikConfig, URL, PaletteActionCoverageTests

### Community 23 - "HelpView"
Cohesion: 0.20
Nodes (15): CryptoKit, Frame, Bool, Data, WebSocketCodec, WebSocketFrameDecoder, WSOpcode, binary (+7 more)

### Community 24 - "RemoteAuth"
Cohesion: 0.12
Nodes (10): RemoteAuth, Bool, Date, Int, String, TimeInterval, URL, RemoteAuthTests (+2 more)

### Community 25 - "PanelController"
Cohesion: 0.15
Nodes (13): MirrorOperation, createPane, removePane, reshape, retitlePane, retitleTab, MirrorState, PaneStyle (+5 more)

### Community 26 - "XCTestCase"
Cohesion: 0.16
Nodes (9): CLIOutput, Bool, Int32, String, CandidateInfo, ControlData, ControlResponse, CLIOutputTests (+1 more)

### Community 27 - "CommandPaletteViewTests"
Cohesion: 0.16
Nodes (5): NSControl, NSTextView, Selector, CommandPaletteBookmarkTests, Selector

### Community 28 - "RemoteServeRegistrarTests"
Cohesion: 0.12
Nodes (15): Outcome, alreadyServed, disabled, failed, noCLI, registered, RemoteServeRegistrar, Bool (+7 more)

### Community 29 - "ControlFailure"
Cohesion: 0.12
Nodes (6): PaletteFakeFacade, Bool, Double, Int, Result, String

### Community 30 - "RemoteFakeFacade"
Cohesion: 0.12
Nodes (7): RemoteFakeFacade, Bool, Double, Int, Result, String, Void

### Community 32 - "GhosttySurfaceView"
Cohesion: 0.08
Nodes (13): ghostty_surface_t, NSTextInputClient, GhosttySurfaceView, Any, Bool, Int, NSPasteboard, NSPoint (+5 more)

### Community 33 - "NSView"
Cohesion: 0.08
Nodes (23): File Structure, Global Constraints, Phase A — Peer-side protocol, Phase B — Client side, Remote Tab Implementation Plan, Self-review notes, Task 10: `PeerStore`, and moving `PeerTokenStore`, Task 11: `RemoteTabController` — wiring a mirrored tab together (+15 more)

### Community 34 - "Edge"
Cohesion: 0.07
Nodes (22): CaseIterable, CGRect, NSPanel, NSRunningApplication, NSScreen, NSWindowDelegate, Edge, bottom (+14 more)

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
Cohesion: 0.13
Nodes (7): Bool, Data, String, UInt8, WebSocketClientCodec, String, WebSocketClientCodecTests

### Community 41 - "SSHDestination"
Cohesion: 0.14
Nodes (12): Runner, Failure, RemoteTransfer, Bool, Int32, Result, String, URL (+4 more)

### Community 42 - "FilesFakeFacade"
Cohesion: 0.13
Nodes (6): FilesFakeFacade, Bool, Double, Int, Result, String

### Community 43 - "shortcuts.js"
Cohesion: 0.19
Nodes (18): renderHelp(), focusOverlayRoot(), createShortcuts(), CTRL_PUNCTUATION, isModifierOnly(), KEY_CODES, leaderBytes(), leaderLabel() (+10 more)

### Community 44 - "Foundation"
Cohesion: 0.07
Nodes (10): Carbon.HIToolbox, Darwin, Foundation, Network, Never, QuikTermMuxShared, Security, fail() (+2 more)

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
Cohesion: 0.16
Nodes (7): ghostty_input_mouse_button_e, ghostty_input_mouse_state_e, ghostty_input_scroll_mods_t, ghostty_input_mods_e, Int32, NSEvent, URL

### Community 49 - "ClipboardPasteTests"
Cohesion: 0.13
Nodes (9): ClipboardPaste, Item, Data, NSPasteboard, String, ClipboardPasteRemoteHelpersTests, ClipboardPasteTests, Data (+1 more)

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
Cohesion: 0.14
Nodes (15): AnyObject, PeerSending, RemoteTabController, RemoteTabPaneFactory, Bool, Data, Double, Set (+7 more)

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
Cohesion: 0.21
Nodes (5): PeerTokenURL, Bool, String, URL, PeerTokenURLTests

### Community 61 - "PaneTitleBar"
Cohesion: 0.18
Nodes (8): PaneTitleBar, CGFloat, NSCoder, NSEvent, NSMenu, NSRect, Void, PaneTitleBarTests

### Community 62 - "NSRange"
Cohesion: 0.18
Nodes (6): NSRange, NSRangePointer, NSAttributedString, NSCoder, NSRect, Void

### Community 63 - ".upload"
Cohesion: 0.27
Nodes (5): FakeRunner, RemoteTransferUploadTests, Int32, String, Void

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
Cohesion: 0.23
Nodes (3): pid_t, String, SSHDestinationTests

### Community 68 - ".resolve"
Cohesion: 0.15
Nodes (10): PtySessionTests, Locked, RemotePaneSessionTests, Bool, Data, Int32, String, T (+2 more)

### Community 69 - ".menu"
Cohesion: 0.17
Nodes (6): ControlFailure, String, PeerFakeFacade, Bool, Result, String

### Community 70 - ".dockIcon"
Cohesion: 0.13
Nodes (14): Browser Tab Implementation Plan, Deviation from the spec (deliberate, please note), File Structure, Global Constraints, Self-Review, Task 1: Bookmark model and store, Task 2: Split a peer token out of a URL, Task 3: Keychain store for peer tokens (+6 more)

### Community 71 - "SavedTabStore"
Cohesion: 0.13
Nodes (12): Bool, NSCoder, URL, Void, WKFrameInfo, WKNavigation, WKNavigationAction, WKNavigationActionPolicy (+4 more)

### Community 72 - ".makeFacade"
Cohesion: 0.19
Nodes (8): Identifiable, Peer, PeerStore, String, URL, UUID, PeerStoreTests, URL

### Community 73 - "SavedTab"
Cohesion: 0.12
Nodes (8): RemoteServeBaseCache, String, URL, AppDelegateOwnRemoteTests, OwnRemoteServeBaseSeedTests, RemoteServeBaseCacheTests, Tab, URL

### Community 74 - ".refilter"
Cohesion: 0.14
Nodes (3): Notification, CommandPaletteActionTests, String

### Community 76 - "PtySessionLifecycleTests"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 77 - "String"
Cohesion: 0.12
Nodes (6): GridPriorityFakeFacade, Bool, Double, Result, String, Void

### Community 78 - "QuikTermControl"
Cohesion: 0.12
Nodes (20): ControlScheduling, Endpoint, PeerClient, QueueScheduler, State, connecting, live, refused (+12 more)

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

### Community 85 - "GhosttyDefaultsTests"
Cohesion: 0.29
Nodes (5): BrowserCLIRoutingTests, String, ManualScheduler, Double, Void

### Community 86 - "CommandStore"
Cohesion: 0.26
Nodes (7): Bookmark, BookmarkStore, String, URL, UUID, BookmarkStoreTests, URL

### Community 87 - "RingBuffer"
Cohesion: 0.36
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

### Community 93 - ".makeDelegate"
Cohesion: 0.21
Nodes (3): String, PeerTokenStoring, BrowserOwnRemoteRefusalTests

### Community 94 - ".dismiss"
Cohesion: 0.20
Nodes (4): String, URL, URLBarInput, URLBarInputTests

### Community 95 - "ResizeHandleView"
Cohesion: 0.27
Nodes (3): ghostty_input_action_e, ghostty_input_key_s, String

### Community 96 - "paneDisplayTitle"
Cohesion: 0.31
Nodes (3): paneDisplayTitle(), String, PaneTitleTests

### Community 97 - ".testDragReordersTabs"
Cohesion: 0.26
Nodes (3): RemoteMirroredAddressabilityTests, RemoteVisibilityTests, XCTestCase

### Community 98 - ".openTab"
Cohesion: 0.16
Nodes (7): CommandStore, URL, CommandStoreTests, URL, RemotePaletteEntriesDestructiveActionsTests, URL, RemoteMuxSessionRefusalTests

### Community 99 - "Mode"
Cohesion: 0.20
Nodes (8): NSColor, NSImage, NSMenu, NSMenuItem, Void, TabColorMenu, Target, TabColorMenuTests

### Community 100 - ".update"
Cohesion: 0.25
Nodes (6): RemoteGridPriorityTests, Int, StaticString, UInt, UInt16, UInt8

### Community 101 - "ControlIDsTests"
Cohesion: 0.16
Nodes (10): PlaceholderPaneView, RemoteTabHost, Bool, Data, NSSize, NSView, String, Tab (+2 more)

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
Nodes (23): NSSplitView, NSSplitViewDelegate, PaneDirection, down, left, right, up, PaneSplitView (+15 more)

### Community 120 - "XCTestCase"
Cohesion: 0.21
Nodes (5): CommandPaletteSavedTabTests, NSEvent, Selector, String, UInt16

### Community 121 - "TabBarPlacement"
Cohesion: 0.17
Nodes (9): NSView, CustomTitledPane, PaneContainer, paneCustomTitle(), Void, TabManager, FakeTitledView, RemoteSessionsPayloadTests (+1 more)

### Community 122 - "Global Constraints"
Cohesion: 0.33
Nodes (5): Global Constraints, Remote Keybind Refit + Remote Splits Implementation Plan, Task 1 (Swift): `split` protocol message, Task 2 (client): rebind + split keys, Task 3: docs + verify

### Community 123 - ".draw"
Cohesion: 0.24
Nodes (6): NSBitmapImageRep, Int, write(), AppIconTests, Int, NSImage

### Community 124 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

### Community 125 - "AIConfigTests"
Cohesion: 0.29
Nodes (6): Clipboard and Refresh Button Implementation Plan, Global Constraints, Manual verification (after both tasks, by the user), Self-review notes, Task 1: A hidden Edit menu gives the app clipboard keys, Task 2: A refresh button in the browser toolbar

### Community 126 - ".after"
Cohesion: 0.10
Nodes (7): Int, NSEvent, BrowserTabWiringTests, NSEvent, String, Tab, UInt16

### Community 129 - ".handleKeyEquivalent"
Cohesion: 0.18
Nodes (5): CommandPaletteViewTests, PaletteSaveTabGateTests, Bool, NSEvent, UInt16

### Community 130 - ".encode"
Cohesion: 0.11
Nodes (19): FsEntry, FsListing, LenientJSONString, Raw, RemoteServerMessage, attached, authed, error (+11 more)

### Community 131 - "PaneSplitView"
Cohesion: 0.24
Nodes (7): NSWindow, Bool, NSResponder, Tab, NSEvent, NSPoint, TabBarDragTests

### Community 132 - ".connect"
Cohesion: 0.29
Nodes (3): RemoteFilesFacadeTests, URL, Void

### Community 133 - "QuikConfig.swift"
Cohesion: 0.54
Nodes (3): KeychainPeerTokenStore, Any, String

### Community 134 - ".finalText"
Cohesion: 0.18
Nodes (3): RemoteTabHostTests, String, Tab

### Community 135 - "ClipboardPasteTests"
Cohesion: 0.13
Nodes (8): RemoteLocalEditRoutingTests, Bool, Double, NSEvent, NSMenu, String, Tab, UInt8

### Community 136 - "PtySessionLifecycleTests"
Cohesion: 0.22
Nodes (8): Discoverability and Link Routing Implementation Plan, File Structure, Global Constraints, Self-Review, Task 1: Tab-switch chords in the tab label, Task 2: Menu and palette parity, Task 3: CLI browser verbs, Task 4: Terminal link routing

### Community 137 - ".webView"
Cohesion: 0.10
Nodes (10): NSKeyValueObservation, BrowserPaneView, CGFloat, Int, BrowserPaneViewBookmarkTests, BrowserToolbarTests, String, WebKit (+2 more)

### Community 138 - ".run"
Cohesion: 0.22
Nodes (8): 1. Tab-switch chords in the tab label, 2. Menu and palette parity, 3. CLI browser verbs, 4. Terminal link routing, Discoverability and Link Routing — Design, Goal, Out of scope, Problem

### Community 139 - ".snapshotSession"
Cohesion: 0.14
Nodes (13): NSButton, NSLayoutConstraint, NSCoder, Bool, CGFloat, Int, NSCoder, NSSize (+5 more)

### Community 140 - ".remoteVisibleTabs"
Cohesion: 0.21
Nodes (8): PeerClientTests, PeerManualScheduler, Double, StaticString, TimeInterval, UInt, URL, Void

### Community 141 - ".split"
Cohesion: 0.36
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
Cohesion: 0.41
Nodes (3): QuikPaths, String, URL

### Community 149 - ".makeDelegate"
Cohesion: 0.10
Nodes (11): CodingKeys, color, detail, id, name, PaletteEntryInfo, PalettePayload, Bool (+3 more)

### Community 150 - "SystemDefaultsTests"
Cohesion: 0.15
Nodes (9): RemotePaste, pid_t, Result, String, Void, RemotePasteTests, Result, String (+1 more)

### Community 151 - ".connect"
Cohesion: 0.46
Nodes (3): ShortcutTests, NSEvent, UInt16

### Community 152 - "String"
Cohesion: 0.38
Nodes (3): Selector, ClipboardShortcutTests, String

### Community 153 - "Error"
Cohesion: 0.24
Nodes (3): InMemoryPeerTokenStore, BrowserTabModelTests, InMemoryPeerTokenStoreTests

### Community 154 - "HotkeyManager"
Cohesion: 0.20
Nodes (11): Equatable, RemoteConfig, ResizePolicy, hiddenOnly, localWins, remoteWins, ScreenChoice, main (+3 more)

### Community 155 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.14
Nodes (13): NSTextField, PaletteAction, PaletteEntry, bookmark, command, openTab, saveTab, PaletteRowView (+5 more)

### Community 156 - ".remoteVisibleTabs"
Cohesion: 0.23
Nodes (6): GuardTestClient, RemoteMirroredWriteGuardTests, Bool, String, Tab, URL

### Community 157 - ".withSockaddr"
Cohesion: 0.29
Nodes (3): BrowserPaneResponderTests, FocusableView, Bool

### Community 158 - "v1.1.0"
Cohesion: 0.22
Nodes (8): Browser tabs, Changelog, Everywhere else, Links, Notable fixes, Remote access, Upgrading, v1.1.0

### Community 159 - "TabChordTests"
Cohesion: 0.19
Nodes (5): CallbackCounter, RemotePaneSurfaceTests, Int, Int32, String

### Community 160 - "v1.1.0.md"
Cohesion: 0.25
Nodes (7): Browser tabs, Cut, copy and paste everywhere, Fixes worth calling out, Links open where you want them, Reach your session from a browser, Smaller things, Upgrading

### Community 163 - "RemoteServer.swift"
Cohesion: 0.29
Nodes (6): Bool, TabBarPlacement, bottom, left, right, top

### Community 164 - "Int"
Cohesion: 0.10
Nodes (10): sessions, FakePaneFactory, RecordingPeerClient, Bool, Data, Double, Int, String (+2 more)

### Community 165 - ".parse"
Cohesion: 0.27
Nodes (4): NSView, ObjectIdentifier, AIActivityMonitorTests, String

### Community 166 - ".closeTab"
Cohesion: 0.20
Nodes (10): sockaddr, sockaddr_un, socklen_t, T, UnixSocketAddress, PtySessionRelayTests, Data, Int32 (+2 more)

### Community 168 - ".testHideOnAttachCanBeTurnedOff"
Cohesion: 0.20
Nodes (5): AppOpener, Bool, String, URL, AppOpenerTests

### Community 170 - ".openSavedTab"
Cohesion: 0.18
Nodes (8): SavedTab, SavedTabStore, String, URL, UUID, SavedBrowserTabPaletteEndsTests, SavedTabStoreTests, URL

### Community 171 - "TabBarPlacement"
Cohesion: 0.21
Nodes (5): ShellEnvironment, Bool, String, URL, ShellEnvironmentTests

### Community 172 - ".ghosttyScrollMods"
Cohesion: 0.36
Nodes (3): SSHDetectTests, pid_t, String

### Community 173 - ".tab"
Cohesion: 0.16
Nodes (5): PanelContentView, String, URL, CommandPaletteIntegrationTests, SavedTabIntegrationTests

### Community 174 - "Int"
Cohesion: 0.07
Nodes (18): NSApplication, NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, PaneContainer, AppDelegate, MainQueueScheduler, PaneLaunch (+10 more)

### Community 175 - ".draw"
Cohesion: 0.50
Nodes (4): ForegroundSource, mirror, mux, surface

### Community 176 - "Phase"
Cohesion: 0.26
Nodes (6): AIActivity, AIActivityMonitor, AIPaneState, Step, Bool, Void

### Community 178 - "MainQueueScheduler"
Cohesion: 0.22
Nodes (6): ForegroundCommand, pid_t, Set, String, UInt64, ForegroundCommandTests

### Community 179 - "ControlRequest"
Cohesion: 0.19
Nodes (8): ControlCodec, ControlErrorCode, ambiguous, badRequest, notFound, paneBusy, waitTimeout, ControlRequest

### Community 180 - "PtySessionLifecycleTests"
Cohesion: 0.19
Nodes (4): PtySessionLifecycleTests, Bool, pid_t, TimeInterval

### Community 181 - "SmokeTests.swift"
Cohesion: 0.33
Nodes (6): Mode, edit, list, params, saveTab, UUID

### Community 183 - ".buildMenu"
Cohesion: 0.30
Nodes (3): NSMenu, NSMenuItem, RemoteMenuTests

### Community 184 - ".handle"
Cohesion: 0.38
Nodes (5): ControlRouter, Double, Result, String, Void

### Community 185 - ".run"
Cohesion: 0.31
Nodes (3): AIActivityStateTests, Bool, Int

### Community 186 - "StubPeer"
Cohesion: 0.25
Nodes (9): Behaviour, coalescedFrames, malformedFrame, unauthorized, StubPeer, Int, NWConnection, NWListener (+1 more)

### Community 188 - "OverrideRejection"
Cohesion: 0.29
Nodes (7): CustomStringConvertible, OverrideRejection, controlSocketPathTooLong, notAbsolute, Int, ConfigError, invalidValue

### Community 190 - "Phase"
Cohesion: 0.50
Nodes (4): Phase, busy, idle, waiting

## Knowledge Gaps
- **449 isolated node(s):** `PackageDescription`, `token`, `appEl`, `tabsEl`, `switcherEl` (+444 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **19 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `AppDelegate` connect `Int` to `ConnectionHandler`, `ControlServer`, `QuikConfig.swift`, `ClipboardPasteTests`, `PaneLayoutSession`, `.webView`, `FileBrowserView`, `QuikPathsTests`, `.split`, `CommandPaletteView`, `AppControlFacade`, `AppControlFacade.swift`, `.newTab`, `AppDelegate`, `.connect`, `String`, `RemoteAuth`, `RemoteServeRegistrarTests`, `.withSockaddr`, `GhosttySurfaceView`, `Edge`, `RemotePublicURLTests`, `.parameters`, `.openSavedTab`, `.tab`, `HotkeySpec`, `Phase`, `.buildMenu`, `.handle`, `.setUpAIWatch`, `SavedTab`, `.buildMenu`, `GhosttyRuntime`, `TabColor`, `CommandStore`, `.makeDelegate`, `.openTab`, `TabBarPlacement`, `.after`?**
  _High betweenness centrality (0.117) - this node is a cross-community bridge._
- **Why does `ControlFailure` connect `.menu` to `ConnectionHandler`, `RemoteServerTests`, `.connect`, `Connection`, `AppControlFacade`, `ControlArgs`, `.newTab`, `HotkeyManager`, `ControlFailure`, `RemoteFakeFacade`, `FakeFacade`, `FilesFakeFacade`, `PaneSplitView`, `ControlRequest`, `.handle`, `RemotePaletteTests`, `String`, `QuikTermControl`, `PaneContainer`, `GhosttyDefaultsTests`?**
  _High betweenness centrality (0.066) - this node is a cross-community bridge._
- **Why does `PtySession` connect `PtySession` to `ConnectionHandler`, `RemoteServerTests`, `RemoteBroker`, `.finalText`, `.remoteVisibleTabs`, `Connection`, `AppControlFacade`, `RemoteAuth`, `.remoteVisibleTabs`, `ControlFailure`, `RemoteFakeFacade`, `TabChordTests`, `GhosttySurfaceView`, `FakeFacade`, `.closeTab`, `FilesFakeFacade`, `Foundation`, `Int`, `PaneSplitView`, `PtySessionLifecycleTests`, `.handleShortcut`, `RemotePaletteTests`, `.resolve`, `.menu`, `String`, `RingBuffer`, `.openTab`, `.update`?**
  _High betweenness centrality (0.055) - this node is a cross-community bridge._
- **Are the 37 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `BookmarkStore`) actually correct?**
  _`AppDelegate` has 37 INFERRED edges - model-reasoned connections that need verification._
- **Are the 22 inferred relationships involving `PtySession` (e.g. with `.makeTerminalPane()` and `MuxFrameDecoder`) actually correct?**
  _`PtySession` has 22 INFERRED edges - model-reasoned connections that need verification._
- **Are the 65 inferred relationships involving `RemoteBroker` (e.g. with `.attach()` and `.handleBinary()`) actually correct?**
  _`RemoteBroker` has 65 INFERRED edges - model-reasoned connections that need verification._
- **What connects `PackageDescription`, `token`, `appEl` to the rest of the system?**
  _449 weakly-connected nodes found - possible documentation gaps or missing edges._