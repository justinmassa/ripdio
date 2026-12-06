# RIPdio: design

Date: 2026-12-05. Owner: Justin Massa. Status: draft for approval.
Research behind this doc (sources cited there): `design.md` (Rdio's look), `features.md` (what it did and what fans miss), `platform.md` (Spotify rules, playback, IP). Those files live in the session scratchpad; copy them into the repo's `docs/research/` when the repo is created.

## 1. Intent

Rdio (2010 to Dec 2015) was the music app a lot of people still miss: calm, white, album-first, beautiful. RIPdio is a free, open-source Mac app that brings back **Rdio as it looked the day it died** (the September 2014 design, which ran unchanged until shutdown), running on each person's own Spotify account. It is a gift from Justin to his AI-nerd friends. Success is a friend opening it and saying "oh my god, it's Rdio" within five seconds, then actually using it instead of Spotify's app for album listening.

It adds one new thing Rdio never had: **rAIdio**, a sparkle-icon playlist helper powered by whatever AI model the friend brings a key for.

## 2. Goals, non-goals, anti-goals

**Goals**
- The final (Sept 2014 to Dec 2015) Rdio look and feel, faithful down to colors, type sizes, spacing, hover behavior, the blurred-art player bar and the full-window now-playing view.
- The full late-era left nav, with discovery that actually works (fed from free outside sources).
- Rdio's album-first queue, per-item shuffle and repeat, modifier clicks and keyboard shortcuts.
- rAIdio playlist helper, any model.
- Easy setup for a non-developer friend: a guided wizard, about 10 minutes.

**Non-goals**
- Any social feature: no People, no friends' activity, no comments, no network Trending. (Justin, 2026-12-05.)
- Downloads/offline (Spotify's API can't do it).
- Mobile, Windows, Linux. Mac only.
- Its own audio engine. Spotify plays the audio.
- Being a business: no sales, ads, donations or accounts.

**Anti-goals (would be failure even if it works)**
- Looks like "a Spotify skin with an Rdio color." The details are the point.
- Setup that needs Justin on the phone with each friend.
- Using the Rdio name alone, the Rdio logo, or any Rdio graphic files.
- Breaking a friend's Spotify account (reverse-engineered players like librespot are out).
- Sending Spotify data to an AI model (see section 4).

## 3. Constraints (all verified 2026-12-05; see `platform.md`)

- **Spotify Development Mode:** 5 users per app; the app owner must have Premium; no Extended Quota for individuals. So every friend registers their **own** Spotify developer app and pastes its Client ID (allowed; sharing one Client ID is not). Every friend needs Premium.
- **Removed from the API (for apps like ours):** new releases, browse/categories, recommendations, related artists, artist top tracks, audio features, editorial and chart playlists, batch lookups, other users' data, album `label` and `popularity`. Search returns at most 10 results per page. Playlist contents readable only for playlists the user owns or collaborates on.
- **Still available:** saved albums/tracks, followed artists, the user's own playlists (create and edit), album and artist-albums lookups, top items, recently played (50), search, and all player controls (devices, transfer, play, add to queue, seek, volume, shuffle, repeat).
- **Spotify's queue** can only be appended to, never reordered or edited, so RIPdio keeps its own queue.
- **Auth:** PKCE with a `http://127.0.0.1:<port>/callback` redirect (`localhost` is banned).
- **Spotify Developer Policy III.14:** no ingesting Spotify Content into an AI model. Shapes rAIdio (section 6).
- **Spotify Design Guidelines** forbid altering artwork or placing controls on it. Justin chose fidelity over this rule (2026-12-05, decision 2A); the risk is limited to each friend's own Client ID. Spotify attribution (logo, "Open in Spotify" links) is still required and will be included.
- **IP:** Rdio trademarks are cancelled (2018 to 2019) and Pandora did not buy the brand, so "RIPdio" is low risk. Rdio's logo, icons and fonts are still copyrighted: redraw everything. Whitney (Rdio's 2014 font) is a paid Hoefler & Co. font, so use SF Pro at Rdio's sizes, weights and colors.

## 4. Approaches considered

**Discovery (the 2014 nav was mostly discovery that Spotify removed)**
- A. Library only: drop the discovery items. Fast, but it's a Spotify library viewer, not Rdio.
- **B. Full nav, discovery from free outside sources, resolved to Spotify via search. CHOSEN (Justin).** Uses ListenBrainz (free, open, optional account) and MusicBrainz, so Spotify is the only required setup. Costs more build time. Replaced the earlier listening-data service on 2026-12-06 (see the decisions log and docs/build-rulings.md).
- C. Library plus keyless New Releases only. Middle ground, rejected in favor of B.

