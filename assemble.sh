#!/usr/bin/bash
# Build the aurora-gravity source tree: upstream Aurora at the pinned commit,
# plus overlay/ and patches/. The result is committed inside the destination so
# upstream's Justfile sees a clean git tree.
#
# usage: ./assemble.sh [dest]   (default: build)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$(realpath -m "${1:-${HERE}/build}")"
UPSTREAM_REPO="${UPSTREAM_REPO:-https://github.com/ublue-os/aurora.git}"
# shellcheck source=upstream.env
source "${HERE}/upstream.env"

[[ ${UPSTREAM_REF} =~ ^[0-9a-f]{40}$ ]] || { echo "upstream.env: bad UPSTREAM_REF" >&2; exit 1; }
[[ ${BREW_DIGEST} =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "upstream.env: bad BREW_DIGEST" >&2; exit 1; }
[[ ${DEST} != "${HERE}" && ${DEST} != / ]] || { echo "refusing to assemble into ${DEST}" >&2; exit 1; }

rm -rf "${DEST}"
git init -q "${DEST}"
git -C "${DEST}" fetch -q --depth 1 "${UPSTREAM_REPO}" "${UPSTREAM_REF}"
git -C "${DEST}" checkout -q --detach FETCH_HEAD

cp -a "${HERE}/overlay/." "${DEST}/"

for patch in "${HERE}"/patches/*.patch; do
  git -C "${DEST}" apply "${patch}" || { echo "patch failed: ${patch}" >&2; exit 1; }
done

# Upstream pins ublue-os/brew by its amd64 manifest; aarch64 needs the multi-arch index.
python3 - "${DEST}/image-versions.yml" "${BREW_DIGEST}" <<'PY'
import re, sys
path, digest = sys.argv[1:]
text = open(path).read()
text, n = re.subn(r"(- name: brew\n(?:    .*\n)*?    digest: )sha256:[0-9a-f]{64}", r"\g<1>" + digest, text)
if n != 1:
    sys.exit(f"{path}: expected exactly one brew digest, found {n}")
open(path, "w").write(text)
PY

SOURCE_REV="$(git -C "${HERE}" rev-parse --short HEAD 2>/dev/null || echo unknown)"
git -C "${DEST}" add -A
git -C "${DEST}" -c user.name=aurora-gravity -c user.email=noreply@github.com \
  commit -q -m "aurora-gravity ${SOURCE_REV} on ublue-os/aurora ${UPSTREAM_REF:0:8}"

echo "assembled ${DEST}: aurora-gravity ${SOURCE_REV} on ublue-os/aurora ${UPSTREAM_REF:0:8}"
