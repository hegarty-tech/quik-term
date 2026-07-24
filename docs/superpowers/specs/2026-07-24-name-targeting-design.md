# Name-Based Targeting for the QuikTerm Control CLI

Date: 2026-07-24
Status: Approved design, pending implementation plan

## Goal

Let users and AI agents address tabs and panes by name instead of `%N`/`@N`
ids: `quikterm run logs "make test"`, `quikterm read build/logs`. Names are
friendlier than ids and stable across app restarts (ids are not).

## Targeting syntax

Anywhere a command accepts `%pane` or `@tab` today, it also accepts a bare
name. Resolution order for a target string:

1. Starts with `%` or `@` — id lookup, exactly as today. Sigils are
   authoritative: a pane literally named `%3` cannot shadow the id `%3`.
2. Contains `/` — a `tab/pane` path. The part before the first `/` matches a
   tab title; the remainder matches a pane name inside that tab. An empty
   pane part (`build/`) is `bad_request`.
3. Otherwise — a bare name, matched against the command's target kind:
   - pane commands (`run`, `read`, `name`, `split`): pane names
   - tab commands (`title`): tab titles
   - dual commands (`focus`, `close`): both; if exactly one pane matches,
     the **pane wins** over any number of matching tabs (user decision).
     Otherwise pane and tab matches are combined: zero total is
     `not_found`, two or more are ambiguous.

## Matching rules

- Case-insensitive exact match (Swift `lowercased()` comparison, no locale
  handling). No prefix or substring matching.
- Tab matching uses the title `list` reports (explicit `title …` command or
  the default title) — what `quikterm list` shows is what resolves.
- Unnamed panes are never matched by name; they remain reachable via `%id`
  or as the focused-pane default.
- The first `/` splits tab from pane, so a pane named `a/b` is addressable
  as `tab/a/b`. A tab whose title contains `/` cannot appear in the path
  form, and for pane/dual commands a bare name containing `/` is always
  read as a path — use `@id`/`%id` in those cases. Tab-only commands
  (`title`) never path-split, so slash-y tab titles match literally there.
- Empty target string: `bad_request`.

## Outcomes

- Zero matches: existing `not_found` error.
- More than one match (after the pane-wins rule): new error code
  `ambiguous`. The error message lists each candidate as `%id tab/pane`,
  one per line, so retrying with the id always works:

      $ quikterm read logs
      error: "logs" is ambiguous — matches:
        %3  build/logs
        %7  deploy/logs
      (exit 1)

- `ambiguous` exits 1 (2 stays reserved for wait timeout).

## Structured candidates for JSON consumers

`--json` already exists on every command. The `ambiguous` response
additionally carries structured candidates so an agent can retry in one
step without re-running `list`:

    {"ok": false, "code": "ambiguous", "error": "\"logs\" matches 2 panes",
     "data": {"candidates": [
       {"id": "%3", "kind": "pane", "tab": "build", "name": "logs"},
       {"id": "%7", "kind": "pane", "tab": "deploy", "name": "logs"}]}}

`ControlData` gains one optional `candidates` array (fields: `id`, `kind`
= `pane`|`tab`, `tab` = containing tab title (omitted for tab candidates),
`name`). Additive change; protocol version stays 1; old CLIs unaffected.
The CLI's text-mode candidate listing is rendered from this same array —
the response is the single source of truth for both output modes.

## CLI grammar changes

- `focus`, `close`, `title` drop their sigil-prefix guards and accept any
  word as the target.
- `run` and `name` take an optional target plus a required argument, which
  a bare name would make ambiguous. Rule: with one positional, it is the
  command/text and the target is the focused pane (today's behavior); with
  two, the first is the target. `quikterm run logs` runs the command
  `logs` in the focused pane; `quikterm run logs "make test"` targets the
  pane named `logs`.
- `split` needs no rule (`right`|`down` anchors the positionals); `read`
  takes only a target.

## Architecture (approach A: server-side resolution)

The CLI passes the target string through unchanged. Resolution happens in
the app, in a small pure resolver in `Sources/QuikTermCore/Control/`:

    resolve(target: String, kind: TargetKind, tabs: [TabInfo])
        -> Result<ResolvedID, ControlFailure>

The router calls it before the existing id path whenever the target lacks a
sigil, using a fresh `facade.listTabs()` snapshot. The whole request runs in
one main-thread hop, so the snapshot and the action see the same state — no
lookup race. Raw-socket clients (not just the bundled CLI) get name
targeting for free.

Rejected alternatives: CLI-side resolution via a prior `list` call (two
round trips, TOCTOU race, duplicates matching rules per client) and a
dedicated `resolve` protocol command (same races, more surface).

## Documentation

- README Control CLI section and the in-app help: name examples
  (`quikterm run logs "make test"`, `quikterm read build/logs`), the
  ambiguity error, and the one/two-positional rule for `run`/`name`.

## Testing

- Resolver unit tests (pure function, bulk of coverage): unique bare name,
  case-insensitive match, path form, ambiguous across tabs, ambiguous
  within one tab, pane-wins for dual kind, tab-only kind, not-found, sigil
  passthrough, first-slash split (slash-y pane names addressable), empty
  target.
- CLICommand tests: relaxed guards; run/name one-vs-two positional rule.
- ControlRouter tests (mock facade): end-to-end name → action; `ambiguous`
  error code and structured candidates.
- CLIOutput test: candidate-list rendering and exit code 1.
