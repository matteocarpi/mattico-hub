# mattico-hub

A Docker Compose home server for any **x86_64 machine running Debian**: a mini PC, an old laptop, a small tower. It was built on a 2015 MacBook Pro. An external disk is optional. One script, `install.sh`, sets up the system, starts every service and configures the apps, so they work together without clicking through wizards.

| Service | Purpose | URL |
|---|---|---|
| Jellyfin | Media server (movies, series, music) | `http://jellyfin.<hostname>.local` |
| Seerr | Browse and request movies and series | `http://seerr.<hostname>.local` |
| Sonarr / Radarr | Find, download and organise series / movies automatically | `http://sonarr.<hostname>.local` / `http://radarr.<hostname>.local` |
| Prowlarr | Searches your torrent sites for Sonarr and Radarr | `http://prowlarr.<hostname>.local` |
| qBittorrent | Torrent client with a web UI | `http://qbittorrent.<hostname>.local` |
| Immich | Photo and video backup (Google Photos replacement) | `http://immich.<hostname>.local` |
| Pi-hole | Blocks ads and trackers for every device on the network (DNS) | `http://pihole.<hostname>.local` |
| Home Assistant | Smart home hub, runs fully local (no cloud) | `http://homeassistant.<hostname>.local` |
| Mosquitto | MQTT broker the smart home devices talk to | `<server-ip>:1883` |

`<hostname>` is the server's hostname (`DOMAIN` in `.env`). The subdomains are served by Caddy (see `Caddyfile`) and announced on the LAN over mDNS. `http://<server-ip>:<port>` (8096, 5055, 8989, 7878, 9696, 8080, 2283, 8053, 8123) still works, e.g. for devices that can't resolve `.local` subdomains.

> **Hardware notes.**
> - **Jellyfin:** if the machine has a GPU (`/dev/dri`), it is passed to the container for hardware transcoding. Without one, Jellyfin transcodes on the CPU.
> - **Immich:** machine learning (face recognition, smart search) is enabled. Plan for 8 GB of RAM or more.
> - **Network:** Ethernet is more reliable than Wi-Fi for a server.

> **Legal.** Sonarr, Radarr, Prowlarr and qBittorrent are tools. What you download with them is your responsibility, and so is following the law where you live. The project ships no indexers and no content.

---

## Quick start

1. Install **Debian (amd64)** from a USB stick. In *Software selection* pick only **SSH server** and **standard system utilities**, no desktop.
2. Attach the external disk (if any) and SSH in: `ssh <user>@<hostname>.local`
3. Install git and clone the repo:
   ```bash
   sudo apt update && sudo apt install -y git
   git clone https://github.com/matteocarpi/mattico-hub.git ~/mattico-hub
   ```
