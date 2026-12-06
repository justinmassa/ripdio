# ListenBrainz (research for RIPdio)

Probed 2026-12-06 with curl. See "ListenBrainz probe 2026-12-06" in `docs/spike-results.md` for the per-endpoint table. Summary:

- Base: `https://api.listenbrainz.org`; similar artists live on `https://labs.api.listenbrainz.org`. Every request carries `User-Agent: RIPdio/0.1.0 ( https://github.com/ripdio )`.
- Public reads (stats, listens, recommendations, recording metadata, release-group popularity, labs) need no token. An artist's top recordings returns 401 without one. A token goes in `Authorization: Token <t>` only.
- 204 means "stats not computed yet" (a real answer for a quiet or new account), not an error. 404 on a user path means no such user.
- Rate limit: 30 requests per window; `X-RateLimit-Reset-In` says seconds to wait. The client spaces calls one second apart and retries a 429 once.
- Labs similar artists: algorithm `session_based_days_9000_session_300_contribution_5_threshold_15_limit_50_skip_30`; returns `artist_mbid`, `name`, `score`.
- Collaborative-filtering recommendations return recording MBIDs only; `POST /1/metadata/recording/` with `inc="artist release"` turns them into artist and album names plus the release-group MBID.
- Onboarding links: `https://listenbrainz.org/settings/` (token), `https://listenbrainz.org/settings/music-services/details/` (connect Spotify so listens flow in), `https://listenbrainz.org/settings/import/` (import history). All three redirect to the MusicBrainz sign-in when logged out.
- Unverified: the top-recordings response shape (taken from the docs, no token to test), and the exact `user_name` key of a valid token reply (taken from the task brief).
