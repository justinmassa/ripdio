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

## MusicBrainz new releases (dropped)

Checked 2026-12-05 with curl, generic User-Agent.

- MusicBrainz search can't list this week's albums. For recent releases it returns year-only dates (`"2026"`), and year-only dates match any range inside that year and rank first.
- Release-group search with `firstreleasedate:[<date> TO *]`: 1,910 groups; of the first 100, 4 had a full date and none fell in the week. A closed range (`[2026-11-28 TO 2026-12-05]`): 1,360 groups, all 100 on page 1 year-only.
- The controller's live test found the same for release search by `date:` ranges and exact dates: 0 full dates in the first 100.
- Decision: "Out this week" uses Spotify search with the `tag:new` filter (albums released in about the past two weeks), type album, 10 per page (the Dev Mode maximum), at most 10 pages, ranked by Last.fm listeners when a key exists. MusicBrainz stays only for the Cover Art Archive blur lookup.
- **To verify live with a real Spotify token (not available in this build session):** that `tag:new` still works for a Dev Mode app after the February 2026 API changes, how many pages it returns, and whether it is mostly albums or singles. If it returns nothing, the section stays hidden.

## ListenBrainz probe 2026-12-06

Run with curl, User-Agent `RIPdio/0.1.0 ( https://github.com/ripdio )`, about one request per second, public username `rob` (no Spotify or owner data). Fixtures: `Packages/RIPdioKit/Tests/RIPdioKitTests/Fixtures/listenbrainz/` (trimmed to 3 items). Full notes: `docs/research/listenbrainz.md`.

| Endpoint | Status | Shape (field names actually returned) |
|---|---|---|
| `GET /1/user/rob/listen-count` | 200 | `payload.count` |
| `GET /1/user/<unknown>/listen-count` | 404 | `{code, error}` |
| `GET /1/user/rob/listens?count=3` | 200 | `payload.listens[]`: `listened_at` (epoch), `track_metadata.{artist_name, track_name, release_name, additional_info.{artist_mbids, recording_mbid, release_group_mbid, release_mbid}}` |
| `GET /1/stats/user/rob/artists?range=all_time&count=3` | 200 | `payload.artists[]`: `artist_name`, `artist_mbid`, `listen_count`; also `total_artist_count` |
| same, `range=this_month` | **204** (no body: stats not computed for that user/range) | |
| `GET /1/stats/user/rob/release-groups?range=all_time&count=3` | 200 | `payload.release_groups[]`: `artist_name`, `release_group_name`, `release_group_mbid`, `listen_count`, `artist_mbids`, `caa_id`, `caa_release_mbid` |
| `GET /1/stats/sitewide/artists?range=this_week&count=3` | 200 | `payload.artists[]`: `artist_name`, `artist_mbid`, `listen_count` |
| `GET /1/stats/sitewide/release-groups?range=this_week&count=3&offset=0` | 200 | `payload.release_groups[]` as the user version |
| `GET /1/cf/recommendation/user/rob/recording?count=3&offset=0` | 200 | `payload.mbids[]`: `recording_mbid`, `score`, `latest_listened_at`; `payload.total_mbid_count` (1000) |
| `POST /1/metadata/recording/` `{"recording_mbids":[...],"inc":"artist release"}` | 200 | object keyed by recording MBID: `artist.name`, `artist.artists[]`, `release.{name, mbid, release_group_mbid, caa_id, year}`, `recording.name` |
| `POST /1/popularity/release-group` `{"release_group_mbids":[...]}` | 200, no token | array: `release_group_mbid`, `total_listen_count`, `total_user_count`; unknown groups come back with both `null` |
| `GET /1/popularity/top-recordings-for-artist/<mbid>` | **401 without a token** ("you need to provide an Auth token for this endpoint") | not probed with a token; shape from the ListenBrainz docs: `recording_name`, `artist_name`, `release_name`, `recording_mbid`, `total_listen_count` (fixture is hand-written, not captured) |
| `GET /1/validate-token` with a bad token | 200 | `{valid:false, message}`; with no header: 400 `{error}` |
| `GET https://labs.api.listenbrainz.org/similar-artists/json?artist_mbids=<mbid>&algorithm=<algo>` | 200 | array: `artist_mbid`, `name`, `comment`, `type`, `gender`, `score`, `reference_mbid` |

- Reads work with no token, except an artist's top recordings (401). So that call needs the user's token; the client sends it in the `Authorization: Token ...` header to `api.listenbrainz.org` only, never in a URL and never to labs.
- Labs returns `artist_mbid` and `name` per item. The algorithm that works: `session_based_days_9000_session_300_contribution_5_threshold_15_limit_50_skip_30`. Labs also accepts `..._days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30`, and its error message lists the permitted values. An MBID with no data returns `[]`, not an error; `artist_mbids` as a single GET query parameter works (the POST form wants a JSON list).
- Rate limit headers on every API reply: `X-RateLimit-Limit: 30`, `X-RateLimit-Remaining`, `X-RateLimit-Reset-In` (seconds).
- Settings pages (302 to the MusicBrainz login when signed out, with `next=` echoing the path, so the paths exist): `https://listenbrainz.org/settings/music-services/details/`, `https://listenbrainz.org/settings/import/`, `https://listenbrainz.org/settings/` (the token is shown on the last).
- MusicBrainz fixtures for the later task: `Fixtures/musicbrainz/artist-search-boards-of-canada.json` (`artists[]`: `id`, `name`, `score`, `country`, `disambiguation`) and `release-group-search-tag-shoegaze.json` (`release-groups[]`: `id`, `title`, `first-release-date`, `primary-type`, `artist-credit[].{name, artist.id}`). The artist search returned 503 "busy" three times before a 200.
