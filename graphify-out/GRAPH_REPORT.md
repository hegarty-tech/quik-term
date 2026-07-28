# Graph Report - ux-fixes  (2026-07-28)

## Corpus Check
- 166 files · ~193,265 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 3501 nodes · 8501 edges · 142 communities (124 shown, 18 thin omitted)
- Extraction: 90% EXTRACTED · 10% INFERRED · 0% AMBIGUOUS · INFERRED: 889 edges (avg confidence: 0.78)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `f920eba4`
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
- .clone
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
- PaletteEntry
- Remote Access — Known Limitations and Follow-Ups
- addon-fit.js
- SavedTabTests.swift
- .clickedFileURL
- .splice
- v1.0.10.md
- v1.0.9.md
- Package.swift
- build-ghosttykit.sh
- .makeFacade
- ControlErrorCode
- RemoteFilesBrokerTests
- GhosttyDefaultsTests
- .render
- NotificationPoster.swift
- TabBarPlacement
- .brokerWithFacts
- Mode
- .draw
- Package.swift
- package.json
- remote/package.json
- NSBitmapImageRep
- NotificationPoster.swift

## God Nodes (most connected - your core abstractions)
1. `ControlFailure` - 110 edges
2. `k` - 106 edges
3. `AppDelegate` - 104 edges
4. `PtySession` - 96 edges
5. `NSView` - 87 edges
6. `RemoteBroker` - 81 edges
7. `GhosttySurfaceView` - 77 edges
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
- `mountTabWithTerminals()` --calls--> `createPaneManager()`  [EXTRACTED]
  Tests/client/layout.test.js → Resources/remote/panes.js

## Import Cycles
- None detected.

## Communities (142 total, 18 thin omitted)

### Community 0 - "xterm.js"
Cohesion: 0.02
Nodes (76): addDcsHandler(), addDecoration(), _addLineToZone(), _addMouseDownListeners(), addOscHandler(), _applyScrollModifier(), _areCoordsInSelection(), areSelectionValuesReversed() (+68 more)

### Community 1 - "ConnectionHandler"
Cohesion: 0.05
Nodes (44): CryptoKit, DispatchQueue, Network, NWConnection, NWListener, HTTPRequest, Data, String (+36 more)

### Community 2 - "ControlServer"
Cohesion: 0.08
Nodes (20): maskedClientFrame(), RawSocketClient, RemoteServerTests, ServerFakeFacade, Bool, Data, Int, Int32 (+12 more)

### Community 3 - "P"
Cohesion: 0.06
Nodes (3): k, setgLevel(), w()

### Community 4 - "k"
Cohesion: 0.12
Nodes (12): Error, GhosttyError, appFailed, configFailed, Failure, RemoteTransfer, Bool, Int32 (+4 more)

### Community 5 - "AIActivityMonitor"
Cohesion: 0.05
Nodes (5): compositionstart(), handleFocus(), P, selectAll(), selectLines()

### Community 6 - "RemoteServerTests"
Cohesion: 0.05
Nodes (30): mach_timebase_info_data_t, AIActivity, AIActivityMonitor, AIPaneState, AIProcess, Info, Phase, busy (+22 more)

### Community 7 - "FileBrowserView"
Cohesion: 0.06
Nodes (54): Namespace, Path, already_running(), BackupSet, check(), control_cli(), default_app_binary(), find_relay_pids() (+46 more)

### Community 8 - "TabItemView"
Cohesion: 0.04
Nodes (20): addEscHandler(), addLineToLink(), addMarker(), c(), clearAllMarkers(), clearMarkers(), end(), _getEntryIdKey() (+12 more)

### Community 9 - "PtySession"
Cohesion: 0.07
Nodes (35): Decodable, Encodable, FsEntry, FsListing, PaletteEntryInfo, PalettePayload, Raw, RemoteClientMessage (+27 more)

