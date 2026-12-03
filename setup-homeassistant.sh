#!/usr/bin/env bash
# Home Assistant + Zigbee + Caddy + Tailscale on Raspberry Pi OS (64-bit)
# Installs everything into /homeassistant and renews the TLS certificate monthly.
#
# Usage:
#   scp setup-homeassistant.sh user@pi:~
#   ssh user@pi
#   chmod +x setup-homeassistant.sh
#   ./setup-homeassistant.sh
#
# Optional: for a fully unattended Tailscale login, generate an auth key at
# https://login.tailscale.com/admin/settings/keys and run:
#   TS_AUTHKEY=tskey-auth-xxxx ./setup-homeassistant.sh
#
# Prerequisites in the Tailscale admin (one-time): enable MagicDNS and
# HTTPS Certificates at https://login.tailscale.com/admin/dns

set -euo pipefail

INSTALL_DIR="/homeassistant"
TS_AUTHKEY="${TS_AUTHKEY:-}"

log() { echo -e "\n==> $*"; }

# ---------------------------------------------------------------------------
# 1. Docker (Debian repo, pinned to bookworm, arm64)
# ---------------------------------------------------------------------------
if command -v docker >/dev/null 2>&1 && sudo docker compose version >/dev/null 2>&1; then
  log "Docker and Compose already installed, skipping"
else
  log "Installing Docker"
  sudo apt-get update
  sudo apt-get install -y ca-certificates curl gnupg

  # Clean up stale repo/keyring files from previous attempts
  sudo rm -f /etc/apt/sources.list.d/docker.list
  sudo rm -f /usr/share/keyrings/docker-archive-keyring.gpg
  sudo rm -f /etc/apt/keyrings/docker.gpg

  sudo install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg | \
    sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  sudo chmod a+r /etc/apt/keyrings/docker.gpg

  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian bookworm stable" | \
    sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

  sudo apt-get update
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin

  sudo usermod -aG docker "$USER"
  sudo systemctl enable --now docker
fi

# ---------------------------------------------------------------------------
# 2. Tailscale
# ---------------------------------------------------------------------------
if command -v tailscale >/dev/null 2>&1; then
  log "Tailscale already installed, skipping install"
else
  log "Installing Tailscale"
  curl -fsSL https://tailscale.com/install.sh | sh
fi

sudo systemctl enable --now tailscaled

if sudo tailscale status >/dev/null 2>&1; then
  log "Tailscale already logged in, skipping 'tailscale up'"
else
  log "Logging in to Tailscale"
  if [ -n "$TS_AUTHKEY" ]; then
    sudo tailscale up --authkey="$TS_AUTHKEY"
  else
    echo "Open the login URL below in your browser to authenticate this device."
    sudo tailscale up
  fi
fi

TS_HOSTNAME="$(sudo tailscale status --json | python3 -c "import sys,json; print(json.load(sys.stdin)['Self']['DNSName'].rstrip('.'))")"
if [ -z "$TS_HOSTNAME" ]; then
  echo "ERROR: could not determine Tailscale hostname. Is MagicDNS enabled?" >&2
  exit 1
fi
log "Tailscale hostname: $TS_HOSTNAME"

# ---------------------------------------------------------------------------
# 3. Project folders and TLS certificate
# ---------------------------------------------------------------------------
log "Creating $INSTALL_DIR"
sudo mkdir -p "$INSTALL_DIR/config" "$INSTALL_DIR/caddy_data" "$INSTALL_DIR/caddy_config"
sudo chown -R "$USER":"$USER" "$INSTALL_DIR"
cd "$INSTALL_DIR"

log "Requesting Tailscale TLS certificate"
sudo tailscale cert \
  --cert-file "$INSTALL_DIR/config/cert.pem" \
  --key-file "$INSTALL_DIR/config/cert.key" \
  "$TS_HOSTNAME"
sudo chown "$USER":"$USER" "$INSTALL_DIR/config/cert.pem" "$INSTALL_DIR/config/cert.key"
chmod 644 "$INSTALL_DIR/config/cert.pem" "$INSTALL_DIR/config/cert.key"

# ---------------------------------------------------------------------------
# 4. Detect the Zigbee dongle
# ---------------------------------------------------------------------------
ZIGBEE_DEVICE="/dev/serial/by-id/usb-Itead_Sonoff_Zigbee_3.0_USB_Dongle_Plus_V2_721df9b1c215f0118807b339773d9da9-if00-port0"
if [ ! -e "$ZIGBEE_DEVICE" ]; then
  echo "Configured dongle path not found, trying auto-detect..."
  ZIGBEE_DEVICE=""
  if [ -d /dev/serial/by-id ]; then
    ZIGBEE_DEVICE="$(ls /dev/serial/by-id/* 2>/dev/null | head -n 1 || true)"
  fi
fi

