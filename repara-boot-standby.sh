#!/usr/bin/env bash
# Dell Inspiron 3593 / Ubuntu 24.04 — repară boot-ul UEFI/GRUB și standby-ul cu trezire USB.
#
# Face, idempotent și cu backup:
#   1. stub EFI cu boot direct (fără meniu și fără scrieri pe disc): așteaptă
#      root-ul după UUID (15 reîncercări × 1 s) + 2 fallback-uri, apoi bootează
#      kernelul direct cu reîncercări (kernel curent + kernel anterior, iar ca
#      ultimă soluție meniul generat) în EFI/ubuntu/grub.cfg ȘI EFI/BOOT/grub.cfg;
#      + pază boot-direct-guard (service + path): dacă grub-install (ex. upgrade
#      grub-efi-amd64-signed) rescrie grub.cfg pe ESP, reface stub-ul automat;
#   2. mem_sleep_default=s2idle în /etc/default/grub + update-grub;
#   3. wake-config.sh + wake-config.service (s2idle, USB root hubs, receiver Logitech);
#   4. reguli udev: wake pe USB Logitech, fără wake pe touchpad ELAN.
#
# Nu rulează grub-install (ar rescrie componente nesemnate cu Secure Boot activ).
# Necesită root; se re-execută singur prin sudo dacă e nevoie.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi

log() { printf '==> %s\n' "$*"; }
die() { printf 'EROARE: %s\n' "$*" >&2; exit 1; }

STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP="/var/backups/boot-standby-$STAMP"
mkdir -p "$BACKUP"

ROOT_UUID=$(findmnt -no UUID /) || die "nu pot determina UUID-ul root"
ESP=$(findmnt -no TARGET /boot/efi 2>/dev/null || true)
[ -n "$ESP" ] || ESP=$(findmnt -no TARGET /efi 2>/dev/null || true)
[ -n "$ESP" ] || die "nu găsesc partiția EFI montată (/boot/efi sau /efi)"

log "root UUID = $ROOT_UUID"
log "ESP       = $ESP"
log "backup    = $BACKUP"

# ---------------------------------------------------------------------------
# 1) Stub EFI robust
# ---------------------------------------------------------------------------
STUB=$(cat <<EOF
# Stub EFI Ubuntu - boot direct robust (fara meniu, fara scrieri pe disc)
# 1) asteapta root-ul cu reincercari (NVMe poate fi lent la pornire)
# 2) boot direct kernel+initrd cu reincercari
# 3) doar daca nimic nu merge, incarca meniul clasic generat (grub.cfg)

set root_ok=
set root=

# 1) cauta root dupa UUID, cu reincercari (sleep este incorporat in GRUB EFI)
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  if search --no-floppy --fs-uuid --set=root $ROOT_UUID; then
    if [ -f (\$root)/boot/vmlinuz ]; then
      set root_ok=1
      break
    fi
  fi
  sleep 1
done

# 2) fallback: cauta fisierul grub.cfg pe orice filesystem
if [ -z "\$root_ok" ]; then
  if search --no-floppy --file --set=root /boot/grub/grub.cfg; then
    if [ -f (\$root)/boot/vmlinuz ]; then
      set root_ok=1
    fi
  fi
fi

# 3) fallback: partitia cunoscuta (root ext4)
if [ -z "\$root_ok" ]; then
  if [ -f (hd0,gpt2)/boot/vmlinuz ]; then
    set root=(hd0,gpt2)
    set root_ok=1
  fi
fi

if [ -n "\$root_ok" ]; then
  set prefix=(\$root)/boot/grub

  # boot direct, cu reincercari; /boot/vmlinuz si /boot/initrd.img sunt symlink-uri
  # catre ultimul kernel, deci merge si dupa update-uri de kernel
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if linux (\$root)/boot/vmlinuz root=UUID=$ROOT_UUID ro quiet splash pci=noaer pcie_aspm=off mem_sleep_default=s2idle; then
      if initrd (\$root)/boot/initrd.img; then
        boot
      fi
    fi
    sleep 1
  done

  # kernelul anterior, daca exista
  if [ -f (\$root)/boot/vmlinuz.old ]; then
    for i in 1 2 3; do
      if linux (\$root)/boot/vmlinuz.old root=UUID=$ROOT_UUID ro quiet splash pci=noaer pcie_aspm=off mem_sleep_default=s2idle; then
        if initrd (\$root)/boot/initrd.img.old; then
          boot
        fi
      fi
      sleep 1
    done
  fi

  # ultima solutie: meniul clasic generat (kernel anterior, memtest)
  if [ -f (\$root)/boot/grub/grub.cfg ]; then
    configfile (\$root)/boot/grub/grub.cfg
  fi
fi

echo "EROARE: nu am putut incarca sistemul root (\$root). Reporniti sau verificati discul."
EOF
)