### Community 10 - "AppDelegate"
Cohesion: 0.08
Nodes (23): NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableCellView, NSTableColumn, NSUserInterfaceItemIdentifier, FileBrowserOutlineView, FileBrowserView (+15 more)

### Community 11 - "PaneLayoutSession"
Cohesion: 0.06
Nodes (9): _addStyle(), _applyMinimumContrast(), createRow(), getColor(), _getContrastCache(), i(), setColor(), setFont() (+1 more)

### Community 13 - "constructor"
Cohesion: 0.09
Nodes (6): AppKit, GhosttyKit, QuikTermControl, QuikTermCore, ServiceManagement, XCTest

### Community 14 - "d"
Cohesion: 0.07
Nodes (20): OverrideRejection, controlSocketPathTooLong, notAbsolute, QuikPaths, Int, String, URL, QuikTermMain (+12 more)

### Community 15 - "i"
Cohesion: 0.14
Nodes (11): RemoteBroker, Frame, binary, text, RemoteBrokerTests, Data, StaticString, TimeInterval (+3 more)

### Community 16 - "s"
Cohesion: 0.06
Nodes (24): DispatchSourceProcess, DispatchSourceWrite, PtySession, PtySessionError, forkpty, listener, socketPathTooLong, Bool (+16 more)

### Community 17 - "h"
Cohesion: 0.07
Nodes (40): addEncoding(), addProtocol(), _clearLiveRegion(), clearRange(), constructor(), _createAccessibilityTreeNode(), createInstance(), disable() (+32 more)

### Community 18 - "TabInfo"
Cohesion: 0.10
Nodes (24): CodingKey, DispatchWorkItem, FileManager, Key, leaf, split, Leaf, PaneLayoutSession (+16 more)

### Community 19 - "remote-e2e.py"
Cohesion: 0.11
Nodes (12): ghostty_surface_t, NSDraggingInfo, NSDragOperation, NSTextInputClient, GhosttySurfaceView, Bool, NSPasteboard, NSSize (+4 more)

### Community 20 - "RemoteBroker"
Cohesion: 0.07
Nodes (40): activeTabIndex(), appEl, applyLatchedCtrl(), closeOverlay(), createTerminal(), cycleTab(), filesState, fillFiles() (+32 more)

### Community 23 - "l"
Cohesion: 0.12
Nodes (8): PaneContainer, MainQueueScheduler, Double, String, URL, Void, PanelContentView, SavedTabIntegrationTests

### Community 24 - "n"
Cohesion: 0.11
Nodes (14): a(), addCsiHandler(), addRefreshCallback(), compositionend(), event(), _finalizeComposition(), _handleAnyTextareaChanges(), _innerRefresh() (+6 more)

### Community 25 - "ControlArgs"
Cohesion: 0.22
Nodes (3): NSTextFieldDelegate, CommandPaletteView, NSEvent

### Community 26 - ".newTab"
Cohesion: 0.15
Nodes (13): AppFacade, Connection, ReplayGate, SessionAttachment, Stream, Bool, Data, ObjectIdentifier (+5 more)

### Community 27 - ".resolve"
Cohesion: 0.08
Nodes (10): CustomStringConvertible, ConfigError, invalidValue, QuikConfig, Bool, Double, UInt16, URL (+2 more)

### Community 28 - "Connection"
Cohesion: 0.08
Nodes (4): charProperties(), n(), wcwidth(), FakeClassList

### Community 29 - "o"
Cohesion: 0.09
Nodes (30): Codable, Equatable, CLIInvocation, ControlRequest, Key, leaf, split, LayoutNode (+22 more)

### Community 30 - "CommandPaletteView"
Cohesion: 0.14
Nodes (7): AppControlFacade, Bool, Int, Result, String, URL, Void

### Community 31 - "r"
Cohesion: 0.16
Nodes (4): FocusView, Bool, String, TabManagerTests

