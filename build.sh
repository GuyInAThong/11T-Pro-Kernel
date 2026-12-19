#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Droidspaces-enabled kernel build for Xiaomi 11T Pro (vili / SM8350 lahaina).
#
# Source : DerpFest-Devices/kernel_xiaomi_sm8350, branch 14 (Linux 5.4.268, qGKI)
# Toolchain: Snapdragon LLVM 10.0.9 + ARM GNU 14.2 (5.4 qGKI still needs a real
#            GCC cross compiler alongside clang)
#
# Build recipe adapted from ravindu644/Android-Kernel-Tutorials build_qGKI.sh
# (GPL-2.0-or-later), made non-interactive for CI.
#
# Usage (from the repo root, on x86_64 Linux):
#   chmod +x build.sh && ./build.sh

set -euo pipefail

# ---------------------------------------------------------------------------
#  SETTINGS
# ---------------------------------------------------------------------------
# DerpFest v17 for vili builds its kernel from LineageOS upstream, not from
# DerpFest-Devices/kernel_xiaomi_sm8350 (which only has a branch "14", Linux
# 5.4.268, localversion "-perf"). A v17 device reports:
#
#   uname -r   5.4.302-qgki-g<sha>
#   vermagic   5.4.302-qgki-g<sha> SMP preempt mod_unload modversions aarch64
#
# lineage-24.0 is SUBLEVEL=302 with CONFIG_LOCALVERSION="-qgki", and its
# device tree carries VENDOR_SECURITY_PATCH := 2025-11-01, matching the
# device's ro.vendor.build.security_patch. Build anything else and the
# vermagic will not match the stock modules in /vendor/lib/modules/.
KERNEL_REPO="${KERNEL_REPO:-https://github.com/LineageOS/android_kernel_xiaomi_sm8350}"
KERNEL_BRANCH="${KERNEL_BRANCH:-lineage-24.0}"
DEVICE="${DEVICE:-vili}"

# The exact release string this kernel must produce, so the stock vendor
# modules keep loading. Read it off the target device with `uname -r`.
# Leave empty to accept whatever the tree produces (not recommended).
EXPECTED_RELEASE="${EXPECTED_RELEASE:-}"

# Which ANDROID_KABI padding slots the SYSVIPC patch should move sysvsem and
# sysvshm into: 6_7_8 (default, what the Droidspaces guide says to try first),
# 3_4_5 or 1_2_3. Switch if the phone bootloops: that means the vendor already
# uses one of the chosen slots for a field of its own.
KABI_SLOTS="${KABI_SLOTS:-6_7_8}"

# Optional debug config variant. Set to "debug-nomodversions" to disable
# CONFIG_MODVERSIONS and allow modules to load without vermagic checks.
# This helps isolate whether bootloops are from module rejection or from SYSVIPC.
CONFIG_VARIANT="${CONFIG_VARIANT:-}"

# Exactly the chain DerpFest's device_xiaomi_sm8350-common uses, plus vili's own
# fragment and our Droidspaces fragment last so it wins any conflict.
DEFCONFIG="vendor/lahaina-qgki_defconfig"
FRAGMENTS=(
    "vendor/debugfs.config"
    "vendor/xiaomi_QGKI.config"
    "vendor/vili_QGKI.config"
)

# Add the config fragment based on variant selection.
if [ -n "${CONFIG_VARIANT}" ]; then
    FRAGMENTS+=("vendor/droidspaces-${CONFIG_VARIANT}.config")
else
    FRAGMENTS+=("vendor/droidspaces.config")
fi

KERNEL_IMAGE="Image"
export KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-droidspaces}"
export KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-github-actions}"
# ---------------------------------------------------------------------------

REPO_ROOT="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
KERNEL_ROOT="${REPO_ROOT}/kernel"
OUT_DIR="${KERNEL_ROOT}/out"
TC_DIR="${TC_DIR:-${HOME}/toolchains}"
CLANG="${TC_DIR}/snapdragon-llvm-10.0.9"
GCC="${TC_DIR}/arm-gnu-14.2"
COMPAT="${TC_DIR}/.compat"

info(){ echo -e "\n[INFO]: $*\n"; }
die(){ echo -e "\n[ERROR]: $*\n" >&2; exit 1; }

