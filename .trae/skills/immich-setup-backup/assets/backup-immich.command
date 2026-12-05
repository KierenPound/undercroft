#!/bin/zsh
# Immich restoration-kit backup.
#
# Writes a self-contained folder to ~/Documents/Immich that, together with the
# weekly manual backup of the Mac + SSD to the external drive, is enough to
# recreate Immich on a new machine:
#
#   docker-compose.yml   the compose file from ~/immich-app
#   .env                 secrets / paths / DB password
#   immich-db.sql        pg_dumpall of the Immich database (albums, users, faces…)
#   photos.tar.gz        compressed copy of every photo Immich can see (the
#                        external library on the SSD)
#   restore.txt          short restore instructions
#
# The output folder (~/Documents/Immich) is synced to iCloud automatically, so
# the irreplaceable bits also live off-site.
#
# Run by hand:  zsh ~/Documents/ImmichBackup/backup-immich.command
# Or scheduled via launchd (com.undercroft.immich-backup, daily 02:00).
set -euo pipefail

# --- Settings -------------------------------------------------------------
APP="${IMMICH_APP:-$HOME/immich-app}"
CONTAINER="${IMMICH_DB_CONTAINER:-immich_postgres}"
PHOTOS_SRC="${IMMICH_PHOTOS:-/Volumes/KierenSSD/ImmichLibrary}"
DEST="${IMMICH_DEST:-$HOME/Documents/Immich}"
LOG="$DEST/backup.log"
# --------------------------------------------------------------------------

mkdir -p "$DEST"
exec > >(tee -a "$LOG") 2>&1
echo "===== backup-immich $(date '+%Y-%m-%d %H:%M:%S') ====="

errs=0

# 1. Config files ----------------------------------------------------------
if [[ -f "$APP/docker-compose.yml" ]]; then
  cp "$APP/docker-compose.yml" "$DEST/docker-compose.yml"
  echo "[ok] docker-compose.yml copied"
else
  echo "[warn] no docker-compose.yml in $APP"; errs=$((errs+1))
fi
if [[ -f "$APP/.env" ]]; then
  cp "$APP/.env" "$DEST/.env"
  echo "[ok] .env copied"
else
  echo "[warn] no .env in $APP"; errs=$((errs+1))
fi

# 2. Database dump ---------------------------------------------------------
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER"; then
  docker exec "$CONTAINER" pg_dumpall --clean --if-exists --username=postgres \
    > "$DEST/immich-db.sql"
  echo "[ok] immich-db.sql dumped"
else
  echo "[warn] $CONTAINER not running — skipping DB dump"; errs=$((errs+1))
fi

# 3. Compressed copy of the photos Immich can see --------------------------
# The photo library grows as you move reviewed folders in, so we only rebuild
# the archive when the source folder actually changed (size + file-count
# marker). This avoids recompressing/re-uploading tens of GB every night.
MARKER="$DEST/.photos-marker"
if [[ -d "$PHOTOS_SRC" ]]; then
  NOW_MARKER=$(du -sk "$PHOTOS_SRC" 2>/dev/null | cut -f1)$'\t'$(find "$PHOTOS_SRC" -type f 2>/dev/null | wc -l | tr -d ' ')
  PREV_MARKER=$(cat "$MARKER" 2>/dev/null || echo "")
  if [[ "$NOW_MARKER" == "$PREV_MARKER" && -f "$DEST/photos.tar.gz" ]]; then
    echo "[skip] photos.tar.gz unchanged since last backup"
  else
    tar -czf "$DEST/photos.tar.gz" -C "$(dirname "$PHOTOS_SRC")" "$(basename "$PHOTOS_SRC")"
    echo "$NOW_MARKER" > "$MARKER"
    PHOTOS_SIZE_KB=$(du -sk "$DEST/photos.tar.gz" | cut -f1)
    PHOTOS_SIZE_HUMAN=$(du -h "$DEST/photos.tar.gz" | cut -f1)
    echo "[ok] photos.tar.gz rebuilt ($PHOTOS_SIZE_HUMAN)"
    if (( PHOTOS_SIZE_KB > 15 * 1024 * 1024 )); then
      echo "[warn] photos.tar.gz is $PHOTOS_SIZE_HUMAN — the Mac internal drive has"
      echo "       ~36 GB free. If this keeps growing, move photos.tar.gz to the"
      echo "       external drive and keep only the small bits in ~/Documents/Immich."
    fi
  fi
else
  echo "[warn] $PHOTOS_SRC not mounted — skipping photos"; errs=$((errs+1))
fi

# 4. Cloudflared tunnel config (remote access) -----------------------------
CF_DIR="$HOME/.cloudflared"
if [[ -d "$CF_DIR" ]]; then
  tar -czf "$DEST/cloudflared.tar.gz" -C "$HOME" .cloudflared
  echo "[ok] cloudflared.tar.gz created"
else
  echo "[warn] no ~/.cloudflared — skipping"; errs=$((errs+1))
fi

# 5. Restore instructions --------------------------------------------------
cat > "$DEST/restore.txt" <<'EOF'
HOW TO RESTORE IMMICH ON A NEW MACHINE
=====================================
1. Install Docker Desktop and `cloudflared` (brew install --cask docker cloudflared).
2. Copy this entire folder (~/Documents/Immich) to the new machine.
3. mkdir ~/immich-app && cp docker-compose.yml .env ~/immich-app/
   - Edit .env so UPLOAD_LOCATION and DB_DATA_LOCATION point to real folders.
4. cd ~/immich-app && docker compose up -d
5. Restore the database:
     docker exec -i immich_postgres psql -U postgres < immich-db.sql
6. Restore the photos:
     mkdir -p /Volumes/KierenSSD
     tar -xzf photos.tar.gz -C /Volumes/KierenSSD
   (or wherever the external-library import path points in Immich's settings.)
7. Re-add the external library in Immich (Administration > External Libraries)
   pointing at /Volumes/KierenSSD/ImmichLibrary, then Scan.
8. Restore cloudflared:
     tar -xzf cloudflared.tar.gz -C ~
     cloudflared tunnel login   (re-authorise if needed)
     launchctl load -w ~/Library/LaunchAgents/com.undercroft.immich-tunnel.plist
   Recreate the launchd plist if it isn't present (com.undercroft.immich-tunnel).
EOF

echo "[done] restoration kit in $DEST (errors=$errs)"
