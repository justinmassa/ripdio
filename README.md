<p align="center"><img src="docs/brand/ripdio-wordmark-1600.png" alt="RIPdio" width="480"></p>

# RIPdio

I made RIPdio for friends who still miss Rdio.

RIPdio is a free Mac app that looks and works like Rdio did in 2014, and plays your music through your own Spotify account. Albums come first, the queue is yours, and the blurred album art sits behind the player bar the way it used to. :)

RIPdio is an unofficial fan tribute. It is not affiliated with or endorsed by Rdio, Pandora, SiriusXM or Spotify.

<p align="center">
  <img src="docs/screenshots/home.png" alt="RIPdio Home: Keep listening and New from your artists" width="720"><br>
  <img src="docs/screenshots/now-playing.png" alt="Now playing, with the album's songs up next" width="720"><br>
  <img src="docs/screenshots/mini-player.png" alt="The mini player" width="480">
</p>

## What you get

- Rdio's final design: Home, Trending, New Releases, Recommendations, Browse, Favorites, playlists, artist and album pages, now playing and the player bar.
- An album-first queue with Rdio's clicks. Click to play now. Cmd-click to play now, then go back to what was playing. Shift-click to play next.
- Stations built around an artist, You FM, and AutoPlay when your queue runs out.
- rAIdio, an optional helper that turns a sentence ("rainy Sunday jazz, nothing too sleepy") into a playlist, using your own AI account.

## What you need

- A Mac with macOS 14 or later.
- Spotify Premium. Spotify only lets another app control Premium accounts.
- The Spotify app for Mac, installed and signed in once. RIPdio plays through it and keeps it in the background, out of your way.
- Permission for RIPdio to control Spotify. The first time RIPdio plays, macOS asks whether RIPdio may control Spotify. Click Allow; that keeps RIPdio well inside Spotify's daily request limit. If you clicked Don't Allow, turn it on in System Settings, Privacy & Security, Automation, RIPdio, Spotify. RIPdio still works without it, using more requests.
- RIPdio doesn't keep track of your phone or speakers. If Spotify moved to one, choose Controls > Move Spotify to This Mac to bring it back.
- A free Spotify developer app. Spotify limits each developer app to a few people, so everyone who uses RIPdio makes their own. Setup walks you through it in a few minutes.

Spotify is the only required setup. The rest is optional:

- A free ListenBrainz account, so RIPdio can use your own listening history.
- An AI key (Anthropic, OpenAI, Google Gemini, or an OpenAI-compatible server) for rAIdio and AI Recommendations. Your AI provider may charge you for what you use.

### What works with and without the optional parts

- **Without ListenBrainz or an AI key:** playback, Favorites (your Spotify Liked Songs, saved albums and followed artists), playlists, search, New Releases, Trending (Everyone is ListenBrainz's public charts, no account needed), Browse by genre, and Stations (similar artists from ListenBrainz's public data, no account needed).
- **Recommendations** need either an AI key plus a few words about your taste, or a ListenBrainz account with some listening history. With both, your AI picks from your real history, which gives the best results. With neither, the Recommendations page explains the two options.

### Good to know

- Spotify limits how many requests a hobby app can make per day. The number isn't published, and it counts per developer account. Each song RIPdio starts costs one request, including the next song of an album or playlist and Next. (Starting songs that way keeps Spotify's own app from jumping to the front.) Pausing, seeking and showing what's playing cost nothing. If you hit the limit, songs still start, but Spotify's window may flash up. Settings shows today's count, and when the limit resets if you've hit it.
- Playlists you made or collaborate on work fully. Playlists made by other people, or by Spotify, play whole, but RIPdio can't show their song list. That's been Spotify's rule since February 2026. Make your own copy in Spotify to see its songs.
- Hearts save to Spotify: songs to Liked Songs, albums to your Library. RIPdio keeps a copy of your library on your Mac so it doesn't have to ask Spotify again; signing out deletes it. The only things stored just in RIPdio are your play queue and recently played.

## Install

