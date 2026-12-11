#!/usr/bin/env bash
# Repară redarea filmelor în Stremio Flatpak pe Ubuntu 24.04 / runtime GNOME 50 (25.08).
#
# Cauză: ffmpeg-ul din runtime e compilat cu --disable-decoder='h264,hevc,...', iar
# libavcodec.so.61 folosit de libmpv din Stremio nu are decodere H.264/HEVC.
# Soluție: ffmpeg static complet pentru HLS + librării Debian ABI 61 în sandbox,
# cu LD_LIBRARY_PATH doar pentru Stremio. Nu modifică sistemul, nu cere root.
set -euo pipefail

APP=com.stremio.Stremio
BIN="$HOME/.var/app/$APP/bin"
CODECS="$BIN/codecs"
TMP="${TMPDIR:-/tmp}/opencode-stremio-filme-$$"
MARKER="$CODECS/.fix-version"
VERSION='2026-11-20-1'
FF_URL='https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-amd64-static.tar.xz'

# Pachete Debian_trixie care conțin librăriile codec necesare (ABI 61).
DEBS=(
  'libavcodec61|pool/main/f/ffmpeg/libavcodec61_7.1.5-0+deb13u1_amd64.deb'
  'libavutil59|pool/main/f/ffmpeg/libavutil59_7.1.5-0+deb13u1_amd64.deb'
  'libswresample5|pool/main/f/ffmpeg/libswresample5_7.1.5-0+deb13u1_amd64.deb'
  'libx264-164|pool/main/x/x264/libx264-164_0.164.3108+git31e19f9-2+b1_amd64.deb'
  'libx265-215|pool/main/x/x265/libx265-215_4.1-2_amd64.deb'
  'libjxl0.11|pool/main/j/jpeg-xl/libjxl0.11_0.11.2-0.1~deb13u2_amd64.deb'
  'librav1e0.7|pool/main/r/rust-rav1e/librav1e0.7_0.7.1-9+b2_amd64.deb'
  'libsvtav1enc2|pool/main/s/svt-av1/libsvtav1enc2_2.3.0+dfsg-1_amd64.deb'
  'libaom3|pool/main/a/aom/libaom3_3.12.1-1+deb13u1_amd64.deb'
  'libvpx9|pool/main/libv/libvpx/libvpx9_1.15.0-2.1+deb13u1_amd64.deb'
  'libdav1d7|pool/main/d/dav1d/libdav1d7_1.5.1-1_amd64.deb'
  'libcodec2-1.2|pool/main/c/codec2/libcodec2-1.2_1.2.0-3_amd64.deb'
  'libvpl2|pool/main/libv/libvpl/libvpl2_2.14.0-1+b1_amd64.deb'
  'libzvbi0t64|pool/main/z/zvbi/libzvbi0t64_0.2.44-1_amd64.deb'
  'libxvidcore4|pool/main/x/xvidcore/libxvidcore4_1.3.7-1+b2_amd64.deb'
  'libsoxr0|pool/main/libs/libsoxr/libsoxr0_0.1.3-4+b2_amd64.deb'
  'libnuma1|pool/main/n/numactl/libnuma1_2.0.19-1_amd64.deb'
)