4. *(Optional)* [Choose your settings](#configuration) before the first run.
5. Run the installer as your normal user (it asks for `sudo` when needed):
   ```bash
   cd ~/mattico-hub
   ./install.sh
   ```

At the end, the script prints the URLs and the login for every service.

### What `install.sh` does

Always:

- Updates the system and installs `curl`, `jq`, `openssl` and Avahi.
- **Storage:** finds the external disk, shows its model and size, and formats it as ext4 **only after you type `ERASE`**. It then mounts it at `STORAGE_DIR` (default `/mnt/storage`) on every boot. Disks with anything mounted on them (like the system disk) are never offered.
  - With no external disk, everything is stored on the internal disk under `STORAGE_DIR`.
  - A disk already formatted by this script (label `storage`) is reused without erasing.
  - With several disks attached, the script asks which one to use. You can also pick one in advance with `STORAGE_DISK=/dev/sdb ./install.sh`.
- **Docker:** installs Docker and keeps its images and logs on the external disk. Docker waits for that disk to be mounted at boot, so containers never write to the internal disk by mistake.
- **Swap:** adds a swap file (`SWAP_MB`, default 2 GB) if the system has less.
- **Pi-hole:** frees port 53 if `systemd-resolved` is using it.
- **Subdomains:** announces `<app>.<hostname>.local` on the local network (mDNS, via Avahi) for every app.
- **Settings:** creates `.env` with your user IDs, timezone, GPU group and random passwords and API keys.
- **Folders:** creates the folders for media, downloads, Immich and app config.
- **Services:** downloads the images and starts all services. They restart automatically after every boot.
- **Jellyfin:** completes the setup wizard and creates the admin user plus the Movies and Shows libraries (missing libraries are added on re-runs).
- **Immich:** creates the admin account.
- **qBittorrent:** sets your login, the download folders and the `movies` / `series` categories.
- **Sonarr / Radarr:** sets your login, the library folder and qBittorrent as the download client.
- **Prowlarr:** sets your login, connects it to Sonarr and Radarr, and adds FlareSolverr as a proxy.
- **Home Assistant:** creates your login, sets the time zone, finishes onboarding with analytics off, connects it to Mosquitto and lets it work behind Caddy. The internet-based integrations onboarding adds (Google Translate, Radio Browser) are removed.

Depending on your machine and settings:

- **Laptops** (detected automatically, or `LAPTOP_TWEAKS=true`): keeps running with the lid closed, disables suspend, and blanks the built-in screen after 1 minute.
- **Apple hardware:** installs `mbpfan` for fan control.
- **Tailscale** (`ENABLE_TAILSCALE`, on by default): installs it and asks you to log in (open the printed link). Over Tailscale every app is reachable at `http://<app>.<hostname>.lan`. A firewall on `tailscale0` lets through only SSH, Caddy (port 80) and DNS, so `ssh <user>@<tailscale-ip>` works from anywhere too.
- **No GPU:** Jellyfin runs without hardware transcoding.

Off by default, see [Optional features](#optional-features): Orca, Rex, zsh with Oh My Zsh, LG TV blocking in Pi-hole, extra Jellyfin libraries.

If an automatic setup step fails, the script tells you so and you can finish it in the browser.

The script is safe to re-run: steps that are already done are skipped.

---

## Configuration

All settings live in one file, `~/mattico-hub/.env`. It is created by `install.sh` from [`.env.example`](.env.example), which documents every variable. It is never committed (see `.gitignore`).

**You don't have to configure anything.** `./install.sh` on a fresh clone works. Blank values are generated: the user IDs, timezone, `<hostname>.local` domain, random passwords and API keys. Values that are already set are never overwritten, so you can re-run the script safely.

**To change settings before the first run**, create `.env` with only the lines you want to change, then run `./install.sh`. It adds the rest:

```bash
cd ~/mattico-hub
cat > .env <<'EOF'
STORAGE_DIR=/srv/hub
TZ=Europe/Rome
INSTALL_REX=true
EOF
./install.sh
```

(`cp .env.example .env` and editing it works too. Quote values that contain spaces.)

**To change settings later**, edit `.env` and run `./install.sh` again.

Back up `.env`: it holds your generated passwords and API keys. Keep a copy in a password manager.

| Variable | Default | What it does |
|---|---|---|
| `STORAGE_DIR` | `/mnt/storage` | Where the external disk is mounted and where everything is stored. `CONFIG_DIR`, `DATA_DIR`, `IMMICH_UPLOAD_DIR` and `IMMICH_DB_DIR` default to folders inside it |
| `SWAP_MB` | `2048` | Swap file size, only created if the system has less swap |
| `LAPTOP_TWEAKS` | `auto` | Lid, suspend and screen settings. `auto` = only on laptops |
| `DOMAIN` | `<hostname>.local` | LAN name of the apps |
| `ENABLE_TAILSCALE` | `true` | Remote access through Tailscale |
| `TAILSCALE_DOMAIN` | `<hostname>.lan` | Name of the apps over Tailscale |
| `ADMIN_USER` / `ADMIN_PASSWORD` / `ADMIN_EMAIL` | your username / random / `admin@<DOMAIN>` | One login for all apps (Pi-hole uses only the password) |
| `MQTT_USER` / `MQTT_PASSWORD` | `mqtt` / random | MQTT login |
| `JELLYFIN_UI_CULTURE`, `JELLYFIN_METADATA_COUNTRY`, `JELLYFIN_METADATA_LANGUAGE`, `HA_LANGUAGE` | `en-US`, `US`, `en`, `en` | Language of the Jellyfin wizard and Home Assistant |
| `IMMICH_VERSION` | `release` | Immich image tag. Pin it (e.g. `v2.0.0`) to update on your own schedule |
| `JELLYFIN_EXTRA_LIBRARIES`, `PIHOLE_BLOCK_LG_TV`, `INSTALL_ORCA`, `INSTALL_REX`, `SHELL_EXTRAS` | off | See [Optional features](#optional-features) |

`PUID`, `PGID`, `TZ`, `RENDER_GID`, `COMPOSE_FILE`, `TAILSCALE_IP`, `TAILSCALE_DNS_HOSTS`, the API keys and the database password are filled in by `install.sh`. You rarely need to change them.

### Optional features

Everything below is off by default. Turn a feature on by adding the line to `.env` and running `./install.sh` (again).

| Setting | What you get |
|---|---|
| `JELLYFIN_EXTRA_LIBRARIES=Gliding,Travel` | Extra Jellyfin *Home Videos* libraries. Each one shows the folder `$DATA_DIR/media/<lowercase name>` |
| `PIHOLE_BLOCK_LG_TV=true` | Pi-hole blocks LG webOS TV ads, tracking and firmware updates (domains are listed at the top of `install.sh`) |
| `INSTALL_ORCA=true` | The [Orca](https://github.com/stablyai/orca) server in `/opt/orca-server`, as the `orca` service on port 6768, reachable over Tailscale only (needs `ENABLE_TAILSCALE=true`). The Orca app on your laptop is then just the UI: projects, terminals and agents run on the server. To connect, run `/opt/orca-server/bin/orca-ide pair --address <tailscale-ip>` on the server and paste the link in Orca under *Settings → Remote Orca Servers → Add server* |
| `INSTALL_REX=true` | The [Rex](https://www.superlogical.com/rex/docs/installation) server for your user (`~/.local/bin/rex`, no sudo), started at boot. The Rex app connects over SSH: `rex hosts add <hostname> ssh://<user>@<hostname>`. Re-running the script upgrades Rex; a running server keeps the old version until `systemctl --user restart rex.service` |
| `SHELL_EXTRAS=true` | zsh with [Oh My Zsh](https://ohmyz.sh) as login shell (green-accented prompt theme), `~/.local/bin` on the PATH for SSH commands, and the GNOME keyring removed so tools like `gh` don't hang on a headless server. An existing `~/.zshrc` is kept. Log out and back in to switch |

---

## Security notes

mattico-hub is built for a **trusted home network**, not for the open internet. Read this before you run it.

- **Never expose it to the internet.** Don't port-forward anything from your router to the server, and don't put it in the router's DMZ. Reach it from outside through Tailscale (or another VPN) only.
- **Every app port is open to your whole LAN.** Docker publishes them on all network interfaces: 80 (Caddy), 8096 and 7359/udp (Jellyfin), 5055 (Seerr), 8989 (Sonarr), 7878 (Radarr), 9696 (Prowlarr), 8080 and 6881 (qBittorrent), 2283 (Immich), 8053 (Pi-hole), 8123 (Home Assistant), 1883 (Mosquitto) and 53 (Pi-hole DNS). Anyone on your Wi-Fi can reach the login pages. If you have a guest network, keep it isolated from the server.
- **No TLS on the LAN.** Everything is plain HTTP, so passwords cross your network unencrypted. Tailscale encrypts remote traffic.
- **The Tailscale firewall covers `tailscale0` only.** Over Tailscale only SSH (22), Caddy (80), DNS (53) and, with Orca, port 6768 get through. It does not filter your LAN.
- **Pi-hole answers DNS from any source** (`dns_listeningMode=ALL`, so the LAN can use it). If port 53 ever reaches the internet, it becomes an open resolver that others can abuse.
- **One password for everything.** `ADMIN_PASSWORD` logs you in to Jellyfin, qBittorrent, Sonarr, Radarr, Prowlarr, Immich, Home Assistant and Pi-hole. `.env` also holds the API keys and the MQTT and database passwords. `install.sh` sets it to mode 600. Never commit or share it, and keep your backup in a password manager. For stronger separation, change the passwords inside the apps after the install. Later runs of `install.sh` log in with the password from `.env`, so the automatic setup step of an app you changed prints a warning. Nothing breaks, that app just isn't reconfigured. Pi-hole is the exception: its password always comes from `ADMIN_PASSWORD`.
- **Mosquitto requires a login but isn't encrypted.** Use a strong `MQTT_PASSWORD` and keep port 1883 off the internet.
- **Orca and Rex give remote shell-level access** to the server's user. Turn them on only if you need them, and protect your Tailscale account with two-factor authentication and key expiry.
- **`install.sh` runs code from the internet as root or your user.** It runs `apt full-upgrade`, and downloads and executes the installers for Docker (`get.docker.com`) and Tailscale (`tailscale.com`), plus Oh My Zsh, Rex and the Orca release if you enable them. It formats a disk after you type `ERASE`. Read the script before you run it on a machine you care about.
- **Images follow `latest`/`stable`/`release` tags**, so `./install.sh` can pull breaking changes. Pin versions in `docker-compose.yml` (and `IMMICH_VERSION` in `.env`) if you want updates on your own schedule.

---

## Using the services

### How the pieces fit

1. You request a movie or series in **Seerr** (or add it directly in Radarr / Sonarr).
2. **Radarr** (movies) or **Sonarr** (series) asks **Prowlarr** to search your torrent sites and picks the best release.
3. **qBittorrent** downloads it. When it's done, Radarr / Sonarr renames it and hardlinks it into `media/movies` or `media/series` (no extra disk space used while it keeps seeding).
4. **Jellyfin** picks it up. Sonarr also grabs new episodes as they come out.

### One-time setup in the browser

- **Prowlarr (`:9696`): add torrent sites.** *Indexers → Add Indexer*, pick the sites you use, *Test*, *Save*. They sync to Sonarr and Radarr automatically. If a site is behind Cloudflare (the test fails with a Cloudflare error), add the `flaresolverr` tag to it.
- **Seerr (`:5055`): run the setup wizard.**
  1. Choose *Jellyfin*, URL `http://jellyfin:8096`, sign in with your Jellyfin admin.
  2. Sync libraries and enable *Movies* and *Shows*.
  3. Add a Radarr server: host `radarr`, port `7878`, API key `RADARR_API_KEY` from `.env`, root folder `/data/media/movies`, pick a quality profile, check *Default server*.
  4. Add a Sonarr server: host `sonarr`, port `8989`, API key `SONARR_API_KEY` from `.env`, root folder `/data/media/series`, pick a quality profile, check *Default server*.
- **Router: use Pi-hole as DNS.** In your router's DHCP/LAN settings, set the DNS server to the server's IP (and no second DNS server, or ads will slip through). Devices pick it up when they renew their lease (reconnect to Wi-Fi). A static DHCP lease for the server is required, see the tip below.
- **Tailscale (if enabled): reach the apps from anywhere.** In the [admin console](https://login.tailscale.com/admin):
  1. *DNS → Nameservers → Add nameserver → Custom*: enter the server's Tailscale IP (`TAILSCALE_IP` in `.env`), turn on *Restrict to domain* and enter `seerr.<hostname>.lan`. Repeat for each app: `jellyfin`, `immich`, `qbittorrent`, `sonarr`, `radarr`, `prowlarr`, `pihole`, `homeassistant` (one entry per name, not the whole `<hostname>.lan`, so your router's own `.lan` names keep working at home).
  2. *Machines*: on the server, *⋯ → Disable key expiry*.
  3. Install the Tailscale app on your phone/laptop and log in with the same account. With it on, `http://<app>.<hostname>.lan` works from any network.
- **Radarr / Sonarr (optional):** *Settings → Profiles* to prefer e.g. 1080p over 4K and save disk space.

### Per service

- **qBittorrent (`:8080`):** manual downloads go to `downloads/complete` and show up in Jellyfin's *Downloads* folder. Torrent files dropped into `downloads/watch` are added automatically. Downloads started by Sonarr / Radarr go to `downloads/series` / `downloads/movies` instead.
- **Jellyfin (`:8096`):** media lives in `$DATA_DIR/media/{movies,series,music}` (default `/mnt/storage/data/media/...`). To enable hardware transcoding (needs a GPU): *Dashboard → Playback → Transcoding → Hardware acceleration: Video Acceleration API (VAAPI)*, device `/dev/dri/renderD128`.
- **Pi-hole (`:8053`):** log in with `ADMIN_PASSWORD`. *Lists* manages blocklists, *Domains* lets you allow a site that broke. To check a device is using it, open the *Query Log*.
- **Home Assistant (`:8123`):** log in with `ADMIN_USER` / `ADMIN_PASSWORD`. Set your home location and country in *Settings → System → General*. Everything stays on the LAN: no Home Assistant Cloud, no analytics. Its config lives in `$CONFIG_DIR/homeassistant`, and `install.sh` never overwrites your edits there.
- **Mosquitto (`:1883`):** login `MQTT_USER` / `MQTT_PASSWORD` from `.env`. Anonymous connections are refused. Home Assistant is already connected to it.
- **Immich (`:2283`):** install the Immich mobile app, set the server URL to `http://immich.<hostname>.local` (or `http://<server-ip>:2283` if the phone can't resolve it), log in and enable backup.

Passwords live in `~/mattico-hub/.env`. This file is never committed.

### Adding an OpenBeken device

Plugs and switches flashed with [OpenBeken](https://github.com/openshwprojects/OpenBK7231T_App) connect to Home Assistant over MQTT.

1. Open the device's web UI → *Config → Configure MQTT*:
   - **Host:** the server's IP, e.g. `192.168.1.50`. Not the `.local` name: OpenBeken can't resolve mDNS.
   - **Port:** `1883`
   - **Client / Topic:** a short unique name, e.g. `plug-desk`
   - **User / Password:** `MQTT_USER` / `MQTT_PASSWORD` from `.env`
2. *Submit*, and wait for the device to restart and show *MQTT State: connected*.
3. *Config → Home Assistant Configuration → Start Home Assistant Discovery*. The device and its switch appear in Home Assistant under *Settings → Devices*.

Give the device a static DHCP lease in your router so its address never changes.

---

## Updating

When the code changes on GitHub:

```bash
cd ~/mattico-hub
git pull
./install.sh
docker image prune -f
```

> Read the Immich release notes before updating. Some releases include breaking changes to the compose file or the database image.

---

## Useful commands

```bash
docker compose ps
docker compose logs -f <service>   # e.g. immich-server, jellyfin, qbittorrent, sonarr, pihole
docker compose restart <service>
docker compose down                # stop everything (it starts again on next boot)
docker stats                       # live CPU/RAM usage
```

`docker compose` finds the right compose files through `COMPOSE_FILE` in `.env`, so run it from the repo folder.

**Tip:** give the server a static DHCP lease in your router so the URLs never change.

**If the external disk is unplugged at boot:** Docker will not start. This is on purpose, so nothing gets written to the internal disk. Plug the disk back in and run `sudo reboot`.

**On a laptop:** leave it on its charger. If the battery is swollen or very old, consider removing it.

---

## License

[MIT](LICENSE)
