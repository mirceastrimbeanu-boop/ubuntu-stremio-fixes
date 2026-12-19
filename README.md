# Ubuntu 24.04 — UEFI boot, `s2idle` standby + USB wake, Stremio fixes

A collection of fixes tested on **Ubuntu 24.04.5 LTS** with **Secure Boot enabled**
(Dell Inspiron 3593, Intel Ice Lake, kernel 6.8). Each problem has diagnosis, fix,
verification and revert instructions, in Romanian and English.

## Fixes

| Fix | Documentation | Script(s) |
|---|---|---|
| **UEFI/GRUB boot** fails with *"you need to load the kernel first"* | `FIX-boot-standby-stremio.md` (RO) · `FIX-boot-standby-stremio.en.md` (EN) | `repara-boot-standby.sh` |
| **Standby** does not wake from keyboard/mouse | same article, section 2 | `repara-boot-standby.sh` |
| **Stremio**: auto-play next episode + Torrentio first in the stream list | same article, section 3 | `repara-stremio-auto-next.sh` |
| **Stremio movies**: *"stream failed to load"* | `FIX-filme-stremio.md` (RO) · `FIX-filme-stremio.en.md` (EN) | `repara-filme-stremio.sh` |
| **Stremio trailers** do not play | `FIX-trailere-stremio.md` (RO) · `FIX-trailere-stremio.en.md` (EN) | `repara-trailere-stremio.sh` |

## Quick start

```bash
git clone https://github.com/<user>/ubuntu-stremio-fixes.git
cd ubuntu-stremio-fixes
```

### 1. Boot + standby (root, idempotent, with backup)

```bash
./repara-boot-standby.sh          # re-executes itself through sudo
sudo reboot                       # validate the boot
```

The script also installs a guard (`boot-direct-guard.service` + `.path`) that restores
the direct-boot stub if `grub-install` (e.g. a `grub-efi-amd64-signed` upgrade)
overwrites it; the reference copy is `/etc/boot-direct/grub.cfg`.

Verification:

```bash
efibootmgr | grep -E 'BootCurrent|BootOrder'
systemctl status wake-config.service --no-pager
cat /sys/power/mem_sleep          # [s2idle] deep
```

### 2. Stremio auto-next + Torrentio first (user, no sudo)

```bash
./repara-stremio-auto-next.sh     # stops/restarts Stremio
```

### 3. Stremio movies / trailers

```bash
./repara-filme-stremio.sh                         # user, Flatpak overrides
sudo ./repara-trailere-stremio.sh                 # root, patches the shell binary
```

See the respective `FIX-*.md` files for details.

## Customization

- **Touchpad**: `wake-config.sh` disables wake on `i2c-DELL0979:00`. On another model,
  replace the name (see `ls /sys/bus/i2c/devices/*/name`) or remove the line — if the
  node does not exist, the operation is ignored automatically.
- **Wireless receiver**: detected by `046d:c534`; change `idVendor`/`idProduct` for a
  different receiver.
- **UUID / EFI partition**: not hardcoded; the script reads them with
  `findmnt -no UUID /` and `findmnt -no TARGET /boot/efi`.

## Safety

> **Do not run `grub-install` with Secure Boot enabled** — it rewrites unsigned
> components and can block boot. Only `grub.cfg` + `/etc/default/grub` are modified,
> while the signed components (`shimx64.efi`, `grubx64.efi`) remain untouched.

All scripts create backups before changing anything:

- boot/standby → `/var/backups/boot-standby-<timestamp>/`
- boot guard → `/var/backups/boot-guard-<timestamp>/`
- Stremio → `~/backup-stremio-<timestamp>/`

## Revert

See section **4. Revert** in `FIX-boot-standby-stremio.md` (RO) or
`FIX-boot-standby-stremio.en.md` (EN). For movies/trailers, see the `Revert` section of
each `FIX-*.md`.

## Contributing

Issues and pull requests are welcome. Please read
[CONTRIBUTING.md](CONTRIBUTING.md) first — in particular the **privacy rule** (no
personal data in issues, docs or scripts).

## License

MIT — see [LICENSE](LICENSE).