**Playback**
- **Remote-control the official Spotify app over Spotify Connect. CHOSEN (builder's call, stated to Justin).** Sanctioned, works on Intel and Apple Silicon, gapless/lossless for free. Spotify.app runs hidden in the background.
- Spotify Soloist (official headless player): optional later "no Spotify app" mode; Apple Silicon only, builds expire every 90 days, user downloads it.
- Web Playback SDK in a web view: unsupported or unverified on Mac. Rejected.
- librespot: violates Spotify's terms. Rejected.

**Stack:** native SwiftUI with AppKit where needed (big lists, custom window chrome). Electron/Tauri only make sense for the Web Playback SDK, which we aren't using. Builder's call.

**How rAIdio learns taste (Policy III.14)**
- A. Send the Spotify library to the model anyway. Rejected.
- **B. Taste from the friend's ListenBrainz listening history (not Spotify data), or from what they type; suggestions flow one way (model names songs, RIPdio finds them on Spotify). CHOSEN (Justin, 1B).**
- C. Typed input only. Rejected.

**Look fidelity:** A exact (blur + controls on art) CHOSEN (Justin, 2A). B Spotify-compliant color wash, C user setting: rejected.

## 5. The app, screen by screen

### 5.1 Window and shell
- Light, unified toolbar (about 41pt, `#e8e9ed`), traffic lights in the same row. Back/forward pair, long pill search field, then on the right the user's name with a caret menu (Settings, Sign out) and the rAIdio sparkle.
- Left nav, about 200pt, white, plain text with small grey line icons, selected item in Rdio blue `#008fd5`. Order (final 2014 names; People and Downloads removed):
  - **Home**
  - **Trending**
  - **New Releases**
  - **Recommendations**
  - **Browse**
  - **Stations**
  - section header **COLLECTION** (10pt uppercase, `#94999c`): **Favorites**, **Playlists** (each playlist listed beneath, drag targets)
  - **rAIdio** (sparkle icon, bottom of nav)
- Bottom player bar, full width, about 91pt, dark, background = blurred and darkened album art (section 5.9). Prev / play-pause / next (white), "Track — Artist" centered with elapsed time, thin white scrubber, total time; shuffle and repeat at the scrubber ends; volume; queue button shown as a thumbnail of the current art.
- Album art everywhere is square, no rounded corners, no shadows. Art supplies the color; chrome stays grey and white.
- **Modern look (optional, Justin 2026-12-05):** a Settings toggle, off by default, gives the toolbar row a Liquid Glass treatment (system glass on macOS 26+, translucent material on older macOS) with content scrolling under it. Everything else keeps the 2014 look.
- **Dark mode (optional, Justin 2026-12-05):** Settings > Appearance: Light (default, classic Rdio), Dark, Match system. Dark uses a very dark gray with a cool tint (Justin: Dracula vibes, not Spotify black; page #282a36) with the same blue accent; the player bar and now playing are unchanged.

### 5.2 Home
- "Keep listening": the last 10 albums/playlists played (Spotify recently-played contexts plus RIPdio's own play log).
- "New from your artists": new albums from followed and saved artists (polled via artist-albums).
- A row each from Trending and Recommendations.

### 5.3 Trending
- Toggle at top: **You** (your Spotify top artists/albums over 4 weeks, computed as album heavy rotation) / **Everyone** (ListenBrainz's sitewide top albums this week; public data, no account or key). Everyone is the default side.
- Album grid, about 191pt tiles, 30pt gutters.

### 5.4 New Releases
- This week's new albums from Apple's public new-releases feed (no key), plus new albums from your artists pinned first. Each matched to Spotify by search (artist + album title, using `external_ids` UPC when available). Unmatched items are hidden.

### 5.5 Recommendations
- Needs EITHER an AI key plus a few typed words about your taste, OR a ListenBrainz account with some listening history. With both, the AI picks from your real history (best). With neither, the page explains these two options.
- With an AI key: one batch request asks the model for album picks (taste = ListenBrainz history plus typed text). RIPdio resolves each pick against Spotify on this Mac and drops what it can't find, and leaves out albums you already saved. A batch is reused for 24 hours, then the next visit starts a fresh one; past suggestions (up to 500) are excluded. Home shows only the cached batch and never calls the AI.
- Without an AI key but with ListenBrainz history: ListenBrainz's own recommendations, looked up by recording and shown as albums. A "not calculated yet" reply (204) is not an error.
- If the AI request fails, the page shows the error with "Open settings" and "Try again"; it does not quietly fall back.

### 5.6 Browse
- A fixed list of 30 MusicBrainz genres as tiles. Each opens albums for that genre, ranked by ListenBrainz release-group popularity, resolved to Spotify. MusicBrainz genres are curated and CC0, and ListenBrainz has no per-tag album charts, so popularity gives the ranking.

### 5.7 Stations
- Artist station ("Play station" on any artist page), **You FM** (your favorites mixed with similar artists), and **AutoPlay** when the queue runs out (on by default, Settings toggle).
- **Adventurousness slider** (Rdio's): mixes your known artists versus similar artists.
- Stations are built by RIPdio: ListenBrainz similar artists (public data, no account; artist IDs found through MusicBrainz and cached) and top songs, then Spotify search for tracks; fed to the queue a few tracks at a time. Without ListenBrainz history or a token, top songs fall back to Spotify's catalog.

### 5.8 Favorites and Playlists
- Favorites = Spotify saved albums, songs and followed artists. Heart toggles save/unsave. Filter field, grid/list toggle, sort (Artist, Album, Date added).
- Playlists: the user's own and collaborative playlists, full editing (add, remove, reorder, drag albums onto a playlist in the nav). Followed playlists are listed; if they can't be read or played under current API rules, show them greyed with "Open in Spotify."
- Playlist art without a custom image = 2x2 mosaic of member album covers.

### 5.9 Album, artist, now playing
- **Album page:** 80pt art, big title, artist in grey 20pt, year and track count with duration, buttons row (Play, Shuffle, Add to Playlist with caret, heart, Open in Spotify, "..."), track list with 68pt rows: number (turns into a play circle on hover or while playing), title, duration, heart, "+" menu. 1pt `#e1e6e9` hairlines.
- **Artist page:** header, "Play station" button, discography grid grouped by Albums / Singles & EPs / Appears on.
- **Now playing:** queue button opens a full-window view under the toolbar: heavily blurred enlarged art behind, large art on the left with title and artist below and shuffle/repeat icons, right side "UP NEXT" list of queue items (album thumbnail, name, track count pill), the current item's tracks numbered in white with grey durations. "x" at top right closes.
- **Blur source:** the cover itself is always Spotify's artwork, shown unaltered. The blurred backgrounds use a copy fetched from Apple's iTunes Search API or the Cover Art Archive (MusicBrainz), matched by UPC then by artist + title. If neither matches, paint a soft mesh gradient from the cover's three dominant colors. Never blur Spotify's own image file.
- **Remote control:** if Spotify is playing on another device (phone, speaker), show Rdio's bar: "Playing on <device>" with a blue **PLAY HERE INSTEAD** button (Spotify Connect transfer). Device picker in the player bar's caret.

### 5.10 Interactions (Rdio's, from archived help pages)
- Hover on any album tile: play button bottom-left, "+" action menu top-right (Play Later, Add to Favorites, Add to Playlist, Start station, Open in Spotify). Instant show/hide; menus fade in 0.2s.
- Click Play: plays the item now and keeps the rest of the queue. Cmd-click Play: plays now, then resumes the interrupted item. Shift-click Play: adds to top of queue without interrupting.
- Drag and drop: albums/tracks onto playlists in the nav; queue items to reorder (2pt insertion line, translucent drag card with art, title, track count).
- Search as you type: dropdown with a blue "Search for '…'" first row, then artists, albums, tracks.
- Keyboard: Space play/pause, `[` `]` and arrow keys prev/next, Cmd-U opens now playing/queue, Cmd-F search. Media keys and Control Center via the Now Playing system integration. Click elapsed time to toggle time remaining.

### 5.11 The queue (RIPdio-owned)
- Items are albums, playlists, songs and stations, not a flat track list. Reorder by drag, "x" removes, up-arrow moves to top.
- Shuffle and repeat are per item: shuffle shuffles within the current album/playlist; repeat once repeats the item, twice repeats the song.
- RIPdio tells Spotify what to play one item (or a few tracks) at a time and watches playback state to advance. It never relies on Spotify's own queue for order.
- Queue persists on disk across launches. No cross-device sync.

## 6. rAIdio

- Sparkle in the nav opens a panel styled like Rdio (not a generic chat UI): a prompt field ("rainy Sunday cooking, 90s trip-hop, nothing obvious"), and results as a normal Rdio track list you can play immediately, refine by chatting ("more Portishead-adjacent, drop the remixes"), and save with one click as a playlist in the friend's Spotify account.
- **Models:** Anthropic, OpenAI, Gemini, and any OpenAI-compatible endpoint (base URL + key: OpenRouter, Ollama, LM Studio and so on). Keys stored in macOS Keychain, sent only to that provider. Model picker in Settings.
- **Taste, without Spotify data (Policy III.14):** the model may receive only (a) what the friend types, and (b) the friend's ListenBrainz data (top artists, albums and songs, recent listens) if they added a username, plus the "describe your taste" text they typed (up to 500 characters). Recommendations follow the same rule. It is never sent Spotify library contents, Spotify search results, playlist contents or any Spotify metadata.
- **Tools the model can call** (all return non-Spotify data): ListenBrainz similar artists, top songs for an artist and the user's ListenBrainz stats. RIPdio never posts listens to ListenBrainz. The model outputs a list of artist + title; RIPdio resolves each against Spotify search locally and drops anything it can't find. The model never learns whether or how a song matched: RIPdio asks for about 30% more picks than the playlist needs up front and trims locally (builder's call, so no Spotify catalog information flows back to the model).
- First-use screen says plainly what goes to the AI provider and that it costs the friend their own API usage.

## 7. Onboarding

A wizard on first launch, each step with copy-paste values and a "check" button:
1. Spotify: open the developer dashboard, create an app, paste the exact redirect URI RIPdio shows, add yourself under User Management, tick Web API, paste the Client ID. Sign in (PKCE in the browser). Check: needs Premium and the Spotify app installed.
2. ListenBrainz (optional): make a free account (MusicBrainz login), connect Spotify inside ListenBrainz so it records your listening from now on, optionally import Spotify's extended streaming history file, then add your username. History builds over days. Skippable: playback, Favorites, playlists, search, New Releases, Trending (Everyone), Browse and Stations all work without it. Recommendations need an AI key plus typed taste, or ListenBrainz history.
3. rAIdio (optional): pick a provider, paste a key, test.
4. Done: lands on Home.

## 8. Distribution and project

- Public GitHub repo `ripdio`, MIT license. README with a clear disclaimer: unofficial tribute, not affiliated with Rdio, Pandora, SiriusXM or Spotify; credits to Rdio's designers.
- Signed and notarized builds (requires an Apple Developer account, $99/yr, Justin's) and in-app updates (Sparkle). Until then, unsigned builds with right-click-Open instructions.
- Research docs under `docs/research/`; screenshots linked, never committed.

## 9. Decisions log

Justin's (2026-12-05):
- Final 2014 design; no toggle between eras; no social features.
- Discovery approach B (outside sources). rAIdio taste from ListenBrainz or typed input only (1B). Exact Rdio look, accepting the artwork-guideline risk (2A).
- **One full release**, not staged (1B). No date given.
- **Accept the risk of sending Spotify-derived data to non-AI services** (artist names to MusicBrainz and ListenBrainz for lookups, album titles/UPCs to Apple and Cover Art Archive for blur matching) (2A). The AI-model rule stays strict.
- **Signed and notarized from day one**: Justin is getting the Apple Developer account anyway (3A).

Builder's calls (Justin can overrule):
- Native SwiftUI + AppKit. Connect control of hidden Spotify.app as the default player.
- Playback behind a swappable engine layer. If the Connect spike fails, Soloist becomes the primary path and Intel Macs are dropped; the project does not stop.
- rAIdio over-generates picks instead of reporting misses back to the model.
- SF Pro instead of Whitney; all Rdio graphics redrawn.
- Even as one release, build order is: shell + setup + playback/queue first, then library pages, then discovery, then rAIdio, so the riskiest parts are proven first.

Justin's (2026-12-06):
- **Switch to ListenBrainz.** The earlier service's Pro tier became required from 2026-12-01 and its terms ban AI use. Spotify (Premium, the Spotify app, a free developer app) is the only required setup; ListenBrainz and an AI key are optional.
- **AI-driven Recommendations**, batch design above.
- **Spotify call budget** (Spotify caps a development app's daily requests, number unpublished, per developer account):
  - Recommendations: at most 20 searches per page shown; picks already in the library cost 0.
  - Trending (Everyone): at most 24 per day (list cached 24 hours).
  - Genre page: at most 20 per page shown.
  - Station batch of 10: at most 20.
  - Home: 0 for Recommendations.
  - Resolver hits are cached 30 days, misses 7 days. Settings shows today's count and the reset time if the limit is reached.
- Since February 2026 Spotify no longer returns song lists for playlists made by other people or by Spotify. They play whole; the song list is shown only for playlists you made or collaborate on.

## 10. Left to the builder

Exact pixel values (start from `design.md` section 3 and 4), icon redraws, caching policy within Spotify's "refresh regularly" rule, rate-limit handling, how the station mixer weights the slider, polling intervals, match heuristics, code structure, tests.

## 11. To verify in the first spike (before committing to the build)

1. Connect control of a hidden Spotify.app: device appears reliably, transfer and play work, latency acceptable.
2. Playing a followed (not owned) playlist by its Spotify ID.
3. Apple new-releases feed still public and shaped as expected.
4. iTunes / Cover Art Archive match rate on a friend's real library (target: blur source found for 80%+).
5. ListenBrainz and MusicBrainz terms allow this use (CC0 data, a descriptive User-Agent, polite request rates). Attribution: "Listening data from ListenBrainz. Music data from MusicBrainz."