# fetch <dir> <url> [strip-components] -- no-op if <dir> already exists
fetch(){
    [ -d "$1" ] && { info "$(basename "$1") already present, skipping."; return 0; }
    info "Downloading $(basename "$1")..."
    mkdir -p "$1"
    local z=z; case "$2" in *.xz) z=J;; esac   # tar can't sniff compression off a pipe
    curl -Lf --progress-bar "$2" | tar -x"$z" -C "$1" --strip-components="${3:-0}" \
        || { rm -rf "$1"; die "Failed to download $2"; }
}

# ---------------------------------------------------------------------------
#  01. Dependencies
# ---------------------------------------------------------------------------
install_deps(){
    command -v apt-get >/dev/null || { info "Not a Debian host, install deps yourself."; return 0; }
    info "Installing build dependencies..."
    sudo apt-get update -qq
    sudo apt-get install -y -qq --no-install-recommends \
        build-essential bc bison flex patch pkg-config git curl tar xz-utils zip unzip \
        cpio rsync kmod perl python3 python-is-python3 libssl-dev libelf-dev pahole \
        libncurses-dev zlib1g-dev libyaml-dev lz4 zstd device-tree-compiler \
        || die "apt failed"
}

# ---------------------------------------------------------------------------
#  02. Kernel source
# ---------------------------------------------------------------------------
clone_kernel(){
    if [ -d "${KERNEL_ROOT}/.git" ]; then
        info "Kernel source already cloned."
        return 0
    fi
    info "Cloning ${KERNEL_REPO} (branch ${KERNEL_BRANCH})..."
    git clone --depth=1 -b "${KERNEL_BRANCH}" "${KERNEL_REPO}" "${KERNEL_ROOT}" \
        || die "Kernel clone failed"
}

# ---------------------------------------------------------------------------
#  03. Droidspaces kABI patches + config fragment
# ---------------------------------------------------------------------------
apply_droidspaces(){
    cd "${KERNEL_ROOT}"

    # Pick the SYSVIPC patch for the requested padding slots. The default
    # 6/7/8 patch lives in patches/; the alternatives live in patches/variants/.
    local sysvipc_patch
    if [ "${KABI_SLOTS}" = "6_7_8" ]; then
        sysvipc_patch="${REPO_ROOT}/patches/001-sysvipc-kabi.patch"
    else
        sysvipc_patch="${REPO_ROOT}/patches/variants/001-sysvipc-kabi-${KABI_SLOTS}.patch"
        [ -f "${sysvipc_patch}" ] \
            || die "No SYSVIPC patch for KABI_SLOTS=${KABI_SLOTS} (expected ${sysvipc_patch})"
    fi
    info "SYSVIPC padding slots: ${KABI_SLOTS}"

    local p
    for p in "${sysvipc_patch}" "${REPO_ROOT}"/patches/002-*.patch; do
        [ -e "$p" ] || continue
        if patch -p1 -R --dry-run --silent < "$p" >/dev/null 2>&1; then
            info "Already applied, skipping: $(basename "$p")"
            continue
        fi
        info "Applying $(basename "$p")..."
        patch -p1 --no-backup-if-mismatch < "$p" || die "Failed to apply $(basename "$p")"
    done

    info "Installing Droidspaces config fragment..."
    cp "${REPO_ROOT}/configs/droidspaces.config" \
       "${KERNEL_ROOT}/arch/arm64/configs/vendor/droidspaces.config"

    # The vendor defconfig hard-disables PID_NS. merge_config.sh warns and takes
    # the later value anyway, but strip it so the warning isn't mistaken for an error.
    sed -i '/^# CONFIG_PID_NS is not set$/d' \
        "${KERNEL_ROOT}/arch/arm64/configs/${DEFCONFIG}"

    # ---------------------------------------------------------------------
    # Pin the kernel release string to the stock one.
    #
    # scripts/setlocalversion builds the release as:
    #     <kernelversion><CONFIG_LOCALVERSION><scm_version()>
    # and scm_version() returns the contents of .scmversion verbatim if that
    # file exists. Otherwise, with CONFIG_LOCALVERSION_AUTO unset, it appends a
    # bare "+" for an untagged tree and "-dirty" for a modified one. A
    # --depth=1 clone has no tags and the patches above modify the tree, so
    # without this the release picks up junk suffixes.
    #
    # Getting this wrong bootloops the phone. The stock vendor modules carry
    #     vermagic=<release> SMP preempt mod_unload modversions aarch64
    # and live in /vendor/lib/modules/; the kernel refuses any module whose
    # vermagic does not match byte for byte, so a single stray character means
    # no vendor module loads at all: no display, no touch, no storage.
    #
    # If EXPECTED_RELEASE is set we write exactly the suffix needed to
    # reproduce it, so the release comes out identical to the device's.
    local kver localver suffix
    kver="$(make -s kernelversion)"
    localver="$(sed -n 's/^CONFIG_LOCALVERSION="\(.*\)"$/\1/p' \
                "${KERNEL_ROOT}/arch/arm64/configs/${DEFCONFIG}" | head -1)"

    if [ -n "${EXPECTED_RELEASE}" ]; then
        case "${EXPECTED_RELEASE}" in
            "${kver}${localver}"*) ;;
            *) die "EXPECTED_RELEASE='${EXPECTED_RELEASE}' cannot come from this tree.
