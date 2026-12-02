# Changelog

## v3.3.0 (2026-12-02)
### Fixed
- **Alias URL of one status saved two files** — the scraper emits both `status/ID` and `status/ID/video/1` for a video tweet; `norm_url` deduped the DB row but the output filename hash used the raw URL, so the alias became a second file. The hash now uses the canonical status id (video index dropped); multi-video tweets stay distinct via `%(id)s`.
- **`db_backup.sh restore --db` was ignored** — the dump hardcodes `CREATE DATABASE`/`USE <orig>` and the client ran with no `-D`, so `--db <target>` only changed the confirmation prompt and row-count query; data always landed in (and dropped/replaced) the dump's original database. Restore now creates the target and rewrites the dump's DB name to it, so `--db` actually isolates the restore.
- **Watcher went deaf after the first run** — `inotifywait` watched `queue.txt` by path, but `process_queue_safe` rewrites the queue via `mv` (new inode), so appends after the first processing pass were never seen and the queue stalled. The watcher now watches the directory and ignores its own rewrites via a content-hash guard.
- **`status='success'` used as proof a file exists** — the skip check trusted the DB row, so a URL whose file was later lost (e.g. the name-collision overwrite below, or a downloads mount change) logged `[SKIP] Already downloaded` forever and never re-fetched. `download_url` now re-downloads unless the recorded `file_path` is still on disk (`db_done_with_file`).
- **Duplicate downloads of the same tweet** — history was keyed by the raw URL, so one status could be stored as `twitter.com/...`, `x.com/...`, or under a different username (retweet), each treated as new and fetched again. All rows now collapse to `x.com/i/status/<id>[/video/<idx>]` via `norm_url()`; the video index is kept, since a tweet's `/video/1` and `/video/2` are different media. Applied on read and on write (`db_url_exists`, `db_record_success`, `db_record_failure`, `db_get_info`).
- **Split / broken platform folder** — X downloads could land in `twitter/` or `x/`, and a stray newline from the extractor probe created a literal `twitter\ntwitter` folder. The extractor name is now sanitized and `twitter` maps to `x`, so one platform keeps one folder.
- **xbookmark scraper emitted mixed URL forms** and deduped by exact string, so the same tweet entered the queue twice. Links are now keyed by status id and emitted canonically (`x.com/i/status/<id>[/video/1]`).
- **Trailing-comma URLs from old JSON pastes** (~3000 rows) defeated matching. `norm_url()` and the DB predicate now trim trailing `,`/CR/spaces (and `normalize.sh` drops non-URL junk rows), so comma-rotated and clean copies of the same status collapse and no longer re-download.
- **Empty/garbage `cookies.txt` aborted every download** — an 0-byte or non-Netscape cookie jar made yt-dlp fail with `does not look like a Netscape format cookies file` on every attempt, including the profile rescans. The file is now validated (`cookie_file_ok`); if invalid it is ignored (`[WARN]`) and removed by `entrypoint.sh`, so downloads fall back to the anonymous path (verified working for PornHub).
- **0-byte `.part`/`.ytdl` leftovers** (left behind by an out-of-disk run) blocked a re-download. `purge_zero_partials` now deletes them at startup, before `purge_stale_partials`.
- Queue noise: deleted queue lines came back on every container start because `requeue_from_history` rebuilt `queue.txt` from the DB at boot and failed URLs had no cooldown.
- Per-URL `[RETRY] Re-queued: <url>` log spam replaced with an aggregate count.

### Added
- `normalize.sh` — one-shot, idempotent fixer for existing libraries: dedups history by canonical URL, merges folder drift, prunes byte-identical duplicate files.
- `norm_url()` / `sql_url_match()` self-checks and canonical-URL assertions in `tests/queue_requeue_selfcheck.sh`.
- `tests/db_done_with_file_selfcheck.sh` — asserts the skip guard only fires when the recorded file is still on disk.
- `WATCH_MODE` (default `simple`) — `queue.txt` is the only queue; nothing is re-queued from history, so deleting a line is permanent. `full` keeps the old repair behaviour.
- `REQUEUE_INTERVAL_H` (default `6`) — history rebuild/repair runs at most once per interval instead of on every start (also enforced at runtime in the inotify loop).
- `REQUEUE_COOLDOWN_H` (default `12`) — a failed single URL is not re-queued until its last failure is that old (`db_list_stale_failed_urls`).
- `tests/queue_requeue_selfcheck.sh` — assert-based check for cooldown, dedupe, interval gate and `WATCH_MODE` guards.

