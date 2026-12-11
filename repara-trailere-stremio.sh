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
