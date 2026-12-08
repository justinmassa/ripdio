# RIPdio request budget: design

Date: 2026-12-08. Owner: Justin. Status: approach approved by the owner 2026-12-08; details for review.

## Intent

Spotify blocked RIPdio on 2026-12-08: every `/me/*` library endpoint answered 429 QUOTA_EXCEEDED
at about 10:58, after about 1,400 requests by midday. The quota is per developer account,
unpublished, and its buckets are unknown (research notes from 2026-12-08, kept in a session
scratchpad that will be cleared; the findings that matter are summarised here). RIPdio has to live inside it. A full day, 10 hours of listening plus normal
browsing, should cost under about 100 Web API requests.

Where today's requests go: the Connect engine polls `GET /me/player` about 20 times per song
(once a second while a play lands, then every 15 seconds at most), sends one play per song, and
the library reloads every page of Liked Songs, saved albums, followed artists and playlists at
launch and every 30 minutes on app activation. The heart asks Spotify once per song played.

## Goals

- Local playback costs zero Web API requests. RIPdio controls the Spotify Mac app directly with
  AppleScript (Apple Events): now playing, play, pause, next, previous, seek, volume, and "play
  this track URI". macOS asks once, "RIPdio wants to control Spotify".
- If the user says no to that prompt, RIPdio falls back to today's Connect (Web API) engine and
  works as it does now.
- The Web API player is used only when another device (phone, speaker) is playing (remote mode),
  and then sparingly.
- The library lives on disk between launches and syncs incrementally.
- Hearts come from the local library; Spotify is asked only about songs the library can't answer.
- Settings shows today's requests per endpoint. When Spotify blocks something, every feature that
  depends on it says so plainly, the heart included, and RIPdio sends nothing more to the blocked
  endpoints until Spotify's time is up.

## Non-goals

- No change to RIPdio's queue semantics: album-first queue, track-end detection, takeover
  detection when the user picks something in the Spotify app, remote mode, AutoPlay, stations.
- No change to discovery, stations or rAIdio request logic (they have their own caches). They get
  measured by the new per-endpoint counts; a later plan acts on the numbers if needed.
- No Spotify content goes to AI (Developer Policy, unchanged).
- No Business-tier application; not available to a hobby app.

## The request budget

Reference day: 10 hours of local listening, about 150 songs from about 15 albums, an hour paused;
library of about 2,000 liked songs, 400 saved albums, 150 followed artists, 50 playlists;
browsing 15 album pages, 5 playlists, 5 searches. "Before" is estimated from the code; the
observed 1,400 by midday fits it. Library sizes are assumptions; the new Settings counts replace
them with real numbers.

| Feature | Before (per day) | After (per day) | How |
|---|---|---|---|
| Player state polling | ~3,000 | 0 | AppleScript reads state locally every 1 s while playing |
| Play, pause, next, seek, volume | ~160 | 0 | AppleScript commands |
| Spotify device lookup (`/me/player/devices`) | ~5 | 0 | Not needed locally |
| Remote-device detection | (inside polling) | ~10 | Probe at launch, on activation when nothing plays locally (15 min apart), and once after an unexpected local pause |
| Library sync | ~1,100 (21 full reloads x ~52 pages) | ~13 | Disk cache; newest-first lists stop at the first known item; playlists by `snapshot_id`; artists daily; refresh on activation at most every 3 hours |
| Heart state for the playing song | ~150 | ~0 | Read from the local library |
| Heart toggles | ~5 | ~5 | Unchanged (one write each) |
| Blur album lookup (`/albums/{id}` for UPC) | ~15 | ~5 | UPC cached on disk by album ID |
| Album pages | ~60 | ~30 | Saved checks dropped for songs the library answers; album + tracks still fetched |
| Playlist pages and mosaic covers | ~30 | ~5 | Items cached by `snapshot_id`; mosaic uses the cache |
| Search | ~10 | ~10 | Unchanged |
| **Total (reference day)** | **~4,500** | **~80** | |

Not in the totals, reported separately:

- Discovery, stations, AutoPlay and rAIdio: unchanged and unmeasured (each station refill resolves
  songs through cached Spotify search); the new counts will show them.
- Remote mirroring: about 60 per hour while another device plays and a RIPdio window is in front;
  0 while RIPdio is in the background.
- A song or album removed in another app: the next sync sees the total change and reloads that
  one list (about 40 for 2,000 songs), at most once a day per list.
- First launch after this ships: one full library load (~55), then incremental.
- Fallback (user denied Apple Events): today's numbers for playback, the library savings still apply.

## Approaches considered

1. **AppleScript engine (chosen).** Spotify's own scripting dictionary (`Spotify.sdef`, tested
   live on Spotify 1.3.12) gives player state, position, the current track's ID, name, artist,
   album, duration and artwork URL, and the play/pause/next/previous/seek/volume/play-track
   commands. Local, free, fast enough to poll every second. Costs: one macOS permission prompt,
   a new entitlement, and no album ID or device list from Apple Events.
2. **Keep Connect, poll slower.** Polling every 30 s would still cost about 1,200 a day and would
   miss track ends by up to 30 s, breaking gapless album play. Rejected.
