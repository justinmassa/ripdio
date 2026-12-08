# Request budget Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Cut RIPdio's Spotify Web API use so a full day (10 h listening plus normal browsing) costs under about 100 requests, and say so plainly when Spotify blocks something.

**Architecture:** A new `AppleScriptEngine` drives the Spotify Mac app through Apple Events behind the existing `PlaybackEngine` seam; a `SelectingEngine` wraps it with today's `ConnectEngine` for remote mode and for users who deny the permission. The coordinator reads local state every second for free and probes the Web API player only on a few triggers. The library is persisted on disk and synced incrementally; hearts come from it. `SpotifyQuota` counts per endpoint and blocks by group.

**Tech Stack:** Swift 6.4 (strict concurrency), SwiftUI + AppKit, macOS 14+, Swift Testing, XcodeGen, Apple Events (`NSAppleScript`, `AEDeterminePermissionToAutomateTarget`).

**Spec:** `docs/superpowers/specs/2026-12-08-request-budget-design.md`

## Global Constraints

- Target: reference day under ~100 Web API requests; local playback 0.
- Apple Events never run on the main actor; one background serial queue; every script wrapped in `with timeout of 2 seconds`.
- No Apple Event is sent unless Spotify is running; only `prepare`, `play`, `playContext` launch it (hidden, via `SpotifyAppLauncher`).
- Tests never send real Apple Events and never touch the real Spotify app: the Kit takes an injected `SpotifyScripting`.
- Permission denied (Apple Events error -1743) falls back to `ConnectEngine` for the session.
- Remote probes: launch; app activation while nothing plays locally, at most every 900 s; once 3 s after an unexpected local stop; while remote, every 60 s only while RIPdio is the active app.
- Library refresh on activation at most every 3 hours (was 30 minutes); followed artists at most every 24 hours; a full reload of one list at most once a day.
- Quota groups: `library` = every `/me/*` path except `/me/player*`; `player` = `/me/player*`; `search` = `/search`; anything else is its own group. QUOTA_EXCEEDED blocks the whole group.
- Blocked copy: "Spotify’s daily limit for <feature> is used up until <time>. <what still works>" (curly apostrophe, as in SettingsView).
- Spotify Developer Policy: no Spotify content to AI (unchanged).
- Queue semantics unchanged: album-first queue, track-end detection, takeover detection, remote mode, AutoPlay, stations.
- Plain copy, sentence case, no em dashes. Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never push.
- **Never launch RIPdio or any app** (the owner is using it), not even to check the permission prompt. Verify with `swift test` and xcodebuild only. No `osascript` against Spotify.

Verification commands used below:
- Kit: `cd ~/Projects/ripdio/Packages/RIPdioKit && swift test` → all tests pass.
- App: `cd ~/Projects/ripdio && xcodegen generate >/dev/null && xcodebuild -project RIPdio.xcodeproj -scheme RIPdio -configuration Debug -derivedDataPath build/dd CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" ENABLE_DEBUG_DYLIB=NO build 2>&1 | grep -E "error:|BUILD"` → `** BUILD SUCCEEDED **`, no `error:` lines.

## Review Focus

1. A queued song that Spotify can't play (region-locked, removed), or a play that Spotify ignores right after launching: AppleScript reports no error, so RIPdio must notice the sent song never became current and skip it like today, not stall or read it as a takeover. Test in Task 2 (`playThatNeverLandsThrowsNotFound`).
2. The user clicks "Don't Allow", or turns the permission off later in System Settings while music plays: the next action falls back to Connect and still works; no endless error loop. Test in Task 2 (`deniedFallsBackToConnectAndRetries`).
3. The user moves playback to their phone from the Spotify app: within about 3 s RIPdio shows the remote bar. Test in Task 3 (`unexpectedLocalStopProbesRemote`).
4. A song un-liked on the phone: the next sync notices (total mismatch) and the heart goes empty; a new like on the phone shows up with one request. Tests in Task 4.
5. Sign out, sign in as another Spotify account: the old library on disk is never shown. Test in Task 4 (`loadIgnoresSnapshotOfOtherUser`, `resetDeletesDiskSnapshot`).

---

### Task 1: Per-endpoint counts, group blocking and plain "blocked" messages

**Never launch RIPdio or any app in this task;** verify with `swift test` and xcodebuild only.

