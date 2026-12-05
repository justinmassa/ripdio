# RIPdio: platform, policy and IP constraints (researched 2026-12-05)

Scope: an open-source, native-feeling macOS app that recreates the old Rdio UI on top of each user's own Spotify account, given free to friends. Not legal advice. "UNVERIFIED" marks anything not confirmed from a primary source.

## Bottom line

1. **The clean path exists but is narrow.** The Web API (PKCE, loopback redirect) plus Spotify's official playback surfaces is allowed for a personal, non-commercial app. Development Mode now caps each app at **5 users** and requires the **app owner to hold Premium** (Feb/Mar 2026). Extended Quota is closed to individuals (org + 250k MAU, since May 2025).
2. **Bring-your-own Client ID is the realistic distribution model** and is how psst, ncspot, spotify-player, spotiglass and spotify-lite now work. Each friend registers their own Development Mode app and accepts the Developer Terms themselves. Shipping or borrowing someone else's Client ID (the ncspot fallback pattern) conflicts with Developer Terms §VI.1.3.
3. **The biggest product constraint is the data, not auth.** Development Mode can't read the tracks of followed playlists (only owned or collaborative ones). New releases, browse categories, artist top tracks, related artists, recommendations, audio features, editorial playlists and batch fetches are all gone, and search returns at most 10 results. Rdio's "New Releases", "Top Charts", "Recommendations" and friend-activity surfaces cannot be rebuilt faithfully from the API.
4. **The biggest policy risk is Developer Policy III.11.** A product that "copies or tries to replace a core Spotify user experience" needs Spotify's prior written permission. A full alternative music client is squarely that. Spotify tolerates the existing open-source clients but has pressured librespot maintainers. A small, friends-only, BYO-key, non-commercial app is low practical risk, but it is not clearly compliant.
5. **Playback recommendation:** control the official Spotify desktop app over Spotify Connect (Web API player endpoints). Spotify Soloist (official headless player, Aug 2026; macOS since Oct 2026) can be an optional "no Spotify app" mode. Avoid librespot.
6. **Stack: SwiftUI (AppKit where needed).** Playback is out of process, so nothing pushes you to Electron or Tauri.
7. **Name and look:** the RDIO word registrations appear cancelled and Pandora did **not** buy the Rdio brand. That makes "RIPdio" (an evocative parody name) low risk. Copying Rdio's actual logo, icons or pixel-exact assets is a separate copyright risk that does not lapse. Redraw; don't rip.

---

## 1. Spotify Web API access rules (as of Dec 2026)

### Development Mode
| Rule | Current state | Source (date) |
|---|---|---|
| User cap | **5 users per app**, each allowlisted in the dashboard. Users who aren't allowlisted can log in but get 403s. Was 25 since 2021. | Quota modes doc https://developer.spotify.com/documentation/web-api/concepts/quota-modes (page live Dec 2026); Feb 2026 migration guide https://developer.spotify.com/documentation/web-api/tutorials/february-2026-migration-guide |
| Premium | **App owner must have active Premium.** If it lapses, the app stops working until the owner resubscribes. | Migration guide (Feb 2026) |
| Rollout | New apps from **2026-02-11**; existing Dev Mode apps migrated **2026-03-09**. Existing apps keep users and Client IDs above the new limits (grandfathered). | Migration guide |
| Client IDs per developer | 1 (Feb 2026), raised to **25 on 2026-07-23**. Quota is now **per developer account, shared across all that developer's Dev Mode apps**. A 429 response now carries `"reason": "QUOTA_EXCEEDED"`. | https://developer.spotify.com/blog/2026-07-23-web-api-quota-updates ; https://developer.spotify.com/documentation/web-api/references/changes/july-2026 |
| Press coverage | Premium-only owner and 5-user limit | TechCrunch 2026-02-06 https://techcrunch.com/2026/02/06/spotify-changes-developer-mode-api-to-require-premium-accounts-limits-test-users/ |

Note: the quota is per developer. One owner running one app for 5 friends shares one budget across all of them. BYO spreads the quota across friends.