### Community 32 - "RemoteAuth"
Cohesion: 0.10
Nodes (9): NSApplication, NSApplicationDelegate, NSMenuItemValidation, NSStatusItem, AppDelegate, Any, Bool, PaletteActionCoverageTests (+1 more)

### Community 33 - "CLICommandTests"
Cohesion: 0.10
Nodes (11): Never, fail(), String, Array, CLICommand, CLIParseError, Bool, Result (+3 more)

### Community 34 - "CommandPaletteViewTests"
Cohesion: 0.13
Nodes (9): CLIOutput, Bool, Int32, String, ControlCodec, ControlData, ControlResponse, CLIOutputTests (+1 more)

### Community 35 - "PanelController"
Cohesion: 0.17
Nodes (7): NSView, PaneDimOverlay, PaneFocusRing, Bool, NSPoint, String, Tab

### Community 37 - "NSView"
Cohesion: 0.12
Nodes (12): HelpView, Section, Bool, NSAttributedString, NSEvent, NSRect, String, Void (+4 more)

### Community 38 - ".get"
Cohesion: 0.06
Nodes (39): sockaddr, sockaddr_un, socklen_t, ControlServer, ControlServerError, bind, chmod, listen (+31 more)

### Community 39 - ".parameters"
Cohesion: 0.19
Nodes (11): NSLayoutConstraint, NSCoder, Bool, CGFloat, Int, NSCoder, NSSize, String (+3 more)

### Community 40 - "ControlFailure"
Cohesion: 0.27
Nodes (5): NSControl, NSTextView, Selector, CommandPaletteViewTests, Selector

### Community 41 - "RemoteTransfer"
Cohesion: 0.10
Nodes (14): NSPanel, NSResponder, NSRunningApplication, NSScreen, NSWindowDelegate, Notification, PanelController, Bool (+6 more)

### Community 42 - "t"
Cohesion: 0.26
Nodes (16): applyRatios(), asLeaf(), asSplit(), clampRatio(), flexValue(), hasVisibleLeaf(), layoutRatios(), layoutStructure() (+8 more)

### Community 43 - ".handleShortcut"
Cohesion: 0.14
Nodes (10): RemoteAuth, Bool, Date, Int, String, TimeInterval, URL, RemoteAuthTests (+2 more)

### Community 44 - "XCTest"
Cohesion: 0.13
Nodes (12): ClipboardPaste, Item, RemotePaste, pid_t, Result, String, Void, ClipboardPasteRemoteHelpersTests (+4 more)

### Community 45 - "PanelGeometryTests"
Cohesion: 0.15
Nodes (6): Data, NSPasteboard, String, ClipboardPasteTests, Data, NSPasteboard

### Community 46 - "Equatable"
Cohesion: 0.16
Nodes (10): CaseIterable, CGRect, Edge, bottom, left, right, top, PanelGeometry (+2 more)

### Community 47 - "GhosttySurfaceView"
Cohesion: 0.23
Nodes (12): caretOf(), focusField(), buildSections(), clampIndex(), filterEntries(), flattenSections(), paletteRunMessage(), renderPalette() (+4 more)

### Community 48 - "TabManager"
Cohesion: 0.10
Nodes (8): _convertViewportColToCharacterIndex(), _getJoinedRanges(), _getWordAt(), h(), _isCharWordSeparator(), _mergeRanges(), provideLinks(), _stringRangesToCellRanges()

### Community 49 - ".resolve"
Cohesion: 0.25
Nodes (5): Int, NSEvent, ShortcutTests, NSEvent, UInt16

### Community 50 - ".handle"
Cohesion: 0.17
Nodes (5): FakeFacade, Bool, Int, Result, String

### Community 51 - "Edge"
Cohesion: 0.09
Nodes (15): _cancelCallback(), debug(), error(), _evalLazyOptionalParams(), get(), _handleSelectionChange(), info(), _log() (+7 more)

