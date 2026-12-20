#!/usr/bin/bash
# Apple Silicon boot chain and firmware from Aurora Silicon: aura (Stage 2, its
# m1n1 fork), U-Boot, vendor firmware loading in the initramfs and the firmware
# refresh tools. The kernel (02-install-aurora-kernel.sh) already pulled most of
# these in as dependencies; Mesa comes in 01-packages.sh.

echo "::group:: ===$(basename "$0")==="

set -eoux pipefail

AURORA_PACKAGES=(
    aura
    uboot-aurora
    update-aura
    aurora-vendor-firmware
    aurora-firmware
    aurora-firmware-refresh
)

export AURA_UPDATE_DISABLED=1 M1N1_UPDATE_DISABLED=1
dnf5 -y install --setopt=install_weak_deps=False --from-repo=aurora "${AURORA_PACKAGES[@]}"
dnf5 versionlock add aura uboot-aurora update-aura

# --- Stage 2 on ostree ------------------------------------------------------
# update-aura composes Stage 2 from package-mode /boot (BLS entries, /boot/dtb,
# kernel-install), which ostree doesn't have. aurora-gravity-m1n1-sync composes it
# from the next-boot deployment instead, so update-aura and its units stay off.
cat > /etc/sysconfig/update-aura <<'CONF'
# aurora-gravity: on ostree, Stage 2 is composed by aurora-gravity-m1n1-sync.service
# from the deployment that boots next. update-aura's package-mode logic stays off.
AURA_UPDATE_DISABLED=1
CONF
# kernel-install-repair would run `kernel-install add` against /boot; the upgrade
# offer nags about Aurora installer stubs. Neither applies here.
rm -f /etc/profile.d/aurora-upgrade-offer.sh
rm -rf /var/lib/update-aura
# kernel-install never runs on the client
rm -f /usr/lib/kernel/install.d/15-update-aura.install \
      /usr/lib/kernel/install.d/94-aurora-trial.install
# Disabled here for the image and in 85-aurora-gravity.preset (ahead of
# update-aura's 90-aurora-stage2.preset) for systemd's first-boot preset run.
systemctl disable aurora-stage2-commit.service aurora-stage2-guard.timer aurora-kernel-install-repair.service

# aura also installs itself at m1n1's legacy paths. Images up to the Gravity
# port run aurora-gravity-m1n1-sync from the *booted* deployment at shutdown,
# and that version would compose /usr/lib64/m1n1/m1n1.bin of the next
# deployment into m1n1/boot.bin. Under Gravity's Stage 1, that could stop the
# Mac from booting either deployment. Without the file it refuses and leaves
# boot.bin alone. The current sync service uses /usr/lib/aurora-boot/aura.bin.
rm -f /usr/lib64/m1n1/m1n1.bin /usr/lib/asahi-boot/m1n1.bin
rmdir /usr/lib64/m1n1 2>/dev/null || true
test -s /usr/lib/aurora-boot/aura.bin
test -s /usr/lib/aurora-boot/u-boot-nodtb.bin

# --- Vendor firmware under Gravity's Stage 2 -----------------------------------
# Aurora's initramfs finds the ESP (vendorfw/firmware.cpio) through the
# aurora,/asahi,efi-system-partition properties aura sets. Gravity's m1n1
# sets gravity,efi-system-partition, so accept that name too until the
# Mac boots through aura.
FW_FUNCS=/usr/share/aurora-vendor-firmware/functions.sh
FW_LOAD=/usr/lib/dracut/modules.d/99aurora-firmware/load-aurora-firmware.sh
FW_SETUP=/usr/lib/dracut/modules.d/99aurora-firmware/module-setup.sh
python3 - "${FW_FUNCS}" "${FW_LOAD}" "${FW_SETUP}" <<'PY'
import sys
funcs, load, setup = sys.argv[1:]

def sub(path, old, new):
    text = open(path).read()
    if text.count(old) != 1:
        sys.exit(f"{path}: expected exactly one {old!r}; it changed upstream, re-check 05-aurora-platform.sh")
    open(path, "w").write(text.replace(old, new))

sub(funcs,
    '    aurora_read_dt_uuid_file "$chosen/asahi,efi-system-partition" && return 0\n',
    '    aurora_read_dt_uuid_file "$chosen/asahi,efi-system-partition" && return 0\n'
    '    # aurora-gravity: Gravity\'s m1n1 Stage 2\n'
    '    aurora_read_dt_uuid_file "$chosen/gravity,efi-system-partition" && return 0\n')
for path in (load, setup):
    sub(path,
        '[ ! -e /proc/device-tree/chosen/asahi,efi-system-partition ]',
        '[ ! -e /proc/device-tree/chosen/asahi,efi-system-partition ] &&\n'
        '        [ ! -e /proc/device-tree/chosen/gravity,efi-system-partition ]')
PY
for f in "${FW_FUNCS}" "${FW_LOAD}" "${FW_SETUP}"; do
    bash -n "${f}"
done

# The vendor firmware tmpfs is mounted here by the initramfs
mkdir -p /usr/lib/firmware/vendor

echo "::endgroup::"