if [ -n "$ZIGBEE_DEVICE" ]; then
  log "Zigbee dongle found: $ZIGBEE_DEVICE"
  DEVICES_BLOCK="    devices:
      - ${ZIGBEE_DEVICE}:/dev/ttyUSB0"
else
  log "WARNING: no Zigbee dongle found in /dev/serial/by-id, skipping device passthrough"
  DEVICES_BLOCK=""
fi

# ---------------------------------------------------------------------------
# 5. compose.yml
# ---------------------------------------------------------------------------
log "Writing compose.yml"
cat > "$INSTALL_DIR/compose.yml" <<EOF
services:
  homeassistant:
    container_name: homeassistant
    image: ghcr.io/home-assistant/home-assistant:stable
    volumes:
      - ./config:/config
      - /etc/localtime:/etc/localtime:ro
    restart: unless-stopped
    privileged: true
    network_mode: host
${DEVICES_BLOCK}

  caddy:
    container_name: caddy
    image: caddy:latest
    restart: unless-stopped
    network_mode: host
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile
      - ./caddy_data:/data
      - ./caddy_config:/config
      - ./config/cert.pem:/etc/caddy/cert.pem
      - ./config/cert.key:/etc/caddy/cert.key
EOF

# ---------------------------------------------------------------------------
# 6. Caddyfile
# ---------------------------------------------------------------------------
log "Writing Caddyfile"
cat > "$INSTALL_DIR/Caddyfile" <<EOF
${TS_HOSTNAME} {
    tls /etc/caddy/cert.pem /etc/caddy/cert.key
    reverse_proxy https://localhost:8123 {
        transport http {
            tls_insecure_skip_verify
        }
    }
}
EOF

# ---------------------------------------------------------------------------
# 7. Home Assistant configuration.yaml
# ---------------------------------------------------------------------------
CONFIG_FILE="$INSTALL_DIR/config/configuration.yaml"
if [ -f "$CONFIG_FILE" ]; then
  BACKUP="$CONFIG_FILE.bak.$(date +%s)"
  log "Existing configuration.yaml found, backing up to $BACKUP"
  cp "$CONFIG_FILE" "$BACKUP"
fi

log "Writing configuration.yaml"
cat > "$CONFIG_FILE" <<EOF
# Loads default set of integrations. Do not remove.
default_config:

http:
  ssl_certificate: /config/cert.pem
  ssl_key: /config/cert.key
  use_x_forwarded_for: true
  trusted_proxies:
    - 127.0.0.1
    - ::1

homeassistant:
  external_url: "https://${TS_HOSTNAME}"
  internal_url: "https://${TS_HOSTNAME}"
EOF

# ---------------------------------------------------------------------------
# 8. Certificate renewal (monthly, well inside the 90-day validity)
# ---------------------------------------------------------------------------
log "Writing certificate renewal script and monthly cron job"
cat > "$INSTALL_DIR/renew-cert.sh" <<EOF
#!/usr/bin/env bash
# Renews the Tailscale TLS certificate and restarts the containers to load it.
set -euo pipefail
tailscale cert \
  --cert-file $INSTALL_DIR/config/cert.pem \
  --key-file $INSTALL_DIR/config/cert.key \
  ${TS_HOSTNAME}
chmod 644 $INSTALL_DIR/config/cert.pem $INSTALL_DIR/config/cert.key
docker compose -f $INSTALL_DIR/compose.yml restart
EOF
chmod 755 "$INSTALL_DIR/renew-cert.sh"

# Runs as root so it can call tailscale and docker without a password prompt.
sudo tee /etc/cron.d/homeassistant-cert > /dev/null <<EOF
# Renew the Home Assistant TLS certificate on the 1st of each month at 04:00
0 4 1 * * root $INSTALL_DIR/renew-cert.sh >> /var/log/homeassistant-cert.log 2>&1
EOF
sudo chmod 644 /etc/cron.d/homeassistant-cert

# ---------------------------------------------------------------------------
# 9. Start everything
# ---------------------------------------------------------------------------
log "Starting containers"
sudo docker compose -f "$INSTALL_DIR/compose.yml" up -d

log "Container status"
sudo docker compose -f "$INSTALL_DIR/compose.yml" ps

cat <<EOF

============================================================
Done!

Home Assistant: https://${TS_HOSTNAME}
(Tailscale must be running on the device you browse from.)

Next steps:
  - Open the URL above and create your HA account
  - Settings > Devices & Services > Add Integration > ZHA
    Serial port: /dev/ttyUSB0 (radio type EZSP)

Useful commands (run in $INSTALL_DIR):
  sudo docker compose logs -f
  sudo docker compose restart
  sudo docker compose pull && sudo docker compose up -d

The certificate renews automatically on the 1st of each month
(cron file: /etc/cron.d/homeassistant-cert, log: /var/log/homeassistant-cert.log).
To renew it manually, run: sudo $INSTALL_DIR/renew-cert.sh
============================================================
EOF