### Community 52 - "RemoteFakeFacade"
Cohesion: 0.14
Nodes (7): RemoteFakeFacade, Bool, Double, Int, Result, String, Void

### Community 53 - "AppKit"
Cohesion: 0.14
Nodes (9): CommandFilter, CommandParameter, CommandTemplate, PaletteCommand, Bool, String, UUID, CommandFilterTests (+1 more)

### Community 54 - "Global Constraints"
Cohesion: 0.11
Nodes (5): _announceCharacters(), _createSelectionElement(), handleSelectionChanged(), o(), _renderRows()

### Community 55 - "Global Constraints"
Cohesion: 0.19
Nodes (7): ControlFailure, String, PaletteFakeFacade, Bool, Int, Result, String

### Community 56 - "SavedTab"
Cohesion: 0.18
Nodes (15): CandidateInfo, ControlNameResolver, ResolvedTarget, pane, tab, ResolveFailure, ambiguous, badRequest (+7 more)

### Community 57 - "PaneSplitView"
Cohesion: 0.33
Nodes (10): _askForLink(), _checkLinkProviderResult(), _clearCurrentLink(), _createLinkUnderlineEvent(), _fireUnderlineEvent(), _handleHover(), _handleNewLink(), _linkAtPosition() (+2 more)

### Community 58 - "PaletteCommand"
Cohesion: 0.12
Nodes (11): Carbon.HIToolbox, EventHandlerRef, EventHotKeyRef, HotkeySpec, Int, String, UInt32, HotkeyManager (+3 more)

### Community 59 - "SSHDestination"
Cohesion: 0.09
Nodes (20): AI CLI notifications, Alternative: plain LAN, Build, Command palette, Config, Control CLI (for humans and AI agents), File browser, Keyboard shortcuts (browser) (+12 more)

### Community 60 - "Per-Pane Title Strip + Colors — Design"
Cohesion: 0.21
Nodes (3): ControlNameResolverTests, Result, String

### Community 61 - "QuikTerm"
Cohesion: 0.18
Nodes (5): FilesFakeFacade, Bool, Int, Result, String

### Community 62 - "ClipboardPasteTests"
Cohesion: 0.15
Nodes (7): ghostty_input_action_e, ghostty_input_mouse_button_e, ghostty_input_mouse_state_e, ghostty_input_scroll_mods_t, ghostty_input_mods_e, Int32, NSEvent

### Community 63 - ".terminate"
Cohesion: 0.23
Nodes (5): SSHDestination, pid_t, Set, String, SSHDestinationTests

### Community 65 - "Global Constraints"
Cohesion: 0.13
Nodes (5): Darwin, Foundation, QuikTermMuxShared, Security, TOMLKit

### Community 66 - "QuikTerm — Design Spec"
Cohesion: 0.13
Nodes (14): NSSplitView, NSSplitViewDelegate, PaneDirection, down, left, right, up, PaneSplitView (+6 more)

### Community 67 - "HelpView"
Cohesion: 0.14
Nodes (9): createPaneManager(), createStreamPool(), FakeDocument, makeElement(), fakeClient(), fakeTerminals(), setup(), tabA() (+1 more)

### Community 68 - "FakeFacade"
Cohesion: 0.11
Nodes (18): Global Constraints, Plan Self-Review (performed while writing), Remote Access Implementation Plan, Task 10: HTTP request parsing + WebSocket codec, Task 11: Remote protocol messages, Task 12: RemoteBroker + facade session lookup, Task 13: Static web client, Task 14: RemoteServer — NWListener, HTTP static, WS bridge (+10 more)

### Community 69 - "GhosttyRuntime"
Cohesion: 0.11
Nodes (18): Global Constraints, Remote UI Parity Implementation Plan, Self-Review, Task 10: Multi-pane terminals, Task 11: Shortcuts and iOS accessory row, Task 12: Help overlay, Task 13: Command palette overlay, Task 14: File browser overlay (+10 more)