for dir in "EFI/ubuntu" "EFI/BOOT"; do
  dst="$ESP/$dir/grub.cfg"
  if [ -f "$dst" ]; then
    cp -a "$dst" "$BACKUP/${dir//\//_}.grub.cfg" 2>/dev/null || true
  fi
  [ -d "$ESP/$dir" ] || mkdir -p "$ESP/$dir"
  printf '%s\n' "$STUB" > "$dst"
  # ESP e vfat; nu are nevoie de bit de execuție, dar sincronizăm
  sync
  grub-script-check "$dst" && log "scris + validat: $dst"
done

# Pază: grub-install (ex. upgrade grub-efi-amd64-signed) rescrie EFI/ubuntu/grub.cfg
# cu stub-ul standard care duce în meniu; serviciul/path unit refac copia noastră.
for f in /etc/boot-direct/grub.cfg /usr/local/sbin/boot-direct-guard.sh \
         /etc/systemd/system/boot-direct-guard.service \
         /etc/systemd/system/boot-direct-guard.path; do
  [ -f "$f" ] && cp -a "$f" "$BACKUP/$(basename "$f")" 2>/dev/null || true
done
install -d -m 700 /etc/boot-direct
printf '%s\n' "$STUB" > /etc/boot-direct/grub.cfg
chmod 600 /etc/boot-direct/grub.cfg

cat > /usr/local/sbin/boot-direct-guard.sh <<'EOS'
#!/bin/bash
# Re-apply the direct-boot GRUB stub if grub-install or a package update
# overwrote one of the copies on the EFI System Partition.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

SRC=/etc/boot-direct/grub.cfg
log() { logger -t boot-direct-guard "$*" 2>/dev/null || true; }

[ -r "$SRC" ] || { log "missing template $SRC"; exit 0; }
grub-script-check "$SRC" >/dev/null 2>&1 || { log "invalid template $SRC"; exit 1; }

for esp in /boot/efi /efi; do
  [ -d "$esp" ] || continue
  for f in "$esp/EFI/ubuntu/grub.cfg" "$esp/EFI/BOOT/grub.cfg"; do
    d=$(dirname "$f")
    [ -d "$d" ] || continue
    if ! cmp -s "$SRC" "$f"; then
      cat "$SRC" > "$f"
      sync
      log "restored $f"
    fi
  done
done
EOS
chmod 755 /usr/local/sbin/boot-direct-guard.sh

cat > /etc/systemd/system/boot-direct-guard.service <<'EOS'
[Unit]
Description=Restore direct-boot GRUB stub on the EFI System Partition
After=local-fs.target
ConditionPathExists=/etc/boot-direct/grub.cfg

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/boot-direct-guard.sh

[Install]
WantedBy=multi-user.target
EOS

cat > /etc/systemd/system/boot-direct-guard.path <<'EOS'
[Unit]
Description=Watch direct-boot GRUB stub on the ESP for overwrites

[Path]
PathChanged=/boot/efi/EFI/ubuntu/grub.cfg
PathChanged=/boot/efi/EFI/BOOT/grub.cfg
Unit=boot-direct-guard.service

[Install]
WantedBy=multi-user.target
EOS

systemctl daemon-reload
systemctl enable --now boot-direct-guard.path >/dev/null
systemctl enable --now boot-direct-guard.service >/dev/null
log "pază boot-direct-guard activă (template: /etc/boot-direct/grub.cfg)"

# ---------------------------------------------------------------------------
# 2) mem_sleep_default=s2idle
# ---------------------------------------------------------------------------
cp -a /etc/default/grub "$BACKUP/grub.default" 2>/dev/null || true
if grep -q 'mem_sleep_default=s2idle' /etc/default/grub; then
  log "mem_sleep_default=s2idle deja prezent"
else
  if grep -qE '^GRUB_CMDLINE_LINUX_DEFAULT="' /etc/default/grub; then
    sed -i '/^GRUB_CMDLINE_LINUX_DEFAULT="/ s/"$/ mem_sleep_default=s2idle"/' /etc/default/grub
  else
    printf 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash mem_sleep_default=s2idle"\n' >> /etc/default/grub
  fi
  log "adăugat mem_sleep_default=s2idle"
