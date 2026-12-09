---
name: immich-setup-backup
description: Provision Immich on the UnderCroft Mac with an external library, expose it via a Cloudflare Tunnel, and set up a daily iCloud-synced restoration-kit backup. Use when the user asks to install Immich, set up photo hosting, configure the immich.undercroftvault.com tunnel, or create/refresh the Immich backup. Do not use for one-off file copies or unrelated backup tasks.
---

# Immich setup + daily backup

This is the UnderCroft-standard way to run Immich on the Mac, make it
publicly reachable, and keep a restorable copy in iCloud. Reuse it for a
fresh install, a second library, or re-running the backup after changes.

## 1. Prerequisites

- Homebrew is installed.
- The SSD `KierenSSD` is mounted at `/Volumes/KierenSSD`.
- Photos live in `/Volumes/KierenSSD/ImmichLibrary` (read-only external
  library; folders only change when the user moves reviewed folders in).
- `cloudflared` and Docker Desktop are installed:
  `brew install cloudflared docker --cask` (run Docker, accept terms).

## 2. Docker / Immich install

Create `~/immich-app/docker-compose.yml` (use the official Immich compose
template) and `~/immich-app/.env`. In `.env` set:

```
UPLOAD_LOCATION=/Users/kierenpound/immich-app/library
DB_DATA_LOCATION=/Users/kierenpound/immich-app/postgres
TZ=Europe/London
IMMICH_VERSION=release
DB_PASSWORD=<random>
DB_USERNAME=postgres
DB_DATABASE_NAME=immich
```

Mount the external library read-only in the `immich-server` service:

```yaml
    volumes:
      - ${UPLOAD_LOCATION}:/usr/src/app/upload
      - /etc/localtime:/etc/localtime:ro
      - /Volumes/KierenSSD/ImmichLibrary:/Volumes/KierenSSD/ImmichLibrary:ro
```

Then:

```bash
cd ~/immich-app && docker compose up -d
```

Open `http://localhost:2283`, create the admin account. In
**Administration → External Libraries → Create**, add import path
`/Volumes/KierenSSD/ImmichLibrary`, owner = admin, then **Scan**. Periodic
scanning can stay on (midnight). The main **Photos** view is a flat
timeline; browse folders via the **Explorer / Folders** view (open any
photo, click ⓘ, then the folder name).

## 3. Cloudflare Tunnel (public URL)

```bash
cloudflared tunnel login          # browser: pick undercroftvault.com
cloudflared tunnel create immich
```

Write `~/.cloudflared/config.yml`:

```yaml
tunnel: <TUNNEL-UUID>
credentials-file: /Users/kierenpound/.cloudflared/<TUNNEL-UUID>.json
ingress:
  - hostname: immich.undercroftvault.com
    service: http://localhost:2283
  - service: http_status:404
```

Then:

```bash
cloudflared tunnel route dns immich immich.undercroftvault.com
```

Do **not** use `brew services start cloudflared` — its plist drops the
arguments. Instead load the custom plist from `assets/`:

```bash
cp assets/com.undercroft.immich-tunnel.plist ~/Library/LaunchAgents/
launchctl load -w ~/Library/LaunchAgents/com.undercroft.immich-tunnel.plist
```

Verify: `curl -sI https://immich.undercroftvault.com` returns 200.

## 4. Daily restoration-kit backup

The kit goes to `~/Documents/Immich/` (iCloud-synced). It contains the
compose file, `.env`, a `pg_dumpall`, a compressed copy of the photos
Immich can see, the cloudflared config, and `restore.txt`.

Copy `assets/backup-immich.command` to
`~/Documents/ImmichBackup/backup-immich.command` and run it once:

```bash
zsh ~/Documents/ImmichBackup/backup-immich.command
```

The script:
- Always refreshes compose, `.env`, DB dump, cloudflared tarball, restore.txt.
- Rebuilds `photos.tar.gz` **only when the SSD folder changed** (size + file
  count marker in `~/.photos-marker`) — avoids nightly recompression/upload.
- Warns when `photos.tar.gz` exceeds 15 GB (internal drive has ~36 GB free);
  beyond ~25 GB move only `photos.tar.gz` to the external drive.
- Skips gracefully if Immich isn't running or the SSD isn't mounted.

Schedule it daily at 13:00 via launchd (not cron — launchd catches up after
sleep). Avoid an overnight-only slot: if the Mac is shut down (not merely
asleep) at that hour, launchd silently skips the run.

```bash
cp assets/com.undercroft.immich-backup.plist ~/Library/LaunchAgents/
launchctl load -w ~/Library/LaunchAgents/com.undercroft.immich-backup.plist
```

Check: `launchctl list | grep immich`. Logs in `~/Documents/Immich/backup.log`.

## 5. Restore (from `~/Documents/Immich`)

`restore.txt` inside the kit has the exact steps. Briefly: install Docker +
cloudflared, copy `docker-compose.yml`/`.env` to `~/immich-app`, `docker
compose up -d`, restore the DB with `docker exec -i immich_postgres psql -U
postgres < immich-db.sql`, extract `photos.tar.gz` to `/Volumes/KierenSSD`,
re-add the external library and scan, restore `cloudflared.tar.gz` and the
tunnel plist.

## Operational notes

- Immich's "Storage space" widget reports the internal drive where
  `UPLOAD_LOCATION` lives, not the photo library. Photos stay on the SSD.
- The Mac must be awake and Docker running for Immich to be reachable.
- The external library is read-only; deletes/renames need a manual scan +
  "Remove Offline Files".
