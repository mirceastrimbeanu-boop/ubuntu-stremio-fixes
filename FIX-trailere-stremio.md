# Stremio (Flatpak) trailers don't play on Linux — diagnosis and fix

**Tested on:** Stremio **1.2.2** from Flathub, runtime `org.gnome.Platform/x86_64/50`
(WebKitGTK **2.54.1**), Ubuntu **24.04.5 LTS** (Wayland), kernel 6.8, Flatpak 1.14.6.
Shell source: commit [`2f6efc2`](https://github.com/Stremio/stremio-linux-shell/tree/2f6efc2252780c8f22a6997b94081d258d81c876).

> **TL;DR (RO)** — Trailerele nu porneau din două cauze independente: (1) extractorul
> YouTube inclus în Stremio (`ytdl-core` vechi) eșua cu *"Could not extract signature
> deciphering actions"*; (2) shell-ul Rust al aplicației dezactivează intenționat motorul
> media în WebKit (`webkit_settings_set_enable_media(settings, FALSE)`), deci `<video>`
> nici nu există în DOM, iar playerul YouTube folosit pentru trailere nu poate rula.
> Fixul: `yt-dlp` pentru endpoint-ul `/yt/` + un patch de 14 octeți în binarul shell-ului.
> Rulați scriptul `repara-trailere-stremio.sh` cu `sudo` (idempotent, face backup).
>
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

Full text of `repara-trailere-stremio.sh`:

```bash
#!/usr/bin/env bash
# Fix Stremio (Flatpak) trailers on Linux.
#
# Two independent bugs:
#   1) server.js: Stremio's bundled YouTube extractor (old ytdl-core) fails with
#      "Could not extract signature deciphering actions". We replace getYt()
#      with a call to yt-dlp.
#   2) The Rust shell binary calls webkit_settings_set_enable_media(settings,
#      FALSE) while building the WebView, so <video> does not even exist in the
#      DOM (it becomes HTMLUnknownElement) and the YouTube IFrame player used
#      for trailers cannot work. We patch the wrapper of that setter to force
#      TRUE (the setter is invoked through a function-pointer table).
#
# Usage:
#   sudo bash repara-trailere-stremio.sh [--user NAME] [--ytdlp PATH] [--install-timer]
#
#   --user NAME       user who owns the Stremio installation / yt-dlp
#                     (default: the user behind sudo/pkexec)
#   --ytdlp PATH      yt-dlp executable (default: auto-detect in the user's
#                     ~/.local/bin or ~/bin; it must be visible inside the
#                     Flatpak sandbox)
#   --install-timer   install a daily systemd timer that re-applies the patch
#                     after Flatpak updates (recommended)
#
# The script is idempotent: safe to run again at any time. It refuses to touch
# anything if the binary layout is not the expected one.
set -euo pipefail

APP_ID="com.stremio.Stremio"
MARK="STREMIO_TRAILER_FIX"
SELF="$(readlink -f "${BASH_SOURCE[0]}")"

USER_NAME=""
YTDLP=""
INSTALL_TIMER=0

usage() {
  sed -n '2,25p' "$SELF" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --user) USER_NAME="${2:-}"; shift 2 ;;
    --ytdlp) YTDLP="${2:-}"; shift 2 ;;
    --install-timer) INSTALL_TIMER=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo bash $0 (or pkexec)." >&2; exit 1; }

# ---------------------------------------------------------------- target user
if [ -z "$USER_NAME" ]; then
  UID_HINT="${PKEXEC_UID:-${SUDO_UID:-}}"
  if [ -n "$UID_HINT" ]; then
    USER_NAME="$(getent passwd "$UID_HINT" | cut -d: -f1)"
  elif [ "$(id -u)" -ne 0 ]; then
    USER_NAME="$(id -un)"
  else
    USER_NAME="root"
  fi
fi
[ -n "$USER_NAME" ] || { echo "Could not determine the target user; use --user NAME." >&2; exit 1; }
TARGET_HOME="$(getent passwd "$USER_NAME" | cut -d: -f6)"
[ -n "$TARGET_HOME" ] || { echo "Unknown user: $USER_NAME" >&2; exit 1; }

# ------------------------------------------------------------ flatpak app dir
APP_DIR=""
for d in "/var/lib/flatpak/app/$APP_ID/current/active/files" \
         "$TARGET_HOME/.local/share/flatpak/app/$APP_ID/current/active/files"; do
  if [ -f "$d/libexec/stremio/server.js" ] && [ -f "$d/libexec/stremio/stremio" ]; then
    APP_DIR="$d"
    break
  fi
done
[ -n "$APP_DIR" ] || {
  echo "Stremio Flatpak installation not found (system or user)." >&2
  exit 1
}

SERVER="$APP_DIR/libexec/stremio/server.js"
BIN="$APP_DIR/libexec/stremio/stremio"

# ------------------------------------------------------------------- yt-dlp
if [ -z "$YTDLP" ]; then
  for c in "$TARGET_HOME/.local/bin/yt-dlp" "$TARGET_HOME/bin/yt-dlp"; do
    if [ -x "$c" ]; then YTDLP="$c"; break; fi
  done
fi
[ -n "$YTDLP" ] && [ -x "$YTDLP" ] || {
  echo "yt-dlp not found. Install it first (see the README), e.g.:" >&2
  echo "  mkdir -p ~/.local/bin && curl -L -o ~/.local/bin/yt-dlp https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux && chmod +x ~/.local/bin/yt-dlp" >&2
  echo "or pass --ytdlp /path/to/yt-dlp" >&2
  exit 1
}

# The Stremio sandbox has no access to the home directory, so the yt-dlp path
# must be exposed to it. This is a per-user Flatpak override.
if [[ "$YTDLP" == "$TARGET_HOME"/* ]]; then
  YTDLP_DIR="$(dirname "$YTDLP")"
  OVR_FILE="$TARGET_HOME/.local/share/flatpak/overrides/$APP_ID"
  if ! grep -qF "$YTDLP_DIR" "$OVR_FILE" 2>/dev/null; then
    if command -v flatpak >/dev/null 2>&1 \
       && sudo -u "$USER_NAME" flatpak override --user --filesystem="$YTDLP_DIR:ro" "$APP_ID" 2>/dev/null; then
      echo "flatpak: sandbox now sees $YTDLP_DIR (read-only)."
    else
      echo "WARNING: could not add the Flatpak override for $YTDLP_DIR; add it manually:" >&2
      echo "  flatpak override --user --filesystem=$YTDLP_DIR:ro $APP_ID" >&2
    fi
  fi
fi

# ---------------------------------------------------------------- 1) server.js
if grep -q "$MARK" "$SERVER"; then
  echo "server.js: already patched."
else
  [ -f "$SERVER.bak-trailer-fix" ] || cp -a "$SERVER" "$SERVER.bak-trailer-fix"

  python3 - "$SERVER" "$YTDLP" "$MARK" <<'PY'
import sys

path, ytdlp, mark = sys.argv[1:4]
src = open(path, encoding="utf-8").read()

start_marker = '        function getYt(id, cb) {'
end_marker = '        if (enginefs.router.get("/yt/:id.json"'
try:
    start = src.index(start_marker)
    end = src.index(end_marker, start)
except ValueError:
    sys.exit("server.js: unexpected structure (new Stremio version?). Nothing changed.")

new = '''        function getYt(id, cb) {
            // __MARK__: YouTube changed its player; the old bundled extractor
            // (ytdl-core) fails. Use yt-dlp, which updates independently.
            try {
                var cp = require("child_process");
                var args = ["--no-warnings", "--no-playlist",
                    "--extractor-args", "youtube:player_client=android",
                    "-f", "18/best[acodec!=none][vcodec!=none]",
                    "-g", "https://www.youtube.com/watch?v=" + id];
                cp.execFile("__YTDLP__", args, { timeout: 60000, maxBuffer: 1048576 }, function(err, stdout, stderr) {
                    if (err) return cb(new Error("yt-dlp: " + ((stderr || "").trim().slice(-400) || err.message)));
                    var url = String(stdout || "").trim().split("\\n")[0];
                    if (!url) return cb(new Error("yt-dlp: no URL returned"));
                    cb(null, { url: url, container: "mp4", mimeType: "video/mp4", itag: 18, qualityLabel: "360p" });
                });
            } catch (e) { cb(e); }
        }
'''.replace("__MARK__", mark).replace("__YTDLP__", ytdlp)

open(path, "w", encoding="utf-8").write(src[:start] + new + src[end:])
print("server.js: patched.")
PY

  NODE="$(command -v node || true)"
  if [ -n "$NODE" ]; then
    "$NODE" --check "$SERVER" 2>/dev/null && echo "server.js: JS syntax OK" || {
      echo "Syntax error! Restoring the backup." >&2
      mv -f "$SERVER.bak-trailer-fix" "$SERVER"
      exit 1
    }
  fi
fi

# -------------------------------------------------------------- 2) shell binary
# Locate the wrapper of webkit_settings_set_enable_media via ELF metadata
# (symbol -> GOT slot -> "48 8b 3f ff 25 <rel32>" stub) and force its argument
# to TRUE. No fixed offset, so it survives layout changes.
python3 - "$BIN" <<'PY'
import os
import shutil
import struct
import sys

path = sys.argv[1]
data = bytearray(open(path, "rb").read())

# --- ELF: sections and segments ---
if data[:4] != b"\x7fELF" or data[4] != 2:
    sys.exit("binary: not an ELF64 file — nothing changed.")

e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
e_shentsize = struct.unpack_from("<H", data, 0x3A)[0]
e_shnum = struct.unpack_from("<H", data, 0x3C)[0]
e_shstrndx = struct.unpack_from("<H", data, 0x3E)[0]
e_phoff = struct.unpack_from("<Q", data, 0x20)[0]
e_phentsize = struct.unpack_from("<H", data, 0x36)[0]
e_phnum = struct.unpack_from("<H", data, 0x38)[0]

keys = ["name_off", "type", "flags", "addr", "offset", "size",
        "link", "info", "align", "entsize"]
secs = []
for i in range(e_shnum):
    secs.append(dict(zip(keys, struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize))))
shstr = secs[e_shstrndx]
strtab = data[shstr["offset"]:shstr["offset"] + shstr["size"]]
for s in secs:
    end = strtab.find(b"\0", s["name_off"])
    s["name"] = bytes(strtab[s["name_off"]:end]).decode("utf-8", "replace")
by_name = {s["name"]: s for s in secs}

loads = []
for i in range(e_phnum):
    p_type, _, p_off, p_va, _, p_filesz, _, _ = struct.unpack_from("<IIQQQQQQ", data, e_phoff + i * e_phentsize)
    if p_type == 1:
        loads.append((p_off, p_va, p_filesz))


def off2va(off):
    for o, v, sz in loads:
        if o <= off < o + sz:
            return v + (off - o)
    return None


if ".dynsym" not in by_name or ".dynstr" not in by_name:
    sys.exit("binary: no .dynsym/.dynstr — nothing changed.")

dynsym, dynstr = by_name[".dynsym"], by_name[".dynstr"]
dstr = data[dynstr["offset"]:dynstr["offset"] + dynstr["size"]]
syms = {}
for i in range(dynsym["size"] // 24):
    o = dynsym["offset"] + i * 24
    st_name, _, _, _, _, _ = struct.unpack_from("<IBBHQQ", data, o)
    end = dstr.find(b"\0", st_name)
    syms[i] = bytes(dstr[st_name:end]).decode("utf-8", "replace")

want = None
for i, name in syms.items():
    if name == "webkit_settings_set_enable_media":
        want = i
        break
if want is None:
    sys.exit("binary: symbol webkit_settings_set_enable_media is missing — nothing changed.")

got_slot = None
for secname in (".rela.plt", ".rela.dyn"):
    sec = by_name.get(secname)
    if not sec:
        continue
    for i in range(sec["size"] // 24):
        o = sec["offset"] + i * 24
        r_off, r_info, _ = struct.unpack_from("<QQq", data, o)
        if (r_info >> 32) == want and (r_info & 0xFFFFFFFF) in (6, 7, 1):
            got_slot = r_off
            break
    if got_slot:
        break
if not got_slot:
    sys.exit("binary: no GOT entry for the setter — nothing changed.")

# --- wrapper: 48 8b 3f (mov rdi,[rdi]) ; ff 25 <rel32> (jmp *[GOT]) ---
# Original form:        48 8b 3f ff 25 <rel32>
# Already patched form: be 01 00 00 00 48 8b 3f ff 25 <rel32>
orig_prefix = b"\x48\x8b\x3f\xff\x25"
patched_prefix = b"\xbe\x01\x00\x00\x00" + orig_prefix

found = []
for off in range(len(data) - 6):
    if data[off] != 0xFF or data[off + 1] != 0x25:
        continue
    va = off2va(off)
    if va is None:
        continue
    rel = struct.unpack_from("<i", data, off + 2)[0]
    if va + 6 + rel != got_slot:
        continue
    if off >= 8 and bytes(data[off - 8:off + 2]) == patched_prefix:
        found.append((off - 8, True))
    elif off >= 3 and bytes(data[off - 3:off + 2]) == orig_prefix:
        found.append((off - 3, False))

found = sorted(set(found))
if not found:
    sys.exit("binary: wrapper not found — nothing changed.")
if len(found) > 1:
    sys.exit("binary: %d wrapper candidates (expected 1) — nothing changed." % len(found))

start, already_patched = found[0]
start_va = off2va(start)
new = (b"\xbe\x01\x00\x00\x00" + b"\x48\x8b\x3f" + b"\xff\x25" +
       struct.pack("<i", got_slot - (start_va + 8 + 6)))

if already_patched or bytes(data[start:start + len(new)]) == new:
    print("binary: already patched.")
    raise SystemExit(0)
if start % 16 != 0 or start + 16 > len(data):
    sys.exit("binary: wrapper is not in a 16-byte slot — nothing changed.")
if bytes(data[start + len(new):start + 16]).strip(b"\xcc"):
    sys.exit("binary: not enough room in the wrapper slot — nothing changed.")

bak = path + ".bak-trailer-fix"
if not os.path.exists(bak):
    shutil.copy2(path, bak)

data[start:start + len(new)] = new
with open(path, "wb") as f:
    f.write(data)
print("binary: patched (enable-media forced to TRUE, offset 0x%x)." % start)
PY

# ------------------------------------------------------------------- timer
if [ "$INSTALL_TIMER" -eq 1 ]; then
  install -m 755 "$SELF" /usr/local/sbin/repara-trailere-stremio.sh

  cat > /etc/systemd/system/repara-trailere-stremio.service <<EOF
[Unit]
Description=Re-apply the Stremio trailer fix
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/repara-trailere-stremio.sh --user $USER_NAME
Nice=19
IOSchedulingClass=idle
EOF

  cat > /etc/systemd/system/repara-trailere-stremio.timer <<'EOF'
[Unit]
Description=Daily check of the Stremio trailer fix

[Timer]
OnBootSec=2min
OnUnitActiveSec=1d
Unit=repara-trailere-stremio.service

[Install]
WantedBy=timers.target
EOF

  systemctl daemon-reload
  systemctl enable --now repara-trailere-stremio.timer >/dev/null
  systemctl start repara-trailere-stremio.service || true
  echo "timer: installed (daily + 2 min after boot)."
fi

echo
echo "Done. Restart Stremio."
```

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
