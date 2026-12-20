#!/usr/bin/bash
# Replace Fedora's generic 4K-page aarch64 kernel with Aurora Silicon's 16K-page
# kernel for Apple Silicon (https://github.com/aurora-silicon/linux, packaged in
# https://github.com/aurora-silicon/fedora-aurora). This takes the place of
# upstream Aurora's 02-install-common-kernel-akmods.sh (see patches/Containerfile.in.patch).

echo "::group:: ===$(basename "$0")==="

set -eoux pipefail

if [[ "$(arch)" != "aarch64" ]]; then
    echo "aurora-gravity only targets aarch64 Apple Silicon"
    exit 1
fi

# Remove the stock kernel
for pkg in kernel kernel{-core,-modules,-modules-core,-modules-extra,-tools-libs,-tools}; do
    rpm -q "${pkg}" >/dev/null 2>&1 && rpm --erase --nodeps "${pkg}"
done

# cleanup leftovers that are not covered by kernel-* packages for some reason
rm -rf /usr/lib/modules

# kernel-aurora pulls aura, uboot-aurora, update-aura and the speaker stack
# (aurora-audio, speakerguardd-v2) as hard dependencies. There is no
# kernel-aurora-devel, so DX has no headers for out-of-tree modules.
AURORA_KERNEL_PKGS=(
    kernel-aurora
    kernel-aurora-core
    kernel-aurora-modules-extra
    aurora-userpages
)

# kernel-aurora-core's %posttrans runs kernel-install. Shim the hooks that would
# run dracut or rpm-ostree at build time; the initramfs is generated in
# 19-initramfs.sh. update-aura's hooks stay off with AURA_UPDATE_DISABLED: on
# ostree, aurora-gravity-m1n1-sync composes Stage 2 on the target machine.
INSTALL_D=/usr/lib/kernel/install.d
SHIMMED=()
for hook in 05-rpmostree.install 50-dracut.install; do
    if [[ -e "${INSTALL_D}/${hook}" ]]; then
        mv "${INSTALL_D}/${hook}" "${INSTALL_D}/${hook}.bak"
        printf '%s\n' '#!/bin/sh' 'exit 0' > "${INSTALL_D}/${hook}"
        chmod +x "${INSTALL_D}/${hook}"
        SHIMMED+=("${hook}")
    fi
done
export AURA_UPDATE_DISABLED=1 M1N1_UPDATE_DISABLED=1

# The Justfile resolves the kernel release before the build (KERNEL build arg) for
# the ostree.linux label; install exactly that build so the two always agree.
INSTALL=("${AURORA_KERNEL_PKGS[@]}")
if [[ -n "${KERNEL:-}" ]]; then
    [[ "${KERNEL}" =~ ^[0-9][0-9A-Za-z._-]*\.aurora\.aarch64$ ]] || { echo "Unexpected KERNEL=${KERNEL}"; exit 1; }
    INSTALL=("${AURORA_KERNEL_PKGS[@]/%/-${KERNEL%.aarch64}}")
fi
dnf5 -y install --setopt=install_weak_deps=False --from-repo=aurora "${INSTALL[@]}"

for hook in "${SHIMMED[@]}"; do
    mv -f "${INSTALL_D}/${hook}.bak" "${INSTALL_D}/${hook}"
done

# Exactly one kernel, and it must be Aurora's
mapfile -t KVERS < <(ls /usr/lib/modules)
if [[ "${#KVERS[@]}" -ne 1 || ! "${KVERS[0]}" =~ \.aurora\.aarch64$ || ( -n "${KERNEL:-}" && "${KVERS[0]}" != "${KERNEL}" ) ]]; then
    echo "Unexpected kernel(s) in /usr/lib/modules: ${KVERS[*]}"
    exit 1
fi
test -f "/usr/lib/modules/${KVERS[0]}/vmlinuz"


dnf5 versionlock add "${AURORA_KERNEL_PKGS[@]}"

echo "::endgroup::"
