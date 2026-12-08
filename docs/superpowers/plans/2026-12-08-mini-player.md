# Mini player Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Rdio's mini player to RIPdio: a floating dark strip window that replaces the big window while open, with a cover flip that shows the next 5 songs.

**Architecture:** A second SwiftUI `Window` scene (`id: "mini"`) sharing the one `AppModel`, so playback, hearts and queue stay in sync. A small AppKit configurator sets the floating level, keeps the window from activating, and animates the height for the flip. The Kit gains one pure queue function (what plays next); the app gains a shared song-details store used by both now playing and the mini player.

**Tech Stack:** Swift 6.4 (strict concurrency), SwiftUI + AppKit, macOS 14+, Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-08-mini-player-design.md`

## Global Constraints

- Strip about 460 pt wide, about 64 pt tall; flipped adds a small "UP NEXT" header and up to 5 rows of about 34 pt.
- Opening the mini player hides the big window; closing it or "back to full app" restores the big window with its frame and page unchanged.
- Open with ⌥⌘M, Window ▸ Mini Player, and a player-bar icon left of the heart (SF Symbol, same size and weight as the volume icon).
- Floats above other apps by default; Settings ▸ Playback switch "Mini player stays on top of other windows" (on by default).
- Remembers its position and whether RIPdio quit in mini mode, and comes back the same way.
- Never steals keyboard focus when it appears on its own (launch restore); opening it on purpose may make it key.
- No new Spotify requests: reads the coordinator's state; song names for the flip come from the same details the now-playing list already loads (shared, not fetched twice).
- Same look as the player bar: `BlurredArtBackground`, white glyphs, dark in light and dark mode. Heart = Liked Songs, as in the player bar.
- Whole-playlist (context) playback: flip side says "Spotify picks the next song" and shows no list. Nothing queued after the current song: "Nothing up next".
- Accessibility: every control labelled; the flip side is announced as "Up next"; Reduce Motion replaces the flip with a cross-fade.
- Plain copy, sentence case, no em dashes. Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Never launch the app in tests or verification (owner rule); verify with `swift test` and xcodebuild only.

## Review Focus

1. Nothing playing yet: the strip shows a calm empty state (no cover, play button plays the queue), not blank or broken. Test in Task 2 (view model state).
2. Another device playing (remote mode): the strip mirrors it and its controls drive that device, like the player bar. Covered by reusing the player bar's coordinator calls; reviewer checks the strip calls the same methods.
3. Shuffle on: "next 5" follows the shuffled order, not list order. Test in Task 1.
4. Quit while in mini mode, relaunch: mini strip comes back at its spot, big window stays hidden; clicking the Dock icon then shows the strip (doesn't silently reopen the big window). Task 2 persistence test on the mode store.
5. The last song of the current album with more queued items: the list continues with the next queue items' titles. Test in Task 1.

---

### Task 1: What plays next (Kit)

**Files:**
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Queue/QueueModel.swift`
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/QueueUpcomingTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum UpcomingEntry: Equatable, Sendable {
      /// A later song of the current item: its index in `current.trackURIs` and its URI.
      case song(index: Int, uri: String)
      /// A later queue item, shown by its title and subtitle.
      case item(QueueItem)
  }
  extension QueueModel {
      /// What plays after the current song, in play order (shuffle respected), at most `limit`.
      public func upcoming(limit: Int) -> [UpcomingEntry]
  }
  ```

- [ ] **Step 1: Failing tests** in `QueueUpcomingTests`:
  - `albumMidwayListsRestOfAlbum`: current album of 8 tracks at index 2, `upcoming(limit: 5)` == songs 3...7 as `.song(index:uri:)`.
  - `endOfAlbumContinuesWithNextItems`: current at last index, two queued items → `[.item(a), .item(b)]`.
  - `mixesSongsThenItems`: 2 songs left + 4 queued items, limit 5 → 2 songs then 3 items.
  - `shuffleFollowsShuffledOrder`: shuffle on (seeded), the songs come in the queue's shuffled play order (use the same next-index logic the coordinator uses).
  - `repeatTrackShowsNothingExtra`: repeat mode `.track` → upcoming starts with the next song as if repeat were off (the strip lists what follows, not the repeated song).
  - `emptyQueue` → `[]`; `limit: 0` → `[]`.
- [ ] **Step 2:** `cd ~/Projects/ripdio/Packages/RIPdioKit && swift test --filter QueueUpcomingTests` → FAIL (no `upcoming`).
- [ ] **Step 3:** Implement using the model's existing next-index/shuffle-order logic (read QueueModel first; do not duplicate the order computation).
- [ ] **Step 4:** `swift test` → all pass.
- [ ] **Step 5: Commit** `feat(kit): QueueModel.upcoming lists what plays next`

### Task 2: Mini player window and mode switching (app)

**Files:**
- Create: `RIPdio/MiniPlayer/MiniPlayerView.swift` (the strip), `RIPdio/MiniPlayer/MiniPlayerWindowConfigurator.swift` (AppKit: level, non-activating restore, frame autosave name `RIPdioMiniPlayer`, height animation hook), `RIPdio/MiniPlayer/MiniPlayerMode.swift` (mode store)
- Modify: `RIPdio/RIPdioApp.swift` (add `Window("RIPdio", id: "mini")` scene, `.windowResizability(.contentSize)`, `.windowStyle(.hiddenTitleBar)`), `RIPdio/System/KeyboardShortcuts.swift` (Window ▸ Mini Player, ⌥⌘M, toggles), `RIPdio/Shell/PlayerBar.swift` (mini icon left of the heart), `RIPdio/Settings/SettingsView.swift` (Playback switch), `RIPdio/App/AppModel.swift` (mode property and open/close)
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/MiniPlayerModeTests.swift` if the mode store lives in the Kit; otherwise keep the store a tiny Kit type `MiniPlayerModeStore` so it can be tested.

