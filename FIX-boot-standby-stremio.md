# Dell Inspiron 3593 / Ubuntu 24.04: boot UEFI reparat, standby cu trezire USB, Stremio auto-next + Torrentio primul

**Testat pe:** laptop Dell **Inspiron 3593** (Intel Ice Lake), Ubuntu **24.04.5 LTS**,
kernel `6.8.0-155-generic`, **Secure Boot activ** (lockdown),
Stremio **1.3.1** (Flatpak `com.stremio.Stremio`, runtime GNOME).

> **TL;DR (RO)** — Trei probleme independente, rezolvate fără upgrade de sistem:
> 1. **Boot UEFI/GRUB** nu porni direct: apărea meniul cu Ubuntu + Memory test și
>    eroare la fiecare opțiune. Cauze: intrarea din meniu scrie `recordfail` în `grubenv`
>    (singura scriere pe disc din boot; dacă eșuează, GRUB se oprește cu „esec la scrierea
>    sectorului…"), iar meniul apare 15 s după orice boot eșuat. Fix: stub care așteaptă
>    root-ul (15 × 1 s), apoi bootează **direct kernelul** (fără meniu, fără scrieri pe
>    disc) cu 10 reîncercări + fallback pe kernelul anterior; instalat identic în
>    `EFI/ubuntu/grub.cfg` și `EFI/BOOT/grub.cfg`. Fără `grub-install` (Secure Boot).
> 2. **Standby** nu funcționa: S3 e anulat de firmware (bug Dell/Ice Lake). Fix:
>    `s2idle` + trezire pe USB (root hubs + receiver Logitech), touchpad și lid
>    dezactivate ca sursă de wake, persistat prin `wake-config.service` + reguli udev.
> 3. **Stremio** nu trecea la episodul următor și ordinea addon-urilor nu era cea dorită.
>    Fix: `profile.settings.bingeWatching = true` (exact „Auto-play next episode") și
>    `content_settings.items["Streams|…"].position` astfel încât **Torrentio = 0**.
>
> Scripturi însoțitoare: `repara-boot-standby.sh` (root) și
> `repara-stremio-auto-next.sh` (utilizator). Ambele idempotente, cu backup.

---

## 1. Boot UEFI / GRUB

### 1.1 Simptome

- La restart nu boota direct: apărea meniul GRUB cu **Ubuntu** și **Memory test
  (memtest86+x64.efi)**, iar la fiecare opțiune apărea o eroare: fie
  `error: you need to load the kernel first`, fie
  `eroare: esec la scrierea sectorului … in „hd0”. Apăsați orice tastă pentru a continua...`.
- Uneori pornea, alteori nu — tipic pentru un `search --fs-uuid` care rulează înainte
  ca NVMe-ul să fie vizibil la pornire.

### 1.2 Cauză

- Stub-ul EFI (`EFI/ubuntu/grub.cfg`) încărca meniul generat `/boot/grub/grub.cfg`.
  Fiecare `menuentry` apelează `recordfail`, care **scrie** `recordfail=1` în
  `/boot/grub/grubenv` — singura scriere pe disc din timpul boot-ului. Dacă scrierea
  eșuează, GRUB afișează `esec la scrierea sectorului … in „hd0”` și se oprește
  („Apăsați orice tastă pentru a continua…”).
- După un boot eșuat, `recordfail=1` rămâne setat, deci Ubuntu afișează meniul
  **15 s** (`GRUB_RECORDFAIL_TIMEOUT=15`) în loc să booteze direct.
- Intrarea **Memory test** încarcă `/boot/memtest86+x64.efi`, care e **nesemnat** — sub
  Secure Boot GRUB refuză să-l încarce (eroare normală, nu e o defecțiune).
- Lanțul semnat e în regulă: `shimx64.efi` și `grubx64.efi` de pe ESP sunt identice cu
  cele din pachetele semnate (`shim-signed`, `grub-efi-amd64-signed`), kernelul e semnat
  Canonical. Cu **Secure Boot activ** nu se rulează `grub-install` nesemnat — se modifică
  doar `grub.cfg`, componentele semnate rămân neatinse.

### 1.3 Fix

Stub care bootează **direct** kernelul (fără meniu, fără scrieri pe disc), identic în
ambele căi EFI:

- caută root după UUID, cu **15 reîncercări × `sleep 1`** (NVMe-ul poate fi lent la
  pornire; erorile afișate de `search` în timpul așteptării sunt inofensive);
- fallback 1: caută fișierul `/boot/grub/grub.cfg` pe orice filesystem;
- fallback 2: partiția cunoscută `(hd0,gpt2)`;
- boot direct cu `/boot/vmlinuz` + `/boot/initrd.img` (symlink-uri către ultimul kernel),
  cu **10 reîncercări** și `sleep` (încorporat în GRUB EFI) — nu atinge `grubenv`/`recordfail`;
- dacă kernelul curent eșuează, încearcă **kernelul anterior** (`/boot/vmlinuz.old` +
  `/boot/initrd.img.old`, 3 reîncercări);
- doar dacă totul eșuează, încarcă meniul clasic generat (`configfile`).

**Permanență:** stub-ul stă pe ESP și nu e atins de reboot-uri, actualizări de kernel
(symlink-urile `/boot/vmlinuz` / `/boot/initrd.img` sunt actualizate de `update-grub`)
sau de `update-grub`. Singura situație care îl poate suprascrie este `grub-install`
(rulat de postinst-ul `grub-efi-amd64-signed` la upgrade-uri) — atunci GRUB ar reveni la
meniul clasic. De aceea scriptul instalează și o **pază automată**:
`/etc/boot-direct/grub.cfg` (copia root-only a stub-ului), `boot-direct-guard.service`
(rulează la boot) și `boot-direct-guard.path` (urmărește ambele `grub.cfg` de pe ESP și
reface stub-ul imediat ce e modificat).

```bash
# aplică tot (stub + mem_sleep + wake), cu backup:
./repara-boot-standby.sh       # se re-execută singur prin sudo
```

Stub-ul scris de script (UUID-ul se detectează automat cu `findmnt -no UUID /`):

```grub
set root_ok=
set root=

for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  if search --no-floppy --fs-uuid --set=root <ROOT_UUID>; then
    if [ -f ($root)/boot/vmlinuz ]; then
      set root_ok=1
      break
    fi
  fi
  sleep 1
done

if [ -z "$root_ok" ]; then
  if search --no-floppy --file --set=root /boot/grub/grub.cfg; then
    if [ -f ($root)/boot/vmlinuz ]; then
      set root_ok=1
    fi
  fi
fi
if [ -z "$root_ok" ]; then
  if [ -f (hd0,gpt2)/boot/vmlinuz ]; then
    set root=(hd0,gpt2)
    set root_ok=1
  fi
fi

if [ -n "$root_ok" ]; then
  set prefix=($root)/boot/grub
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if linux ($root)/boot/vmlinuz root=UUID=<ROOT_UUID> ro quiet splash \
             pci=noaer pcie_aspm=off mem_sleep_default=s2idle; then
      if initrd ($root)/boot/initrd.img; then
        boot
      fi
    fi
    sleep 1
  done
  if [ -f ($root)/boot/vmlinuz.old ]; then
    for i in 1 2 3; do
      if linux ($root)/boot/vmlinuz.old root=UUID=<ROOT_UUID> ro quiet splash \
               pci=noaer pcie_aspm=off mem_sleep_default=s2idle; then
        if initrd ($root)/boot/initrd.img.old; then
          boot
        fi
      fi
      sleep 1
    done
  fi
  if [ -f ($root)/boot/grub/grub.cfg ]; then
    configfile ($root)/boot/grub/grub.cfg
  fi
fi
echo "EROARE: nu am putut incarca sistemul root ($root). Reporniti sau verificati discul."
```

Valorile specifice mașinii (UUID root, partiția EFI) **nu se pun în documentație**.
Scriptul le detectează automat:

```bash
ROOT_UUID=$(findmnt -no UUID /)
ESP=$(findmnt -no TARGET /boot/efi || findmnt -no TARGET /efi)
```

Verifică ordinea de boot cu:

```bash
efibootmgr | grep -E 'BootCurrent|BootOrder'
```

Meniu/prompt: `GRUB_TIMEOUT=0` + `GRUB_TIMEOUT_STYLE=hidden`, iar `recordfail` nu e setat
→ boot direct, fără meniu.

### 1.4 Verificare

```bash
sudo grub-script-check /boot/efi/EFI/ubuntu/grub.cfg
sudo grub-script-check /boot/efi/EFI/BOOT/grub.cfg
efibootmgr | grep -E 'BootCurrent|BootOrder'
systemctl --failed --no-legend        # gol
```

Test de boot fără riscuri: QEMU cu OVMF + Secure Boot, discul real atașat printr-un
overlay copy-on-write (scrierile merg în overlay, discul rămâne neatins) → kernelul
pornește direct, fără meniu.

---

## 2. Standby + trezire din tastatură/mouse

### 2.1 Simptome

- Laptopul intra în standby, dar **nu se trezea** din tastatură/mouse.
- Uneori se trezea singur (touchpad-ul ELAN sau lid-ul ca sursă falsă de wake).

### 2.2 Cauză

- **S3 (`deep`) e anulat de firmware** pe acest model (bug Dell / Ice Lake): intră și
  rămâne blocat. Soluția stabilă e **`s2idle`**.
- Trezirea USB era dezactivată pe root hubs și pe receiver-ul Logitech.
- Touchpad-ul I2C și lid-ul erau surse de wake spurii.

### 2.3 Fix

- `mem_sleep_default=s2idle` în `/etc/default/grub` (persistent după update-grub);
- `/usr/local/sbin/wake-config.sh` + `wake-config.service` (oneshot, la boot) care
  aplică idempotent:
  - `wakeup=enabled` pe `usb1`, `usb2` și pe receiver-ul `046d:c534`;
  - `wakeup=disabled` pe touchpad `DELL0979:00` și lid `PNP0C0D:00`;
  - `echo s2idle > /sys/power/mem_sleep`;
  - `XHC` activat în `/proc/acpi/wakeup` dacă e dezactivat.
- reguli udev:
  - `90-usb-wakeup-logitech.rules` — root hubs + receiver;
  - `91-i2c-touchpad-wake.rules` — touchpad fără wake.

```bash
systemctl is-enabled wake-config.service   # enabled
systemctl is-active  wake-config.service   # active
cat /sys/power/mem_sleep                   # [s2idle] deep
```

### 2.4 Verificare

```bash
# înainte de suspend, notează ora; după trezire:
journalctl -b -o short-iso | grep -iE 'PM: suspend|PM: resume' | tail
cat /sys/power/pm_wakeup_irq
```

Test real: s-a dormit ~24 s și trezirea a venit la input de tastatură/mouse
(`pm_wakeup_irq=9`).

---

## 3. Stremio: auto-next + Torrentio primul

### 3.1 Simptome

- La finalul unui episod, Stremio **nu sărea** automat la următorul.
- În lista de stream-uri, **Torrentio nu era primul** (ordinea diferă de cea dorită).

### 3.2 Cauză

- Auto-next e controlat de `profile.settings.bingeWatching` — exact opțiunea
  **„Auto-play next episode"**. În bundle: la evenimentul `ended`, dacă `bingeWatching`
  e `true`, aplicația navighează direct la `nextVideo.deepLinks.player`.
  Streaming-ul folosit trebuie să aibă `behaviorHints.bingeGroup` (Torrentio îl are).
- Ordinea stream-urilor = `content_settings.items["Streams|<url>"].position`, sortată de
  `serialize_meta_details.rs` prin `addon_position(Streams, addon)`. Nu e suficient să
  schimbi ordinea în `profile.addons`. `stream_presets` era gol, deci nu suprascria nimic.
- Serverul Stremio **nu avea** `premiumPrefs.catalogWeights` salvat → modificarea locală
  nu e rescrisă la `ProfileChanged`.

### 3.3 Fix

```bash
./repara-stremio-auto-next.sh     # ca utilizator, NU cu sudo
```

Scriptul:
1. oprește Stremio și face backup complet (sqlite + `-wal` + `-shm`);
2. setează `profile.settings.bingeWatching = true`;
3. mută `torrentio.strem.fun` pe `position = 0`, reindexează restul și pune
   `weight_ids = position + 1`;
4. `PRAGMA wal_checkpoint(TRUNCATE)`, verifică read-back, repornește Stremio.

Valorile sunt JSON **UTF-16LE** în `ItemTable(key TEXT UNIQUE, value BLOB)`.
Ordinea finală obținută:

```
pos=0 w=1 torrentio.strem.fun
pos=1 w=2 comet.feels.legal
pos=2 w=3 meteorfortheweebs.midnightignite.me
pos=3 w=4 …webstreamrmbg.baby-beamup.club
pos=4 w=5 streailer.elfhosted.com
```

### 3.4 Verificare

```bash
# după repornirea Stremio, ordinea trebuie să persiste:
# (scriptul afișează automat read-back-ul)
grep -a bingeWatching  ~/.var/app/com.stremio.Stremio/data/stremio/storage/*/*/LocalStorage/localstorage.sqlite3
```

Test practic: deschide un serial, redă un episod **Torrentio** până la final → trebuie să
treacă singur la următorul. În lista de stream-uri, grupul **Torrentio** trebuie să fie
primul.

### 3.5 Bonus: OpenCode fără autostart

Dacă OpenCode pornea automat la login, șterge intrarea din autostart:

```bash
rm -f ~/.config/autostart/ai.opencode.desktop.desktop
```

---

## 4. Revert

```bash
# Boot + standby (backup-uri: /var/backups/boot-standby-<timestamp>/ la rularea
# scriptului, sau /var/backups/boot-direct-<timestamp>/ la aplicarea manuală;
# guard-ul din /var/backups/boot-guard-<timestamp>/)
# IMPORTANT: oprește pază înainte de a restaura grub.cfg vechi pe ESP!
sudo systemctl disable --now boot-direct-guard.path boot-direct-guard.service
sudo rm -f /usr/local/sbin/boot-direct-guard.sh \
           /etc/systemd/system/boot-direct-guard.service \
           /etc/systemd/system/boot-direct-guard.path \
           /etc/boot-direct/grub.cfg
sudo rmdir /etc/boot-direct 2>/dev/null || true
sudo systemctl daemon-reload
# nume fișiere: EFI_ubuntu.grub.cfg / EFI_BOOT.grub.cfg (script)
#               EFI_ubuntu_grub.cfg / EFI_BOOT_grub.cfg (manual)
sudo cp -a /var/backups/boot-standby-*/EFI_ubuntu.grub.cfg /boot/efi/EFI/ubuntu/grub.cfg
sudo cp -a /var/backups/boot-standby-*/EFI_BOOT.grub.cfg   /boot/efi/EFI/BOOT/grub.cfg
sudo cp -a /var/backups/boot-standby-*/grub.default        /etc/default/grub
sudo update-grub
sudo systemctl disable --now wake-config.service
sudo rm -f /usr/local/sbin/wake-config.sh \
           /etc/systemd/system/wake-config.service \
           /etc/udev/rules.d/90-usb-wakeup-logitech.rules \
           /etc/udev/rules.d/91-i2c-touchpad-wake.rules
sudo udevadm control --reload-rules

# Stremio
flatpak kill com.stremio.Stremio
cp -a ~/backup-stremio-*/localstorage.sqlite3* \
      ~/.var/app/com.stremio.Stremio/data/stremio/storage/*/*/LocalStorage/
flatpak run com.stremio.Stremio
```

> **Atenție:** nu rula `grub-install` cu Secure Boot activ — rescrie componente
> nesemnate și boot-ul poate fi blocat. Modifică doar `grub.cfg` + `/etc/default/grub`.