### Changed
- **Faster downloads** — yt-dlp now runs with `-N $FRAGMENT_WORKERS` (default `8`) and `--http-chunk-size $HTTP_CHUNK_SIZE` (default `10M`), both settable in `.env`. Sources throttle per connection, so parallel fragment/range fetches use far more of the available bandwidth. Fallback download got `-N` too.

## v3.2.0 (2026-11-15)
### Added
- **PornHub support** — single videos plus model/user/channel/pornstar/playlist pages. Profile URLs are downloaded with `--yes-playlist` into `downloads/Videos/pornhub/<profile>/`; already-downloaded files are skipped on re-runs.
- `docker-compose.yml` — `dns: 1.1.1.1, 1.0.0.1` for the downloader, since Indonesian ISPs DNS-poison `pornhub.com` to an unreachable IP.

### Fixed
- `entrypoint.sh` — restart loop: `id -u "$USER_UID"` never matched a numeric UID on busybox, so `adduser` was re-run on every boot and failed with `user already in use` under `set -e`. UID lookup now goes through `getent passwd`.
- Playlist/profile downloads no longer silently download only the first video (`--no-playlist` was hard-coded in the main, title and fallback commands). Profile URLs are re-scanned on every run instead of being skipped by history, so new uploads are picked up.

## v3.1.0 (2026-08-30)
### Added
- **Three database backends, chosen from `.env`** — Local SQLite, Cloud MySQL via direct VPS IP, or Cloud MySQL via Cloudflare tunnel. Switching only needs the correct `DB_URI`/`DB_MODE`.
- **Cloudflare tunnel support** — bundled `cloudflared-mysql-tcp` container opens a `cloudflared access tcp` tunnel on `127.0.0.1:3307`, so a cloud DB stays reachable without exposing its 3306 port to the internet. No binary installed on the host.
- **`CF_TUNNEL_HOSTNAME` / `CF_ACCESS_CLIENT_ID` / `CF_ACCESS_CLIENT_SECRET`** — `.env` variables for tunnel mode.
- **F.A.Q.** — troubleshooting section added to `README.md`.

### Changed
- `docker-compose.yml` — **no hard-coded hostnames/IPs**; all DB connection values come from `.env` via interpolation (`${DB_URI}`, `${CF_TUNNEL_HOSTNAME}`, etc.).
- `yt-downloader` uses `network_mode: host` so yt-dlp reaches download sources when the Docker bridge has no working egress (e.g. WSL2 mirrored networking).
- `cloudflared-mysql-tcp` also uses `network_mode: host` so it binds `127.0.0.1:3307` directly, bypassing `docker-proxy` loopback (unreliable in WSL). On native Linux Docker, `host` networking is fully supported and the exact same compose file runs as-is.
- `run.sh` — auto-starts the tunnel container when `DB_URI` points to `127.0.0.1`, and stops it otherwise. Entry point is `./run.sh` (not bare `docker compose up`).
- `README.md` / `.env.example` — documented all three modes with per-mode `.env` examples.

### Notes
- Tunnel mode server-side requires a published Cloudflare route `TCP → <db-container>:3306` (the port *inside* the docker network) plus an Access service token allowed for that hostname.

## v3.0.0 (2026-08-30)
### Added
- **Shared (Cloud) Database** — history can now be stored on a remote **MySQL/MariaDB** server instead of local SQLite, so multiple PCs running this app share the same download history.
- **Backend selection via `.env`** — `DB_MODE=local` (SQLite, default) or `DB_MODE=cloud` (MySQL/MariaDB). All credentials and the cloud link live in `.env` (`DB_URI`), never in code.
- **`db_history.sh migrate-cloud`** — one command to push existing local `history.db` rows into the cloud database.
- **`.env.example`** — template documenting `DB_MODE`, `DB_FILE`, `DB_URI`, and runtime user settings.

