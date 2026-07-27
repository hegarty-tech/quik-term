# QuikTerm

A fast quake-style slide-in terminal for macOS, built on
[libghostty](https://github.com/ghostty-org/ghostty).

- Global hotkey (default `` ctrl+` ``) slides a terminal in from a
  configurable screen edge (top/bottom/left/right).
- Full screen width on top/bottom, full height on left/right; thickness is
  drag-resizable and remembered.
- Simple tabs, placed opposite the slide-in edge. `cmd+t` new, `cmd+w`
  close, `cmd+1..9` jump, `ctrl+tab` cycle. Option-click a tab to close it.
- Each tab's working directory is restored across relaunches.
- Auto-hides on focus loss; pin button keeps it open.
- Selecting text copies it (Ghostty's copy-on-select); `cmd+c` and
  `cmd+x` both copy the selection explicitly — a terminal has nothing
  to cut, so `cmd+x` is a copy alias.
- Fonts/themes come from your regular [Ghostty config](https://ghostty.org/docs/config).
- `cmd+h` (or the menu bar's "QuikTerm Help") shows every shortcut and
  feature in an in-panel overlay.
- **Remote paste over ssh** — pasting an image or dropping a file into a
  pane whose foreground process is `ssh` copies it to the remote host
  (scp, with QuikTerm-managed connection sharing) and types the *remote*
  path, so remote CLIs like Claude Code can read it. Password prompts
  appear as a native dialog; key/agent auth is silent. Tip: enabling
  `ControlMaster auto` in `~/.ssh/config` lets QuikTerm reuse your own
  session's connection, making even the first paste prompt-free.

## Remote access

QuikTerm can serve its tabs to a browser — attach from your phone or
another machine, type, scroll, create/close tabs, all live-synced with the
Mac's own panel.

`~/.config/quik-term/config.toml`:

    [remote]
    enabled = false     # true: serve the browser client + WebSocket API
    bind = "127.0.0.1"  # interface to listen on
    port = 7677         # TCP port (one port serves both HTTP and /ws)

Toggling `enabled` and using "Reload Config" takes effect immediately, no
relaunch needed.

**Transport security is your responsibility, not this server's** — it
speaks plain HTTP/WS with a bearer token, no TLS. Two supported setups:

- Bind to a [Tailscale](https://tailscale.com) tailnet IP (`bind =
  "100.x.y.z"`) and rely on the tailnet's own encryption — the simplest
  option, no separate proxy.
- Keep `bind = "127.0.0.1"` and run `tailscale serve 7677` in front of it,
  which gets you HTTPS (and the clipboard/other browser APIs that require
  a secure context) at the cost of an extra hop.

Don't bind to `0.0.0.0` or a public interface — the auth token is the only
thing standing between anyone who can reach the port and your shells.

The menu bar's "Copy Remote URL" item (shown whenever `remote.enabled` is
true) copies a `http://bind:port/#token` link — paste it straight into a
browser. The token rides in the URL fragment, so it's never sent in a
request line, log, or Referer header.

What works from the browser: the tab strip mirrors the panel's tabs;
clicking one attaches with full scrollback replay; typing, scrolling, and
the "+"/"×" tab controls all work and stay in sync with the desktop app;
an on-screen accessory row on iOS gives you Esc/Ctrl/arrow keys that a
software keyboard doesn't have. Resize is tmux-style "remote wins": the
pane's real grid follows whichever attached client (desktop panel or a
browser tab) last reported its size, and the others reflow to match while
attached, recovering their own size once nothing remote is looking at
that pane.

## Build

Requirements: macOS 14+, Xcode (recent), zig 0.15.x.

    git submodule update --init
    make ghostty     # builds GhosttyKit.xcframework (slow, once)
    make app         # builds build/QuikTerm.app
    make run

## Config

`~/.config/quik-term/config.toml` (all keys optional):

    edge = "top"                # top | bottom | left | right
    hotkey = "ctrl+`"           # e.g. "cmd+shift+t", "f12"
    screen = "main"             # main | mouse
    animation_duration = 0.18
    always_on_top = true        # false: normal window level — apps opened
                                # from the terminal appear above it instead
                                # of the panel hiding to make room
    show_in_dock = false        # true: Dock icon + cmd+tab entry; clicking
                                # the icon or switching to the app shows
                                # the terminal
    confirm_quit = true         # false: cmd+q quits without asking

The panel only hides via the hotkey (or the menu bar toggle) — losing
focus never hides it. The menu bar icon has quick toggles (edge, reload)
plus "Edit Config…" and "Edit Ghostty Config…", which open the
respective file in your default editor (creating it first if needed —
use Reload Config after saving). Picking an edge from the menu rewrites
the config file (comments are not preserved). Right-click a tab to give it a color; the color persists
across restarts.

## Splits

Each tab can be split into panes, Ghostty-style:

- `cmd+d` split right, `cmd+shift+d` split down
- `cmd+opt+arrows` focus pane in that direction; `cmd+]` / `cmd+[` next/previous pane
- `cmd+ctrl+arrows` move the divider; drag it with the mouse; `cmd+ctrl+=` equalize
- `cmd+w` closes the active pane (closes the tab when it's the last one)

When a tab is split, each pane gets a small title strip across its top.
Right-click the strip to rename the pane or tag it with a color; both persist
across restarts. Without a custom name the strip shows the pane's working
directory. A single, unsplit pane shows no strip.

Splits (orientation, sizes, and each pane's directory) are restored across
restarts. If a pane had a foreground app running when QuikTerm quit (vim,
htop, ssh…), the same command is re-run in the restored pane; idle shells
are left alone. Font zoom (`cmd+=` / `cmd+-` / `cmd+0` to reset) is
remembered per pane and restored too.

## Command palette

`cmd+shift+p` opens a palette grouped into three sections: **Your
Commands** (ones you create — typed into the focused pane's shell),
**Saved Tabs**, and **App Commands** (built into QuikTerm, mirroring
the menu bar). For your commands:

- Type to filter, arrows to select, `return` to run, `esc` to close.
- `cmd+n` adds a command (name + command text), `cmd+e` edits the
  selected one, `cmd+delete` removes it.
- Commands can be templates: `{branch}` in the command text prompts for
  a value before running, `{branch:main}` pre-fills the prompt with a
  default. A placeholder name is a single word (letters, digits, `_`,
  `-`), so shell syntax like `${HOME}` or `awk '{print $1}'` passes
  through untouched. Example: `git checkout {branch:main}`.
- Commands are stored in
  `~/Library/Application Support/QuikTerm/commands.json`, which can also
  be edited by hand.

Everything in the menu bar is also available as palette entries: Hide
Terminal, the four slide-in edges (current one checkmarked), Edit
Config, Edit Ghostty Config, Reload Config, Launch at Login, and Quit.

The palette also manages saved tabs:

- "Save Tab As…" (or `cmd+shift+s` from anywhere) snapshots the current
  tab under a name: all splits, each pane's directory, whatever is
  running in each pane, and zoom. The tab shows that name instead of
  its directory from then on (also across restarts).
- Saved tabs appear as palette entries — pick one to reopen the whole
  layout in a new tab, with the recorded commands relaunched (if a tab
  with that name is already open, it's selected instead). `cmd+e`
  renames a saved tab, `cmd+delete` removes it. Stored in
  `~/Library/Application Support/QuikTerm/saved-tabs.json`.

## Control CLI (for humans and AI agents)

The app listens on a local control socket
(`~/Library/Application Support/QuikTerm/control.sock`). This is on by
default and needs no configuration; the socket is owner-only (0600), so
only your user account can talk to it.

**Setup (one time):** menu bar icon → "Install CLI…" symlinks the
bundled `quikterm` binary into /usr/local/bin. If that folder isn't
writable, the dialog shows the command to run yourself:

    sudo ln -sf /Applications/QuikTerm.app/Contents/MacOS/QuikTermCLI \
      /usr/local/bin/quikterm

The symlink points into the app bundle, so it keeps working across app
updates — no reinstall needed.

    quikterm list                       # tabs and panes with stable ids
    quikterm new-tab --title build      # open + name a tab
    quikterm split %1 right --name logs # split a pane
    quikterm run logs "make test" --wait # type a command, wait, get the screen
    quikterm read build/logs --history 200 # dump a pane's screen (+ scrollback)
    quikterm name %2 "api server"       # rename a pane

Add `--json` for machine-readable output. `run` refuses panes whose
foreground process isn't an idle shell (`pane_busy`), so agents can't
type into vim by mistake. Exit codes: 0 ok, 1 error, 2 wait timeout.

Targets can be names, not just ids (case-insensitive): for pane commands
(`run`, `read`, `name`, `split`) a bare name matches pane names, for
`title` it matches tab titles, and for `focus`/`close` it matches both
with the pane winning a tie. `tab/pane` qualifies by tab when names
collide. An ambiguous name fails listing each match with its id —
structured as `data.candidates` under `--json`, so an agent can retry by
id in one step. For `run` and `name`, a bare-name target needs both
positionals: `quikterm run logs` runs the command `logs` in the focused
pane, `quikterm run logs "make test"` targets the pane named `logs`.

**Using it from an AI agent** (Claude Code, etc.): once the symlink is
installed, agents can drive your terminal by shelling out to `quikterm`
— no per-session setup. A line like this in your project's CLAUDE.md is
enough for the agent to discover the rest:

    Use the `quikterm` CLI to open, name, run commands in, and read
    QuikTerm panes (`quikterm help` lists commands; add --json for
    structured output).

## Links

`cmd+click` opens detected URLs (and OSC 8 hyperlinks, e.g. from
`ls --hyperlink=auto`) in their default app, with focus handed over.

Plain file paths work too — no URL scheme needed: `cmd+click` any word
that resolves to an existing file or directory (bare names from `ls`
resolve against the pane's directory; `./relative`, `/absolute`, and
`~/paths` all work, and compiler refs like `main.swift:12:5` open the
file). Directories open in Finder. Paths containing spaces aren't
detected.

To override which app opens what, map URL schemes or file extensions
in the config:

    [open_with]
    https = "Firefox"
    md = "Typora"                       # file:// links ending in .md
    toml = "com.microsoft.VSCode"       # bundle ids work too

Values may be an app name (looked up in the Applications folders), a
bundle identifier, or a full path to the .app. The Edit Config menu
items honor a matching extension override as well.

## File browser

`cmd+shift+f` opens a Finder-style list rooted at the focused pane's
directory (small icons, alternating rows, disclosure triangles):

- Arrows move, `→`/`←` expand and collapse folders inline, typing
  jumps to a name, `cmd+↑` re-roots at the parent directory.
- `return` (or double-click) on a folder cds the terminal there and
  closes the browser; on a file it opens it in its default app — or
  the app mapped in `[open_with]`.
- The cd is typed into the shell, so it only fires at an idle prompt
  (a beep means the pane's foreground app has the keyboard).
- `esc` closes without changing anything. Hidden files aren't listed.

## AI CLI notifications

QuikTerm watches every pane for a running AI CLI (claude, codex, gemini,
aider, …). When one stops working — task finished or waiting for your
input — you get a macOS notification (click it to jump to that tab) and
the tab shows an orange dot until you focus the pane again. A terminal
bell or a desktop-notification escape (OSC 9) from the pane triggers the
same immediately. Nothing fires while you're already looking at the pane.

Config keys:

    ai_notify = true            # set false to disable the macOS notifications
    ai_clis = ["claude", "codex", "gemini", "aider", "goose", "opencode",
               "amp", "crush", "droid", "cursor-agent", "copilot"]

The quiet detection is CPU-based (the AI process going idle for a few
seconds), so it needs no configuration in the AI tool itself.

## License

MIT — see [LICENSE](LICENSE). QuikTerm embeds
[Ghostty](https://github.com/ghostty-org/ghostty) (MIT) and uses
[TOMLKit](https://github.com/LebJe/TOMLKit) (MIT, itself powered by the
MIT-licensed [toml++](https://github.com/marzer/tomlplusplus)); see
[THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md).

## Known v1 limitations

- IME/preedit composition (CJK input, dead keys) is implemented but has
  had little real-world testing — report issues.
- No scrollback restore.
- Session state: `~/Library/Application Support/QuikTerm/session.json`.
