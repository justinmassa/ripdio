# RIPdio: replace Last.fm with ListenBrainz, AI Recommendations

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove Last.fm completely and replace it with ListenBrainz and MusicBrainz, which are free, nonprofit and CC0. Rebuild Recommendations so it runs on the user's own AI key, with ListenBrainz's own recommendations as the fallback when there is no key. Keep every screen's 2014 Rdio look and stay well inside Spotify's daily request limit for Development Mode apps.

**Architecture:** New Kit clients:
- `ListenBrainz` (actor): API, labs and popularity endpoints, throttled to 1 request a second, with an optional token header.
- `MusicBrainzLookup` (actor): artist name to MBID, and release-groups by genre tag, cached on disk.

These feed:
- `DiscoveryService`: Trending Everyone, Browse, New Releases ranking.
- `ListenBrainzStationSource`: conforms to the renamed `StationSimilarity` protocol.
- `RAIdioTools`: ListenBrainz tools.
- A new `RecommendationFeed`, which combines `TasteProfileBuilder`, `RecommendationAgent` (the user's LLM through `LLMProviders.make` and the shared `RAIdioRequestGuard`), and ListenBrainz's own recommendations as the fallback.

Album lists from outside sources become `LazyAlbums`: raw names cached on disk, resolved on Spotify one page at a time through the existing `SpotifyResolver`. Every AI request still passes through `HTTPLLMProvider.complete` → `RAIdioRequestGuard.check`. That stays the only checker, and one guard instance is shared by rAIdio and Recommendations.

**Tech Stack:** Swift 6.4 (strict concurrency, `.swiftLanguageMode(.v6)`), SwiftUI + AppKit, macOS 14+, Swift Testing, XcodeGen, `URLSession` with the existing `Stub`/`StubURLProtocol` test rig. No new dependencies.

**Spec:** `docs/design/ripdio-design.md` (sections 4, 5.3 to 5.7, 6, 7 change in Task 12). Research: `/private/tmp/claude-501/s/530041695261/scratchpad/ripdio/research-dec06.md` (copy to `docs/research/listenbrainz.md` in Task 1). Rulings: `docs/build-rulings.md`.

## Open questions for Justin (the build proceeds on the defaults)

1. **Does the Home "Recommendations" row ever call your AI?** Default: no. Home only shows the cached batch. Before any batch exists it shows "See recommendations" with a link to the page.
2. **Should the AI's one-line reason show on screen?** Default: as a hover tooltip on the album tile only, so the 2014 grid is unchanged.
3. **Should the "Describe your taste" text also go to rAIdio?** Default: yes, added to rAIdio's request as the user's own words.
4. **Which side does Trending open on?** Default: Everyone, always. It no longer needs a key.
5. **What should AI recommendations leave out?** Default: only albums you've saved. New albums by artists you follow are allowed.
6. **If the AI request fails, should RIPdio quietly show ListenBrainz's recommendations instead?** Default: no. Show the error with "Open settings" and "Try again".
7. **Which repository URL goes in the User-Agent?** Default: `https://github.com/ripdio`, the value MusicBrainz already gets, until the repo is published.
8. **Browse genres:** Default: a fixed list of 30 MusicBrainz genre names in code (`BrowseGenres.all`). Edit the list freely.
9. **Batch lifetime:** Default: as you specified, a batch is reused for 24h, then the next visit to the page starts a fresh one. Past suggestions (up to 500) are still excluded.

## Global Constraints

- **ListenBrainz endpoints:**
  - API base `https://api.listenbrainz.org`; labs base `https://labs.api.listenbrainz.org`.
  - Paths: `/1/user/{name}/listens`, `/1/user/{name}/listen-count`, `/1/validate-token`, `/1/stats/user/{name}/artists|release-groups|recordings`, `/1/stats/sitewide/artists|release-groups`, `/1/cf/recommendation/user/{name}/recording`, `POST /1/metadata/recording/` (`inc: "artist release"`), `/1/popularity/top-recordings-for-artist/{mbid}`, `POST /1/popularity/release-group`, labs `/similar-artists/json?artist_mbids=…&algorithm=…`.
  - The algorithm string is whatever Task 1 Step 1 finds live. Start from `session_based_days_9000_session_300_contribution_5_threshold_15_limit_50_skip_30`.
- **Stats ranges:** only `this_week`, `this_month`, `this_year`, `all_time` are used.
- **What a 204 means:** "not calculated yet". It is never an error and never cached.
- **User-Agent:** every ListenBrainz and MusicBrainz request sends exactly `RIPdio/<RIPdioKit.version> ( https://github.com/ripdio )`, through `RIPdioKit.userAgent`.
- **Throttles:** ListenBrainz requests at least 1.0s apart across the app (`PoliteThrottle.listenBrainz`); MusicBrainz at least 1.0s apart (`PoliteThrottle.musicBrainz`). On a 429, wait `X-RateLimit-Reset-In` seconds (cap 10) and retry once, then fail with `.network`.
- **Token:** the ListenBrainz token is optional. When present, it goes only in the `Authorization: Token <t>` header, never in a URL. Every read works with just a username.
- **RIPdio never submits listens to ListenBrainz** and never sends Spotify data to ListenBrainz. MusicBrainz receives artist names for MBID lookup. That falls under decision 2A (non-AI services), and How it works must say so.
- **Where things are stored:**
  - Keychain (the one `KeychainStore` item): new `SecretKey.listenBrainzToken`; `lastfmAPIKey` is removed.
  - UserDefaults: `listenBrainzUsername`, `tasteDescription` (max 500 characters).
- **Policy III.14:** the AI receives only ListenBrainz data, the user's typed text, the model's own earlier output, and RIPdio's fixed prompt text. The library check happens only on this Mac.
  - The "More" exclusion list sends every raw pick the model made, verbatim, whatever became of it. It never sends Spotify's spelling of a name, never sends library names, and never says which picks matched.
  - No AI request is made until `raidioDisclosureAccepted` is true.
- **Spotify call budget:**

  | Feature | Spotify searches allowed |
  |---|---|
  | Recommendations | at most 20 per page shown; picks already in the library cost 0 |
  | Trending Everyone | at most 24 per day (list cached 24h) |
  | Genre page | at most 20 per page shown |
  | Station batch of 10 | at most 20 (`attemptsPerSlot` 3 → 2) |
  | Home | 0 for Recommendations |

  - Resolver hits are cached 30 days, misses 7 days, new-release misses 1 day.
  - While `SpotifyQuota.exhaustedUntil` is in the future, the lazy album lists send no search; they throw the quota error and the screen shows the precise reset copy.
- **Recommendations numbers:** AI batch 50 albums; page 20; batch TTL 86 400s; history cap 500 picks; exclusion lines sent at most 300; AI turns at most 3; reason at most 12 words; fallback page from ListenBrainz's recommendations is 100 recording MBIDs.
- **Files on disk** (`~/Library/Caches/RIPdio/`): `mb-artists.json`, `lb-cache/`, `taste-profile.json`, `discovery/recommendations-feed.json`.
- **Copy:** sentence case, no em dashes, no new jargon. Say "ListenBrainz", "your listening history", "recommendations". The 2014 look of existing screens is unchanged.
- **Commands:**
  - Kit tests: `cd Packages/RIPdioKit && swift test`, all passing (466 today).
  - App build: `xcodegen generate && xcodebuild -scheme RIPdio -destination 'platform=macOS' build` → `** BUILD SUCCEEDED **`.
  - No real network in tests.
- **Commits:** one per task. Messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Guard choke point:** every AI request body (rAIdio and Recommendations) reaches `RAIdioRequestGuard.check`. A library album absent from ListenBrainz data never appears in a request. "More" after a relaunch is not falsely blocked.
2. **Spotify quota:**
   - Visiting Home, Trending or a genre page twice in a day sends no new searches.
   - Library-matched picks cost no search.
   - A quota-blocked endpoint sends nothing and shows the reset time.
3. **Setup states:** no username, unknown username, and "not calculated yet" (204) are three different calm messages, never errors or empty grids. A 204 is not cached.
4. **Stations:**
   - ListenBrainz labs being down or an artist missing from MusicBrainz falls back to the artist's own Spotify songs.
   - The first batch starts within about 6s on a cold cache (one MusicBrainz call plus three or four ListenBrainz calls).
5. **Removal is complete:** no Last.fm code, copy, links, Keychain value, UserDefaults key or cache file survives. `grep -rli 'lastfm\|last\.fm'` matches only `LegacyCleanup.swift` and its test.

---

### Task 1: ListenBrainz client, throttle, User-Agent

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/ListenBrainz/ListenBrainz.swift`, `ListenBrainz/ListenBrainzTypes.swift`, `Support/PoliteThrottle.swift` (moved from `Discovery/MusicBrainzThrottle.swift`), `Tests/RIPdioKitTests/Fixtures/listenbrainz/*.json`, `docs/research/listenbrainz.md`
- Modify: `RIPdioKit.swift` (adds `userAgent`), `Discovery/MusicBrainzThrottle.swift` (delete; keeps `public typealias MusicBrainzThrottle = PoliteThrottle` and `enum MusicBrainz { static let userAgent = RIPdioKit.userAgent }` in `PoliteThrottle.swift`), `Discovery/DiscoveryTypes.swift` (new `DiscoveryError` cases, added; nothing removed yet), `docs/spike-results.md`
- Test: `Tests/RIPdioKitTests/ListenBrainzTests.swift`

**Interfaces:**
- Produces:
  - `RIPdioKit.userAgent: String`
  - `public actor PoliteThrottle { static let musicBrainz, listenBrainz; init(interval: Double = 1.0, sleep:); func wait() async }`
  - `DiscoveryError` gains `.listenBrainzMissing`, `.listenBrainzUnknownUser`, `.listenBrainzNotReady`, `.ai(RAIdioError)`, `.aiNotAccepted`
  - `public enum LBRange: String, Sendable, Codable { case thisWeek = "this_week", thisMonth = "this_month", thisYear = "this_year", allTime = "all_time" }`
  - `public struct LBArtist: Sendable, Hashable, Codable { name: String; mbid: String?; listenCount: Int? }`
  - `public struct LBReleaseGroup: Sendable, Hashable, Codable { artist: String; title: String; mbid: String?; listenCount: Int? }`
  - `public struct LBRecording: Sendable, Hashable, Codable { artist: String; title: String; release: String?; mbid: String?; listenCount: Int? }`
  - `public struct LBListen: Sendable, Hashable, Codable { artist: String; track: String; release: String?; listenedAt: Date }`
  - `public struct LBAlbumRef: Sendable, Hashable, Codable { artist: String; title: String; releaseGroupMBID: String? }`
  - `public struct LBRecommendationPage: Sendable, Equatable { mbids: [String]; total: Int }`
  - The client:
    ```swift
    public actor ListenBrainz {
      public static let apiBase: URL; public static let labsBase: URL; public static let similarArtistsAlgorithm: String
      public static let defaultSession: URLSession  // ephemeral, no URLCache
      public init(token: String? = nil, session: URLSession = ListenBrainz.defaultSession, throttle: PoliteThrottle = .listenBrainz)
      public func listenCount(user: String) async throws -> Int
      public func validateToken(_ token: String) async throws -> String?
      public func recentListens(user: String, count: Int) async throws -> [LBListen]
      public func userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist]
      public func userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup]
      public func sitewideTopArtists(range: LBRange, count: Int) async throws -> [LBArtist]
      public func sitewideTopReleaseGroups(range: LBRange, count: Int, offset: Int) async throws -> [LBReleaseGroup]
      public func cfRecommendations(user: String, count: Int, offset: Int) async throws -> LBRecommendationPage
      public func recordingAlbums(_ mbids: [String]) async throws -> [String: LBAlbumRef]
      public func topRecordings(artistMBID: String) async throws -> [LBRecording]
      public func similarArtists(artistMBID: String, limit: Int) async throws -> [LBArtist]
      public func releaseGroupPopularity(_ mbids: [String]) async throws -> [String: Int]
    }
    ```

- [ ] **Step 1: API probe.** Run one curl request per endpoint above, using a public test username such as `rob` (none of this is Spotify data). Record each request in `docs/spike-results.md` under "ListenBrainz probe 2026-12-06": status, JSON shape, the field names actually returned, and the labs algorithm string that works. Save 3-item fixtures to `Fixtures/listenbrainz/<endpoint>.json`. Confirm reads work with no token. Confirm whether labs returns `artist_mbid` and `name` per item. Also confirm the onboarding link paths: `https://listenbrainz.org/settings/music-services/details/`, `https://listenbrainz.org/settings/import/`, `https://listenbrainz.org/settings/` (where the token is shown). Copy the research file to `docs/research/listenbrainz.md`. All test assertions below use the field names the probe recorded, not names from memory.
- [ ] **Step 2: Failing tests in `ListenBrainzTests`** (stub session, fixtures):
  - `userAgentIsSent`: every request's `User-Agent` == `RIPdioKit.userAgent`, and it matches `^RIPdio/\d+\.\d+\.\d+ \( https://github.com/ripdio \)$`.
  - `tokenGoesInHeaderOnly`: with `token: "T0K"`, `Authorization == "Token T0K"` and no URL contains `T0K`; with no token, there is no `Authorization` header.
  - `userTopArtistsParses`: path `/1/stats/user/rob/artists`, query `range=this_month`, `count=25`; the first item maps to `LBArtist`.
  - `noContentIsNotReady`: status 204 throws `DiscoveryError.listenBrainzNotReady`.
  - `unknownUser`: 404 on listen-count throws `.listenBrainzUnknownUser`.
  - `usernameIsPathEscaped`: the user `a b/c` goes out as `a%20b%2Fc`.
  - `cfRecommendationsPage`: maps `payload.mbids[].recording_mbid` and `total_mbid_count`.
  - `recordingAlbumsPostsBatch`: POST body has `recording_mbids` and `inc == "artist release"`; maps `artist.name`, `release.name`, `release.release_group_mbid`.
  - `similarArtistsUsesLabsJSON`: host `labs.api.listenbrainz.org`, path `/similar-artists/json`, `artist_mbids` and `algorithm` match the constant.
  - `topRecordingsMapsNames`: `recording_name` and `artist_name`.
  - `releaseGroupPopularity`: POST; a `null` count becomes 0 or is dropped (as the probe shows).
  - `rateLimitedRetriesOnce`: a 429 with `X-RateLimit-Reset-In: 1` then a 200 gives 2 requests and a success; two 429s throw `.network`.
  - `throttleSpacesCalls`: an injected `sleep` records about 1.0s between the second and first call.
  - `validateToken`: `valid: true` gives the `user_name`; `valid: false` gives nil.
- [ ] **Step 3:** Run `cd Packages/RIPdioKit && swift test --filter ListenBrainzTests`. Expected: FAIL (types missing).
- [ ] **Step 4:** Implement. Move the throttle into `PoliteThrottle` with the typealias kept so `BlurArtSource` compiles unchanged. JSON decoding uses private `Decodable` shapes per endpoint and tolerates missing optional MBIDs. Any non-2xx other than 204, 404 and 429 throws `.network`. Cancellation passes through `isCancellation`.
- [ ] **Step 5:** Run `swift test`. Expected: all pass (466 + new).
- [ ] **Step 6: Commit** `feat(kit): ListenBrainz client, shared polite throttle, User-Agent`

### Task 2: MusicBrainz artist lookup and genre search

**Files:**
- Create: `Sources/RIPdioKit/ListenBrainz/MusicBrainzLookup.swift`, `Sources/RIPdioKit/Discovery/BrowseGenres.swift`, `Tests/RIPdioKitTests/Fixtures/musicbrainz/artist-search.json`, `release-group-tag.json` (captured in Task 1's probe)
- Test: `Tests/RIPdioKitTests/MusicBrainzLookupTests.swift`

**Interfaces:**
- Produces:
  - The lookup:
    ```swift
    public actor MusicBrainzLookup {
      public init(session: URLSession = .shared, throttle: PoliteThrottle = .musicBrainz,
                  cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory, now: @escaping @Sendable () -> Date = { Date() })
      public func artistMBID(_ name: String) async throws -> String?
      public func releaseGroups(tag: String, limit: Int) async throws -> [LBReleaseGroup]
    }
    ```
  - `public enum BrowseGenres { public static let all: [String] }` (30 MusicBrainz genre names, lowercase)
- Consumes: `PoliteThrottle`, `RIPdioKit.userAgent`, `TitleNormalizer`

- [ ] **Step 1: Failing tests:**
  - `artistQueryShape`: GET `https://musicbrainz.org/ws/2/artist?query=artist:"Boards of Canada"&limit=5&fmt=json`, with the query value percent-encoded.
  - `picksExactNormalizedName`: among results, returns the MBID whose normalized name equals the request; returns nil when none matches (no near misses).
  - `cachesHitsThirtyDays`: a second call within 30 days sends 0 requests; after 30 days + 1s it sends 1.
  - `cachesMissesSevenDays`: the same rule at 7 days.
  - `cachePersistsAcrossInstances`: a new instance on the same directory makes 0 requests.
  - `failureNotCached`: a 503 throws `.network`, and the next call sends a request.
  - `genreQueryShape`: release-group search query `tag:"shoegaze" AND primarytype:album AND status:official` (exact form per the probe), `limit=100`, `fmt=json`; maps `title`, first artist-credit `name`, and `id` to `LBReleaseGroup`.
  - `genresAreThirtyUnique`: `BrowseGenres.all.count == 30`, all distinct, all non-empty.
- [ ] **Step 2:** Run `swift test --filter MusicBrainzLookupTests`. Expected: FAIL.
- [ ] **Step 3:** Implement. Disk cache at `mb-artists.json`, keyed by normalized name: `{mbid?, storedAt}`.
- [ ] **Step 4:** Run `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(kit): MusicBrainz artist lookup and genre search`

### Task 3: Settings, Keychain, setup check, legacy cleanup

**Files:**
- Modify: `Sources/RIPdioKit/Storage/KeychainStore.swift`, `Storage/Settings.swift`, `Onboarding/SetupChecks.swift`, `Playback/PlaybackCoordinator+Errors.swift`
- Create: `Sources/RIPdioKit/Storage/LegacyCleanup.swift`
- Test: `Tests/RIPdioKitTests/KeychainStoreTests.swift` (add), `SetupChecksTests.swift` (add), `LegacyCleanupTests.swift`

**Interfaces:**
- Produces:
  - `SecretKey.listenBrainzToken` (`lastfmAPIKey` is left for Task 11 to delete)
  - `KeychainStore.removeRaw(_ rawKey: String)`
  - `Settings.listenBrainzUsername: String?`, `Settings.tasteDescription: String` (setter trims and caps at 500)
  - `SettingsDestination.listenBrainz` (added; `.lastfm` removed in Task 11)
  - `SetupChecks.init(…, listenBrainzSession: URLSession = ListenBrainz.defaultSession, …)`; `func listenBrainz(username: String, token: String?) async -> CheckResult`
  - `SetupChecks.Fix.listenBrainzUser`, `.listenBrainzToken`, `.listenBrainzNoListens`
  - `public enum LegacyCleanup { public static func run(keychain: KeychainStore, defaults: UserDefaults, cacheDirectory: URL) }`

- [ ] **Step 1: Failing tests:**
  - `tokenRoundTrips` (Keychain, test service).
  - `removeRawDeletesLegacyEntry`: write raw `"lastfmAPIKey"` into the item, call `removeRaw`, and `get` on the other keys still works.
  - `tasteCappedAt500`.
  - `usernameStoredInDefaults`.
  - `checkBlankUsername` gives `.problem(message: "No ListenBrainz username yet", fix: Fix.listenBrainzUser)`.
  - `checkUnknownUser` (404) gives the "ListenBrainz doesn't know that username" problem.
  - `checkZeroListens` (count 0) gives `.problem(message: "ListenBrainz has no listens for you yet", fix: Fix.listenBrainzNoListens)`, where the fix copy says to connect Spotify in ListenBrainz or import your history.
  - `checkTokenForOtherUser` (validate returns another name) gives `Fix.listenBrainzToken`.
  - `checkOK`.
  - `checkNetwork` gives `Fix.connection`.
  - `cleanupRemovesEverything`: the raw Keychain key, the `lastfmUsername` default, `lastfm-listeners.json`, and `discovery/` files `trending-everyone.json`, `recommendations.json`, `tags.json`, `tag-*.json` are all gone; other files remain; a flag `legacyLastFMCleanupDone` makes a second run a no-op.
- [ ] **Step 2:** Run the filtered tests. Expected: FAIL.
- [ ] **Step 3:** Implement. Check messages are fixed strings (never an interpolated error).
- [ ] **Step 4:** Run `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(kit): ListenBrainz settings, setup check, Last.fm leftovers cleanup`

### Task 4: Spending fewer Spotify calls: lazy album lists, longer resolver hits

**Files:**
- Modify: `Sources/RIPdioKit/Discovery/SpotifyResolver.swift` (hit TTL 30 days, miss TTL 7 days), `Discovery/AppleNewReleases.swift` (`ExternalAlbum: Codable`), `Discovery/DiscoveryTypes.swift` (`DiscoveryCache.store(_ value: LazyAlbums, key:)`)
- Create: `Sources/RIPdioKit/Discovery/LazyAlbums.swift`
- Test: `Tests/RIPdioKitTests/LazyAlbumsTests.swift`, `SpotifyResolverTests.swift` (add)

**Interfaces:**
- Produces:
  - The lazy list:
    ```swift
    public struct LazyAlbums: Codable, Sendable, Equatable {
      public var albums: [Album]; public var pending: [ExternalAlbum]
      public var canLoadMore: Bool { !pending.isEmpty }; public var isEmpty: Bool
      public init(albums: [Album] = [], pending: [ExternalAlbum] = [])
    }
    public struct LibraryFilter: Sendable {
      public init(_ snapshot: LibrarySnapshot)
      public func owns(artist: String, title: String) -> Bool
      public func owns(_ album: Album) -> Bool
    }
    public struct LazyResolver: Sendable {
      public init(resolver: any AlbumResolving, quotaBlockedUntil: @escaping @Sendable () -> Date? = { SpotifyQuota.persistent.exhaustedUntil }, now: @escaping @Sendable () -> Date = { Date() })
      public func next(_ list: LazyAlbums, count: Int, filter: LibraryFilter?) async throws -> LazyAlbums
    }
    ```
  - `SpotifyResolver.hitTTL = 30 * 86_400`; `missTTL = 7 * 86_400`

- [ ] **Step 1: Failing tests:**
  - `resolvesOnlyCount`: 50 pending, `count: 20`, gives exactly 20 resolver lookups, and 30 remain pending.
  - `libraryOwnedCostsNothing`: a pick whose normalized artist and title match a saved album is dropped with 0 lookups.
  - `ownedAfterResolveDropped`: a resolved album ID in the library is dropped.
  - `missesDroppedFoundAppended`: found albums are appended in order, without duplicates by ID.
  - `failedStaysPending`: a `.failed` result stays at the front of `pending`, and the result throws `DiscoveryError.partial` carrying the updated list's albums.
  - `quotaBlockedSendsNothing`: with `quotaBlockedUntil` = now+3600, 0 lookups, and it throws `SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true)`.
  - `resolverHitLives30Days`, `resolverMissLives7Days`.
  - `cacheSkipsEmptyLazy`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement. To keep the updated list when some lookups fail, add `DiscoveryError.partialLazy(LazyAlbums)` rather than overloading `.partial`. Callers catch it in Task 9.
- [ ] **Step 4:** Run `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(kit): lazy album lists resolved a page at a time; resolver hits kept 30 days`

### Task 5: Discovery on ListenBrainz (Trending Everyone, Browse, New Releases ranking)

**Files:**
- Modify: `Sources/RIPdioKit/Discovery/DiscoveryService.swift`, `DiscoveryTypes.swift`, `SpotifyNewReleases.swift`
- Test: `Tests/RIPdioKitTests/DiscoveryServiceTests.swift`, `DiscoveryNewReleaseSourceTests.swift`

**Interfaces:**
- Produces:
  - `public protocol ListenBrainzDiscovering: Sendable { sitewideTopReleaseGroups(range:count:offset:); sitewideTopArtists(range:count:); releaseGroupPopularity(_:) }` (`extension ListenBrainz: ListenBrainzDiscovering {}`)
  - `public protocol GenreAlbumSearching: Sendable { func releaseGroups(tag: String, limit: Int) async throws -> [LBReleaseGroup] }` (`MusicBrainzLookup` conforms)
  - `DiscoveryService.init(spotify:listenBrainz: any ListenBrainzDiscovering, genres: any GenreAlbumSearching, resolver:library:playLog:outThisWeek:popularNew:limiter:now:)`
    - `func trendingEveryone() async throws -> LazyAlbums`: sitewide release-groups, `this_week`, count 48, first 24 resolved.
    - `func trending(scope: .you)` is unchanged.
    - `func browseGenres() -> [String]` (static, no network).
    - `func albums(forGenre: String) async throws -> LazyAlbums`: 100 release groups by tag, ranked by `releaseGroupPopularity` (MusicBrainz order if that call fails), top 60 kept, first 20 resolved.
    - `func more(_ list: LazyAlbums) async throws -> LazyAlbums`: next 20.
  - `public protocol ArtistRanking: Sendable { func artistRanks() async throws -> [String: Int] }`
  - `SpotifyNewReleases.init(…, ranks: @escaping @Sendable () -> (any ArtistRanking)?)`
  - `public actor SitewideArtistRanks: ArtistRanking`: sitewide artists, `this_month`, count 1000; normalized name → rank; cached 24h in `lb-cache/sitewide-artists.json`.
- Consumes: Tasks 1, 2, 4

- [ ] **Step 1: Failing tests:**
  - `trendingEveryoneUsesSitewideReleaseGroups`: requested range `.thisWeek`, count 48; 24 resolved, 24 pending; the ranking order is kept.
  - `trendingEveryoneNotReady`: a 204 rethrows `.listenBrainzNotReady`.
  - `genreRankedByPopularity`: popularity `{b: 900, a: 10}` gives albums ordered b, a.
  - `genrePopularityFailureKeepsMBOrder`.
  - `genreFirstPageIs20`.
  - `moreResolvesNext20`.
  - `browseGenresNoNetwork` (the stub records 0 requests).
  - `newReleasesRankedBySitewideArtists`: an album whose artist has rank 3 sorts before rank 40, which sorts before unranked; unranked keep Spotify order.
  - `ranksCachedADay`: a second refresh within 24h sends 0 ListenBrainz requests.
  - `noRanksKeepsSpotifyOrder`.
  - Last.fm tests for these paths are rewritten here.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement. The `LastFMDiscovering` and `ListenerCounting` conformances stay compiled until Task 11, unused. `recommendations()` and `browseTags()` are deleted from `DiscoveryService`; Recommendations moves to Task 8.
- [ ] **Step 4:** Run `swift test`. Expected: all pass. The app target will not build until Task 9; that is acceptable for Kit-only tasks 5 to 8, and each of them runs `swift test` only.
- [ ] **Step 5: Commit** `feat(kit): Trending Everyone, Browse and New Releases ranking from ListenBrainz and MusicBrainz`

> Ruling for the executor: if keeping the app compiling between Tasks 5 and 9 matters, add temporary shims (`DiscoveryService.recommendations()` returning `[]`) and delete them in Task 9.

### Task 6: Stations on ListenBrainz

**Files:**
- Modify: `Sources/RIPdioKit/Stations/StationBuilder.swift`, `Stations/StationSources.swift`
- Create: `Sources/RIPdioKit/Stations/ListenBrainzStationSource.swift`
- Test: `Tests/RIPdioKitTests/StationBuilderTests.swift`, `ListenBrainzStationSourceTests.swift`

**Interfaces:**
- Produces:
  - `public protocol StationSimilarity: Sendable { func similarArtistNames(_ artist: String, limit: Int) async throws -> [String]; func topTrackNames(_ artist: String, limit: Int) async throws -> [String] }` (renamed from `StationLastFM`)
  - `public actor ListenBrainzStationSource: StationSimilarity { init(listenBrainz: ListenBrainz, artists: MusicBrainzLookup, cacheDirectory: URL = …, now:) }`. Similar lists and top recordings are cached on disk for 7 days in `lb-cache/`. Similar-artist MBIDs returned by labs are written into the MBID cache, so they need no MusicBrainz lookup.
  - `StationBuilder.init(similarity: @escaping @Sendable () -> (any StationSimilarity)?, resolver:catalog:library:rng:)`
  - `StationBuilder.attemptsPerSlot = 2`
- Consumes: Tasks 1, 2

- [ ] **Step 1: Failing tests:**
  - `seedNameResolvedOnceThenCached`: the same seed twice gives 1 MusicBrainz request.
  - `similarFromLabsMapsNames`.
  - `topTracksFromPopularity`.
  - `unknownArtistGivesEmpty` (no MBID gives `[]` without throwing).
  - `labsDownGivesEmpty`.
  - `builderFallsBackToCatalogWhenSimilarityEmpty`: the catalog is called and the batch is non-empty.
  - `batchBudget`: one 10-track batch makes at most 20 resolver calls.
  - The existing builder tests are ported from the Last.fm fake to a `FakeSimilarity`; the adventurousness proportion tests are unchanged.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement. Rename `withLastFM`/`withoutLastFM` to `withSimilarity`/`fromCatalog`. Doc comments drop Last.fm.
- [ ] **Step 4:** Run `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(kit): stations from ListenBrainz similar artists and top songs`

### Task 7: rAIdio on ListenBrainz, one shared guard, typed taste

**Files:**
- Modify: `Sources/RIPdioKit/rAIdio/RAIdioTools.swift`, `rAIdio/RAIdioAgent.swift`, `rAIdio/RAIdioRequestGuard.swift` (doc comment), `Spotify/SpotifyNameCorpus.swift` (doc comment)
- Test: `Tests/RIPdioKitTests/RAIdioAgentTests.swift`, `RAIdioRequestGuardTests.swift`, `LLMProviderTests.swift`, `Support/RAIdioTestData.swift`

**Interfaces:**
- Produces:
  - `public protocol RAIdioListenBrainz: Sendable { similarArtists(to name: String, limit: Int) async throws -> [String]; topTracks(of artist: String, limit: Int) async throws -> [String]; userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist]; recentListens(user: String, count: Int) async throws -> [LBListen]; userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup] }`
  - `public struct RAIdioListenBrainzSource: RAIdioListenBrainz { init(listenBrainz: ListenBrainz, stations: ListenBrainzStationSource) }`
  - `RAIdioTools.specs(username: Bool) -> [ToolSpec]`
    - Always offered: `similar_artists`, `artist_top_tracks`.
    - With a username: `my_top_artists` (`range` enum of the four `LBRange` values), `my_recent_listens`, `my_top_albums`.
    - Plus `submit_picks`.
  - `RAIdioAgent.init(makeProvider:listenBrainz: @escaping @Sendable () -> (any RAIdioListenBrainz)?, listenBrainzUsername: @escaping @Sendable () -> String?, tasteDescription: @escaping @Sendable () -> String, resolver:playlists:spotifyNames:requestGuard: RAIdioRequestGuard)`. The guard is now required, so the app shares one instance.

- [ ] **Step 1: Failing tests:**
  - `toolsWithoutUsername` gives `["similar_artists","artist_top_tracks","submit_picks"]`.
  - `toolsWithUsername` adds the three `my_*` tools.
  - `toolResultsAreAllowedText`: a ListenBrainz tool result naming "Kid A" (also in the Spotify corpus) passes the guard.
  - `libraryNameNotInLBStillBlocked`: the corpus has "Secret Album" and the user prompt doesn't contain it; a fake provider that echoes it into a request → `RAIdioError.blockedSpotifyData`.
  - `typedTasteSentAsUserText`: the body contains the taste text; the system prompt has no "Last.fm".
  - `sharedGuardSeesBothAgents`: the guard passed in is identical (`===`) to `agent.requestGuard`.
  - The existing Last.fm-specific tests are rewritten to ListenBrainz equivalents; the `my_lastfm_recent_tracks` assertion in `LLMProviderTests` changes to `my_recent_listens`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement. `RAIdioPrompts.system` replaces Last.fm with "the listener's ListenBrainz history when those tools are offered". The taste text is sent as `"About my taste: <text>\n\n"` before the first request, only when non-empty.
- [ ] **Step 4:** Run `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(kit): rAIdio tools read ListenBrainz; one shared request guard`

### Task 8: Recommendation engine (taste profile, AI batches, ListenBrainz fallback, feed)

**Files:**
- Create: `Sources/RIPdioKit/Recommendations/TasteProfile.swift`, `Recommendations/RecommendationAgent.swift`, `Recommendations/RecommendationFeed.swift`
- Test: `Tests/RIPdioKitTests/TasteProfileTests.swift`, `RecommendationAgentTests.swift`, `RecommendationFeedTests.swift`

**Interfaces:**
- Produces:
  - The taste profile:
    ```swift
    public struct TasteProfile: Codable, Sendable, Equatable {
      public var recent: [String]; public var topArtistsMonth: [String]; public var topArtistsAllTime: [String]
      public var topAlbumsYear: [String]; public var topAlbumsAllTime: [String]; public var typed: String
      public var promptText: String { get }   // fixed headings + lines; nothing else
      public var isEmpty: Bool { get }
    }
    public protocol TasteProviding: Sendable { func profile(username: String?, typed: String) async throws -> TasteProfile }
    public actor TasteProfileBuilder: TasteProviding {
      public init(listenBrainz: any RAIdioListenBrainz, cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory, now: …)
    }
    ```
    - It makes 5 ListenBrainz calls: recent listens (100), collapsed to up to 40 distinct "artist – release"; top artists `this_month` (25) and `all_time` (25); top release-groups `this_year` (25) and `all_time` (25).
    - It is cached 24h by username. A 204 on any single call leaves that section empty; all empty with no typed text throws `.listenBrainzNotReady`.
  - Picks and the agent:
    ```swift
    public struct RecommendationPick: Codable, Sendable, Hashable { public let artist: String; public let album: String; public let reason: String? }
    public protocol AlbumRecommending: Sendable {
      func recommend(profile: TasteProfile, exclude: [RecommendationPick], count: Int) async throws -> [RecommendationPick]
    }
    public actor RecommendationAgent: AlbumRecommending {
      public static let maxTurns = 3; public static let submitAlbums = "submit_albums"
      public init(makeProvider: @escaping @Sendable (any RequestChecking) throws -> any LLMProvider,
                  requestGuard: RAIdioRequestGuard, spotifyNames: @escaping @Sendable () async -> Set<String>)
      static func parse(_ turn: LLMTurn) -> [RecommendationPick]?   // tool args or JSON in text
    }
    ```
  - The fallback and the feed:
    ```swift
    public protocol CFRecommending: Sendable {
      func albums(user: String, offset: Int, count: Int) async throws -> (picks: [RecommendationPick], total: Int)
    }
    public struct ListenBrainzCF: CFRecommending { init(listenBrainz: ListenBrainz) }  // CF mbids → recordingAlbums → unique by release group
    public struct RecommendationInputs: Sendable, Equatable {
      public var username: String?; public var taste: String; public var aiConfigured: Bool; public var aiIdentity: String; public var disclosureAccepted: Bool
      public var fingerprint: String { get }
    }
    public enum RecommendationSource: String, Codable, Sendable { case ai, listenBrainz }
    public struct RecommendationFeedState: Codable, Sendable, Equatable {
      public var fingerprint: String; public var source: RecommendationSource; public var createdAt: Date
      public var picks: [RecommendationPick]; public var list: LazyAlbums; public var cfOffset: Int; public var cfTotal: Int?
      public var canLoadMore: Bool { get }
    }
    public actor RecommendationFeed {
      public static let batchSize = 50, pageSize = 20, cfPageSize = 100, historyCap = 500, excludeSent = 300
      public static let ttl: TimeInterval = 86_400
      public init(fileURL: URL, taste: any TasteProviding, agent: @escaping @Sendable () -> (any AlbumRecommending)?,
                  cf: any CFRecommending, lazy: LazyResolver, library: @escaping @Sendable () async -> LibrarySnapshot,
                  inputs: @escaping @Sendable () -> RecommendationInputs, requestGuard: RAIdioRequestGuard, now: …)
      public func cached() -> RecommendationFeedState?           // disk read only; Home
      public func load(force: Bool) async throws -> RecommendationFeedState
      public func more() async throws -> RecommendationFeedState
      public func clear()                                        // sign-out
    }
    ```
- Consumes: Tasks 1, 4, 7; `LLMProviders.make`, `RAIdioRequestGuard`

How the feed decides:
- No AI and no username: throws `.listenBrainzMissing`.
- AI configured, disclosure not accepted: throws `.aiNotAccepted`.
- AI configured with (username or typed taste): AI path.
- Otherwise, with a username: ListenBrainz fallback path.
- A fingerprint change or age ≥ TTL starts a new batch on `load`.
- `more()` resolves the next 20. When the pending list is empty it asks for the next batch: AI with the exclusion list, or the next fallback page by `cfOffset`.
- The persisted history (all raw picks, cap 500) lives in the same file. On init, every stored pick's text is passed to `requestGuard.allow`.

- [ ] **Step 1: Failing tests:**
  - `profileTextHasOnlyLBAndTyped`: `promptText` contains the fixture names and the typed text, and nothing else apart from the fixed headings.
  - `profileCached24h` (0 ListenBrainz requests on the second call).
  - `profileAll204NotReady`.
  - `agentParsesToolCall`: a fake provider returns `.toolCalls([submit_albums{albums:[…]}])`, giving picks with reasons.
  - `agentParsesJSONText` (an OpenAI-compatible model without tools).
  - `agentNudgesOnPlainText`: text, then a tool call, gives 2 provider calls.
  - `agentTruncatedReplyRetriesSmaller`: the first reply is a truncated JSON / `badResponse`; the second request asks for 30; the result has 30.
  - `agentGivesUpAfterThreeTurns` → `RAIdioError.tooManySteps`.
  - `agentRequestPassesGuard`: the body is checked by the injected guard (`observer` fires once per turn).
  - `excludeListIsRawModelText`: after batch 1, where the model said "Radiohead – Kid A" and Spotify resolved it as "KID A", the request contains `Radiohead – Kid A` and not `KID A`.
  - `libraryNeverSent`: a library album "Hidden Gem" (not in ListenBrainz data, not picked) is absent from every request body.
  - `libraryOwnedPicksCostNoSearch`.
  - `firstLoadResolvesOnly20`.
  - `moreResolvesNext20ThenAsksNextBatch`: after 50 picks are used up, `more()` triggers agent call 2 with 50 exclusions.
  - `batchReusedWithin24h` (0 agent calls).
  - `newBatchAfter24h`.
  - `fingerprintChangeStartsNewBatch` (taste edited).
  - `historyCappedAt500`.
  - `excludeSentCappedAt300`.
  - `moreAfterRelaunchNotBlocked`: a new feed instance with a fresh guard whose corpus contains an earlier pick's Spotify name, then `more()`, does not throw `blockedSpotifyData`.
  - `noUsernameNoAIMissing`.
  - `aiNotAccepted`.
  - `cfFallbackGroupsByAlbum`: 4 recordings on 2 release groups give 2 picks.
  - `cf204NotReady` (not cached).
  - `quotaBlockedSendsNoSearch`.
  - `cachedReadsDiskOnly` (0 requests, 0 agent calls).
  - `clearDeletesFile`.
- [ ] **Step 2:** Run `swift test --filter "TasteProfileTests|RecommendationAgentTests|RecommendationFeedTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
  - `RecommendationPrompts.system`: plain instructions to suggest real released albums the listener likely doesn't know, at most one per artist per batch, `reason` at most 12 words, call `submit_albums` once.
  - Before each request the agent does three things: `requestGuard.addSpotifyNames(await spotifyNames())`, `allow(profile.promptText)`, and `allow` for each exclusion line and for the fixed prompt text.
- [ ] **Step 4:** Run `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(kit): AI album recommendations in batches, ListenBrainz fallback, lazy and cached`

### Task 9: App wiring (discovery model, screens, stations, rAIdio)

**Files:**
- Modify: `RIPdio/Discovery/DiscoveryModel.swift`, `Discovery/RecommendationsView.swift`, `Discovery/BrowseView.swift`, `Discovery/TrendingView.swift`, `Discovery/HomeView.swift`, `Discovery/NewReleasesView.swift` (doc comment), `Discovery/DiscoveryComponents.swift`, `App/AppModel.swift`, `App/AppModel+Discovery.swift`, `App/AppModel+Stations.swift`, `App/AppModel+RAIdio.swift`, `App/AppModel+Account.swift` (sign-out clears the feed), `App/PreviewDiscovery.swift`, `App/PreviewStations.swift`, `App/PreviewRAIdio.swift`, `Stations/StationsView.swift`, `Stations/AdventurousnessSlider.swift`, `rAIdio/RAIdioDisclosure.swift` (shared `DisclosureCard` for reuse)
- Create: `RIPdio/Components/NeedsListenBrainzState.swift` (replaces `NeedsLastFMState.swift`, deleted in Task 11)

**Interfaces:**
- Produces:
  - `LoadState.needsListenBrainz(NeedsListenBrainz)` with `enum NeedsListenBrainz { case missing, unknownUser, notReady }`
  - `LoadState.needsAIConsent`
  - `DiscoverySource` gains `trendingEveryone() -> LazyAlbums`, `albums(forGenre:) -> LazyAlbums`, `more(_:) -> LazyAlbums`, `browseGenres() -> [String]`; loses `recommendations()`, `browseTags()`, `albums(forTag:)`
  - `DiscoveryModel`:
    - `var lazy: [String: LazyAlbums]`
    - `func loadMore(_ key: String) async`
    - `func canLoadMore(_ key: String) -> Bool`
    - `func loadRecommendations(generate: Bool) async`
    - `func moreRecommendations() async`
    - `init(source:recommendations: RecommendationFeed?, cache:spotifyReady:now:)`, with the `lastFMKeyExists` and `LastFMKeyTracker` parameters removed
    - `trendingScope` defaults to `.everyone`
  - TTLs: Trending Everyone 24h, genre 7 days, Recommendations from `RecommendationFeed`
  - `AppModel.requestGuard: RAIdioRequestGuard`: one instance, created in `AppModel` and passed to `liveRAIdio` and the feed
  - `LegacyCleanup.run` is called once at launch in `AppModel.init` (live only, not preview)
- Consumes: Tasks 3 to 8

- [ ] **Step 1: Failing tests (Kit, where the logic is testable):** add `DiscoveryCacheTests.accountKeysIncludeRecommendationsFeed`. The rest of this task is view wiring; it is verified by build and the preview screenshots below.
- [ ] **Step 2: Implement:**
  - **Recommendations page:**
    - Grid of `feed.list.albums`, with the reason as `.help(reason)` on each tile.
    - Below the grid, `RdioButton(title: "More recommendations")` when `canLoadMore`.
    - With `.needsAIConsent`, it shows the rAIdio disclosure copy with "Continue"; accepting sets `raidioDisclosureAccepted` and loads.
    - Source note under the title in secondary text: "Picked by your AI from your ListenBrainz listening" or "From ListenBrainz".
  - **Home:** `loadRecommendations(generate: false)` only reads `feed.cached()`.
  - **Browse:** tiles from `browseGenres()`. `TagView` becomes the genre page, with a "More" button.
  - **Trending Everyone:** paginated with "More".
  - **`NeedsListenBrainzState` copy:**
    - missing: "Add your ListenBrainz username in Settings to get recommendations."
    - unknownUser: "ListenBrainz doesn't know that username. Check it in Settings."
    - notReady: "ListenBrainz hasn't worked out your recommendations yet. Check back tomorrow."
    - Each has `RdioButtonLabel(title: "Open settings")`.
  - **Stations:** the slider is always enabled; the "needs Last.fm" note is removed.
  - **Previews:** `-RIPdioPreviewNoListenBrainz` replaces `-RIPdioPreviewNoLastFM`.
- [ ] **Step 3:** Run `swift test` (all pass), then `xcodegen generate && xcodebuild -scheme RIPdio -destination 'platform=macOS' build`. Expected: `** BUILD SUCCEEDED **`.
- [ ] **Step 4:** Launch with `-RIPdioPreview` and `-RIPdioPreview -RIPdioPreviewNoListenBrainz`. Screenshot Home, Trending, Browse, a genre page, Recommendations and Stations to `docs/qa/listenbrainz-*.png` (local, not committed per repo rules). Compare against the 2014 references: same grid, gutters, type.
- [ ] **Step 5: Commit** `feat(app): discovery, stations and rAIdio run on ListenBrainz; AI Recommendations page`

### Task 10: Onboarding ListenBrainz step and Settings

**Files:**
- Create: `RIPdio/Onboarding/ListenBrainzStep.swift` (with `ListenBrainzControls`, shared with Settings)
- Modify: `RIPdio/Onboarding/OnboardingFlow.swift` (`Step.listenBrainz`, title "Connect ListenBrainz", Skip/Continue, welcome bullet, done row, DEBUG `-RIPdioPreviewOnboarding listenbrainz`), `Onboarding/AIStep.swift` (note copy), `Settings/SettingsView.swift`, `App/AppModel+Setup.swift` (`SetupLinks.listenBrainz*`, `saveListenBrainz(username:token:)`, `saveTaste(_:)`)

**Interfaces:**
- Produces:
  - `SetupLinks`: `listenBrainz = https://listenbrainz.org`, `listenBrainzSignUp`, `listenBrainzConnectSpotify`, `listenBrainzImport`, `listenBrainzToken` (paths from Task 1's probe), `spotifyPrivacy = https://www.spotify.com/account/privacy/`, `musicBrainz = https://musicbrainz.org`
  - `AppModel.saveListenBrainz(username: String, token: String) throws`

Step copy (plain, numbered):
1. "Create a free ListenBrainz account (it uses a MusicBrainz login)."
2. "In ListenBrainz, connect Spotify so it records what you play from now on."
3. "To bring in your past listening, download your extended streaming history from Spotify's privacy page, then import it on ListenBrainz's import page. Spotify can take a few days to send the file."
4. "Type your ListenBrainz username here. Adding your token is optional; it lets RIPdio confirm the username is yours."

Intro line: "ListenBrainz is a free, open listening history run by the nonprofit MetaBrainz Foundation. RIPdio reads it to suggest music. It never posts anything."

Settings changes:
- Section "ListenBrainz": the controls plus the link "Your ListenBrainz profile".
- New section "Your taste": a multi-line field "Describe your taste (optional)" with placeholder "Warm 70s soul, Krautrock, nothing too polished", a 500-character cap, saved on edit. Note: "Used for recommendations and rAIdio. Sent to your AI provider."
- The Playback "Adventurousness needs Last.fm" note is removed.

- [ ] **Step 1:** Add `SetupChecksTests.listenBrainzCheckCopyHasNoJargon`, which asserts each `Fix.listenBrainz*` string contains no "MBID", "CF" or "token" except `Fix.listenBrainzToken`. Run; expect FAIL if the strings aren't final yet.
- [ ] **Step 2:** Implement the views. `ListenBrainzControls` has a username field, a `SecretInput` for the token with Remove, Save, and `CheckButton(okText: "ListenBrainz is connected")` calling `setupChecks.listenBrainz`. Saving clears the recommendation fingerprint (that happens through `inputs()`; nothing to do by hand).
- [ ] **Step 3:** Run `swift test` and the build command. Expected: pass, `** BUILD SUCCEEDED **`. Screenshot `-RIPdioPreviewOnboarding listenbrainz` and Settings.
- [ ] **Step 4: Commit** `feat(app): ListenBrainz onboarding step, Settings section and taste field`

### Task 11: Delete Last.fm

**Files:**
- Delete:
  - `Packages/RIPdioKit/Sources/RIPdioKit/Discovery/LastFM.swift`
  - `RIPdio/Onboarding/LastFMStep.swift`
  - `RIPdio/Components/NeedsLastFMState.swift`
  - `Tests/RIPdioKitTests/LastFMTests.swift`
  - `LastFMSessionTests` in `PersistenceAndErrorsFixWaveTests.swift`
- Modify:
  - `KeychainStore.swift`: remove `.lastfmAPIKey`
  - `Settings.swift`: remove `lastfmUsername`
  - `SetupChecks.swift`: remove `lastfm(…)`, the `lastFMSession` parameter, and the Last.fm `Fix` strings
  - `PlaybackCoordinator+Errors.swift`: remove `.lastfm`
  - `DiscoveryTypes.swift`: remove `LastFMDiscovering`, `ListenerCounting`, `LF*`, `.lastfmMissing`, `.lastfmKeyInvalid`
  - `SpotifyNewReleases.swift`: remove `LastFMKeyTracker`
  - `StationSources.swift`: remove the `LastFM: StationLastFM` extension
  - `RAIdioAgent.swift`: remove `RAIdioLastFM`
  - `AppleNewReleases.swift` and `SpotifyResolver.swift`: doc comments
  - `KeychainStoreTests.swift`, `SetupChecksTests.swift`, `RAIdioAgentTests.swift`, `RAIdioTestData.swift`, `StationBuilderTests.swift`, `DiscoveryServiceTests.swift`: remove the remaining Last.fm references
  - `SetupLinks`: remove the Last.fm URLs

- [ ] **Step 1: Failing check:** run `grep -rli 'lastfm\|last\.fm\|LFArtist\|LFAlbum\|LFTrack' RIPdio Packages/RIPdioKit/Sources Packages/RIPdioKit/Tests | grep -v LegacyCleanup`. Expected: matches (FAIL).
- [ ] **Step 2:** Delete and modify as listed. `LegacyCleanup` keeps its raw string literals (`"lastfmAPIKey"`, `"lastfmUsername"`, `"lastfm-listeners.json"`) with a comment saying why.
- [ ] **Step 3:** Run the grep again. Expected: no output. Run `swift test` (all pass) and the build command (`** BUILD SUCCEEDED **`).
- [ ] **Step 4: Commit** `chore: remove Last.fm`

### Task 12: Docs and How RIPdio works

**Files:**
- Modify: `RIPdio/Settings/HowItWorksView.swift`, `docs/design/ripdio-design.md`, `README.md`, `docs/build-rulings.md`, `docs/qa/checklist.md` (if present)

- [ ] **Step 1: How RIPdio works.** Replace the `lastfm` section with "ListenBrainz and MusicBrainz":
  - What ListenBrainz is.
  - What RIPdio reads: your listening history and stats if you add a username; site-wide charts for Trending; similar artists and top songs for stations.
  - What MusicBrainz gets: artist names, to find their IDs; genre searches for Browse.
  - RIPdio never posts listens.
  - The data is CC0, from the nonprofit MetaBrainz Foundation.
  - Attribution line: "Listening data from ListenBrainz. Music data from MusicBrainz."
  - Links: listenbrainz.org, musicbrainz.org, metabrainz.org.

  Then:
  - Merge the existing MusicBrainz/Cover Art section so it isn't duplicated.
  - Update the rAIdio paragraph to: "Sent to your AI provider: only what you type, your taste description, and your ListenBrainz listening history if you added a username. Recommendations uses the same rules." Keep the "Never sent" sentence.
  - Update "What stays on your Mac": the Keychain holds the Spotify sign-in, the ListenBrainz token and the AI key.
- [ ] **Step 2: Design doc:**
  - Update section 4: discovery is approach B with ListenBrainz/MusicBrainz, and the decision "drop Last.fm 2026-12-06: Pro required from 2026-12-01, terms ban AI use".
  - Update 5.3 (Everyone = ListenBrainz sitewide top albums this week), 5.5 (rewrite to the AI batch design and fallback), 5.6 (fixed MusicBrainz genres ranked by ListenBrainz popularity), 5.7 (ListenBrainz similar artists), 6 (taste = ListenBrainz plus typed text; tools list), 7 (onboarding step 2 = ListenBrainz).
  - Add the decisions-log entry and the Spotify call budget.
- [ ] **Step 3: README.** Replace the Last.fm bullets, setup step 3, privacy lines and attribution line with the ListenBrainz equivalents. Add the caveat that recommendations need some listening history in ListenBrainz, or an AI key plus a taste description.
- [ ] **Step 4: build-rulings.md.** Add a "## 2026-12-06: ListenBrainz" block listing every default from this plan's open questions, the Browse choice and why (MusicBrainz genres are curated and CC0; ListenBrainz has no per-tag album charts; release-group popularity gives a real ranking), and the stations fallback.
- [ ] **Step 5:** Run `grep -rli 'last\.fm\|lastfm' README.md docs/design RIPdio`. Expected: no output. Run the build: `** BUILD SUCCEEDED **`. Screenshot How RIPdio works in light and dark.
- [ ] **Step 6: Commit** `docs: ListenBrainz replaces Last.fm; AI Recommendations`

---

### Critical Files for Implementation
- `Packages/RIPdioKit/Sources/RIPdioKit/Discovery/DiscoveryService.swift`
- `Packages/RIPdioKit/Sources/RIPdioKit/rAIdio/RAIdioAgent.swift` (and `RAIdioRequestGuard.swift`)
- `Packages/RIPdioKit/Sources/RIPdioKit/Stations/StationBuilder.swift`
- `RIPdio/Discovery/DiscoveryModel.swift`
- `Packages/RIPdioKit/Sources/RIPdioKit/Discovery/SpotifyResolver.swift`

**ListenBrainz checks I made today against its docs:**
- **Recommendations fallback:** ListenBrainz's recommendations endpoint returns only recording IDs and scores, and a 204 means "not calculated yet". RIPdio looks up the album for each recording with the batch metadata call (`POST /1/metadata/recording/`, which returns artist and release names). That is enough for album recommendations.
- **Stations:** top songs for an artist come from the popularity endpoint (`top-recordings-for-artist`), which returns song names. Batch release-group popularity also exists, and Browse uses it for ranking.
- **Similar artists:** the labs service takes artist MusicBrainz IDs only, and has a JSON version at `/similar-artists/json`. RIPdio first finds the ID by searching MusicBrainz for the name, then caches it on disk.
- **Reading without a token:** the docs list no token requirement for reading listens or stats.
- **Not confirmed (left to Task 1's probe):**
  - The labs algorithm string: the live page shows a different example from the one in the research notes.
  - The reply shapes for labs and for the MusicBrainz genre search.
  - The ListenBrainz settings and import page addresses.
