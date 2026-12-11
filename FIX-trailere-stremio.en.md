# Stremio (Flatpak) trailers don't play on Linux — diagnosis and fix

**Tested on:** Stremio **1.2.2** from Flathub, runtime `org.gnome.Platform/x86_64/50`
(WebKitGTK **2.54.1**), Ubuntu **24.04.5 LTS** (Wayland), kernel 6.8, Flatpak 1.14.6.
Shell source: commit [`2f6efc2`](https://github.com/Stremio/stremio-linux-shell/tree/2f6efc2252780c8f22a6997b94081d258d81c876).

> **TL;DR (EN)** — Two independent bugs: the bundled YouTube extractor (`ytdl-core`) is
> broken, and the Rust shell disables WebKit media on purpose
> (`webkit_settings_set_enable_media(settings, FALSE)`), so `<video>` becomes
> `HTMLUnknownElement` and the YouTube IFrame player cannot work. The fix replaces the
> extractor with `yt-dlp` and patches 14 bytes in the shell binary. Run the companion
> script as root (idempotent, keeps backups).

---

## 1. Symptoms

- Clicking **Trailer** on a movie/series opens a black player or a YouTube frame that
  never starts.
- Movie playback (libmpv) is fine; only trailers are affected.
- `curl http://127.0.0.1:11470/yt/<videoId>.json` returns an error such as:

  ```json
  {"err":"Could not extract signature deciphering actions"}
  ```

- After fixing the extractor, the endpoint returns a valid URL and the file is
  downloadable (`HTTP 206 video/mp4`), **but the trailer still does not play**.

That last point is the important one: there are **two** independent problems.

---

## 2. Root cause

### 2.1 Broken YouTube extraction in `server.js`

Stremio ships an old `ytdl-core` to resolve YouTube trailers. YouTube changed its
player, so signature deciphering fails and `/yt/:id.json` cannot return a stream URL.

### 2.2 The real blocker: media is disabled in the shell's WebView

The Stremio Linux shell (Rust + WebKitGTK) disables media in the webview because movie
playback is delegated to libmpv. From
[`src/app/webview/imp.rs`](https://github.com/Stremio/stremio-linux-shell/blob/2f6efc2252780c8f22a6997b94081d258d81c876/src/app/webview/imp.rs):

```rust
settings.set_enable_media(false);
settings.set_enable_media_capabilities(false);
settings.set_enable_media_stream(false);
settings.set_enable_webaudio(false);
```

Trailers, however, are **not** played by libmpv: the web app's player module
(`YouTubeIFrameVideo`) loads `https://www.youtube.com/iframe_api` and creates a
`YT.Player` **inside that same webview**. With `enable-media=false`, WebKit does not
even expose the media element API:

| Context | `document.createElement('video')` |
|---|---|
| Plain GTK4 + WebKit6 app in the same Flatpak runtime | `[object HTMLVideoElement]`, `canPlayType('video/mp4; codecs="avc1.42E01E"') === "probably"` |
| Stremio's webview (`enable-media=false`) | `[object HTMLUnknownElement]`, `canPlayType` is `undefined` |

Reproducing the four setters in a minimal WebKit app gives exactly
`HTMLUnknownElement`, matching the app. That is why no amount of extractor fixing makes
the trailer play.

---

## 3. Verify it on your machine

```bash
# 1. Is the extractor broken?
curl -s http://127.0.0.1:11470/yt/TcMBFSGVi1c.json ; echo

# 2. Is media enabled in the webview? (only meaningful after the binary patch)
#    Open a trailer and check whether it plays; or inspect with a test page as
#    described in section 9.
```

If step 1 returns `{"err":"Could not extract signature deciphering actions"}` (or a
similar ytdl-core error), you have the first bug. If the trailer still fails after the
endpoint returns a URL, you have the second bug.

---

## 4. The fix

### Step 0 — prerequisites

- Stremio installed as a Flatpak (`com.stremio.Stremio`), system-wide
  (`/var/lib/flatpak/...`) or per-user (`~/.local/share/flatpak/...`).
- `python3` on the host (used only by the patch script).
- `yt-dlp` — a standalone binary is enough, no Python inside the sandbox needed.

### Step 1 — install `yt-dlp` and expose it to the sandbox

The Stremio sandbox does **not** see your home directory (its permissions are
`xdg-download` + a few runtime paths), so `yt-dlp` must live in a path explicitly
mounted into the sandbox.

```bash
mkdir -p ~/.local/bin
curl -L -o ~/.local/bin/yt-dlp \
  https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux
chmod +x ~/.local/bin/yt-dlp
~/.local/bin/yt-dlp --version

# expose the directory read-only to Stremio (per-user override)
flatpak override --user --filesystem="$HOME/.local/bin:ro" com.stremio.Stremio
```

> On ARM use `yt-dlp_linux_aarch64` instead of `yt-dlp_linux`.
> Keep `yt-dlp` updated (`~/.local/bin/yt-dlp -U`) — YouTube changes frequently.
> A weekly systemd user timer works well; see section 8.

### Step 2 — run the patch script

Download/copy `repara-trailere-stremio.sh` (full text in **Appendix A** below) and run it as root:

```bash
sudo bash repara-trailere-stremio.sh --user "$USER" --install-timer
```

Options:

- `--user NAME` — owner of the Stremio installation and of `yt-dlp`
  (default: the user behind `sudo`/`pkexec`).
- `--ytdlp PATH` — explicit `yt-dlp` path (default: `~/.local/bin/yt-dlp` or
  `~/bin/yt-dlp`; the path must be visible inside the sandbox).
- `--install-timer` — install a daily systemd timer that re-applies the patch after
  Flatpak updates (recommended).

Expected output:

```text
flatpak: sandbox now sees /home/<user>/.local/bin (read-only).
server.js: patched.
server.js: JS syntax OK
binary: patched (enable-media forced to TRUE, offset 0x5f79d0).
timer: installed (daily + 2 min after boot).
```

Running it again must print `already patched.` for both parts.

### Step 3 — restart Stremio

```bash
pkill -x stremio
flatpak run com.stremio.Stremio
```

Open a movie and press **Trailer**.

---

## 5. What the script changes

1. **`server.js`** (`.../files/libexec/stremio/server.js`)
   Replaces the body of `getYt(id, cb)` with a call to `yt-dlp`:

   ```js
   yt-dlp --no-warnings --no-playlist \
          --extractor-args youtube:player_client=android \
          -f "18/best[acodec!=none][vcodec!=none]" \
          -g "https://www.youtube.com/watch?v=<id>"
   ```

   The original file is saved as `server.js.bak-trailer-fix`. A `STREMIO_TRAILER_FIX`
   marker makes the patch idempotent; `node --check` validates the result.

2. **Shell binary** (`.../files/libexec/stremio/stremio`)
   Locates the wrapper of `webkit_settings_set_enable_media` **dynamically** through ELF
   metadata (no hardcoded offset), then rewrites 14 bytes so the argument is forced to
   `TRUE`:

   ```text
   original:  48 8b 3f ff 25 <rel32>                 mov rdi,[rdi] ; jmp *[GOT]
   patched:   be 01 00 00 00 48 8b 3f ff 25 <rel32>  mov esi,1 ; mov rdi,[rdi] ; jmp *[GOT]
   ```

   The original binary is saved as `stremio.bak-trailer-fix`. Only `enable-media` is
   forced; `enable-media-capabilities`, `enable-media-stream` and `enable-webaudio`
   stay disabled.

The script fails safe: if the symbol, the GOT slot or the wrapper bytes are not exactly
as expected (e.g. a future Stremio version), it changes nothing and exits with an error.

---

## 6. Verification

```bash
# endpoint returns a URL
curl -s http://127.0.0.1:11470/yt/TcMBFSGVi1c.json | head -c 200 ; echo

# the URL is a real media stream (range request)
URL=$(curl -s http://127.0.0.1:11470/yt/TcMBFSGVi1c.json \
      | python3 -c 'import sys,json; print(json.load(sys.stdin)["url"])')
curl -s -o /dev/null -w '%{http_code} %{content_type}\n' -r 0-65535 "$URL"
# expected: 206 video/mp4
```

In the app: the trailer frame starts playing (the video is rendered by the YouTube
iframe, not by libmpv).

To confirm the binary patch:

```bash
B=/var/lib/flatpak/app/com.stremio.Stremio/current/active/files/libexec/stremio/stremio
python3 - "$B" <<'PY'
import sys
d = open(sys.argv[1], "rb").read()
i = d.find(bytes.fromhex("be01000000488b3fff25"))
print("patched" if i >= 0 else "NOT patched")
PY
```

---

## 7. Revert / uninstall

```bash
pkill -x stremio

APP=/var/lib/flatpak/app/com.stremio.Stremio/current/active/files/libexec/stremio
sudo cp -a "$APP/server.js.bak-trailer-fix" "$APP/server.js"
sudo cp -a "$APP/stremio.bak-trailer-fix"    "$APP/stremio"

sudo systemctl disable --now repara-trailere-stremio.timer
sudo rm -f /etc/systemd/system/repara-trailere-stremio.service \
           /etc/systemd/system/repara-trailere-stremio.timer \
           /usr/local/sbin/repara-trailere-stremio.sh
sudo systemctl daemon-reload

# optional: remove the yt-dlp mount from the sandbox
flatpak override --user --reset com.stremio.Stremio
```

Reinstalling the Flatpak also restores the original files:

```bash
flatpak install --reinstall flathub com.stremio.Stremio
```

---

## 8. Notes and limitations

- **Flatpak updates replace the deployment files.** The `--install-timer` option
  re-applies the fix daily and 2 minutes after boot. Check it with
  `systemctl status repara-trailere-stremio.service` and
  `journalctl -u repara-trailere-stremio.service`.
- **Version-specific by nature.** The script patches a binary. It refuses to touch an
  unknown layout; if a future Stremio changes the symbol or the wrapper, the script
  will report an error instead of corrupting the app. Check the timer logs after Stremio
  updates.
- **`yt-dlp` must stay current.** YouTube rotates clients/players; an old `yt-dlp` will
  break trailers again. Update it weekly, e.g. with a user timer:

  ```bash
  mkdir -p ~/.config/systemd/user
  cat > ~/.config/systemd/user/yt-dlp-update.service <<'EOF'
  [Unit]
  Description=Update yt-dlp

  [Service]
  Type=oneshot
  ExecStart=%h/.local/bin/yt-dlp -U
  EOF

  cat > ~/.config/systemd/user/yt-dlp-update.timer <<'EOF'
  [Unit]
  Description=Weekly yt-dlp update

  [Timer]
  OnCalendar=weekly
  Persistent=true

  [Install]
  WantedBy=timers.target
  EOF

  systemctl --user daemon-reload
  systemctl --user enable --now yt-dlp-update.timer
  ```

- **Known limitation — autoplay.** WebKit's default
  `media-playback-requires-user-gesture` may still require one click on the YouTube
  player to start playback. The fix above restores playback itself; it does not change
  YouTube's autoplay policy.
- **No official support.** This modifies files inside the Flatpak deployment. Flatpak
  does not verify checksums at runtime, so it works, but it is unsupported by Stremio.
  Keep the `.bak-trailer-fix` files.

---

## 9. Technical details (for developers)

How the wrapper is found without `nm`/`objdump` (none were available on the test
machine):

1. Parse ELF64 sections and program headers in Python.
2. Find the dynamic symbol `webkit_settings_set_enable_media` in `.dynsym`.
3. Find its GOT slot: a relocation in `.rela.plt`/`.rela.dyn` with that symbol index and
   type `R_X86_64_GLOB_DAT` (6) / `R_X86_64_JUMP_SLOT` (7).
4. Scan the executable segment for `ff 25 <rel32>` whose target equals the GOT slot, and
   require the preceding 3 bytes to be `48 8b 3f` (`mov rdi,[rdi]`).
5. Verify the result is a single candidate, starts on a 16-byte boundary and has enough
   `0xcc` padding after the patch, then write the 14 bytes.

Why the argument is in `esi`: the wrapper tail-calls the real setter, so `rdi` holds the
`WebKitSettings*` and `esi` holds the `gboolean` argument. Inserting `mov esi,1` before
the existing `mov rdi,[rdi]; jmp *[GOT]` forces `TRUE` without touching the caller.

The shell's settings initialization calls the setters through a table of pointers in
`.data.rel.ro`, which is why there is no direct `call` to the PLT stub to patch.

Alternatives considered:

- `SERVER_PATH` env var — only redirects `server.js`, does not fix the binary.
- `LD_PRELOAD` shim — needs a compiler and Flatpak may strip `LD_PRELOAD`; the test
  machine had no C toolchain.
- Patching the source and rebuilding — cleanest, but requires a full Rust/GTK build
  toolchain.

How the WebKit media state was proven:

- A minimal GTK4/WebKit6 app inside the Stremio Flatpak runtime reported
  `enable-media=True`, `HTMLVideoElement`, `canPlayType` `"probably"` for H.264/VP9.
- Setting the same four properties to `false` in that app reproduced
  `HTMLUnknownElement` exactly as in Stremio.
- After the binary patch, the real app webview reported `HTMLVideoElement`, played a
  local MP4 (`currentTime` advancing, `paused:false`) and the YouTube iframe reached
  player state `1` (playing) for two different video ids.

---

## Appendix A — full script

The full, up-to-date script is included in this repository:
[`repara-trailere-stremio.sh`](repara-trailere-stremio.sh).

---

## Appendix B — raw evidence from the test machine

```text
# before the extractor fix
$ curl -s http://127.0.0.1:11470/yt/TcMBFSGVi1c.json
{"err":"Could not extract signature deciphering actions"}

# after the extractor fix
$ curl -s http://127.0.0.1:11470/yt/TcMBFSGVi1c.json
{"url":"https://rr5---sn-...googlevideo.com/videoplayback?...","container":"mp4",...}
$ curl -s -o /dev/null -w '%{http_code} %{content_type}\n' -r 0-65535 "<url>"
206 video/mp4

# webview probe inside Stremio (enable-media=false)
videoTag: [object HTMLUnknownElement]
canPlayType: undefined
yt player states: ["ready", "state--1"]        # never playing

# same probe in a plain GTK4/WebKit6 app in the same runtime (defaults)
videoTag: [object HTMLVideoElement]
canPlayType: h264 "probably", vp9 "probably", MSE true

# after the binary patch, inside the real Stremio webview
videoTag: [object HTMLVideoElement]
canPlayType: function | h264: probably | mse: True
local mp4: currentTime 3.5, 320x240, paused false
youtube TcMBFSGVi1c: states 1, 2, 3, 1; time 7.75 s; state 1   # playing
youtube 6ZfuNTqbHE8: states 1, 2, 3, 1; time 3.07 s; state 1   # playing
```

---

## References

- Stremio Linux shell (source):
  <https://github.com/Stremio/stremio-linux-shell>
- `src/app/webview/imp.rs` at commit `2f6efc2` (media disabled):
  <https://github.com/Stremio/stremio-linux-shell/blob/2f6efc2252780c8f22a6997b94081d258d81c876/src/app/webview/imp.rs>
- `src/config.rs` (startup URL goes through the local proxy):
  <https://github.com/Stremio/stremio-linux-shell/blob/2f6efc2252780c8f22a6997b94081d258d81c876/src/config.rs>
- yt-dlp releases:
  <https://github.com/yt-dlp/yt-dlp/releases>
- WebKitGTK `WebKitSettings` (enable-media, media-playback-requires-user-gesture):
  <https://webkitgtk.org/reference/webkit2gtk/stable/class.Settings.html>

---

*Provided as-is, without warranty. The script modifies files inside the Stremio Flatpak
deployment; keep the generated `.bak-trailer-fix` backups.*
