# Browse by Record Label Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring back Rdio's browse-by-label: the label on every album page, label pages (newest albums first, More walks back in time), labels in search results, and label stations.

**Architecture:** MusicBrainz supplies labels and catalogs (new calls on the shared `MusicBrainzLookup`, same 1-a-second throttle). Label catalogs become `LazyAlbums` lists resolved on Spotify 20 at a time through the existing `LazyResolver`, exactly like genre pages; a new `LabelCursor` on `LazyAlbums` lets More fetch the next span of years. A new `StationKind.label` routes through `StationBuilder` to a new `LabelStation`.

**Tech Stack:** Swift 6, SwiftUI (macOS), Swift Testing (`@Test`, `#expect`), RIPdioKit Swift package.

**Spec:** `docs/superpowers/specs/2026-12-12-label-browsing-design.md`

## Global Constraints

- Work in a separate worktree on branch `feature/label-browse`, never in the shared checkout on `main`.
- Kit tests: `swift test --package-path Packages/RIPdioKit` (baseline 1047 pass). App build check: `xcodegen generate >/dev/null && xcodebuild -project RIPdio.xcodeproj -scheme RIPdio -configuration Debug -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD SUCCEEDED"`.
- **Never launch the app, open windows, or run `scripts/dev-build.sh`** (it installs and relaunches on the owner's screen). No screenshots.
- MusicBrainz requests go only through `MusicBrainzLookup.get(_:)` (throttle, User-Agent, 503 retry). An ID that isn't a 36-char hex-and-dash MBID is never sent.
- Tests never touch the network or the real cache directory: `StubURLProtocol` (`Stub`) and `MusicBrainzLookupTests.tmpDir()`-style temp dirs, injected `now`.
- Code comments and on-screen copy in plain words, no em dashes in copy. Copy strings below are exact.
- "[no label]" MBID: `157afde4-4bf5-4039-8ad2-5a15acc85176`.
- Commit after each task with a message ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Stage explicit paths.

## Review Focus

- Album with no barcode whose MusicBrainz title carries an edition suffix ("Bleach (Deluxe Edition)"): the title fallback compares with `TitleNormalizer.normalize`, so it still finds the label. Test in Task 1.
- Label with no official albums at all (or only DJ mixes): the label page says "No albums found for this label." and the cursor ends (no endless More). Test in Task 4.
- MusicBrainz busy (503 twice) on first open: the error propagates (the page's existing error strip offers Try again), and nothing half-built is cached. Test in Task 4.
- Label names with quotes or symbols in search (`"Don't Look Back"`, `!K7`): Lucene-escaped, no crash, no broken query. Test in Task 1.
- Spotify quota spent while a label station refills: albums that fail to resolve are skipped, an all-failed batch throws `StationError.empty`, never a hang. Test in Task 5.

---

### Task 1: MusicBrainz label calls

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Labels/LabelTypes.swift`
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/ListenBrainz/MusicBrainzLookup+Labels.swift`
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/ListenBrainz/MusicBrainzLookup.swift` (make `get(_ entity:query:limit:)` and `get(_ url:)` internal, add `offset: Int = 0` to the query form, add an in-memory `labelInfo: [String: RecordLabel?]` dictionary for `label(id:)`)
- Create fixtures in `Packages/RIPdioKit/Tests/RIPdioKitTests/Fixtures/musicbrainz/`: `label-search-sub-pop.json`, `label-lookup-sub-pop.json`, `release-search-barcode-bleach.json`, `release-search-label-sub-pop.json`. Build them from these live shapes (trimmed, real field names): label search returns `{"labels":[{"id","name","type","score","area":{"name"},"life-span":{"begin","end","ended"}}]}`; label lookup returns one such object without `score`; release search returns `{"count":N,"releases":[{"id","title","date","barcode","status","artist-credit":[{"name"}],"release-group":{"id","primary-type","secondary-types":[...]},"label-info":[{"catalog-number","label":{"id","name"}}]}]}`. Sub Pop is `38dc88de-7720-4100-9d5b-3cdc41b0c474`, type "Original Production", area "United States", begin "1979"; Bleach barcode `098787003420` matches 4 releases, all with Sub Pop Records, one also with "Warner Music Canada". Capture fixtures from the real service (curl with the User-Agent `RIPdio/0.2.1 ( https://github.com/justinmassa/ripdio )`, a second apart, retry on 503) and trim them. Barcodes are sent digits-only as Spotify lists them: MusicBrainz already matches with or without leading zeros (measured on 11 real Spotify barcodes: 7 found, 4 not, so the title fallback matters).
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/MusicBrainzLabelTests.swift`

**Interfaces:**
- Produces:
  - `public struct RecordLabel: Codable, Sendable, Hashable, Identifiable { public let id: String; public let name: String; public var type: String?; public var area: String?; public var beginYear: Int?; public var endYear: Int?; public init(id:name:type:area:beginYear:endYear:) }` (optionals default nil), plus `public var detailLine: String` = the non-empty parts of `[type, area, years]` joined by `" \u{00B7} "`, where years is `"since 1979"` (begin only, not ended), `"1979\u{2013}2004"` (begin and end), `"until 2004"` (end only) or nothing.
  - `public struct LabelRelease: Sendable, Hashable { public let groupID: String; public let artist: String; public let title: String; public let date: String; public let secondaryTypes: [String] }` (`date` as MusicBrainz gives it, `""` when absent; `artist` = first artist-credit name).
  - `public struct LabelReleasePage: Sendable, Equatable { public let releases: [LabelRelease]; public let total: Int }`
  - On `MusicBrainzLookup`:
    - `public func searchLabels(_ text: String, limit: Int) async throws -> [RecordLabel]`
    - `public func label(id: String) async throws -> RecordLabel?`
    - `public func labelReleases(labelID: String, years: ClosedRange<Int>, offset: Int) async throws -> LabelReleasePage`
    - `public func releaseLabels(barcode: String) async throws -> [RecordLabel]`
    - `public func releaseLabels(artist: String, title: String) async throws -> [RecordLabel]`
    - `static let excludedLabelTypes: Set<String> = ["Publisher", "Distributor", "Manufacturer", "Rights Society", "Bootleg Production", "Broadcaster"]`
    - `static let noLabelID = "157afde4-4bf5-4039-8ad2-5a15acc85176"`

- [ ] **Step 1: Write the failing tests** (use the `rig` pattern from `MusicBrainzLookupTests`: `Stub`, `noWait` throttle, temp dir)
  - `labelSearchQueryShapeAndFilter`: `searchLabels("Sub Pop", limit: 6)` sends path `/ws/2/label`, query `label:"Sub Pop"`; returns only labels with score >= 60 whose type isn't in `excludedLabelTypes` (fixture includes a Publisher at score 45 and one at 90: both dropped), at most `limit`; first is `RecordLabel(id: "38dc88de-...", name: "Sub Pop Records", type: "Original Production", area: "United States", beginYear: 1979)`.
  - `labelSearchEscapesQuotes`: `searchLabels("Don't \"Look\" Back", limit: 6)` sends query `label:"Don't \"Look\" Back"`; `searchLabels("   ", limit: 6)` sends nothing and returns `[]`.
  - `labelLookupCachedInMemory`: two `label(id: sub pop)` calls send one request to `/ws/2/label/38dc88de-7720-4100-9d5b-3cdc41b0c474`; `label(id: "not-an-mbid")` sends nothing, returns nil; a 404 returns nil.
  - `labelReleasesQueryShape`: `labelReleases(labelID: subPop, years: 2024...2027, offset: 100)` sends path `/ws/2/release`, `query` = `laid:38dc88de-7720-4100-9d5b-3cdc41b0c474 AND primarytype:album AND status:official AND date:[2024 TO 2027]`, `limit` = `100`, `offset` = `100`; parses `total` from `count`, each release's group ID, first artist-credit name, title, date (missing date gives `""`), secondary types (missing gives `[]`). A non-MBID label ID sends nothing and returns `LabelReleasePage(releases: [], total: 0)`.
  - `barcodeLabelsMajority`: `releaseLabels(barcode: "098787003420")` sends query `barcode:098787003420`, returns `[Sub Pop Records]` only (Warner Music Canada is on 1 of 4 releases, under half). A fixture where every release lists "[no label]" returns `[]`. Non-digit characters are stripped from the barcode; an empty barcode sends nothing.
  - `titleArtistFallbackNormalized`: `releaseLabels(artist: "Nirvana", title: "Bleach")` sends query `release:"Bleach" AND artist:"Nirvana" AND status:official`; a fixture release titled "Bleach (Deluxe Edition)" by "Nirvana" counts, one titled "Bleach" by "Nirvana Tribute Band" doesn't.
  - Label choice rule (both `releaseLabels` forms): count each label once per release, keep labels on at least `ceil(n / 2)` of the n releases, never the no-label ID, order by count then first appearance, at most 2.

- [ ] **Step 2: Run them to verify they fail**
  Run: `swift test --package-path Packages/RIPdioKit --filter MusicBrainzLabelTests`
  Expected: compile failure (types and methods not defined).

- [ ] **Step 3: Implement** the types and the five methods. Years parse from the first four characters of `life-span.begin`/`end`. Search limit sent to MusicBrainz: `min(25, limit * 3)`. `releaseLabels` forms use `limit` 10.

- [ ] **Step 4: Run tests**
  Run: `swift test --package-path Packages/RIPdioKit --filter MusicBrainzLabelTests` then the full suite.
  Expected: all pass (1047 + new).

- [ ] **Step 5: Commit** `feat(labels): MusicBrainz label search, lookup, catalog and album-label calls`

### Task 2: Album labels, kept on disk

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Labels/AlbumLabels.swift`
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/AlbumLabelsTests.swift`

**Interfaces:**
- Consumes: Task 1's `releaseLabels(barcode:)`, `releaseLabels(artist:title:)`, `RecordLabel`.
- Produces:
  - `public protocol AlbumLabelLooking: Sendable { func releaseLabels(barcode: String) async throws -> [RecordLabel]; func releaseLabels(artist: String, title: String) async throws -> [RecordLabel] }` and `extension MusicBrainzLookup: AlbumLabelLooking {}`
  - `public actor AlbumLabels { public init(musicBrainz: any AlbumLabelLooking, cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory, now: @escaping @Sendable () -> Date = { Date() }); public func labels(for album: Album) async -> [RecordLabel] }`, file `album-labels.json`, keyed by `album.id`; found kept 30 days, empty kept 7 days, a thrown error returns `[]` and keeps nothing.

- [ ] **Step 1: Write the failing tests** with a fake `AlbumLabelLooking` that counts calls:
  - `barcodeFirst`: album with `upc: "098787003420"` asks barcode only, returns its labels.
  - `fallsBackToTitle`: barcode answer `[]` (or `upc` nil/empty) then asks `artist:` first artist name, `title:` album name.
  - `cachesHitsThirtyDaysMissesSeven`: a second call within 30 days (hit) or 7 days (miss) asks nothing; after 30 days + 1 s (hit) or 7 days + 1 s (miss) asks again; a new `AlbumLabels` on the same directory reads the file.
  - `failureNotCached`: fake throws, result `[]`, next call asks again.

- [ ] **Step 2: Run** `swift test --package-path Packages/RIPdioKit --filter AlbumLabelsTests`; expected compile failure.
- [ ] **Step 3: Implement** `AlbumLabels` (follow `MusicBrainzLookup`'s load-at-init, atomic-write cache pattern).
- [ ] **Step 4: Run** the filter, then the full suite; expected all pass.
- [ ] **Step 5: Commit** `feat(labels): album labels from MusicBrainz, kept 30 days`

### Task 3: Label catalog spans and the More cursor

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Labels/LabelCatalog.swift`
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Discovery/LazyAlbums.swift`
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/LabelCatalogTests.swift`, add to `LazyAlbumsTests.swift`

**Interfaces:**
- Consumes: Task 1's `LabelRelease`.
- Produces:
  - `public struct LabelCursor: Codable, Sendable, Equatable { public let labelID: String; public var windows: [ClosedRange<Int>]; public var seenGroups: Set<String> }` (windows still to fetch, newest first).
  - `LazyAlbums` gains `public var cursor: LabelCursor?` (default nil; old cached JSON without it still decodes), `init(albums:pending:cursor:)` with `cursor: LabelCursor? = nil`; `canLoadMore` = `!pending.isEmpty || cursor != nil`. `isEmpty` unchanged.
  - `LazyResolver.next` keeps `list.cursor` on everything it returns: the empty-batch early return, the normal return, and inside `DiscoveryError.partialLazy`.
  - `public enum LabelCatalog { public static let excludedSecondaryTypes: Set<String>; public static func windows(currentYear: Int, beginYear: Int?) -> [ClosedRange<Int>]; public static func albums(from releases: [LabelRelease], skipping seen: Set<String>) -> [ExternalAlbum]; static func date(_ s: String) -> Date? }`
  - `excludedSecondaryTypes` = `["DJ-mix", "Mixtape/Street", "Interview", "Audiobook", "Audio drama", "Spokenword", "Demo", "Field recording"]`.

- [ ] **Step 1: Write the failing tests**
  - `windowsForKnownFounding`: `windows(currentYear: 2026, beginYear: 1979)` == `[2024...2027, 2018...2023, 2012...2017, 2006...2011, 2000...2005, 1994...1999, 1988...1993, 1982...1987, 1978...1981]` (floor = founding year minus 1; the last span is cut at the floor).
  - `windowsForYoungLabel`: `windows(currentYear: 2026, beginYear: 2025)` == `[2024...2027]`; `beginYear: 2030` (bad data) == `[2024...2027]`.
  - `windowsUnknownFoundingStopAt1900`: `beginYear: nil` ends with a span whose lower bound is 1900, and no span lies below 1900.
  - `albumsOncePerGroupNewestFirst`: releases of group A dated `"2025-05-16"` and `"2024"`, group B `"2025-09-12"`, group C `""`: result order B, A, C; A's `releaseDate` is 2025-05-16 (the newest of its releases), C's is nil; `upc` always nil.
  - `albumsSkipSeenExcludedAndBlank`: a group in `seen`, a release with secondary type `"DJ-mix"`, one with blank artist, and two different groups with the same normalized artist and title ("Bleach" / "Bleach") all yield one album at most per artist and title, none from seen or excluded groups.
  - `dateParsing`: `date("1989")`, `date("1989-06")`, `date("1989-06-15")` give UTC midnight on 1989-01-01, 1989-06-01, 1989-06-15; `date("")` and `date("19xx")` give nil.
  - In `LazyAlbumsTests`: `cursorKeepsMoreAvailable` (`LazyAlbums(pending: [], cursor: c).canLoadMore == true`), `oldJSONWithoutCursorDecodes`, and `resolverKeepsCursor` (after `LazyResolver.next` on an empty `pending`, a normal batch and a partial failure, the result's `cursor == list.cursor`).

- [ ] **Step 2: Run** `swift test --package-path Packages/RIPdioKit --filter "LabelCatalogTests|LazyAlbumsTests"`; expected compile failure.
- [ ] **Step 3: Implement.** Spans: first `(Y-2)...(Y+1)`; then, with `lo` the lower bound of the last span, six-year spans `(lo-6)...(lo-1)` while `lo - 1 > floor`, the last one's lower bound raised to `floor`. `floor = beginYear.map { max(1900, min($0, Y - 2) - 1) } ?? 1900`. Sort: by parsed date descending, undated last, ties keep input order.
- [ ] **Step 4: Run** the filter then the full suite; expected all pass.
- [ ] **Step 5: Commit** `feat(labels): label catalog spans and a More cursor on lazy lists`

### Task 4: Label albums in DiscoveryService

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Labels/LabelFetcher.swift`
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Discovery/DiscoveryService.swift`, `Packages/RIPdioKit/Sources/RIPdioKit/Discovery/DiscoveryTypes.swift` (protocol + cache key)
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/DiscoveryLabelTests.swift`

**Interfaces:**
- Consumes: Task 1 (`label(id:)`, `labelReleases(labelID:years:offset:)`), Task 3 (`LabelCatalog`, `LabelCursor`, `LazyAlbums.cursor`).
- Produces:
  - `public protocol LabelReleaseSearching: Sendable { func label(id: String) async throws -> RecordLabel?; func labelReleases(labelID: String, years: ClosedRange<Int>, offset: Int) async throws -> LabelReleasePage }`, `extension MusicBrainzLookup: LabelReleaseSearching {}`.
  - `public struct LabelFetcher: Sendable` in new file `Packages/RIPdioKit/Sources/RIPdioKit/Labels/LabelFetcher.swift`: `public init(source: any LabelReleaseSearching, now: @escaping @Sendable () -> Date = { Date() })`; `public func start(labelID: String, target: Int) async throws -> LazyAlbums` (label lookup for the founding year, spans, then `fill`); `public func fill(_ list: LazyAlbums, target: Int) async throws -> LazyAlbums`; `public func pool(labelID: String, target: Int) async throws -> [ExternalAlbum]` (start, then fill until `target` pending or no spans). None of these resolve on Spotify. Shared by `DiscoveryService` and the app's label station, over the one `MusicBrainzLookup`.
  - `DiscoveryService.init` gains `labels: (any LabelReleaseSearching)? = nil` (last parameter); it keeps a `LabelFetcher` built from it with the service's `now`.
  - `public func albums(forLabel id: String) async throws -> LazyAlbums` = `start(labelID:target: 20)` then `lazy.next(_, count: 20, filter: nil)`.
  - `more(_:)` first calls `fill(list, target: 20)` when `pending.count < 20` and `cursor != nil`.
  - `DiscoveryCache.Key.label(_ id: String) -> String` = `"label-\(id)"` (not an account key).
  - Constants: `DiscoveryService.labelPage = 20`, `LabelFetcher.pagesPerSpan = 3`, `LabelStation.poolSize = 40`.

- [ ] **Step 1: Write the failing tests** with a fake `LabelReleaseSearching` (records each `(years, offset)` asked; returns canned pages) and the fake resolver used in `DiscoveryServiceTests` (finds every album), `now` pinned to 2026-12-12:
  - `firstOpenFillsTwentyThenResolves`: label founded 1979; span 2024...2027 holds 12 albums, span 2018...2023 holds 30. Result: 20 albums resolved, the rest pending, `cursor.windows.first == 2012...2017`, and both spans' group IDs in `cursor.seenGroups`.
  - `pagesWithinSpan`: a span whose first page says `total: 250` asks offsets 0, 100, 200.
  - `bigSpanSplits`: span 2018...2023 whose first page says `total: 900` is not paged; it is replaced at the front of the spans by 2021...2023 then 2018...2020, which are fetched in that order. A one-year span with `total: 900` takes its 3 pages and moves on.
  - `moreWalksBack`: calling `more` on a list with 5 pending and a cursor fetches the next span before resolving; when the last span is fetched, `cursor` is nil and `canLoadMore` follows `pending`.
  - `noAlbumsEndsCleanly`: every span empty (or only DJ mixes): result `isEmpty`, `cursor == nil`, `canLoadMore == false`.
  - `busyOnFirstOpenThrows`: fake throws `DiscoveryError.serviceBusy(.musicBrainz)` on the first span: `albums(forLabel:)` throws it.
  - `busyAfterSomeAlbumsKeepsThem`: span 1 succeeds with 8 albums, span 2 throws: returns the 8 (resolved), span 2 still first in `cursor.windows`.
  - `busyOnMoreWithNothingPendingThrows`: `more` on a list with albums, empty `pending` and a cursor, whose next span throws: `more` throws (the error strip shows), list unchanged.
  - `labelLookupFailureStillLists`: `label(id:)` throws: spans start from 1900 floor rules (`beginYear` nil) and albums still list.
  - `poolCollectsForty`: `LabelFetcher.pool(labelID:target: 40)` fetches spans until it has 40 albums or runs out, returns them without resolving (the fake resolver is never asked).
  - `noLabelSourceIsEmpty`: `labels: nil` returns an empty `LazyAlbums`.

- [ ] **Step 2: Run** `swift test --package-path Packages/RIPdioKit --filter DiscoveryLabelTests`; expected compile failure.
- [ ] **Step 3: Implement.** Current year = UTC Gregorian year of `now()`. `LabelFetcher.fill`: while `pending.count < target` and spans remain, fetch the span's pages, add `LabelCatalog.albums(from:skipping:)` to `pending`, insert all its group IDs into `seenGroups`, drop the span; empty `windows` sets `cursor = nil`. A span whose first page reports more than `pagesPerSpan * 100` releases and covers more than one year is split in two (newer half first) and put back at the front instead of being paged. A thrown fetch error is rethrown when `pending` is still empty; otherwise filling stops and the span stays. Then `lazy.next(list, count: labelPage, filter: nil)`.
- [ ] **Step 4: Run** the filter then the full suite; expected all pass.
- [ ] **Step 5: Commit** `feat(labels): label pages as lazy lists, walking back one span at a time`

### Task 5: Label stations

**Files:**
- Create: `Packages/RIPdioKit/Sources/RIPdioKit/Stations/LabelStation.swift`
- Modify: `Packages/RIPdioKit/Sources/RIPdioKit/Queue/StationSeed.swift`, `Queue/QueueItem+Station.swift`, `Stations/StationMessages.swift`, `Stations/StationBuilder.swift`, and any other exhaustive `switch` on `StationKind` the compiler names (kit only; app switches are Task 6)
- Test: `Packages/RIPdioKit/Tests/RIPdioKitTests/LabelStationTests.swift`, add to `StationMessagesTests.swift` and `StationBuilderTests.swift`

**Interfaces:**
- Consumes: `AlbumResolving`, `StationSpotify.albumTracks(id:offset:)`, `RequestLimiter`, `StationTrack`.
- Produces:
  - `StationKind.label(id: String, name: String)`; `displayTitle` = `"\(name) station"`; `seedArtist` = nil.
  - `StationMessages.failure(StationError.empty, kind: .label(_, name))` message: `"Couldn't find songs from \(name) on Spotify."`
  - `public protocol LabelStationTracks: Sendable { func tracks(labelID: String, size: Int, exclude: Set<String>) async throws -> [StationTrack] }`
  - `public actor LabelStation: LabelStationTracks { public init(pool: @escaping @Sendable (String) async throws -> [ExternalAlbum], resolver: any AlbumResolving, spotify: any StationSpotify, limiter: RequestLimiter, rng: any RandomNumberGenerator & Sendable = SystemRandomNumberGenerator()) }`; `public static let poolSize = 40`, `albumsPerBatch = 5`, `songsPerAlbum = 2`. A pool error is rethrown (the station's failure message shows).
  - `StationBuilder.init` gains `labels: (any LabelStationTracks)? = nil` (after `library`); `nextBatch` for a `.label` seed returns `labels.tracks(...)` URIs, throws `StationError.empty` when `labels` is nil or the answer is empty, and never uses the similarity or catalog paths.

- [ ] **Step 1: Write the failing tests** (seeded RNG, fakes for pool, resolver, spotify):
  - `batchIsFiveAlbumsTwoSongs`: pool of 12 albums, each resolving with 8 playable tracks: `tracks(size: 10)` returns 10 tracks from 5 distinct albums, 2 each, none in `exclude`, no `spotify:local:` or `isPlayable == false` tracks.
  - `poolAndTracksCachedPerLabel`: a second batch for the same label asks the pool once in total and fetches each album's tracks at most once.
  - `prefersAlbumsNotYetUsed`: across 2 batches from a 12-album pool, the second batch's albums differ from the first's.
  - `failedResolvesSkipped`: 3 of 12 albums resolve `.failed`, 2 `.miss`: batch still fills from the others.
  - `allFailIsEmpty`: every album `.failed` (quota spent): returns `[]` promptly.
  - `StationBuilderTests.labelSeedUsesLabelSource`: a `.label` seed returns the fake label source's URIs; `labels: nil` throws `StationError.empty`.
  - `StationMessagesTests.labelEmptyCopy` and a `displayTitle` check (`"Sub Pop Records station"`).

- [ ] **Step 2: Run** `swift test --package-path Packages/RIPdioKit --filter "LabelStationTests|StationBuilderTests|StationMessagesTests"`; expected compile failure.
- [ ] **Step 3: Implement.** Per batch: shuffle the label's pool, take albums not used this session first (then reuse), resolve them in batches through `resolver.resolve(_:missTTL: nil)` until 5 albums with playable unexcluded songs are found or the pool is spent; fetch each album's first track page through `limiter.run`; take 2 random eligible songs per album; interleave by album. `StationTrack.artist` = the track's first artist name.
- [ ] **Step 4: Run** the filter then the full suite; expected all pass.
- [ ] **Step 5: Commit** `feat(labels): label stations`

### Task 6: The app: label page, album-page link, search, station, docs

**Files:**
- Modify: `RIPdio/App/AppModelTypes.swift` (`Route.label(RecordLabel)`, title = name), `RIPdio/Shell/RouteView.swift`, `RIPdio/Discovery/BrowseView.swift` (make `TagTile` internal as `NameTile`; add `LabelView`), `RIPdio/Discovery/DiscoveryModel.swift` (`DiscoverySource.albums(forLabel:)`, `TTL.label = 86_400` (one day: a newest-first page; resolved albums stay cached 30 days, so a refresh costs little), `loadLabel(_ label: RecordLabel)`, `labelAlbums(_ id: String) -> [Album]`, `static func labelKey(_ id: String) -> String`), `RIPdio/App/PreviewDiscovery.swift` (`albums(forLabel:)` returns `LazyAlbums()`), `RIPdio/App/AppModel.swift` and `AppModel+Discovery.swift` (pass `labels: hub.musicBrainz` to `DiscoveryService`; new `AppModel` properties `albumLabels: AlbumLabels?` and `labelSource: MusicBrainzLookup?`, live = `AlbumLabels(musicBrainz: listenBrainz.musicBrainz)` and `listenBrainz.musicBrainz`, preview = nil), `RIPdio/App/AppModel+Stations.swift` (`liveStations` passes `labels: LabelStation(pool: { [fetcher = LabelFetcher(source: hub.musicBrainz)] in try await fetcher.pool(labelID: $0, target: LabelStation.poolSize) }, resolver: resolver, spotify: api, limiter: limiter)` to `StationBuilder`; preview stations pass nil), `RIPdio/Library/CatalogHeader.swift` (detail links), `RIPdio/Library/AlbumView.swift`, `RIPdio/Library/SearchDropdown.swift` (`SearchResultsView` Labels section), every app `switch` on `StationKind` the compiler names, `RIPdio/Settings/HowItWorksView.swift`, `README.md`, `docs/build-rulings.md`, `docs/research/features.md`.

**Interfaces:**
- Consumes: everything above.
- Produces (app only):
  - `struct DetailLink: Identifiable { let id: String; let title: String; let action: () -> Void }`; `CatalogHeader` gains `var detailLinks: [DetailLink] = []`, drawn after the detail text, each preceded by `" \u{00B7} "`, the title hand-cursor and accent-on-hover like the byline.
  - `LabelView(model: AppModel, label: RecordLabel)`.

- [ ] **Step 1: Label page.** `LabelView` mirrors `TagView`: `DiscoveryPage(model:title: label.name)`; content: `label.detailLine` in grey 13 pt when it isn't empty (when the route's label has no type or area, the page calls `model.labelSource?.label(id:)` once and uses its answer); `RdioButton(title: "Play station", symbol: "dot.radiowaves.left.and.right") { model.startStation(.label(id: label.id, name: label.name)) }`; then `AlbumGrid` when there are albums, and `MoreButton` whenever `discovery.canLoadMore(key)` (even with no albums yet: the first 20 can all miss on Spotify while older spans remain); `DiscoveryStatusNote` with empty copy `"No albums found for this label."` only when there are no albums and nothing more to load; `.task(id: label.id) { await discovery.loadLabel(label) }`. Route case `case .label(let l): LabelView(model: model, label: l).id(l.id)`.
- [ ] **Step 2: Album page.** After the album loads, a separate `.task(id: album.id)` sets `@State labels: [RecordLabel]` from `await model.albumLabels?.labels(for: album) ?? []`; header passes `detailLinks: labels.map { l in DetailLink(id: l.id, title: l.name) { model.navigate(.label(l)) } }`.
- [ ] **Step 3: Search.** `SearchResultsView` adds `@State labels: [RecordLabel] = []`, loaded in its own `.task(id: query)` via `(try? await model.labelSource?.searchLabels(query, limit: 6)) ?? []` (cleared first), shown as a `"Labels"` section of `NameTile(name: l.name) { model.navigate(.label(l)) }` between Albums and Songs, only when non-empty, never blocking the Spotify results.
- [ ] **Step 4: Station wiring and switches.** Add `.label` to every app switch the compiler flags (ActionMenu, ArtistView, PreviewStations, AppModel+Preview, AppModel+Stations), with label stations behaving like artist stations minus the artist link.
- [ ] **Step 5: Docs.** HowItWorksView's "What MusicBrainz gets" paragraph adds, verbatim: `"For record labels: on an album page, the album's barcode (UPC) as Spotify lists it, or its artist and title when the barcode finds nothing, to learn its label; on a label page or label station, the label's MusicBrainz ID and the years being listed; and when you search, what you typed, to find labels. Album labels are kept on your Mac for 30 days."` Mirror the same facts in README's privacy/services section. Append one dated ruling line to `docs/build-rulings.md` summarising the spec's data path and its "Costs if wrong". In `docs/research/features.md` change the "Label browse / label pages" row to `| Label browse / label pages | **Yes (MusicBrainz)** | Spotify removed album \`label\`; labels and catalogs come from MusicBrainz (2026-12-12) |`.
- [ ] **Step 6: Build.** Run the Global Constraints app build command. Expected: `BUILD SUCCEEDED`, no `error:`. Then the full kit suite; expected all pass.
- [ ] **Step 7: Commit** `feat(labels): label pages, album-page label links, label search and stations in the app`