### Community 70 - "NSEvent"
Cohesion: 0.43
Nodes (4): AppIcon, CGFloat, NSImage, NSRect

### Community 71 - "NSRange"
Cohesion: 0.13
Nodes (7): NSEvent, UInt16, CommandPaletteSavedTabTests, NSEvent, Selector, String, UInt16

### Community 73 - ".upload"
Cohesion: 0.11
Nodes (17): 1. `PaneContainer` (new) — the pane wrapper, 2. `PaneTitleBar` (new) — the strip, 3. `paneDisplayTitle` (new) — pure title resolution, 4. `TabColorMenu` (new, small refactor) — shared color menu, 5. Focus, visibility, and dimming, 6. Live directory updates, 7. Persistence, Architecture (+9 more)

### Community 74 - ".paletteActions"
Cohesion: 0.18
Nodes (5): AppOpener, Bool, String, URL, AppOpenerTests

### Community 75 - ".setUpAIWatch"
Cohesion: 0.22
Nodes (6): paneCustomTitle(), Void, TabManager, FakeTitledView, RemoteSessionsPayloadTests, String

### Community 76 - "CrashLogTests"
Cohesion: 0.12
Nodes (16): Global Constraints, QuikTerm Implementation Plan, Task 10: Tabs — model (TDD), tab bar UI, shortcuts, Task 11: Session persistence wiring, Task 12: Auto-hide on focus loss + pin, Task 13: Drag resize, Task 14: Menu polish — edge picker, reload config, error badge, launch at login, README, Task 1: Repo scaffold + GhosttyKit build (+8 more)

### Community 77 - ".argv"
Cohesion: 0.12
Nodes (16): App shell (`App/`), Components, Config (`Config/`), Data flow, Error handling, Ghostty wrapper (`Ghostty/`), Goals, Non-goals (v1) (+8 more)

### Community 78 - ".menu"
Cohesion: 0.20
Nodes (8): NSColor, NSImage, NSMenu, NSMenuItem, Void, TabColorMenu, Target, TabColorMenuTests

### Community 79 - "PaletteRowView"
Cohesion: 0.18
Nodes (8): PaneTitleBar, CGFloat, NSCoder, NSEvent, NSMenu, NSRect, Void, PaneTitleBarTests

### Community 80 - "PaneTitleBar"
Cohesion: 0.29
Nodes (6): ghostty_action_s, ghostty_app_t, ghostty_target_s, GhosttyRuntime, Bool, ghostty_config_t

### Community 81 - "CommandPaletteSavedTabTests"
Cohesion: 0.20
Nodes (5): NSRange, NSRangePointer, NSAttributedString, NSCoder, NSRect

### Community 82 - "Global Constraints"
Cohesion: 0.19
Nodes (18): fillHelp(), renderHelp(), createShortcuts(), CTRL_PUNCTUATION, isModifierOnly(), KEY_CODES, leaderBytes(), leaderLabel() (+10 more)

### Community 83 - ".finalText"
Cohesion: 0.16
Nodes (11): NSObject, NotificationPoster, Bool, String, UUID, Void, UNNotification, UNNotificationPresentationOptions (+3 more)

### Community 84 - "HotkeySpec"
Cohesion: 0.11
Nodes (8): getBufferElements(), getJoinedCharacters(), registerHandler(), _removeIntersectingLinks(), scroll(), selectionText(), translateBufferLineToString(), translateToString()

### Community 86 - "Remote UI Parity — Design"
Cohesion: 0.15
Nodes (17): _batchedMemoryCleanup(), clear(), _createElement(), _doRefreshDecorations(), fillViewportRows(), fire(), getBlankLine(), _getCorrectBufferLength() (+9 more)

### Community 87 - "String"
Cohesion: 0.20
Nodes (9): ControlScheduling, ControlRouter, Double, Result, String, Void, ManualScheduler, Double (+1 more)

### Community 88 - "ClipboardPaste"
Cohesion: 0.24
Nodes (3): FilePathClickTests, Set, String