**Files:**
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Spotify/SpotifyQuota.swift`, `Packages/RIPdioKit/Sources/RIPdioKit/Spotify/SpotifyAPI.swift` (`perform` passes the path to `recordRequest`), `Packages/RIPdioKit/Sources/RIPdioKit/Playback/PlaybackCoordinator+Errors.swift`, `Packages/RIPdioKit/Sources/RIPdioKit/Library/LibraryStore.swift` (heart and check errors)
- Modify (app): `RIPdio/Settings/SettingsView.swift` (per-endpoint list), `RIPdio/Shell/PlayerBar.swift` and `RIPdio/MiniPlayer/MiniPlayerView.swift` (heart tooltip and disabled state when blocked)
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/SpotifyQuotaGroupTests.swift`, `Packages/RIPdioKit/Tests/RIPdioKitTests/LibraryQuotaTests.swift`

**Interfaces:**
- Produces:
  ```swift
  extension SpotifyQuota {
      /// "library", "player", "search", or the folded endpoint itself.
      static func group(of endpoint: String) -> String
      /// Today's requests per folded endpoint ("/albums/{id}/tracks": 12). Empty on a new day.
      public var countsToday: [String: Int] { get }
      func recordRequest(path: String)          // replaces recordRequest()
  }
  // blockedUntil(path:) and checkAvailable(path:) now look up the path's group.
  // recordExhausted(path:retryAfter:) stores the block under the group key.

  public enum QuotaFeature: String, Sendable { case library, hearts, playlists, search, remotePlayback }
  extension UserFacingError {
      public static func quotaBlocked(_ feature: QuotaFeature, until: Date, now: Date) -> UserFacingError
  }
  extension LibraryStore {
      /// Set when the library group is blocked; the heart reads it. Nil when not blocked.
      public var heartsBlockedUntil: Date? { get }
  }
  // LibraryStore.init gains `quotaBlockedUntil: @escaping @Sendable () -> Date? = { nil }`
  // (the app passes `{ SpotifyQuota.persistent.blockedUntil(path: "/me/library") }`).
  ```

- [ ] **Step 1: Failing tests** in `SpotifyQuotaGroupTests` (in-memory `SpotifyQuota(defaults: nil, now:)` with a fixed clock):
  - `groupsFoldLibraryPaths`: `group(of: "/me/tracks") == "library"`, `"/me/library/contains"` → `"library"`, `"/me/following"` → `"library"`, `"/me/player"` → `"player"`, `"/me/player/devices"` → `"player"`, `"/search"` → `"search"`, `"/albums/{id}/tracks"` → `"/albums/{id}/tracks"`.
  - `quotaOnOneLibraryEndpointBlocksAll`: `recordExhausted(path: "/me/tracks", retryAfter: 3600)` → `blockedUntil(path: "/me/albums") != nil`, `blockedUntil(path: "/me/library/contains") != nil`, `blockedUntil(path: "/me/player") == nil`.
  - `countsPerEndpointWithIDsFolded`: record `/albums/4aawyAB9vmqN3uQ7FjRGTy/tracks` twice and `/me/tracks` once → `countsToday == ["/albums/{id}/tracks": 2, "/me/tracks": 1]`, `requestsToday == 3`.
  - `countsResetOnNewDay`: advance the clock past midnight → `countsToday.isEmpty`, `requestsToday == 0`.
  - `countsPersistAcrossInstances`: two instances on one `UserDefaults(suiteName:)` (removed after) → the second sees the first's counts.
  - `quotaBlockedMessageNamesFeatureAndTime`: `UserFacingError.quotaBlocked(.hearts, until:, now:)` message starts with `"Spotify’s daily limit for Liked Songs is used up until "` and ends with `"Playing music still works."`.
- [ ] **Step 2: Failing tests** in `LibraryQuotaTests` (fake `LibraryAPI` that throws `SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true)`):
  - `checkSavedQuotaErrorIsNotSilent`: after `checkSaved(["spotify:track:x"])`, `heartsBlockedUntil != nil` and `lastError?.message` contains `"daily limit"`.
  - `toggleWhileBlockedSaysWhy`: with `quotaBlockedUntil` returning a future date, `toggleSaved(uri:)` makes no API call, leaves the heart unchanged, and `lastError?.message` contains `"daily limit for Liked Songs"`.
  - `toggleQuotaErrorSaysWhy`: the API throws quota on `setSaved` → heart restored, message contains `"daily limit"` (not `"Try again"`).
