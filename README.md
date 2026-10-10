# mattico-hub

A Docker Compose home server for a **Raspberry Pi 3** running **Raspberry Pi OS Lite (64-bit)** with an SSD attached.

| Service | Purpose | URL |
|---|---|---|
| Jellyfin | Media server (movies, series, music) | `http://<pi-ip>:8096` |
| Transmission | Torrent client with a web UI | `http://<pi-ip>:9091` |
| Immich | Photo and video backup (Google Photos replacement) | `http://<pi-ip>:2283` |

> **Pi 3 limitations.** The Pi 3 has 1 GB of RAM, USB 2.0 and a slow CPU.
> - **Jellyfin:** make sure your clients play files directly (*Direct Play*). Transcoding video on a Pi 3 is too slow to be usable.
> - **Immich:** upstream asks for at least 4 GB of RAM. It runs here with **machine learning turned off** (no face recognition or smart search), plus 2 GB of swap. The first import of a large library will be slow.

---

## Quick start

1. Flash **Raspberry Pi OS Lite (64-bit)** with Raspberry Pi Imager. In the advanced settings, set the hostname, your user, the timezone and **enable SSH**.
2. Attach the SSD, boot the Pi and SSH in: `ssh <user>@<pi-hostname>.local`
3. Install git: `sudo apt update && sudo apt install -y git`
4. [Connect the Pi to GitHub](#connect-the-pi-to-github-over-ssh) and clone the repo:
   ```bash
   git clone git@github.com:matteocarpi/mattico-hub.git ~/mattico-hub
   ```
5. Run the installer:
   ```bash
   cd ~/mattico-hub
   ./install.sh
   ```

At the end, the script prints the URLs and the login for all three services.

### What `install.sh` does

- Updates the system and installs `curl`, `jq`, `openssl`.
- **Storage:** finds the SSD, shows its model and size, and formats it as ext4 **only after you type `ERASE`**. It then mounts the SSD at `/mnt/storage` on every boot.
  - A disk already formatted by this script (label `storage`) is reused without erasing.
  - With several disks attached, the script asks which one to use. You can also pick one in advance with `STORAGE_DISK=/dev/sdb ./install.sh`.
- **Docker:** installs Docker and keeps its images and logs on the SSD. Docker waits for the SSD to be mounted at boot, so containers never write to the SD card.
- **Swap:** adds a 2 GB swap file on the SSD.
- **Settings:** creates `.env` with your user IDs, your timezone and random passwords.
- **Folders:** creates the folders for media, downloads, Immich and app config.
- **Services:** downloads the images and starts all services. They restart automatically after every boot.
- **Jellyfin:** completes the setup wizard and creates the admin user plus the Movies, Shows, Music and Downloads libraries.
- **Immich:** creates the admin account and turns machine learning off.

If an automatic Jellyfin or Immich step fails, the script tells you so and you can finish it in the browser.

The script is safe to re-run: steps that are already done are skipped.

---

## Connect the Pi to GitHub over SSH

This lets the Pi `git clone` / `git pull` this repository without a password.

### 1. Generate a key on the Pi

```bash
ssh-keygen -t ed25519 -C "mattico-hub-pi" -f ~/.ssh/github_ed25519 -N ""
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

- **Transmission (`:9091`):** finished downloads go to `downloads/complete`. Torrent files dropped into `downloads/watch` are added automatically.
- **Jellyfin (`:8096`):** put media in `/mnt/storage/media/{movies,series,music}`. Completed torrents also appear in the *Downloads* library. Leave hardware acceleration off.
- **Immich (`:2283`):** install the Immich mobile app, set the server URL to `http://<pi-ip>:2283`, log in and enable backup.

Passwords live in `~/mattico-hub/.env`. This file is never committed.

To try Immich machine learning anyway (expect heavy swapping): `docker compose --profile ml up -d`, then turn it back on in *Administration → Settings → Machine Learning*.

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
docker compose logs -f <service>   # e.g. immich-server, jellyfin, transmission
docker compose restart <service>
docker compose down                # stop everything (it starts again on next boot)
docker stats                       # live CPU/RAM usage
```

**Tip:** give the Pi a static DHCP lease in your router so the URLs never change.

**If the SSD is unplugged at boot:** Docker will not start. This is on purpose, so nothing gets written to the SD card. Plug the SSD back in and run `sudo reboot`.
