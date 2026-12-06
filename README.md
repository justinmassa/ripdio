<p align="center"><img src="docs/brand/ripdio-wordmark-1600.png" alt="RIPdio" width="480"></p>

# RIPdio

A macOS app that recreates the look and feel of the old Rdio music app, playing through your own Spotify account.

RIPdio is an unofficial fan tribute. It is not affiliated with or endorsed by Rdio, Pandora, SiriusXM or Spotify.

## Status

Early scaffold. Nothing to play yet.

## Requirements

- macOS 14 or later
- A Spotify account (Premium is needed for playback control)
- The Spotify desktop app

## Setup (outline)

1. Install XcodeGen: `brew install xcodegen`
2. Generate the project: `xcodegen generate`
3. Open `RIPdio.xcodeproj` in Xcode and run the RIPdio scheme.
4. Run the package tests: `swift test --package-path Packages/RIPdioKit`

Spotify sign-in setup will be documented as that feature lands.

## Credits

RIPdio is inspired by the design of Rdio, and by the people who made it: Wilson Miner, Ryan Sims, Geoff Koops and Mike Towber. No Rdio code, images or fonts are used here.

## License

MIT. See [LICENSE](LICENSE).
