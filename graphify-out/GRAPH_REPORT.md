# Graph Report - ui-parity  (2026-07-28)

## Corpus Check
- 163 files · ~174,169 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 3370 nodes · 8100 edges · 139 communities (121 shown, 18 thin omitted)
- Extraction: 90% EXTRACTED · 10% INFERRED · 0% AMBIGUOUS · INFERRED: 850 edges (avg confidence: 0.77)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `7738accc`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- xterm.js
- ConnectionHandler
- ControlServer
- P
- k
- AIActivityMonitor
- RemoteServerTests
- FileBrowserView
- TabItemView
- PtySession
- AppDelegate
- PaneLayoutSession
- RemoteClientMessage
- constructor
- d
- i
- s
- h
- TabInfo
- remote-e2e.py
- RemoteBroker
- QuikConfig
- c
- l
- n
- ControlArgs
- .newTab
- .resolve
- Connection
- o
- CommandPaletteView
- r
- RemoteAuth
- CLICommandTests
- CommandPaletteViewTests
- PanelController
- XCTestCase
- NSView
- .get
- .parameters
- ControlFailure
- RemoteTransfer
- t
- .handleShortcut
- XCTest
- PanelGeometryTests
- Equatable
- GhosttySurfaceView
- TabManager
- .resolve
- .handle
- Edge
- RemoteFakeFacade
- AppKit
- Global Constraints
- Global Constraints
- SavedTab
- PaneSplitView
- PaletteCommand
- SSHDestination
- Per-Pane Title Strip + Colors — Design
- QuikTerm
- ClipboardPasteTests
- .terminate
- Foundation
- Global Constraints
- QuikTerm — Design Spec
- HelpView
- FakeFacade
- GhosttyRuntime
- NSEvent
- NSRange
- .upload
- .paletteActions
- .setUpAIWatch
- CrashLogTests
- .argv
- .menu
- PaletteRowView
- PaneTitleBar
- CommandPaletteSavedTabTests
- Global Constraints
- .finalText
- HotkeySpec
- Remote Access — Design
- Remote UI Parity — Design
- String
- ClipboardPaste
- .build
- SSH Remote Paste — Design
- QuikTerm Control CLI — Design
- HelpViewTests
- .refilter
- PtySessionLifecycleTests
- Global Constraints
- Global Constraints
- Name-Based Targeting for the QuikTerm Control CLI
- RingBuffer
- PaneContainer
- TabColor
- Bool
- app.js
- SystemDefaultsTests
- SavedTabStore
- .ghosttyKeyText
- .run
- Global Constraints
- HotkeyManager
- paneDisplayTitle
- .detect
- ControlIDRegistry
- .dockIcon
- ResizeHandleView
- .joined
- .bitmap
- .update
- Remote Access — Known Limitations and Follow-Ups
- addon-fit.js
- SavedTabTests.swift
- v1.0.10.md
- v1.0.9.md
- Package.swift
- build-ghosttykit.sh
- .makeFacade
- GhosttyDefaultsTests
- .render
- TabBarPlacement
- Mode
- .draw
- package.json
- ManualScheduler
- AppControlFacade.swift
- palette.test.js
- render
- resize
- ResizeHandleView
- RemoteFilesBrokerTests
- SmokeTests.swift

## God Nodes (most connected - your core abstractions)
1. `ControlFailure` - 110 edges
2. `k` - 106 edges
3. `AppDelegate` - 103 edges
4. `PtySession` - 91 edges
5. `NSView` - 87 edges
6. `GhosttySurfaceView` - 77 edges
7. `RemoteBroker` - 72 edges
8. `constructor()` - 67 edges
9. `d` - 65 edges
10. `CommandPaletteView` - 58 edges

## Surprising Connections (you probably didn't know these)
- `ControlRouterTests` --calls--> `ControlRouter`  [INFERRED]
  Tests/QuikTermTests/ControlRouterTests.swift → Sources/QuikTermCore/Control/ControlRouter.swift