### Extended Quota Mode
- Since **2025-05-15**, applications are accepted **only from organizations**: a legally registered business, an active launched service, **at least 250k MAU**, availability in key Spotify markets, commercial viability, and compliance with the terms. Individuals are not accepted. Review takes up to six weeks. Sources: https://developer.spotify.com/documentation/web-api/concepts/quota-modes ; announcement blog 2025-04-15 https://developer.spotify.com/blog/2025-04-15-updating-the-criteria-for-web-api-extended-access
- RIPdio cannot qualify. Treat Extended Quota as unavailable.

### Endpoint removals
**2024-11-27** (new apps and Dev Mode apps; existing extended-quota apps were spared): Recommendations, Related Artists, Audio Features, Audio Analysis, Featured Playlists, Category's Playlists, 30-second `preview_url` in multi-get responses, and algorithmic or Spotify-owned editorial playlists. https://developer.spotify.com/blog/2024-11-27-changes-to-the-web-api ; TechCrunch 2024-11-27 https://techcrunch.com/2024/11/27/spotify-cuts-developer-access-to-several-of-its-recommendation-features

**February 2026 Dev Mode changes** (migration guide and changelog https://developer.spotify.com/documentation/web-api/references/changes/february-2026):
- Removed: batch `GET /tracks`, `/albums`, `/artists`, `/episodes`, `/shows`, `/audiobooks`, `/chapters` (single-item only now); `GET /browse/new-releases`; `/browse/categories`; `/browse/categories/{id}`; `/artists/{id}/top-tracks`; `GET /users/{id}`; `GET /users/{id}/playlists`; `GET /markets`.
- Changed: library save, remove, follow and contains endpoints collapsed into `PUT/DELETE /me/library` and `GET /me/library/contains` (by URI). `/playlists/{id}/tracks` becomes `/playlists/{id}/items`. **Items are returned only for playlists the user owns or collaborates on.** `POST /users/{id}/playlists` becomes `POST /me/playlists`. Search `limit` max drops 50 to 10 (default 5).
- Fields removed: `popularity` (track, album, artist), artist `followers`, album `label`, `available_markets`, `linked_from`, and `/me` `country`, `email`, `product` (so you can't read Premium status from the API). `external_ids` was removed then restored in March 2026.
- **Still available** (Feb 2026 changelog): `GET /me/albums`, `GET /me/tracks`, `GET /artists/{id}/albums`, `GET /albums/{id}`, `/albums/{id}/tracks`, `GET /me/top/{type}`, `GET /me/following`, `GET /me/playlists`, search, and **all `/me/player/*` endpoints** (devices, transfer, play, queue, currently playing, recently played).

### What this means for an Rdio recreation
| Rdio surface | Feasible in Dev Mode? |
|---|---|
| Collection (saved albums, artists, tracks) | Yes. `/me/albums`, `/me/tracks`, `/me/following`. This was Rdio's heart, so the core experience survives. |
| Album and artist pages | Partial. Album pages are fine. Artist discography works via `/artists/{id}/albums`. No top tracks, related artists, popularity or follower counts. |
| User's own playlists | Yes. |
| Followed playlists (others') | **Names list, contents don't.** Items return 403. Playing them by context URI via `/me/player/play` likely still works (UNVERIFIED; cliamp issue #214 reports followed playlists "unplayable" for post-Nov-2024 apps, so test this early). https://github.com/bjarneo/cliamp/issues/214 |
| New Releases, Top Charts, browse | No. Endpoints removed. |
| Recommendations, stations | No. Removed in 2024. |
| Social (friends' heavy rotation, following people) | No. `GET /users/{id}` and user playlists removed; there is no public friend-activity API. |
| Queue, Now Playing, history | Yes, via the player endpoints. |
| Search | Yes, but 10 results per page. Paginate. |

### BYO Client ID: allowed?
- **Yes, with each friend as their own developer.** Each friend creates a Spotify developer app, accepts the Developer Terms (Version 10, effective 2025-05-15, https://developer.spotify.com/terms), adds their own account to the allowlist and pastes the Client ID into RIPdio. They are then the "developer" of their own SDA. Nothing in the Terms forbids an open-source app that asks the user for their own Client ID. This is now the mainstream pattern: psst's README says Web API features need your own Client ID as of Feb 2026 (https://github.com/jpochyla/psst), and spotiglass and spotify-lite both use it (https://github.com/isaaclins/spotiglass, https://github.com/gskril/spotify-lite).
- **Costs to the user:** each friend must hold Premium (they need it for playback anyway; see Policy IV.1 below) and do about 5 minutes of dashboard setup. The UX should walk them through it with exact values to paste.
- **Do NOT** ship a hardcoded Client ID owned by you or anyone else for friends to share. Terms §VI.1.3 says you may not "sell, transfer, sublicense or otherwise disclose" your account or Security Codes to any other party. The ncspot and spotify-player fallback, which borrows ncspot's grandfathered extended-quota ID, is exactly the gray zone to avoid (https://github.com/aome510/spotify-player, cliamp #214).
- **Alternative:** one app owned by Justin with up to 5 friends allowlisted. This works for 5 people, but every API call shares one quota and Justin's Premium is the single point of failure.

### PKCE and redirect URIs
- PKCE (public client, no secret) is the recommended flow for desktop apps. The implicit grant ended in Spotify's OAuth migration on **2025-11-27** (https://developer.spotify.com/blog/2025-10-14-reminder-oauth-migration-27-nov-2025).
- Rules announced **2025-02-12** (https://developer.spotify.com/blog/2025-02-12-increasing-the-security-requirements-for-integrating-with-spotify): enforced for new apps from 2025-04-09, and existing apps had to migrate by November 2025. **`localhost` is not allowed.** HTTP is allowed only for loopback IP literals (`http://127.0.0.1:PORT/callback` or `[::1]`), and the port may be dynamic. https://developer.spotify.com/documentation/web-api/concepts/redirect_uri ; https://developer.spotify.com/documentation/web-api/tutorials/migration-insecure-redirect-uri
- Custom reverse-DNS schemes (e.g. `com.example.ripdio://callback`) remain allowed. Community threads report friction with custom schemes ("INVALID_CLIENT: Insecure redirect URI"), so **recommend the loopback listener** (`http://127.0.0.1:<port>/callback` with `ASWebAuthenticationSession` or the system browser). This is the pattern psst, ncspot and spotiglass use. Community reports say the dashboard sometimes rewrites 127.0.0.1 to localhost (anecdotal; https://community.spotify.com/t5/Spotify-for-Developers/Redirect-URI-not-allowing-localhost-prevents-me-from-testing/td-p/7235200).

---

## 2. Playback options on macOS

| Option | How | Pros | Cons and risk | Who uses it |
|---|---|---|---|---|
| **(b) Spotify Connect remote control** of the official Spotify desktop app | Web API `/me/player/*`: list devices, transfer to the local Spotify app, play a context URI, queue, seek, volume | Fully sanctioned. No DRM work. Audio quality, lossless, gapless and caching all come free from Spotify. The player endpoints are untouched by the 2026 cuts. | The Spotify app must be installed and running (it can be hidden). Latency is about 0.3 to 1 s per command. The app's own UI exists in parallel. Device discovery needs the app to have been active. Rate limits on polling: use `currently-playing` with sensible intervals. | spotify-player (as a mode), many mini players, spotify-tui (archived) |
| **Spotify Soloist** (official headless Connect player) | User downloads Soloist from Spotify, generates their own Soloist API key (Premium), and RIPdio launches it as a child process. Then control it via the Web API or its local WebSocket API. | **Official Spotify engine**, no Spotify app needed. Local WebSocket gives events and an 80-track queue with metadata. Free users can connect once it is set up. | **Apple Silicon only** (no Intel Mac build). **Each build expires 90 days after it was built** (exits code 10), so users must update. The key is per user and must not be embedded or shared. The WebSocket has no auth, so bind it to 127.0.0.1. Redistributing the binary is UNVERIFIED as forbidden: spotify-lite's README says so, and Spotify's docs only point to third-party licenses. Plan for the user to download it. Launched 2026-08-13 for Linux and Pi; macOS and Windows added October 2026. | spotify-lite, Swiftify, soloplay, Ferrotune, spotifast |
| **(a) Web Playback SDK** in a webview | Hidden WKWebView or Electron hosting the SDK, which becomes a Connect device | Official SDK, no Spotify app needed | Supported only in Chrome, Firefox, Safari and Edge. Spotify staff say Electron is **not supported**. Stock Electron lacks Widevine; castlabs ECS adds it, with mixed reports (license failures after a few seconds). **WKWebView on macOS: conflicting evidence.** spotiglass claims playback via a hidden WKWebView. A 2020-era iOS report says it works but stops when backgrounded. Safari uses FairPlay, so whether the SDK's EME path works inside a non-Safari WKWebView host is UNVERIFIED. The SDK docs also say it "must not be used in commercial projects without Spotify's prior written approval" (fine for free use). | spotiglass (WKWebView, UNVERIFIED that it is reliable) |
| **(c) AppleScript** to Spotify.app | `tell application "Spotify" to play track "spotify:..."` | No OAuth for basic transport | Long history of the dictionary breaking (`play track` broken in some builds). Current reliability is UNVERIFIED. Thin control, no queue, no library. It needs a user Automation permission prompt. Fine as a fallback for play/pause/next and now-playing. | Raycast Spotify controls, many menu bar mini players |
| **(d) librespot / spotifyd / psst-core** | Reverse-engineered Connect and CDN protocol | No Spotify app needed, native audio | **Conflicts with Developer Terms §IV.2.1.2** (no reverse engineering). Spotify emailed librespot maintainers (Nov 2025, per FOSDEM 2026 slides) asking them to stop de-obfuscation work, and temporarily banned a maintainer's account. Risk of the user's account being flagged is low but nonzero. Breaks whenever Spotify changes the protocol. | psst, ncspot, Spot (GTK), spotify-player (default), Spottie, Greedify, Tint |

Sources: Soloist blog 2026-08-13 https://developer.spotify.com/blog/2026-08-13-introducing-spotify-soloist ; Soloist overview https://developer.spotify.com/documentation/soloist/concepts/overview ; Soloist auth https://developer.spotify.com/documentation/soloist/concepts/authentication ; Web Playback SDK https://developer.spotify.com/documentation/web-playback-sdk ; Electron not supported (Spotify community staff) https://community.spotify.com/t5/Spotify-for-Developers/Electron-Widevine-and-the-Spotify-SDK-Do-they-work/td-p/5216635 ; castlabs Widevine thread https://community.spotify.com/t5/Spotify-for-Developers/Issue-using-Widevine-DRM-development-license-in-an-Electron-app/m-p/6068831/highlight/true ; FOSDEM 2026 slides https://archive.fosdem.org/2026/events/attachments/RNBQ8U-reverse-engineering-spotify/slides/267362/reverse_e_xy4vd0r.pdf ; AppleScript breakage https://community.spotify.com/t5/Desktop-Mac/AppleScript-completely-broken/td-p/5529759

**Recommendation:** make Connect control of the official desktop app the default (it works on Intel and Apple Silicon, needs zero extra keys, and is the most sanctioned path). Add Soloist as an opt-in "headless mode" on Apple Silicon for people who don't want the Spotify app running. Use AppleScript only as a fallback for now-playing and transport if the Web API is rate-limited. Do not ship librespot.

---

## 3. Existing open-source Spotify desktop clients

| Project | Stack | License | Playback | Auth | Notes |
|---|---|---|---|---|---|
| **psst** https://github.com/jpochyla/psst | Rust, Druid native GUI | MIT | Own core "inspired by librespot" (CDN fetch, no Connect) | BYO Client ID since Feb 2026, redirect `http://127.0.0.1:8888/login` | About 9.5k stars, macOS .dmg. Commits late Nov to Dec 2026 are fixing breakage from Spotify's restrictions. Premium required. |
| **spotify-player** https://github.com/aome510/spotify-player | Rust TUI | MIT | librespot (built-in), or Connect control | Defaults to **ncspot's Client ID**, optional own ID with fallback to ncspot's on any 4xx | Borrowed-ID pattern, see the §VI.1.3 note. |
| **ncspot** https://github.com/hrkfdn/ncspot | Rust TUI (ncurses) | BSD-2-Clause (from memory, UNVERIFIED) | librespot | Ships a grandfathered extended-quota Client ID, PKCE plus loopback. Users may set their own. | Changed its callback path around Sept 2026 (secondhand report). |
| **Spot** (GTK, xou816/spot) | Rust + GTK4/libadwaita (Linux) | MIT (UNVERIFIED) | librespot | n/a | Status not fetched. Not a Mac app. UNVERIFIED whether still maintained. |
| **spotiglass** https://github.com/isaaclins/spotiglass | SwiftUI, macOS 26+ | **Personal non-commercial license** (not OSI) | Web Playback SDK in a hidden WKWebView | BYO Client ID, PKCE, `http://127.0.0.1:43824/callback`, Keychain | 11 stars. Closest technical analog to RIPdio. Release 2026-12-03. |
| **spotify-lite** https://github.com/gskril/spotify-lite | SwiftUI | MIT | **Soloist** child process (earlier spotifyd) | BYO Client ID plus user's own Soloist key | Unsigned. Documents the 5-user cap and the owned-playlists-only limit. Reference implementation for the Soloist path. |
| **Swiftify** https://github.com/revunix/Swiftify (fork of Spotifly) | SwiftUI, Swift 6, macOS 27+ | MIT | Soloist (downloads it and verifies Spotify's signature) | "No Web API application to set up". Says it uses Spotify's **partner APIs** and follows librespot for Connect. | **Not a clean-path example**: it likely uses non-public or first-party credentials (UNVERIFIED). Avoid copying its auth. |
| Spottie, Greedify, Tint, wax | SwiftUI | various (Spottie MIT) | librespot (Spottie, Greedify, Tint) | mixed | Small projects. wax also does Apple Music. https://github.com/leejunkit/Spottie , https://github.com/alperenbabagil/Greedify , https://github.com/dorogant/tint , https://github.com/isaaclins/wax |
| spotify-tui | Rust TUI | MIT | Connect control | own Client ID | Archived (known; not re-fetched). |

**"Viral simplified Spotify Mac app" in 2025 or 2026:** not found. The many SwiftUI clients above are recent and small (single to low double digit stars). UNVERIFIED whether any one went viral.

**Shutdowns and warnings:** no documented DMCA takedown of psst, ncspot, spotify-player or Spot was found. The one primary-ish evidence of pressure is the FOSDEM 2026 go-librespot talk: Spotify emailed librespot maintainers in November asking them to stop de-obfuscation work, and a maintainer's account was temporarily banned. A forum claim of DMCA risk around lossless is UNVERIFIED (https://www.maverick-hifi.com/post/librespot-and-spotify-lossless-sad-news-13743630). Historical takedowns of other projects are not covered here.

---

## 4. Spotify Developer Terms, Policy and Design Guidelines

Developer Terms **Version 10, effective 2025-05-15** (https://developer.spotify.com/terms). Developer Policy **effective 2025-05-15** (https://developer.spotify.com/policy).

**Highest-risk clauses for RIPdio**
- **Policy III.11:** you need Spotify's prior written permission to build a product that copies or tries to replace a core Spotify user experience, and the product must add independent value. A full Rdio-style library browser plus player is arguably "replacing a core experience". The "independent value" argument is the Rdio design, the collection-first navigation and a distinct look. This is the clause Spotify would cite. Mitigations: keep it free, small and BYO-key; always route playback through Spotify's own players; link back to Spotify; don't market it as a Spotify replacement.
- **Terms §IV.2.1.2:** no reverse engineering. This rules out librespot.
- **Terms §VI.1.3:** no sharing of Security Codes (Client ID and secret) with others. This rules out a shared Client ID; BYO is fine.

**Playback and content**
- **Policy IV.1:** music streaming is only for Premium subscribers (podcasts can be offered to all).
- **Policy II.5:** no playback of Spotify Content without showing relevant cover art and metadata.
- **Policy III.7:** no mixing, segueing or overlapping Spotify audio with other audio (no crossfade engine of your own).
- **Policy III.6:** no sync with visual media (no music-video or slideshow features).
- **Policy III.4 and III.5:** no non-interactive webcasting or multi-listener broadcast, and no integrating streams from another service. A "Rdio radio" or "social listening party" built by you is out; Spotify's own Jam is fine.
- **Terms §IV.3.1.1:** store or cache only what is strictly necessary, and display up-to-date data. A long-lived local metadata cache is OK if it is refreshed. No offline audio.

**Commercial**
- **Terms §III.1.1:** for private personal use. **§V.5:** never sell Spotify content or data. **Policy IV.2:** a streaming SDA can't be sold, carry ads or start e-commerce. **Policy III.10:** personal, non-commercial use only. Free for friends is fine. No donations tied to access, no paid tier.

**Attribution and branding** (Design Guidelines, https://developer.spotify.com/documentation/design)
- Spotify metadata and audio "must always be accompanied by the Spotify brand". Use the full logo (icon plus wordmark), green only on black or white, monochrome elsewhere. Minimum 70px logo or 21px icon, with clear space.
- Artwork must be shown unaltered: no cropping, blur or overlays, and **no text or playback controls on top of the artwork**. Corner radius 4px (small or medium) or 8px (large). **Rdio's signature look put play buttons and hover overlays on album art, which conflicts directly.** Put controls beside or below the art.
- Show metadata exactly as provided. Truncation is fine if the full text is reachable.
- Link back to Spotify ("OPEN SPOTIFY" / "PLAY ON SPOTIFY" / "LISTEN ON SPOTIFY", or "GET SPOTIFY FREE" if not installed). **Policy II.4.2:** metadata and art must link back to the Spotify content.
- Likes must write back to Spotify (use the "+" icon), never to your own store.
- **Naming (Policy VI.2 and guidelines):** the app name must not contain "Spotify", must not start with "Spot" or sound like it, and the logo must not resemble Spotify's (green circle, waves). "RIPdio for Spotify" is an acceptable descriptor. "RIPdio" itself is clear of the Spotify naming rules.
- Background color extracted from artwork, with fallback #191414.

---

## 5. Trademark and IP: Rdio

- **Ownership:** Pandora bought Rdio's "key assets" (technology and IP) for $75M in Nov 2015, but **"Pandora is only acquiring assets and not the Rdio brand"** (MacRumors 2015-11-16, https://www.macrumors.com/2015/11/16/pandora-rdio-acquisition/amp). Rdio, Inc. went through bankruptcy and wound down. Who holds any residual Rdio brand rights today (the bankruptcy estate, or nobody) is **UNVERIFIED**. SiriusXM owns Pandora since 2019, but no evidence ties it to the RDIO mark. Pandora's SEC filings list only its own marks.
- **USPTO status** (Justia and markinton summaries via search; direct TSDR fetch was blocked, so **UNVERIFIED against TSDR**):
  - RDIO, Serial 85201390 / Reg. 3993889: **Cancelled, Section 8**, status date 2018-02-16 (https://trademarks.justia.com/852/01/rdio-85201390.html)
  - RDIO, Serial 85414162 / Reg. 4163741: **Cancelled, Section 8**, 2019-02-01 (https://trademarks.justia.com/854/14/rdio-85414162.html)
  - RDIO SELECT (several serials, 864918xx): **Abandoned, no Statement of Use**, 2016-02-29 (https://trademarks.justia.com/864/91/rdio-86491837.html)
  - A tracker lists RDIO as a dead mark (last update 2026-01-14). No 2024 to 2026 revival filing was found.
  - Check TSDR directly (https://tsdr.uspto.gov) for serials 85201390, 85414162 and 77980367 before launch.
- **What that means:** cancelled registrations plus about 10 years of non-use since the Dec 2015 shutdown make abandonment likely (US law presumes abandonment after 3 years of non-use). Residual common-law goodwill can survive, but the risk is low. **"RIPdio" is a commentary or parody name** (rest in peace + Rdio), which signals it is *not* Rdio and lowers confusion risk further. It also clears Spotify's naming rule. Don't use "Rdio" alone as the app name.
- **Copyright is the real exposure, and it doesn't lapse.** Rdio's logo artwork, icon set, illustrations, fonts and exact UI graphics are copyrighted works (now Pandora's, via the asset purchase: "technology and intellectual property"; UNVERIFIED which specific assets). Ship **original redraws**: the same spirit (light, airy, collection-first, left nav, big art grid, the blue accent) but your own vector icons, your own wordmark and licensed fonts. Never ship scraped Rdio PNGs, sprites or CSS.
- **Trade dress basics for software UI:** a UI "look and feel" is protectable as trade dress only if it is non-functional **and** has acquired distinctiveness (secondary meaning) that is *still alive in commerce*. Functional layout choices (left sidebar, album grid, now-playing bar) are not protectable. With Rdio dead for 10 years and no owner using the trade dress, a trade dress claim is weak. Evoking Rdio's layout and color palette is low risk; cloning its logo is not.
- **Practical guardrails:** add a README disclaimer ("Unofficial. Not affiliated with Rdio, Pandora, SiriusXM or Spotify. A tribute."), don't use the Rdio logo, and if anyone sends a letter, rename. This is not legal advice; get a 30-minute trademark lawyer check only if it ever goes public or commercial.

---

## 6. Recommended stack

**SwiftUI-first native macOS app, with AppKit where SwiftUI is weak** (NSTableView or NSCollectionView for big track lists, a custom window chrome for the Rdio look).

Why:
- Playback is **out of process** (the Spotify app via Connect, or the Soloist child process), so you don't need a browser engine or Widevine. That removes the only real reason to choose Electron or Tauri.
- Native gets you `ASWebAuthenticationSession` for PKCE, Keychain for refresh tokens, `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` for media keys and Control Center, a menu bar extra, small memory use, and the "native-feeling" goal.
- Electron would only make sense to run the Web Playback SDK, and Spotify says Electron is unsupported, with Widevine signing extra work through castlabs ECS. Tauri uses WKWebView on macOS, so it inherits the unverified Web Playback SDK question with none of the native benefits.
- If you later want a Web Playback SDK mode, test a hidden WKWebView inside the SwiftUI app (spotiglass's approach) rather than switching stacks.

Architecture sketch:
- `SpotifyAPI` (async/await client, 429 handling that reads the `reason` field, a 10-result search paginator, single-item fetch fan-out with concurrency limits since batch endpoints are gone)
- `PlaybackEngine` protocol with `ConnectEngine` (default: Web API player and the local Spotify app), `SoloistEngine` (Apple Silicon: launches the user-downloaded binary, local WebSocket on 127.0.0.1, warns on the 90-day expiry) and `AppleScriptEngine` (fallback transport only)
- An onboarding wizard for BYO Client ID: open the dashboard, show the exact redirect URI `http://127.0.0.1:<fixed port>/callback`, and tell them to add themselves to User Management and enable Web API.
- Distribution: Developer ID signing plus notarization (a $99/yr Apple account), so friends avoid Gatekeeper warnings. Sparkle for updates. An OSI license (MIT) for your code.

## Open items to verify before building
1. Can a Dev Mode app start playback of a *followed* (not owned) playlist by context URI via `/me/player/play`? This decides whether Rdio's "playlists" view is usable.
2. Does the Web Playback SDK actually play in a macOS WKWebView today (Widevine vs FairPlay)? Only matters if you want a no-app, Intel-compatible mode.
3. Does the Soloist license permit an app to auto-download it from Spotify's GitHub (as Swiftify does), or must the user download it?
4. Current AppleScript dictionary reliability in today's Spotify macOS build.
5. A TSDR check of the RDIO serials, and whether any Rdio, Inc. successor entity exists.
