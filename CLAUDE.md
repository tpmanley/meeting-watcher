# CLAUDE.md

## What this is

A macOS menu-bar app ("Meeting Watcher"). It polls the signed-in user's Google Calendar for
today's events and — for any that's currently active and the user isn't already on the call —
throws up a full-screen "join now" overlay on every display. This applies to every meeting, not
just recognized providers: a `zoom.us/j/...` or `meeting.samsung.net` (Knox Meeting) link gets a
labeled join button and (for Zoom) call-state detection; any other link gets a generic "Open
Meeting Link" button; a meeting with no link at all still alerts, just with no button. No Dock
icon (`NSApplication.Accessory` activation policy + `LSUIElement`).

## Build / test / run

All commands must be run from `Meeting Watcher/` (where the `.xcodeproj` is), and the sandbox
around `xcodebuild` needs to be disabled (`dangerouslyDisableSandbox: true`) — it fails on
CoreSimulator/DerivedData IPC otherwise even for macOS-only builds. The only scheme is
`Meeting Watcher`.

```bash
# Build
xcodebuild -project "Meeting Watcher.xcodeproj" -scheme "Meeting Watcher" -configuration Debug build

# Run all tests (Meeting WatcherTests + Meeting WatcherUITests)
xcodebuild -project "Meeting Watcher.xcodeproj" -scheme "Meeting Watcher" test

# Run a single test (Swift Testing syntax, not XCTest)
xcodebuild -project "Meeting Watcher.xcodeproj" -scheme "Meeting Watcher" test \
  -only-testing:"Meeting WatcherTests/Meeting_WatcherTests/example"
```

On a machine without a "Mac Development" cert for the project's team (anything but the original
work computer), the plain build/test commands fail with `No signing certificate "Mac Development"
found`. Append ad-hoc signing overrides instead (same approach as `scripts/build-release.sh`); don't
use `CODE_SIGNING_ALLOWED=NO`, since an unsigned app won't run on Apple Silicon and embedded Sparkle
may fail to load:

```bash
xcodebuild -project "Meeting Watcher.xcodeproj" -scheme "Meeting Watcher" -configuration Debug build \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

A build with a different signature than the one that saved the Google token may prompt for
Keychain access or need "Connect Google Calendar" again.

Tests use the **Swift Testing** framework (`import Testing`, `@Test`, `#expect`), not XCTest —
new tests should follow that style.

### Debugging without rebuilding

The app logs through `os.Logger` under subsystem `com.tommanley.meetingwatcher`. This is the
primary way to see what it's doing at runtime (why a meeting wasn't detected, why an alert didn't
fire, etc.) — check this before assuming a code path is wrong:

```bash
log stream --predicate 'subsystem == "com.tommanley.meetingwatcher"' --level debug
log show --predicate 'subsystem == "com.tommanley.meetingwatcher"' --info --debug --last 6h
```

Key log lines to grep for: `fetchCalendar`, `skip '<title>': ...` (why an event was excluded),
`match '<title>': ...` (an event that was picked up, with its provider and join link),
`evaluateState` (whether an active meeting / an in-progress call was detected), `Calendar fetch
failed: ...`.

## Architecture

### GoogleCalendarService.swift

`clientID` is read from the `GoogleClientID` key in `Info.plist` (not hardcoded) — that key is
populated at build time via `$(GOOGLE_CLIENT_ID)`, which comes from `Secrets.xcconfig` (gitignored,
set as the app target's base configuration in both Debug and Release). Copy
`Secrets.xcconfig.template` to `Secrets.xcconfig` and fill in a real client ID before building; a
missing file fails the `xcodebuild` step immediately with a clear "Unable to open base
configuration reference" error rather than producing a broken build silently.

Adding a new "what counts as a meeting we care about" provider (i.e. one that gets a specific
join-button label and/or call-state detection, rather than falling through to `.other`/`.none`)
means: a new regex + extractor function here, a new `MeetingProvider` case in `Models.swift`
(with `canDetectJoinState` and `joinButtonLabel` filled in), and a branch in the
`extractZoomURL` → `extractKnoxMeetingURL` → `extractGenericURL` chain in `fetchEvents` — not changes in `AppDelegate`.

### ZoomProcessMonitor.swift

Detects an in-progress call by checking for the `CptHost` process (`pgrep -x CptHost`) rather than
the main `zoom.us` process (which runs whenever Zoom is open, meeting or not) or window
title/Screen-Recording-gated signals. This is deliberate — don't swap it for a "cheaper" signal
without checking the doc comment's reasoning.

### Models.swift

Keep the API-shape `Decodable` types (Google OAuth token, Calendar API responses) here rather than
inline in `GoogleCalendarService`.

## Gotchas

- A Decodable property literally named `self` (e.g. for the Calendar API attendee field `"self"`)
  cannot be accessed as `$0.self` — that always resolves to Swift's built-in identity accessor,
  not the stored property, and silently produces a type mismatch. Name the property something
  else (e.g. `isSelf`) and map it via an explicit `CodingKeys`.
