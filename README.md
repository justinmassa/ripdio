<p align="center"><img src="docs/brand/ripdio-wordmark-1600.png" alt="RIPdio" width="480"></p>

# RIPdio

RIPdio is a free Mac app that looks and works like Rdio did in 2014, and plays your music through your own Spotify account. Albums come first, the queue is yours, and the blurred album art sits behind the player bar the way it used to.

RIPdio is an unofficial fan tribute. It is not affiliated with or endorsed by Rdio, Pandora, SiriusXM or Spotify.

## What you get

- Rdio's final design: Home, Trending, New Releases, Recommendations, Browse, Favorites, playlists, artist and album pages, now playing and the player bar.
- An album-first queue with Rdio's clicks: click to play now, Cmd-click to play now and then go back to what was playing, Shift-click to play next.
- Stations built around an artist, You FM and AutoPlay when your queue runs out.
- rAIdio, an optional helper that turns a sentence ("rainy Sunday jazz, nothing too sleepy") into a playlist, using your own AI account.

## What you need

- A Mac with macOS 14 or later.
- Spotify Premium. Spotify only lets Premium accounts be controlled by another app.
- The Spotify app for Mac, installed and signed in once. RIPdio plays through it and keeps it out of the way in the background.
- A free Spotify developer app. Spotify limits each developer app to a few people, so everyone who uses RIPdio makes their own. Setup walks you through it in a few minutes.
- Optional: a free Last.fm API key. Trending, Recommendations, Browse and Stations use it. Without one, those screens say so and offer a button into Settings.
- Optional: an AI key for rAIdio (Anthropic, OpenAI, Google Gemini, or an OpenAI-compatible server). Your AI provider may charge you for what you use.

## Install

Once RIPdio is published, download the latest zip from this project's Releases page, unzip it and drag RIPdio to Applications. RIPdio checks for updates itself.

Until then, build it from source:

1. Install Xcode (from the App Store) and XcodeGen: `brew install xcodegen`
2. In this folder, generate the project: `xcodegen generate`
3. Open `RIPdio.xcodeproj` in Xcode and run the RIPdio scheme.
4. To run the tests: `swift test --package-path Packages/RIPdioKit`

## First run

The first time you open RIPdio, a setup guide walks you through everything, with a Check button at each step that says exactly what to fix if something is off:

1. Create your Spotify developer app at Spotify for Developers. Use the redirect URI `http://127.0.0.1:43821/callback`, tick Web API, then add your own name and Spotify email under User Management.
2. Paste the app's Client ID into RIPdio and sign in to Spotify in your browser.
3. Add your Last.fm API key and, if you like, your Last.fm username. You can skip this.
4. Pick an AI provider for rAIdio and paste its key, or skip it.

You can run setup again any time from Settings.

## Privacy

RIPdio has no servers and sends nothing to its makers: no analytics, no accounts, no tracking. Your Spotify sign-in, Last.fm key and AI key are kept in your Mac's Keychain. Your queue, play history and caches are files on your Mac.

- Spotify gets what any Spotify app gets: your sign-in and what you play.
- Last.fm gets artist and album names to look up charts, tags and similar artists. RIPdio never posts to your Last.fm profile.
- Apple, MusicBrainz and the Cover Art Archive get the playing album's barcode, artist and title, only to find the blurred background art. Spotify's own artwork is never blurred or changed.
- Your AI provider gets only what you type into rAIdio and, if you connected Last.fm, your listening history there. Nothing from Spotify ever goes to an AI provider: not your library, playlists, songs, search results or artwork. RIPdio checks every request for this before it is sent.

The full list of every service RIPdio talks to, and why, is in the app under Settings, How RIPdio works.

## Credits

RIPdio is made in admiration of Rdio and the team that designed it, including Wilson Miner, Ryan Sims, Geoff Koops and Mike Towber. No Rdio code, images or fonts are used here; every icon and graphic is redrawn.

Music discovery data powered by Last.fm. Album art and charts courtesy of Apple. Release data from MusicBrainz, cover images from the Cover Art Archive. Playback and your music library come from Spotify.

## License

MIT. See [LICENSE](LICENSE).
