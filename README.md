# mattico-hub

A Docker Compose home server for a **Raspberry Pi 3** running **Raspberry Pi OS Lite (64-bit)**.

| Service | Purpose | URL |
|---|---|---|
| Jellyfin | Media server (movies, series, music) | `http://<pi-ip>:8096` |
| Transmission | Torrent client with a web UI | `http://<pi-ip>:9091` |
| Immich | Photo and video backup (Google Photos replacement) | `http://<pi-ip>:2283` |

> **Pi 3 limitations.** The Pi 3 has 1 GB of RAM, USB 2.0 and a slow CPU.
> - **Jellyfin:** make sure your clients play files directly (*Direct Play*). Transcoding video on a Pi 3 is too slow to be usable.
> - **Immich:** upstream asks for at least 4 GB of RAM. It runs here with **machine learning turned off** (no face recognition or smart search), plus swap. The first import of a large library will be slow.
> - Store data on an **external USB drive**, not on the SD card.

---

## 1. Prepare the Pi

Flash **Raspberry Pi OS Lite (64-bit)** with Raspberry Pi Imager. In the advanced settings, set the hostname, your user and **enable SSH**.

SSH in from your computer and update the system:

```bash
ssh <user>@<pi-hostname>.local
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y git
```

### Install Docker

```bash
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER
# log out and back in, then check:
docker run --rm hello-world
```

### Mount the external drive

Format the drive as **ext4**. Immich's database will not work on exFAT or NTFS.

```bash
lsblk -f                               # find your drive, e.g. /dev/sda1
sudo mkfs.ext4 /dev/sda1               # ERASES the drive, skip if already ext4
sudo mkdir -p /mnt/storage
sudo blkid /dev/sda1                   # copy the UUID
echo 'UUID=<your-uuid> /mnt/storage ext4 defaults,nofail 0 2' | sudo tee -a /etc/fstab
sudo mount -a
sudo chown -R $USER:$USER /mnt/storage
```

### Increase swap (needed for Immich)

Check your current swap with `swapon --show`. On Bookworm-based images (`dphys-swapfile`):

```bash
sudo dphys-swapfile swapoff
sudo sed -i 's/^#\?CONF_SWAPSIZE=.*/CONF_SWAPSIZE=2048/' /etc/dphys-swapfile
sudo sed -i 's/^#\?CONF_MAXSWAP=.*/CONF_MAXSWAP=2048/' /etc/dphys-swapfile
sudo dphys-swapfile setup && sudo dphys-swapfile swapon
```

Newer Raspberry Pi OS releases replaced `dphys-swapfile` with `rpi-swap`. If the commands above fail, follow the swap section of the official Raspberry Pi OS docs to set roughly 2 GB.

---

## 2. Connect the Pi to GitHub over SSH

This lets the Pi `git clone` / `git pull` this repository without a password.

### Generate a key on the Pi

```bash
ssh-keygen -t ed25519 -C "mattico-hub-pi" -f ~/.ssh/github_ed25519
# press Enter for no passphrase (convenient for a headless server)
cat ~/.ssh/github_ed25519.pub
```

### Add the key to GitHub

Pick one:

- **Deploy key (recommended, read-only access to this repo only):**
  repository → *Settings* → *Deploy keys* → *Add deploy key* → paste the public key. Leave *Allow write access* unchecked.
- **Account key (access to all your repos):**
  GitHub → *Settings* → *SSH and GPG keys* → *New SSH key* → paste the public key.

### Configure SSH to use the key

```bash
cat >> ~/.ssh/config <<'EOF'
Host github.com
  HostName github.com
  User git
  IdentityFile ~/.ssh/github_ed25519
  IdentitiesOnly yes
EOF
chmod 600 ~/.ssh/config
```

Test it (answer `yes` to the fingerprint prompt):

```bash
ssh -T git@github.com
# Hi <user>/mattico-hub! You've successfully authenticated...
```

### Clone the repository

```bash
git clone git@github.com:<your-github-user>/mattico-hub.git ~/mattico-hub
cd ~/mattico-hub
```

---

## 3. Configure and start

```bash
cp .env.example .env
nano .env   # set passwords, paths, PUID/PGID (check with `id`), timezone
```

Create the folders:

```bash
source .env
mkdir -p "$CONFIG_DIR" "$MEDIA_DIR"/{movies,series,music} \
         "$DOWNLOADS_DIR"/{complete,incomplete,watch} \
         "$IMMICH_UPLOAD_DIR" "$IMMICH_DB_DIR"
```

Start everything:

```bash
docker compose up -d
docker compose ps
```

---

## 4. First-time setup

### Transmission (`:9091`)
Log in with `TRANSMISSION_USER` / `TRANSMISSION_PASS`. Finished downloads go to `downloads/complete`. Torrent files dropped into `downloads/watch` are added automatically.

### Jellyfin (`:8096`)
Follow the setup wizard. Add libraries pointing to:
- `/media/movies`, `/media/series`, `/media/music`
- `/downloads` (read-only view of completed torrents)

In *Dashboard → Playback → Transcoding*, leave hardware acceleration off. Use clients that support Direct Play.

### Immich (`:2283`)
1. Create the admin account.
2. Go to **Administration → Settings → Machine Learning Settings** and **turn machine learning off**. The ML container is not running, so leaving it on only generates errors.
3. Install the Immich mobile app, set the server URL to `http://<pi-ip>:2283` and enable backup.

To try machine learning anyway (expect heavy swapping): `docker compose --profile ml up -d`.

---

## 5. Updating

When the code changes on GitHub, run this on the Pi:

```bash
cd ~/mattico-hub
git pull
docker compose pull
docker compose up -d
docker image prune -f
```

> Read the Immich release notes before updating. Some releases include breaking changes to the compose file or the database image.

---

## Useful commands

```bash
docker compose logs -f <service>   # e.g. immich-server, jellyfin, transmission
docker compose restart <service>
docker compose down                # stop everything
docker stats                       # live CPU/RAM usage
```

## Tip: fixed IP

Give the Pi a static DHCP lease in your router so the URLs above never change.
