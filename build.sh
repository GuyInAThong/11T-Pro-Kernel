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
KERNEL_REPO="${KERNEL_REPO:-https://github.com/DerpFest-Devices/kernel_xiaomi_sm8350}"
KERNEL_BRANCH="${KERNEL_BRANCH:-14}"
DEVICE="${DEVICE:-vili}"

# Which ANDROID_KABI padding slots the SYSVIPC patch should move sysvsem and
# sysvshm into: 6_7_8 (default, what the Droidspaces guide says to try first),
# 3_4_5 or 1_2_3. Switch if the phone bootloops: that means the vendor already
# uses one of the chosen slots for a field of its own.
KABI_SLOTS="${KABI_SLOTS:-6_7_8}"

# Exactly the chain DerpFest's device_xiaomi_sm8350-common uses, plus vili's own
# fragment and our Droidspaces fragment last so it wins any conflict.
DEFCONFIG="vendor/lahaina-qgki_defconfig"
FRAGMENTS=(
    "vendor/debugfs.config"
    "vendor/xiaomi_QGKI.config"
    "vendor/vili_QGKI.config"
    "vendor/droidspaces.config"
)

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
    # CONFIG_LOCALVERSION is "-perf" and CONFIG_LOCALVERSION_AUTO is not set,
    # so scripts/setlocalversion appends a bare "+" whenever the tree is not
    # sitting on an annotated tag, and "-dirty" when it has uncommitted
    # changes. A --depth=1 clone has no tags, and the patches above dirty the
    # tree, so the release would come out as "5.4.268-perf+" instead of the
    # stock "5.4.268-perf".
    #
    # That one character bootloops the phone: the stock vendor modules live in
    # /vendor_dlkm/lib/modules/5.4.268-perf/ and the kernel only ever looks in
    # /lib/modules/$(uname -r). With a "+" suffix that directory does not
    # exist, so no vendor module loads -- no display, no touch, no storage.
    #
    # An empty .scmversion short-circuits scm_version() and keeps the release
    # byte-for-byte identical to stock.
    info "Pinning the kernel release string (empty .scmversion)..."
    : > "${KERNEL_ROOT}/.scmversion"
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
    local release expected
    release="$(cat "${OUT_DIR}/include/config/kernel.release" 2>/dev/null || true)"
    [ -n "${release}" ] || die "Could not read the built kernel release string"

    expected="$(make -s ARCH=arm64 O="${OUT_DIR}" kernelversion)-perf"

    info "Kernel release: ${release}"
    if [ "${release}" != "${expected}" ]; then
        die "Kernel release is '${release}' but the stock modules need '${expected}'.
A trailing '+' or '-dirty' means scripts/setlocalversion ran against an
untagged or dirty tree. Flashing this bootloops the phone, because
/vendor_dlkm/lib/modules/${expected}/ would never be found."
    fi
    echo "  OK      matches the stock module directory name"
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

