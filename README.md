# pi-homeassistant-bootstrap

One-script setup for Home Assistant on a Raspberry Pi, with a Zigbee coordinator, HTTPS through Tailscale, and automatic certificate renewal.

The script installs Docker, Tailscale, Home Assistant, and Caddy, then configures them to work together. Home Assistant is reachable only over your Tailscale network, with a valid TLS certificate, and no ports are opened on your router.

## What it does

1. Installs Docker and the Compose plugin from Docker's Debian repository (pinned to bookworm, arm64).
2. Installs Tailscale, logs the device in, and reads the device's MagicDNS hostname.
3. Requests a TLS certificate for that hostname from Tailscale.
4. Detects a Zigbee USB dongle under `/dev/serial/by-id/` and passes it through to the Home Assistant container.
5. Writes `compose.yml` (Home Assistant + Caddy), a `Caddyfile`, and a minimal `configuration.yaml`.
6. Adds a cron job that renews the certificate on the 1st of each month at 04:00 and restarts the containers.
7. Starts the stack and prints the URL.

Everything lives in `/homeassistant`.

## Requirements

- Raspberry Pi running **Raspberry Pi OS (64-bit)**, with a user that has `sudo` access
- Internet access from the Pi
- A Tailscale account
- In the Tailscale admin console, one-time setup:
  - **MagicDNS** enabled: https://login.tailscale.com/admin/dns
  - **HTTPS Certificates** enabled: https://login.tailscale.com/admin/dns
- A Zigbee coordinator dongle (optional; the script runs without one, but ZHA won't work)
- Tailscale installed on any device you want to browse from

## Usage

From your computer:

```bash
scp setup-homeassistant.sh user@pi:~
ssh user@pi
chmod +x setup-homeassistant.sh
./setup-homeassistant.sh
```

The script will print a Tailscale login URL the first time. Open it in a browser to authenticate the Pi.

### Unattended Tailscale login

Generate an auth key at https://login.tailscale.com/admin/settings/keys, then run:

```bash
TS_AUTHKEY=tskey-auth-xxxxxxxx ./setup-homeassistant.sh
```

Don't commit auth keys to version control.

## After installation

1. Open the URL the script prints (`https://<your-pi>.<tailnet>.ts.net`). Tailscale must be running on the device you browse from.
2. Create your Home Assistant account.
3. Add the Zigbee integration: **Settings → Devices & Services → Add Integration → ZHA**.
   - Serial port: `/dev/ttyUSB0`
   - Radio type: `EZSP` (for the Sonoff Zigbee 3.0 USB Dongle Plus V2)

## Configuration

The script detects the Zigbee dongle automatically, but it first tries a hardcoded path:

```
/dev/serial/by-id/usb-Itead_Sonoff_Zigbee_3.0_USB_Dongle_Plus_V2_721df9b1c215f0118807b339773d9da9-if00-port0
```

If your dongle is different, change `ZIGBEE_DEVICE` near the top of section 4 of the script, or let auto-detection pick the first device in `/dev/serial/by-id/`.

The install directory is set by `INSTALL_DIR` (default `/homeassistant`).

## Important behavior

- **`configuration.yaml` is overwritten.** The script writes a minimal file with `default_config`, `http`, and `homeassistant` settings. If one already exists, it's backed up to `configuration.yaml.bak.<timestamp>` first, but you'll need to merge back any custom settings yourself.
- **`compose.yml` and `Caddyfile` are regenerated** on every run.
- **Re-running is mostly safe.** Docker and Tailscale are skipped if already installed and logged in. Config files are rewritten, and containers are brought up with `up -d`.
- **Containers run privileged with host networking.** This is needed for USB and mDNS access on a single-purpose Pi. Don't reuse this setup on a shared machine without reviewing it.
- **The certificate is only valid for the Tailscale hostname.** Access via a LAN IP will show a certificate warning.

## Certificate renewal

Tailscale certificates are valid for 90 days, so the script installs a monthly renewal job:

- **Schedule:** 04:00 on the 1st of each month, via `/etc/cron.d/homeassistant-cert`. The job runs as root, so it can call `tailscale` and `docker` without a password prompt.
- **Script:** `/homeassistant/renew-cert.sh`. It requests a new certificate for the Tailscale hostname, sets read permissions on the cert and key, and restarts the containers so Caddy loads the new certificate.
- **Logs:** `/var/log/homeassistant-cert.log`

The monthly renewal is well inside the 90-day validity, so a missed run won't expire the certificate right away. Renewal restarts the containers, so Home Assistant is briefly unavailable at 04:00 on the 1st.

To renew manually:

```bash
sudo /homeassistant/renew-cert.sh
```

## Useful commands

Run these from `/homeassistant`:

```bash
sudo docker compose logs -f              # follow logs
sudo docker compose restart              # restart the stack
sudo docker compose pull && sudo docker compose up -d   # update images
```

## Troubleshooting

- **"could not determine Tailscale hostname"**: MagicDNS isn't enabled in the Tailscale admin console.
- **Certificate request fails**: HTTPS Certificates aren't enabled in the Tailscale admin console.
- **"no Zigbee dongle found"**: Check the dongle with `ls -l /dev/serial/by-id/`. The script continues without device passthrough.
- **Browser shows a certificate or connection error**: Make sure Tailscale is running on the device you're browsing from, and that you're using the full `*.ts.net` hostname.

## License

<!-- Add a license here, e.g. MIT -->