**Interfaces:**
- Consumes: `PlaybackCoordinator` (togglePlay/next/previous/seek, `nowPlaying`, `displayProgressMs(at:)`, `mode`), `model.toggleFavorite(.track(_:))`, `model.library.isSaved(_:)`, `BlurredArtBackground`.
- Produces:
  ```swift
  // Kit: Sources/RIPdioKit/Storage/MiniPlayerModeStore.swift
  public struct MiniPlayerModeStore: Sendable {
      public init(defaults: UserDefaults)
      public var isMini: Bool { get nonmutating set }      // key "miniPlayerOpen"
      public var floats: Bool { get nonmutating set }      // key "miniPlayerFloats", default true
  }
  // App: AppModel
  var isMiniPlayer: Bool            // observable; mirrors the store
  func enterMiniPlayer()            // hides main window, opens "mini"
  func exitMiniPlayer()             // closes "mini", restores main window (frame, route kept)
  func toggleMiniPlayer()
  ```
- [ ] **Step 1: Failing tests** `MiniPlayerModeTests` (isolated `UserDefaults(suiteName:)`): `defaultsToNotMiniAndFloating`, `rememberedAcrossInstances` (set isMini=true, new store on same suite reads true), `floatsSwitchPersists`.
- [ ] **Step 2:** run filtered → FAIL. **Step 3:** implement the store. **Step 4:** `swift test` → pass.
- [ ] **Step 5: The strip** (`MiniPlayerView`): 460×64; left to right: window close/minimize (standard traffic lights kept by the window style, or drawn small to match Rdio), previous/play/next (same glyphs and coordinator calls as `PlayerBar.transport`), cover (Spotify's art, unaltered; tapping it is Task 3's flip, a no-op until then), song and linked artists (`ArtistLinks`) with a thin scrubber and elapsed/total time (reuse the player bar's position logic via `displayProgressMs(at:)` in a 1 s `TimelineView`), heart (same as the player bar's), "back to full app" button (SF Symbol `arrow.up.left.and.arrow.down.right`, label "Back to full app"). Background `BlurredArtBackground(source: model.blurSource ?? .mesh([]))`, `.environment(\.colorScheme, .dark)`. Empty state when `nowPlaying == nil`: no cover, title "Nothing playing", play button behaves as the player bar's.
- [ ] **Step 6: Window behavior** (`MiniPlayerWindowConfigurator` as an `NSViewRepresentable` like `WindowConfigurator`): level `.floating` when `floats`, `.normal` otherwise; `collectionBehavior` `.canJoinAllSpaces`; `setFrameAutosaveName("RIPdioMiniPlayer")`; not resizable by the user; on launch restore it orders front without activating the app (`orderFrontRegardless`, no `makeKey`).
- [ ] **Step 7: Mode switching** in `AppModel`: `enterMiniPlayer()` stores the mode, `orderOut`s the main window (keep it alive so frame and route survive), opens the "mini" window; `exitMiniPlayer()` closes "mini" and `makeKeyAndOrderFront`s the main window. Closing the strip with its close button = `exitMiniPlayer()`. On launch with `isMini == true`: open "mini", keep main hidden. Clicking the Dock icon while mini (`applicationShouldHandleReopen`): show the strip, don't reopen the big window.
- [ ] **Step 8:** Menu Window ▸ "Mini Player" (⌥⌘M, checkmark when on) in `KeyboardShortcuts.swift`; player-bar icon `arrow.down.right.and.arrow.up.left` (label "Mini player", help "Mini player (⌥⌘M)") left of the heart, size 14 like volume; Settings ▸ Playback switch "Mini player stays on top of other windows".
- [ ] **Step 9:** `swift test` → pass; `cd ~/Projects/ripdio && xcodegen generate >/dev/null && xcodebuild -project RIPdio.xcodeproj -scheme RIPdio -configuration Debug -derivedDataPath build/dd CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" ENABLE_DEBUG_DYLIB=NO build 2>&1 | grep -E "error:|BUILD"` → `** BUILD SUCCEEDED **`. Do not launch.
- [ ] **Step 10: Commit** `feat(app): mini player window replaces the big window; ⌥⌘M, player-bar icon, floats by default`

