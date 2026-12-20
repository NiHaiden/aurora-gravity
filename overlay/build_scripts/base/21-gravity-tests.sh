#!/usr/bin/bash
# Apple Silicon platform checks, run after upstream's 20-tests.sh.

echo "::group:: ===$(basename "$0")==="

set -eoux pipefail

# Homebrew's portable Ruby must match the image architecture. Upstream pins
# ublue-os/brew by its amd64 manifest, which ships x86-64 Ruby; assemble.sh swaps
# in the multi-arch index digest from upstream.env.
test -f /usr/share/homebrew.tar.zst
BREW_RUBY_DIR="$(mktemp -d)"
tar --zstd -xf /usr/share/homebrew.tar.zst -C "${BREW_RUBY_DIR}" --wildcards '*/vendor/portable-ruby/*/bin/ruby'
BREW_RUBY="$(find "${BREW_RUBY_DIR}" -path '*/portable-ruby/*/bin/ruby' -type f | head -n1)"
# ELF e_machine (offset 18, little endian): 0xb7 = aarch64
test "$(od -An -tx1 -j18 -N1 "${BREW_RUBY}" | tr -d ' ')" = "b7"
rm -rf "${BREW_RUBY_DIR}"

# Image references must be lowercase: ujust rebase-helper/toggle-devmode build
# registry paths from these, and policy.json only lists the lowercase repositories.
IMAGE_INFO=/usr/share/ublue-os/image-info.json
test "$(jq -r '."image-vendor"' "${IMAGE_INFO}")" = "nihaiden"
jq -r '."image-ref"' "${IMAGE_INFO}" | grep -q '^ostree-image-signed:docker://ghcr\.io/nihaiden/aurora-gravity\(-dx\)\?$'

# Kernel, Mesa and boot chain must be Aurora Silicon's (vendor "Aurora Silicon")
AURORA_PACKAGES=(
  kernel-aurora-core
  mesa-aurora-dri-drivers
  mesa-aurora-filesystem
  mesa-aurora-vulkan-drivers
  aura
  uboot-aurora
  update-aura
  aurora-vendor-firmware
  aurora-firmware
  aurora-firmware-refresh
)
for package in "${AURORA_PACKAGES[@]}"; do
  [[ "$(rpm -q --qf '%{VENDOR}' "${package}")" == "Aurora Silicon" ]] || {
    echo "${package} is not the Aurora Silicon build... Exiting"
    exit 1
  }
done
# Everything else stays native: only pipewire is taken from Aurora's forks (see aurora.repo)
NON_NATIVE=$(rpm -qa --qf '%{VENDOR}\t%{NAME}\n' | awk -F'\t' '$1 == "Aurora Silicon" {print $2}' \
  | grep -vxE 'kernel-aurora.*|aurora-.*|mesa-aurora-.*|aura|uboot-aurora|update-aura|avd-fw|alsa-ucm-conf-aurora|bankstown|speakerguardd-v2.*|pipewire.*' || true)
[[ -z "${NON_NATIVE}" ]] || {
  echo "Unexpected Aurora Silicon packages: ${NON_NATIVE}... Exiting"
  exit 1
}
if rpm -qa | grep -qE '^(kernel-16k|gravity-|dracut-gravity|update-m1n1-)'; then
  echo "Gravity packages are still installed... Exiting"
  exit 1
fi
if rpm -q kernel-core > /dev/null 2>&1; then
  echo "Stock Fedora kernel-core is installed... Exiting"
  exit 1
fi

