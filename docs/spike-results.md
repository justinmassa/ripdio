# Playback spike results (Connect engine)

Status: pending, needs Justin's Spotify sign-in.

Verifies spec section 11 items 1 and 2 on this Mac with `ConnectEngine` and the official Spotify app running hidden.

## Measurements to record

| # | Measurement | Result |
|---|-------------|--------|
| 1 | Spotify Connect device for this Mac appears after hidden launch (Y/N, seconds until it shows in `devices()`) | |
| 2 | Command latency: median of 10 play/pause round trips (seconds) | |
| 3 | Play a followed (not owned) playlist by ID (Y/N) | |

## Gate rule

If the device fails to appear reliably, or the median latency is over 1.5s, implement `SoloistEngine` behind the `PlaybackEngine` protocol before Task 7 (spec section 9). Intel Macs are dropped.

## Decision

Pending measurements.

## Apple new-releases feed

Checked 2026-12-05 with curl.

- `https://rss.marketingtools.apple.com/api/v2/us/music/new-releases/100/albums.json`: 404. `most-recent`, `new-music`, `recent-releases`, `coming-soon`, `top-albums` and `hot-tracks` also 404 or error (the old `rss.applemarketingtools.com` host only 301-redirects). The legacy `itunes.apple.com/us/rss/newreleases` and `justadded` feeds return 400.
- Working: `https://rss.marketingtools.apple.com/api/v2/<cc>/music/most-played/<n>/albums.json` (200). Shape: `feed.results[]` with `artistName`, `name`, `id`, `releaseDate` (`YYYY-MM-DD`), `url`, `artworkUrl100`, `genres`. No UPC.
- Decision: `AppleNewReleases` reads `most-played` and keeps albums released in the last 90 days, newest first. Fixture: `Tests/RIPdioKitTests/Fixtures/apple_new_releases.json` (3 items, keeping only the fields the decoder reads: `artistName`, `name`, `releaseDate`; `id`, `url` and `artworkUrl100` also exist in the feed but are unused).
