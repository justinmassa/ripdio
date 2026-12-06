# RIPdio QA checklist (task 18)

Two parts. "Checked in the preview" was done on macOS 26 with the DEBUG `-RIPdioPreview` build: a fake catalog, generated solid-color covers and no Spotify account. "Run with a real account" needs the owner's Spotify Premium, Spotify developer app and Last.fm key, and has not been run yet.

The reference screenshots are listed in `docs/research/design.md` section 2: the 2014 Mac app (#26), the 2013 playlist page and player bar (#20), and two now playing screens (#21, #23). They were used for comparison only. None of their pixels, icons or logos are in this repo.

## Fidelity pass (checked in the preview)

Every screen was captured on the final build in light and dark, in the classic look and in the modern look, and checked on contact sheets. The screens: Home, Trending, New Releases, Recommendations, Browse, Stations, Favorites, playlist, album, artist, rAIdio, Settings, How RIPdio works, the setup wizard, now playing and the remote bar. Colors were read from the PNGs. JPEG references are only accurate to a few values.

| Area | Reference | RIPdio before | Result |
|---|---|---|---|
| Player bar and now playing darkening | #26 bar averages about rgb(117, 106, 94) on dark art, so the 2014 app darkened much less than 2013 (#20 shows the same album at about rgb(64, 60, 52)). #23's now playing background stays light grey. | 55% black over the blurred art. The preview's mesh averages almost the same color as #26's bar, yet the bar came out at about rgb(63, 45, 32). | **Fixed.** Adaptive (`OverlayOpacity` in the Kit). The wash starts at 42%, which matches 2014; the bar now averages about rgb(81, 58, 41). For light art it rises per album, only as far as white text needs for 4.5:1 and white icons for 3:1, capped at 65%. It is measured from the blur's 90th-percentile luminance, or the mesh's lightest color, and cached with the blur. Screenshots: `task18-overlay-light-cover.png` (raised; the bar is about rgb(113, 113, 114), so white is about 4.9:1) and `task18-overlay-dark-cover.png` (42%). The 85% time labels and 50% off-state shuffle and repeat icons are dimmer by design and are not held to these ratios. Screenshots: `task18-playerbar-*`, `task18-nowplaying-*`. |
| PLAY HERE INSTEAD and the setup buttons | Rdio's blue button gradient runs from `#1ea1e3` to `#008fd5`. | Same values. White on `#1ea1e3` is 2.9:1. | **Fixed.** The top stop is `#1496da` (3.3:1), a Kit token tested at 3:1 or better. The gradient still reads lighter at the top. Screenshots: `task18-remote-button-*`. |
| Toolbar height and fill | About 41pt; `#e6e7eb` on #26, `#e8eced` on #20. | 41pt, `#e8e9ed` token (reads `#ebecef` in the capture). | Matches within JPEG tolerance. No change. |
| Traffic lights | Same row as the back/forward pair, vertically centered. | Centered in the 41pt row. | Matches in classic light and dark, and in modern light and dark (`task18-traffic-lights.png`). Full screen enter and exit could not be driven from a script here, so it is on the owner list below. |
| Sidebar order and spacing | #26: Trending, New Releases, Recommendations, People, Browse; COLLECTION: Favorites, Downloads, Playlists. Rows 25pt apart, text 30pt from the left edge, selected item in blue. | Home first, then the same order (minus People and Downloads, which Spotify can't support). Stations was added; rAIdio sits at the bottom. 25pt rows, 30pt inset, blue selection. | Matches the spec's intended order. No change. |
| Section headers | Uppercase, 10px, grey `#89949b`/`#94999c` (COLLECTION, UP NEXT). | Uppercase 10pt `textSecondary` (`#94999c`). | Matches. |
| Row dividers | `#e0e6e9` on #20 (CSS `#e1e6e9`). | `#e2e6e9`. | Matches. |
| Track rows | 68pt rows: number (play circle on hover or while playing), 36pt art, title over "Artist - Album", duration, then the collection mark and the menu. | Same layout. A heart replaces the green check, because Spotify's library is "liked". | Matches. The heart is a deliberate spec choice. |
| First row below the toolbar | #26: the first sidebar item and the page title sit about 29 to 32pt below the toolbar. | About 36pt. | **Stays.** It's about 5pt off, and every page sets its own top padding. Moving them all risks regressions on screens already approved. |
| Now playing layout | #21/#23: art on the left with title and artist below it (2014), shuffle and repeat under that, UP NEXT on the right with a hairline, a source row with a track-count pill, numbered white tracks, "x" at top right. Toolbar and player bar stay visible. | Same. | Matches. |
| Hover reveals | Play button bottom-left and menu top-right on hover. | Same (task 10 and 12a screenshots). | Matches. |
| Remote bar | A remote icon, "playing elsewhere" text and a blue PLAY HERE INSTEAD button. | "Playing on <device>" with the blue button. | Matches. Only the button color changed (above). |
| Dark mode and the modern look | Not in the references (Rdio was light only). | Owner-approved palette (task 12a) and Liquid Glass toolbar (task 16a). | Checked for clipping and contrast only. Now playing and the player bar look the same in every mode. |

## Must-fix list (task 18)

The bracketed tag says how each item was checked: [Kit test], [preview] (screenshots or menu state in the DEBUG preview) or [code only].

1. [preview] How RIPdio works now says what each service gets:
   - Apple: the playing album's UPC, artist and title, as Spotify lists them.
   - MusicBrainz: only the UPC (that is all `BlurArtSource` sends it).
   - Cover Art Archive: just the image fetch.
   - "Out this week" comes from a Spotify search.
2. [Kit test, code only] Sign-out, or a new Client ID, clears the library and discovery from memory and stops polling. It deletes the cached sections built from the account (Keep listening, Trending You, Recommendations, New Releases); generic caches stay.
   - A library load or a heart still running writes nothing more.
   - Polling restarts on the next sign-in.
   - A launch with a Client ID but no sign-in no longer starts polling.
3. [preview, menu state only] While the setup wizard is open:
   - Space, the arrow keys, Cmd-U, Cmd-F and Cmd-, do nothing to the window underneath.
   - The menu items are disabled; the menu state was read through System Events.
   - Synthetic keystrokes from a script did not reach the window here, so the real keystrokes are on the owner list.
4. [code only] A sign-in cancels and waits for any library load still running before starting a new one.
5. [code only] An OpenAI-compatible server counts as set up only once a base URL is saved.
   - This applies on the How page and in the rAIdio panel.
   - Without one, the panel says "Add your AI server's address in Settings to use rAIdio".
6. [code only] RELEASING.md now backs up the Sparkle key to `~/.config/ripdio` (folder mode 700) and warns that Documents and Desktop are often synced to iCloud.
7. [Kit test] "Out this week" keeps `album_type == "album"` only. This also filters a list cached by an older build.
8. [Kit test] The rAIdio guard now blocks percent-encoded Spotify URIs (`spotify%3A...`, double-encoded or half-encoded too) and `spotify.link` links.
9. [Kit test, preview] Blue button contrast: see the fidelity table.
10. [code only] While now playing is open, the sidebar and page underneath are hidden from VoiceOver and taken out of the focus loop. Everything under the setup wizard is treated the same way.
11. "Close" stays "Close" (standard for a single-window app).
12. [Kit suite, both builds] File splits:
    - `PlaybackCoordinator` became the main file plus `+Polling` and `+Stations`.
    - `AppModel` became the main file plus `AppModelTypes`, `+Account` and `+Preview`.
    - Both are pure moves, checked by a normalized line diff.
13. [preview] The blur overlay and traffic lights: see the fidelity table.

## Run with a real account (owner session)

Use the Release build or a plain Debug launch (no `-RIPdioPreview`). Spotify for Mac should be installed and signed in to the same Premium account.

### Fresh-user setup (target: under 10 minutes)
1. Remove RIPdio's Keychain items (Keychain Access, search "app.ripdio.RIPdio") and quit Spotify. Start a timer.
2. Launch RIPdio. Expected: the wizard opens on "Welcome to RIPdio".
3. Follow every step as a new user would: create the Spotify developer app, paste the Client ID, sign in, add the Last.fm key and username, then add an AI key or skip it. Expected: each Check button passes or names the exact fix. "Done" lands on Home, which fills in.
4. Stop the timer. Expected: under 10 minutes. Note any step that needed outside knowledge.

### Review Focus scenarios
1. **Quit Spotify in the middle of a song.** Play an album, then quit Spotify for Mac (Cmd-Q in Spotify).
   - Expected on the next play or next track: RIPdio relaunches Spotify hidden and waits up to 10 seconds.
   - If no device appears, the strip says "Open Spotify once and sign in, then try again."
   - Never a silent no-op. The queue is unchanged.
2. **Play from the phone.** While RIPdio is playing, start a different song on your phone's Spotify app.
   - Expected within about 5 seconds: the remote bar shows "Playing on <phone name>" with PLAY HERE INSTEAD, and the player bar mirrors the phone's song.
   - RIPdio sends no play commands of its own while the phone is in charge.
   - Click PLAY HERE INSTEAD. Expected: playback moves to the Mac and RIPdio's queue resumes.
3. **Queue a region-locked or removed track.** Queue a playlist that contains one (an unavailable song shows greyed in Spotify).
   - Expected: RIPdio skips it and keeps playing the next song; the queue never stalls.
   - If 5 in a row fail: "Couldn't play the next few songs. Skipping ahead didn't help."
4. **Revoke the app.** At spotify.com/account/apps, remove access for your RIPdio developer app. Quit and relaunch RIPdio (an access token already in memory keeps working for up to an hour), then press play.
   - Expected: "Sign in to Spotify again." with "Open Spotify setup", and the queue is kept. Polling stops (no requests to accounts.spotify.com every few seconds in Console) until you sign in again.
   - Also test removing yourself from User Management. Expected: "Add your Spotify account under User Management in your Spotify developer app."
5. **Remove the Last.fm key.** Clear the key in Settings.
   - Expected: Trending (with You selected by default), Recommendations, Browse and Stations show "Connect Last.fm to turn this on" with "Open settings". There is no error strip and no empty grid. Home's Last.fm rows show the same state.
   - rAIdio still works with an AI key, without your scrobbles.

### More owner checks
- **"Out this week" live:** open New Releases.
  - Expected: up to 60 albums released in the last two weeks, and no singles or compilations. Spot-check five against Spotify.
  - Note how many albums appear: the filter now runs on at most 100 search results, so the list can be shorter than 60.
  - To force a refresh, quit RIPdio and delete `~/Library/Caches/RIPdio/spotify-new-releases.json`.
- **Station run:** start an artist station and let it play for 30 minutes.
  - Expected: no song repeats, the station tops itself up before it runs out, and there are no gaps over a few seconds between songs.
- **Cmd-click and Shift-click:** on an album's play button in a grid:
  - Plain click plays now and replaces what's playing.
  - Cmd-click plays now, then resumes the interrupted item.
  - Shift-click adds to the top of Up next.
  - "Play later" from the "+" menu adds to the end. Check each in now playing's UP NEXT.
- **Drag:** drag an album and a song onto a playlist in the sidebar.
  - Expected: a translucent card follows the cursor and the target row highlights.
  - The songs are added to the playlist (check in Spotify).
  - Dropping on a followed (not owned) playlist is refused.
- **Media keys and Control Center:**
  - Play/pause, next and previous on the keyboard drive RIPdio.
  - With Spotify running hidden in the background, the keyboard's media keys go to RIPdio, not to the hidden Spotify app. If Spotify gets them, its own next desyncs RIPdio's queue and RIPdio suspends itself as if you took over in Spotify. Note which app answered.
  - Control Center's Now Playing shows the song, artist and art, and its buttons work.
- **Cmd-W:** with the window open, press Cmd-W.
  - Expected: the window closes, the app keeps running and the music keeps playing.
  - Click the Dock icon. Expected: the window comes back with the same queue.
- **Full screen:** in the classic look and in the modern look, light and dark, enter and leave full screen (green button, or Ctrl-Cmd-F).
  - Expected: the traffic lights sit centered in the 41pt toolbar row again after leaving full screen, and nothing overlaps the back/forward pair.
- **Wizard keyboard:** with the wizard open (Settings > Run setup again), press Space, the left and right arrows, Cmd-U, Cmd-F and Cmd-,.
  - Expected: the music doesn't pause or skip, now playing doesn't open, search doesn't take focus, and Settings doesn't open behind the wizard. Space still presses a focused wizard button.
- **Sign out:** choose Sign out in the name menu at the top right (or Settings > Sign out).
  - Expected: the sidebar playlists and Favorites empty at once, polling stops (no Spotify calls in Console), and signing in again reloads everything.
- **VoiceOver:** turn on VoiceOver and open now playing.
  - Expected: VO-arrow keys move only through now playing and the toolbar and player bar, never into the hidden sidebar or page.

### Gaps from the final review (owner session)
- **Playback spike and the Connect gate.** `docs/spike-results.md` is still pending. Record: how many seconds after a hidden launch Spotify's device appears, the median play and pause latency (the gate is 1.5 seconds), and whether a followed playlist plays by ID. Everything in playback rests on this gate; if it fails, Connect may not stay the engine.
- **rAIdio end to end with a real key, on each provider you expect friends to use** (Anthropic, OpenAI or a compatible server, Gemini). Make a list, refine it once, then save it.
  - The three wire formats have only been tested against fixtures.
  - Run once with `-RIPdioRAIdioLog` (DEBUG build) and read the logged request bodies: nothing from Spotify (no song, album or artist names RIPdio got from Spotify, no Spotify links or IDs).
- **Hearts.** Save and unsave an album and a song. Confirm each change in Spotify.
- **Saving a rAIdio playlist.** Expected: a private playlist in Spotify, songs in the order rAIdio showed.
- **A clean transition across a full album.** Let an album play through several track boundaries. Expected: no gap over a couple of seconds, and no Spotify Autoplay song sneaking in between.
- **Pause for 15 minutes or more, then press Space** (or sleep the Mac, wake it, press Space). Expected: the music picks up where it was, relaunching Spotify hidden if needed. If Spotify can't be reached, the strip says "Open Spotify once and sign in, then try again." and the play button stays off.
- **Device ID across a Spotify relaunch.** RIPdio now decides "this Mac" by the device ID it prepared. Quit Spotify for Mac mid-album, press Next, and let RIPdio relaunch it. Expected: playback continues on the Mac and the remote bar never appears. If the remote bar shows "Playing on <this Mac's name>", Spotify gave the relaunched app a new ID that RIPdio didn't pick up; note it.
- **Background art match rate.** Play 20 or more albums from your own library and count how many get real blurred art (iTunes or the Cover Art Archive) instead of the color mesh. Target: 80% or more.
- **Last.fm terms decision before publishing.** Decide whether RIPdio's use fits Last.fm's API terms (the commercial and Pro account wording, and the clause about training AI). This is a decision, not a code change, and it blocks making the repo public.
- **Overlay contrast on near-white covers.** The player bar's darkening is measured from the blur's 90th-percentile luminance, so the very brightest patches of a near-white cover can dip below 4.5:1 for white text. Play one or two near-white albums and judge whether the title stays readable.
