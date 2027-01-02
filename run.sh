#!/usr/bin/env bash
# Create the data folders, seed example configs on first run, and start the stack.
# Run as root or as a member of the docker group: sudo ./run.sh
set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")"

if [ ! -f .env ]; then
    echo "Missing .env: copy .env.example to .env and fill it in." >&2
    exit 1
fi

if [ ! -f go-matter-server.env ]; then
    echo "Missing go-matter-server.env: copy go-matter-server.env.example and fill it in." >&2
    exit 1
fi

mkdir -p ha_server_data/mosquitto/{config,data,log} \
         ha_server_data/zigbee2mqtt_data \
         ha_server_data/nodered_data \
         ha_server_data/influx/{config,data} \
         ha_server_data/homeassistant \
         ha_server_data/go-matter-server \
         ha_server_data/otbr

# Holds the Thread network key.
chmod 700 ha_server_data/otbr

# The matter-server container runs as uid 1000 and must own its data.
if [ "$(id -u)" -eq 0 ]; then
    chown -R 1000:1000 ha_server_data/go-matter-server
fi

# The real zigbee2mqtt config is not tracked in git. Seed it from the example
# on first run only; an existing config is never touched.
z2m_config=ha_server_data/zigbee2mqtt_data/configuration.yaml
if [ ! -f "$z2m_config" ]; then
    cp ha_server_data/zigbee2mqtt_data/configuration.example.yaml "$z2m_config"
    echo "Created $z2m_config from the example: set the mqtt user and password in it."
fi

docker compose up -d