fi
if command -v update-grub >/dev/null 2>&1; then
  update-grub >/dev/null
else
  grub-mkconfig -o /boot/grub/grub.cfg >/dev/null
fi
log "grub.cfg regenerat"

# ---------------------------------------------------------------------------
# 3) wake-config.sh + service
# ---------------------------------------------------------------------------
for f in /usr/local/sbin/wake-config.sh /etc/systemd/system/wake-config.service \
         /etc/udev/rules.d/90-usb-wakeup-logitech.rules \
         /etc/udev/rules.d/91-i2c-touchpad-wake.rules; do
  [ -f "$f" ] && cp -a "$f" "$BACKUP/$(basename "$f")" 2>/dev/null || true
done

cat > /usr/local/sbin/wake-config.sh <<'EOS'
#!/bin/sh
# Persist suspend/wake configuration (idempotent, absolute writes).
# - sleep mode: s2idle
# - USB wake: root hubs + Logitech Unifying receiver (keyboard/mouse)
# - touchpad + lid: no wake (spurious wake sources)
set -u

set_wake() {
  if [ -e "$1" ]; then
    printf '%s\n' "$2" > "$1" 2>/dev/null || true
  fi
}

# USB root hubs
set_wake /sys/bus/usb/devices/usb1/power/wakeup enabled
set_wake /sys/bus/usb/devices/usb2/power/wakeup enabled

# Logitech Unifying receiver (keyboard 046d:4023 / mouse 046d:4022)
for d in /sys/bus/usb/devices/*/; do
  if [ "$(cat "$d/idVendor" 2>/dev/null)" = "046d" ] && \
     [ "$(cat "$d/idProduct" 2>/dev/null)" = "c534" ]; then
    set_wake "${d}power/wakeup" enabled
  fi
done

# ELAN I2C touchpad: must not wake
set_wake /sys/bus/i2c/devices/i2c-DELL0979:00/power/wakeup disabled

# Lid switch (not compliant to SW_LID): must not wake
set_wake /sys/devices/LNXSYSTM:00/LNXSYBUS:00/PNP0C0D:00/power/wakeup disabled

# USB controller ACPI wake (S3) enabled
if grep -qE "^XHC[[:space:]].*disabled" /proc/acpi/wakeup 2>/dev/null; then
  echo XHC > /proc/acpi/wakeup
fi

# Sleep mode: s2idle (also enforced via mem_sleep_default=s2idle)
if grep -q s2idle /sys/power/mem_sleep 2>/dev/null; then
  echo s2idle > /sys/power/mem_sleep
fi
EOS
chmod 755 /usr/local/sbin/wake-config.sh

cat > /etc/systemd/system/wake-config.service <<'EOS'
[Unit]
Description=Persist suspend/wake configuration (s2idle + USB wake)
After=systemd-udevd.service local-fs.target
ConditionPathExists=/proc/acpi/wakeup

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/wake-config.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOS

cat > /etc/udev/rules.d/90-usb-wakeup-logitech.rules <<'EOS'
# Enable USB wakeup for the root hubs and the Logitech wireless receiver
# (keyboard 046d:4023 / mouse 046d:4022 behind receiver 046d:c534).
ACTION=="add", SUBSYSTEM=="usb", KERNEL=="usb[0-9]*", ATTR{power/wakeup}="enabled"
ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="046d", ATTR{idProduct}=="c534", ATTR{power/wakeup}="enabled"
EOS

cat > /etc/udev/rules.d/91-i2c-touchpad-wake.rules <<'EOS'
# ELAN I2C touchpad (DELL0979:00) must not wake the system (spurious wake source).
ACTION=="add|change", SUBSYSTEM=="i2c", ATTR{name}=="DELL0979:00", ATTR{power/wakeup}="disabled"
EOS

systemctl daemon-reload
systemctl enable wake-config.service >/dev/null
systemctl restart wake-config.service
udevadm control --reload-rules
udevadm trigger --subsystem-match=usb --subsystem-match=i2c || true
log "wake-config.service activ; reguli udev reîncărcate"

# ---------------------------------------------------------------------------
# Rezumat
# ---------------------------------------------------------------------------
log "GATA."
log "Backup: $BACKUP"
log "Verifică: systemctl status wake-config.service ; cat /sys/power/mem_sleep ; efibootmgr"
log "Repornește pentru a valida:  sudo reboot"
