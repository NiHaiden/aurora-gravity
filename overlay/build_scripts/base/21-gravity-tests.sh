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

GRAVITY_PACKAGES=(
  kernel-16k-core
  mesa-dri-drivers
  mesa-filesystem
  mesa-vulkan-drivers
  dracut-gravity
  update-m1n1
  gravity-bootloader
  uboot-images-armv8
  python3-gravity_firmware
  gravity-fwupdate
)
if rpm -q uboot-tools > /dev/null 2>&1; then
  GRAVITY_PACKAGES+=(uboot-tools)
fi

for package in "${GRAVITY_PACKAGES[@]}"; do
  rpm -q --qf "%{RELEASE}" "${package}" | grep -q "gravity" || {
    echo "${package} is not the Gravity build... Exiting"
    exit 1
  }
done

if rpm -q kernel-core > /dev/null 2>&1; then
  echo "Stock Fedora kernel-core is installed... Exiting"
  exit 1
fi

mapfile -t KVERS < <(ls /usr/lib/modules)
[[ ${#KVERS[@]} -eq 1 && ${KVERS[0]} =~ \+16k$ ]] || {
  echo "Expected exactly one 16k kernel, got: ${KVERS[*]}"
  exit 1
}
KDIR="/usr/lib/modules/${KVERS[0]}"
test -f "${KDIR}/vmlinuz"
test -f "${KDIR}/initramfs.img"
test -f "${KDIR}/dtb/apple/t8132-j713.dtb" # MacBook Air 13" M4
test -f /usr/lib64/m1n1/m1n1.bin
test -f /usr/share/uboot/apple_m1/u-boot-nodtb.bin
test -x /usr/libexec/aurora-gravity-m1n1-sync
grep -q 'gzip -nc' /usr/bin/update-m1n1
systemctl is-enabled aurora-gravity-m1n1-sync.service | grep -q '^enabled$'

# Gravity's firmware tool must work with the system Python (see 05-gravity-platform.sh)
python3 -c 'import gravity_firmware.update'
gravity-fwextract --help > /dev/null

# Gravity dracut modules (Apple platform drivers + vendor firmware loading) must be in the initramfs
INITRD_LIST=$(lsinitrd "${KDIR}/initramfs.img")
for needle in gravity-firmware kernel-modules-gravity load-gravity-firmware.sh gravity-scripts/functions.sh; do
  grep -q -- "${needle}" <<< "${INITRD_LIST}" || {
    echo "initramfs is missing ${needle}... Exiting"
    exit 1
  }
done

if [[ ${IMAGE_FLAVOR} == "dx" ]]; then
  # native aarch64 VMs need UEFI firmware; out-of-tree module builds need headers
  # matching the 16K kernel
  rpm -q edk2-aarch64 kernel-16k-devel > /dev/null
  KCORE="$(rpm -q --qf '%{VERSION}-%{RELEASE}' kernel-16k-core)"
  KDEVEL="$(rpm -q --qf '%{VERSION}-%{RELEASE}' kernel-16k-devel)"
  [[ ${KCORE} == "${KDEVEL}" ]] || {
    echo "kernel-16k-devel ${KDEVEL} does not match kernel-16k-core ${KCORE}... Exiting"
    exit 1
  }
fi

echo "::endgroup::"
