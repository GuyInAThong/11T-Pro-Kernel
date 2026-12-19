#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Repack the DerpFest stock boot.img for vili with our Droidspaces kernel.
#
# Produces build/boot-droidspaces.img, a drop-in replacement for the stock
# boot.img that APatch can then patch from inside the app.
#
# Needs build/Image to exist already (run build.sh first).
#
# Usage:
#   chmod +x repack.sh && ./repack.sh [path/to/stock-boot.img]
#
# With no argument it downloads the stock boot.img that DerpFest publishes
# alongside the ROM. That image MUST come from the same build you flashed,
# otherwise the ramdisk and the ROM disagree.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
WORK="${REPO_ROOT}/repack"
OUT="${REPO_ROOT}/build"

# DerpFest publishes boot/vendor_boot/dtbo next to the ROM zip.
STOCK_BOOT_URL="${STOCK_BOOT_URL:-https://sourceforge.net/projects/derpfest/files/vili/recovery/boot.img/download}"
MAGISK_URL="${MAGISK_URL:-https://github.com/topjohnwu/Magisk/releases/download/v31.1/Magisk-v31.1.apk}"

info(){ echo -e "\n[INFO]: $*\n"; }
die(){ echo -e "\n[ERROR]: $*\n" >&2; exit 1; }

[ -f "${OUT}/Image" ] || die "build/Image not found. Run ./build.sh first."

rm -rf "${WORK}"
mkdir -p "${WORK}"
cd "${WORK}"

# ---------------------------------------------------------------------------
#  magiskboot
# ---------------------------------------------------------------------------
info "Fetching magiskboot from the Magisk APK..."
curl -Lf --progress-bar "${MAGISK_URL}" -o magisk.apk || die "Magisk download failed"
unzip -o -q magisk.apk 'lib/arm64-v8a/libmagiskboot.so' -d magisk_apk \
    || die "libmagiskboot.so not found in the APK"

# The APK only carries arm64/x86 builds. On an x86_64 runner, run the arm64
# binary through qemu-aarch64-static.
if [ "$(uname -m)" = "aarch64" ]; then
    cp magisk_apk/lib/arm64-v8a/libmagiskboot.so magiskboot
    chmod +x magiskboot
    MB=(./magiskboot)
else
    if unzip -o -q magisk.apk 'lib/x86_64/libmagiskboot.so' -d magisk_x86 2>/dev/null; then
        cp magisk_x86/lib/x86_64/libmagiskboot.so magiskboot
        chmod +x magiskboot
        MB=(./magiskboot)
    else
        info "No x86_64 magiskboot in the APK, falling back to qemu-aarch64."
        command -v qemu-aarch64-static >/dev/null \
            || sudo apt-get install -y -qq qemu-user-static \
            || die "Install qemu-user-static to run the arm64 magiskboot"
        cp magisk_apk/lib/arm64-v8a/libmagiskboot.so magiskboot
        chmod +x magiskboot
        MB=(qemu-aarch64-static ./magiskboot)
    fi
fi

# ---------------------------------------------------------------------------
#  Stock boot image
# ---------------------------------------------------------------------------
if [ "$#" -ge 1 ]; then
    [ -f "$1" ] || die "No such file: $1"
    cp "$1" boot.img
    info "Using supplied stock boot image: $1"
else
    info "Downloading the stock DerpFest boot.img for vili..."
    curl -Lf --progress-bar "${STOCK_BOOT_URL}" -o boot.img \
        || die "Stock boot.img download failed"
fi

# A boot image starts with the "ANDROID!" magic. A download that actually
# returned an HTML error page would otherwise fail much later and confusingly.
head -c 8 boot.img | grep -q "ANDROID" \
    || die "boot.img is not an Android boot image (bad download?)"

info "Stock boot.img: $(stat -c%s boot.img) bytes"

# ---------------------------------------------------------------------------
#  Swap the kernel
# ---------------------------------------------------------------------------
info "Unpacking..."
"${MB[@]}" unpack boot.img || die "magiskboot unpack failed"

[ -f kernel ] || die "No kernel found inside boot.img"
info "Stock kernel: $(stat -c%s kernel) bytes"

cp "${OUT}/Image" kernel
info "Replaced with our kernel: $(stat -c%s kernel) bytes"

info "Repacking..."
"${MB[@]}" repack boot.img || die "magiskboot repack failed"

[ -f new-boot.img ] || die "magiskboot produced no new-boot.img"

mkdir -p "${OUT}"
cp new-boot.img "${OUT}/boot-droidspaces.img"

info "Done -> build/boot-droidspaces.img ($(stat -c%s "${OUT}/boot-droidspaces.img") bytes)"
echo "Flash with:  fastboot flash boot boot-droidspaces.img"
echo "Or let APatch patch this file first, then flash APatch's output."
