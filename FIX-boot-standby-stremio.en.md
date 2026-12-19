# Dell Inspiron 3593 / Ubuntu 24.04: fixed UEFI boot, USB-wake standby, Stremio auto-next + Torrentio first

**Tested on:** Dell **Inspiron 3593** laptop (Intel Ice Lake), Ubuntu **24.04.5 LTS**,
kernel `6.8.0-155-generic`, **Secure Boot enabled** (lockdown),
Stremio **1.3.1** (Flatpak `com.stremio.Stremio`, GNOME runtime).

> **TL;DR (EN)** — Three independent problems, solved without a system upgrade:
> 1. **UEFI/GRUB boot** did not start directly: the menu with Ubuntu + Memory test
>    appeared and every option errored. Causes: the menu entry writes `recordfail` to
>    `grubenv` (the only disk write during boot; if it fails, GRUB stops with
>    "failure writing sector…"), and the menu shows for 15 s after any failed boot.
>    Fix: a stub that waits for root (15 × 1 s), then boots the **kernel directly**
>    (no menu, no disk writes) with 10 retries + previous-kernel fallback; installed
>    identically in `EFI/ubuntu/grub.cfg` and `EFI/BOOT/grub.cfg`.
>    No `grub-install` (Secure Boot).
> 2. **Standby** did not work: S3 is disabled by firmware (Dell/Ice Lake bug). Fix:
>    `s2idle` + USB wake (root hubs + Logitech receiver), touchpad and lid disabled as
>    wake sources, persisted via `wake-config.service` + udev rules.
> 3. **Stremio** did not auto-advance to the next episode and the addon order was not as
>    desired. Fix: `profile.settings.bingeWatching = true` (the actual
>    "Auto-play next episode") and `content_settings.items["Streams|…"].position` so
>    that **Torrentio = 0**.
>
> Companion scripts: `repara-boot-standby.sh` (root) and
> `repara-stremio-auto-next.sh` (user). Both idempotent, with backups.

---

## 1. UEFI / GRUB boot

### 1.1 Symptoms

- On restart it did not boot directly: the GRUB menu appeared with **Ubuntu** and
  **Memory test (memtest86+x64.efi)**, and every option produced an error: either
  `error: you need to load the kernel first` or
  `eroare: esec la scrierea sectorului … in „hd0”. Apăsați orice tastă pentru a continua...`
  ("failure writing sector … in hd0. Press any key to continue…").
- Sometimes it booted, sometimes not — typical for a `search --fs-uuid` that runs before
  the NVMe drive is visible at boot.

### 1.2 Cause

