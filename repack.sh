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

# DerpFest publishes boot/vendor_boot/dtbo in a "recovery" folder next to the
# ROM zip, rebuilt with every release. Verified 2026-12-13 for v17: 201326592
# bytes, clean stock kernel 5.4.302-qgki-g344c9474cee5, no KernelPatch markers.
#
# SourceForge serves an HTML interstitial to HEAD requests but the real file to
# a following GET, so curl -L is required here.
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

# The stock boot must come from the same ROM build we targeted. If DerpFest
# ships a newer boot.img with a different kernel release, its ramdisk and
# vendor modules expect that release, and pairing it with our Image would
# bootloop the phone. Catch that here rather than on the device.
if [ -n "${EXPECTED_RELEASE:-}" ]; then
    # grep -a rather than strings: no binutils dependency, and it works the
    # same on a minimal runner. The [0-9] is required -- without it the match
    # lands on the kernel's own "Linux version %s" printk format string.
    STOCK_REL="$(grep -a -oE 'Linux version [0-9][^ ]*' kernel | head -1 | cut -d' ' -f3 || true)"
    if [ -z "${STOCK_REL}" ]; then
        info "WARNING: no banner in the stock kernel (compressed?), skipping the check."
    elif [ "${STOCK_REL}" != "${EXPECTED_RELEASE}" ]; then
        die "Stock boot.img kernel is '${STOCK_REL}' but EXPECTED_RELEASE is '${EXPECTED_RELEASE}'.
     The published boot.img no longer matches the ROM this build targets.
     Pass a matching stock boot.img as an argument, or update EXPECTED_RELEASE."
    else
        info "Stock boot.img kernel release matches: ${STOCK_REL}"
    fi
fi

# APatch/KernelPatch rewrites the kernel binary itself. Repacking an already
# patched boot would stack our kernel on someone else's patch, so refuse.
if grep -a -q 'KernelPatch' kernel; then
    die "The supplied boot.img is already APatch-patched. Use a clean stock boot.img."
fi

cp "${OUT}/Image" kernel
info "Replaced with our kernel: $(stat -c%s kernel) bytes"

info "Repacking..."
"${MB[@]}" repack boot.img || die "magiskboot repack failed"

[ -f new-boot.img ] || die "magiskboot produced no new-boot.img"

mkdir -p "${OUT}"
cp new-boot.img "${OUT}/boot-droidspaces.img"

# Prove our kernel actually landed in the repacked image, so a silently failed
# swap can never be published as a working artifact.
if [ -n "${EXPECTED_RELEASE:-}" ]; then
    NEW_REL="$(grep -a -oE 'Linux version [0-9][^ ]*' "${OUT}/boot-droidspaces.img" \
        | head -1 | cut -d' ' -f3 || true)"
    [ "${NEW_REL}" = "${EXPECTED_RELEASE}" ] \
        || die "Repacked image reports '${NEW_REL}', expected '${EXPECTED_RELEASE}'."
    # The release string alone is identical on the stock kernel, so also require
    # our own build host in the banner. This is the check that proves the swap.
    grep -a -q 'droidspaces@' "${OUT}/boot-droidspaces.img" \
        || die "Repacked image does not carry our build banner. The swap failed."
    info "Verified: repacked boot carries our kernel, release ${NEW_REL}"
fi

info "Done -> build/boot-droidspaces.img ($(stat -c%s "${OUT}/boot-droidspaces.img") bytes)"
echo
echo "This image is NOT rooted. APatch patches the kernel itself, so it must be"
echo "applied on top of this file, not the other way round:"
echo "  1. Copy boot-droidspaces.img to the phone."
echo "  2. APatch > Install > 'Select a boot image to patch' > pick this .img"
echo "  3. fastboot flash boot <APatch's output>   (or let APatch flash it)"
echo
echo "To run it without root, just: fastboot flash boot boot-droidspaces.img"
