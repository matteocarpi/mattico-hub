# mattico-hub

A Docker Compose home server for a **MacBook Pro 15" (2015, Intel i7)** running **Debian (amd64)**, optionally with an external disk attached.

| Service | Purpose | URL |
|---|---|---|
| Jellyfin | Media server (movies, series, music) | `http://jellyfin.mattico-hub.local` |
| Seerr | Browse and request movies and series | `http://seerr.mattico-hub.local` |
| Sonarr / Radarr | Find, download and organise series / movies automatically | `http://sonarr.mattico-hub.local` / `http://radarr.mattico-hub.local` |
| Prowlarr | Searches your torrent sites for Sonarr and Radarr | `http://prowlarr.mattico-hub.local` |
| qBittorrent | Torrent client with a web UI | `http://qbittorrent.mattico-hub.local` |
| Immich | Photo and video backup (Google Photos replacement) | `http://immich.mattico-hub.local` |
| Pi-hole | Blocks ads and trackers for every device on the network (DNS) | `http://pihole.mattico-hub.local` |
| Home Assistant | Smart home hub, runs fully local (no cloud) | `http://homeassistant.mattico-hub.local` |
| Mosquitto | MQTT broker the smart home devices talk to | `<server-ip>:1883` |

The subdomains are served by Caddy (see `Caddyfile`) and announced on the LAN over mDNS, with `mattico-hub` replaced by the server's hostname. `http://<server-ip>:<port>` (8096, 5055, 8989, 7878, 9696, 8080, 2283, 8053, 8123) still works, e.g. for devices that can't resolve `.local` subdomains.

