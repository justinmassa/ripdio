# RIPdio mini player: design

Date: 2026-12-08. Owner: Justin. Status: draft for approval.

## Intent

Bring back Rdio's mini player: a small dark strip window that floats over other apps so you can
control music without the full RIPdio window. Rdio's was its own draggable window (Rdio for Mac
changelog, 2011; Windows screenshot c. 2013, `docs/research` and the 2026-12-06 research notes).
The owner also remembers "some kind of album flip"; Rdio's desktop mini player had none we could
find, so RIPdio adds one: the cover flips the strip over to show what's coming up.

## Goals

- A compact strip window with the player bar's controls: previous, play/pause, next, the cover,
  song and artist with a progress bar (elapsed and total time), the heart (Liked Songs, same as
  the player bar), and a button back to the full app. The window's own close/minimize buttons on
  the left, like Rdio's.
- Opening the mini player **hides the big window** (owner: "switch modes"). Closing the mini
  player, or "back to full app", hides the strip and brings the big window back where it was.
- **The flip** (owner-approved): clicking the cover turns the strip over like a card, then the
  window grows downward to show the next 5 songs. Clicking a song plays it. Clicking the cover
  again flips back and shrinks the window.
- Ways to open it: ⌥⌘M, Window ▸ Mini Player, and a small icon in the player bar.
- It floats above other apps by default, with a Settings switch to turn floating off.
- RIPdio remembers where the strip was and whether it was in mini mode when you quit, and comes
  back the same way.

## Non-goals

- Not the iPhone-size layout (separate project).
- No menu-bar extra, no Dock-menu controls, no lyrics, no queue editing in the strip beyond
  clicking a song to play it.
- No new playback logic: the strip uses the same PlaybackCoordinator as the player bar.

## Anti-goals

- Never steal keyboard focus when it appears (it shouldn't jump in front of what the person is
  typing in unless they asked for it).
- Nothing RIPdio-only: the heart saves to Spotify like everywhere else.
- No extra Spotify requests: the strip reads the coordinator's state; it must not poll Spotify.

## Constraints

- Swift 6.4, SwiftUI + AppKit, macOS 14+ (Mac and iPhone are the only platforms; this is Mac).
- Same look as the player bar: blurred, darkened album art (`BlurredArtBackground`), white glyphs,
  Rdio fonts; dark in both light and dark mode, like the player bar.
- Works with remote playback (another device playing) and whole-playlist playback the same way the
  player bar does.
- Accessible: every control labelled; the flip announces "Up next" for VoiceOver; respects Reduce
  Motion (cross-fade instead of the flip).

## Approaches considered

1. **A second SwiftUI window sharing the one AppModel (chosen).** A `Window("Mini Player", id:
   "mini")` scene plus a small AppKit configurator for the floating level, borderless-style
   chrome and size changes. Playback, hearts and queue stay in sync for free. Hiding/showing the
   main window uses the existing window references.
2. **A separate AppKit NSPanel.** Full control of panel behavior (non-activating), but duplicates
   SwiftUI layout plumbing and is more code to keep in step with the player bar.
3. **A menu-bar mini player.** Rejected: Rdio's was a draggable window, and that's what the owner
   remembers.

Chosen: 1, with AppKit only where SwiftUI can't do it (window level, size animation, not
activating on show where possible).

## Decided details (the builder's calls are marked)

- Strip about 460 pt wide, about 64 pt tall (builder's call: exact metrics from the player bar).
- Flipped: grows to fit 5 rows of about 34 pt plus a small "UP NEXT" header; if fewer than 5 songs
  are queued, shows what there is, or "Nothing up next" (copy as in now playing).
- The 5 songs come from the same source as the now-playing "Up next" list (current item's songs
  after the playing one, then the next queue items). For a whole Spotify playlist (context play),
  where RIPdio can't see the song list, the flip side says "Spotify picks the next song" and has
  no list.
- Settings: Playback section, switch "Mini player stays on top of other windows" (on by default).
- Player bar icon: a small "shrink to mini player" glyph left of the heart (builder's call: SF
  Symbol, same size and weight as the volume icon).
- The window title is "RIPdio" so it shows correctly in Mission Control and ⌘-Tab.

## Left to the builder

- Exact animation timing for the flip and grow (aim: about 0.35 s, feels like a card turning).
- How the main window is hidden and restored (orderOut/makeKeyAndOrderFront vs. SwiftUI
  `dismissWindow`/`openWindow`), as long as its frame and route are kept.
- Tests: Kit-level for the "next 5 songs" selection; the window behavior is verified by build and
  a one-time on-screen check by the controller (never launch loops; see the no-window-popping
  rule).
