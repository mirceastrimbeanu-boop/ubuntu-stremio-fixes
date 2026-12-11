# Ubuntu 24.04 — boot UEFI/GRUB, standby `s2idle` + trezire USB, Stremio auto-next

Reparații testate pe **Ubuntu 24.04.5 LTS** cu **Secure Boot activ** (laptop Dell
Inspiron 3593, Intel Ice Lake, kernel 6.8). Fiecare problemă are diagnostic, fix,
verificare și revert.

## Ce rezolvă

| Problemă | Fix |
|---|---|
| Boot UEFI/GRUB eșuează cu **„you need to load the kernel first"** | stub EFI robust: caută root după UUID cu 6 reîncercări, fallback pe fișier/partiție, boot direct de urgență |
| Laptopul **nu iese din standby** / nu se trezește din tastatură-mouse | `s2idle` + wake pe USB (root hubs + receiver Logitech); touchpad/lid fără wake |
| **Stremio** nu trece automat la episodul următor | `profile.settings.bingeWatching = true` („Auto-play next episode") |
| **Torrentio** nu e primul în lista de stream-uri | `content_settings.items["Streams|…"].position = 0` |

## Conținut

| Fișier | Rol |
|---|---|
| `FIX-boot-standby-stremio.md` | articolul complet (cauze, fix, verificare, revert) |
| `repara-boot-standby.sh` | aplică stub EFI + `mem_sleep_default=s2idle` + `wake-config.service` + reguli udev (root, idempotent, backup) |
| `repara-stremio-auto-next.sh` | setează `bingeWatching` și mută Torrentio pe poziția 0 (utilizator, idempotent, backup) |

## Utilizare rapidă

```bash
git clone https://github.com/<user>/ubuntu-boot-standby-stremio-fix.git
cd ubuntu-boot-standby-stremio-fix

# 1) boot + standby (se re-execută singur prin sudo)
./repara-boot-standby.sh

# 2) Stremio (ca utilizator, NU cu sudo; oprește/pornește Stremio)
./repara-stremio-auto-next.sh

# 3) reboot pentru validarea boot-ului
sudo reboot
```

Verificare rapidă:

```bash
efibootmgr | grep -E 'BootCurrent|BootOrder'
systemctl status wake-config.service --no-pager
cat /sys/power/mem_sleep          # [s2idle] deep
```

## Personalizare

- **Touchpad**: `wake-config.sh` dezactivează wake pe `i2c-DELL0979:00`. Pe alt model,
  înlocuiește numele (vezi `ls /sys/bus/i2c/devices/*/name`) sau elimină linia —
  dacă nodul nu există, operația e ignorată automat.
- **Receiver wireless**: se detectează după `046d:c534`; pentru alt receiver schimbă
  `idVendor`/`idProduct`.
- **UUID / partiție EFI**: nu sunt hardcodate; scriptul le ia cu
  `findmnt -no UUID /` și `findmnt -no TARGET /boot/efi`.

## Siguranță

> **Nu rula `grub-install` cu Secure Boot activ** — rescrie componente nesemnate și
> boot-ul poate fi blocat. Se modifică doar `grub.cfg` + `/etc/default/grub`, iar
> componentele semnate (`shimx64.efi`, `grubx64.efi`) rămân neatinse.

Ambele scripturi fac backup înainte de modificări:

- boot/standby → `/var/backups/boot-standby-<timestamp>/`
- Stremio → `~/backup-stremio-<timestamp>/`

## Revert

Vezi secțiunea **4. Revert** din `FIX-boot-standby-stremio.md`.

## Licență

MIT — vezi [LICENSE](LICENSE).
