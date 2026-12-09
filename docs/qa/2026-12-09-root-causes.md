# RIPdio screen-test findings: root causes (2026-12-09)

Read-only investigation of `~/Projects/ripdio` at `b66388e` (branch build/ripdio-v1; installed binary dated Dec 8 20:16, which is 19016f8 plus docs). Paths below are relative to the repo root. KS = `Packages/RIPdioKit/Sources/RIPdioKit`.

## Evidence used (not code)

- `defaults read app.ripdio.RIPdio`:
  - `spotifyQuotaBlockedUntil` holds keys **in the old pre-13dca0b format** (no leading slash, not group names): `me`, `me/albums`, `me/following`, `me/library`, `me/library/contains`, `me/player/recently-played`, `me/tracks` (all until 14:32:59–14:33:00Z = 08:33 CT Dec 9) and `artists/{id}/albums` (14:33:36Z).
  - There is no `player` or `library` group key. The current code writes only group keys (`KS/Spotify/SpotifyQuota.swift:112-118`), so **nothing has been recorded as newly exhausted since the 11:15 Dec 8 build**. Every block since then is the old record, folded into groups when the app starts (`SpotifyQuota.swift:33-39`).
  - Today: `spotifyRequestCount=62` and the map sums to 62 (`/search` 56, `/albums/{id}/tracks` 4, `/albums/{id}` 1, `/artists/{id}` 1).
- `snapshot.json` (written 06:29): userID `testuser`, 0/0/0/0 rows. Both `fullReloadAt` are 12:29:07Z and both `wholeReadFailed` are true. There is no `wholeReadResume`.
- Unified log (retained only from Dec 8 16:33): no `429 on …` notice lines at all, so every 429 since then was the local block, not Spotify. There are "whole read failed again" pairs at 20:16:13 (pid 49830 launch), 06:21:07 (activation of the same process) and 06:29:07 (pid 34544 launch).
- Commit times on Dec 8: 13dca0b (map, groups) 11:15; 69ad734 (AppleScript engine) 11:25; 87d1596 (polling reduction) 11:48; **534c616 (library on disk) 12:03**; b094ed4 13:14; batch A 14:35–16:51; batch B 19:58–20:10.

---

## 1. F32 / F46: empty on-disk library; every launch retries a whole read