3. **Spotify's distributed notification (`com.spotify.client.PlaybackStateChanged`) only.**
   The name is still in the binary, but a live test caught nothing on a seek; it may only fire on
   play, pause and track change. Unverified, so it can't be the source of truth. Kept as an
   optional speed-up only (left to the builder, see below).

## Decisions

- **Engine shape.** A new `AppleScriptEngine` conforms to `PlaybackEngine`. A `SelectingEngine`
  wraps it and the existing `ConnectEngine`: local playback goes to AppleScript; `devices`,
  `transferHere`, `sendToActiveDevice` and `remoteState` go to Connect. A "not permitted" answer
  (Apple Events error -1743) switches it to Connect for the session. The coordinator still holds
  one `engine`.
- **No surprise launches.** Every Apple Event is sent only if Spotify is already running. Only
  `prepare`, `play` and `playContext` launch Spotify (hidden, as today). A state read with
  Spotify not running reports "nothing playing" without sending anything.
- **Off the main thread.** Apple Events run on one background serial queue with a 2 s timeout;
  the real runner lives in the app target, behind an injectable protocol so tests never send
  real Apple Events.
- **The permission prompt** appears at the first moment RIPdio needs Spotify (the first play or
  state read), not at launch. `NSAppleEventsUsageDescription` goes in `project.yml`'s `info`
  properties (XcodeGen regenerates Info.plist); hardened runtime is on, so a new
  `RIPdio.entitlements` carries `com.apple.security.automation.apple-events`.
- **Polling.** With the AppleScript engine, the coordinator reads local state every 1 s while
  playing and every 5 s otherwise. Spotify's Retry-After backoff no longer pauses local reads; it
  only holds back Web API calls.
- **Remote mode.** Nothing local shows a phone starting to play, so the coordinator probes
  `GET /me/player` on three triggers: launch, app activation while nothing plays locally (at most
  every 15 minutes), and once, 3 s after the local app pauses or stops without RIPdio asking
  (the usual sign the user moved playback). While remote, it polls every 60 s only while RIPdio
  is the active app. The design does not rely on whether Spotify's AppleScript mirrors a remote
  device; if it does, today's takeover logic treats that like a song picked in the Spotify app.
- **Now-playing details.** For songs RIPdio sent, the full `Track` comes from what RIPdio already
  knows (library, the current album's loaded tracks); otherwise from AppleScript (name, artist,
  album name, duration, artwork URL, no album ID). The blur keys on the artwork URL when there is
  no album ID, and the UPC lookup is cached on disk by album ID. No per-song Web API call.
- **Library on disk.** `~/Library/Application Support/RIPdio/library.json`, tagged with the
  Spotify user ID, deleted on sign-out. Liked Songs and saved albums sync newest-first and stop at
  the first item already known with the same `added_at`; if page one's `total` then disagrees with
  the local count, that list reloads in full (at most once a day). Playlists list pages through
  (1 to 2 requests) and items are cached per playlist by `snapshot_id`. Followed artists reload at
  most once a day. Activation refreshes at most every 3 hours (was 30 minutes).
- **Hearts.** Once Liked Songs and saved albums have synced completely, a song or album not in
  them counts as known-unsaved. `/me/library/contains` is asked only while a list is incomplete
  (first load, or a load stopped by an error), batched (40 per request) and remembered.
- **Counting and blocking.** `SpotifyQuota` counts today's requests per endpoint (IDs folded) and
  persists them. Because 2026-12-08 showed every `/me/*` library endpoint blocked together, a
  QUOTA_EXCEEDED on one endpoint blocks its whole group: "library" (every `/me/*` path except
  `/me/player*`), "player" (`/me/player*`), "search", and otherwise the endpoint alone. This
  replaces the per-endpoint guess in today's `SpotifyQuota` comment.
- **Plain messages.** A blocked feature shows "Spotify's daily limit for <feature> is used up until
  <time>. <what still works>." The heart shows that message in its tooltip and refuses the click
  with that message (today a failed check is silent and a failed toggle says "Try again").

## Left to the builder

- The exact AppleScript text and the delimiter for the one-shot state query. The dictionary says
  `duration` is in seconds; Spotify is widely reported to return milliseconds. Parse both and pin
  it with a fixture; the owner confirms on a real run.
- Whether to subscribe to `com.spotify.client.PlaybackStateChanged` as a wake-up that triggers an
  immediate local read. Optional; polling must stay correct without it.
- Whether ad-hoc signed Debug builds re-prompt for permission after each rebuild (likely, since
  macOS keys the grant to the code signature). If so, note it in the README's developer section.
- The Settings layout of the per-endpoint list (sorted by count, top entries plus "show all").
- Owner live check: pressing play in RIPdio while a phone is the active Spotify device. Connect
  targeted the Mac by ID; AppleScript `play track` may start on the phone instead. If it does,
  RIPdio transfers to the Mac first (one Web API call) when the last probe saw another device.

## How we'll measure

- Settings shows today's total and per-endpoint counts. On the first full day after this ships the
  owner reads the list at bedtime; success is a total under 100 with player endpoints near zero.
- `swift test` covers the engine (fake runner), the polling and probe policy, the incremental
  sync, and the quota groups; a test counts the fake API calls of a simulated day of local play
  and asserts zero player requests.
- If the day's total passes 100, the per-endpoint list names the culprit for a follow-up.