- `AIActivityMonitorTests` --calls--> `NSView`  [INFERRED]
  Tests/QuikTermTests/AIActivityTests.swift → Sources/QuikTermCore/Ghostty/PaneSurfaceAccessor.swift
- `RemoteTransferArgsTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `RemoteTransferUploadTests` --calls--> `SSHDestination`  [INFERRED]
  Tests/QuikTermTests/RemoteTransferTests.swift → Sources/QuikTermCore/SSH/SSHDestination.swift
- `ControlNameResolverTests` --references--> `TabInfo`  [EXTRACTED]
  Tests/QuikTermTests/ControlNameResolverTests.swift → Sources/QuikTermControl/ControlProtocol.swift

## Import Cycles
- None detected.

## Communities (139 total, 18 thin omitted)

### Community 0 - "xterm.js"
Cohesion: 0.02
Nodes (80): addDecoration(), _addLineToZone(), _addMouseDownListeners(), addOscHandler(), _applyScrollModifier(), _areCoordsInSelection(), areSelectionValuesReversed(), _bubbleScroll() (+72 more)

### Community 1 - "ConnectionHandler"
Cohesion: 0.07
Nodes (39): CryptoKit, DispatchQueue, Network, NWConnection, NWListener, HTTPRequest, Data, String (+31 more)

### Community 2 - "ControlServer"
Cohesion: 0.05
Nodes (40): sockaddr, sockaddr_un, socklen_t, ControlServer, ControlServerError, bind, chmod, listen (+32 more)

### Community 3 - "P"
Cohesion: 0.05
Nodes (6): compositionstart(), handleFocus(), P, register(), selectAll(), selectLines()

### Community 5 - "AIActivityMonitor"
Cohesion: 0.05
Nodes (30): mach_timebase_info_data_t, AIActivity, AIActivityMonitor, AIPaneState, AIProcess, Info, Phase, busy (+22 more)

### Community 6 - "RemoteServerTests"
Cohesion: 0.08
Nodes (20): maskedClientFrame(), RawSocketClient, RemoteServerTests, ServerFakeFacade, Bool, Data, Int, Int32 (+12 more)

### Community 7 - "FileBrowserView"
Cohesion: 0.08
Nodes (23): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+15 more)

### Community 8 - "TabItemView"
Cohesion: 0.14
Nodes (13): NSLayoutConstraint, NSCoder, Bool, CGFloat, Int, NSCoder, NSEvent, NSMenu (+5 more)

### Community 9 - "PtySession"
Cohesion: 0.08
Nodes (18): DispatchSourceProcess, DispatchSourceWrite, PtySession, PtySessionError, forkpty, listener, socketPathTooLong, Bool (+10 more)

### Community 10 - "AppDelegate"
Cohesion: 0.06
Nodes (17): FileManager, NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, PaneContainer, AppDelegate, MainQueueScheduler, Any (+9 more)

### Community 11 - "PaneLayoutSession"
Cohesion: 0.10
Nodes (24): CodingKey, DispatchWorkItem, Key, leaf, split, Leaf, PaneLayoutSession, leaf (+16 more)

### Community 12 - "RemoteClientMessage"
Cohesion: 0.07
Nodes (35): Decodable, Encodable, FsEntry, FsListing, PaletteEntryInfo, PalettePayload, Raw, RemoteClientMessage (+27 more)

### Community 13 - "constructor"
Cohesion: 0.07
Nodes (44): addEncoding(), addProtocol(), _clearLiveRegion(), clearRange(), constructor(), _createAccessibilityTreeNode(), disable(), enable() (+36 more)

### Community 14 - "d"
Cohesion: 0.05
Nodes (3): clearTextureAtlas(), d, hook()

### Community 15 - "i"
Cohesion: 0.06
Nodes (9): _addStyle(), _applyMinimumContrast(), createRow(), getColor(), _getContrastCache(), i(), setColor(), setFont() (+1 more)

### Community 16 - "s"
Cohesion: 0.06
Nodes (5): addCsiHandler(), addDcsHandler(), registerCsiHandler(), registerDcsHandler(), s()

### Community 17 - "h"
Cohesion: 0.15
Nodes (9): Error, Failure, RemoteTransfer, Bool, Int32, String, URL, Void (+1 more)

### Community 18 - "TabInfo"
Cohesion: 0.12
Nodes (25): Codable, ControlCodec, ControlErrorCode, ambiguous, badRequest, notFound, paneBusy, waitTimeout (+17 more)

### Community 19 - "remote-e2e.py"
Cohesion: 0.06
Nodes (46): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+38 more)

### Community 20 - "RemoteBroker"
Cohesion: 0.16
Nodes (11): RemoteBroker, Frame, binary, text, RemoteBrokerTests, Data, StaticString, TimeInterval (+3 more)

### Community 21 - "QuikConfig"
Cohesion: 0.11
Nodes (3): URL, AIConfigTests, QuikConfigTests

### Community 22 - "c"
Cohesion: 0.05
Nodes (13): addEscHandler(), _announceCharacters(), c(), createInstance(), _createSelectionElement(), getBufferElements(), handleSelectionChanged(), registerEscHandler() (+5 more)

### Community 23 - "l"
Cohesion: 0.17
Nodes (12): Connection, ReplayGate, SessionAttachment, Stream, Bool, Data, ObjectIdentifier, String (+4 more)

### Community 24 - "n"
Cohesion: 0.07
Nodes (4): charProperties(), n(), wcwidth(), FakeClassList

### Community 26 - ".newTab"
Cohesion: 0.16
Nodes (4): FocusView, Bool, String, TabManagerTests

### Community 27 - ".resolve"
Cohesion: 0.20
Nodes (5): AppOpener, Bool, String, URL, AppOpenerTests

### Community 28 - "Connection"
Cohesion: 0.23
Nodes (6): UInt16, winsize, PtySessionWinsizeTests, StaticString, UInt, UInt16

### Community 30 - "CommandPaletteView"
Cohesion: 0.12
Nodes (21): NSTextField, NSTextFieldDelegate, NSVisualEffectView, CommandPaletteView, FlippedContentView, FlippedEffectView, PaletteAction, PaletteEntry (+13 more)

### Community 31 - "r"
Cohesion: 0.12
Nodes (18): CaseIterable, CustomStringConvertible, ConfigError, invalidValue, Edge, bottom, left, right (+10 more)

### Community 32 - "RemoteAuth"
Cohesion: 0.18
Nodes (9): RemoteAuth, Bool, Date, Int, String, TimeInterval, URL, RemoteAuthTests (+1 more)

### Community 33 - "CLICommandTests"
Cohesion: 0.12
Nodes (9): Array, CLICommand, CLIInvocation, CLIParseError, Bool, Result, String, CLICommandTests (+1 more)

### Community 34 - "CommandPaletteViewTests"
Cohesion: 0.15
Nodes (7): NSControl, NSTextView, Selector, CommandPaletteViewTests, NSEvent, Selector, UInt16

### Community 35 - "PanelController"
Cohesion: 0.10
Nodes (14): NSApplication, NSPanel, NSResponder, NSRunningApplication, NSScreen, NSWindowDelegate, PanelController, Bool (+6 more)

### Community 36 - "XCTestCase"
Cohesion: 0.28
Nodes (8): AnyObject, AppFacade, ControlScheduling, ControlRouter, Double, Result, String, Void

### Community 37 - "NSView"
Cohesion: 0.10
Nodes (15): paneCustomTitle(), NSView, PaneDimOverlay, PaneFocusRing, Bool, Int, NSPoint, NSSize (+7 more)

### Community 38 - ".get"
Cohesion: 0.11
Nodes (7): getJoinedCharacters(), _getWordAt(), h(), _isCharWordSeparator(), provideLinks(), scroll(), _stringRangesToCellRanges()

### Community 39 - ".parameters"
Cohesion: 0.15
Nodes (7): CommandFilter, CommandParameter, CommandTemplate, Bool, String, CommandFilterTests, CommandTemplateTests

### Community 40 - "ControlFailure"
Cohesion: 0.15
Nodes (7): AppControlFacade, Bool, Int, Result, String, URL, Void

### Community 41 - "RemoteTransfer"
Cohesion: 0.08
Nodes (35): applyLatchedCtrl(), closeOverlay(), createTerminal(), filesState, fillFiles(), fillHelp(), fillPalette(), fitAll() (+27 more)

### Community 42 - "t"
Cohesion: 0.08
Nodes (17): a(), addRefreshCallback(), _cancelCallback(), compositionend(), _finalizeComposition(), _handleAnyTextareaChanges(), _handleSelectionChange(), _innerRefresh() (+9 more)

### Community 43 - ".handleShortcut"
Cohesion: 0.13
Nodes (6): Bool, Int, NSEvent, ShortcutTests, NSEvent, UInt16

### Community 44 - "XCTest"
Cohesion: 0.09
Nodes (4): AppKit, QuikTermControl, QuikTermCore, XCTest

### Community 45 - "PanelGeometryTests"
Cohesion: 0.13
Nodes (9): createPaneManager(), createStreamPool(), FakeDocument, makeElement(), fakeClient(), fakeTerminals(), setup(), tabA() (+1 more)

### Community 46 - "Equatable"
Cohesion: 0.17
Nodes (16): Equatable, CandidateInfo, ControlNameResolver, ResolvedTarget, pane, tab, ResolveFailure, ambiguous (+8 more)

### Community 47 - "GhosttySurfaceView"
Cohesion: 0.11
Nodes (11): ghostty_surface_t, NSTextInputClient, GhosttySurfaceView, Bool, Int, NSPasteboard, NSPoint, NSSize (+3 more)

### Community 49 - ".resolve"
Cohesion: 0.21
Nodes (3): ControlNameResolverTests, Result, String

### Community 50 - ".handle"
Cohesion: 0.19
Nodes (7): ControlFailure, String, PaletteFakeFacade, Bool, Int, Result, String

### Community 51 - "Edge"
Cohesion: 0.36
Nodes (3): NSMenu, NSMenuItem, RemoteMenuTests

### Community 52 - "RemoteFakeFacade"
Cohesion: 0.14
Nodes (7): RemoteFakeFacade, Bool, Double, Int, Result, String, Void

### Community 54 - "Global Constraints"
Cohesion: 0.11
Nodes (18): Global Constraints, Plan Self-Review (performed while writing), Remote Access Implementation Plan, Task 10: HTTP request parsing + WebSocket codec, Task 11: Remote protocol messages, Task 12: RemoteBroker + facade session lookup, Task 13: Static web client, Task 14: RemoteServer — NWListener, HTTP static, WS bridge (+10 more)

### Community 55 - "Global Constraints"
Cohesion: 0.11
Nodes (18): Global Constraints, Remote UI Parity Implementation Plan, Self-Review, Task 10: Multi-pane terminals, Task 11: Shortcuts and iOS accessory row, Task 12: Help overlay, Task 13: Command palette overlay, Task 14: File browser overlay (+10 more)

### Community 56 - "SavedTab"
Cohesion: 0.14
Nodes (13): NSSplitView, NSSplitViewDelegate, PaneDirection, down, left, right, up, PaneSplitView (+5 more)

### Community 57 - "PaneSplitView"
Cohesion: 0.40
Nodes (8): renderFilesOverlay(), activateMessage(), buildRows(), clampIndex(), joinPath(), parentListMessage(), renderFiles(), sortEntries()

### Community 58 - "PaletteCommand"
Cohesion: 0.20
Nodes (6): CommandStore, URL, CommandStoreTests, URL, RemotePaletteEntriesDestructiveActionsTests, URL

### Community 59 - "SSHDestination"
Cohesion: 0.23
Nodes (5): SSHDestination, pid_t, Set, String, SSHDestinationTests

### Community 60 - "Per-Pane Title Strip + Colors — Design"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 61 - "QuikTerm"
Cohesion: 0.09
Nodes (20): AI CLI notifications, Alternative: plain LAN, Build, Command palette, Config, Control CLI (for humans and AI agents), File browser, Keyboard shortcuts (browser) (+12 more)

### Community 62 - "ClipboardPasteTests"
Cohesion: 0.13
Nodes (9): ClipboardPaste, Item, Data, NSPasteboard, String, ClipboardPasteRemoteHelpersTests, ClipboardPasteTests, Data (+1 more)

### Community 63 - ".terminate"
Cohesion: 0.29
Nodes (4): CGRect, PanelGeometry, CGFloat, PanelGeometryTests

### Community 64 - "Foundation"
Cohesion: 0.11
Nodes (7): Darwin, Foundation, Never, QuikTermMuxShared, Security, fail(), String

### Community 65 - "Global Constraints"
Cohesion: 0.12
Nodes (16): Global Constraints, QuikTerm Implementation Plan, Task 10: Tabs — model (TDD), tab bar UI, shortcuts, Task 11: Session persistence wiring, Task 12: Auto-hide on focus loss + pin, Task 13: Drag resize, Task 14: Menu polish — edge picker, reload config, error badge, launch at login, README, Task 1: Repo scaffold + GhosttyKit build (+8 more)

### Community 66 - "QuikTerm — Design Spec"
Cohesion: 0.12
Nodes (16): App shell (`App/`), Components, Config (`Config/`), Data flow, Error handling, Ghostty wrapper (`Ghostty/`), Goals, Non-goals (v1) (+8 more)

### Community 67 - "HelpView"
Cohesion: 0.29
Nodes (9): asLeaf(), asSplit(), clampRatio(), flexValue(), layoutToBoxes(), renderLayout(), setFlex(), splitSizes() (+1 more)

### Community 68 - "FakeFacade"
Cohesion: 0.17
Nodes (5): FakeFacade, Bool, Int, Result, String

### Community 69 - "GhosttyRuntime"
Cohesion: 0.18
Nodes (10): ghostty_action_s, ghostty_app_t, ghostty_target_s, GhosttyError, appFailed, configFailed, GhosttyRuntime, GhosttyRuntimeDelegate (+2 more)

### Community 70 - "NSEvent"
Cohesion: 0.14
Nodes (8): ghostty_input_action_e, ghostty_input_mouse_button_e, ghostty_input_mouse_state_e, ghostty_input_scroll_mods_t, ghostty_input_mods_e, Int32, NSEvent, URL

### Community 71 - "NSRange"
Cohesion: 0.16
Nodes (6): NSRange, NSRangePointer, Any, NSAttributedString, NSCoder, NSRect

### Community 73 - ".upload"
Cohesion: 0.24
Nodes (7): Runner, Result, FakeRunner, RemoteTransferUploadTests, Int32, String, Void

### Community 74 - ".paletteActions"
Cohesion: 0.17
Nodes (5): FilesFakeFacade, Bool, Int, Result, String

### Community 75 - ".setUpAIWatch"
Cohesion: 0.16
Nodes (12): NSObject, NotificationPoster, Bool, String, UUID, Void, UNNotification, UNNotificationPresentationOptions (+4 more)

### Community 76 - "CrashLogTests"
Cohesion: 0.10
Nodes (14): QuikPaths, String, URL, QuikTermMain, Date, String, URL, UserDefaults (+6 more)

### Community 77 - ".argv"
Cohesion: 0.26
Nodes (6): ghostty_input_key_s, GhosttyDefaultsTests, Bool, ghostty_config_t, ghostty_input_mods_e, UInt32

### Community 78 - ".menu"
Cohesion: 0.20
Nodes (8): NSColor, NSImage, NSMenu, NSMenuItem, Void, TabColorMenu, Target, TabColorMenuTests

### Community 80 - "PaneTitleBar"
Cohesion: 0.18
Nodes (8): PaneTitleBar, CGFloat, NSCoder, NSEvent, NSMenu, NSRect, Void, PaneTitleBarTests

### Community 81 - "CommandPaletteSavedTabTests"
Cohesion: 0.17
Nodes (5): CommandPaletteSavedTabTests, NSEvent, Selector, String, UInt16

### Community 82 - "Global Constraints"
Cohesion: 0.14
Nodes (13): Global Constraints, QuikTerm Control CLI Implementation Plan, Self-Review Notes, Task 10: End-to-end smoke test (manual, scripted), Task 1: QuikTermControl target + protocol types, Task 2: CLI argv → request mapping, Task 3: CLI output formatting + exit codes, Task 4: Stable ID registry (+5 more)

### Community 83 - ".finalText"
Cohesion: 0.09
Nodes (16): addLineToLink(), addMarker(), clearAllMarkers(), clearMarkers(), end(), _getEntryIdKey(), l, put() (+8 more)

### Community 84 - "HotkeySpec"
Cohesion: 0.21
Nodes (6): Carbon.HIToolbox, HotkeySpec, Int, String, UInt32, HotkeySpecTests

### Community 85 - "Remote Access — Design"
Cohesion: 0.15
Nodes (12): Architecture: SessionMux, Constraint that shaped the design, Error handling, Goal, Knock-on changes, Protocol (v1, versioned), Remote Access — Design, RemoteServer (+4 more)

### Community 86 - "Remote UI Parity — Design"
Cohesion: 0.15
Nodes (12): Client architecture, Error handling, Filesystem API, Goal, Multiplexed attach, Palette API, Problem, Protocol v2 (+4 more)

### Community 87 - "String"
Cohesion: 0.24
Nodes (4): NSDraggingInfo, NSDragOperation, String, Void

### Community 88 - "ClipboardPaste"
Cohesion: 0.23
Nodes (3): connect(), readToken(), FakeSocket

### Community 89 - ".build"
Cohesion: 0.21
Nodes (5): ShellEnvironment, Bool, String, URL, ShellEnvironmentTests

### Community 90 - "SSH Remote Paste — Design"
Cohesion: 0.17
Nodes (11): 1. `SSHSession` (new, detection), 2. `RemoteTransfer` (new, transfer), 3. `ClipboardPaste` integration, Architecture, Decisions (from brainstorming), Error handling, Goal, Out of scope (+3 more)

### Community 91 - "QuikTerm Control CLI — Design"
Cohesion: 0.17
Nodes (11): Addressing, Architecture, Commands, Decisions made, Out of scope (v1), Protocol, Purpose, QuikTerm Control CLI — Design (+3 more)

### Community 92 - "HelpViewTests"
Cohesion: 0.20
Nodes (6): HelpView, Bool, NSCoder, NSEvent, NSRect, Void

### Community 93 - ".refilter"
Cohesion: 0.17
Nodes (3): Notification, CommandPaletteActionTests, String

### Community 95 - "Global Constraints"
Cohesion: 0.18
Nodes (10): Deviations / notes for implementers, Global Constraints, SSH Remote Paste Implementation Plan, Task 1: `SSHDestination` argv parsing, Task 2: ssh detection walk up the process tree, Task 3: `ClipboardPaste` refactor — expose items, local paths, substitution, Task 4: `RemoteTransfer` — argument builders, askpass, remote paths, Task 5: `RemoteTransfer.upload` — mkdir, scp, askpass retry (+2 more)

### Community 96 - "Global Constraints"
Cohesion: 0.18
Nodes (10): Global Constraints, Per-Pane Title Strip + Colors Implementation Plan, Self-Review, Task 1: `paneDisplayTitle` pure title resolution, Task 2: Extract shared `TabColorMenu`, Task 3: Persist pane title + color in `PaneLayoutSession`, Task 4: `PaneTitleBar` view, Task 5: `PaneContainer` wrapper (+2 more)

### Community 97 - "Name-Based Targeting for the QuikTerm Control CLI"
Cohesion: 0.18
Nodes (10): Architecture (approach A: server-side resolution), CLI grammar changes, Documentation, Goal, Matching rules, Name-Based Targeting for the QuikTerm Control CLI, Outcomes, Structured candidates for JSON consumers (+2 more)

### Community 98 - "RingBuffer"
Cohesion: 0.36
Nodes (4): RingBuffer, Data, Int, RingBufferTests

### Community 99 - "PaneContainer"
Cohesion: 0.25
Nodes (5): PaneContainer, Bool, NSCoder, String, Void

### Community 100 - "TabColor"
Cohesion: 0.14
Nodes (12): Bool, String, NSColor, TabColor, blue, green, orange, pink (+4 more)

### Community 101 - "Bool"
Cohesion: 0.20
Nodes (7): Section, NSAttributedString, String, HelpViewTests, NSEvent, String, UInt16

### Community 103 - "SystemDefaultsTests"
Cohesion: 0.29
Nodes (4): SavedTabStore, URL, SavedTabStoreTests, URL

### Community 104 - "SavedTabStore"
Cohesion: 0.46
Nodes (5): buildTabModel(), labelFor(), renderTabStrip(), TAB_COLORS, tabColorHex()

### Community 106 - ".run"
Cohesion: 0.15
Nodes (9): RemotePaste, pid_t, Result, String, Void, RemotePasteTests, Result, String (+1 more)

### Community 107 - "Global Constraints"
Cohesion: 0.22
Nodes (8): Global Constraints, Name-Based CLI Targeting Implementation Plan, Task 1: Protocol additions — `ambiguous` code, `CandidateInfo`, `ControlData.candidates`, Task 2: `ControlNameResolver` — pure name → id resolution, Task 3: CLI grammar — accept bare names and paths, Task 4: Router integration — resolve names before dispatch, Task 5: CLI output — render candidates in text mode, Task 6: Documentation and final suite

### Community 108 - "HotkeyManager"
Cohesion: 0.24
Nodes (4): PtySessionLifecycleTests, Bool, pid_t, TimeInterval

### Community 109 - "paneDisplayTitle"
Cohesion: 0.31
Nodes (3): paneDisplayTitle(), String, PaneTitleTests

### Community 110 - ".detect"
Cohesion: 0.36
Nodes (3): SSHDetectTests, pid_t, String

### Community 111 - "ControlIDRegistry"
Cohesion: 0.57
Nodes (4): Object, ControlIDRegistry, String, WeakBox

### Community 112 - ".dockIcon"
Cohesion: 0.15
Nodes (10): NSBitmapImageRep, Int, write(), AppIcon, CGFloat, NSImage, NSRect, AppIconTests (+2 more)

### Community 113 - "ResizeHandleView"
Cohesion: 0.28
Nodes (5): EventHandlerRef, EventHotKeyRef, HotkeyManager, Bool, Void

### Community 114 - ".joined"
Cohesion: 0.50
Nodes (4): NSEvent, NSPoint, NSWindow, TabBarDragTests

### Community 115 - ".bitmap"
Cohesion: 0.27
Nodes (9): renderHelp(), focusOverlayRoot(), chord(), digitAction(), handleShortcut(), isChord(), matchShortcut(), SHORTCUTS (+1 more)

### Community 116 - ".update"
Cohesion: 0.18
Nodes (16): _askForLink(), _checkLinkProviderResult(), _clearCurrentLink(), _createElement(), _createLinkUnderlineEvent(), _doRefreshDecorations(), fire(), _fireUnderlineEvent() (+8 more)

### Community 118 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

### Community 120 - "SavedTabTests.swift"
Cohesion: 0.24
Nodes (3): FilePathClickTests, Set, String

### Community 127 - ".makeFacade"
Cohesion: 0.29
Nodes (3): RemoteFilesFacadeTests, URL, Void

### Community 130 - "GhosttyDefaultsTests"
Cohesion: 0.26
Nodes (6): Identifiable, PaletteCommand, UUID, SavedTab, String, UUID

### Community 131 - ".render"
Cohesion: 0.13
Nodes (10): CLIOutput, Bool, Int32, String, ControlData, ControlResponse, CLIOutputTests, ControlProtocolTests (+2 more)

### Community 133 - "TabBarPlacement"
Cohesion: 0.29
Nodes (6): Bool, TabBarPlacement, bottom, left, right, top

### Community 135 - "Mode"
Cohesion: 0.33
Nodes (6): Mode, edit, list, params, saveTab, UUID

### Community 138 - "package.json"
Cohesion: 0.40
Nodes (4): description, name, private, type

### Community 140 - "ManualScheduler"
Cohesion: 0.83
Nodes (3): ManualScheduler, Double, Void

### Community 143 - "palette.test.js"
Cohesion: 0.23
Nodes (12): caretOf(), focusField(), buildSections(), clampIndex(), filterEntries(), flattenSections(), paletteRunMessage(), renderPalette() (+4 more)

### Community 147 - "render"
Cohesion: 0.25
Nodes (11): activeTab(), activeTabIndex(), cycleFocusedPane(), cycleTab(), focusedPaneFor(), layoutNodeFor(), markFocus(), paneLabel() (+3 more)

### Community 148 - "resize"
Cohesion: 0.19
Nodes (12): _batchedMemoryCleanup(), clear(), fillViewportRows(), _fireOnCanvasResize(), getBlankLine(), _getCorrectBufferLength(), getNullCell(), _reflow() (+4 more)

### Community 149 - "ResizeHandleView"
Cohesion: 0.29
Nodes (4): ResizeHandleView, CGFloat, NSEvent, Void

## Knowledge Gaps
- **287 isolated node(s):** `PackageDescription`, `token`, `tabsEl`, `switcherEl`, `layoutEl` (+282 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **18 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `AppDelegate` connect `AppDelegate` to `ConnectionHandler`, `GhosttyDefaultsTests`, `ControlServer`, `AIActivityMonitor`, `FileBrowserView`, `PaneLayoutSession`, `CommandPaletteView`, `RemoteAuth`, `PanelController`, `XCTestCase`, `NSView`, `ControlFailure`, `.handleShortcut`, `Edge`, `AppKit`, `PaletteCommand`, `GhosttyRuntime`, `.setUpAIWatch`, `CrashLogTests`, `HelpViewTests`, `SystemDefaultsTests`, `.dockIcon`, `ResizeHandleView`?**
  _High betweenness centrality (0.060) - this node is a cross-community bridge._
- **Why does `PtySession` connect `PtySession` to `Foundation`, `ConnectionHandler`, `RingBuffer`, `ControlServer`, `FakeFacade`, `RemoteAuth`, `RemoteServerTests`, `ControlFailure`, `AppDelegate`, `.paletteActions`, `HotkeyManager`, `GhosttySurfaceView`, `.handle`, `RemoteBroker`, `l`, `RemoteFakeFacade`, `RemoteFilesBrokerTests`, `Connection`?**
  _High betweenness centrality (0.055) - this node is a cross-community bridge._
- **Why does `GhosttySurfaceView` connect `GhosttySurfaceView` to `PaneContainer`, `AIActivityMonitor`, `GhosttyRuntime`, `NSRange`, `ControlFailure`, `NSEvent`, `AppDelegate`, `.handleShortcut`, `.ghosttyKeyText`, `.argv`, `NSView`, `PtySession`, `AppKit`, `String`, `RemoteFilesBrokerTests`?**
  _High betweenness centrality (0.048) - this node is a cross-community bridge._
- **Are the 15 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `CommandStore`) actually correct?**
  _`AppDelegate` has 15 INFERRED edges - model-reasoned connections that need verification._
- **Are the 17 inferred relationships involving `PtySession` (e.g. with `.applicationDidFinishLaunching()` and `DispatchQueue`) actually correct?**
  _`PtySession` has 17 INFERRED edges - model-reasoned connections that need verification._
- **Are the 23 inferred relationships involving `NSView` (e.g. with `.ensureCommandPalette()` and `.ensureFileBrowser()`) actually correct?**
  _`NSView` has 23 INFERRED edges - model-reasoned connections that need verification._
- **What connects `PackageDescription`, `token`, `tabsEl` to the rest of the system?**
  _287 weakly-connected nodes found - possible documentation gaps or missing edges._