Download the latest zip from the [Releases page](https://github.com/justinmassa/ripdio/releases), unzip it and drag RIPdio to Applications. It updates itself after that.

### If someone sent you RIPdio

1. Unzip the file and drag RIPdio into your Applications folder. Open it from there, not from Downloads.
2. Double-click RIPdio. macOS asks once whether to open an app downloaded from the internet; click Open. RIPdio is signed and checked by Apple, so you won't see an "unverified developer" warning. It runs on both Apple Silicon and Intel Macs.
3. Follow the setup guide. Make your own Spotify developer app; don't borrow the sender's Client ID. Spotify counts requests per developer account, so sharing one would use up both of your daily limits.
4. Spotify sometimes pauses a brand-new developer app for up to a day after its first few requests. If Settings shows a pause, leave it; it lifts on its own. Don't delete and recreate the app.
5. From version 0.2.0 on, RIPdio updates itself. When a new version is out it offers to install it, or choose RIPdio > Check for updates. Your setup and library stay.
6. If something looks wrong, send the person who gave you RIPdio a note with your macOS version, whether your Mac is Apple Silicon or Intel, and a screenshot.

### Build it from source

1. Install Xcode (from the App Store) and XcodeGen: `brew install xcodegen`
2. In this folder, generate the project: `xcodegen generate`
3. Open `RIPdio.xcodeproj` in Xcode and run the RIPdio scheme.
4. To run the tests: `swift test --package-path Packages/RIPdioKit`
5. Builds signed ad hoc ask for permission to control Spotify again after every rebuild. `scripts/dev-build.sh` signs with your Apple Development certificate so the answer sticks.

## First run

The first time you open RIPdio, a setup guide walks you through everything. Each step has a Check button that tells you exactly what to fix if something is off.

1. Create your Spotify developer app at Spotify for Developers. Use the redirect URI `http://127.0.0.1:43821/callback`, tick Web API, then add your own name and Spotify email under User Management.
2. Paste the app's Client ID into RIPdio and sign in to Spotify in your browser.
3. Optional: ListenBrainz. Make a free account (you sign in with a MusicBrainz login) and connect Spotify inside ListenBrainz so it records what you play from now on. You can also import your Spotify extended streaming history file. History builds up over days. Then add your ListenBrainz username in RIPdio. You can skip this.
4. Optional: pick an AI provider for rAIdio and Recommendations, paste its key, and write a few words about your taste. Or skip it.

You can run setup again any time from Settings.

## Privacy

RIPdio has no servers and sends nothing to its makers. No analytics, no accounts, no tracking. Your Spotify sign-in, ListenBrainz token and AI key live in your Mac's Keychain. Your queue, play history and caches are files on your Mac.

- Spotify gets what any Spotify app gets: your sign-in and what you play.
- ListenBrainz and MusicBrainz get artist names and genre searches, plus your username if you add one, to look up charts, similar artists and your listening history. RIPdio never posts listens to ListenBrainz and never sends it anything from Spotify.
- On an artist page, MusicBrainz also gets that artist's MusicBrainz ID, to find the official website and Wikipedia article. Wikidata and Wikipedia then get only that article's item or title, for the short bio. Nothing from Spotify and nothing about you goes to Wikidata or Wikipedia.
- For record labels, MusicBrainz also gets: on an album page, the album's barcode (UPC) as Spotify lists it, or its artist and title when the barcode finds nothing, to learn its label; on a label page or label station, the label's MusicBrainz ID and the years being listed; and on the search results page, what you searched for, to find labels. Album labels are kept on your Mac for 30 days.
- Apple, MusicBrainz and the Cover Art Archive also get the playing album's barcode, artist and title, only to find the blurred background art. Spotify's own artwork is never blurred or changed.
- Your AI provider gets only what you type, your taste description and, if you added a ListenBrainz username, your listening history there. Nothing from Spotify ever goes to an AI provider: not your library, playlists, songs, search results or artwork. RIPdio checks every request for this before sending it.

The full list of every service RIPdio talks to, and why, is in the app under Settings, How RIPdio works.

## Credits

RIPdio is made in admiration of Rdio and the team that designed it, including Wilson Miner, Ryan Sims, Geoff Koops and Mike Towber. No Rdio code, images or fonts are used here; every icon and graphic is redrawn.

Listening data from [ListenBrainz](https://listenbrainz.org). Music data from [MusicBrainz](https://musicbrainz.org), run by the nonprofit [MetaBrainz Foundation](https://metabrainz.org). Album art and charts courtesy of Apple. Cover images from the Cover Art Archive. Artist bios from [Wikipedia](https://en.wikipedia.org) (CC BY-SA). Playback and your music library come from Spotify.

## License

MIT. See [LICENSE](LICENSE).