- [ ] **Step 3:** `cd ~/Projects/ripdio/Packages/RIPdioKit && swift test --filter "SpotifyQuotaGroupTests|LibraryQuotaTests"` → FAIL (missing `group(of:)`, `countsToday`, `quotaBlocked`, `heartsBlockedUntil`).
- [ ] **Step 4: Implement.** Persist counts under a new defaults key `spotifyRequestCounts` (`[String: Int]`), keep `spotifyRequestCount` as the total. Feature copy: `.library` "your library", `.hearts` "Liked Songs", `.playlists` "playlists", `.search` "search", `.remotePlayback` "other devices"; the "still works" sentence is "Playing music still works." for all but `.remotePlayback`, which says "Music on this Mac keeps playing." Time: `.shortened` time, plus `.abbreviated` date when not today. Route existing `rateLimited(_, quotaExceeded: true)` mapping through `quotaBlocked` where the feature is known (LibraryStore loads → `.library`, hearts → `.hearts`). Update the `SpotifyQuota` doc comment: blocks are per group, with the 2026-12-08 evidence.
- [ ] **Step 5: App.** Settings: under the existing count line, a list of `countsToday` sorted by count descending (top 8, then a "Show all" disclosure), each row "endpoint: n", plus each blocked group with its time. Player bar and mini player heart: when `heartsBlockedUntil` is set, the tooltip is the `quotaBlocked(.hearts, ...)` message and the click shows it instead of toggling. Fix the README-equivalent Settings sentence "listening itself doesn’t count" to "With RIPdio controlling Spotify directly, playing music on this Mac doesn’t count."
- [ ] **Step 6:** Kit tests (command above) → all pass; app build → `** BUILD SUCCEEDED **`.
- [ ] **Step 7: Commit** `feat: count Spotify requests per endpoint, block by group, say plainly when blocked`

### Task 2: AppleScript engine with Connect fallback