mapfile -t KVERS < <(ls /usr/lib/modules)
[[ ${#KVERS[@]} -eq 1 && ${KVERS[0]} =~ \.aurora\.aarch64$ ]] || {
  echo "Expected exactly one Aurora kernel, got: ${KVERS[*]}"
  exit 1
}
KDIR="/usr/lib/modules/${KVERS[0]}"
test -f "${KDIR}/vmlinuz"
test -f "${KDIR}/initramfs.img"
grep -qx 'CONFIG_ARM64_16K_PAGES=y' "${KDIR}/config"
test -f "${KDIR}/dtb/apple/t8132-j713.dtb" # MacBook Air 13" M4

# Stage 2 inputs, composed on the client by aurora-gravity-m1n1-sync (05-aurora-platform.sh)
test -s /usr/lib/aurora-boot/aura.bin
test -s /usr/lib/aurora-boot/u-boot-nodtb.bin
test -f /usr/share/aura/monitor-free
test -s /usr/share/aura/stage1/aura-raw.bin
test -x /usr/libexec/aurora-gravity-m1n1-sync
test -x /usr/bin/aurora-gravity-prepare-stage1
systemctl is-enabled aurora-gravity-m1n1-sync.service | grep -q '^enabled$'
# The legacy m1n1 path must stay gone, so an older image's sync service can't put aura in m1n1/boot.bin
test ! -e /usr/lib64/m1n1/m1n1.bin
# update-aura's package-mode Stage 2 handling stays off on ostree
grep -qx 'AURA_UPDATE_DISABLED=1' /etc/sysconfig/update-aura
for unit in aurora-stage2-commit.service aurora-stage2-guard.timer aurora-kernel-install-repair.service; do
  ! systemctl -q is-enabled "${unit}" || {
    echo "${unit} is enabled... Exiting"
    exit 1
  }
done
test ! -e /usr/lib/kernel/install.d/15-update-aura.install
test ! -e /etc/profile.d/aurora-upgrade-offer.sh

# The sync script composes the same Stage 2 for this image's own kernel as update-aura would
SYNC_TEST=$(mktemp -d)
mkdir -p "${SYNC_TEST}/usr/lib/modules" "${SYNC_TEST}/usr/lib" "${SYNC_TEST}/usr/share/aura"
ln -s "${KDIR}" "${SYNC_TEST}/usr/lib/modules/${KVERS[0]}"
ln -s /usr/lib/aurora-boot "${SYNC_TEST}/usr/lib/aurora-boot"
touch "${SYNC_TEST}/usr/share/aura/monitor-free"
python3 -I - "${SYNC_TEST}" <<'PY'
import sys
from pathlib import Path
ns = {}
src = open("/usr/libexec/aurora-gravity-m1n1-sync").read().replace("if __name__ == '__main__':", "if False:")
exec(compile(src, "sync", "exec"), ns)
root = Path(sys.argv[1])
kernel, ctxr = ns["compose"](root, "apple,j713", True)
_, full = ns["compose"](root, "apple,j713", False)
assert ctxr.startswith(Path("/usr/lib/aurora-boot/aura.bin").read_bytes())
assert len(ctxr) <= 16 * 1024 * 1024, len(ctxr)
assert len(full) > len(ctxr)
print(f"Stage 2 for j713: {len(ctxr)} bytes (CTXR), {len(full)} bytes (all boards)")
PY
rm -rf "${SYNC_TEST}"

# Aurora's dracut modules (Apple drivers + vendor firmware loading) must be in the initramfs
INITRD_LIST=$(lsinitrd "${KDIR}/initramfs.img")
for needle in aurora-firmware kernel-modules-aurora load-aurora-firmware.sh aurora-vendor-firmware/functions.sh; do
  grep -q -- "${needle}" <<< "${INITRD_LIST}" || {
    echo "initramfs is missing ${needle}... Exiting"
    exit 1
  }
done
# ...and accept Gravity's ESP property until the Mac boots through aura (05-aurora-platform.sh)
grep -q 'gravity,efi-system-partition' /usr/share/aurora-vendor-firmware/functions.sh
grep -q 'gravity,efi-system-partition' /usr/lib/dracut/modules.d/99aurora-firmware/load-aurora-firmware.sh

if [[ ${IMAGE_FLAVOR} == "dx" ]]; then
  # native aarch64 VMs need UEFI firmware
  rpm -q edk2-aarch64 > /dev/null
fi

echo "::endgroup::"
