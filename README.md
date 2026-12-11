# Home Automation server setup

`docker compose` setup for a home automation server:

| Service | What it does | Port |
|---|---|---|
| `home-assistant` | Home Assistant | 8123 |
| `mqtt` | Mosquitto MQTT broker (password auth) | 1884 |
| `zigbee2mqtt` | Zigbee coordinator bridge to MQTT | 8081 (frontend) |
| `node-red` | Automations | 1880 |
| `influxdb` | InfluxDB 2 for time series sensor data, with its own dashboards UI | 8086 |
| `mdns-reflector` | Avahi reflector: mDNS between the internal Docker network and the LAN (macvlan) | – |
| `cloudflare-ddns` | Optional, keeps a Cloudflare DNS record pointed at your public IP | – |

## Prerequisites

1. Copy `.env.example` to `.env` and fill it in. `MDNS_REFLECTOR_IP` must be a free LAN address outside your router's DHCP range.
2. On first run, `run.sh` creates `ha_server_data/zigbee2mqtt_data/configuration.yaml` from `configuration.example.yaml`. Set the same MQTT user and password as in `.env`:
   ```yaml
   mqtt:
     server: mqtt://mqtt:1884
     user: my_user
     password: my_password
   ```
   This file holds your real Zigbee network key and devices, so it is not tracked in git.

## Run

```bash
sudo ./run.sh
```

### Dashboards

Dashboards live in InfluxDB's UI (port 8086). `influx/dashboards/default.json` is the sensors dashboard as an InfluxDB template. Load it into a fresh install with:

```bash
docker exec -i -e INFLUX_TOKEN=<admin token> <CLUSTER_NAME>_influxdb \
    sh -c 'cat > /tmp/d.json && influx apply --org <org> -f /tmp/d.json --force yes' \
    < influx/dashboards/default.json
```

### Optional: Cloudflare dynamic DNS

Set `CF_API_KEY`, `CF_ZONE` (and `CF_SUBDOMAIN` if it's not the root record) in `.env`, uncomment `COMPOSE_PROFILES=ddns`, then run `./run.sh` again.

## Backup

```bash
sudo ./backup.sh
```

Run it as root (e.g. from root's cron), because some data files are root-only. It creates `iot-server-home.backup-<date>.tar.gz` in a `backups` folder next to this repo folder (e.g. `/home/andre/backups`) and pushes it to Google Drive with `gdrive` (destination: `BACKUP_GDRIVE_DEST`). Local archives older than `BACKUP_KEEP_DAYS` days are deleted. The archive contains:

- this whole folder, including `.env`, without the live InfluxDB data folder and Home Assistant database files
- `influx-backup/`: an online `influx backup`. Restore it with `influx restore`.
- `home-assistant_v2.db`: a consistent copy of the Home Assistant database. Restore it by stopping Home Assistant and copying it to `ha_server_data/homeassistant/`.

If a snapshot fails, the live files go into the archive instead and a warning is printed. To test without uploading: `sudo SKIP_UPLOAD=1 BACKUP_DIR=/some/dir ./backup.sh`.

## Security notes

Node-RED and the zigbee2mqtt frontend have no login by default and are reachable from the whole LAN. Set `adminAuth` in `ha_server_data/nodered_data/settings.js` and `frontend.auth_token` in the zigbee2mqtt config to protect them.