**Never launch RIPdio or any app in this task;** verify with `swift test` and xcodebuild only.

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Playback/SpotifyScripting.swift` (protocol, errors, script text, output parser), `Packages/RIPdioKit/Sources/RIPdioKit/Playback/AppleScriptEngine.swift`, `Packages/RIPdioKit/Sources/RIPdioKit/Playback/SelectingEngine.swift`
- Create (app): `RIPdio/System/AppleEventSpotifyRunner.swift` (the real runner), `RIPdio/RIPdio.entitlements`
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Spotify/Models.swift` and `Models+Player.swift` (public memberwise inits), `Packages/RIPdioKit/Sources/RIPdioKit/Playback/PlaybackEngine.swift` (new members with defaults), `Packages/RIPdioKit/Sources/RIPdioKit/Playback/ConnectEngine.swift` (`remoteState`, `nextTrack`, `previousTrack`), `RIPdio/App/AppModel.swift` (`live()` builds `SelectingEngine`), `project.yml`
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/AppleScriptEngineTests.swift`, `Packages/RIPdioKit/Tests/RIPdioKitTests/SelectingEngineTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum AutomationPermission: Sendable, Equatable { case granted, denied, notDetermined }
  public enum SpotifyScriptError: Error, Sendable, Equatable {
      case notPermitted            // -1743
      case notRunning              // -600
      case timedOut                // -1712
      case failed(code: Int)
  }
  public protocol SpotifyScripting: Sendable {
      func isRunning() -> Bool
      /// Asks macOS (and shows the one-time prompt when `askIfNeeded`). Never on the main actor.
      func permission(askIfNeeded: Bool) async -> AutomationPermission
      /// Runs AppleScript source against Spotify; returns the result as text.
      func run(_ source: String) async throws -> String
  }
  public enum SpotifyScript {
      public static let state: String            // one line: state|positionSeconds|uri|name|artist|album|duration|artworkURL
      public static let play, pause, next, previous: String
      public static func playTrack(_ uri: String) -> String
      public static func seek(seconds: Double) -> String
      public static func volume(_ percent: Int) -> String
      public static func shuffle(_ on: Bool) -> String
      /// Parses `state` output. Nil for "stopped" with no track. Duration: values over 36_000 are ms, else seconds.
      static func parseState(_ output: String, device: Device) -> PlaybackState?
  }
  public actor AppleScriptEngine: PlaybackEngine {
      public static let localDeviceID = "ripdio-local-applescript"
      public init(runner: any SpotifyScripting, launcher: any SpotifyAppLaunching = SpotifyAppLauncher(),
                  localDeviceName: String,
                  sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) })
  }
  public enum EngineKind: Sendable, Equatable { case appleScript, connect }
  public actor SelectingEngine: PlaybackEngine {
      public init(local: AppleScriptEngine, connect: ConnectEngine)
      public func kind() -> EngineKind
  }
  // PlaybackEngine gains (with defaults in the extension):
  //   func stateIsLocal() async -> Bool                       // default false; AppleScript true
  //   func remoteState() async throws -> PlaybackState?       // default: try await state()
  //   func isLocalDevice(_ device: Device) async -> Bool      // default: preparedDeviceID match, else name
  //   func nextTrack() async throws                           // default: throw .unsupported
  //   func previousTrack() async throws                       // default: throw .unsupported
  // Memberwise inits: PlaybackState(device:isPlaying:progressMs:item:context:shuffle:repeatMode:),
  //   Track(id:name:uri:durationMs:trackNumber:explicit:artists:album:isPlayable:),
  //   AlbumRef(id:name:uri:images:), ArtistRef(id:name:uri:), Device(id:name:type:isActive:volumePercent:)
  ```
- Consumes: `SpotifyAppLaunching`, `ConnectEngine`, `SpotifyPlayerAPI`.

- [ ] **Step 1: Failing tests** in `AppleScriptEngineTests` with `FakeScriptRunner` (records every source string; scripted `isRunning`, `permission`, outputs, thrown errors) and a fake launcher:
  - `stateWhenNotRunningSendsNothing`: `isRunning == false` → `state()` returns nil, `runner.sources.isEmpty`, `launcher.launchCount == 0`.
  - `pauseWhenNotRunningDoesNotLaunch`: `pause()` with Spotify not running → no source run, no launch, no throw.
  - `playLaunchesHiddenThenPlays`: not running → `play(trackURIs: ["spotify:track:a"], startMs: 0)` → `launcher.launchCount == 1`, last source == `SpotifyScript.playTrack("spotify:track:a")`.
  - `playWithStartSeeks`: `startMs: 90_000` → sources end with `playTrack`, then `seek(seconds: 90)`.
  - `parsesStateLine`: output `"playing|12.5|spotify:track:abc|Song|Artist|Album|245000|https://i.scdn.co/image/x"` → `isPlaying`, `progressMs == 12_500`, `item?.uri == "spotify:track:abc"`, `item?.durationMs == 245_000`, `item?.album?.images.first?.url == "https://i.scdn.co/image/x"`, `device?.id == AppleScriptEngine.localDeviceID`.
  - `parsesDurationInSeconds`: duration field `"245"` → `durationMs == 245_000`.
  - `stoppedWithNoTrackIsNil`: `"stopped|0||||||"` → nil.
  - `seekVolumeShuffleScripts`: `seek(ms: 61_500)` → `SpotifyScript.seek(seconds: 61.5)`; `setVolume(40)` → `volume(40)`; `playContext("spotify:playlist:p", shuffle: true)` → `playTrack("spotify:playlist:p")`, `shuffle(true)`, `next` in that order.
  - `permissionAskedOnFirstUseNotAtInit`: constructing the engine runs nothing; the first `play` calls `permission(askIfNeeded: true)` once.
  - `permissionAskedAfterSpotifyRunning`: not running → call order is launch, wait until `isRunning`, `permission(askIfNeeded: true)`, then `playTrack`. The permission wait is not under the 2 s script timeout.
  - `resumeWhenNotRunningThrowsNoActiveDevice`: not running → `resume()` throws `SpotifyError.noActiveDevice` (so the coordinator's `resumeOrReplay` replays the track); running but state `stopped` with no track → same.
  - `playConfirmsSentURI`: after `playTrack`, the engine reads state every 0.25 s (injected sleep) until the current URI equals the sent one, for at most 3 s → returns once it matches.
  - `playThatNeverLandsRetriesOnce`: current URI never matches → `playTrack` sent a second time, then confirmed.
  - `playThatNeverLandsThrowsNotFound`: still no match after the retry → throws `SpotifyError.notFound` (the coordinator's existing skip path).
- [ ] **Step 2: Failing tests** in `SelectingEngineTests` (fake runner + `ConnectEngine` over the existing fake `SpotifyPlayerAPI` used by `ConnectEngineTests`):
  - `localPlaybackUsesNoWebAPI`: play, pause, resume, seek, state, nextTrack → fake API call count == 0; `kind() == .appleScript`.
  - `deniedFallsBackToConnectAndRetries`: runner throws `.notPermitted` on `play` → the same `play` goes to the fake API once, `kind() == .connect`, later calls skip the runner.
  - `permissionDeniedUpFrontUsesConnect`: `permission` returns `.denied` → first `play` goes straight to Connect.
  - `remoteCallsGoToConnect`: `devices()`, `transferHere()`, `sendToActiveDevice(.pause)`, `remoteState()` → fake API, runner untouched.
  - `isLocalDeviceRecognisesBothIDs`: `isLocalDevice` true for `AppleScriptEngine.localDeviceID`, for a device named `localDeviceName`, false for `"Justin’s iPhone"`.
  - `stateIsLocalFollowsKind`: true before fallback, false after.
  - `timeoutIsNotDenial`: runner throws `.timedOut` → the call throws, `kind()` stays `.appleScript`.
- [ ] **Step 3:** `swift test --filter "AppleScriptEngineTests|SelectingEngineTests"` → FAIL (types missing).
- [ ] **Step 4: Implement** the Kit types. `SpotifyScript.state` guards with `if player state is stopped` and joins fields with `|`; strip `|` from names (replace with `/`). Every source is wrapped `with timeout of 2 seconds ... end timeout`. Add the memberwise inits (public) without changing the decoders.
- [ ] **Step 5: Implement the real runner** `final class AppleEventSpotifyRunner: SpotifyScripting, @unchecked Sendable` in the app target: `isRunning` via `NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client")`; `permission` via `AEDeterminePermissionToAutomateTarget` (`errAEEventNotPermitted` → `.denied`, `errAEEventWouldRequireUserConsent` → `.notDetermined`) on its private serial `DispatchQueue`; `run` compiles and executes `NSAppleScript` on that same queue via `withCheckedThrowingContinuation`, mapping `NSAppleScriptErrorNumber` to `SpotifyScriptError`.
- [ ] **Step 6: Project.** In `project.yml`: `info.properties.NSAppleEventsUsageDescription: "RIPdio plays your music by controlling the Spotify app on this Mac. Without this, RIPdio uses Spotify's web connection, which Spotify limits per day."` and `settings.base.CODE_SIGN_ENTITLEMENTS: RIPdio/RIPdio.entitlements`; the entitlements file has `com.apple.security.automation.apple-events` = true. `AppModel.live()` builds `SelectingEngine(local: AppleScriptEngine(runner: AppleEventSpotifyRunner(), localDeviceName: deviceName), connect: ConnectEngine(api: api, localDeviceName: deviceName))`. Confirm the built app's Info.plist has the key: `plutil -p build/dd/Build/Products/Debug/RIPdio.app/Contents/Info.plist | grep NSAppleEvents` and `codesign -d --entitlements - build/dd/Build/Products/Debug/RIPdio.app 2>&1 | grep apple-events`. Do not open the app.
- [ ] **Step 7:** Kit tests → all pass; app build → `** BUILD SUCCEEDED **`; both grep lines print.
- [ ] **Step 8: Commit** `feat: AppleScript engine controls the Spotify app directly, Connect as fallback`

