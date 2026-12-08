# Spotify Web API quota (Development Mode / Personal tier), as of Dec 2026

Research date 2026-12-08. Labels: CONFIRMED (Spotify primary source or tested on this Mac), REPORTED (community, linked), UNKNOWN.

Naming note. Spotify's current docs no longer say "Development Mode". The access-tiers page calls it the **Personal** tier (and the next level **Business**). Blog posts and the changelog still say "Development Mode". Same thing.

## Headline
- The quota is a hidden, unpublished daily-style budget shared across ALL your apps on one developer account. No number, no dashboard meter, no reset time is documented.
- For RIPdio the right design is: read now-playing and control playback through the Spotify Mac app's AppleScript (local, zero quota), and spend Web API calls only on library reads, cached hard, with a persisted "blocked until" timestamp.

## 1. What is counted
- CONFIRMED: Personal-tier quota is counted **per developer account**, across all Client IDs (was per app until 2026-07-23; account limit rose from 1 to 25 Client IDs). Sources: [Blog 2026-07-23](https://developer.spotify.com/blog/2026-07-23-web-api-quota-updates), [July 2026 changelog](https://developer.spotify.com/documentation/web-api/references/changes/july-2026), [Rate limits](https://developer.spotify.com/documentation/web-api/concepts/rate-limits).
- CONFIRMED: Endpoints are grouped into **buckets that share a limit; the groupings and limits are not published** and may change. Calls that fetch several catalog items by ID count one unit per item. ([Rate limits](https://developer.spotify.com/documentation/web-api/concepts/rate-limits))
- CONFIRMED: Not per user and not per endpoint as a published rule; quota is account-level. Business tier instead has rate limits incl. endpoint-specific limits ([Access tiers](https://developer.spotify.com/documentation/web-api/concepts/access-tiers)).
- UNKNOWN: whether player endpoints (/me/player, play, pause, next, currently-playing) count toward the quota or sit in their own bucket. Spotify staff never answered this; users asked in the [announcement thread](https://community.spotify.com/t5/Spotify-for-Developers/Web-API-quota-updates-for-Development-Mode/td-p/7508852) and got no reply.
- REPORTED (weak): a user in the [Persistent 429 thread](https://community.spotify.com/t5/Spotify-for-Developers/Persistent-429-Error-for-Personal-App-in-Development-Mode-Client/m-p/7443388/highlight/true) said track-info lookups hit 429 while play/stop calls kept working, which hints control calls are cheap or separate, but nobody has confirmed it.
- REPORTED: a user polling playback state every 3 s hit the limits and moved to 30 s when idle ([thread](https://community.spotify.com/t5/Spotify-for-Developers/Web-API-quota-updates-for-Development-Mode/m-p/7522228/highlight/true)); another said 30 s player-status polling led to QUOTA_EXCEEDED for users. So player polling does appear to burn something.
- UNKNOWN: whether search is its own bucket. Observed: /v1/search, /v1/me and artist lookups all ended in the same 429 for one app (same thread), suggesting they share a bucket. Unanswered by Spotify.
- CONFIRMED (Feb 2026 change): search `limit` max dropped from 50 to 10 (default 5), which multiplies calls per search. Bulk "get several" endpoints removed. Playlist `/tracks` renamed `/items`; non-owned playlists return metadata only. Player endpoints were NOT removed. ([Migration guide](https://developer.spotify.com/documentation/web-api/tutorials/february-2026-migration-guide))

## 2. Numbers and reset behavior
- UNKNOWN (official): no daily cap is published anywhere I could find.
- REPORTED: one app with 14-19 monthly users made ~1,400-1,900 /v1/search calls/day, then dropped to a few hundred /v1/me per day and got blocked; their own log said ~61,887 s (~17 h) cooldown, but they never captured the raw header ([thread](https://community.spotify.com/t5/Spotify-for-Developers/Web-API-quota-updates-for-Development-Mode/m-p/7555380/highlight/true)).
- REPORTED: a brand-new app got QUOTA_EXCEEDED on its **first** run, 3-5 calls, `GET /v1/me/playlists?limit=50`, `Retry-After` ~86,000 s (~24 h), 2026-12-04. Author concluded new apps get a very tight daily quota ([gianca2020/spotify-search#4](https://github.com/gianca2020/spotify-search/issues/4)). This is the closest match to RIPdio's situation.
- REPORTED: Retry-After 68,167 s (~19 h) for a personal analytics script reading track/artist metadata for ~40k tracks, no reply ([thread](https://community.spotify.com/t5/Spotify-for-Developers/Spotify-API-returning-extremely-high-Retry-After-value-68167/td-p/7502369)).
- REPORTED: Retry-After 20,335 s (~5.6 h) on search, 2026-10-19 ([Lucky PR #2897](https://github.com/LucasSantana-Dev/Lucky/pull/2897)).
- REPORTED: ncspot user in Dev Mode got an immediate 429 at launch; Retry-After "not relevant", stuck for hours, had to recreate app (app creation reportedly limited to once per 24 h) ([thread](https://community.spotify.com/t5/Spotify-for-Developers/Persistent-429-Error-for-Personal-App-in-Development-Mode-Client/m-p/7443388/highlight/true)).
- Reset behavior: UNKNOWN. Retry-After values vary 5.6 h to ~24 h, which fits a rolling or per-bucket window better than a fixed midnight reset, but that is inference. REPORTED (unverified) that continuing to call may push the block longer. Treat Retry-After as authoritative, persist it as an absolute timestamp, and make zero calls until then.
- CONFIRMED: quota 429 body has `"reason": "QUOTA_EXCEEDED"` plus `Retry-After`; a plain rate-limit 429 has no `reason` ([Rate limits](https://developer.spotify.com/documentation/web-api/concepts/rate-limits)). Spotify says: on quota errors stop sending requests to the affected endpoints, do not auto-retry, tell the user.

## 3. Rolling 30-second rate limit
- CONFIRMED: separate from quota. Computed from the calls your app makes in a rolling 30-second window; sudden bursts can trip it even at low overall volume; returns 429 with Retry-After, no `reason` field. Cap retries to 3-5, spread requests ([Rate limits](https://developer.spotify.com/documentation/web-api/concepts/rate-limits)).
- UNKNOWN: the threshold. REPORTED: one community test suggested ~180 requests/min before 429 (unofficial, pre-2026 thread: [link](https://community.spotify.com/t5/Spotify-for-Developers/Getting-rate-limited-with-Spotify-Web-API-despite-using/td-p/7034479)). Not relevant at RIPdio's volume; the daily quota is the real constraint.

## 4. Official guidance on reducing calls
- CONFIRMED: cache responses, request only needed data ([Rate limits](https://developer.spotify.com/documentation/web-api/concepts/rate-limits)).
- CONFIRMED: Spotify documents ETag / `If-None-Match` and 304 Not Modified for GET endpoints "that return an ETag", example is `GET /v1/playlists/{id}` ([API calls](https://developer.spotify.com/documentation/web-api/concepts/api-calls)).
- UNKNOWN: whether a 304 is free against the quota (undocumented), and whether /me/player or currently-playing return ETags. REPORTED: a community feature request asked for ETag on those endpoints (undated, outcome unknown); a separate report shows playlist tracks returning 304 ([link](https://community.spotify.com/t5/Spotify-for-Developers/Playlist-tracks-API-returns-304-Not-Modified-with-Content-Length/td-p/5193142)). Test live: check response headers of `GET /v1/me/player`.
- snapshot_id: the playlist object carries it and it changes when contents change, so fetching playlist metadata and comparing it lets you skip re-paging items. The api-calls page does not mention it, so the quota-saving claim is my inference, not a Spotify statement. Note metadata fetch still costs a call.
- UNKNOWN: any official recommended polling interval for player endpoints. None found.
- CONFIRMED: no webhook or WebSocket for player state in the Web API. A staff-less community post says "Spotify has no event-based API" for it ([thread](https://community.spotify.com/t5/Spotify-for-Developers/Web-API-quota-updates-for-Development-Mode/m-p/7522228/highlight/true)). The Web Playback SDK pushes `player_state_changed` events, but only for the browser device it creates, not for the Mac desktop app. RIPdio's device is the desktop app, so the SDK does not help (my reasoning; SDK reference is at developer.spotify.com/documentation/web-playback-sdk/reference).
- `/me/player/currently-playing` vs `/me/player`: no official statement on cost difference. UNKNOWN.

## 5. How other clients keep volume low
- REPORTED/CONFIRMED from docs: ncspot/spotify_player-style docs list `playback_refresh_duration_in_ms` default `0`, "refreshes only when a player event or command occurs", and `api_rate_limit_retries` default 2 with a global Retry-After store so later GETs wait it out; mutations never delayed ([config doc I fetched](https://raw.githubusercontent.com/aome510/spotify-player/master/docs/config.md); the page text mixed spotify_player and ncspot, so attribution is uncertain). These clients mostly get state from librespot (they ARE the playback device), not from Web API polling.
- CONFIRMED: [spotatui](https://docs.rs/crate/spotatui/0.38.0/source/src/infra/macos_media.rs) on macOS does not poll Spotify and does not use AppleScript or the distributed notification; it only exposes itself to macOS Now Playing.
- REPORTED: [abeljohn/spotify-now-playing](https://github.com/abeljohn/spotify-now-playing) "accesses the Spotify desktop app directly" and uses a public API only for album art, runs offline. Mechanism not stated on the README. NowSpot, Sleeve, Tuneful, NepTunes, Raycast: I could not confirm their mechanism or intervals from primary sources. UNKNOWN.
- REPORTED: older apps (a 2013 gist, npm `nowplaying`, tested to Monterey) observe the distributed notification `com.spotify.client.PlaybackStateChanged` ([gist](https://gist.github.com/kwylez/5337918), [npm](https://www.npmjs.com/package/nowplaying)).
- Not found: any 2026 report of a menu-bar player getting QUOTA_EXCEEDED; most such apps avoid the Web API.

### Tested on this Mac (Spotify 1.3.12.2781, running, 2026-12-08) - CONFIRMED
- The app ships `Spotify.sdef`. AppleScript dictionary exposes: `player state` (stopped/playing/paused), `player position` (read/write), `current track` with `name`, `artist`, `album`, `album artist`, `duration`, `id` (spotify:track:...), `spotify url`, `artwork url`, `track number`, `disc number`, `played count`; app properties `sound volume`, `shuffling`, `repeating`; commands `play`, `pause`, `playpause`, `next track`, `previous track`, `play track` (URI, optional context). A live `osascript` query returned state, position, name, artist and id correctly.
- Not in the dictionary: queue, devices, library, search. Those need the Web API.
- The string `com.spotify.client.PlaybackStateChanged` is still present in the app binary (so the notification likely still exists). I attached a Swift observer to DistributedNotificationCenter and did a no-op seek while paused: it captured nothing. So live firing is **UNVERIFIED**; it may only fire on play/pause/track change. Do not touch playback to test without the user. Safe design: subscribe to the notification as a wake-up hint, and fall back to AppleScript polling (cheap, local, no quota) every 1-2 s while playing as the source of truth.

## 6. Extended Quota / Business tier for hobbyists
- CONFIRMED: Personal tier = owner plus up to 5 other users, owner needs Premium, account-level quota. Business tier = all users; requires a **registered business**, business verification, and integration approval via the Developer Dashboard ([Access tiers](https://developer.spotify.com/documentation/web-api/concepts/access-tiers)).
- CONFIRMED: Feb 2026: Premium required, one Client ID (now 25), 5 users, for new apps from Feb 11 and existing from Mar 9 ([blog](https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security)). Dev Mode is "personal non-commercial projects by individual developers".
- CONFIRMED: extended access limited to "established, scalable, and impactful use cases" ([blog 2025-04-15](https://developer.spotify.com/blog/2025-04-15-updating-the-criteria-for-web-api-extended-access)).
- REPORTED: ~250k MAU and a registered company needed; staff never confirmed; no route for hobby apps; requests for a quota-increase form got no reply ([thread](https://community.spotify.com/t5/Spotify-for-Developers/Web-API-Limitations/td-p/7511737)).
- Conclusion: not available to a hobbyist in practice. Plan to live inside the Personal quota.

## Design implications for RIPdio
1. Playback state and transport: AppleScript only. Zero Web API calls.
2. Web API only for library reads (and anything the dictionary lacks: queue, search, devices). Cache on disk; use playlist snapshot_id, ETag/If-None-Match; page at human speed; search limit is now 10.
3. First-run risk: a fresh app can be blocked for ~24 h after a handful of calls (gianca2020 case). Do the initial library sync in small steps and persist state.
4. On any 429 with `reason: QUOTA_EXCEEDED`: stop all Web API calls, store absolute blocked-until from Retry-After (cap at 24 h, fall back sensibly if header missing), show a clear "library paused" state, keep playback control working via AppleScript.
5. Share one Spotify developer account budget across all your own apps; don't run other API hobby projects against the same account while syncing.