This tree builds '${kver}${localver}...'. You are almost certainly on the
wrong KERNEL_REPO/KERNEL_BRANCH for the ROM installed on the device." ;;
        esac
        suffix="${EXPECTED_RELEASE#"${kver}${localver}"}"
        info "Pinning release to '${EXPECTED_RELEASE}' (.scmversion='${suffix}')"
        printf '%s' "${suffix}" > "${KERNEL_ROOT}/.scmversion"
    else
        info "Pinning the kernel release string (empty .scmversion)..."
        : > "${KERNEL_ROOT}/.scmversion"
    fi
}

# ---------------------------------------------------------------------------
#  04. Toolchains
# ---------------------------------------------------------------------------
setup_toolchains(){
    mkdir -p "${TC_DIR}"
    fetch "${CLANG}" \
        "https://github.com/ravindu644/Android-Kernel-Tutorials/releases/download/toolchains/llvm-arm-toolchain-ship-10.0.9.tar.gz" 2
    fetch "${GCC}" \
        "https://github.com/ravindu644/Android-Kernel-Tutorials/releases/download/toolchains/arm-gnu-toolchain-14.2.rel1-x86_64-aarch64-none-linux-gnu.tar.xz" 1

    # Snapdragon LLVM wants libtinfo.so.5, which no current distro ships.
    # Point it at the system libtinfo.so.6 instead.
    # (no grep -q: closing the pipe early makes ldconfig die of SIGPIPE, and
    #  pipefail would then kill the script without a word)
    if ! ldconfig -p | grep "libtinfo\.so\.5" >/dev/null; then
        local tinfo
        tinfo="$(ldconfig -p | awk '/libtinfo\.so\.6/ && !seen++ {print $NF}')"
        [ -n "${tinfo}" ] || die "No libtinfo found -- install ncurses and try again."
        mkdir -p "${COMPAT}" && ln -sf "${tinfo}" "${COMPAT}/libtinfo.so.5"
    fi

    export PATH="${CLANG}/bin:${GCC}/bin:${PATH}"
    export LD_LIBRARY_PATH="${COMPAT}:${CLANG}/lib:${CLANG}/lib64:${LD_LIBRARY_PATH:-}"
}

# ---------------------------------------------------------------------------
#  05. Verify the Droidspaces options actually landed in .config
# ---------------------------------------------------------------------------
verify_config(){
    local required=(
        CONFIG_SYSVIPC CONFIG_POSIX_MQUEUE CONFIG_IPC_NS CONFIG_PID_NS
        CONFIG_DEVTMPFS CONFIG_NETFILTER_XT_MATCH_ADDRTYPE CONFIG_NAMESPACES
        CONFIG_NET_NS CONFIG_VETH CONFIG_USER_NS CONFIG_OVERLAY_FS
        CONFIG_CGROUPS CONFIG_MEMCG CONFIG_CPUSETS
    )
    local opt missing=()
    info "Verifying Droidspaces options in .config..."
    for opt in "${required[@]}"; do
        if grep -qE "^${opt}=(y|m)$" "${OUT_DIR}/.config"; then
            echo "  OK      ${opt}"
        else
            echo "  MISSING ${opt}"
            missing+=("${opt}")
        fi
    done

    # These two must NOT be on: they break the kABI and bootloop the device.
    for opt in CONFIG_CFS_BANDWIDTH CONFIG_CGROUP_PIDS; do
        if grep -qE "^${opt}=y$" "${OUT_DIR}/.config"; then
            die "${opt} is enabled. It breaks the GKI kABI and will bootloop the phone."
        fi
        echo "  OK      ${opt} is off (kABI safe)"
    done

    # In debug-nomodversions variant, CONFIG_MODVERSIONS should be off.
    if [ "${CONFIG_VARIANT}" = "debug-nomodversions" ]; then
        if grep -qE "^CONFIG_MODVERSIONS=y$" "${OUT_DIR}/.config"; then
            die "CONFIG_MODVERSIONS is on, but debug variant should have it off."
        fi
        echo "  OK      CONFIG_MODVERSIONS is off (debug variant)"
    fi

    [ "${#missing[@]}" = 0 ] || die "Missing required options: ${missing[*]}"
}

