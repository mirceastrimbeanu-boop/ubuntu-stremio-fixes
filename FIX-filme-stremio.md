# Stremio Flatpak: „stream failed to load” la filme — cauză și fix (Ubuntu 24.04)

**Testat:** Stremio 1.2.2 (Flathub), runtime `org.gnome.Platform/x86_64/50` (25.08),
Ubuntu 24.04.5 LTS, Flatpak 1.14.6.

> **TL;DR (RO)** — Addonurile (Torrentio, Comet, Meteor) și rețeaua sunt OK; motorul
> torrent local funcționează. Filmele nu porneau pentru că (1) ffmpeg-ul din runtime e
> compilat cu `--disable-decoder='h264,hevc,vc1,vvc'`, deci HLS-ul generat de Stremio
> eșua cu `Failed to read hls playlist: stream ended`, și (2) `libmpv` din Stremio
> folosește `libavcodec.so.61` fără decodere H.264/HEVC, deci trackul video rămânea
> neselectat. Fixul: ffmpeg static complet + librării Debian ABI 61 în sandbox, activate
> prin `flatpak override --user`. Nu se modifică sistemul și nu e nevoie de root.

## Simptome

- În Stremio, alegerea unui flux pentru un film dă **„stream failed to load”**.
- `curl http://127.0.0.1:11470/<hash>/0/video0.m3u8?mediaURL=...` întoarce
  `500 {"error":{"code":10,"message":"Failed to read hls playlist: stream ended"}}`.
- În jurnal: `Decoding requested, but no decoder found for: hevc`, iar mpv dă
  `MPV_ERROR_NOTHING_TO_PLAY` (`-16`).
- `mpvcheck.py` arată 432 decodere, dar **nici `h264`, nici `hevc`**.

## Diagnosticare rapidă

```bash
# 1) Addonurile sunt funcționale (ex. Torrentio):
curl -s 'https://torrentio.strem.fun/providers=.../stream/movie/tt0111161.json' | jq '.streams|length'

# 2) Motorul torrent local (după POST /<hash>/create) — funcționează:
curl -s http://127.0.0.1:11470/<hash>/stats.json | jq '{peers,files,downloaded}'

# 3) Cauza: decoderele lipsesc
flatpak run --command=sh com.stremio.Stremio -c \
  'ffmpeg -hide_banner -buildconf | grep disable-decoder'
flatpak run --command=python3 com.stremio.Stremio \
  ~/.var/app/com.stremio.Stremio/bin/mpvcheck.py
```

## Fix

Rulează scriptul (fără `sudo`, totul e în `~/.var/app` și override de utilizator):

```bash
./repara-filme-stremio.sh
flatpak run com.stremio.Stremio
```

### Permanență (auto-reparare)

Pe lângă override-urile Flatpak (care supraviețuiesc repornirii), scriptul e instalat
și ca serviciu user systemd, verificat zilnic și la 2 minute după boot:

```bash
~/.local/bin/repara-filme-stremio.sh        # quick-path: 0 download, ~0.04 s
systemctl --user status stremio-filme-fix.service
systemctl --user list-timers stremio-filme-fix.timer
```

Dacă fișierele lipsesc sau override-urile au fost resetate, scriptul le reinstalează
automat; altfel nu face nimic. Patch-ul pentru trailere e menținut separat de timerul
sistem `repara-trailere-stremio.timer` (zilnic).

Scriptul:
1. instalează `ffmpeg` static 7.0.2 (cu `h264`/`hevc`) în
   `~/.var/app/com.stremio.Stremio/bin/ffmpeg`;
2. extrage librările Debian `_trixie` ABI 61 (`libavcodec61`, `libavutil59`,
   `libswresample5`, `libx264-164`, `libx265-215`, `libjxl0.11`, `librav1e0.7`,
   `libsvtav1enc2`, `libaom3`, `libvpx9`, …) în
   `~/.var/app/com.stremio.Stremio/bin/codecs/`, fără `libc`/`glib`/`cairo`
   (altfel GTK4 din Flatpak se strică: `g_zlib_compressor_set_os`);
3. setează persistent:
   ```bash
   flatpak override --user \
     --env=FFMPEG_BIN=~/.var/app/com.stremio.Stremio/bin/ffmpeg \
     --env=LD_LIBRARY_PATH=~/.var/app/com.stremio.Stremio/bin/codecs \
     com.stremio.Stremio
   ```

## Verificare

```bash
flatpak run --command=python3 com.stremio.Stremio \
  ~/.var/app/com.stremio.Stremio/bin/mpvcheck.py
# decoder-list: 514 decoderi
# h264/hevc: [{'codec': 'h264', ...}, {'codec': 'hevc', ...}]

flatpak run --command=python3 com.stremio.Stremio \
  ~/.var/app/com.stremio.Stremio/bin/mpvinfo.py \
  'http://127.0.0.1:11470/<hash>/0/hls.m3u8'
# track-list: [('audio','aac',...,True), ('video','h264',1920,1038,True)]
# video-codec: H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10
```

## Revert

```bash
flatpak override --user --reset com.stremio.Stremio
rm -rf ~/.var/app/com.stremio.Stremio/bin/codecs ~/.var/app/com.stremio.Stremio/bin/ffmpeg
flatpak run com.stremio.Stremio
```

> Atenție: `--reset` șterge **toate** override-urile de utilizator pentru Stremio
> (inclusiv cele pentru trailere, dacă au fost setate prin override). Înainte de
> revert, verifică `flatpak override --user --show com.stremio.Stremio`.
