# Browse by record label: design

Date: 2026-12-12. Owner request: "a friend said the thing he missed most about Rdio was being able
to browse by record label. Can we bring that back?" Owner chose "just dive in", so every call below
is the builder's, made from the code and RIPdio's earlier rulings.

## Why

Rdio's label pages (and starting a station from one) were a loved discovery tool
(`docs/research/features.md`, "Search and browse by label"). `features.md` marked it "Can't" because
Spotify removed album `label` for Development Mode apps in February 2026. MusicBrainz (already
used for genres, artist bios and cover art) knows each release's label and every label's catalog,
free and without an account.

## What ships

1. **Label on the album page.** The header's detail line becomes
   `Album · 1989 · Sub Pop Records`; the label name is a link to the label page. Up to two labels.
   No label known: the line is unchanged, no note, no error.
2. **Label page** (`Route.label`). Title = label name; a grey line under it with type, country and
   years (`Original Production · United States · since 1979`); a **Play station** button; the
   label's albums, **newest first**, 20 at a time with **More**, walking back through the catalog
   one span of years at a time until it runs out.
3. **Labels in search.** The full search results page gets a **Labels** section (bordered name
   tiles, like Browse's genre tiles) under Albums. The dropdown is unchanged (MusicBrainz allows one
   request a second; the dropdown searches as you type).
4. **Label station.** Endless shuffle of songs from the label's albums, two songs per album, five
   albums a batch, from its newest dozen or so years of albums.
5. **Docs.** How RIPdio works, README and `build-rulings.md` say what MusicBrainz now gets.
   `features.md` row "Label browse / label pages" becomes "Yes (MusicBrainz)".

## Data path

- **Album → label:** MusicBrainz release search by the Spotify album's barcode (`upc`); if no
  barcode or no hit, a release search by exact title and artist. A label counts when it is on at
  least half of the matching releases; the special "[no label]" entry (self-released) never shows.
  Kept on disk by Spotify album ID: found 30 days, nothing found 7 days, failures never kept.
- **Label catalog:** MusicBrainz release search, 100 a page. First an undated probe,
  `laid:<label> AND primarytype:album AND status:official` (no date clause). A label with up to 300
  album releases is read whole from it: one to three requests, all at once, undated releases
  included (listed last), no label lookup and no spans, and the list has nothing more to fetch.
  A bigger label drops the probe's page, looks the label up, and searches
  `... AND date:[lo TO hi]` a span at a time, at most 3 pages a span. Spans: the last three years
  (incl. next year), then six-year spans back to the label's founding year (1900 when unknown); a
  label that has closed starts from its last year instead (first span up to its closing year plus
  one). Each album (release group) listed once, at the date of the label's newest release of it
  (in that span, for big labels); so a reissue shows when the label reissued it.
  DJ mixes, mixtapes, interviews, audiobooks, audio drama, spoken word, demos and field recordings
  are skipped. Albums are looked up on Spotify 20 at a time (one search each, cached 30 days):
  the same cost and code path as a genre page (`LazyResolver`). The page list is kept one day.
- **Label search:** MusicBrainz label search, score 60 or more, excluding publishers, distributors,
  manufacturers, rights societies, bootleg producers and broadcasters; at most 6 shown.

## Approaches considered

- **MusicBrainz for labels, Spotify for playback (chosen).** Free, already in the app, rich label
  data. Costs one Spotify search per album shown, like genre pages.
- **Spotify search `label:` filter.** Undocumented, unverified in Development Mode, and the album
  `label` field is gone, so it couldn't show a label on an album page. Rejected.
- **Spotify `copyrights` text ("℗ 1989 Sub Pop Records").** Messy (distributors, "under exclusive
  license to"), gives no catalog. Rejected.

## Non-goals

Following labels, a "best known" sort, EPs and singles on label pages, labels in the search
dropdown, label pages in the preview (demo) mode (shows "No albums found").

## Costs if wrong

A small label (up to 300 album releases) costs one to three MusicBrainz requests, a second apart.
A big label's first open takes a few seconds (the probe, one label lookup, then 1 to 3 MusicBrainz
requests a span, a second apart), and its undated releases never show (spans need a date); a closed
big label's releases dated after its closing year plus one don't show either. A label's reissue of
an old album shows among its new releases. An album whose barcode differs from MusicBrainz's and
whose title differs too, after one edition suffix like "(Remastered 2009)" is dropped, shows no
label.
