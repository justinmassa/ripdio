# RIPdio on-screen test findings (2026-12-09)

Context: installed build = all 8 review fixes (19016f8 + README). Spotify library quota blocked until 8:33 AM at test start (06:21).
Spotify app itself cannot be watched (blocked for computer use); judged from RIPdio's screen only.

## Findings (ID, severity, what I saw, expected)

- F01 [state] Banner: "Spotify's daily limit for your library is used up until 8:33 AM. Playing music still works." Library quota already exhausted overnight. Expected budget ~70-100/day; need to learn what spent it (Settings > Requests).
- F02 [visual] Home: the quota banner overlaps the page title; "Home" is cut off at the top.
- F03 [visual] Player bar background is flat dark grey, not blurred album art (2 Chainz "Kenmore" loaded). Check whether blur source missing or broken.
- F04 [data] Home > Keep listening: "Metta World Peace" tile has no artist line.
- F05 [BUG, high] Resume restarts the song. Song was paused at 0:45 (left over from yesterday); pressing Play sent `play track ... start=0` and the song began again from 0:00. Expected: resume at 0:45 (PB-13: "Resumes where it was").
- F06 [BUG, high] Spotify's player quota is used up (Settings: "remote playback on other devices" blocked until 8:32 AM), so song starts fall back to AppleScript `play track`, the path that raises Spotify's window (Spotify bug). Log: "Web API play failed (rateLimited(retryAfter: 7860, quotaExceeded: true)); playing over AppleScript". So on any day the player quota runs out, the Spotify window flash (Justin's deal-breaker) comes back, mitigated only by keepInBackground hide. Couldn't see Spotify itself (blocked for computer use); Claude stayed frontmost.
- F07 [BUG, med] Settings counter reads "Requests to Spotify today: 0" while four groups are blocked. The blocks were earned yesterday; a 0 next to "used up" is confusing. Also block lines show raw endpoint paths ("/artists/{id}/albums", "/me") instead of plain names (spec RB "Plain messages").
- F08 [question] Quota burned overnight: library, /me, artist albums and player all exhausted by 06:21 with "next whole read tomorrow" in the log. Need the per-endpoint history to see what spent it (no "Show all" list since today's count is 0).
- F09 [visual] Banner overlaps every page's title (Home, Settings) instead of pushing content down.
- F10 [visual, minor] Settings > rAIdio: large empty gap between Provider picker and key field.
- F11 [visual] Sidebar "Playlists" shows no playlists under it (no Mine/Others groups). Possibly because the library is blocked; check after 8:33.
- F12 [BUG, high] Yesterday (Dec 8) RIPdio made 1,463 Spotify requests (defaults spotifyRequestCount), ~15x the ~100/day design target. Several app restarts from installs happened yesterday, but that alone shouldn't cost this. Needs a real investigation of where requests go.
- F13 [BUG, med] Per-endpoint request breakdown is broken: spotifyRequestCounts holds only "/albums/{id}"=3 and "/albums/{id}/tracks"=13 (16 total) against a total of 1,463, so "Show all" can't explain the spend.
- F14 [BUG, high] The Web API song-start fix (7e264b2, "Spotify's window never comes forward") was already falling back to AppleScript by ~4 PM yesterday: every start in the log since then says "Web API play failed (rateLimited ... quotaExceeded: true)". So in practice the no-flash path has barely run; the flash protection rests on the hide-after-activate fallback Justin rejected.
- F15 [gap] The app logs no line per Spotify request, so there's no way to see after the fact what spent 1,463 requests. Only the per-endpoint map (broken, F13) would show it.
- F16 [ok] Player bar: Pause, Play (same-session resume keeps position: "resumeOrReplay at 61995"), Next, elapsed/remaining toggle all work.
- F17 [BUG, high] Now playing UP NEXT for an album item ("Playaz Only Live Once", pill "18 songs") lists only the current song, then "Nothing up next". Expected (Rdio, D 5.9): the album's tracks numbered, current one marked, the rest still to come. Next did move within the album, so the queue knows the songs; the list doesn't show them.
- F18 [visual, med] Now playing is see-through at the edges: the quota banner text and the sidebar items ghost through the blurred background (top strip and left side). Expected: an opaque blurred-art backdrop covering the page.
- F19 [visual] Now playing background is a plain grey gradient for this black-and-white cover; can't tell yet whether the blur is working. Recheck with a colorful album (see F03).
- F17 (revised) [BUG, med] Now playing opens with the album row collapsed: only the current song shows, then "Nothing up next", although 3 songs remain in the album. Clicking the "18 songs" pill expands the full numbered list with the current song marked (speaker icon), which is right. Expected per Rdio: the current item's tracks shown expanded; "Nothing up next" is wrong while the album still has songs.
- F20 [BUG, med] Now playing list can't reach the album's last songs: scrolled to the bottom, it ends at track 15 "Versace Robe"; tracks 16-18 sit under the player bar.
- F18 (update) The ghosting of the banner and sidebar was visible on first open only; on later screenshots the backdrop was opaque. Possibly a fade-in frame.
- F03 (revised) Player bar does take color from the art: the Pelican album gave a blue-purple wash. It looks like the smooth color-mesh fallback rather than a blurred photo; the 2 Chainz cover (black and white) gave plain grey. Acceptable; check a mainstream album later for real blur.
- F21 [ok] Album page: Play starts track 1, the playing row turns blue with a play circle; header, buttons row, 68pt rows, hairlines, "8 songs (51:16)", Spotify logo + Open in Spotify all present.
- F22 [visual] Album and artist page headers sit under the quota banner: the cover's top and the title are clipped (same cause as F09).
- F23 [ok] Search as you type: blue "Search for 'radiohead'" first row, then artists, albums, songs with art. Matches Rdio.
- F24 [BUG, med] Artist page (Radiohead) shows header and "Play station" but an empty discography with no message, because artist albums are blocked by the quota. Expected: say why it's empty ("Spotify's daily limit ... until 8:33") rather than a blank page.
- F25 [data] Trending > Everyone is almost all K-pop (BTS, Agust D, Jung Kook, Jin, Code Kunst, BTS). It reflects ListenBrainz's listener base, not a general chart; doesn't feel like Rdio's Trending. Trending > You works (Taker, Budos Band, Pelican, Black Sabbath...).
- F26 [BUG, med] New Releases > Out this week has duplicates: "NITROUS" by Don Toliver appears three times in a row; "FRESH (Deluxe)" and "FRESH" by Lil Baby both shown. Also includes "80 Pieces for Classical Piano" and a Christmas compilation, though the ruling says albums only, no compilations.
- F27 [gap] New Releases shows no "New from your artists" section at the top (likely empty because artist albums are blocked; no message says so).
- F28 [ok] Recommendations shows a cached AI batch ("Picked by your AI from your ListenBrainz listening"): GZA, Raekwon, Jay-Z, Gang Starr, Tribe, Madvillain. No new AI call on open.
- F29 [ok / fidelity] Browse: 30 genre tiles as plain bordered text boxes. Shoegaze opened in ~10 s with a real album grid (DIIV, Pains of Being Pure at Heart, Ride, Whirr...). Rdio's Browse used picture tiles; plain text boxes feel less like Rdio.
- F30 [BUG, high] Stations > You FM: clicking the tile does nothing. No "Building your station...", no error, no log line, playback unchanged (waited 25 s). Probably because the library (favorites) is blocked, but the user gets silence.
- F31 [visual] Stations: You FM tile is a grey placeholder with a generic icon; no "Recent stations" row (artist station never started yet, so maybe expected).
- F32 [BUG, critical] The on-disk library copy is EMPTY: library/snapshot.json has 0 albums, 0 tracks, 0 artists, 0 playlists, wholeReadFailed=2 (written 06:21 today). So Favorites says "Heart an album or song and it shows up here." to a user with a big library, the sidebar has no playlists (F11), and You FM can't start (F30). The "library kept on disk, ~0 requests on later launches" design isn't holding: something wiped or never kept the copy, and each relaunch has to re-read everything.
  Likely link to F12 (1,463 requests yesterday): repeated full library re-reads after each install/relaunch would burn the library quota. Batch B item 8a also forgets the cached library when the profile lookup (/me) fails, and /me is currently blocked; worth checking first.
- F33 [BUG, med] Favorites' empty-state text is wrong when the library simply couldn't load: it tells the user to heart things instead of saying Spotify's limit blocked the load.
- F34 [BUG, med] Playlists page says "No playlists yet." (same empty-library cause as F32). Its "Playlists" title also sits centered at the top rather than left-aligned like other pages.
- F35 [ok, slow] rAIdio: "rainy Sunday jazz, nothing too sleepy" made "Rainy Sunday Jazz Drive", 25 songs, in Rdio track-list style with Play all, playlist name field, Save to Spotify, and a refine field. It took about 80 seconds with only a spinner and "Thinking...", no progress. Picks are canonical (Moanin', The Sidewinder, Song for My Father, So What, Moment's Notice). Didn't press Save to Spotify (would create a real playlist) or Refine (another paid call).
- F36 [observation] Song-to-song transition inside an album: at the end of track 1, Spotify itself moved on to a different song (59Tolr...) before RIPdio sent track 2 ("different track ... atEnd=true"). RIPdio then sent track 2 over AppleScript. So the listener may hear a blip of Spotify's own pick, and each transition today goes through the window-raising AppleScript path (F06).
- F37 [ok] Mini player: Window > Mini Player gives a 460x64 strip at top right with prev/pause/next, cover, title, artist, progress, heart, "Back to full app". Album colors carry over. The cover flip animates (the whole strip turns).
- F38 [BUG, med] Mini player Up Next shows only ONE song ("Indelible") plus an 8pt sliver of a second row; the window grows only to ~107pt tall. The design says the next 5 songs; this album has 5 still to come.
- F39 [text, med] How RIPdio works > Spotify's limits says "Listening itself doesn't count." That's out of date since song starts went over the Web API (1 request each, README now says so). Should match the README.
- F40 [ok] Dark theme switches instantly; Dracula-style dark page, blue accent, player bar unchanged. Modern look gives a glass toolbar (rounded search/name controls). Both look right.
- F41 [observation] Home's Trending row follows whatever side the Trending page was last on (it showed Everyone/K-pop first, then You after I toggled). Probably fine; flagging in case Home should always show one side.
- F42 [gap] Home has no "New from your artists" row (design 5.2), silently, while artist albums are blocked. The 2 Chainz album I played isn't in Keep listening (it was a resume of yesterday's song, so maybe it doesn't count as a new play).
- F43 [visual, minor] Light mode switches: "on" (AutoPlay) and "off" (Modern look) are both plain grey; only the knob position differs. Could be macOS's look for a background window, but an Rdio-blue "on" would read better.
- F44 [ok] Quit pauses the song RIPdio started ("quit: pausing spotify:track:..."); after relaunch the bar showed it paused at 1:41.
- F05 (confirmed) After relaunch, Play restarted that song from 0:00 ("play: ... start=0") instead of resuming at 1:41. Reproduced twice.
- F45 [BUG, med] Relaunching RIPdio in the background showed no window at all (log: "nothing on screen after launch", "no Window menu item for the big window"); a second open brought the window. May only bite background/login launches, but the app logged it as an error.
- F46 [BUG, high, cost] Every launch retries the whole-library read ("tracks whole read failed again; next whole read tomorrow" at each start). With the on-disk copy empty (F32), each launch on an unblocked day starts a full library read; several installs/relaunches a day would multiply that, which fits F12.
- F47 [ok] Heart while blocked: clicking it is refused with a clear banner "Spotify's daily limit for Liked Songs is used up until 8:33 AM." Nothing written.

## Not tested (and why)
- Anything that needs the library (Favorites tabs/filter/sort, playlists, drag to playlists, playlist editing, hearts that save): library quota blocked until 8:33 AM and the local copy is empty (F32). Re-test after 8:33.
- Spotify app itself: blocked for computer use, so the window flash (F06) was judged from logs only.
- Hover states (tile play button, "+" menu, row hearts), drag and drop, right-click menus, the name menu: the background tools can't hover, drag or open pop-up menus.
- Setup wizard, sign out, Client ID change, account switching: destructive to your current setup.
- Save rAIdio to Spotify, Refine, More recommendations: write to your account or cost AI money; one rAIdio run was done.
- Keyboard shortcuts (Space, [ ], Cmd-U/F): menu equivalents worked; key presses not sent.
- Phone/remote playback, Reduce Motion, VoiceOver, macOS 14/15, Intel.

## Second pass (07:28, block still on until 8:33)
- F48 [ok] With a podcast playing from the Spotify app, RIPdio shows the strip "Spotify is playing something else" with a blue BACK TO MY QUEUE button (batch B item 5 works). The bar shows the episode title and the 87:43 length correctly.
- F49 [observation] Today's per-endpoint counts add up (60 total = 54 search + 4 album tracks + 1 album + 1 artist), so the F13 mismatch may only appear across relaunches. Being traced in code.
- F50 [visual] The "Spotify is playing something else" strip has a grey speaker-ish icon; the strip covers the bottom of the page content (tile titles hidden behind it).
- F51 [ok] Search > Return opens a full results page: Artists grid, Albums grid, Songs list with art and "Artist - Album". Matches Rdio's results page.
- F52 [cost, minor] Back then Forward to the search page shows "Searching..." again: going back and forth re-runs the search (another Spotify request) instead of keeping the results.
- F53 [ok] BACK TO MY QUEUE resumed the queue's song at the spot it was interrupted ("start=18027"), ~3 s to land.
- F54 [ok / fidelity] A song row plays on double-click (plays the album from that song); single click does nothing visible. Rdio played on double-click too, so fine; there is no selection highlight on single click though.
- F55 [observation, important] Playing anything from RIPdio takes over the user's single Spotify session, so it stopped Justin's phone listening (Spotify plays one device at a time). Expected Spotify behavior, but worth a line in the README for testers.
- F56 [ok] rAIdio refuses a prompt with a Spotify link: "rAIdio never sends Spotify links or data to your AI provider. Describe the music in your own words." No AI call.
- F57 [gap] The rAIdio playlist made earlier ("Rainy Sunday Jazz Drive") is gone after relaunch; the panel starts empty. Unless saved to Spotify, a paid result is lost on quit.
- F58 [BUG, med] File > Close (Cmd-W) quit RIPdio entirely (process 34544 gone; reopening started a new process 40607 and a fresh whole-library read attempt). The QA checklist says closing the window keeps the app running and the music playing, with the Dock icon bringing it back. Possibly only when the window is closed from the background, but it happened.
- F59 [text, minor] Settings > Spotify Check while blocked says "Spotify's daily limit for your developer account is used up. It comes back at 8:33 AM. Try again in a minute" — the two halves contradict each other.
- F60 [ok] Settings now lists today's requests by endpoint (66: /search 57, /albums/{id}/tracks 6, /albums/{id} 2, /artists/{id} 1). Still raw paths in code font, not plain names (F07). Most of today's spend is search from my Browse genre and rAIdio tests.
- F61 [ok] ListenBrainz Check: "ListenBrainz is connected" (green).
- F62 [ok] While Justin's phone plays a podcast, RIPdio's bar mirrors it (title and 87:43 length) without trying to take over.
- F63 [ok] Setup wizard: Welcome screen (tagline, what you need, "Your keys stay in your Mac's Keychain"), Step 1 of 3 with numbered steps, copy button for the redirect URI, saved Client ID, "Signed in as testuser".
- F64 [BUG, med] Re-running setup while Spotify is blocked is a dead end: Step 1's Continue stays disabled ("Check passes before you continue") and Check can't pass until the block lifts, though the user is already signed in. Also the last line ("...opened once and signed in.") is cut off by the footer.
- (Left the wizard open at Step 1 when the Mac locked; nothing was changed.)

## Third pass (09:00, block lifted)
- F66 [stale UI] At 9:00 (block lifted at 8:33) the banner still said "used up until 8:33 AM" until RIPdio was relaunched. Nothing rechecks or clears it when the time passes, and the library didn't reload on its own either.
- F67 [ok] Setup wizard end to end (Run setup again): Step 1 Check "Spotify is ready", Step 2 ListenBrainz Check, Step 3 rAIdio Check "rAIdio is ready" (one tiny AI call), Done screen lists Spotify/ListenBrainz/rAIdio "Connected". Finishing it did NOT reload the library; only a relaunch did.
- F68 [ok, cost] After relaunch the library loaded in ~20 s: 4,183 songs, 450 albums, 96 playlists, 83 artists, for 100 requests (73 -> 173). Within the design's ~55-100 first-read estimate. Banner gone; page titles no longer clipped (F02/F09 only happen with the banner).
- F69 [ok] Sidebar now shows playlists under "Mine" (collapsible). Home > Keep listening now includes Playaz Only Live Once.
- F70 [ok] Favorites: grid of saved albums (art fills in a second after grey placeholders), filter ("sabbath" -> 4 Black Sabbath albums plus songs), list view with song counts, hearts and "+" buttons.
- F71 [BUG, minor] Favorites Artists and Playlists tabs with a filter that matches nothing say "Follow an artist on Spotify and they show up here." / "No playlists yet." instead of "Nothing matches 'sabbath'". The filter carries over between tabs.
- F72 [ok] Playlists page: grid of 96 playlists, 2x2 mosaic covers for ones without art. Own playlist "summer party 2025": 373 songs, hearts on liked songs. Someone else's playlist ("Concentration Metal // Instrumental" by Tyler Lastovich) DOES show its 164 songs and total time (17:08:03), so Spotify's Feb 2026 "can't show other people's playlists" rule didn't apply here (maybe he follows/collaborates, or the rule changed).
- F73 [BUG, high] Artist page discography is still EMPTY after the block lifted (Pelican: header + Play station only). RIPdio did spend 3 /artists/{id}/albums requests, with no log line and no message. Either the response isn't parsed, Spotify returns nothing for this endpoint in development mode, or an empty result cached during the block (cache lasts a week) is being shown.
- F74 [minor] Artist names inside song rows (playlist/album pages) aren't clickable; Rdio linked them to the artist.
- F75 [observation] Expired block entries stay in the saved block list after their time passes (all eight still listed at 9:00). Harmless if the time is checked, but the Settings page may still list them.
- F76 [gap] New Releases still has no "New from your artists" section after the library (83 followed artists) loaded; it may be the day-cached list from the blocked morning (daily cache keeps the empty result).

## Still to test (held: playback is paused at Justin's request)
- You FM and artist station start, AutoPlay when the queue runs out, Adventurousness effect.
- Song starts with the player block gone: whether the Web API start now works and Spotify's window stays down (root cause says the player is still marked blocked by a stale recently-played entry).
- Now playing reorder/remove/up-arrow, Cmd-click / Shift-click / Play later (need modifier clicks or menus the background tools can't do).
- Heart toggles (would write to his Liked Songs), drag to playlists, playlist edits.

## Fourth pass (09:04, playback allowed, volume ~10%)
- F77 [ok] Volume popover: slider set to ~9%. (Popover opened at its default; Escape didn't close it, it stayed open over the page until the next window change.)
- F78 [BUG, high] Stations > You FM ("Play You FM") still does nothing with the library fully loaded (450 albums, 83 artists): no message, no log line, no playback after 45 s. Not just a blocked-library symptom.
- F79 [ok, key result] With Spotify's limits clear, Play on a playlist started the song over the Web API: no "playing over AppleScript" fallback, Spotify didn't come to the front (Chrome stayed frontmost). Next did the same. Cost: 1 /me/player/play per start plus 1 devices lookup. So F06/F14 only bite while the player group is blocked.
- F80 [ok, revises F38] Mini player Up Next for a playlist: empty for the first ~2 s after the flip, then shows the next 5 songs correctly. Clicking one plays it and the list moves on. The album case earlier stayed at 1 song (root cause: window sized before names load).
- F81 [ok, revises F17] Now playing for a playlist shows the full numbered list (373 songs) with the current song marked and hearts on liked songs.
- F82 [BUG, med] The search dropdown re-opened by itself on top of Now playing (the toolbar field still held "pelican" from earlier), covering the cover art. A stale query shouldn't pop its dropdown when the window comes back.
- F83 [observation] Leaving the mini player put the big window on a different screen position than before (x 189 -> 3715), likely a different display. Worth checking that it returns to where it was.
- F84 [ok] Artist page "Play station" (Pelican): button greys out while building, ~10 s later plays a Pelican song ("Australasia"). Now playing shows a "Pelican station" item with a Station pill; the backdrop is the blurred cover (orange), and the queue thumbnail is a plain blue square.
- F85 [BUG, high, fidelity] The Pelican station does not stay near Pelican: song 2 was Cymande "One More" (70s funk), song 3 Your Old Droog & Danny Brown "Grandma Hips" (hip hop), both from Justin's Liked Songs. An Rdio artist station played that artist and similar artists; this one behaves like You FM (your favorites) with the seed artist mixed in. Adventurousness was at the middle.
- F86 [observation] Station items show "Nothing up next" (by design the station picks as it goes), but Rdio showed a few upcoming station songs.
- Request total at end of testing: see count above (started the day at 0; library first read cost 100).

## Fifth pass (after batch D install, 09:57; screen locked, screenshot only)
- F87 [ok] Home now shows "New from your artists" (King Buffalo "Doomsayer"), batch D item 6.
- F88 [BUG, med] Home > Keep listening: "The Infamous" (Mobb Deep) tile shows the Pelican "Flickering Resonance" cover. Wrong art on a tile.
- F89 [observation] After install the window opened off-screen (y = -329, on another Space/display).
- F90 [ok] Batch D on screen: Cmd-W (File > Close) keeps RIPdio running (same process) and reopening brings the window back; Settings lists requests in plain names (Liked Songs 86, Search 83, Artist pages 30...) with "Show all"; New Releases shows NITROUS and FRESH (Deluxe) once each; Now playing for The Infamous shows "Loading songs..." then all 16 songs, the last one fully above the player bar; the search dropdown stayed closed.
- F91 [BUG, minor] Now playing for a You FM song (J Dilla "Thunder") showed a blank grey square instead of the cover after the reinstall.
- F92 [text, minor] Settings still says "With RIPdio controlling Spotify directly, playing music on this Mac doesn't count", but starting songs now counts (the list shows "Starting songs: 10"). Same outdated claim as F39.