**Root cause, part A (why it's empty). It was never filled, not wiped. Confidence: high.**

- The library group was exhausted between about 08:33 and 11:15 on Dec 8, under a build older than 13dca0b. The old-format keys in defaults, with an expiry of 08:33 Dec 9 and a retry-after of at most a day, place the 429 in that window.
- The library-on-disk feature (534c616) landed at 12:03, **after** the block. From then until 08:33 today, every library request was refused locally before it reached the network (`KS/Spotify/SpotifyAPI.swift:285` `quota.checkAvailable`, `SpotifyQuota.swift:91-98`).
- So the first launch with a disk store started with empty rows. Its whole read failed on page 1 with nothing to keep. `refresh()` then calls `persist()` regardless of failure (`KS/Library/LibraryStore.swift:245`) and wrote an empty snapshot. No later launch could improve it.

**Wipe paths checked and ruled out for this incident:**

- `forgetAccount()` → `library.reset()` → `disk.removeAll()` (`RIPdio/App/AppModel+Account.swift:103-120`, `LibraryStore.swift:202-218`) runs only on sign-out, on a Client ID change (`AppModel+Setup.swift:95-99`), or on a sign-in that `SpotifyAccountSwitch.mustForget` flags.
- If it had run after 7b3a33d, `profileID` would have been removed. With `/me` blocked locally since Dec 8 morning, nothing could have written it back. `profileID` is present, so no forget happened.
- a1f10e3 and 1b4cefd only change resume behaviour when rows exist. b094ed4 only changes stamping.

**Latent hazard (batch B, 7b3a33d), not this incident:**

- `signInToSpotify` (`AppModel+Setup.swift:120-137`) calls `mustForget(previousID:signedInID: nil)` when `/me` fails. That happens whenever `/me` is quota-blocked, which it is today. It returns true (`KS/Spotify/SpotifyAuth.swift` `SpotifyAccountSwitch.mustForget`), so **re-signing in while `/me` is blocked deletes the library, queue, play log, feed and profileID**.
- Afterwards `userID` stays nil (no `/me`, no stored `profileID`), so `persist()` (`LibraryStore.swift:173-174`) silently saves nothing until `/me` works again.

**Root cause, part B (why every launch "retries" a whole read). Confidence: high on the mechanism; it is mostly a misleading log, not a cost multiplier.**

- `sync()` takes the whole-read branch whenever the in-memory list is empty, **without checking `fullReloadAllowed` or the failure stamp** (`LibraryStore.swift:356-369`). The once-a-day gate exists only on the non-empty path (`:388-395`).
- So `wholeReadStopped` stamps `fullReloadAt` and logs "next whole read tomorrow" (`:442-451`), but the next sync ignores that stamp while the list is empty. That sync comes at the next launch (`AppModel.swift:269` → `loadProfile` → `libraryTask`), at an activation more than 3 h after the last refresh (`AppModel.swift:276-280`), or when Favorites or Playlists appears (`FavoritesView.swift:40`, `PlaylistsView.swift:17`).
- **Cost is limited:**
  - While the library is blocked, each retry is a local throw: 0 requests.
  - On an unblocked day the first whole read either completes (the snapshot fills and later launches are incremental) or stops partway, keeping its rows plus a resume mark (a1f10e3), so the next one is not "from empty".
  - The bypass therefore costs at most a page-1 retry per sync while the list stays empty. The real defects are the false "next whole read tomorrow" message and the empty snapshot persisted over nothing.
- **Real ongoing per-refresh cost once filled:**
  - 1 request per list (albums, tracks) when nothing is new (`IncrementalSync`).
  - `loadPlaylists` re-reads **every** playlist page on every refresh, with no incremental path (`:486-499`).
  - Followed artists once a day (`:466-484`).
  - Pages are 50 rows (`SpotifyAPI.swift:49-60,110-111`).

**Possible double read at launch. Confidence: medium.**

- `refresh()` has no guard against a refresh already running (`:231-246`).
- At launch, `loadProfile` awaits `/me` and then calls `refresh()` unconditionally (`AppModel+Account.swift:6-9, 48-53`). Meanwhile `didBecomeActive` → `refreshLibraryIfStale` sees `lastRefresh == nil` and starts its own `refresh()` (`LibraryStore.swift:222-228`).
- When `/me` makes a real round trip (any unblocked day), both refreshes can run, so an empty library is read whole twice.
- Today's logs show one pair per launch, but there `/me` failed locally at once (no race), and the 06:28 launch was in the background (no activation).

**Fix direction:**

- (a) Apply the once-a-day and failure gate to the empty-list branch too, and never `persist()` empty lists over a snapshot when the refresh failed (or skip persisting lists whose read failed).
- (b) Make `refresh()` single-flight: `refreshIfStale` should join the running `libraryLoad` task.
- (c) In `signInToSpotify`, don't forget the account when `/me` failed; defer the account check until `/me` answers.

## 2. F12 / F13: 1,463 total vs a 16-request map

**Root cause: a one-time migration artifact, not an ongoing counting bug. Confidence: high (mechanism); medium-high (estimate of what spent it).**

**Why the total and the map disagree:**

- Before 13dca0b (11:15 Dec 8), `SpotifyQuota` persisted only `spotifyRequestCount` and had no per-endpoint map (`git show cf01c42:…/SpotifyQuota.swift`, `recordRequest()` wrote day and count only).
- 13dca0b's `init` loads the stored total but starts the map empty, because the key didn't exist (`SpotifyQuota.swift:40-42`). Both reset together only on a new local day (`:103`).
- So the 1,463 counts requests since midnight Dec 8 from the old builds. The map started at whichever post-11:15 build launched first.
- The map's 16 means only 16 requests left the app between then and midnight. That fits: library, `/me`, `artists/{id}/albums` and, through the fold below, the player group were all blocked locally. Today the two agree (62 = 62).
- Neither value resets on launch; there is a single `SpotifyQuota.persistent` (`AppModel.swift:209`).

**What likely spent about 1,447 requests (00:00 to about 11:15 Dec 8, old builds):**

- **Connect polling of `GET /me/player`** (pre-87d1596): every 15 s while playing, every 30 s while idle, and every 1 s for the 5 s grace window after each play (`git show 13dca0b^:…/PlaybackCoordinator+Polling.swift:11-25`). It ran whether or not anything played.
  - `playlog.json` shows **no plays on Dec 7 or overnight; Dec 8's first play is 08:41**, after the about-08:33 trip. So most of the allowance was gone before any music that day. That fits idle polling at 120 an hour (about 1,000 from midnight to 08:33 if RIPdio stayed open overnight, as it did the next night: pid 49830 ran 20:16 to 06:28).
  - Then 08:41 to about 11:15 (plays at 08:41, 10:47 and 10:49 to 11:00) at 120 to 240 an hour adds about 300 to 600. The player endpoint was still answering under the old per-endpoint blocks.
  - That RIPdio was open overnight Dec 7 to 8 is inferred, not verified. If it was closed, the pre-08:33 spend has no good explanation from code.
- **Full library re-read at every launch and install** (no disk store before 12:03): ceil(liked/50) + ceil(albums/50) + playlists + followed artists per launch. Each dev install that morning (5e71263 onward installs to /Applications) cost one full read.
- **Heart checks** at every song change (before 247e5bc/96f820a), Discovery (`tag:new` up to 10 searches, resolver searches, recently-played), and `/me` at each launch.
- These drained the shared allowance at about 08:33, which is when every `/me*` group and `artists/{id}/albums` tripped together.

**F15 (no per-request log line):** one exists, but at `.debug` (`SpotifyAPI.swift:292`), which macOS does not keep. Only the `429 on …` notice (`:301`) is kept.

**Today's spend:** `/search` 56 is search-as-you-type (`MainWindow.swift:58` `.task(id: model.searchText)` → `SearchSuggestions.update`) plus resolver lookups.

**Fix direction:** log each request at `.notice` (path and group only). Optionally record "count before map existed" so Settings can say the breakdown is partial; otherwise nothing to fix going forward.

## 3. F05: Play after relaunch restarts the song at 0:00

**Root cause. Confidence: high.**

- `togglePlay` resumes only when `sentURI != nil` (`KS/Playback/PlaybackCoordinator.swift:177-181`). Otherwise it calls `playCurrent()`, whose default is `startMs: 0` (`:533-541`).
- `sentURI` lives only in memory (`:50`) and is set only by a play this session (`:554`) or a relink (`PlaybackCoordinator+Polling.swift:167`).
- After a relaunch, the first local poll reads Spotify's paused song and position. But because `sentURI == nil`, `handlePlayerState` only `reflect`s it (`Polling.swift:203-206`, `reflect` at `:283-297` sets `progressMs` and `nowPlaying`). So the bar shows 1:41, yet the click takes the "nothing sent yet" branch.
- The log matches: `play: … start=0` with no `resumeOrReplay` line. Same-session resume works because `sentURI` is set (F16 log `resumeOrReplay at 61995`).

**Fix direction:** in the else branch, when Spotify's current song (`lastSeenURI` or `nowPlaying`) is the queue's current song, adopt it (`sentURI = queue.currentTrackURI`) and call `resumeOrReplay()`, or `playCurrent(startMs: progressMs)`. Alternatively adopt it at the first poll after launch.

## 4. F06 / F14: once the player is "blocked", every start falls back to AppleScript `play track`

**Confirmed. Confidence: high.**

- `SelectingEngine.startHere` (`KS/Playback/SelectingEngine.swift:86-101`) tries the Web API play at every start. Any error other than `deviceNotFound` falls back to AppleScript for that one play (`:97-99`) and `startsOverConnect` stays true. So it is retried at every song with no memory of the block.
- Then `AppleScriptEngine.play` runs `SpotifyScript.playTrack` (`AppleScriptEngine.swift:77-80`), the window-raising path, mitigated only by `keepSpotifyBack()` (`:74`).

**The local check does skip the network:**

- `ConnectEngine.playHere` → `lookUpHere` → `api.devices()` (`ConnectEngine.swift:105-131`) → `SpotifyAPI.perform`, where `quota.checkAvailable` throws before a token is fetched and before `recordRequest` (`SpotifyAPI.swift:285-288`).
- So each attempt costs 0 requests and is not counted. That fits the map having no `/me/player*` entries, the retry-after counting down at one per second (7860 → 7429), and no `429 on` log lines.
- Each attempt still runs `local.prepare()` and `turnRepeatOff()` (Apple Events) first.

**Why the player group is blocked at all (the important finding):**

- The block comes from the old key `me/player/recently-played`, a Discovery read (`SpotifyAPI.swift:156`). It folds into group `player` (`SpotifyQuota.swift:60-63`) at startup.
- So one exhausted recently-played read blocks every playback start, a self-inflicted block. There is no evidence Spotify ever refused `/me/player/play` itself.
- It also explains F14: it was "already falling back by 4 PM". The fold applied from the first 13dca0b+ launch, so the 7e264b2 Web API start has probably never succeeded on this machine.

**Fix direction:**

- Give `recently-played` (and other non-control reads) its own group, or a library-reads group. Keep `player` for `/me/player`, `/me/player/play`, `/devices` and `transfer`.
- In `startHere`, check `quota.blockedUntil("/me/player/play")` first and skip the Apple Events too.
- Decide the AppleScript fallback deliberately when the player really is blocked: hide Spotify and accept the flash, or ask the user. Don't do it silently at every song.

## 5. F17 / F20: Now playing shows only the current song, "Nothing up next", and the last tracks hide under the player bar

**F17. Confidence: high for "Nothing up next"; medium for the "collapsed" look.**

- **"Nothing up next" ignores the songs left in the current item.** It is shown whenever `queue.upNext` (other queue items) is empty (`RIPdio/NowPlaying/UpNextList.swift:42-48`; `upNext` = items after the current one, `KS/Queue/QueueModel.swift:9`). Remaining album songs are never considered (compare `queue.upcoming`, `:262`, which the mini player uses).
- **There is no collapse or expand state in the code.** The current item's songs are listed only when `QueueDetails` has loaded them (`UpNextList.swift:110-116` → `RIPdio/NowPlaying/QueueDetails.swift:23-25`).
  - Until `allAlbumTracks` returns, only the playing song shows, through the `nowPlaying` fallback (`:113`).
  - A failed load is never retried for that item (`QueueDetails.swift:32-34, 55`).
  - The load starts only when the view appears (`UpNextList.swift:26`).
  - The "click the 18-songs pill expands it" effect is almost certainly the load finishing (or a List re-layout), not the click: `ItemRow` has no action.

**F20. Confidence: medium; confirm with the view debugger.**

- Now playing is an `.overlay` on the sidebar and content `HStack`, sized to end at the player bar (`MainWindow.swift:18-27`). Nothing is drawn over it from below, and `PlayerBar` is a fixed 92 pt with no offsets. So the List's bottom runs past its frame.
- **The hidden amount matches the fixed stack above the List.**
  - Hidden: tracks 16 to 18 at 3×40 pt, plus the trailing "Nothing up next" row (about 13 pt text + 18 pt top padding), about 150 to 155 pt.
  - Above the List: `.padding(.top, 50)` + the 40 pt playing line + the header (26 top + text + 8 + 1 + 6 bottom), about 147 pt.
  - So the List is most likely being laid out at the column's full height and pushed down by that stack, its last ~150 pt falling below the overlay where the player bar covers it.
- A weaker alternative: the macOS `List` (NSTableView) mis-sizes its content when mixed-height rows (58 pt item, 40 pt song, `defaultMinListRowHeight 1`) are inserted after it appeared, which is exactly when details arrive (the file notes List quirks with late rows, `UpNextList.swift:15-16`).

**Fix direction:**

- Base "Nothing up next" on `queue.upcoming(limit:1)` plus `upNext`. Show a loading placeholder (and retry) while details aren't settled.
- For F20, constrain the List to the remaining height (`.frame(maxHeight: .infinity)` on the List and on `UpNextList`'s column, with layout priority) and add a bottom content margin. If the view debugger shows the frame is right, reset List identity when details arrive (`.id(detailsFor)`).

## 6. F38: the mini player's Up Next shows 1 song instead of 5 (window about 107 pt)

**Root cause. Confidence: high.**

- 107 pt is exactly the one-line height: 64 + 1 + 1×34 + 8 (`KS/Storage/MiniPlayerLayout.swift:14-18`).
- `toggleFlip` sizes the window from the content computed **before** the current item's songs are loaded (`RIPdio/MiniPlayer/MiniPlayerView.swift:127-130`).
  - The details load is started only once `flipped` is true (`.task(id: flipped ? …)`, `:65-68`).
  - So `MiniUpNext.content` returns `.rows([])` (still loading, `MiniUpNextList.swift:66-68`), which `height(for:)` turns into 1 line (`:90`).
- When the names arrive, `backHeight` changes, but `.onChange` ignores it while `turning` is true (`MiniPlayerView.swift:70-73`). The load (about one request) lands during the resize and the 0.35 s turn.
- Nothing re-checks the height after the turn finishes (`:128-130` only sets `turning = false`). The window stays at 107 pt while 5 rows render inside it, clipped: one row plus an 8 pt sliver.

**Fix direction:** after the turn completes, resize to the current `MiniUpNext.height(for: content(for: model))`. Or await `queueDetails.load` before computing the grow height.

## 7. F26: New Releases duplicates and compilations

**Root cause. Confidence: high.**

- **Duplicates are dropped by Spotify ID only.** `seen.insert(a.id)` in `KS/Discovery/SpotifyNewReleases.swift:44,59`, and again across sections in `KS/Discovery/DiscoveryService.swift:243-247`.
- Spotify's `tag:new` returns separate IDs for explicit, clean and regional editions, and for deluxe and standard. The cache confirms it: `~/Library/Caches/RIPdio/spotify-new-releases.json` holds NITROUS ×3 (`7x7rZk8f…`, `6S8YuuAS…`, `0kufyRn6…`) and "FRESH (Deluxe)" plus "FRESH".
- **Compilations get through** because the only filter is `album_type == "album"` (`SpotifyNewReleases.swift:72-73`). Labels tag multi-artist collections as "album": "80 Pieces for Classical Piano" (10 composers) and "Tiny Harris Presents: A Harris Family Christmas" are both `album` in the cache.
- (The list is cached 24 h from Dec 8 08:33, so a fix shows after the cache expires or is cleared.)

**Fix direction:**

- Dedupe on normalized primary artist + title with edition suffixes stripped (the `TitleNormalizer` already used for ranking, which drops "(Deluxe…)"), keeping the first or most popular edition.
- Add a compilation heuristic: more than about 3 credited artists, "Various Artists", or titles with Presents, Christmas, Hits, Collection or "N Pieces for". Optionally check `album_group` from the artist endpoint where available.

## 8. F45: launching in the background shows no window

**Root cause. Confidence: medium.**

- At 1.5 s after launch, `checkSomethingShows` (`RIPdio/MiniPlayer/MiniPlayerMode.swift:33-38` → `RIPdio/App/AppModel.swift:533-552`) found:
  - no big window (`attachMainWindow` never ran),
  - no `openWindow` action (`mainViewAppeared` never ran, `:303-306`),
  - and not mini mode.
- So `MiniPlayerModeRules.launchRepair` returned `.menuFallback` (`KS/Storage/MiniPlayerModeRules.swift:51-57`).
- The fallback looks for a Window-menu item titled exactly "RIPdio" with an action (`AppModel.swift:370-380`) and found none. It logged the error and stopped, with no retry.
- The logs match this sequence ("nothing on screen after launch" then "no Window menu item", 06:28:53.697/.698).
- Why SwiftUI created no big window in 1.5 s is not established from code. Two competing causes:
  - (a) **Not activated.** A background launch (the tester's framing, `open -g`) left `Window("RIPdio", id: "main")` (`RIPdio/RIPdioApp.swift:16-21`) uncreated until activation. Nothing in the repair activates the app: `NSApp.activate` is called only in `requestMainWindow`, which needs an `openWindow` action. The second open activated it, and SwiftUI then made the window.
  - (b) **Window restoration.** The quit restored no open "main" window. The session used mini mode, and `prepareForQuit` re-adds the hidden big window only when quitting **in** mini mode (`AppModel.swift:525-530`). `miniPlayerOpen = 0` now, so the quit was in full mode. macOS restoration then depends on the window's restorable state and the system's "close windows when quitting" setting.
  - Either way, the Window-menu fallback can't recover: both scenes are titled "RIPdio", and the menu has no item when no window exists.

**Fix direction:** in the no-view case, `NSApp.activate()` and re-run the check on `didBecomeActive`, or treat "inactive and no window" as "wait for activation" instead of an error. Don't rely on the Window-menu title.

## 9. F30: clicking You FM does nothing (no message)

**Unresolved which path the test hit; ranked candidates below. Confidence: medium that one of the first two explains it.**

Nothing wraps the tile that could block taps: `DiscoveryPage` is a plain `ScrollView`/`VStack` (`RIPdio/Discovery/DiscoveryComponents.swift:6-36`) and `TileGrid` a plain `LazyVGrid` (`RIPdio/Components/AlbumTile.swift:92-100`). Plain `.onTapGesture` taps did work with the tester's tools: F16's elapsed/remaining toggle is `.onTapGesture` only (`PlayerBar.swift:86`).

**Path A (fits "nothing at all"): the click landed outside the tap area.**

- `StationTile` is not a `Button`. Only the art square has `.onTapGesture` (`RIPdio/Stations/StationsView.swift:59-77`). The "You FM" title and subtitle under it have none (`:78-87`), unlike `AlbumTile`, whose title also opens (`AlbumTile.swift:61`).
- A click on the label does nothing, so no "Building your station…" note appears (it shows the instant `startStation` runs: `RIPdio/App/AppModel+Stations.swift:57`, `StationsView.swift:18-20`).
- Related: the tile is `.accessibilityElement(children: .combine)` + `.isButton` with no `.accessibilityAction` (`:89-92`), so an accessibility press may also do nothing.

**Path B (if the art was clicked): it fails fast with a generic message the tester should have seen.**

- `liveStations` builds the station library from `LibraryStore` (`AppModel+Stations.swift:17-27`), which is empty (item 1).
- You FM has no seed artist, so `withSimilarity` has no artists to sample (`KS/Stations/StationBuilder.swift:126-134`), and `fromCatalog` uses `lib.tracks` = [] (`:316-324`). `nextBatch` throws `StationError.empty` (`:105`) within milliseconds.
- The UI then shows "Couldn't build this station." (`AppModel+Stations.swift:68-70`), which replaces the quota strip (actionError has priority, `MainWindow.swift:90-92`). It never says the library is blocked or empty.
- The "Building…" note flashes for a frame at most.

**Neither path logs anything:** `startStation` has no log line, so "no log line" is not evidence for either.

**Fix direction:**

- Make `StationTile` a `Button` (or add `.accessibilityAction`).
- When the library is empty or quota-blocked, say so ("You FM is built from your library; Spotify's limit blocks it until 8:33") or fall back to the ListenBrainz taste profile.
- Add a `notice` log line for station start and failure.

---

## Cross-cutting

- The single biggest lever is the **group fold** in `SpotifyQuota.group(of:)`. It turns one exhausted read endpoint (`recently-played`) into a block on every song start (item 4).
- The next is **cost per refresh**: the possible double refresh at launch, and the full playlist re-read at every refresh (item 1).
- After 08:33 today (it was 07:39 at writing), the first launch does the first-ever full library read, possibly twice. If the library is large, the allowance could trip again before the snapshot completes. The resume mark keeps what was read.
- A live per-endpoint map after one unblocked launch (Settings > Show all, or `defaults read`) would measure real per-launch cost. Library size is unknown here.

## Line refs pinned

- `signInToSpotify`: `RIPdio/App/AppModel+Setup.swift:120` (forget at `:126`).
- `SpotifyAccountSwitch.mustForget`: `KS/Spotify/SpotifyAuth.swift:193`.
- `QueueDetails`: `RIPdio/NowPlaying/QueueDetails.swift`.
- Quota wiring: `RIPdio/App/AppModel.swift:209` (`SpotifyAPI(…, quota: .persistent)`).
- The only callers of `library.reset()` / `disk.removeAll()` are `forgetAccount()` (`AppModel+Account.swift:103-120`), which is called from `signOut` (`:97`), the Client ID change (`AppModel+Setup.swift:100`) and `signInToSpotify` (`:126`).
- `TitleNormalizer` does strip "(Deluxe…)", remaster, expanded, anniversary and edition marks (checked).