### Task 3: Coordinator polls locally, probes remote sparingly

**Never launch RIPdio or any app in this task;** verify with `swift test` and xcodebuild only.

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Playback/RemoteProbePolicy.swift`, `Packages/RIPdioKit/Sources/RIPdioKit/Art/AlbumUPCCache.swift`
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Playback/PlaybackCoordinator+Polling.swift`, `PlaybackCoordinator.swift` (`skipInContext` uses `nextTrack`/`previousTrack` in local mode; `trackLookup`), `RIPdio/App/AppModel.swift` (`refreshBlur` key and UPC cache), `RIPdio/Shell/MainWindow.swift` (activation/resign → `setAppActive`)
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/RemoteProbePolicyTests.swift`, `Packages/RIPdioKit/Tests/RIPdioKitTests/CoordinatorLocalPollingTests.swift`, `Packages/RIPdioKit/Tests/RIPdioKitTests/AlbumUPCCacheTests.swift`

**Interfaces:**
- Consumes: `PlaybackEngine.stateIsLocal()`, `remoteState()`, `isLocalDevice(_:)`, `nextTrack()`, `previousTrack()` (Task 2).
- Produces:
  ```swift
  public enum ProbeTrigger: Sendable, Equatable { case launch, appActivated, unexpectedLocalStop, remoteTick }
  public struct RemoteProbePolicy: Sendable, Equatable {
      public static let idleGap: TimeInterval = 900
      public static let remoteInterval: TimeInterval = 60
      public static let unexpectedStopDelay: TimeInterval = 3
      public var lastProbe: Date?
      public init(lastProbe: Date? = nil)
      public func shouldProbe(_ trigger: ProbeTrigger, now: Date, mode: PlaybackMode,
                              localPlaying: Bool, appActive: Bool) -> Bool
  }
  extension PlaybackCoordinator {
      static let localPlayingPoll = 1      // seconds
      static let localIdlePoll = 5
      public func setAppActive(_ active: Bool)   // activation fires .appActivated
  }
  // PlaybackCoordinator gains: @ObservationIgnored public var trackLookup: (@MainActor (String) -> Track?)?
  public struct AlbumUPCCache: Sendable {
      public init(directory: URL)
      public func upc(albumID: String) -> String??   // .some(nil) = known to have none
      public func store(_ upc: String?, albumID: String)
  }
  ```

- [ ] **Step 1: Failing tests** in `RemoteProbePolicyTests`:
  - `launchAlwaysProbes`.
  - `activationWhileLocalPlayingSkips`: `localPlaying: true`, mode `.local` → false.
  - `activationIdleRespectsGap`: last probe 600 s ago → false; 901 s ago → true.
  - `activationInRemoteModeProbes`: mode `.remote` → true regardless of gap.
  - `unexpectedStopAlwaysProbes`.
  - `remoteTickOnlyWhileActiveAndRemote`: remote + active + 61 s → true; remote + inactive → false; local → false; remote + active + 30 s → false.
- [ ] **Step 2: Failing tests** in `CoordinatorLocalPollingTests` (engine fake reporting `stateIsLocal() == true`, counting `state()` and `remoteState()` calls separately; fake clock):
  - `localPlayingPollsEverySecond`: playing local → `pollInterval == .seconds(1)`; paused → `.seconds(5)`.
  - `backoffDoesNotStallLocalPolling`: `pollBackoffUntil` 60 s ahead → `pollInterval == .seconds(1)` while playing and `pollOnce` still reads local state.
  - `trackEndAdvancesWithLocalState`: album of 3, local state reaches `durationMs - 1_000`, then a different URI → the coordinator plays track 2 (existing semantics), zero `remoteState()` calls.
  - `takeoverInSpotifyAppSuspends`: a different URI mid-song → `suspended == true`, queue unchanged.
  - `unexpectedLocalStopProbesRemote`: playing, then local state paused without a RIPdio pause; advance 3 s → one `remoteState()` call; it returns a phone device → `mode == .remote(deviceName: "Phone")`.
  - `ownPauseDoesNotProbe`: `togglePlay()` pause → no `remoteState()` call.
  - `trackEndIsNotUnexpectedStop`: the sent song reaches its end and local state shows paused at 0 (or stopped) → the coordinator advances, no `remoteState()` call.
  - `remotePollsOnlyWhileActive`: remote mode, `setAppActive(false)`, advance 10 min → 0 remote calls; `setAppActive(true)` → 1 call, then 1 per 60 s.
  - `simulatedDayOfLocalPlayMakesOneRemoteCall`: launch, then 150 songs of 240 s via the fake script state (clock advanced per poll), alternating both end shapes (paused at 0; a different track appearing at the end) → `remoteState()` count == 1 (the launch probe), engine Web API count == 0.
  - `contextSkipUsesLocalNextTrack`: `playContext` then `next()` in local mode → `nextTrack()` called, `sendToActiveDevice` not.
  - `nowPlayingUsesTrackLookup`: `trackLookup` returns a full Track for the URI → `nowPlaying?.album?.id == "alb"` even though the local state had an empty album ID.
- [ ] **Step 3: Failing tests** in `AlbumUPCCacheTests`: `storesAndReadsUPC`, `remembersAlbumWithoutUPC` (`upc(albumID:) == .some(nil)`), `unknownIsNil` (`== nil`), using a temp directory.
- [ ] **Step 4:** `swift test --filter "RemoteProbePolicyTests|CoordinatorLocalPollingTests|AlbumUPCCacheTests"` → FAIL.
- [ ] **Step 5: Implement.** `pollInterval` branches on a cached `stateIsLocal` (read once per tick). `pollOnce` uses `engine.state()` for local reads and `engine.remoteState()` only when the policy says so; `pollBackoffUntil` gates only `remoteState()` and Web API plays. A stop is unexpected only when RIPdio didn't send a pause, the sent song was not `atTrackEnd` on the previous read, and it was mid-song (progress below duration minus 2 s); a track end never probes. `isLocal` delegates to `engine.isLocalDevice`. Behaviour with a non-local engine (Connect fallback) stays exactly as today: existing `PlaybackCoordinatorTests` and `CoordinatorFixWaveTests` must pass unchanged.
- [ ] **Step 6: App.** `MainWindow` calls `model.coordinator.setAppActive(true/false)` on `didBecomeActive`/`didResignActive`. `AppModel` sets `coordinator.trackLookup` to look in `library.tracks` and the shared song-details store. `refreshBlur` keys on `album.id`, or the cover URL when the ID is empty; reads the UPC from `AlbumUPCCache` (directory `SpotifyResolver.defaultCacheDirectory`) before calling `api.album(id:)`, and skips the lookup when there is no album ID.
- [ ] **Step 7:** Kit tests → all pass; app build → `** BUILD SUCCEEDED **`.
- [ ] **Step 8: Commit** `feat: coordinator reads Spotify locally every second and probes other devices sparingly`

### Task 4: Library on disk with incremental sync

**Never launch RIPdio or any app in this task;** verify with `swift test` and xcodebuild only.

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Library/LibraryDiskStore.swift` (snapshot + playlist items cache), `Packages/RIPdioKit/Sources/RIPdioKit/Library/IncrementalSync.swift`
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Library/LibraryStore.swift`, `RIPdio/App/AppModel+Account.swift` (load snapshot after sign-in; 3 h staleness), `RIPdio/App/AppModel.swift` (`live()` passes the disk store), `RIPdio/Library/PlaylistView.swift`, `RIPdio/Components/MosaicArt.swift`
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/IncrementalSyncTests.swift`, `Packages/RIPdioKit/Tests/RIPdioKitTests/LibraryPersistenceTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public struct LibrarySnapshot: Codable, Sendable, Equatable {
      public var userID: String
      public var albums: [SavedAlbum]
      public var tracks: [SavedTrack]
      public var artists: [Artist]
      public var playlists: [Playlist]
      public var albumsComplete: Bool
      public var tracksComplete: Bool
      public var artistsFetchedAt: Date?
      /// "albums" / "tracks" → last full reload, for the once-a-day limit.
      public var fullReloadAt: [String: Date]
  }
  public struct LibraryDiskStore: Sendable {
      public static var defaultDirectory: URL   // ~/Library/Application Support/RIPdio
      public init(directory: URL = defaultDirectory)
      public func load(userID: String) -> LibrarySnapshot?   // nil when the file is another user's
      public func save(_ snapshot: LibrarySnapshot) throws
      public func playlistItems(id: String, snapshotID: String) -> [PlaylistItem]?
      public func storePlaylistItems(_ items: [PlaylistItem], id: String, snapshotID: String)
      public func mosaicCovers(id: String, snapshotID: String) -> [URL]?
      public func storeMosaicCovers(_ covers: [URL], id: String, snapshotID: String)
      public func removeAll()
  }
  enum IncrementalSync {
      struct Result<T> { var items: [T]; var complete: Bool; var needsFullReload: Bool; var requests: Int }
      /// Fetches newest-first pages until an item whose key is in `known` appears; returns new + known.
      /// needsFullReload when page one's `total` != merged count.
      static func merge<T: Codable & Sendable>(known: [T], key: (T) -> String,
                                               fetch: (Int) async throws -> Page<T>) async throws -> Result<T>
  }
  extension LibraryStore {
      public func restore(userID: String)          // loads the snapshot onto screen, no network
      public var tracksComplete: Bool { get }
      public var albumsComplete: Bool { get }
  }
  // LibraryStore.init gains `disk: LibraryDiskStore? = nil, now: @escaping @Sendable () -> Date = { Date() }`.
  // Keys: SavedTrack → "\(track.uri)|\(addedAt)", SavedAlbum → "\(album.uri)|\(addedAt)".
  ```

