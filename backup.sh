#!/bin/bash
# Archive this folder (including .env, go-matter-server.env and the Matter keys)
# and push it to Google Drive.
# InfluxDB and the Home Assistant database go in as consistent snapshots
# instead of their live files. If a snapshot fails, the live files are
# archived instead, so a backup is always made.
#
# Run as root (from root's cron or with sudo): some data files, such as
# the InfluxDB backup files, are root-only.
#
# Test without uploading:  SKIP_UPLOAD=1 BACKUP_DIR=/some/dir ./backup.sh
set -uo pipefail
# cron's PATH has no /snap/bin, where snap-installed docker lives.
export PATH=/snap/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

SETUP=$(dirname "$(readlink -f "$0")")
DATA=$SETUP/ha_server_data

set -a
. "$SETUP/.env"
set +a
export INFLUX_TOKEN=$INFLUXDB_ADMIN_TOKEN

# Archives go next to this folder by default, e.g. /home/andre/backups.
BACKUP_DIR=${BACKUP_DIR:-$(dirname "$SETUP")/backups}
KEEP_DAYS=${BACKUP_KEEP_DAYS:-3}
GDRIVE_DEST=${BACKUP_GDRIVE_DEST:-Backups/iot_server}
STAGING=$BACKUP_DIR/.staging
ARCHIVE=$BACKUP_DIR/iot-server-home.backup-$(date +%F).tar.gz

# Snapshots are written through the containers' bind mounts, not docker cp:
# snap docker has its own private /tmp.
INFLUX_SNAP=$DATA/influx/data/.backup-snapshot
HA_SNAP=$DATA/homeassistant/.backup-home-assistant_v2.db

cleanup() { rm -rf "$STAGING" "$INFLUX_SNAP" "$HA_SNAP"; }
trap cleanup EXIT
cleanup
mkdir -p "$STAGING"

excludes=(--exclude="$SETUP/backups" --exclude="$INFLUX_SNAP" --exclude="$HA_SNAP")
snapshots=()

# 1. InfluxDB: online backup with the CLI inside the container.
if docker exec -e INFLUX_TOKEN "${CLUSTER_NAME}_influxdb" \
        influx backup /var/lib/influxdb2/.backup-snapshot >/dev/null \
   && mv "$INFLUX_SNAP" "$STAGING/influx-backup"; then
    excludes+=(--exclude="$DATA/influx/data")
    snapshots+=(influx-backup)
else
    echo "WARNING: InfluxDB snapshot failed, archiving live files instead" >&2
fi

# 2. Home Assistant: consistent copy with SQLite's backup API.
if docker exec "${CLUSTER_NAME}_home-assistant" python3 -c '
import sqlite3
src = sqlite3.connect("/config/home-assistant_v2.db")
dst = sqlite3.connect("/config/.backup-home-assistant_v2.db")
src.backup(dst)
dst.close()
src.close()
' && mv "$HA_SNAP" "$STAGING/home-assistant_v2.db"; then
    excludes+=(--exclude="$DATA/homeassistant/home-assistant_v2.db"
               --exclude="$DATA/homeassistant/home-assistant_v2.db-wal"
               --exclude="$DATA/homeassistant/home-assistant_v2.db-shm")
    snapshots+=(home-assistant_v2.db)
else
    echo "WARNING: Home Assistant DB snapshot failed, archiving live files instead" >&2
fi

# 3. Archive. The snapshots sit at the top level of the archive, next to
#    the folder itself. tar exits 1 when a live file changes while it is
#    read (logs etc.); that still leaves a usable archive.
sources=("$SETUP")
# Without snapshots, tar would fail because of a -C that nothing follows.
[ "${#snapshots[@]}" -gt 0 ] && sources+=(-C "$STAGING" "${snapshots[@]}")
tar -czf "$ARCHIVE" "${excludes[@]}" "${sources[@]}"
rc=$?
if [ "$rc" -gt 1 ]; then
    echo "ERROR: tar failed with exit code $rc" >&2
    exit "$rc"
fi
echo "Created $ARCHIVE (snapshots: ${snapshots[*]:-none})"

[ -n "${SKIP_UPLOAD:-}" ] && exit 0

# 4. Push to Google Drive.
gdrive push -quiet -destination "$GDRIVE_DEST" "$BACKUP_DIR"/*

# 5. Delete local archives older than KEEP_DAYS days.
find "$BACKUP_DIR" -maxdepth 1 -type f -name "*.tar.gz" -mtime +"$KEEP_DAYS" -delete
