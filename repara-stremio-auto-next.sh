#!/usr/bin/env bash
# Stremio Flatpak — activează „Auto-play next episode" și pune Torrentio primul
# în lista de stream-uri, direct în LocalStorage (fără să depindă de UI).
#
# Ce face:
#   - oprește Stremio, face backup complet la LocalStorage;
#   - în `profile.settings` setează `bingeWatching = true` (Auto-play next episode);
#   - în `content_settings.items["Streams|<url>"].position` mută Torrentio pe 0 și
#     reindexează restul; actualizează `weight_ids` = position + 1;
#   - face WAL checkpoint(TRUNCATE), verifică read-back și repornește Stremio.
#
# Rulare ca utilizator (NU root), cu Stremio pornit sau oprit — scriptul îl oprește.
# Idempotent. Backup-ul permite revert.
set -euo pipefail

APP=com.stremio.Stremio
DATA="$HOME/.var/app/$APP/data/stremio/storage"

log() { printf '==> %s\n' "$*"; }
die() { printf 'EROARE: %s\n' "$*" >&2; exit 1; }

command -v flatpak >/dev/null || die "flatpak lipsește"
command -v python3 >/dev/null || die "python3 lipsește"
command -v sqlite3 >/dev/null || true

# 1) Găsește LocalStorage (calea cu hash poate varia între versiuni)
LS_DB=$(find "$DATA" -type f -name localstorage.sqlite3 -print -quit 2>/dev/null || true)
[ -n "$LS_DB" ] || die "nu găsesc localstorage.sqlite3 în $DATA"
LS_DIR=$(dirname "$LS_DB")
log "DB: $LS_DB"

# 2) Oprește Stremio
log "opresc Stremio…"
flatpak kill "$APP" >/dev/null 2>&1 || true
pkill -f "/app/libexec/stremio/stremio" 2>/dev/null || true
pkill -f "/app/libexec/stremio/server.js" 2>/dev/null || true
for i in $(seq 1 20); do
  if ! pgrep -f "/app/libexec/stremio/(stremio|server.js)" >/dev/null 2>&1; then break; fi
  sleep 0.5
done
pgrep -f "/app/libexec/stremio/(stremio|server.js)" >/dev/null 2>&1 && die "Stremio nu s-a oprit"
sleep 1

# 3) Backup complet (sqlite + wal + shm)
STAMP=$(date +%Y%m%d-%H%M%S)
BK="$HOME/backup-stremio-$STAMP"
mkdir -p "$BK"
cp -a "$LS_DIR"/localstorage.sqlite3* "$BK"/ 2>/dev/null || cp -a "$LS_DB" "$BK"/
log "backup: $BK"

# 4) Editează DB
python3 - "$LS_DB" <<'PY'
import sqlite3, json, sys

db = sys.argv[1]
con = sqlite3.connect(db, timeout=10)
cur = con.cursor()

def get(key):
    row = cur.execute("SELECT value FROM ItemTable WHERE key=?", (key,)).fetchone()
    if not row:
        return None
    return bytes(row[0]).decode('utf-16-le')

def put(key, obj):
    raw = json.dumps(obj, ensure_ascii=False, separators=(',', ':'))
    cur.execute("UPDATE ItemTable SET value=? WHERE key=?", (raw.encode('utf-16-le'), key))

# --- profile: bingeWatching = true ---
profile = json.loads(get('profile'))
settings = profile.setdefault('settings', {})
before = settings.get('bingeWatching')
settings['bingeWatching'] = True
put('profile', profile)
print(f"bingeWatching: {before!r} -> True")

# --- content_settings: Torrentio pe poziția 0 ---
cs = json.loads(get('content_settings'))
items = cs.get('items', {})
weight_ids = cs.setdefault('weight_ids', {})
streams = {k: v for k, v in items.items() if k.startswith('Streams|')}
if not streams:
    raise SystemExit("nu există intrări Streams| în content_settings")

torrentio = [k for k in streams if 'torrentio.strem.fun' in k]
if len(torrentio) != 1:
    raise SystemExit(f"mă așteptam la exact un Torrentio, am găsit {len(torrentio)}: {torrentio}")
tkey = torrentio[0]
others = sorted([k for k in streams if k != tkey],
                key=lambda k: streams[k].get('position', 0))
order = [tkey] + others

for i, k in enumerate(order):
    items[k]['position'] = i
    weight_ids[k] = i + 1
cs['items'] = items
put('content_settings', cs)

con.commit()
cur.execute("PRAGMA wal_checkpoint(TRUNCATE)")
con.commit()

# read-back
cs2 = json.loads(bytes(cur.execute(
    "SELECT value FROM ItemTable WHERE key='content_settings'").fetchone()[0]).decode('utf-16-le'))
p2 = json.loads(bytes(cur.execute(
    "SELECT value FROM ItemTable WHERE key='profile'").fetchone()[0]).decode('utf-16-le'))
ok = p2['settings'].get('bingeWatching') is True
for i, k in enumerate(order):
    ok = ok and cs2['items'][k]['position'] == i and cs2['weight_ids'][k] == i + 1
print("ordine Streams:")
for k in order:
    host = k[8:].split('/')[2]
    print(f"  pos={cs2['items'][k]['position']} w={cs2['weight_ids'][k]} {host}")
print("READ-BACK OK:", ok)
con.close()
if not ok:
    raise SystemExit(1)
PY

# 5) Repornește Stremio
log "pornesc Stremio…"
setsid flatpak run "$APP" >/dev/null 2>&1 &
sleep 8

# 6) Verificare finală (cu WAL)
sleep 2
TMP=$(mktemp -d)
cp -a "$LS_DIR"/localstorage.sqlite3* "$TMP"/ 2>/dev/null || cp -a "$LS_DB" "$TMP"/
python3 - "$TMP/localstorage.sqlite3" <<'PY'
import sqlite3, json, sys
con = sqlite3.connect(sys.argv[1], timeout=5)
cs = json.loads(bytes(con.execute(
    "SELECT value FROM ItemTable WHERE key='content_settings'").fetchone()[0]).decode('utf-16-le'))
rows = sorted((v.get('position'), cs.get('weight_ids', {}).get(k), k[8:].split('/')[2])
              for k, v in cs['items'].items() if k.startswith('Streams|'))
print("după repornire:")
for pos, w, host in rows:
    print(f"  pos={pos} w={w} {host}")
PY
rm -rf "$TMP"

log "GATA. Torrentio ar trebui să fie primul, iar auto-next activ."
log "Test: redă un episod Torrentio până la final -> trece singur la următorul."
log "Revert: oprește Stremio și copiază înapoi din $BK peste $LS_DIR/."