- [ ] **Step 1: Failing tests** in `IncrementalSyncTests` (fake paged fetch counting calls):
  - `nothingNewCostsOneRequest`: known = 120 items, page one starts with the newest known → `requests == 1`, items unchanged.
  - `newItemsPrepended`: 3 new then known → items = 3 new + known, `requests == 1`.
  - `moreThanAPageOfNew`: 70 new → `requests == 2`.
  - `removalElsewhereNeedsFullReload`: page one `total` = known.count - 1, no new items → `needsFullReload == true`.
  - `emptyKnownLoadsEverything`: known empty, 3 pages → `requests == 3`, `complete == true`.
  - `errorMidwayReportsIncomplete`: fetch throws on page 2 of a full load → rethrows; the caller keeps `complete == false` (covered in Step 2).
- [ ] **Step 2: Failing tests** in `LibraryPersistenceTests` (temp directory, fake `LibraryAPI` counting calls per method):
  - `restoreShowsLibraryWithoutNetwork`: saved snapshot → `restore(userID:)` → `albums.count`, `tracks.count` match, API call count 0.
  - `loadIgnoresSnapshotOfOtherUser`: snapshot for "a" → `restore(userID: "b")` leaves everything empty.
  - `refreshAfterRestoreIsIncremental`: restored library, nothing new → `savedTracks` 1 call, `savedAlbums` 1 call, `myPlaylists` 1 call, `followedArtists` 0 calls (fetched under 24 h ago).
  - `artistsRefreshAfterADay`: `artistsFetchedAt` 25 h ago → `followedArtists` called.
  - `fullReloadAtMostOncePerDay`: mismatch twice in one day → the second refresh does not reload the full list.
  - `unlikedElsewhereClearsHeart`: mismatch triggers reload without song X → `isSaved(X) == false`.
  - `resetDeletesDiskSnapshot`: `reset()` → `LibraryDiskStore.load(userID:)` returns nil and the playlist cache is empty.
  - `playlistItemsCachedBySnapshot`: store items for ("p", "s1") → `playlistItems(id: "p", snapshotID: "s1")` returns them, `"s2"` returns nil.
  - `savesAfterRefresh`: after `refresh()`, a fresh `LibraryDiskStore` on the same directory loads the new items.