> **Hardware notes.**
> - **Jellyfin:** the GPU is passed to the container, so transcoding can use hardware acceleration (see [Using the services](#using-the-services)).
> - **Immich:** machine learning (face recognition, smart search) is enabled, 16 GB of RAM is plenty.
> - **Network:** Ethernet (Thunderbolt adapter) is more reliable than Wi-Fi for a server.

---

## Quick start

1. Install **Debian (amd64)** from a USB stick (hold <kbd>Option</kbd> at boot to pick it). In *Software selection* pick only **SSH server** and **standard system utilities**, no desktop.
2. Attach the external disk (if any) and SSH in: `ssh <user>@<hostname>.local`
3. Install git: `sudo apt update && sudo apt install -y git`
4. [Connect the server to GitHub](#connect-the-server-to-github-over-ssh) and clone the repo:
   ```bash
   git clone git@github.com:matteocarpi/mattico-hub.git ~/mattico-hub
   ```
5. Run the installer:
   ```bash
   cd ~/mattico-hub
   ./install.sh
   ```

At the end, the script prints the URLs and the login for every service.

### What `install.sh` does

- Updates the system and installs `curl`, `jq`, `openssl` and `mbpfan` (MacBook fan control).
- **Laptop:** keeps running with the lid closed, disables suspend, and blanks the built-in screen after 1 minute. Frees port 53 for Pi-hole if `systemd-resolved` is running.
- **Storage:** finds the external disk, shows its model and size, and formats it as ext4 **only after you type `ERASE`**. It then mounts it at `/mnt/storage` on every boot. Disks with anything mounted on them (like the system disk) are never offered.
  - With no external disk, everything is stored on the internal disk under `/mnt/storage`.
  - A disk already formatted by this script (label `storage`) is reused without erasing.
  - With several disks attached, the script asks which one to use. You can also pick one in advance with `STORAGE_DISK=/dev/sdb ./install.sh`.
- **Docker:** installs Docker and keeps its images and logs on the external disk. Docker waits for that disk to be mounted at boot, so containers never write to the internal disk by mistake.
- **Swap:** adds a 2 GB swap file if the system has less.
- **Subdomains:** announces `<app>.<hostname>.local` on the local network (mDNS, via Avahi) for every app.
- **Tailscale:** installs it and asks you to log in (open the printed link). Over Tailscale every app is reachable at `http://<app>.<hostname>.lan` (e.g. `http://seerr.<hostname>.lan`): a firewall on `tailscale0` lets through only SSH, Caddy (port 80), DNS and Orca (6768), so `ssh <user>@<tailscale-ip>` works from anywhere too.
- **Orca:** installs the [Orca](https://github.com/stablyai/orca) server in `/opt/orca-server` and runs it as the `orca` service on port 6768, reachable over Tailscale only. Orca on your laptop is then just the UI: projects, terminals and agents run on the server. To connect, run `/opt/orca-server/bin/orca-ide pair --address <tailscale-ip>` on the server, then paste the link in Orca on the laptop under *Settings → Remote Orca Servers → Add server* (Tailscale on). Install and log in to your agents (`claude`, `codex`...) on the server yourself.
- **Rex:** installs the [Rex](https://www.superlogical.com/rex/docs/installation) server for your user (`~/.local/bin/rex`, no sudo) and starts it at boot, also when nobody is logged in. The Rex app on your laptop connects to it over SSH (`rex hosts add <hostname> ssh://<user>@<hostname>`), so it also works over Tailscale. Re-running the script upgrades Rex; a running server keeps the old version until you run `systemctl --user restart rex.service`.
- **Shell:** installs zsh with [Oh My Zsh](https://ohmyz.sh) (default theme and plugins) and makes it your login shell, so it is also what Rex terminals use. `~/.local/bin` is added to the PATH in `~/.zshenv`, so `ssh <host> claude ...` finds your tools. An existing `~/.zshrc` is kept. Log out and back in to switch.
- **Settings:** creates `.env` with your user IDs, the `render` group ID, your timezone and random passwords.
- **Settings:** also generates API keys for Prowlarr, Sonarr and Radarr, and the MQTT password.
- **Folders:** creates the folders for media, downloads, Immich and app config.
- **Services:** downloads the images and starts all services. They restart automatically after every boot.
- **Jellyfin:** completes the setup wizard and creates the admin user plus the Movies, Shows, Music, Gliding and Downloads libraries (missing libraries are added on re-runs).
- **Immich:** creates the admin account.
- **qBittorrent:** sets your login, the download folders and the `movies` / `series` categories.
- **Sonarr / Radarr:** sets your login, the library folder and qBittorrent as the download client.
- **Prowlarr:** sets your login, connects it to Sonarr and Radarr, and adds FlareSolverr as a proxy.
- **Home Assistant:** creates your login, sets the time zone, finishes onboarding with analytics off, connects it to Mosquitto and lets it work behind Caddy. The internet-based integrations onboarding adds (Google Translate, Radio Browser) are removed.
- **Pi-hole:** blocks LG TV ads, tracking and firmware updates on top of its blocklist (the domains are listed at the top of `install.sh`).

If an automatic setup step fails, the script tells you so and you can finish it in the browser.

The script is safe to re-run: steps that are already done are skipped.

---

## Connect the server to GitHub over SSH

This lets the server `git clone` / `git pull` this repository without a password.

### 1. Generate a key on the server

```bash
ssh-keygen -t ed25519 -C "mattico-hub" -f ~/.ssh/github_ed25519 -N ""
cat ~/.ssh/github_ed25519.pub
```

### 2. Add the key to GitHub

Pick one:

- **Deploy key (recommended, read-only access to this repo only):**
  open https://github.com/matteocarpi/mattico-hub/settings/keys → *Add deploy key* → paste the public key. Leave *Allow write access* unchecked.
- **Account key (access to all your repos):**
  GitHub → *Settings* → *SSH and GPG keys* → *New SSH key* → paste the public key.

### 3. Tell SSH to use the key

```bash
cat >> ~/.ssh/config <<'EOF'
Host github.com
  HostName github.com
  User git
  IdentityFile ~/.ssh/github_ed25519
  IdentitiesOnly yes
EOF
chmod 600 ~/.ssh/config
ssh -T git@github.com   # answer "yes"; expect "Hi matteocarpi...! You've successfully authenticated"
```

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
- **Tailscale: reach the apps from anywhere.** In the [admin console](https://login.tailscale.com/admin):
  1. *DNS → Nameservers → Add nameserver → Custom*: enter the server's Tailscale IP (`TAILSCALE_IP` in `.env`), turn on *Restrict to domain* and enter `seerr.<hostname>.lan`. Repeat for each app: `jellyfin`, `immich`, `qbittorrent`, `sonarr`, `radarr`, `prowlarr`, `pihole`, `homeassistant` (one entry per name, not the whole `<hostname>.lan`, so your router's own `.lan` names keep working at home).
  2. *Machines*: on the server, *⋯ → Disable key expiry*.
  3. Install the Tailscale app on your phone/laptop and log in with the same account. With it on, `http://<app>.<hostname>.lan` works from any network.
- **Radarr / Sonarr (optional):** *Settings → Profiles* to prefer e.g. 1080p over 4K and save disk space.

### Per service

- **qBittorrent (`:8080`):** manual downloads go to `downloads/complete` and show up in Jellyfin's *Downloads* library. Torrent files dropped into `downloads/watch` are added automatically. Downloads started by Sonarr / Radarr go to `downloads/series` / `downloads/movies` instead.
- **Jellyfin (`:8096`):** media lives in `/mnt/storage/data/media/{movies,series,music}`. The *Gliding* library (Home Videos type) shows `/mnt/storage/data/media/gliding` folder by folder. To enable hardware transcoding: *Dashboard → Playback → Transcoding → Hardware acceleration: Video Acceleration API (VAAPI)*, device `/dev/dri/renderD128`.
- **Pi-hole (`:8053`):** log in with `ADMIN_PASSWORD`. *Lists* manages blocklists, *Domains* lets you allow a site that broke. To check a device is using it, open the *Query Log*.
- **Home Assistant (`:8123`):** log in with `ADMIN_USER` / `ADMIN_PASSWORD`. Set your home location and country in *Settings → System → General*. Everything stays on the LAN: no Home Assistant Cloud, no analytics. Its config lives in `/mnt/storage/config/homeassistant`, and `install.sh` never overwrites your edits there.
- **Mosquitto (`:1883`):** login `MQTT_USER` / `MQTT_PASSWORD` from `.env`. Anonymous connections are refused. Home Assistant is already connected to it.
- **Immich (`:2283`):** install the Immich mobile app, set the server URL to `http://immich.mattico-hub.local` (or `http://<server-ip>:2283` if the phone can't resolve it), log in and enable backup.

Passwords live in `~/mattico-hub/.env`. This file is never committed.

### Adding an OpenBeken device

Plugs and switches flashed with [OpenBeken](https://github.com/openshwprojects/OpenBK7231T_App) connect to Home Assistant over MQTT.

1. Open the device's web UI → *Config → Configure MQTT*:
   - **Host:** the server's IP, e.g. `192.168.8.190`. Not the `.local` name: OpenBeken can't resolve mDNS.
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

**Tip:** give the server a static DHCP lease in your router so the URLs never change.

**If the external disk is unplugged at boot:** Docker will not start. This is on purpose, so nothing gets written to the internal disk. Plug the disk back in and run `sudo reboot`.

**Keep it plugged in:** leave the MacBook on its charger. If the battery is swollen or very old, consider removing it.