### Community 90 - "SSH Remote Paste — Design"
Cohesion: 0.21
Nodes (6): CommandStore, URL, CommandStoreTests, URL, RemotePaletteEntriesDestructiveActionsTests, URL

### Community 91 - "QuikTerm Control CLI — Design"
Cohesion: 0.14
Nodes (13): Global Constraints, QuikTerm Control CLI Implementation Plan, Self-Review Notes, Task 10: End-to-end smoke test (manual, scripted), Task 1: QuikTermControl target + protocol types, Task 2: CLI argv → request mapping, Task 3: CLI output formatting + exit codes, Task 4: Stable ID registry (+5 more)

### Community 92 - "HelpViewTests"
Cohesion: 0.15
Nodes (19): activeTab(), cycleFocusedPane(), focusedPaneFor(), layoutNodeFor(), markFocus(), paneLabel(), render(), renderPaneSwitcher() (+11 more)

### Community 93 - ".refilter"
Cohesion: 0.14
Nodes (12): Bool, String, NSColor, TabColor, blue, green, orange, pink (+4 more)

### Community 94 - "PtySessionLifecycleTests"
Cohesion: 0.15
Nodes (7): SavedTabStore, URL, RemoteFilesFacadeTests, URL, Void, SavedTabStoreTests, URL

### Community 95 - "Global Constraints"
Cohesion: 0.15
Nodes (12): Architecture: SessionMux, Constraint that shaped the design, Error handling, Goal, Knock-on changes, Protocol (v1, versioned), Remote Access — Design, RemoteServer (+4 more)

### Community 96 - "Global Constraints"
Cohesion: 0.15
Nodes (12): Client architecture, Error handling, Filesystem API, Goal, Multiplexed attach, Palette API, Problem, Protocol v2 (+4 more)

### Community 97 - "Name-Based Targeting for the QuikTerm Control CLI"
Cohesion: 0.31
Nodes (8): PaletteAction, PaletteEntry, action, command, openTab, saveTab, String, Void

### Community 98 - "RingBuffer"
Cohesion: 0.18
Nodes (3): Notification, CommandPaletteActionTests, String

### Community 99 - "PaneContainer"
Cohesion: 0.21
Nodes (5): ShellEnvironment, Bool, String, URL, ShellEnvironmentTests

### Community 100 - "TabColor"
Cohesion: 0.17
Nodes (11): 1. `SSHSession` (new, detection), 2. `RemoteTransfer` (new, transfer), 3. `ClipboardPaste` integration, Architecture, Decisions (from brainstorming), Error handling, Goal, Out of scope (+3 more)

### Community 101 - "Bool"
Cohesion: 0.17
Nodes (11): Addressing, Architecture, Commands, Decisions made, Out of scope (v1), Protocol, Purpose, QuikTerm Control CLI — Design (+3 more)

### Community 102 - "app.js"
Cohesion: 0.23
Nodes (3): connect(), readToken(), FakeSocket

### Community 103 - "SystemDefaultsTests"
Cohesion: 0.31
Nodes (3): NSMenu, NSMenuItem, RemoteMenuTests

### Community 104 - "SavedTabStore"
Cohesion: 0.24
Nodes (7): Runner, Result, FakeRunner, RemoteTransferUploadTests, Int32, String, Void

### Community 105 - ".ghosttyKeyText"
Cohesion: 0.18
Nodes (10): Deviations / notes for implementers, Global Constraints, SSH Remote Paste Implementation Plan, Task 1: `SSHDestination` argv parsing, Task 2: ssh detection walk up the process tree, Task 3: `ClipboardPaste` refactor — expose items, local paths, substitution, Task 4: `RemoteTransfer` — argument builders, askpass, remote paths, Task 5: `RemoteTransfer.upload` — mkdir, scp, askpass retry (+2 more)

