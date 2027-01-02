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
| `matter-server` | [go-matter-server](https://github.com/supby/go-matter-server): Matter devices for Home Assistant and MQTT, on the internal network and the LAN (macvlan) | 5580 (internal network only) |
| `otbr` | [OpenThread Border Router](https://openthread.io/guides/border-router): connects Thread devices to the LAN (macvlan), with a USB stick as its radio | 8081 (internal network only) |

## Prerequisites

1. Copy `.env.example` to `.env` and fill it in. `MDNS_REFLECTOR_IP`, `MATTER_SERVER_IP` and `OTBR_IP` must be three free LAN addresses outside your router's DHCP range.
2. Copy `go-matter-server.env.example` to `go-matter-server.env` and fill in the same MQTT login.
3. On first run, `run.sh` creates `ha_server_data/zigbee2mqtt_data/configuration.yaml` from `configuration.example.yaml`. Set the same MQTT user and password as in `.env`:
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

### Matter

In Home Assistant, add the Matter integration and enter `ws://matter-server:5580/ws` as the server URL.

`matter-server` is on two networks: Home Assistant reaches it over `internal`, and it reaches Matter over WiFi/Ethernet devices over `physical`. The devices must be on the same LAN/VLAN as the server, because Matter uses IPv6 link-local addresses.

The network keys and the device list are in `ha_server_data/go-matter-server`. **Without them, every device must be reset and paired again.** To move the server here from another computer, stop it there, and copy `authority.pem` and `devices.json` into that folder before `sudo ./run.sh`. Never run two servers with the same files.

Over MQTT, the devices are under `go-matter-server/`. To update the server, run `docker compose pull matter-server` and `sudo ./run.sh`.

The data of the previous server (matterjs-server) is still in `ha_server_data/matter-server`. It cannot be imported: devices that were paired there need a reset and new pairing.

Needs Docker Engine 28.1+ and Compose 2.36+ (for `interface_name`).

### Thread

`otbr` needs a second stick, separate from the Zigbee one, with OpenThread RCP firmware at 460800 baud without hardware flow control. Set its path as `THREAD_DEV` in `.env`. On first run, create the Thread network on a channel away from Zigbee and Wi-Fi (here 25, with Zigbee on 11):

```bash
docker exec <CLUSTER_NAME>_otbr ot-ctl scan energy 500   # after `ot-ctl ifconfig up`; closer to 0 is noisier
docker exec <CLUSTER_NAME>_otbr sh -c 'ot-ctl dataset init new >/dev/null && ot-ctl dataset channel 25 &&
    ot-ctl dataset networkname ha-thread && ot-ctl dataset commit active && ot-ctl ifconfig up && ot-ctl thread start'
```

Then add the OpenThread Border Router integration in Home Assistant with `http://otbr:8081`. The network, including its key, is in `ha_server_data/otbr`.

`otbr` announces an IPv6 prefix and the route to Thread on the LAN. A container on `physical` only takes that route with `net.ipv6.conf.IFNAME.accept_ra_rt_info_max_plen=64`, so `matter-server` will need this once it supports Thread devices.

### Dashboards

Dashboards live in InfluxDB's UI (port 8086). `influx/dashboards/default.json` is the sensors dashboard as an InfluxDB template. Load it into a fresh install with:

```bash
docker exec -i -e INFLUX_TOKEN=<admin token> <CLUSTER_NAME>_influxdb \
    sh -c 'cat > /tmp/d.json && influx apply --org <org> -f /tmp/d.json --force yes' \
    < influx/dashboards/default.json
```

## Backup

```bash
sudo ./backup.sh
```

Run it as root (e.g. from root's cron), because some data files are root-only. It creates `iot-server-home.backup-<date>.tar.gz` in a `backups` folder next to this repo folder (e.g. `/home/andre/backups`) and pushes it to Google Drive with `gdrive` (destination: `BACKUP_GDRIVE_DEST`). Local archives older than `BACKUP_KEEP_DAYS` days are deleted. The archive contains:

- this whole folder, including `.env`, `go-matter-server.env` and the Matter keys and device list, without the live InfluxDB data folder and Home Assistant database files
- `influx-backup/`: an online `influx backup`. Restore it with `influx restore`.
- `home-assistant_v2.db`: a consistent copy of the Home Assistant database. Restore it by stopping Home Assistant and copying it to `ha_server_data/homeassistant/`.

If a snapshot fails, the live files go into the archive instead and a warning is printed. To test without uploading: `sudo SKIP_UPLOAD=1 BACKUP_DIR=/some/dir ./backup.sh`.

## Security notes

Node-RED and the zigbee2mqtt frontend have no login by default and are reachable from the whole LAN. Set `adminAuth` in `ha_server_data/nodered_data/settings.js` and `frontend.auth_token` in the zigbee2mqtt config to protect them. `matter-server` has no login either, so its port 5580 only listens on the internal Docker network. The same goes for the API of `otbr`, which hands out the Thread network key.
