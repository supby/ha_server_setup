#!/usr/bin/env bash
# Back up ha_server_data, with consistent snapshots of InfluxDB and the
# Home Assistant database, then push the archives to Google Drive.
#
# Run as root, because some data folders (e.g. Grafana's) are root-owned:
#   sudo ./backup.sh
set -euo pipefail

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
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$BACKUP_DIR"

# 1. InfluxDB: online backup with the CLI inside the container.
#    The token goes in through the environment, not the command line.
INFLUX_CONTAINER="${CLUSTER_NAME}_influxdb"
export INFLUX_TOKEN="$INFLUXDB_ADMIN_TOKEN"
docker exec -e INFLUX_TOKEN "$INFLUX_CONTAINER" \
    sh -c 'rm -rf /tmp/influx-backup && influx backup /tmp/influx-backup'
docker cp "$INFLUX_CONTAINER:/tmp/influx-backup" "$WORK/influx-backup"
docker exec "$INFLUX_CONTAINER" rm -rf /tmp/influx-backup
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
#    plus the consistent snapshots from steps 1 and 2.
tar -czf "$ARCHIVE" \
    --exclude='ha_server_data/influx/data' \
    --exclude='ha_server_data/homeassistant/home-assistant_v2.db*' \
    --exclude='ha_server_data/homeassistant/.backup-home-assistant_v2.db' \
    ha_server_data \
    -C "$WORK" "${extra[@]}"
echo "Created $ARCHIVE"

# 4. Push to Google Drive.
gdrive push -quiet -destination "$GDRIVE_DEST" "$BACKUP_DIR"/*

# 5. Delete local archives older than KEEP_DAYS days.
find "$BACKUP_DIR" -type f -name '*.tar.gz' -mtime +"$KEEP_DAYS" -delete