- [ ] **Step 3:** `swift test --filter "IncrementalSyncTests|LibraryPersistenceTests"` → FAIL.
- [ ] **Step 4: Implement.** `refresh()` uses `IncrementalSync.merge` for tracks and albums (full reload when needed and allowed by `fullReloadAt`), pages playlists, reloads artists when stale, then saves the snapshot. A list stays `complete == false` after any error. Existing `LibraryStoreTests` must keep passing (pass `disk: nil` there).
- [ ] **Step 5: App.** After sign-in `AppModel` calls `library.restore(userID:)` before `refreshLibrary()`. `refreshLibraryIfStale` uses `.seconds(3 * 60 * 60)`. `PlaylistView.load()` shows cached items when the library's playlist `snapshotID` matches, fetching nothing; otherwise fetches and stores; after `addItems`/`reorder`/`removeItems` it stores under the returned snapshot. `MosaicArt` reads and writes `mosaicCovers`.
- [ ] **Step 6:** Kit tests → all pass; app build → `** BUILD SUCCEEDED **`.
- [ ] **Step 7: Commit** `feat: keep the library on disk and sync only what changed`

### Task 5: Hearts from the local library

**Never launch RIPdio or any app in this task;** verify with `swift test` and xcodebuild only.

**Files:**
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Library/LibraryStore.swift` (`isSavedKnown`, `checkSaved`)
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/LibraryHeartsTests.swift`