### Changed
- `db_history.sh` now routes every query through `db_exec`, which dispatches to SQLite (`sqlite3`) or MySQL (`mysql`) based on `DB_MODE`.
- `db_history.sh` schema is created per backend (SQLite vs MySQL `CREATE TABLE`).
- `Dockerfile` — added `mariadb-client` package.
- `docker-compose.yml` — passes `DB_MODE` and `DB_URI` through from `.env`.
- All version references bumped to v3.0.0.

### Notes
- Only **history** is shared. Downloaded media files still land on the PC that downloaded them (`downloads/` is not synced).
- Duplicate detection becomes global in cloud mode: a video downloaded on PC 1 is skipped on PC 2.

## v2.1.1 (2026-07-19)
### Fixed
- **Race condition on queue file** — `process_queue_safe()` now takes a snapshot before processing, preventing URLs added mid-download from being lost. Preserves new entries added during processing.
- **Deprecated `--get-title` flag** — replaced with `--print` to stay compatible with latest yt-dlp.
- **Redundant yt-dlp requests after download** — file path and size are now obtained via local filesystem (`find` + `stat`) instead of making additional HTTP requests.
- **User/group creation in Alpine container (`entrypoint.sh`)** — fixed shell syntax error (`local` keyword outside function) and improved group conflict resolution when the target GID already exists as a system group.
- **Watch mode inefficiency** — installed `inotify-tools` in Docker image so watch mode uses event-driven notification instead of 5-second polling.
- **Missing `findutils` dependency** — added `findutils` to Docker image for `find -printf` support used in file detection.
- **Log files never cleaned** — logs older than 7 days are now automatically deleted.
- **Version inconsistency** — all files (`Dockerfile`, `docker-compose.yml`, `entrypoint.sh`, `run.sh`) now consistently reference v2.1.1.

### Changed
- `--merge-output-format mp4` moved from global `build_ytdlp_opts()` into per-category blocks (audio/twitter/default) for better clarity.
- `downloader.sh` — log cleanup routine added before download operations.
- `Dockerfile` — added `inotify-tools` and `findutils` packages.

## v2.1.0 (2026-07-07)
### Added
- **SQLite Download History** — migrated download history from text file to SQLite database
- **Duplicate detection** — URLs that have already been downloaded are automatically skipped
- **`db_history.sh`** — bash module for SQLite management (init, record, check, stats, migration)
- **Auto-migration** — automatic migration from `history.txt` to `history.db` on first run
- **Download stats** — view download statistics via `db_history.sh stats`

### Changed
- `downloader.sh` now uses SQLite to record history instead of a text file
- `Dockerfile` — added `sqlite` package

### Fixed
- **SQL parse error** — `file_size` from yt-dlp can be `NA` (non-numeric), now sanitized before storage

## v2.0.0 (2026-07-06)
### Added
- **Twitter/X support** — download videos from Twitter/X at the best quality
- **Auto-detect Twitter/X URLs** — automatically detects `twitter.com` and `x.com` URLs
- **Special yt-dlp options for Twitter** — format `best[ext=mp4]/best`, `embed-metadata`, `throttled-rate`
- **Entrypoint Twitter detection** — Twitter/X URLs recognized as download arguments
- **README Twitter guide** — comprehensive guide on cookies and downloading from Twitter/X

## v1.1.0 (2026-06-27)
### Added
- **Impersonation** — `curl_cffi` support for sites with strict protection
- **Progress bar** — displayed directly in the terminal during downloads

### Fixed
- **Cookies fix** — skip chown on `cookies.txt` to prevent read-only errors
- **Cookies path** — moved to `data/config/cookies.txt` (same folder as other config files)
- **Stray code** — removed leftover "New path for video" prompt

## v1.0.0 (2026-06-27)
### Added
- **Initial release** — YouTube Downloader fully automatic
- Docker Alpine + yt-dlp + ffmpeg
- Auto UID/GID — no more permission issues
- Watch mode — queue URLs are automatically downloaded
- Audio auto-detect (SoundCloud, Bandcamp, Spotify → MP3)
- Automatic logging & history
- Configuration via `settings.conf`
