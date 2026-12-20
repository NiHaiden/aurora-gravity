# Aurora on Apple Silicon (Aurora Silicon kernel and boot chain)

`aurora-gravity` is [Aurora](https://github.com/ublue-os/aurora) (KDE, bootc/ostree,
Fedora KDE base) rebuilt for **aarch64 Apple Silicon**. The kernel, Mesa and boot
chain come from [Aurora Silicon](https://github.com/aurora-silicon/fedora-aurora)'s
signed Fedora repository instead of Universal Blue's x86-oriented kernel/akmods.
Everything else is native Fedora and upstream Aurora. (Up to December 2026 the
image used the [Gravity Linux](https://github.com/GravityLinux) stack, hence the name.)

| Piece | Upstream Aurora | aurora-gravity |
|---|---|---|
| Kernel | `ghcr.io/ublue-os/akmods` (Fedora/CoreOS, 4K pages) | `kernel-aurora` (16K pages, per-process 4K with `userpages`) |
| Mesa | negativo17 | `mesa-aurora` (Apple AGX driver) |
| Initramfs | stock dracut | + `aurora-vendor-firmware`/`aurora-firmware` (Apple platform drivers, vendor firmware from the ESP) |
| Boot chain | shim → GRUB | Stage 1 → **aura Stage 2 + DTBs + U-Boot** (`ESP:/m1n1/boot-ctxr.bin` on M4 and later, `boot.bin` on M1 to M3) → shim → GRUB |
| Audio | Fedora | `aurora-audio` + `speakerguardd-v2` (the kernel requires them), with Aurora's `pipewire` |
| Kernel modules (xone, v4l2loopback, ZFS, NVIDIA) | yes | not included |
| Arch | x86_64 | aarch64 only |

Images: `ghcr.io/nihaiden/aurora-gravity:latest` (daily) and `:stable` (weekly), plus
the Developer Experience variant `ghcr.io/nihaiden/aurora-gravity-dx` with the same
tags (see [below](#developer-experience-aurora-gravity-dx)). All are signed with
[`aurora-gravity.pub`](overlay/system_files/shared/etc/pki/containers/aurora-gravity.pub).

## How this repo works

This repo holds only what differs from upstream Aurora. Nothing from upstream is
copied here; it is fetched at build time.

| Path | What it is |
|---|---|
| `upstream.env` | The pinned `ublue-os/aurora` commit, and the multi-arch `ublue-os/brew` digest |
| `overlay/` | Files added on top of the upstream tree: the kernel, boot chain, signing, `ujust` and test scripts, the Aurora Silicon repo and key, the Stage 2 sync service and Stage 1 helper |
| `patches/` | Small edits to upstream files, one patch per file |
| `assemble.sh` | Clones upstream at the pin into `build/`, copies `overlay/`, applies `patches/` |
| `.github/workflows/` | Build (`latest` daily, `stable` weekly), image cleanup, and the upstream bump |

**Following upstream.** `bump-upstream.yml` runs daily. When upstream has new commits
it moves the pin on the `upstream-bump` branch, opens a PR and builds that branch.
Green build: merge. Red build in the *Assemble* step: upstream changed lines a patch
touches. Refresh that patch on the branch:

```bash
git switch upstream-bump
./assemble.sh                      # prints "patch failed: patches/<name>.patch"
cd build                           # upstream at the new pin, earlier patches applied
git apply --reject ../patches/<name>.patch   # applies what fits, leaves the rest in <file>.rej
$EDITOR <file> <file>.rej          # make the rejected change by hand, then delete the .rej
git diff HEAD -- <file> > ../patches/<name>.patch
cd .. && ./assemble.sh             # must pass now; commit and push
```

**Building locally** (on an Apple Silicon Linux machine; needs podman/buildah, just,
yq, cosign, skopeo):

```bash
./assemble.sh
cd build
just build --image aurora-gravity --tag latest --flavor main
just build --image aurora-gravity-dx --tag latest --flavor main   # Developer Experience variant
```

## Packages from Aurora Silicon

[`aurora.repo`](overlay/build_files/shared/usr/share/dnf5/repos.d/aurora.repo) points
at `aurorasilicon.org/fedora-aurora/$releasever/testing` and checks both packages and
metadata against Aurora Silicon's key (fingerprint `D6C9 7493 3C41 AACE 00AE 3C45 91B6
39B8 C6A7 7AC1`). Its `includepkgs` allows only the kernel, Mesa, aura, U-Boot,
update-aura, the firmware packages and the speaker stack. Aurora Silicon also forks
kwin, NetworkManager, ffmpeg, Firefox and others; those stay Fedora's. `pipewire` is
the one exception: the kernel requires `aurora-audio`, and its speaker safety daemon
needs Aurora's `pipewire-libs`. `aurora-repos`, `aurora-release`, `aurora-platform` and
`aurora-firstboot` are not installed: they would hide Fedora's builds of every fork,
rebrand the OS and run Aurora's installer first-boot. `21-gravity-tests.sh` fails the
build if any other Aurora Silicon package gets in.

The `KERNEL` build argument (and the `ostree.linux` label) is the newest
`kernel-aurora-core` in the repository's metadata when the build starts, and
`02-install-aurora-kernel.sh` installs exactly that build.

There is no `kernel-aurora-devel`, so out-of-tree modules (DKMS) can't be built.

## How the Apple Silicon bits work on ostree

On a package-based system, `kernel-install` runs `update-aura`, which composes aura's
Stage 2 (aura + the kernel's DTBs + gzipped U-Boot) on the ESP. ostree never runs
kernel-install, and update-aura's logic needs package-mode `/boot` (BLS entries,
`/boot/dtb`), so it is disabled in the image (`AURA_UPDATE_DISABLED=1`, its units off).
`aurora-gravity-m1n1-sync.service` composes the same bytes from the deployment that
boots next (`ostree admin status` lists it first), once at boot and once at shutdown,
after `ostree-finalize-staged`. So after a `bootc upgrade`, the new kernel's DTBs are
in place before you reboot into it. It keeps the previous file as `<name>.old`.

Which file it writes depends on the Mac:

- **M4 and later** (T8132, T604x and up): `m1n1/boot-ctxr.bin`, with only this board's
  DTBs (it must fit a 16 MiB slot). On these Macs aura's Stage 2 starts an OS only
  from aura's own *padded* Mach-O Stage 1, which loads that file. `m1n1/boot.bin` is
  never touched there.
- **M1 to M3**: `m1n1/boot.bin`, with every DTB, as the existing Stage 1 loads it.

A rollback to a deployment without aura (a Gravity-based image) leaves the ESP alone.
On M1 to M3 that means the Gravity kernel then boots through aura's Stage 2 and
Aurora's DTBs. On M4 and later, `boot.bin` still holds Gravity's Stage 2 until aura's
Stage 1 is enrolled. A deployment still marked staged (not finalized) is never used.

## Moving an M4 Mac from Gravity's boot chain to aura

Macs installed with Gravity boot through Gravity's m1n1 Stage 1, which loads
`m1n1/boot.bin`: Gravity's m1n1 Stage 2, Gravity's DTBs and Gravity's U-Boot. The
Aurora kernel needs aura's Stage 2, and on an M4 aura's Stage 2 only boots from aura's
padded Stage 1. macOS Recovery is the only place that can enrol one, so this is a
one-time manual step.

1. Update and reboot as usual (`ujust update`, or `pkexec bootc update`). The new
   deployment boots through Gravity's Stage 2 for now, with Gravity's DTBs. If it
   doesn't come up, pick the previous entry in GRUB: that's the Gravity-based image,
   and it is unchanged. Images before this one would compose aura into `boot.bin` at
   shutdown; this image doesn't ship the file they look for, so they leave it alone.
2. In the new deployment, check that Stage 2 for aura is on the ESP:
   `systemctl status aurora-gravity-m1n1-sync` should report `m1n1/boot-ctxr.bin`.
   If you're still on the Gravity-based deployment, run the new one's copy instead:
   `sudo python3 /ostree/deploy/default/deploy/<new>/usr/libexec/aurora-gravity-m1n1-sync`.
3. Run `sudo aurora-gravity-prepare-stage1`. It builds aura's padded Stage 1 from the
   `aura` package's tools, pointed at this ESP and `m1n1/boot-ctxr.bin`, and copies it
   with aura's `enroll-stage1.sh` and a `README.txt` to `ESP:/aurora-gravity/`
   (about 150 MiB). It enrols nothing.
4. Boot into macOS Recovery (hold the power button, *Options*), open Terminal and follow
   `README.txt`: `bputil -nc` for the Linux volume group, then
   `enroll-stage1.sh --compress --no-rollback`.
5. Reboot. `cat /proc/device-tree/chosen/aura,stage1-version` now shows aura's
   version, and `uname -r` ends in `.aurora.aarch64`.

To go back to Gravity's Stage 1, re-run Gravity's installer for the volume; its
`m1n1/boot.bin` is still on the ESP.

## Installing on a Mac that already runs Gravity Linux

This **replaces** the existing Gravity installation in place with
`bootc install to-existing-root`. It reuses your existing APFS stub (m1n1 stage 1),
ESP, `/boot` and btrfs partitions; macOS is never touched. On an M4 or later, the
first boot still goes through Gravity's Stage 2; afterwards follow
[Moving an M4 Mac from Gravity's boot chain to aura](#moving-an-m4-mac-from-gravitys-boot-chain-to-aura).

What happens to your data:
- **`/home`** (btrfs subvolume `home`) is kept and remounted at `/var/home`.
- **The old root** (subvolume `root`) is kept on disk, but stops being bootable:
  `/boot` is wiped, and the ESP's `EFI/` is rewritten. `m1n1/` and `vendorfw/` are
  kept, because bootc ≥ 1.17 only removes `EFI/` and `loader/`.
- **Users and `/etc`** come fresh from the image. You recreate your user on first
  boot.

### 0. Prerequisites

- macOS still boots. Hold the power button at startup to get the boot picker.
- An external drive for backups.
- The image is built and published. Check the Actions tab, or run
  `skopeo inspect docker://ghcr.io/nihaiden/aurora-gravity:latest`.

### 1. Back up

```bash
BK=/run/media/$USER/<your-external-drive>/pre-aurora   # adjust
mkdir -p "$BK"
sudo tar -C /boot/efi -cpf "$BK/esp.tar" .      # m1n1/boot.bin, vendorfw/, EFI/
sudo tar -C /boot     -cpf "$BK/boot.tar" .     # old kernels + GRUB config
sudo cp /etc/fstab "$BK/fstab"
# and of course: back up anything in /home you can't lose
```

### 2. Pull and verify the image

```bash
sudo podman pull ghcr.io/nihaiden/aurora-gravity:latest
# optional: verify the signature
curl -LO https://raw.githubusercontent.com/NiHaiden/aurora-gravity/gravity/overlay/system_files/shared/etc/pki/containers/aurora-gravity.pub
cosign verify --key aurora-gravity.pub ghcr.io/nihaiden/aurora-gravity:latest
```

### 3. Install over the running system

```bash
sudo podman run --rm --privileged --pid=host \
  -v /dev:/dev -v /var/lib/containers:/var/lib/containers -v /:/target \
  --security-opt label=type:unconfined_t \
  ghcr.io/nihaiden/aurora-gravity:latest \
  bootc install to-existing-root \
    --acknowledge-destructive \
    --generic-image \
    --target-imgref ghcr.io/nihaiden/aurora-gravity:latest
```

- `--generic-image` stops bootupd from writing EFI boot variables, which U-Boot
  doesn't persist. Your ESP keeps using the fallback path `EFI/BOOT/BOOTAA64.EFI`,
  exactly like Gravity does today.
- `root=UUID=…` and `rootflags=subvol=root` are inherited from the running kernel's
  command line.
- The `/boot` line is carried over from `/etc/fstab`.

### 4. Before rebooting: check the boot chain and mount /home

```bash
sudo ls -l /boot/efi/m1n1/boot.bin /boot/efi/vendorfw/firmware.cpio  # must exist
sudo ls /boot/efi/EFI/BOOT /boot/efi/EFI/fedora                      # BOOTAA64.EFI, shimaa64.efi, grubaa64.efi
sudo ls /boot/loader/entries                                         # one ostree-1-*.conf entry

# If m1n1/ or vendorfw/ are missing, restore them from the backup:
#   sudo tar -C /boot/efi -xpf "$BK/esp.tar" ./m1n1 ./vendorfw

# Mount the existing home subvolume in the new deployment
DEPLOY=$(sudo ls -d /ostree/deploy/default/deploy/*.0 | head -n1)
ROOT_UUID=$(findmnt -no UUID /)
echo "UUID=${ROOT_UUID} /var/home btrfs compress=zstd:1,subvol=home 0 0" | sudo tee -a "${DEPLOY}/etc/fstab"
sudo cat "${DEPLOY}/etc/fstab"
```

### 5. First boot

Reboot. Plasma Setup runs on first boot. Create your user with the **same username**
as before (for example `niklas`). As the first user it gets UID 1000 and reuses the
existing `/var/home/<user>`. Then:

```bash
# switch to signature-verified updates (uses the key baked into the image)
sudo bootc switch --enforce-container-sigpolicy ghcr.io/nihaiden/aurora-gravity:latest
bootc status
systemctl status aurora-gravity-m1n1-sync.service   # should be active (exited)
uname -r                                            # …fc45.aurora.aarch64
```

Updates come from `uupd` automatically, or run `ujust update`. To roll back, run
`sudo bootc rollback`, or pick the previous entry in the GRUB menu.

### Recovery

- **macOS** is unaffected. Hold the power button and pick it in the boot picker.
- **A new deployment doesn't boot:** choose the older entry in GRUB. Its DTBs may be
  newer for one boot; `aurora-gravity-m1n1-sync` re-syncs Stage 2 once you're
  back in.
- **Bad Stage 2:** boot macOS, mount the ESP (`diskutil list`, then
  `diskutil mount diskXsY`), and copy `m1n1/boot-ctxr.bin.old` over
  `m1n1/boot-ctxr.bin` (M4 and later) or `m1n1/boot.bin.old` (or `boot.bin` from
  `esp.tar`) over `m1n1/boot.bin`.
- **Going back to package-based Gravity:** the old root is still in subvolume
  `root`. Restore `boot.tar` into `/boot`, and `EFI/` from `esp.tar` into the ESP,
  from any Linux environment that can mount them. Or reinstall Gravity with its
  installer.

## Developer Experience (aurora-gravity-dx)

`aurora-gravity-dx` is [Aurora-DX](https://docs.getaurora.dev/dx/aurora-dx-intro) on top
of `aurora-gravity`. It has the same package set: VS Code, Docker CE, the Podman extras,
libvirt/QEMU/virt-manager, Incus/LXC, Cockpit, the BPF tracing tools, android-tools and
kcli. It's built from upstream's `build_scripts/dx/` scripts. Differences from
upstream Aurora-DX:

- **No kernel headers.** Aurora Silicon ships no `kernel-aurora-devel`, so DKMS and
  out-of-tree modules can't be built. `kernel-devel` (Fedora's, for the wrong kernel)
  is excluded.
- **No ROCm.** `rocm-hip`/`rocm-opencl` are x86_64-only in Fedora, and Apple Silicon
  has no AMD GPU.
- **`edk2-aarch64`** is added, so virt-manager can create UEFI aarch64 guests. Upstream
  only ships the x86 `edk2-ovmf`.
- No `-nvidia-open` variant.

### Switching

```bash
ujust toggle-devmode   # aurora-gravity <-> aurora-gravity-dx, keeps your stream (latest/stable)
# reboot, then:
ujust dx-group         # add yourself to docker / libvirt / incus-admin / dialout
```

`toggle-devmode` comes from get-aurora-dev/common. As shipped, it would switch to
`aurora-dx-gravity`, which doesn't exist; `16-gravity-just.sh` patches it to use
`<image>-dx`. The same script limits `ujust rebase-helper` / `ujust switch-stream` to
`aurora-gravity{,-dx}` and the `stable`/`latest` streams. Upstream offers `aurora`,
`aurora-dx`, the nvidia images and `testing`, none of which exist here. To switch by
hand:

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/nihaiden/aurora-gravity-dx:latest
```

The switch is checked against your *current* image's `policy.json`. Every image built
since DX was added trusts both repositories with `aurora-gravity.pub`, so the switch is
signature-verified. Older images don't list `aurora-gravity-dx`, and their policy
accepts unlisted repositories without any check. The switch still works, but that first
pull isn't verified. Either run `ujust update` and reboot first, or verify the image
yourself before switching:

```bash
cosign verify --key /etc/pki/containers/aurora-gravity.pub ghcr.io/nihaiden/aurora-gravity-dx:latest
```

Once you're on DX, its own policy trusts `aurora-gravity-dx`, so later updates are
verified.

### VMs and containers on Apple Silicon

- **KVM only accelerates aarch64 guests.** x86_64 VMs (`qemu-system-x86-core` and
  `edk2-ovmf` are included) run under TCG emulation, which works but is slow.
- Apple CPUs have no 64K page granule, so guest kernels built for 64K pages
  (for example `kernel-64k`) won't boot. Standard 4K aarch64 guests are fine.
- x86_64 container images run through `qemu-user-static` binfmt, e.g.
  `podman run --arch amd64 …` or `docker run --platform linux/amd64 …`.
- The host uses 16K pages. A few arm64 binaries assume 4K pages and crash on start,
  most often bundled `jemalloc` builds. Run them with `userpages 4k <command>`
  (`aurora-userpages`): that process tree gets 4K pages on the 16K kernel.

## Homebrew on aarch64

The image bundles Homebrew from [`ghcr.io/ublue-os/brew`](https://github.com/ublue-os/brew)
as `/usr/share/homebrew.tar.zst`. On first boot, `brew-setup.service` unpacks it to
`/home/linuxbrew/.linuxbrew`.

The image must be pinned by its **multi-arch index digest**. Upstream's
`image-versions.yml` pins the amd64-only manifest, which ships an x86-64 portable Ruby;
every real `brew` command then fails with
`qemu-x86_64-static: Could not open '/lib64/ld-linux-x86-64.so.2'`. So `assemble.sh`
replaces that digest with `BREW_DIGEST` from `upstream.env`, and `21-gravity-tests.sh`
fails the build if the bundled Ruby isn't aarch64.

If you installed from an image with the broken pin, `brew-setup` won't run again,
because `/home/linuxbrew/.linuxbrew` already exists. Repair it in place:

```bash
rm -rf /home/linuxbrew/.linuxbrew/Homebrew/Library/Homebrew/vendor/portable-ruby/*
brew vendor-install ruby   # shell-only command; fetches the arm64_linux portable Ruby
brew config                # should print "Homebrew Ruby: …" without errors
```