**Interfaces:**
- Consumes: `tracksComplete`, `albumsComplete` (Task 4).
- Produces: unchanged signatures; new rule: `isSavedKnown(uri)` is true for any `spotify:track:` URI when `tracksComplete`, any `spotify:album:` URI when `albumsComplete`. `checkSaved` asks Spotify only about URIs that are not known, at most 40 per request.

- [ ] **Step 1: Failing tests** in `LibraryHeartsTests`:
  - `completeLikedSongsAnswersWithoutSpotify`: tracks complete, song absent → `isSavedKnown == true`, `isSaved == false`, `checkSaved([uri])` makes 0 API calls.
  - `incompleteListStillAsks`: tracks incomplete → `checkSaved` makes 1 call for the unknown URI.
  - `albumPageChecksOnlyUnknowns`: 12 track URIs, library complete → 0 calls; incomplete with 5 known → 1 call with 7 URIs.
  - `batchesOf40`: 90 unknown URIs, incomplete → 3 calls.
  - `toggleKeepsKnownState`: toggling a song updates `tracks` so later `isSaved` agrees without a call.
- [ ] **Step 2:** `swift test --filter LibraryHeartsTests` → FAIL.
- [ ] **Step 3: Implement** the rule in `isSavedKnown` and filter `checkSaved` input through it. PlayerBar, MiniPlayer, AlbumView and PlaylistView need no change (they already skip known URIs or call `checkSaved`).
- [ ] **Step 4:** Kit tests → all pass; app build → `** BUILD SUCCEEDED **`.
- [ ] **Step 5: Commit** `feat: hearts come from the local library; Spotify is asked only about unknown songs`

### Task 6: README and rulings

**Never launch RIPdio or any app in this task;** verify with `swift test` and xcodebuild only.

**Files:**
- Modify: `README.md`, `docs/build-rulings.md`

- [ ] **Step 1:** README requirements: add "The first time RIPdio plays, macOS asks whether RIPdio may control Spotify. Click Allow; that keeps RIPdio well inside Spotify’s daily request limit. If you clicked Don’t Allow, turn it on in System Settings, Privacy & Security, Automation, RIPdio, Spotify. RIPdio still works without it, using more requests." Replace "Listening itself doesn’t count." with "Playing music on this Mac doesn’t count when RIPdio controls Spotify directly." Replace "Nothing is stored only in RIPdio except your play queue and recently played." with "RIPdio keeps a copy of your library on your Mac so it doesn’t have to ask Spotify again; signing out deletes it. Nothing is stored only in RIPdio except your play queue and recently played." If Task 2 found that Debug builds re-prompt after rebuilds, add one line to the developer section.
- [ ] **Step 2:** Add a ruling line to `docs/build-rulings.md`: AppleScript engine replaces Connect for local playback (owner, 2026-12-08); Connect kept for remote mode and as the fallback; spec path.
- [ ] **Step 3:** App build → `** BUILD SUCCEEDED **`.
- [ ] **Step 4: Commit** `docs: explain the one-time Allow prompt and the on-disk library`