log() { printf '==> %s\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || { echo "Lipsește comanda: $1" >&2; exit 1; }; }

need curl; need tar; need dpkg-deb; need flatpak

mkdir -p "$BIN" "$CODECS" "$TMP"
trap 'rm -rf "$TMP"' EXIT

# 0) Quick-path: dacă totul e deja instalat, doar verifică/reaplică override-urile.
#    (rulează zilnic din timer, deci trebuie să fie rapid și fără download).
OVERRIDES=$(flatpak override --user --show "$APP" 2>/dev/null || true)
HAVE_CODECS=0
if [ -f "$CODECS/libavcodec.so.61.19.101" ] && [ -f "$CODECS/libx264.so.164" ]; then
  HAVE_CODECS=1
  [ -f "$MARKER" ] || printf '%s\n' "$VERSION" > "$MARKER"
fi
if [ -x "$BIN/ffmpeg" ] && [ "$HAVE_CODECS" = 1 ] && [ "$(cat "$MARKER" 2>/dev/null)" = "$VERSION" ]; then
  if printf '%s\n' "$OVERRIDES" | grep -qxF "FFMPEG_BIN=$BIN/ffmpeg" && \
     printf '%s\n' "$OVERRIDES" | grep -qxF "LD_LIBRARY_PATH=$CODECS"; then
    log 'Deja configurat — nimic de făcut.'
    exit 0
  fi
  log 'Fișierele există; reaplic doar override-urile Flatpak…'
  flatpak override --user --env=FFMPEG_BIN="$BIN/ffmpeg" --env=LD_LIBRARY_PATH="$CODECS" "$APP"
  exit 0
fi

# 1) ffmpeg static cu decoderele lipsă, folosit de serverul HLS al Stremio.
if [ ! -x "$BIN/ffmpeg" ]; then
  log 'Descarc ffmpeg static (John Van Sickle)…'
  curl -fsSL --retry 3 "$FF_URL" -o "$TMP/ffmpeg.tar.xz"
  tar -xJf "$TMP/ffmpeg.tar.xz" -C "$TMP"
  localdir=$(find "$TMP" -maxdepth 1 -type d -name 'ffmpeg-*-amd64-static' | head -1)
  [ -x "$localdir/ffmpeg" ] || { echo 'ffmpeg static nu a fost extras corect' >&2; exit 1; }
  install -m 755 "$localdir/ffmpeg" "$BIN/ffmpeg"
else
  log 'ffmpeg static existent — păstrez'
fi

# 2) Librării Debian ABI 61 pentru libmpv.
log 'Descarc/extrag librăriile codec Debian…'
for item in "${DEBS[@]}"; do
  name=${item%%|*}; path=${item#*|}
  deb="$TMP/$name.deb"
  curl -fsSL --retry 3 "https://deb.debian.org/debian/$path" -o "$deb"
  dpkg-deb -x "$deb" "$TMP/root"
done

# 3) Copiez doar librările, fără libc/glib/cairo etc. (altfel GTK4 din Flatpak se strică).
find "$TMP/root/usr/lib/x86_64-linux-gnu" -maxdepth 1 -type f -exec cp -n {} "$CODECS/" \; 2>/dev/null || true
cd "$CODECS"
rm -f libc.so.6 ld-linux-x86-64.so.2 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 \
      libgcc_s.so.1 libstdc++.so.6 libanl.so.1 libBrokenLocale.so.1 libmvec.so.1 \
      libnsl.so.1 libresolv.so.2 libutil.so.1 libthread_db.so.1 libc_malloc_debug.so.0 \
      libmemusage.so libpcprofile.so libz.so.* liblzma.so.* libxml2.so.* \
      libglib-2.0.so.* libgobject-2.0.so.* libgmodule-2.0.so.* libgthread-2.0.so.* \
      libgio-2.0.so.* libcairo.so.* librsvg-2.so.* libwebp.so.* libwebpmux.so.* \
      libva.so.* 2>/dev/null || true
rm -rf gio glib-2.0 gconv

# 4) Symlink-uri SONAME (libvpx.so.9, libaom.so.3, …).
python3 - <<'PY'
import os, re
for f in os.listdir('.'):
    m = re.search(r'(\.so\.\d+)\.\d+(?:\.\d+)*$', f)
    if m and not os.path.exists(f[:-len(m.group(0))] + m.group(1)):
        os.symlink(f, f[:-len(m.group(0))] + m.group(1))
PY

# 5) Persistă env-ul doar pentru Stremio.
log 'Setează override-urile Flatpak…'
flatpak override --user \
  --env=FFMPEG_BIN="$BIN/ffmpeg" \
  --env=LD_LIBRARY_PATH="$CODECS" \
  "$APP"
printf '%s\n' "$VERSION" > "$MARKER"

log 'Gata. Repornește Stremio:  flatpak run '"$APP"
log 'Verificare:  flatpak run --command=python3 '"$APP"' ~/.var/app/'"$APP"'/bin/mpvcheck.py'