# ---------------------------------------------------------------------------
#  05b. The kernel release string must match the stock one exactly
# ---------------------------------------------------------------------------
# The stock vendor modules are installed under
# /vendor_dlkm/lib/modules/<kernelrelease>/. If our release string differs by
# even one character the kernel finds no modules and the phone bootloops, so
# this is a hard gate rather than a warning.
verify_kernelrelease(){
    local release
    release="$(cat "${OUT_DIR}/include/config/kernel.release" 2>/dev/null || true)"
    [ -n "${release}" ] || die "Could not read the built kernel release string"

    info "Kernel release: ${release}"

    case "${release}" in
        *+|*-dirty|*-dirty+)
            die "Kernel release '${release}' carries a '+' or '-dirty' suffix.
scripts/setlocalversion ran against an untagged or dirty tree. The stock
vendor modules would be rejected for a vermagic mismatch and the phone would
bootloop." ;;
    esac

    if [ -n "${EXPECTED_RELEASE}" ]; then
        if [ "${release}" != "${EXPECTED_RELEASE}" ]; then
            die "Kernel release is '${release}' but the device needs '${EXPECTED_RELEASE}'.
The stock vendor modules in /vendor/lib/modules/ carry
  vermagic=${EXPECTED_RELEASE} SMP preempt mod_unload modversions aarch64
and the kernel rejects any module whose vermagic differs, so flashing this
would bootloop the phone. Check KERNEL_REPO/KERNEL_BRANCH against the ROM."
        fi
        echo "  OK      matches the device's uname -r exactly"
    else
        echo "  WARN    EXPECTED_RELEASE not set; release not checked against a device"
    fi
}

# ---------------------------------------------------------------------------
#  06. Build
# ---------------------------------------------------------------------------
build_kernel(){
    cd "${KERNEL_ROOT}"

    local MAKE_ARGS=(
        -j"$(nproc)"
        ARCH=arm64
        O="${OUT_DIR}"
        CC=clang
        CROSS_COMPILE=aarch64-none-linux-gnu-
        CLANG_TRIPLE=aarch64-linux-gnu-
        TARGET_PRODUCT="${DEVICE}"
    )

    info "Kernel $(make kernelversion) | device: ${DEVICE} | defconfig: ${DEFCONFIG}"

    # Base defconfig, then merge every fragment on top. kbuild's %.config rule
    # calls merge_config.sh -m, so later files override earlier ones.
    make "${MAKE_ARGS[@]}" "${DEFCONFIG}" || die "Failed to write .config"
    make "${MAKE_ARGS[@]}" "${FRAGMENTS[@]}" || die "Failed to merge config fragments"
    make "${MAKE_ARGS[@]}" olddefconfig || die "olddefconfig failed"

    verify_config

    make "${MAKE_ARGS[@]}" "${KERNEL_IMAGE}" dtbs || die "Build failed"

    verify_kernelrelease

    mkdir -p "${REPO_ROOT}/build"
    cp "${OUT_DIR}/arch/arm64/boot/${KERNEL_IMAGE}" "${REPO_ROOT}/build/"
    cp "${OUT_DIR}/.config" "${REPO_ROOT}/build/kernel-config.txt"

    # dtb for repacking boot.img (BOARD_INCLUDE_DTB_IN_BOOTIMG := true)
    find "${OUT_DIR}/arch/arm64/boot/dts/vendor/qcom" -name "*${DEVICE}*.dtb" \
        -exec cat {} + > "${REPO_ROOT}/build/dtb" 2>/dev/null || true
    [ -s "${REPO_ROOT}/build/dtb" ] || rm -f "${REPO_ROOT}/build/dtb"

    info "Done -> build/${KERNEL_IMAGE}"
}

install_deps
clone_kernel
apply_droidspaces
setup_toolchains
build_kernel

