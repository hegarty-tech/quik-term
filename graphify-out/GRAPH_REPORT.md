# Graph Report - quik-term  (2026-07-29)

## Corpus Check
- 170 files · ~194,448 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 2846 nodes · 7036 edges · 129 communities (113 shown, 16 thin omitted)
- Extraction: 88% EXTRACTED · 12% INFERRED · 0% AMBIGUOUS · INFERRED: 832 edges (avg confidence: 0.8)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `87ac0cef`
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

## God Nodes (most connected - your core abstractions)
1. `ControlFailure` - 111 edges
2. `AppDelegate` - 105 edges
3. `PtySession` - 102 edges
4. `RemoteBroker` - 90 edges
5. `NSView` - 87 edges
6. `GhosttySurfaceView` - 77 edges
7. `CommandPaletteView` - 58 edges
8. `RemoteBrokerTests` - 58 edges
9. `XCTest` - 56 edges
10. `TabManager` - 55 edges

## Surprising Connections (you probably didn't know these)
- `ControlRouterTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/ControlRouterTests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `AIActivityMonitorTests` --calls--> `NSView`  [INFERRED]
  Tests/QuikTermTests/AIActivityTests.swift → Sources/QuikTermCore/Ghostty/PaneSurfaceAccessor.swift
- `RemoteTransferArgsTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `RemoteTransferUploadTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `mountTabWithTerminals()` --calls--> `createPaneManager()`  [EXTRACTED]
  Tests/client/layout.test.js → Resources/remote/panes.js

## Import Cycles
- None detected.

## Communities (129 total, 16 thin omitted)

### Community 0 - "ConnectionHandler"
Cohesion: 0.06
Nodes (39): CryptoKit, DispatchQueue, Network, NWConnection, NWListener, HTTPRequest, Data, String (+31 more)

### Community 1 - "ControlServer"
Cohesion: 0.06
Nodes (38): sockaddr, sockaddr_un, socklen_t, ControlServer, ControlServerError, bind, listen, pathTooLong (+30 more)

### Community 2 - "RemoteServerTests"
Cohesion: 0.14
Nodes (15): maskedClientFrame(), RawSocketClient, RemoteServerTests, Data, Int32, StaticString, TimeInterval, UInt (+7 more)

### Community 3 - "PtySession"
Cohesion: 0.06
Nodes (23): DispatchSourceProcess, DispatchSourceWrite, chmod, PtySession, PtySessionError, forkpty, listener, socketPathTooLong (+15 more)

### Community 4 - "remote-e2e.py"
Cohesion: 0.06
Nodes (54): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+46 more)

### Community 5 - "AIActivityMonitor"
Cohesion: 0.05
Nodes (30): mach_timebase_info_data_t, AIActivity, AIActivityMonitor, AIPaneState, AIProcess, Info, Phase, busy (+22 more)

### Community 6 - "RemoteBroker"
Cohesion: 0.10
Nodes (12): RemoteBroker, Frame, binary, text, RemoteBrokerTests, Data, StaticString, TimeInterval (+4 more)

### Community 7 - "PaneLayoutSession"
Cohesion: 0.10
Nodes (25): CodingKey, DispatchWorkItem, FileManager, Key, leaf, split, Leaf, PaneLayoutSession (+17 more)

### Community 8 - "RemoteServerMessage"
Cohesion: 0.07
Nodes (37): Decodable, Encodable, Equatable, FsEntry, FsListing, PaletteEntryInfo, PalettePayload, Raw (+29 more)

### Community 9 - ".parse"
Cohesion: 0.11
Nodes (3): Double, URL, QuikConfigTests

### Community 10 - "FileBrowserView"
Cohesion: 0.08
Nodes (23): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+15 more)

### Community 11 - "QuikPathsTests"
Cohesion: 0.12
Nodes (10): OverrideRejection, controlSocketPathTooLong, notAbsolute, QuikPaths, Int, String, URL, String (+2 more)

### Community 12 - "TabInfo"
Cohesion: 0.10
Nodes (27): Codable, ControlCodec, ControlErrorCode, ambiguous, badRequest, notFound, paneBusy, waitTimeout (+19 more)

### Community 13 - "TabItemView"
Cohesion: 0.14
Nodes (13): NSLayoutConstraint, NSCoder, Bool, CGFloat, Int, NSCoder, NSEvent, NSMenu (+5 more)

### Community 14 - "app.js"
Cohesion: 0.07
Nodes (38): appEl, applyLatchedCtrl(), closeOverlay(), createTerminal(), filesState, fillFiles(), fillPalette(), fitAll() (+30 more)

### Community 15 - "XCTest"
Cohesion: 0.11
Nodes (3): AppKit, QuikTermCore, XCTest

### Community 16 - "Connection"
Cohesion: 0.16
Nodes (12): Connection, ReplayGate, SessionAttachment, Stream, Bool, Data, ObjectIdentifier, String (+4 more)

### Community 17 - "CommandPaletteView"
Cohesion: 0.12
Nodes (21): NSTextField, NSTextFieldDelegate, NSVisualEffectView, CommandPaletteView, FlippedContentView, FlippedEffectView, PaletteAction, PaletteEntry (+13 more)

### Community 18 - "AppControlFacade"
Cohesion: 0.14
Nodes (7): AppControlFacade, Bool, Int, Result, String, URL, Void

### Community 20 - "CLICommandTests"
Cohesion: 0.10
Nodes (12): Never, fail(), String, Array, CLICommand, CLIInvocation, CLIParseError, Bool (+4 more)

### Community 21 - ".newTab"
Cohesion: 0.10
Nodes (11): Bool, Int, NSSize, String, Void, Tab, TabManager, FocusView (+3 more)

### Community 22 - "AppDelegate"
Cohesion: 0.07
Nodes (16): NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, PaneContainer, AppDelegate, MainQueueScheduler, Any, Double (+8 more)

### Community 23 - "HelpView"
Cohesion: 0.11
Nodes (14): HelpView, Section, Bool, NSAttributedString, NSCoder, NSEvent, NSRect, String (+6 more)

### Community 24 - "RemoteAuth"
Cohesion: 0.14
Nodes (10): RemoteAuth, Bool, Date, Int, String, TimeInterval, URL, RemoteAuthTests (+2 more)

### Community 25 - "PanelController"
Cohesion: 0.10
Nodes (14): NSApplication, NSPanel, NSResponder, NSRunningApplication, NSScreen, NSWindowDelegate, PanelController, Bool (+6 more)

### Community 26 - "XCTestCase"
Cohesion: 0.18
Nodes (7): CLIOutput, Bool, Int32, String, ControlData, ControlResponse, CLIOutputTests

### Community 27 - "CommandPaletteViewTests"
Cohesion: 0.15
Nodes (7): NSControl, NSTextView, Selector, CommandPaletteViewTests, NSEvent, Selector, UInt16

### Community 28 - "RemoteServeRegistrarTests"
Cohesion: 0.12
Nodes (15): Outcome, alreadyServed, disabled, failed, noCLI, registered, RemoteServeRegistrar, Bool (+7 more)

### Community 29 - "ControlFailure"
Cohesion: 0.15
Nodes (5): PaletteFakeFacade, Bool, Int, Result, String

### Community 30 - "RemoteFakeFacade"
Cohesion: 0.17
Nodes (7): ControlFailure, String, RemoteFakeFacade, Bool, Int, Result, String

### Community 32 - "GhosttySurfaceView"
Cohesion: 0.09
Nodes (14): ghostty_input_scroll_mods_t, ghostty_surface_t, NSDraggingInfo, NSDragOperation, NSTextInputClient, GhosttySurfaceView, Bool, Int32 (+6 more)

### Community 33 - "NSView"
Cohesion: 0.13
Nodes (5): ServerFakeFacade, Bool, Int, Result, String

### Community 34 - "Edge"
Cohesion: 0.23
Nodes (4): CGRect, PanelGeometry, CGFloat, PanelGeometryTests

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
Cohesion: 0.18
Nodes (8): RemotePublicURL, Bool, Data, String, UInt16, RemotePublicURLTests, Data, String

### Community 39 - ".parameters"
Cohesion: 0.15
Nodes (7): CommandFilter, CommandParameter, CommandTemplate, Bool, String, CommandFilterTests, CommandTemplateTests

### Community 40 - "SystemDefaultsTests"
Cohesion: 0.13
Nodes (10): QuikTermMain, Date, String, URL, UserDefaults, CrashLogTests, URL, String (+2 more)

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
Cohesion: 0.13
Nodes (5): Carbon.HIToolbox, Darwin, Foundation, QuikTermMuxShared, Security

### Community 45 - "Equatable"
Cohesion: 0.18
Nodes (15): CandidateInfo, ControlNameResolver, ResolvedTarget, pane, tab, ResolveFailure, ambiguous, badRequest (+7 more)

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
Cohesion: 0.16
Nodes (3): ClipboardPasteTests, Data, NSPasteboard

### Community 50 - "PaneSplitView"
Cohesion: 0.13
Nodes (13): NSSplitView, NSSplitViewDelegate, PaneDirection, down, left, right, up, PaneSplitView (+5 more)

### Community 51 - "layout.js"
Cohesion: 0.25
Nodes (17): applyRatios(), asLeaf(), asSplit(), clampRatio(), flexValue(), hasVisibleLeaf(), layoutRatios(), layoutStructure() (+9 more)

### Community 52 - "panes.test.js"
Cohesion: 0.14
Nodes (9): createPaneManager(), createStreamPool(), FakeDocument, makeElement(), fakeClient(), fakeTerminals(), setup(), tabA() (+1 more)

### Community 53 - "TabManager"
Cohesion: 0.16
Nodes (8): paneCustomTitle(), NSView, PaneDimOverlay, PaneFocusRing, NSPoint, FakeTitledView, RemoteSessionsPayloadTests, String

### Community 54 - "overlay-focus.test.js"
Cohesion: 0.23
Nodes (12): caretOf(), focusField(), buildSections(), clampIndex(), filterEntries(), flattenSections(), paletteRunMessage(), renderPalette() (+4 more)

### Community 55 - "CommandPaletteSavedTabTests"
Cohesion: 0.17
Nodes (5): CommandPaletteSavedTabTests, NSEvent, Selector, String, UInt16

### Community 56 - "AppOpenerTests"
Cohesion: 0.18
Nodes (5): AppOpener, Bool, String, URL, AppOpenerTests

### Community 57 - ".handleShortcut"
Cohesion: 0.15
Nodes (6): Bool, Int, NSEvent, ShortcutTests, NSEvent, UInt16

### Community 58 - ".handle"
Cohesion: 0.20
Nodes (11): AnyObject, AppFacade, ControlScheduling, ControlRouter, Double, Result, String, Void (+3 more)

### Community 59 - "Global Constraints"
Cohesion: 0.11
Nodes (18): Global Constraints, Plan Self-Review (performed while writing), Remote Access Implementation Plan, Task 10: HTTP request parsing + WebSocket codec, Task 11: Remote protocol messages, Task 12: RemoteBroker + facade session lookup, Task 13: Static web client, Task 14: RemoteServer — NWListener, HTTP static, WS bridge (+10 more)

### Community 60 - ".finalText"
Cohesion: 0.15
Nodes (9): RemotePaste, pid_t, Result, String, Void, RemotePasteTests, Result, String (+1 more)

### Community 61 - "PaneTitleBar"
Cohesion: 0.18
Nodes (8): PaneTitleBar, CGFloat, NSCoder, NSEvent, NSMenu, NSRect, Void, PaneTitleBarTests

### Community 62 - "NSRange"
Cohesion: 0.15
Nodes (6): NSRange, NSRangePointer, Any, NSAttributedString, NSCoder, NSRect

### Community 63 - ".upload"
Cohesion: 0.24
Nodes (7): Runner, Result, FakeRunner, RemoteTransferUploadTests, Int32, String, Void

### Community 64 - ".setUpAIWatch"
Cohesion: 0.13
Nodes (12): NSObject, NotificationPoster, Bool, String, UUID, Void, UNNotification, UNNotificationPresentationOptions (+4 more)

### Community 66 - ".argv"
Cohesion: 0.11
Nodes (18): Global Constraints, Remote UI Parity Implementation Plan, Self-Review, Task 10: Multi-pane terminals, Task 11: Shortcuts and iOS accessory row, Task 12: Help overlay, Task 13: Command palette overlay, Task 14: File browser overlay (+10 more)

### Community 67 - ".parse"
Cohesion: 0.21
Nodes (5): SSHDestination, pid_t, Set, String, SSHDestinationTests

### Community 68 - ".resolve"
Cohesion: 0.24
Nodes (3): FilePathClickTests, Set, String

### Community 69 - ".menu"
Cohesion: 0.20
Nodes (8): NSColor, NSImage, NSMenu, NSMenuItem, Void, TabColorMenu, Target, TabColorMenuTests

### Community 70 - ".dockIcon"
Cohesion: 0.16
Nodes (10): NSBitmapImageRep, Int, write(), AppIcon, CGFloat, NSImage, NSRect, AppIconTests (+2 more)

### Community 71 - "SavedTabStore"
Cohesion: 0.20
Nodes (6): SavedTabStore, URL, RemotePaletteEntriesDestructiveActionsTests, URL, SavedTabStoreTests, URL

### Community 72 - ".makeFacade"
Cohesion: 0.29
Nodes (3): RemoteFilesFacadeTests, URL, Void

### Community 73 - "SavedTab"
Cohesion: 0.26
Nodes (6): Identifiable, PaletteCommand, UUID, SavedTab, String, UUID

### Community 74 - ".refilter"
Cohesion: 0.17
Nodes (3): Notification, CommandPaletteActionTests, String

### Community 75 - ".build"
Cohesion: 0.21
Nodes (5): ShellEnvironment, Bool, String, URL, ShellEnvironmentTests

### Community 76 - "PtySessionLifecycleTests"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 77 - "String"
Cohesion: 0.21
Nodes (3): ghostty_input_action_e, ghostty_input_key_s, String

### Community 78 - "QuikTermControl"
Cohesion: 0.12
Nodes (3): GhosttyKit, QuikTermControl, ServiceManagement

### Community 79 - "files.js"
Cohesion: 0.36
Nodes (9): renderFilesOverlay(), activateMessage(), buildRows(), clampIndex(), joinPath(), parentListMessage(), renderFiles(), sortEntries() (+1 more)

### Community 80 - "FakeSocket"
Cohesion: 0.23
Nodes (3): connect(), readToken(), FakeSocket

### Community 81 - ".buildMenu"
Cohesion: 0.31
Nodes (3): NSMenu, NSMenuItem, RemoteMenuTests

### Community 82 - "GhosttyRuntime"
Cohesion: 0.18
Nodes (10): ghostty_action_s, ghostty_app_t, ghostty_target_s, GhosttyError, appFailed, configFailed, GhosttyRuntime, GhosttyRuntimeDelegate (+2 more)

### Community 83 - "PaneContainer"
Cohesion: 0.25
Nodes (5): PaneContainer, Bool, NSCoder, String, Void

### Community 84 - "TabColor"
Cohesion: 0.14
Nodes (12): Bool, String, NSColor, TabColor, blue, green, orange, pink (+4 more)

### Community 85 - "GhosttyDefaultsTests"
Cohesion: 0.33
Nodes (5): GhosttyDefaultsTests, Bool, ghostty_config_t, ghostty_input_mods_e, UInt32

### Community 86 - "CommandStore"
Cohesion: 0.36
Nodes (4): CommandStore, URL, CommandStoreTests, URL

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

### Community 93 - ".makeDelegate"
Cohesion: 0.31
Nodes (6): ClipboardPaste, Item, Data, NSPasteboard, String, ClipboardPasteRemoteHelpersTests

### Community 95 - "ResizeHandleView"
Cohesion: 0.29
Nodes (4): ResizeHandleView, CGFloat, NSEvent, Void

### Community 96 - "paneDisplayTitle"
Cohesion: 0.31
Nodes (3): paneDisplayTitle(), String, PaneTitleTests

### Community 97 - ".testDragReordersTabs"
Cohesion: 0.50
Nodes (4): NSEvent, NSPoint, NSWindow, TabBarDragTests

### Community 99 - "Mode"
Cohesion: 0.33
Nodes (6): Mode, edit, list, params, saveTab, UUID

### Community 100 - ".update"
Cohesion: 0.14
Nodes (13): CustomStringConvertible, ConfigError, invalidValue, RemoteConfig, ResizePolicy, hiddenOnly, localWins, remoteWins (+5 more)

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
Cohesion: 0.16
Nodes (7): main, Bool, UInt16, PtySessionWinsizeTests, StaticString, UInt, UInt16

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
Cohesion: 0.25
Nodes (6): CaseIterable, Edge, bottom, left, right, top

### Community 120 - "XCTestCase"
Cohesion: 0.38
Nodes (3): ControlProtocolTests, CommandPaletteIntegrationTests, XCTestCase

### Community 121 - "TabBarPlacement"
Cohesion: 0.29
Nodes (6): Bool, TabBarPlacement, bottom, left, right, top

### Community 122 - "Global Constraints"
Cohesion: 0.33
Nodes (5): Global Constraints, Remote Keybind Refit + Remote Splits Implementation Plan, Task 1 (Swift): `split` protocol message, Task 2 (client): rebind + split keys, Task 3: docs + verify

### Community 124 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

## Knowledge Gaps
- **318 isolated node(s):** `PackageDescription`, `token`, `appEl`, `tabsEl`, `switcherEl` (+313 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **16 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `AppDelegate` connect `AppDelegate` to `ConnectionHandler`, `ControlServer`, `AIActivityMonitor`, `PaneLayoutSession`, `FileBrowserView`, `CommandPaletteView`, `AppControlFacade`, `.newTab`, `HelpView`, `PanelController`, `GhosttySurfaceView`, `RemotePublicURLTests`, `SystemDefaultsTests`, `HotkeySpec`, `.handleShortcut`, `.handle`, `.setUpAIWatch`, `SavedTabStore`, `SavedTab`, `QuikTermControl`, `.buildMenu`, `GhosttyRuntime`, `CommandStore`?**
  _High betweenness centrality (0.105) - this node is a cross-community bridge._
- **Why does `PtySession` connect `PtySession` to `GhosttySurfaceView`, `ConnectionHandler`, `ControlServer`, `RemoteServerTests`, `FakeFacade`, `NSView`, `RemoteBroker`, `.testHideOnAttachCanBeTurnedOff`, `FilesFakeFacade`, `Foundation`, `Connection`, `AppControlFacade`, `AppDelegate`, `RingBuffer`, `RemoteAuth`, `ControlFailure`, `RemoteFakeFacade`?**
  _High betweenness centrality (0.070) - this node is a cross-community bridge._
- **Why does `NSView` connect `TabManager` to `AIActivityMonitor`, `FileBrowserView`, `TabInfo`, `TabItemView`, `XCTest`, `CommandPaletteView`, `AppControlFacade`, `.newTab`, `AppDelegate`, `HelpView`, `PanelController`, `GhosttySurfaceView`, `PaneSplitView`, `.handleShortcut`, `PaneTitleBar`, `SavedTabStore`, `.makeFacade`, `.buildMenu`, `PaneContainer`, `ResizeHandleView`, `.testDragReordersTabs`?**
  _High betweenness centrality (0.065) - this node is a cross-community bridge._
- **Are the 15 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `CommandStore`) actually correct?**
  _`AppDelegate` has 15 INFERRED edges - model-reasoned connections that need verification._
- **Are the 19 inferred relationships involving `PtySession` (e.g. with `.applicationDidFinishLaunching()` and `DispatchQueue`) actually correct?**
  _`PtySession` has 19 INFERRED edges - model-reasoned connections that need verification._
- **Are the 52 inferred relationships involving `RemoteBroker` (e.g. with `.attach()` and `.handleBinary()`) actually correct?**
  _`RemoteBroker` has 52 INFERRED edges - model-reasoned connections that need verification._
- **Are the 23 inferred relationships involving `NSView` (e.g. with `.ensureCommandPalette()` and `.ensureFileBrowser()`) actually correct?**
  _`NSView` has 23 INFERRED edges - model-reasoned connections that need verification._