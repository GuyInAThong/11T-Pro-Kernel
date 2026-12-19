#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Package the Droidspaces kernel for vili into an AnyKernel3 flashable zip.
#
# Needs build/Image to exist already (run build.sh first).
#
# Usage:
#   chmod +x package.sh && ./package.sh
#
# Output: build/Droidspaces-Kernel-vili-<stamp>.zip
# Flash it from TWRP/OrangeFox, or from the Magisk/KernelSU/APatch module
# installer ("Install from storage"). AnyKernel3 re-applies an existing root
# patch to the new kernel automatically.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
OUT="${REPO_ROOT}/build"
AK3_DIR="${REPO_ROOT}/AnyKernel3"
AK3_SRC="${REPO_ROOT}/.ak3-src"
AK3_REPO="${AK3_REPO:-https://github.com/osm0sis/AnyKernel3}"
AK3_BRANCH="${AK3_BRANCH:-master}"
DEVICE="${DEVICE:-vili}"

info(){ echo -e "\n[INFO]: $*\n"; }
die(){ echo -e "\n[ERROR]: $*\n" >&2; exit 1; }

[ -f "${OUT}/Image" ] || die "build/Image not found. Run ./build.sh first."
command -v zip >/dev/null || die "zip not installed (apt-get install zip)."

# ---------------------------------------------------------------------------
#  AnyKernel3 template
# ---------------------------------------------------------------------------
if [ -d "${AK3_SRC}/.git" ]; then
    info "AnyKernel3 already cloned."
else
    info "Cloning AnyKernel3..."
    rm -rf "${AK3_SRC}"
    git clone --depth=1 -b "${AK3_BRANCH}" "${AK3_REPO}" "${AK3_SRC}" \
        || die "AnyKernel3 clone failed"
fi

# Work on a copy, so a re-run always starts from a pristine template.
rm -rf "${AK3_DIR}"
mkdir -p "${AK3_DIR}"
cp -a "${AK3_SRC}/." "${AK3_DIR}/"

# The upstream template ships a Galaxy Nexus example script and folders we
# don't use. Drop them so a stale ramdisk/patch file can't be flashed.
rm -rf "${AK3_DIR}/ramdisk" "${AK3_DIR}/patch" "${AK3_DIR}/modules" \
       "${AK3_DIR}/README.md" "${AK3_DIR}/.git" "${AK3_DIR}/.github"

info "Installing our anykernel.sh..."
cp "${REPO_ROOT}/anykernel/anykernel.sh" "${AK3_DIR}/anykernel.sh"
if [ -f "${REPO_ROOT}/anykernel/banner" ]; then
    cp "${REPO_ROOT}/anykernel/banner" "${AK3_DIR}/banner"
fi

# ---------------------------------------------------------------------------
#  Kernel binaries
# ---------------------------------------------------------------------------
info "Adding kernel image..."
cp "${OUT}/Image" "${AK3_DIR}/Image"

# vili's boot.img is header v3 with the dtb appended inside it
# (BOARD_INCLUDE_DTB_IN_BOOTIMG := true). AnyKernel3 replaces the dtb when a
# file named "dtb" is in the zip root, and keeps the stock one otherwise.
if [ -s "${OUT}/dtb" ]; then
    info "Adding dtb ($(stat -c%s "${OUT}/dtb") bytes)..."
    cp "${OUT}/dtb" "${AK3_DIR}/dtb"
else
    info "No dtb built, the stock one in boot.img will be kept."
fi

# ---------------------------------------------------------------------------
#  Zip it
# ---------------------------------------------------------------------------
STAMP="$(date -u +%Y%m%d-%H%M)"
ZIP_NAME="Droidspaces-Kernel-${DEVICE}-${STAMP}.zip"

info "Building ${ZIP_NAME}..."
cd "${AK3_DIR}"
rm -f ./*.zip
# LICENSE must stay in the zip (binary redistribution terms of the AK3 tools).
zip -r9 "${OUT}/${ZIP_NAME}" . -x '.git*' 'README.md' '*placeholder' \
    || die "zip failed"

cd "${REPO_ROOT}"
info "Done -> build/${ZIP_NAME} ($(stat -c%s "${OUT}/${ZIP_NAME}") bytes)"
echo "Flash from a custom recovery, or from Magisk/KernelSU/APatch > Modules > Install from storage."
