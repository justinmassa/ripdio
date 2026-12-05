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
