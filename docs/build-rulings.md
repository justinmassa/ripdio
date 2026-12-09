# Decisions made during the build (2026-12-05 to 12-06)

Every call the build made on Justin's behalf, in order, with what it costs if wrong. Source: the build ledger.

- ## Rulings
- - Ruling: T2 defines `AIProviderKind` in `Sources/RIPdioKit/Storage/AIProviderKind.swift`; T15 consumes it — avoids forward ref — cost if wrong: one file move.
- - Ruling: T3 creates `Tests/RIPdioKitTests/Support/StubURLProtocol.swift`; T4 reuses/extends it — cost: none.
- - Ruling: T6 defines minimal `StationSeed`/`StationKind` in `Sources/RIPdioKit/Queue/StationSeed.swift` (fields per T14 Interfaces); T14 consumes — cost: none.
- - Ruling: T7 defines `enum SettingsDestination { spotifySetup, lastfm, ai }` and `PlayLog` (`Sources/RIPdioKit/Playback/PlayLog.swift`: `append(_ item: QueueItem, at: Date)`, `recent(limit:) -> [QueueItem]`, JSON at `~/Library/Application Support/RIPdio/playlog.json`, capped 500); T13 consumes — cost: small.
- - Ruling: T10 puts factories in `Sources/RIPdioKit/Queue/QueueItem+Factories.swift`.
- - Ruling: Spike (T5 step 5) and all manual checks needing Justin's Spotify/Last.fm/AI credentials are deferred to a single "Justin session" list below; ConnectEngine proceeds as default since engine is behind a protocol — cost if spike fails: add SoloistEngine, coordinator unchanged.
- - Ruling: T17 implemented up to the credential-dependent steps; signing/notarization verification deferred to Justin session.
- Task 5: Ruling: Computer-type fallback (plan-mandated) — spec says "the local Mac"; fallback used only after launch+10s wait finds no name match, and never for a device whose name contains "Web Player" — cost if wrong: a Mac with a renamed Spotify device takes 10s longer to start.
- Task 6: Ruling: queue repeat enum named QueueRepeatMode (off/item/track) because Spotify RepeatMode exists — later tasks use QueueRepeatMode — cost: none.
- Task 7: Ruling: track-end vs takeover decided by "was RIPdio's track at its end on the last poll" (near-end → advance; mid-track → suspend), applied to both foreign and in-item URIs — spec says never fight the user and never stall — cost if wrong: occasional misread on very short tracks.
- Task 7: Ruling: ticks serialized with actions + play-generation counter; ignore states still showing the previously sent URI until Spotify reports the new one or 5s grace passes.
- Task 9: Ruling: no credentials available in build sessions — add DEBUG-only launch arg `-RIPdioPreview` that wires a fake PlaybackEngine + sample queue (mesh-gradient art, placeholder titles clearly marked "Preview") so the shell can be screenshotted; real-playback screenshot comparison deferred to Justin session. Not a client deliverable; never ships in Release.
- Task 9: Ruling: sidebar icons OFF (Sidebar.showsIcons=false) — 2014 reference (com2014.jpg) has none and the target is the final design — cost: one constant.
- Task 9: Ruling: player-bar overlay 55% looks darker than com2014.jpg; tune to match the reference during T18 fidelity pass (spec value is a starting point) — cost: none now.
- Task 9: Ruling: single main window (no Cmd-N second window on the same player) — goes into review lens.
- Task 10: Ruling: Spotify attribution uses a text "Open in Spotify" link plus a SpotifyAttribution view with a logo slot; downloading Spotify's official logo asset needs Justin's explicit OK (file download) — deferred to Justin session.
- Task 10: Ruling (from help-page sweep): Favorites tabs 'Albums & Songs' / 'Artists' / 'Playlists'; sort 'Recently added' (default) / 'Name' / 'Artist'; 'Up next', 'Play later' wording. Sent to implementer mid-task. Open question to Justin: 2014 redesign removed individual playlists from the sidebar; spec lists them.
- Task 10: Ruling: Left/Right = prev/next track (spec 5.10); Up/Down pass through to focused lists/grids. Docs commit (16a + rAIdio rename) after T10 range.
- Task 10: Ruling: row play plays the parent album/playlist starting from that song (Rdio behavior; spec 5.10 intent) — add start index to QueueItem factories/QueueModel.
- Task 10: Ruling: accept the 7 task10-*.png screenshots (better coverage than one); fine.
- Task 11: Ruling: now playing covers full width under the toolbar incl. sidebar (both references are full width; spec 'content area' intent is under-toolbar) — cost: none. History not listed (spec silent).
- Task 12: Ruling: Apple has no public new-releases feed (verified 404s); New Releases = 'new from your artists' (Spotify artist albums, primary) + Apple most-played albums released in last 90 days as a secondary row labelled honestly (e.g. 'Popular new albums') — cost if wrong: less breadth than Rdio's New Releases; revisit with MusicBrainz date search later.
- Task 12a: Ruling: default Light forces .aqua even when macOS is Dark (prevents dark-control leak on white pages) — correct per 'Light default'. Ruling pending review: white-on-accent 2.8:1 in dark → needs a darker accent fill for text-on-accent surfaces.
- Task 12a: Ruling: implementer's dark chrome values accepted (owner saw dark screenshots; palette is his); tune in T18 if needed.
- Task 13+13a: Ruling: dispatched together (13a modifies 13's NewReleasesView/DiscoveryService); one review covers both. Base 36a8583.
- Task 13: Ruling (Out this week): query MusicBrainz *release* search with a closed date range [today-7d TO today] AND primarytype:album AND status:official, keep only full YYYY-MM-DD dates client-side, dedupe by release-group, page up to 5 pages (≈5s, once/day, cached); then rank as specced — cost if wrong: thin section, still never wrong data.
- Task 13: Ruling: invalid-key copy "Last.fm didn't accept your key. Check it in Settings." and button "Open Settings"→ sentence case "Open settings". Trending Everyone = top artists' top album accepted.
- Task 13: Ruling: Trending Everyone = Last.fm top artists' top album (accepted). Per-screen screenshots accepted instead of task13.png.
- Task 13: Ruling: replace "Out this week" source with Spotify search `tag:new` (albums from the last two weeks; paged at limit 10, up to 10 pages), ranked by Last.fm artist listeners when a key exists (else Spotify order); remove MusicBrainzNewReleases + its tests (dead code); keep the shared MusicBrainz throttle for BlurArtSource. Verify `tag:new` live in Justin session (added to list). Applied in fix round 2.
- Task 14: Ruling: fold minor #3 (AutoPlay excludes the just-ended item's URIs) into the fix round since the fix touches the same code.
- Task 15: Ruling: guard may allow the model's own earlier outputs and RIPdio's fixed prompt text (needed for refine) — accepted; model outputs originate from the model, not Spotify.
- Task 15: Ruling: compatible provider API key is optional (local servers) — implement in T16 settings/check; Kit provider must send no Authorization header when key empty.
- Task 15: Ruling: guard corpus must cover ALL Spotify-fetched names app-wide (record at SpotifyAPI decode level into a shared corpus), not just the loaded library — into fix round.
- Task 15: Ruling: fold minors 1-4 (cap picks, no double save, stuck Thinking, history commit-on-success) into the fix round — user-visible, same code.
- Task 15: Ruling: false-block risk accepted — guard matches whole words; user text, Last.fm results, model outputs and fixed prompt text are allowed, so common-word titles typed by the user pass.
- Task 16+16a: Ruling: dispatched together (both edit Settings). Include: appearance picker (12a), compatible key optional + http only for localhost/127.0.0.1 (T15 minor), wordmark on How RIPdio works/About. Base 2819c5f.
- Task 17: Ruling: fold minor 3 (backup key path outside repo) into fix round — key-safety.
- Task 18: Ruling: Step 2 (five live Review Focus scenarios) needs real Spotify → Justin session; T18 does Step 1 (fidelity vs references), the must-fix list (task-18-mustfix.md), Step 3. Base f1e0c82.
- Task 18: Ruling: player-bar/now-playing overlay becomes adaptive — 42% baseline (matches 2014) raised per album as needed so white text keeps ≥4.5:1 and icons ≥3:1 against the blurred art's average luminance (cap 65%). Applied in fix round.
- Task 18: Ruling: fold adaptive overlay + discovery.reset() on sign-out + chmod 700/600 in RELEASING.md into one follow-up round.
- Task 18: Ruling: overlay uses 90th-percentile luminance (Option A) — brightest 10% patches may dip below 4.5:1; note the limit in docs/qa/checklist.md — cost if wrong: occasional faint title on very bright covers. Ruling wording corrected: blending is in sRGB space (matches display), not linear light.
- Task 18: Ruling: sign-out deleting the whole new-releases cache (incl. generic sections) accepted — costs a refetch only.
- Task 18: Ruling (into final fix wave): sign-out also clears on-disk queue.json and playlog.json (previous account's listening) and verifies accountKeys match DiscoveryModel's real cache keys.
- Final review: Ruling: one fix wave = I1-I7 + T7 end-of-track stall + T3 sign-out cancels in-flight refresh + sign-out clears queue/playlog + accountKeys verification + Last.fm requests use a no-cache (ephemeral) session + checklist additions (owner gaps, overlay 90th-percentile limit). Base e5a9609.
- Parked — M1 queue history cap — Ruling: real, deferred to first post-session fix round; history grows slowly (one entry per item played) — cost if wrong: queue.json grows over months.
- Parked — N1 volume slider in remote mode changes the Mac's volume / may relaunch Spotify — Ruling: real, first item of the post-session fix round; cost: confusing volume while playing on the phone.
- Parked — N2 rate-limited pause/resume/seek says "trying again" but doesn't retry — Ruling: real, copy or retry fix in post-session round.
- Parked — N3 generic "Couldn't reach Spotify" for Last.fm/Apple failures — Ruling: deferred; cost: misleading message on non-Spotify outages.
- Parked — N4 newer-version file overwrite if backup copy fails — Ruling: deferred (disk error edge).
- Parked — N5 play-log notice masked by queue notice at launch — Ruling: deferred (cosmetic).
- Parked — N6 in-flight request at sign-out can partly undo reset — Ruling: deferred (narrow race).

## 2026-12-06: ListenBrainz

Owner approved replacing Last.fm (Pro required from 2026-12-01, terms ban AI use) with ListenBrainz and adding AI-driven Recommendations. Defaults taken from the plan's open questions:

1. Home's Recommendations row never calls the AI. It shows the cached batch, or "See recommendations" with a link to the page when none exists.
2. The AI's one-line reason shows only as a hover tooltip on the album tile, so the 2014 grid is unchanged.
3. "Describe your taste" text also goes to rAIdio, as the user's own words.
4. Trending always opens on Everyone, since it no longer needs a key.
5. AI recommendations leave out only albums you've saved. New albums by artists you follow are allowed.
6. If the AI request fails, show the error with "Open settings" and "Try again". No quiet fallback to ListenBrainz's recommendations.
7. The User-Agent repository URL is `https://github.com/ripdio` until the repo is published.
8. Browse uses a fixed list of 30 MusicBrainz genre names in code (`BrowseGenres.all`). Why MusicBrainz: its genres are curated and CC0, ListenBrainz has no per-tag album charts, and release-group popularity gives a real ranking.
9. A recommendations batch is reused for 24 hours, then the next visit starts a fresh one. Past suggestions (up to 500) are still excluded.

Other rulings:
- Stations: top songs for an artist come from ListenBrainz when a token exists. Without one, stations fall back to Spotify's catalog top tracks, so users without ListenBrainz still get working stations.
- Sign-out deletes `taste-profile.json` and `recommendations-feed.json`, because they are per-account listening data.
- Documentation states plainly that Spotify is the only required setup, and what works without ListenBrainz (see README).


## 2026-12-08: platforms

Owner decision: RIPdio targets Mac and iPhone only. The core stays in Swift (RIPdioKit runs on iOS as-is); no Rust/UniFFI rewrite. An iPhone version reuses RIPdioKit with new screens and Spotify's iOS playback toolkit (iOS can't remote-control a hidden Spotify app). Android/Windows are out of scope.

## 2026-12-08: request budget

Owner ruling: an AppleScript engine that controls the Spotify Mac app replaces Connect for local playback, so playing music on this Mac no longer spends Web API requests. Connect stays for remote-device mode and as the fallback when macOS Automation permission is denied. The library is kept on disk and synced incrementally. Spec: `docs/superpowers/specs/2026-12-08-request-budget-design.md`.

Owner ruling, same day: watching other devices is an edge case not worth its requests or its moving parts. With the AppleScript engine RIPdio no longer probes `GET /me/player` (no launch, activation, unexpected-stop or remote-tick probes) and Play no longer transfers first. One manual way back stays: Controls > Move Spotify to This Mac (a Connect transfer, on the click only). The Connect fallback engine is unchanged.

Owner requirement, same day: a song change must never bring Spotify's window up. Spotify's AppleScript `play track` activates the app (Spotify bug since 1.2.31; hiding it afterwards still flashed). Songs and playlists now start with a Web API play on this Mac's Spotify (one request each, player group, plus a device lookup when the ID is stale); AppleScript still reads state and sends pause, resume, seek, next and shuffle. If the Web API play fails, that play goes over AppleScript (with the flash); if this Mac's Spotify can't be found over Connect, AppleScript starts songs for the session.

## 2026-12-08: playback review fixes (batch A)

- C1 (album stopped after a song): "at the end of the song" is the last read position plus the wall-clock time since that read (only while it was playing), with a 3 s margin, so a late read still advances. RIPdio holds a `.userInitiated` process activity while it drives its queue on this Mac (`PlaybackActivity`), so macOS doesn't nap the once-a-second read; it ends on pause, takeover, queue end, stop and sign-out.
- I2 (Spotify's repeat looped one song): RIPdio owns repeat for its songs. The AppleScript song play sets `repeating` to false (inside a `try`) before `play track`; a Web API song start first sends the same setting over AppleScript (one Apple Event, no extra request, so still one request per song). Whole playlists Spotify plays (`playContext`) keep the user's repeat. Fallback: the sent song going back to its start at its end counts as the end.
- I1 and I3 (a play that never lands; ads): a song is skipped as unplayable only when Spotify moved to some other song (or reported a real error). If Spotify stayed stopped or on the song it had, the play fails once with "Spotify isn't ready. Open Spotify and make sure you're signed in." and nothing skips (the AppleScript play checks what showed before the send; a Web API start is judged when its 5 s grace window ends, and the error clears if the song shows up late). While a `spotify:ad:` URI plays nothing is sent, skipped or suspended; when the ad ends the sent song plays again if the ad swallowed it, else the queue moves on. Cost if wrong: a song Spotify silently refuses while staying on the old one now stops the queue with "isn't ready" instead of being skipped.
- I4 (quitting left music playing): on quit RIPdio pauses Spotify when it sent the song that is playing (its queue playing on this Mac, not suspended, not a whole playlist Spotify chose). The pause waits at most 1 s and never launches Spotify (AppleScript sends nothing to a closed Spotify; over Connect it goes to the active device).

## 2026-12-08: review fixes (batch B)

- I5 (nothing said RIPdio stopped following its queue): while the user's own pick in Spotify has RIPdio mirroring Spotify (`isFollowingSpotify`; never for a whole playlist RIPdio started), the main window shows a bar in the remote bar's style above the player bar: "Spotify is playing something else" with "Back to my queue", which plays the interrupted queue song again from where it was (the Play/Next path: `userActed`, then `playCurrent`). Next still works too. The mini player is unchanged: its fixed 64 pt strip has no room for a bar.
- Library 3 (a large library restarted its load from the top): a whole read of Liked Songs or saved albums that fails partway keeps the pages it read and records where it stopped (`wholeReadResume`, on disk). The next whole read of that list checks the top as usual, then carries on from that offset, moved down by whatever was added meanwhile, but only when Spotify's count grew by exactly that much; any other change (a song removed meanwhile) makes it read from the top, since a stale row would hide the gap. A repeated song is kept once. The once-a-day rule for repeat failures is unchanged; each retry now costs only the pages still missing. A reload of a list that was already complete still reads from the top (its rows aren't that read's pages). Cost if wrong: a list edited elsewhere while its read was stopped costs a whole read again, as before.
- App-ui 1 (ListenBrainz step was a dead end): Check passes for a known ListenBrainz user with no listens yet (a new account, which the step's own instructions create); a token is still checked against the username. The step says a new account starts empty. The Done screen says "Saved, not checked" (not "Skipped") when Skip follows a Check that saved a username.
- App-ui 4 (OpenAI and Gemini had no default model; one model setting for all): blank model fields use a default, `gpt-5-mini` for OpenAI and `gemini-flash-latest` (Google's alias for its newest Flash) for Gemini; a compatible server still needs a typed name, with an example in the placeholder. The model is kept per provider (`aiModel.<provider>` in UserDefaults); the old single value moves once to the provider chosen when it was saved. Cost if wrong: a default retired by its provider fails Check with "couldn't find that model" until the user types one (the names weren't checked against live provider lists).
- Library 2 (an app owner without Premium was told to fix User Management): any 403 that mentions Premium is a Premium problem; one that also mentions the owner is `appOwnerPremiumRequired`, which says Premium is needed on the account that owns the developer app. The plain 403 copy now names both fixes (User Management, and the owner's Premium), since Spotify's exact owner wording is unconfirmed.
- Library 1 / app-ui 7 (signing in again as another account mixed two libraries): the authorize URL sends `show_dialog=true`, so Spotify always shows its consent page and "Not you?". After a sign-in, `/me`'s ID is compared with the account RIPdio held; a different account, or an unknown one (`/me` failed) after a previous account, runs `forgetAccount` (library, queue, play log, discovery caches, taste profile) before anything loads (`SpotifyAccountSwitch`). Cost if wrong: re-signing in as the same account while `/me` fails forgets that account's cached library and queue, which the next sync rebuilds.
- App-ui 3 (the toolbar still read "Spotify" after Sign out): the app keeps `isSignedIn` (a stored sign-in), false on Sign out and a Client ID change, true after a sign-in. Signed out, the name reads "Not signed in", Sign out is disabled, and coming forward no longer runs a library refresh that could only fail.
- App-ui 2 (rAIdio and AI Recommendations spent an AI call while signed out): both check the sign-in before any AI request (`RAIdioAgent` and `RecommendationFeed` take `spotifySignedIn`; the app passes "a refresh token is stored"). Signed out, rAIdio's page shows "Sign in to Spotify first" with a button to Settings, and Recommendations shows the sign-in strip ("Sign in to Spotify again.", Open Spotify setup). No AI request is sent.

## 2026-12-09: screen-test fixes (batch C)

- F85 (an artist station played the listener's favorites): an artist station and AutoPlay draw only from the seed artist and its ListenBrainz similar artists. The slider mixes "known" (the seed plus the similar artists the library holds) against "similar" (the seed's other similar artists); the listener's unrelated favorites never join. You FM is unchanged (library artists mixed with artists like them). Cost if wrong: an artist with no similar artists and no songs Spotify can find now says it can't build the station, where it used to fill with library songs.
- F30/F78 (You FM did nothing): the station tile is one button, art, title and subtitle together, so a click on its title or an accessibility press starts it (before, only the art took a click and the accessibility "button" had no action; nothing ran, so nothing showed or logged). You FM checks the library first and says why it can't start: Spotify's daily limit for the library (with the time), still loading, the library's own load error, or an empty library. A build that fails says the precise cause (limit, sign-in, connection) or "Couldn't find songs for ..."; every start, success and failure is logged (`stations` category). Unverified on screen: the click was not retried in the running app.
- F73/F24 (artist page discography empty): every `/artists/{id}/albums` request asked for 50 a page, and Spotify's reference caps this endpoint at 10 in Development Mode, so each one was refused and the failure was swallowed (`try?`); `artist-albums.json` was never written, so no failure was cached either. Requests now ask for 10. The artist page reads Albums (up to 3 pages), Singles & EPs (2) and Appears on (1): at most six requests a visit, nothing cached. While the endpoint is blocked it asks nothing and says "Spotify's daily limit for artist pages is used up until <time>"; any other failure says "Couldn't load this artist's albums"; an artist with nothing says so. New Releases: while that endpoint is blocked and some artists were never read, "New from your artists" counts as partial, so the day cache doesn't keep it empty (F76). Cost if wrong: a big discography shows only its first 30 albums.
