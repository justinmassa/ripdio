# Rdio visual design research (for RIPdio)

Compiled 2026-12-05. Every claim carries a source. Tags:
- **[V-CSS]** read directly from Rdio's own stylesheets archived on the Wayback Machine (strongest evidence).
- **[V-IMG]** I looked at the screenshot myself.
- **[SRC]** stated by the cited article.
- **[UNVERIFIED]** inference, single weak source, or conflicting sources.

Local copies of the downloaded CSS and screenshots are in `raw/` and `img/` next to this file.

---

## 0. Headline for the builder

The Rdio worth recreating is the **2013 to 2014 web and Mac app**. It was a white, airy, low-chrome app with a light grey toolbar, a left text nav, album art as the only real color, and a **dark bottom player bar tinted with a blurred copy of the current album art**. A list icon in that bar opens a **full-window "now playing" view**: big art on the left and the track list plus "Up next" on the right, all over a heavily blurred enlargement of the cover. One accent blue (about `#008fd5`) is used for links, selected states and primary buttons. Text is grey-blue (`#4b5c66` and `#89949b`), not black. The type was Lucida Grande and Open Sans in 2012-13, then Whitney from mid-2014. See sections 3 and 4.

---

## 1. Eras at a glance

| Era | What it looked like | Sources |
|---|---|---|
| **Aug 2010 launch to early 2012 ("old Rdio")** | Saturated blue page with blue gradients (CSS: `html` background `#3c3c94` under a repeat-x `body_bg.jpg` gradient; Helvetica Neue 13px, body text `#5b6064`, dark panels `#2c3034`, link blue `#3974c5` [V-CSS, 2010 stylesheet]). White lowercase `rdio` wordmark top-left, rounded search field, "Browse Music / People" top nav. Profile header in dark slate with tabs (Dashboard, Queue, History). | [V-IMG] old-UI strip in the MacStories 2012 screenshot https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-5.45.40-PM.png; [SRC] Engadget says the redesign dropped the earlier blue gradients for grey and white https://www.engadget.com/2012/03/13/rdio-redesign-hands-on/ |
| **2010-2011 desktop app (Adobe AIR, then native Mac Mar 2011)** | Dark graphite iTunes-style toolbar: round back/play/forward buttons, volume slider, an LCD-style centre display showing the `rdio` mark, a queue button, shuffle/repeat and a search field. Second row has nav arrows, Home, then Browse Music, New Releases, Top Charts, Recommendations, with Sign In at right. Light grey gradient body. | [V-IMG] https://cdn.macstories.net/002/20522_Rdio-Music.png (MacStories, https://www.macstories.net/news/rdio-gets-a-native-mac-app/); [SRC] TNW calls the look "iTunes-y" https://thenextweb.com/news/streaming-music-service-rdio-launches-app-for-mac-osx |
| **Mar 2012 "New Rdio" (SXSW), led by Wilson Miner** | Full-window and edge to edge. Grey and white palette, iTunes-like. Left column: BROWSE (Heavy Rotation, Recent Activity, Top Charts, New Releases) and YOUR MUSIC (Collection, History, ...), playlists, then now-playing art at the bottom of the column. Centre content. Collapsible right "social" sidebar (network ticker, Who to Follow). Bottom transport bar. Opt-in at first; open to all from May 2012. | [V-IMG] https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-5.50.46-PM.png; [SRC] Engadget https://www.engadget.com/2012/03/13/rdio-redesign-hands-on/ ; MacStories https://www.macstories.net/news/rdio-launches-complete-redesign/ ; TNW (May 2012 rollout) https://thenextweb.com/news/starting-now-the-new-rdio-is-available-to-all-users-of-the-web-and-desktop-apps |
| **Jun 2012 refinement** | "Far more minimalist": more white space, flatter, with key elements left where they were. | [SRC] https://www.engadget.com/2012/06/29/rdio-goes-minimalist-tries-another-redesign-on-for-size/ ; search summary of Gear Live https://www.gearlive.com/news/article/rdio-unleashes-new-lightweight-minimalist-design-q212 |
| **Nov 2012 mobile 2.0 (iOS and Android)** | White, flat. Solid Rdio-blue title bar with a hamburger icon and a centred white title. Album grid with title, artist and song count under each cover. Persistent translucent white mini player at the bottom (art thumbnail, track and artist, prev/play/next, scrubber, shuffle, repeat, queue icon). Slide-out left nav. "Remote Control" reaches mobile (it was already on desktop by March 2012, see #11). | [V-IMG] iPad https://cdn.macstories.net/002/2012-11-27_224649-rdio-main.PNG ; [SRC] https://www.macstories.net/reviews/rdio-2-0/ ; https://techcrunch.com/2012/11/27/rdio-revamps-its-ios-and-android-apps-bringing-improved-looks-navigation-new-playback-controls-more/ |
| **Mar to May 2013 (iOS, then Mac/web on 2013-05-29)** | Big change: the **bottom player bar turns dark with a blurred-artwork background**, and a list icon opens the full-window blurred "now playing" view with track list and queue. Bigger album art in grid view. | [V-IMG] https://cdn.macstories.net/002/2013-05-29%2003-21-44-rdioplayer-main.PNG and https://cdn.macstories.net/002/2013-05-29%2003-21-44-rdioplayer-art.PNG ; [SRC] https://www.macstories.net/news/rdio-for-mac-gets-new-player/ ; https://www.cultofmac.com/news/rdio-mac-app-updated-to-be-way-more-friendly |
| **Sep 2014 redesign (internal CSS codename probably "mordecai" [UNVERIFIED])** | Even more white space. Left nav becomes Trending, New Releases, Recommendations, People, Browse, then COLLECTION: Favorites, Downloads, Playlists. Home is built from "stories". Heart = Favorites. Stations are everywhere. Player bar is still blurred art. Fonts switch to **Whitney**. | [V-IMG] https://www.cultofmac.com/wp-content/uploads/2014/09/Screen-Shot-2014-09-04-at-8.10.40-AM.jpg ; [SRC] https://techcrunch.com/2014/09/04/rdio-free-station-redesign ; https://thenextweb.com/news/rdio-updates-apps-web-client-major-redesign ; https://www.androidcentral.com/rdio-refreshes-its-web-and-mobile-apps-better-highlight-its-free-radio ; [V-CSS] Whitney in the 2014 CSS (section 3) |
| **2015 until shutdown (2015-12-22)** | No distinct "2015 redesign" found. A Fox News/Laptop Mag piece dated 2015-11-04 describes the March 2012 layout and mentions SXSW, so it is almost certainly a misdated 2012 article. The 2015 marketing CSS still uses Whitney and the same greys. Treat late 2014 as the final design. | [SRC] https://www.foxnews.com/tech/spotify-killer-hands-on-with-the-new-rdio.print ; [V-CSS] 2015 marketing CSS ; shutdown date per Wikipedia https://en.wikipedia.org/wiki/Rdio |

---

## 2. Screenshot inventory

HTTP 200 means I checked on 2026-12-05 that the URL serves an image. "Viewed" means I looked at it.

| # | Era | Platform | Shows | URL | Status |
|---|---|---|---|---|---|
| 1 | 2011 | Mac native app | Empty-state window: dark toolbar, LCD display, nav row | https://cdn.macstories.net/002/20522_Rdio-Music.png | 200, viewed |
| 2 | Mar 2012 | Web | Old blue UI with a "A new Rdio is coming" banner (old logo, blue header, profile tabs) | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-5.45.40-PM.png | 200, viewed |
| 3 | Mar 2012 | Web | New UI: left nav (BROWSE / YOUR MUSIC with icons), profile header, Queue/History/Collection tabs | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-5.50.46-PM.png | 200, viewed |
| 4 | Mar 2012 | Web | Profile page: header (avatar, name, location, social icons), sub-tabs Queue/History/Collection, stat counts (Playlists, Reviews, Followers, Following) at right, "Top Albums" grid 4 across with title, artist and a friend avatar per tile, "Play Station" button | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-5.48.54-PM.png | 200, viewed |
| 5 | Mar 2012 | Web | Right social sidebar: tabs "Your Network" / "Who to Follow", collapsible ONLINE and OFFLINE groups, avatar + name + "Artist - Track" now playing | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-5.59.09-PM.png | 200, viewed |
| 6 | Mar 2012 | Web | Popover from the network ticker: "<friend> is listening to an album", album row with play circle and "+" menu, CURRENT SONG row with duration | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-5.59.44-PM.png | 200, viewed |
| 7 | Mar 2012 | Web | Dragging an album onto a playlist in the left nav: a translucent drag card (art, title, "22 songs") floats over the list, target row highlighted | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-6.04.34-PM.png | 200, viewed |
| 8 | Mar 2012 | Web | Search-as-you-type: blue "Search for 'oasis'" header row in a dropdown, results with art, name and type (Artist / track with album and duration) | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-6.04.49-PM.png | 200, viewed |
| 9 | Mar 2012 | Web | Collection toolbar: filter field, grid/list segmented toggle (grid selected, dark), "Artist" sort dropdown, "Play Station"; large album tiles with friend avatar | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-6.14.45-PM.png | 200, viewed |
| 10 | Mar 2012 | Web | Playlist page detail: "17 songs (1:20:29)", Download/Share buttons, Publish checkbox, "Collaboration Off" dropdown, 2x2 or 3x3 mosaic playlist art, CREATOR and ARTISTS IN THIS PLAYLIST sidebar sections, red EXPLICIT badge, green collection checks | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-6.18.36-PM.png | 200, viewed |
| 11 | Mar 2012 | Mac app 2.0 | **Remote Control Mode bar**: "Rdio is playing elsewhere..." with a blue PLAY HERE INSTEAD button | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-6.22.39-PM.png | 200, viewed |
| 12 | Mar 2012 | Mac app 2.0 | **Full 2012 window:** unified light toolbar (traffic lights, back/forward, search, user name, gear, people icon, fullscreen), grey `#e1e6e9` left nav with blue selected row (Heavy Rotation), BROWSE / YOUR MUSIC (Collection, History, Queue) / PLAYLISTS (with a search icon), now-playing art + title at the foot of the nav, 3-across album grid with hover play button and green check, grey bottom transport bar (prev/pause/next, scrubber, time, volume slider, shuffle, repeat, queue) | https://cdn.macstories.net/002/28967_Screen-Shot-2012-03-13-at-6.23.09-PM.png | 200, viewed |
| 13 | Nov 2012 | iPad | Blue title bar, 5-column album grid, translucent bottom player | https://cdn.macstories.net/002/2012-11-27_224649-rdio-main.PNG | 200, viewed |
| 14 | Nov 2012 | iPad | Pre-2.0 iPad: persistent left sidebar (search, user, BROWSE, YOUR MUSIC incl. Queue, PLAYLISTS), blue title bar, track list with mini player at bottom | https://cdn.macstories.net/002/2012-11-27_224642-rdio-ipad-sidebar.PNG | 200, viewed |
| 15 | Nov 2012 | iPad | Stretched list layout | https://cdn.macstories.net/002/2012-11-27_224655-rdio-ipad-blownup.PNG | not checked |
| 16 | Nov 2012 | iPhone | Two screens: album track list (blue title bar, album header, green collection checks, red EXPLICIT) with "Rdio is playing elsewhere" mini bar; full-screen player (huge art, NOW PLAYING strip, blue PLAY HERE INSTEAD pill) | https://cdn.macstories.net/002/2012-11-27_224527-rdioiphone1.jpg | 200, viewed |
| 17 | Nov 2012 | iPhone | Two screens: unified player scrolled to the track list (blue speaker icon on the playing track, scrubber at bottom); History list with art, EXPLICIT tags and disclosure chevrons | https://cdn.macstories.net/002/2012-11-27_224855-rdio-iphone-2.jpg | 200, viewed |
| 18 | Nov 2012 | iOS/Android | TechCrunch gallery pages (iPad lineup, Android before and after) | https://techcrunch.com/2012/11/27/rdio-revamps-its-ios-and-android-apps-bringing-improved-looks-navigation-new-playback-controls-more/rdio-ipad-lineup_en/ , .../rdio-android-before/ , .../rdio-android-lineup_en/ | attachment pages |
| 19 | Mar 2013 | iPhone | Album list view | https://media.thenextweb.com/2013/03/rdio-list.avif , https://media.thenextweb.com/2013/03/rdio-ios.avif | not checked |
| 20 | May 2013 | Mac app | **Best reference.** Playlist page, left nav, dark blurred-art player bar | https://cdn.macstories.net/002/2013-05-29%2003-21-44-rdioplayer-main.PNG | 200, viewed |
| 21 | May 2013 | Mac app | **Best reference.** Full-window now-playing: art left, numbered tracks right, blurred background | https://cdn.macstories.net/002/2013-05-29%2003-21-44-rdioplayer-art.PNG | 200, viewed |
| 22 | May 2013 | Mac app | Same now-playing view (another user's account) | https://www.cultofmac.com/wp-content/uploads/2013/05/rdio.jpg | 200, viewed |
| 23 | 2013-14 | Web/desktop | Full-bleed now-playing with blue `rdio` logo in a white header, "UP NEXT" section, large art (from Ryan Sims's portfolio) | https://thegreatdiscontent.com/wp-content/uploads/2021/10/rdio-player-stvincent.jpg | 200, viewed |
| 24 | 2013-14 | iPhone | iPhone app (Ryan Sims portfolio) | https://thegreatdiscontent.com/wp-content/uploads/2021/10/rdio-iphone.jpg | 200 |
| 25 | 2013 | Marketing | "Discover Music" billboard | https://thegreatdiscontent.com/wp-content/uploads/2021/10/rdio-billboard-helena-price.jpg | not checked |
| 26 | Sep 2014 | Mac app | New left nav (Trending, ...), "Introducing an even better Rdio" modal, album grid, blurred player bar | https://www.cultofmac.com/wp-content/uploads/2014/09/Screen-Shot-2014-09-04-at-8.10.40-AM.jpg | 200, viewed |
| 27 | Sep 2014 | iOS/web | TNW lead and Home screenshot | https://media.thenextweb.com/2014/09/0903_rdio.avif , https://media.thenextweb.com/2014/09/0903_rdio2.avif (the old .jpg path now redirects) | not checked |
| 28 | 2012-13 | Android | Phone photo: slide-out nav (user, BROWSE: Heavy Rotation selected in blue, Recent Activity, Top Charts, New Releases; YOUR MUSIC: Collection, Playlists, History, Queue; then Settings, Sync) over a blue-barred album grid (image reused by Android Central in 2014) | https://cdn.mos.cms.futurecdn.net/GfRNNbZSEheH4UUAECh6vB.jpg | 200, viewed |
| 29 | 2014 | Web (logged out) | Marketing landing: white `rdio` logo top-left, full-bleed blurred album art in pink/purple, huge letter-spaced word with an album cover set into one letter, tagline, blue Facebook "Continue" button | https://cdn.mos.cms.futurecdn.net/6b17d8b1ddd06296246013f8a60c690d.jpg | 200, viewed |
| 30 | 2011 | Mac app | Artist page in the Mac app | https://thenextweb.com/files/2011/03/rdio_for_mac_artist.jpg (redirects; may be dead) | 301 |
| 31 | 2010 | Logo | Launch-era logo | https://techcrunch.com/wp-content/uploads/2010/06/rdio-logo.png | 200 |
| 32 | 2011 | Icon | Wilson Miner's Rdio icon for Fluid (Miner's own host) | http://media.wilsonminer.com/share/shrapnel/fluid/rdio-fluid.png (linked from https://cra.mr/2011/02/08/using-os-x-media-keys-in-rdio-desktop) | not checked |
| 33 | 2012 | Dribbble | Fan concepts only ("Rdio desktop music player", dark version), not official | https://dribbble.com/tgerken/collections/59948-Ui-metro-interfaces | fan work |

Places to look for more:
- Wayback snapshots of rdio.com: http://web.archive.org/web/20100901065318/http://www.rdio.com:80/ , http://web.archive.org/web/20120902004940/http://www.rdio.com:80/ , http://web.archive.org/web/20140901233057/https://www.rdio.com/ . These are logged-out marketing pages, since the player needed a login.
- Album art URL pattern on the 2014 homepage: `http://img00.cdn2-rdio.com/album/.../square-600.jpg` and `square-1200.jpg`. Rdio served square art at 600 and 1200 px [V-CSS/HTML, 2014 homepage].

---

## 3. Visual tokens

### 3.1 Colors

From Rdio's own stylesheets on the Wayback Machine. All [V-CSS]. Some captures are gzip-compressed, so use `curl --compressed`.
- 2010 old blue UI: https://web.archive.org/web/20101112185409/http://www.rdio.com/media/css/11827ebb9a9eb3321d1d2597ba14ce73/rdio.datauri.css
- 2012-08 app: https://web.archive.org/web/20120824002821/http://www.rdio.com/media/client/core.rdio.datauri.d4b6e0d0cdc736b45508a58e3cac8f84.css
- 2013-01 app: https://web.archive.org/web/20130108040422/http://www.rdio.com/media/client/core.rdio.rdio.datauri.31da6240d1026f2abf1f3d6f9236bee1.css
- 2012 marketing: https://web.archive.org/web/20120902004940/http://ak.rdio.com/media/marketing/css/main.0f0cce395e32d6155bcd543a284857ee.css
- 2014 "mordecai" base (fonts only): https://web.archive.org/web/20140725201123/http://rdio1-a.akamaihd.net/media/client/core.mordecai.datauri.3501b3dfb2625c78d7da8e3dc90997f1.css
- 2014 embed player: https://web.archive.org/web/20140921013505/https://rdio1-a.akamaihd.net/media/client/core.rdio-embed.datauri.dabf30b5974c186b9fe5f71e2e2b00ab.css
- 2015 marketing: https://web.archive.org/web/20150602171343/https://rdio1-a.akamaihd.net/media/client/core.rdio-marketing.datauri.1ded407d65449778db61a8307878443b.css
- Pixel samples from screenshots are marked [V-IMG sample]. Those are JPEG/PNG readings, so expect plus or minus a few values.

| Role | Hex | Where it is used |
|---|---|---|
| **Rdio blue, accent** | `#008fd5` | selected tab text (`.tabs .tab.selected a`), blue button border/gradient, marketing links (2012-2015) |
| Blue button top / hover | `#1ea1e3` / `#0086c9` | `.button.blue` gradient (60% stop) and hover |
| Blue button border | `#0070a8` | `.button.blue` border |
| 2014-15 blue variants | `#017cb8`, `#21b5fd`, `#0096df`, `#007ebc` | marketing/embed buttons and links |
| Logo-ish blue per third party | `#007dc3` | designpieces.com, citing Wikipedia https://www.designpieces.com/palette/rdio-color-palette-hex-and-rgb/ **[UNVERIFIED]**. Not found in the CSS. Prefer `#008fd5`. |
| **Primary text, dark slate** | `#4b5c66` (2012-13), `#32393d` (2014-15) | links (`a`), inputs, sidebar, headings |
| **Secondary text, grey-blue** | `#89949b` (2012-13), `#94999c` (2014-15) | `html` default text color, section headers, artist names, placeholders |
| Borders / dividers | `#b8c3c9`, `#e1e6e9`, `#e1e4e6` | button borders, tracklist divider (`2px solid #e1e6e9`) |
| Light surfaces | `#f5f7fa`, `#ebeff2`, `#f0f2f4`, `#f2f4f5` | button gradient, panel fills |
| Page background | `#ffffff` | `body{background-color:white}` |
| Destructive red | `#d61515` / `#bf1313`, explicit badge `#cc4747`, later `#ff5d5d` | red buttons, "explicit" badge |
| Success green | `#2cb34f` | success message, and the green "in collection" check in the 2013 screenshot [V-IMG] |
| Player bar | near-black overlaid on blurred album art | [V-IMG] #20, #21, #26 |
| Toolbar (2013-14 Mac) | about `#e9eef0` fading to `#e0e6e8` at the bottom edge; `#e8e9ed` in 2014 | [V-IMG sample] #20, #26 |
| 2012 left nav and transport bar fill | `#e1e6e9` | [V-IMG sample] #12, matches the CSS border token |
| 2012 selected nav row | about `#19abf3` (gradient) | [V-IMG sample] #12 |
| iOS 2012 title bar | about `#0f7acb` | [V-IMG sample] #13 |
| Logo blue (2013-14 header) | about `#0092d9` | [V-IMG sample] #23, consistent with `#008fd5` |

### 3.2 Typography [V-CSS]
- **2012-2013 app:** base `html{font-family:"lucida grande",tahoma,verdana,arial,sans-serif;font-size:12px;line-height:18px;color:#89949b}`. Display text (artist name on the album header, stat numbers) uses `"Open Sans",Arial,Helvetica,sans-serif` with `-webkit-font-smoothing:antialiased`. Album header artist line is 20px Open Sans in `#89949b`. Stat numbers are 24px/30px Open Sans in `#4b5c66`.
- **2012 marketing site:** Typekit `proxima-nova` and `freight-sans-pro` (Typekit kit `aqk0kdr`). Marketing only.
- **2014-2015 app and site:** **Whitney** (Hoefler & Co.): `"Whitney 4r", Helvetica, Arial, sans-serif` for text, and `"Whitney SSm 5r"` (ScreenSmart) for UI and buttons. Weights 4r/4i/5r/5i plus SSm 5r/6r.
- Section headers: `text-transform:uppercase; font-size:10px; color:#89949b`, for example "BROWSE", "YOUR MUSIC", "PLAYLISTS", "COLLECTION", "UP NEXT" [V-CSS + V-IMG].
- In screenshots, track titles are regular weight in dark slate, with artist and album underneath in lighter grey [V-IMG #20].
- **RIPdio advice:** use SF Pro Text with these sizes and colors, or Whitney if you license it. Lucida Grande ships with older macOS but is no longer a system UI font.

### 3.3 Shape, shadow, motion tokens [V-CSS]
- Button: `border:1px solid #b8c3c9; border-radius:4px; line-height:26px; padding:0 10px; background` is a white to `#f5f7fa` gradient; `box-shadow:0 1px 0 rgba(0,0,0,.07)`. Blue button: `box-shadow:0 1px 0 rgba(0,0,0,.14); text-shadow:0 -1px 0 rgba(0,0,0,.2)`.
- Inset field: `inset 0 1px 1px rgba(0,0,0,.1)`. Pill and round controls use `border-radius:1000px`.
- `0 0 10px rgba(0,0,0,.8)` (2014 embed CSS, on `.btn.hide_list`). Embed player only, so do not generalise it.
- Only transitions found: `opacity 0.2s ease-in` (2014, on `.menu.hover`) and `background 200ms linear` (2010 old UI). Hover reveals were mostly instant show/hide via `display` [V-CSS]. Shadows overall are very subtle: 1px hairlines rather than drop shadows.

### 3.4 Light vs dark
- The app was **light**: white body, light grey toolbar. Dark appears only in the player bar and the now-playing overlay, both tinted by blurred art. Head of product design Geoff Koops explicitly rejected dark, moody media-app themes as confining and dated, and said color should come from the artwork, with the dominant artwork color washed over the page [SRC] https://box.zurb.com/soapbox/geoff-koops-and-mike-towber-s-soapbox .

### 3.5 Logo
- Lowercase wordmark `rdio`. The final letter is drawn as a circle with a tail, so the "o" reads as a music note or speech bubble. White on blue in the old UI and in the 2012 dark header [V-IMG #2, #3]. **Blue on white** in the 2013-14 header [V-IMG #23]. Grey in the 2011 Mac app LCD display [V-IMG #1].
- The 2010 square app icon was a rounded square with the note-"o" glyph [V-IMG, small icon in #2] **[shape partly UNVERIFIED]**.
- Logo files: https://techcrunch.com/wp-content/uploads/2010/06/rdio-logo.png ; Wikipedia `Rdio.svg` https://en.wikipedia.org/wiki/Rdio . **Trademark note:** the name and logo belong to Pandora/SiriusXM. Do not ship them in RIPdio.

### 3.6 Icons
- Line-style glyph icons in the nav: a dial-like icon for Heavy Rotation, a list for Recent Activity, a chart for Top Charts, a calendar grid for New Releases, a stack for Collection, a clock for History [V-IMG #20]. Monochrome grey, about 14px.
- Track rows: circular play button outline on hover, green check-with-caret for "in collection", circled "x" to remove, "+" with caret for the add menu, a "..." button in a circle for more actions [V-IMG #20, #21].
- Transport: solid white glyphs for prev, play/pause, next, volume, and a list (queue) icon [V-IMG].

---

## 4. Layout (2013-2014 web/Mac, the target)

Built from screenshots #20, #21, #23 and #26 [V-IMG] unless noted.

**Window chrome / top bar (light grey, about 41px measured on #20, assumed 1x):** a unified toolbar, with the traffic lights sitting in the same row as the controls (no separate title bar). It holds back/forward button pair, a long rounded (pill) search field, and at the right the user name with a caret menu, account credit (e.g. "$81.00"), a notification bell with a blue count badge, a people/follow icon, and a fullscreen icon.

**Left nav (about 200px, white, no background tint, plain text links with icons):**
- *2012-2013 order:* BROWSE: Heavy Rotation, Recent Activity, Top Charts, New Releases. YOUR MUSIC: Collection, History. PLAYLISTS: every playlist, with "by <owner>" in grey for subscribed ones; the selected one turns blue. [V-IMG #20; also SRC MacStories 2.0 https://www.macstories.net/reviews/rdio-2-0/]
- *Sep 2014 order:* Trending, New Releases, Recommendations, People, Browse; then COLLECTION: Favorites, Downloads, Playlists. Selected item in blue. (Home was added soon after; the modal says "Coming soon".) [V-IMG #26]
- In 2012 the now-playing album art sat at the bottom of the left column [SRC Engadget 2012]. From May 2013 it moved into the bottom bar and the overlay.

**Main content:** generous padding. On a playlist or album page: a square art tile (about 80px; the CSS uses `catalog_header{margin-left:80px}`), a large title, "by <owner>" in grey 20px, a description line, right-aligned stats ("Plays 6", "Subscribers 0"), and a "..." circle button. Then a row of bordered buttons (Add Playlist with caret, Edit, Share, Buy MP3s) and the song count with duration at the right. Then an inline "Find a song to add to this playlist" search row. Then a track list with 68px rows (measured on #20): number (becomes a play circle on hover or while playing), 36px art thumbnail, title over "Artist – Album", duration, collection check, remove "x". Rows are separated by 1px `#e1e6e9` hairlines. [V-IMG #20, V-CSS]

**Right sidebar:** in 2012 a social and network sidebar that could be closed [SRC Engadget/MacStories 2012]. On artist and album pages the CSS has a 200px right sidebar (`.right_sidebar_layout{padding-right:220px}`, `.sidebar{width:200px}`) holding the artist image and stats [V-CSS]. Gone from the main shell by 2013 [V-IMG #20].

**Bottom player bar (about 91px measured on #20, full width, dark):** a **blurred, darkened copy of the current album art** fills the bar. Left: prev, play/pause, next (large white glyphs). Centre: "Track — Artist" in white, elapsed time, a thin white scrubber, total time; shuffle and repeat sit at either end of the scrubber (2014). Right: volume icon, then a queue/list icon. In 2014 the list icon becomes a thumbnail of the current album art. [V-IMG #20, #26; SRC https://www.macstories.net/news/rdio-for-mac-gets-new-player/]

**Now-playing overlay (opened from the list icon; closed with an "x" at top right):** covers the content area under the top bar. Background is an enlarged, heavily blurred copy of the art (gaussian, darkened). Left half: large square art (about 300-575px) with title and artist centred over the lower part of the art (2013) or below it (2014), and shuffle/repeat icons under it. Right half: current track with a speaker icon, an "UP NEXT" header with a hairline, a source item (album thumb, name, a pill with track count and caret), then numbered tracks in white with grey durations and "+" menus. The player bar stays at the bottom. [V-IMG #21, #23]

**Grids:** album grid tiles in 2014 measure about 191px squares with 30px gutters, 4 across in a roughly 1140px window [V-IMG #26, measured; screenshot scale assumed 1x]. In 2012 the Mac grid was 3 across in a small window with a friend avatar or heart to the right of each title [V-IMG #12]. Playlist art without a custom image is a mosaic of member album covers [V-IMG #10]. The iPad 2012 grid was 5 across with title, artist and "N songs" beneath [V-IMG #13]. The CSS defines `grid_item` and `medium_grid_item` sizes; the play button sits 10px or 22px from the bottom-left [V-CSS]. Art is square and unframed, shown edge to edge with no rounded corners or drop shadows.

**Album art usage:** art is the main source of color, as backgrounds (blur), grid tiles, thumbnails in rows, and the bottom bar. Miner said the 2012 design spent space on artwork and graphics and less on chrome [SRC, search summary of Wired/Creative Bloq 2012 https://wirednews.pages.dev/2012/03/rdio-redesign-sxsw]. Koops called artwork the team's most precious ingredient [SRC Zurb].

**Responsive:** the 2012 layout adapted to window size, showing more content and bigger art on large screens [SRC, search summary of 2012 coverage, **UNVERIFIED** beyond that].

---

## 5. Micro-interactions and motion

- **Hover on album art:** an overlay reveals a **play button at bottom-left** and an **action menu at top-right** (`.grid_item .album_image:hover .overlay *{display:block}`) [V-CSS]. In 2012 the hover actions were add to collection, add to playlist, share, and sync to mobile [SRC Engadget 2012]. Friend avatars appeared under art that friends had played [SRC Engadget 2012].
- **Drag and drop everywhere:** drag albums or tracks onto playlists in the nav [SRC Engadget 2012], drag onto a friend's avatar to share [SRC MacStories 2012], and drag queue entries to reorder [SRC Gizmodo https://gizmodo.com/10-tricks-to-make-yourself-an-rdio-master-1662559339]. Implementation: jQuery UI draggable, with a 25px badge pinned to the cursor's top-left showing an "allowed" or "not allowed" glyph, and a 2px black insertion line between rows (`.sortable_separator`) [V-CSS].
- **Queue item controls:** "x" to remove, up-arrow to move to the front, a per-row play button to jump, and a "..." menu [SRC Gizmodo].
- **Drag card:** while dragging, a translucent white card with the art, title and track count follows the cursor, and the target playlist row highlights [V-IMG #7].
- **Search-as-you-type** dropdown, with the first row a blue "Search for ..." action [V-IMG #8].
- **Grid/list toggle** on Collection [V-IMG #9].
- **Popovers instead of page loads (2012):** albums open in panels so you return to your scroll position [SRC MacStories 2012].
- **Transitions:** the only CSS transition found was `opacity .2s ease-in` [V-CSS]. The now-playing view and blur were the "motion" moments. Exact animation curves are **UNVERIFIED**.
- **Remote Control:** each Rdio client is either the player or a remote. When another device is playing, a bar appears: a remote icon, "Remote Control Mode", "Rdio is playing elsewhere but can...", and a blue **PLAY HERE INSTEAD** button [V-IMG #11]. The iOS version shows the same blue button [SRC MacStories 2.0]. It was already in Mac app 2.0 by 13 March 2012 [V-IMG #11] and reached mobile via the Android beta in Oct 2012 [SRC search summary of https://www.androidpolice.com/2012/10/19/rdio-beta-review-bugs-aside-spotify-could-learn-a-thing-or-two-from-this-app/] and iOS 2.0 in Nov 2012. On iPhone the bottom mini player shows "Rdio is playing elsewhere" with the other device's avatar, and the now-playing screen shows a blue pill button reading PLAY HERE INSTEAD with a speaker icon [V-IMG #17]. The queue syncs across devices in under 2 seconds [SRC MacStories 2.0].
- **Mobile:** edge swipe reveals the left nav; the queue button turns into the current art [SRC MacStories 2.0].

---

## 6. The Rdio Mac desktop app

- **2010 to early 2011: Adobe AIR** app with no media-key support. Users worked around it with KeyRemap4MacBook and Keyboard Maestro, or ran rdio.com in Fluid [SRC https://cra.mr/2011/02/08/using-os-x-media-keys-in-rdio-desktop].
- **March 2011: "native" OS X app** downloaded from rdio.com, not the Mac App Store. iTunes-like look with dark blue controls [SRC https://www.macstories.net/news/rdio-gets-a-native-mac-app/ ; https://thenextweb.com/news/streaming-music-service-rdio-launches-app-for-mac-osx]. Media keys controlled playback [SRC TNW]. It imported the iTunes library to seed your Collection [SRC TNW].
- **Architecture: essentially a native shell around the web client.** Engadget says the 2012 desktop apps closely mirror the web UI [SRC https://www.engadget.com/2012/03/13/rdio-rolls-out-redesigned-website-and-desktop-apps-promises-to/]. The site shipped `desktop_app.css` and `desktop_app_rdio2.css` stylesheets [V-CSS/HTML, 2014 homepage asset map]. One summary says MacStories called it largely web-based **[UNVERIFIED wording]**. Treat it as a WebKit wrapper with native additions: media keys, Dock, downloads.
- **Download URL:** `http://rdio0-a.akamaihd.net/media/static/desktop/mac/Rdio.dmg` [V-HTML 2014 homepage]. Softpedia lists the last version as 2.38 https://mac.softpedia.com/get/Internet-Utilities/Rdio.shtml .
- **Mini player:** Softpedia describes a compact mode with play/pause, track info, volume and skip **[UNVERIFIED; one source]**. The fullscreen and compact icon at the top right of the 2013 screenshot may be that toggle [V-IMG #20, inference].
- **Menu bar:** no evidence of a built-in menu bar item. Third-party tools (Skip Tunes, Music Control, Plaaying) supplied one [SRC search results]. **Gap RIPdio could fill.**
- Media keys were fixed for 10.8 in 2012 and again in 2014 per the Softpedia changelog **[UNVERIFIED; the page returned 403 to me]**.

---

## 7. People

| Person | Role | Source |
|---|---|---|
| **Wilson Miner** | Head of design from launch (2010) through the March 2012 redesign; formerly Apple.com and EveryBlock, co-creator of Django; later Facebook | https://techcrunch.com/?p=120226 ; https://usesthis.com/interviews/wilson.miner/ (2011) ; https://www.creativebloq.com/design/wilson-miner-social-music-design-6126269 |
| **Ryan Sims** | Designed on every version since 2010 (joined March 2011 after helping Miner on comps); Head of Design 2012 to about 2015; led a 10-person team; later Adobe | https://thegreatdiscontent.com/interview/ryan-sims ; https://designerfund.com/blog/day-in-the-life-rdio-ryan-sims |
| **Geoff Koops** | Visual design lead, then Head of Product Design (2014 redesign, Home "stories", artwork color wash) | https://box.zurb.com/soapbox/geoff-koops-and-mike-towber-s-soapbox |
| **Mike Towber** | First dedicated UX hire, later Head of UX | same Zurb page; Designer Fund |
| **Jason Norris** | Front-end engineer on the 2014 web redesign | search summary of https://www.creativebloq.com/netmag/minimal-redesign-rdio-lets-music-be-star-51411618 |
| **Rod Naber**, **Jessica Jarvis** | Designers (2013) | Designer Fund |
| **David Cramer** (cra.mr) | Not Rdio staff; wrote the 2011 media-keys workaround | cra.mr |

Talks and posts worth reading: the Zurb Soapbox with Koops and Towber (principles, artwork color, tooling); The Great Discontent interview with Sims (2014); Designer Fund "Day in the life" (2013); the Creative Bloq interviews (2012 Miner; 2014 team); a Ryan Sims podcast on growing the Rdio design team https://www.everand.com/podcast/418799242/ . Not retrieved (403): Bryan Clark, "Rdio, you'll be missed" https://medium.com/@bryanjclark/rdio-you-ll-be-missed-4322d2e7fbc4 , and Weightshift "On Rdio" https://medium.com/weightshift-memo/on-rdio-ad9ba1fb43e7 . Both are likely good sources of interaction details; open them in a browser.

---

## 8. Gaps and caveats
- No official brand guide found. Hex values come from shipped CSS, which is better evidence than a guide.
- The 2014-15 *app shell* CSS (`core.rdio.*` on the akamai hosts) did not turn up: my CDX queries returned nothing, possibly from timeouts, so this is not proven absent. The 2014 tokens come from the embed-player and marketing CSS, which share the button and type system.
- No video walkthrough was retrieved. A YouTube search for "Rdio 2013 web app tour" or "Rdio desktop 2014" is the next step for motion.
- The 2015 "redesign" is not confirmed (see section 1).
- One search summary said Miner "designed every version since 2010 and became head of design in 2012". The primary page (The Great Discontent) says that about **Ryan Sims**, so it is attributed to Sims here.