### Community 106 - ".run"
Cohesion: 0.18
Nodes (10): Global Constraints, Per-Pane Title Strip + Colors Implementation Plan, Self-Review, Task 1: `paneDisplayTitle` pure title resolution, Task 2: Extract shared `TabColorMenu`, Task 3: Persist pane title + color in `PaneLayoutSession`, Task 4: `PaneTitleBar` view, Task 5: `PaneContainer` wrapper (+2 more)

### Community 107 - "Global Constraints"
Cohesion: 0.18
Nodes (10): Architecture (approach A: server-side resolution), CLI grammar changes, Documentation, Goal, Matching rules, Name-Based Targeting for the QuikTerm Control CLI, Outcomes, Structured candidates for JSON consumers (+2 more)

### Community 108 - "HotkeyManager"
Cohesion: 0.36
Nodes (9): renderFilesOverlay(), activateMessage(), buildRows(), clampIndex(), joinPath(), parentListMessage(), renderFiles(), sortEntries() (+1 more)

### Community 109 - "paneDisplayTitle"
Cohesion: 0.24
Nodes (4): Identifiable, SavedTab, String, UUID

### Community 111 - "ControlIDRegistry"
Cohesion: 0.25
Nodes (5): PaneContainer, Bool, NSCoder, String, Void

### Community 112 - ".dockIcon"
Cohesion: 0.24
Nodes (4): PtySessionLifecycleTests, Bool, pid_t, TimeInterval

### Community 113 - "ResizeHandleView"
Cohesion: 0.38
Nodes (3): AppIconTests, Int, NSImage

### Community 114 - ".joined"
Cohesion: 0.29
Nodes (3): Int, NSPoint, URL

### Community 115 - ".bitmap"
Cohesion: 0.36
Nodes (4): RingBuffer, Data, Int, RingBufferTests

### Community 116 - ".update"
Cohesion: 0.31
Nodes (3): SSHDetectTests, pid_t, String

### Community 117 - "PaletteEntry"
Cohesion: 0.22
Nodes (8): Global Constraints, Name-Based CLI Targeting Implementation Plan, Task 1: Protocol additions — `ambiguous` code, `CandidateInfo`, `ControlData.candidates`, Task 2: `ControlNameResolver` — pure name → id resolution, Task 3: CLI grammar — accept bare names and paths, Task 4: Router integration — resolve names before dispatch, Task 5: CLI output — render candidates in text mode, Task 6: Documentation and final suite

### Community 118 - "Remote Access — Known Limitations and Follow-Ups"
Cohesion: 0.22
Nodes (8): Global Constraints, Remote UX Fixes Implementation Plan, Task 1: `resize_policy` config, Task 2: Enforce the resize policy, Task 3: Ship edge, pane titles and leader key to the client, Task 4: Leader-key shortcuts, Task 5: Vertical tab strip and pane headers, Task 6: Docs and end-to-end

### Community 120 - "SavedTabTests.swift"
Cohesion: 0.10
Nodes (9): paneDisplayTitle(), String, CommandPaletteIntegrationTests, ControlIDsTests, Thing, PaneTitleTests, TabCustomNameTests, SmokeTests (+1 more)

### Community 121 - ".clickedFileURL"
Cohesion: 0.46
Nodes (4): Object, ControlIDRegistry, String, WeakBox

### Community 122 - ".splice"
Cohesion: 0.14
Nodes (12): NSTextField, NSVisualEffectView, NSCoder, FlippedContentView, FlippedEffectView, PaletteHeaderView, PaletteRowView, Bool (+4 more)

### Community 123 - "v1.0.10.md"
Cohesion: 0.29
Nodes (4): ResizeHandleView, CGFloat, NSEvent, Void

### Community 124 - "v1.0.9.md"
Cohesion: 0.29
Nodes (6): Bool, TabBarPlacement, bottom, left, right, top

### Community 126 - "build-ghosttykit.sh"
Cohesion: 0.50
Nodes (4): NSEvent, NSPoint, NSWindow, TabBarDragTests

