# 11T Pro Droidspaces Kernel

Build the DerpFest kernel for the **Xiaomi 11T Pro** (codename `vili`,
SoC `SM8350 lahaina`, Linux 5.4 qGKI) with the kernel-side patches that
[Droidspaces](https://github.com/ravindu644/Droidspaces-OSS) needs to run full
Linux containers.

Build runs in GitHub Actions on every push. No local Linux PC required.

---

## What's in here

| Path | What it is |
| --- | --- |
| `patches/001-sysvipc-kabi.patch` | Moves `sysv_sem` / `sysv_shm` into the Android KABI padding slots so `CONFIG_SYSVIPC` / `CONFIG_IPC_NS` can be enabled without changing the exported ABI (stock vendor modules keep loading). |
| `patches/002-posix-mqueue.patch` | Same trick for `user_struct.mq_bytes` on 5.10-or-lower GKI kernels. |
| `configs/droidspaces.config` | The config fragment: SYSVIPC, POSIX_MQUEUE, IPC_NS, PID_NS, DEVTMPFS, USER_NS, NAT netfilter bits, OverlayFS, etc. |
| `build.sh` | Single script that clones the kernel, applies the patches, merges the fragments, downloads the Snapdragon LLVM 10.0.9 + ARM GNU 14.2 toolchains, and builds `Image`. |
| `anykernel/anykernel.sh` | The [AnyKernel3](https://github.com/osm0sis/AnyKernel3) install script for `vili`: `BLOCK=boot`, `IS_SLOT_DEVICE=1`, device check against `vili` / `2107113SG`, no ramdisk edits. |
| `anykernel/banner` | Text shown in recovery while the zip flashes. |
| `package.sh` | Clones AnyKernel3, drops in our `anykernel.sh` + `Image` (+ `dtb`), and zips a flashable `Droidspaces-Kernel-vili-*.zip`. |
| `repack.sh` | Alternative to `package.sh`: swaps the kernel inside a stock `boot.img` with `magiskboot` and writes `build/boot-droidspaces.img` for fastboot. |
| `.github/workflows/build.yml` | CI that runs `build.sh` + `package.sh` on `ubuntu-22.04` and uploads the AnyKernel3 zip + `Image` + `.config` + device dtb. |

---

## Upstream the kABI patches are safe to enable

| Option | In stock defconfig | In Droidspaces fragment | ABI impact |
| --- | --- | --- | --- |
| `CONFIG_SYSVIPC` | off | **on** | changes `task_struct` → patch 001 moves it into KABI padding |
| `CONFIG_IPC_NS` | off | **on** | depends on SYSVIPC |
| `CONFIG_POSIX_MQUEUE` | off | **on** | changes `user_struct` → patch 002 moves it into KABI padding |
| `CONFIG_PID_NS` | `# ... is not set` | **on** | no structure change, safe |
| `CONFIG_DEVTMPFS`, `CONFIG_USER_NS`, `CONFIG_MACVLAN`, `CONFIG_IP_SET*`, `CONFIG_TMPFS_*`, IPv6 NAT, netfilter match/target bits | off | on | all kABI-safe |

Intentionally **off**, per the Droidspaces guide, because they *do* break kABI
and would bootloop the device:

- `CONFIG_CFS_BANDWIDTH` (needed by `--cpus`)
- `CONFIG_CGROUP_PIDS` (needed by `--pids-limit`)

`build.sh` fails the build if either of those ever appears in the final
`.config`, so a future defconfig change can't silently brick the phone.

---

## Build in the cloud (recommended)

1. Push this repo to GitHub (you already have: `GuyInAThong/11T-Pro-Kernel`).
2. Go to **Actions → Build Droidspaces kernel for vili → Run workflow**.
3. Wait ~20–40 min.
4. Grab the artifact (`droidspaces-kernel-vili-*`). It contains:
   - `AnyKernel3-*.zip` — **the flashable zip**
   - `Image-*` — the raw kernel image
   - `*.config` — the exact kernel config used
   - `dtb-*` — the vili device-tree blob (only if present)

Workflow also runs on every push that touches `patches/`, `configs/`,
`anykernel/`, `build.sh` or `package.sh`.

### Force a specific kernel branch

Workflow dispatch has a `kernel_branch` input. Default is `14` (Android 14 =
what DerpFest `vili` ships on). Change it if you need a newer branch after
DerpFest bumps.

---

## Build locally (optional)

On any x86_64 Ubuntu 22.04 (or Debian):

```bash
git clone https://github.com/GuyInAThong/11T-Pro-Kernel.git
cd 11T-Pro-Kernel
chmod +x build.sh package.sh
./build.sh
./package.sh
```

`build.sh` installs its own deps, downloads toolchains into `~/toolchains/`
(cached between runs) and leaves the result in `build/Image`. `package.sh` then
wraps it into `build/Droidspaces-Kernel-vili-<stamp>.zip`.

---

## Flashing

> **Make a full fastboot backup of the stock `boot` partition first.** If the
> device bootloops after flash, `fastboot flash boot stock-boot.img` restores
> it.

The DerpFest build for vili is A/B with a `boot` partition that includes the
dtb (`BOARD_INCLUDE_DTB_IN_BOOTIMG := true`). The kernel is replaced inside the
existing `boot` partition, never by flashing `Image` directly.

### Option A — AnyKernel3 zip (recommended)

1. Copy `AnyKernel3-droidspaces-kernel-vili-*.zip` to the phone.
2. Flash it one of these ways:
   - custom recovery (TWRP / OrangeFox) → **Install**, or
   - **Magisk / KernelSU / APatch → Modules → Install from storage**.
3. Reboot.

AnyKernel3 unpacks the current slot's `boot` partition, swaps the kernel (and
the `dtb`, if the zip carries one), and re-applies an existing Magisk/KernelSU
patch, so root survives. The zip refuses to install on anything whose
`ro.product.device` is not `vili` / `2107113SG` (`do.devicecheck=1`).

### Option B — repack boot.img by hand

`./repack.sh [stock-boot.img]` does this on Linux and writes
`build/boot-droidspaces.img`. Manually:

1. Pull the stock boot.img from the slot you'll flash to:

   ```bash
   adb reboot bootloader
   fastboot getvar current-slot          # e.g. "a"
   # From the DerpFest OTA zip, extract payload.bin, then:
   # https://github.com/vm03/payload_dumper  →  boot.img
   ```

2. Get `magiskboot` from the latest Magisk APK
   (`lib/arm64-v8a/libmagiskboot.so` → rename to `magiskboot`), and on a Linux
   box:

   ```bash
   magiskboot unpack boot.img
   cp /path/to/Image kernel        # overwrite the stock kernel
   magiskboot repack boot.img      # produces new-boot.img
   ```

3. Flash:

   ```bash
   fastboot flash boot new-boot.img
   fastboot reboot
   ```

### After either option

Open the Droidspaces app → **Settings → Requirements → Check Requirements**.
Everything under `[MUST HAVE]` and `[RECOMMENDED]` should pass, except
`--cpus` / `--pids-limit`, which need the two kABI-breaking options listed
above.

---

## Credits

- [DerpFest-Devices/kernel_xiaomi_sm8350](https://github.com/DerpFest-Devices/kernel_xiaomi_sm8350) — kernel source
- [ravindu644/Droidspaces-OSS](https://github.com/ravindu644/Droidspaces-OSS) — Droidspaces, kernel configuration guide, kABI patches
- [ravindu644/Android-Kernel-Tutorials](https://github.com/ravindu644/Android-Kernel-Tutorials) — the qGKI build script this repo's `build.sh` is adapted from (GPL-2.0-or-later)
- [osm0sis/AnyKernel3](https://github.com/osm0sis/AnyKernel3) — flashable zip template used by `package.sh`

---

## License

Same as the upstream kernel: **GPL-2.0**. Patches keep their original
`Signed-off-by:` lines.
