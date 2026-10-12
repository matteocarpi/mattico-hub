# TODO

- Add Bazarr for automatic subtitle downloads. It would watch Sonarr/Radarr's
  libraries and fetch a matching `.srt` for new movies/episodes (OpenSubtitles,
  Subscene, etc.), which Jellyfin then picks up automatically. Add a `bazarr`
  service to `docker-compose.yml` (same pattern as sonarr/radarr: linuxserver
  image, PUID/PGID/TZ, config + `${DATA_DIR}` volumes, port `6767`), and wire
  the setup steps into `install.sh` / README.
