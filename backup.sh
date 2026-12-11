#!/usr/bin/env bash
# Back up ha_server_data, with consistent snapshots of InfluxDB and the
# Home Assistant database, then push the archives to Google Drive.
#
# Run as root, because some data folders (e.g. Grafana's) are root-owned:
#   sudo ./backup.sh
set -euo pipefail
# cron's PATH has no /snap/bin, where snap-installed docker lives.
export PATH="/snap/bin:$PATH"

cd "$(dirname "$(readlink -f "$0")")"

set -a
# shellcheck source=/dev/null
source .env
set +a

: "${CLUSTER_NAME:?CLUSTER_NAME is not set in .env}"
: "${INFLUXDB_ADMIN_TOKEN:?INFLUXDB_ADMIN_TOKEN is not set in .env}"
KEEP_DAYS="${BACKUP_KEEP_DAYS:-3}"
GDRIVE_DEST="${BACKUP_GDRIVE_DEST:-Backups/iot_server}"

STAMP="$(date '+%F_%H-%M')"
BACKUP_DIR="$PWD/backups"
ARCHIVE="$BACKUP_DIR/iot-server-home.backup-$STAMP.tar.gz"

# Snapshots are written through the containers' bind mounts and moved with
# plain mv, not docker cp into /tmp: snap-installed docker has its own
# private /tmp, so files it writes there never reach the host's /tmp.
WORK="$BACKUP_DIR/.staging"
INFLUX_SNAP=ha_server_data/influx/data/.backup-snapshot
HA_SNAP=ha_server_data/homeassistant/.backup-home-assistant_v2.db
cleanup() { rm -rf "$WORK" "$INFLUX_SNAP" "$HA_SNAP"; }
trap cleanup EXIT
cleanup
mkdir -p "$WORK"

# 1. InfluxDB: online backup with the CLI inside the container.
#    The token goes in through the environment, not the command line.
export INFLUX_TOKEN="$INFLUXDB_ADMIN_TOKEN"
docker exec -e INFLUX_TOKEN "${CLUSTER_NAME}_influxdb" \
    influx backup /var/lib/influxdb2/.backup-snapshot >/dev/null
mv "$INFLUX_SNAP" "$WORK/influx-backup"
extra=(influx-backup)

# 2. Home Assistant: copy the live SQLite database with SQLite's backup API,
#    so the copy is consistent even while Home Assistant writes to it.
HA_DATA=ha_server_data/homeassistant
if [ -f "$HA_DATA/home-assistant_v2.db" ]; then
    docker exec "${CLUSTER_NAME}_home-assistant" python3 -c '
import sqlite3
src = sqlite3.connect("/config/home-assistant_v2.db")
dst = sqlite3.connect("/config/.backup-home-assistant_v2.db")
src.backup(dst)
dst.close()
src.close()
'
    mv "$HA_DATA/.backup-home-assistant_v2.db" "$WORK/home-assistant_v2.db"
    extra+=(home-assistant_v2.db)
fi

# 3. One archive: the data folders without the live database files,
#    plus the consistent snapshots from steps 1 and 2. tar exits 1 when a
#    live file (e.g. a log) changes while it is read; the archive is still
#    usable, so only exit codes above 1 are errors.
rc=0
tar -czf "$ARCHIVE" \
    --exclude='ha_server_data/influx/data' \
    --exclude='ha_server_data/homeassistant/home-assistant_v2.db*' \
    --exclude="$HA_SNAP" \
    ha_server_data \
    -C "$WORK" "${extra[@]}" || rc=$?
if [ "$rc" -gt 1 ]; then
    echo "tar failed with exit code $rc" >&2
    exit "$rc"
fi
echo "Created $ARCHIVE"

# 4. Push to Google Drive.
gdrive push -quiet -destination "$GDRIVE_DEST" "$BACKUP_DIR"/*

# 5. Delete local archives older than KEEP_DAYS days.
find "$BACKUP_DIR" -maxdepth 1 -type f -name '*.tar.gz' -mtime +"$KEEP_DAYS" -delete