### Community 127 - ".makeFacade"
Cohesion: 0.33
Nodes (6): Mode, edit, list, params, saveTab, UUID

### Community 128 - "ControlErrorCode"
Cohesion: 0.40
Nodes (4): Accepted as-is, Remote Access — Known Limitations and Follow-Ups, Test gaps worth closing, Worth fixing when the area is next touched

### Community 130 - "GhosttyDefaultsTests"
Cohesion: 0.40
Nodes (4): description, name, private, type

### Community 133 - "TabBarPlacement"
Cohesion: 0.40
Nodes (4): AnyObject, CustomTitledPane, PaneContainer, GhosttyRuntimeDelegate

### Community 134 - ".brokerWithFacts"
Cohesion: 0.33
Nodes (6): ControlErrorCode, ambiguous, badRequest, notFound, paneBusy, waitTimeout

### Community 139 - "remote/package.json"
Cohesion: 0.40
Nodes (4): description, name, private, type

### Community 140 - "NSBitmapImageRep"
Cohesion: 0.50
Nodes (3): NSBitmapImageRep, Int, write()

## Knowledge Gaps
- **309 isolated node(s):** `PackageDescription`, `token`, `appEl`, `tabsEl`, `switcherEl` (+304 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **18 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `PtySession` connect `s` to `Global Constraints`, `ConnectionHandler`, `ControlServer`, `.get`, `.clone`, `.handleShortcut`, `i`, `.dockIcon`, `.handle`, `remote-e2e.py`, `.bitmap`, `RemoteFakeFacade`, `Global Constraints`, `l`, `.newTab`, `QuikTerm`, `CommandPaletteView`?**
  _High betweenness centrality (0.054) - this node is a cross-community bridge._
- **Why does `AppDelegate` connect `RemoteAuth` to `ConnectionHandler`, `TabBarPlacement`, `RemoteServerTests`, `AppDelegate`, `constructor`, `d`, `TabInfo`, `remote-e2e.py`, `l`, `ControlArgs`, `CommandPaletteView`, `r`, `NSView`, `.get`, `RemoteTransfer`, `.handleShortcut`, `.resolve`, `AppKit`, `PaletteCommand`, `.setUpAIWatch`, `PaneTitleBar`, `.finalText`, `String`, `SSH Remote Paste — Design`, `PtySessionLifecycleTests`, `SystemDefaultsTests`, `paneDisplayTitle`?**
  _High betweenness centrality (0.051) - this node is a cross-community bridge._
- **Why does `GhosttySurfaceView` connect `remote-e2e.py` to `RemoteAuth`, `.render`, `PanelController`, `constructor`, `ControlIDRegistry`, `PaneTitleBar`, `CommandPaletteSavedTabTests`, `.joined`, `.finalText`, `s`, `Remote Access — Design`, `addon-fit.js`, `l`, `ClipboardPasteTests`, `CommandPaletteView`?**
  _High betweenness centrality (0.043) - this node is a cross-community bridge._
- **Are the 15 inferred relationships involving `AppDelegate` (e.g. with `NotificationPoster` and `CommandStore`) actually correct?**
  _`AppDelegate` has 15 INFERRED edges - model-reasoned connections that need verification._
- **Are the 17 inferred relationships involving `PtySession` (e.g. with `.applicationDidFinishLaunching()` and `DispatchQueue`) actually correct?**
  _`PtySession` has 17 INFERRED edges - model-reasoned connections that need verification._
- **Are the 23 inferred relationships involving `NSView` (e.g. with `.ensureCommandPalette()` and `.ensureFileBrowser()`) actually correct?**
  _`NSView` has 23 INFERRED edges - model-reasoned connections that need verification._
- **What connects `PackageDescription`, `token`, `appEl` to the rest of the system?**
  _309 weakly-connected nodes found - possible documentation gaps or missing edges._