### Task 3: The flip (app)

**Files:**
- Create: `RIPdio/NowPlaying/QueueDetails.swift` (shared song-details store, moved out of `UpNextList`), `RIPdio/MiniPlayer/MiniUpNextList.swift`
- Modify: `RIPdio/NowPlaying/UpNextList.swift` (use `QueueDetails`), `RIPdio/MiniPlayer/MiniPlayerView.swift` (cover tap flips), `RIPdio/MiniPlayer/MiniPlayerWindowConfigurator.swift` (animated height), `RIPdio/App/AppModel.swift` (owns one `QueueDetails`)

**Interfaces:**
- Consumes: `QueueModel.upcoming(limit:)` (Task 1); `AppModel.isMiniPlayer` (Task 2); `coordinator.jump(toTrack:)` and the queue's item-jump method (read PlaybackCoordinator for the existing "play this queue item" call).
- Produces:
  ```swift
  @MainActor @Observable final class QueueDetails {
      init(catalog: any CatalogAPI)                 // match the app's catalog type
      func track(for uri: String, in item: QueueItem) -> Track?
      func load(for item: QueueItem?) async        // same fetch rules as UpNextList.loadDetails today
  }
  ```
- [ ] **Step 1:** Move `UpNextList.loadDetails`/`songs(of:)` lookups into `QueueDetails` unchanged in behavior (albums: `allAlbumTracks`; playlists: `allPlaylistItems`; singles/stations: only what Spotify reports playing; never made-up rows). `UpNextList` and the mini list read the same instance from `AppModel`, so the flip causes no second fetch.
- [ ] **Step 2:** `MiniUpNextList`: header "UP NEXT"; rows from `queue.upcoming(limit: 5)`: `.song` rows show the track name and length from `QueueDetails` (skip a row whose details aren't loaded rather than inventing one), `.item` rows show title and subtitle; clicking a row plays it (song → `jump(toTrack:)`, item → the existing play-queue-item call). Context playback (`coordinator.contextURI != nil`): single line "Spotify picks the next song". No entries: "Nothing up next".
- [ ] **Step 3:** Flip: tapping the cover toggles `flipped`; a 3D `rotation3DEffect` around Y over about 0.35 s, front hidden past 90°; the window height animates to fit the list (Configurator `animateHeight(to:)` via `NSAnimationContext`, top edge fixed). Reduce Motion: cross-fade and instant resize. VoiceOver: the flipped side is a container labelled "Up next"; the cover button's label toggles "Show up next" / "Hide up next".
- [ ] **Step 4:** `swift test` → pass; xcodebuild as in Task 2 → `** BUILD SUCCEEDED **`. Do not launch.
- [ ] **Step 5: Commit** `feat(app): mini player cover flips to the next 5 songs`