- The EFI stub (`EFI/ubuntu/grub.cfg`) loaded the generated menu
  `/boot/grub/grub.cfg`. Every `menuentry` calls `recordfail`, which **writes**
  `recordfail=1` to `/boot/grub/grubenv` — the only disk write during boot. If the write
  fails, GRUB prints `esec la scrierea sectorului … in "hd0"` and stops ("Press any key
  to continue…").
- After a failed boot, `recordfail=1` stays set, so Ubuntu shows the menu for **15 s**
  (`GRUB_RECORDFAIL_TIMEOUT=15`) instead of booting directly.
- The **Memory test** entry loads `/boot/memtest86+x64.efi`, which is **unsigned** — under
  Secure Boot GRUB refuses to load it (normal error, not a defect).
- The signed chain is intact: `shimx64.efi` and `grubx64.efi` on the ESP are identical to
  the ones from the signed packages (`shim-signed`, `grub-efi-amd64-signed`), the kernel
  is Canonical-signed. With **Secure Boot enabled** you do not run an unsigned
  `grub-install` — only `grub.cfg` is changed, the signed components stay untouched.

### 1.3 Fix

A stub that boots the **kernel directly** (no menu, no disk writes), identical in both EFI
paths:

- searches root by UUID, with **15 retries × `sleep 1`** (the NVMe can be slow at
  boot; errors printed by `search` during the wait are harmless);
- fallback 1: searches for `/boot/grub/grub.cfg` on any filesystem;
- fallback 2: the known partition `(hd0,gpt2)`;
- direct boot with `/boot/vmlinuz` + `/boot/initrd.img` (symlinks to the latest kernel)
  with **10 retries** and `sleep` (built into GRUB EFI) — it never touches
  `grubenv`/`recordfail`;
- if the current kernel fails, it tries the **previous kernel** (`/boot/vmlinuz.old` +
  `/boot/initrd.img.old`, 3 retries);
- only if everything fails, it loads the classic generated menu (`configfile`).

**Permanence:** the stub lives on the ESP and is untouched by reboots, kernel updates
(the `/boot/vmlinuz` / `/boot/initrd.img` symlinks are updated by `update-grub`) or by
`update-grub`. The only thing that can overwrite it is `grub-install` (run by the
`grub-efi-amd64-signed` postinst on upgrades) — then GRUB would revert to the classic
menu. That is why the script also installs a **guard**: `/etc/boot-direct/grub.cfg`
(root-only copy of the stub), `boot-direct-guard.service` (runs at boot) and
`boot-direct-guard.path` (watches both `grub.cfg` files on the ESP and restores the stub
as soon as they are modified).

```bash
# apply everything (stub + mem_sleep + wake), with backup:
./repara-boot-standby.sh       # re-executes itself through sudo
```

The stub written by the script (the UUID is detected automatically with
`findmnt -no UUID /`):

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

Machine-specific values (root UUID, EFI partition) are **not** included in the docs.
The script detects them automatically:

```bash
ROOT_UUID=$(findmnt -no UUID /)
ESP=$(findmnt -no TARGET /boot/efi || findmnt -no TARGET /efi)
```

Check the boot order with:

```bash
efibootmgr | grep -E 'BootCurrent|BootOrder'
```

Menu/prompt: `GRUB_TIMEOUT=0` + `GRUB_TIMEOUT_STYLE=hidden`, and `recordfail` is not set
→ direct boot, no menu.

### 1.4 Verification

```bash
sudo grub-script-check /boot/efi/EFI/ubuntu/grub.cfg
sudo grub-script-check /boot/efi/EFI/BOOT/grub.cfg
efibootmgr | grep -E 'BootCurrent|BootOrder'
systemctl --failed --no-legend        # empty
```

Risk-free boot test: QEMU with OVMF + Secure Boot, the real disk attached through a
copy-on-write overlay (writes go to the overlay, the disk stays untouched) → the kernel
boots directly, no menu.

---

## 2. Standby + wake from keyboard/mouse

### 2.1 Symptoms

- The laptop entered standby but **did not wake** from keyboard/mouse.
- Sometimes it woke up by itself (the ELAN touchpad or the lid as a spurious wake source).

### 2.2 Cause

- **S3 (`deep`) is disabled by firmware** on this model (Dell / Ice Lake bug): it enters
  and stays stuck. The stable solution is **`s2idle`**.
- USB wake was disabled on the root hubs and on the Logitech receiver.
- The I2C touchpad and the lid were spurious wake sources.

### 2.3 Fix

- `mem_sleep_default=s2idle` in `/etc/default/grub` (persistent after update-grub);
- `/usr/local/sbin/wake-config.sh` + `wake-config.service` (oneshot, at boot) which
  applies idempotently:
  - `wakeup=enabled` on `usb1`, `usb2` and on the `046d:c534` receiver;
  - `wakeup=disabled` on the `DELL0979:00` touchpad and the `PNP0C0D:00` lid;
  - `echo s2idle > /sys/power/mem_sleep`;
  - `XHC` enabled in `/proc/acpi/wakeup` if it is disabled.
- udev rules:
  - `90-usb-wakeup-logitech.rules` — root hubs + receiver;
  - `91-i2c-touchpad-wake.rules` — touchpad without wake.

```bash
systemctl is-enabled wake-config.service   # enabled
systemctl is-active  wake-config.service   # active
cat /sys/power/mem_sleep                   # [s2idle] deep
```

### 2.4 Verification

```bash
# before suspend, note the time; after wake:
journalctl -b -o short-iso | grep -iE 'PM: suspend|PM: resume' | tail
cat /sys/power/pm_wakeup_irq
```

Real test: slept ~24 s and woke on keyboard/mouse input (`pm_wakeup_irq=9`).

---

## 3. Stremio: auto-next + Torrentio first

### 3.1 Symptoms

- At the end of an episode, Stremio **did not jump** automatically to the next one.
- In the stream list, **Torrentio was not first** (the order differed from the desired one).

### 3.2 Cause

- Auto-next is controlled by `profile.settings.bingeWatching` — exactly the
  **"Auto-play next episode"** option. In the bundle: on the `ended` event, if
  `bingeWatching` is `true`, the app navigates straight to `nextVideo.deepLinks.player`.
  The stream used must have `behaviorHints.bingeGroup` (Torrentio has it).
- Stream order = `content_settings.items["Streams|<url>"].position`, sorted by
  `serialize_meta_details.rs` via `addon_position(Streams, addon)`. It is not enough to
  change the order in `profile.addons`. `stream_presets` was empty, so nothing overrode it.
- The Stremio server **did not have** `premiumPrefs.catalogWeights` saved → the local
  change is not rewritten on `ProfileChanged`.

### 3.3 Fix

```bash
./repara-stremio-auto-next.sh     # as a user, NOT with sudo
```

The script:
1. stops Stremio and makes a full backup (sqlite + `-wal` + `-shm`);
2. sets `profile.settings.bingeWatching = true`;
3. moves `torrentio.strem.fun` to `position = 0`, reindexes the rest and sets
   `weight_ids = position + 1`;
4. `PRAGMA wal_checkpoint(TRUNCATE)`, verifies the read-back, restarts Stremio.

Values are **UTF-16LE** JSON in `ItemTable(key TEXT UNIQUE, value BLOB)`.
Resulting order:

```
pos=0 w=1 torrentio.strem.fun
pos=1 w=2 comet.feels.legal
pos=2 w=3 meteorfortheweebs.midnightignite.me
pos=3 w=4 …webstreamrmbg.baby-beamup.club
pos=4 w=5 streailer.elfhosted.com
```

### 3.4 Verification

```bash
# after restarting Stremio, the order must persist:
# (the script prints the read-back automatically)
grep -a bingeWatching  ~/.var/app/com.stremio.Stremio/data/stremio/storage/*/*/LocalStorage/localstorage.sqlite3
```

Practical test: open a series, play a **Torrentio** episode until the end → it should
advance to the next one by itself. In the stream list, the **Torrentio** group must be
first.

### 3.5 Bonus: OpenCode without autostart

If OpenCode started automatically at login, remove the autostart entry:

```bash
rm -f ~/.config/autostart/ai.opencode.desktop.desktop
```

---

## 4. Revert

```bash
# Boot + standby (backups: /var/backups/boot-standby-<timestamp>/ when the script runs,
# or /var/backups/boot-direct-<timestamp>/ when applied manually;
# the guard is backed up in /var/backups/boot-guard-<timestamp>/)
# IMPORTANT: stop the guard before restoring the old grub.cfg on the ESP!
sudo systemctl disable --now boot-direct-guard.path boot-direct-guard.service
sudo rm -f /usr/local/sbin/boot-direct-guard.sh \
           /etc/systemd/system/boot-direct-guard.service \
           /etc/systemd/system/boot-direct-guard.path \
           /etc/boot-direct/grub.cfg
sudo rmdir /etc/boot-direct 2>/dev/null || true
sudo systemctl daemon-reload
# file names: EFI_ubuntu.grub.cfg / EFI_BOOT.grub.cfg (script)
#             EFI_ubuntu_grub.cfg / EFI_BOOT_grub.cfg (manual)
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

> **Warning:** do not run `grub-install` with Secure Boot enabled — it rewrites unsigned
> components and can block boot. Change only `grub.cfg` + `/etc/default/grub`.
