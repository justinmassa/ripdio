# RIPdio logo kit

Original vector art for RIPdio, redrawn from the owner's AI concept. Every shape is
built from geometry (circles, arcs, rectangles). The SVGs contain no `<text>`, fonts or
embedded images. This is not Rdio's wordmark: the "o" is a plain ring with no speech
bubble or note shape, and nothing here resembles Spotify's mark.

The chosen design is **variant G**: a tall arched tombstone with a large "RIP" cut out
at its base, sitting on the same baseline as "dio". The arch above "RIP" is left clean.

## Files

| File | What it is |
|---|---|
| `ripdio-wordmark.svg` | Full-colour wordmark: grey tombstone with white "RIP", then blue "dio". Transparent background. |
| `ripdio-wordmark-white.svg` | All-white version for dark backgrounds. "RIP" is a true knockout (a hole), so the background shows through. |
| `ripdio-wordmark-1600.png` | The colour wordmark at 1600 px wide, transparent. |
| `ripdio-icon.svg` | macOS app icon master, 1024 x 1024. Used for every PNG at 64 px and up. |
| `ripdio-icon-small.svg` | Icon for 16 and 32 px: the same body and stone shape, slightly larger, with no lettering. |
| `AppIcon.appiconset/` | Drop-in Xcode asset: 10 PNGs (`icon_16x16.png` ... `icon_512x512@2x.png`) plus `Contents.json` (idiom `mac`). Each PNG is rendered straight from the SVG at its own size: `16x16`, `16x16@2x` and `32x32` (all 32 px or less) use `ripdio-icon-small.svg`; everything 64 px and up uses `ripdio-icon.svg`. |
| `previews/final.png` | Final review sheet: icon at 1024/128/64/32/16, colour wordmark on white, white wordmark on dark. |
| `previews/note-options.png`, `rip-bottom-options.png`, `rip-aligned-options.png` | Earlier comparison sheets (note variants A to E, lowercase "rip" at the base F1 to F3, and G against A and F2). |
| `previews/` (everything else) | Scratch renders used for review. Not deliverables; safe to delete. |
| `source/gen.py` | Writes all four SVGs (standard library only). `VARIANT = "G"` picks the design; the older variants (`A`, `B`, `C`, `D`, `E`, `F1`, `F2`, `F3`) remain behind the same switch. Change a number and rerun to regenerate. |
| `source/final_sheet.py` | Renders the appiconset, the 1600 px wordmark PNG and `previews/final.png` from the SVGs (needs `rsvg-convert` and Pillow). |
| `source/options*.py` | Rebuild the comparison sheets. |

To regenerate everything: `python3 source/gen.py && python3 source/final_sheet.py`.

## Colours

| Use | Hex |
|---|---|
| Tombstone | `#8E9399` |
| "RIP" in the colour wordmark | `#FFFFFF` |
| "dio" | `#008FD5` |
| Icon gradient, top to bottom | `#1AA0E6` to `#0083C8` |
| Icon tombstone | `#FFFFFF`, with "RIP" knocked out so the blue gradient shows through |

## Geometry notes

- **"dio".** Uniform 70-unit stroke with flat terminals.
  - The "d" is a ring plus a straight stem, meeting in a plain geometric join. The "i" is a straight stem plus a round dot whose top lines up with the top of the d.
  - The round bowls dip 4 units below the baseline and rise 4 above the flat x-height (270), a standard optical correction.
- **"RIP".** Square-shouldered geometric capitals, drawn as one outline plus counter per letter, so the knockout has no seams.
  - Its bottom sits exactly on dio's baseline.
  - It is drawn at 85% of dio's x-height (cap height about 230 units).
  - It is horizontally centred in the stone with a small optical nudge (7 units) to the right, because the P is open below its bowl and true centring looked left-heavy.
- **Tombstone.** It was sized for a full-x-height "RIP" with comfortable side margins, then kept at that size when "RIP" shrank 15%, which leaves more stone around the letters.
  - Semicircular arch springing just above where full-size caps would reach, so the arch is clean.
  - Flat sides, one plinth step.
  - The body continues a little below dio's baseline, then the plinth, so the stone reads as standing on the ground line.
- **Lockup spacing.** In the wordmark the gap from the stone's side to the "d" is 40 units, matching the spacing inside "dio" (d to i 44, i to o 38). The plinth tucks under the "d" below the baseline.
- **Icon.** The same stone and "RIP" proportions, centred on the body.
  - Body: 824 x 824 on a 1024 canvas, 100 px margins, corner radius 185.4 with smoothed (continuous) corners like Apple's shape.
  - Drop shadow: 10 px blur, 10 px down, black at 30%, kept inside the margin.

## Compromises

- **No lettering at 32 px and below.** "RIP" is clear at 128 and 64 px but turns to mush at 32 and 16, so those sizes show the plain stone.
- **A large stone.** In the wordmark the stone is noticeably taller than "dio" (about 1.9 times its height), because it was sized for a full-x-height "RIP" with side margins and a clean semicircular arch. Scale the whole lockup to taste; don't stretch the parts.
- **Colour wordmark "RIP" is white, not a hole.** It is filled white on a solid grey stone, as the colour list asks, so it looks the same on any background. The white wordmark and the icon use true knockouts.
- **The shadow is baked in.** It follows the Big Sur icon template. If the app moves to a macOS 26 Icon Composer `.icon` file, use the body without the shadow, because Icon Composer adds its own depth effects.
