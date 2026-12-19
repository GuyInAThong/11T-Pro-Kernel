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
| `patches/001-sysvipc-kabi.patch` | Moves `sysv_sem` / `sysv_shm` into Android KABI padding slots **6/7/8** so `CONFIG_SYSVIPC` / `CONFIG_IPC_NS` can be enabled without changing the exported ABI (stock vendor modules keep loading). |
| `patches/variants/001-sysvipc-kabi-{1_2_3,3_4_5}.patch` | The same patch using different padding slots. Select with `KABI_SLOTS=`; see [Bootloop](#bootloop-after-flashing). |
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
   - `boot-*.img` — **stock boot.img with our kernel swapped in.** Use this if
     you root with APatch, or if you want no root at all.
   - `AnyKernel3-*.zip` — **the flashable zip.** Use this with Magisk/KernelSU.
   - `Image-*` — the raw kernel image
   - `*.config` — the exact kernel config used
   - `dtb-*` — the vili device-tree blob (only if present)

See [section 0b](#0b-flash-in-the-right-order-or-the-kernel-gets-overwritten)
for which one you want — picking the wrong one silently leaves you on the
stock kernel.

Workflow also runs on every push that touches `patches/`, `configs/`,
`anykernel/`, `build.sh`, `package.sh` or `repack.sh`.

### Force a specific kernel branch

Workflow dispatch has a `kernel_branch` input, defaulting to `lineage-24.0`
(DerpFest v17 / Android 17). Use `14` only for the much older DerpFest v14.
There is also `expected_release`, which hard-fails the build unless the
compiled kernel reports exactly that `uname -r`, and `stock_boot_url`, the
stock `boot.img` that `boot-*.img` is built from — it must come from the same
ROM build, and the build aborts if its kernel release disagrees.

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

### Option A — `boot-*.img` (APatch users, and anyone not rooting)

APatch's KernelPatch rewrites the kernel binary, so it has to be applied on
top of our kernel rather than before it.

1. Copy `boot-droidspaces-kernel-vili-*.img` to the phone.
2. **APatch → Install → "Select a boot image to patch"** → pick that `.img`.
   (The picker only lists `.img` files, which is why the AnyKernel3 zip never
   shows up there.)
3. Let APatch flash the result, or `fastboot flash boot <APatch's output>`.
4. Reboot.

Without root, flash it directly: `fastboot flash boot boot-*.img`. The image
itself is not rooted.

### Option B — AnyKernel3 zip (Magisk / KernelSU users)

1. Copy `AnyKernel3-droidspaces-kernel-vili-*.zip` to the phone.
2. Flash it one of these ways:
   - custom recovery (TWRP / OrangeFox) → **Install**, or
   - **Magisk / KernelSU → Modules → Install from storage**.
3. Reboot.

AnyKernel3 unpacks the current slot's `boot` partition, swaps the kernel (and
the `dtb`, if the zip carries one), and re-applies an existing Magisk/KernelSU
ramdisk patch, so root survives. The zip refuses to install on anything whose
`ro.product.device` is not `vili` / `2107113SG` (`do.devicecheck=1`).

Do not use this route with APatch — see
[section 0b](#0b-flash-in-the-right-order-or-the-kernel-gets-overwritten).

### Option C — repack boot.img by hand

CI already does this and ships the result as `boot-*.img`, so you only need
this if you are building locally or want a different stock base.
`./repack.sh [stock-boot.img]` does it on Linux and writes
`build/boot-droidspaces.img`. With no argument it downloads the stock
`boot.img` DerpFest publishes in its `recovery/` folder next to the ROM zip.
Set `EXPECTED_RELEASE` and it will refuse a stock image from a different ROM
build, refuse one that is already APatch-patched, and verify our kernel really
landed in the output.

Manually:

1. Pull the stock boot.img from the slot you'll flash to:

   ```bash
   adb reboot bootloader
   fastboot getvar current-slot          # e.g. "a"
   # Or download DerpFest's published one:
   # https://sourceforge.net/projects/derpfest/files/vili/recovery/boot.img
   # Or from the OTA zip's payload.bin:
   # https://github.com/vm03/payload_dumper  →  boot.img
   ```

   Use a *clean* stock image. A boot pulled off a rooted phone already has
   APatch's KernelPatch in it, and stacking our kernel on that breaks root.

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

---

## Bootloop after flashing

Restore the stock boot image first, then work through the causes below:

```bash
fastboot flash boot stock-boot.img
fastboot reboot
```

### 0. The kernel must match the ROM you actually have

Run this **first**:

```bash
adb shell uname -r
```

| Output | Build with |
| --- | --- |
| `5.4.302-qgki-g344c9474cee5` | `KERNEL_REPO=https://github.com/LineageOS/android_kernel_xiaomi_sm8350`, `KERNEL_BRANCH=lineage-24.0` (DerpFest v17 / Android 17) — the default |
| `5.4.268-perf` | `KERNEL_REPO=https://github.com/DerpFest-Devices/kernel_xiaomi_sm8350`, `KERNEL_BRANCH=14` (DerpFest v14) |

Set `EXPECTED_RELEASE` to that exact string. `build.sh` reproduces it via
`.scmversion` and **fails the build** if the result differs.

The stock vendor modules in `/vendor/lib/modules/` carry
`vermagic=<release> SMP preempt mod_unload modversions aarch64`. The kernel
rejects any module whose vermagic differs byte for byte, so a kernel built from
the wrong branch bootloops the phone even though it compiles perfectly.

### 0b. Flash in the right order, or the kernel gets overwritten

**The correct order depends on which root solution you use**, because APatch
works differently from Magisk and KernelSU.

**APatch** — its KernelPatch component modifies the *kernel binary itself*, not
just the ramdisk. So APatch must be applied **on top of** our kernel:

```
1. Clean flash the ROM, finish setup, boot once.
2. Download boot-*.img from the release.
3. APatch > Install > "Select a boot image to patch" > pick boot-*.img
4. Let APatch flash the result (or fastboot flash boot <its output>).
```

Do **not** flash the AnyKernel3 zip in this flow. Flashing it over an APatched
boot replaces the patched kernel and root is gone; patching a stock `boot.img`
after the zip puts the stock kernel back. Note APatch's file picker only
accepts `.img` — it will never list a `.zip`.

**Magisk / KernelSU** — these patch only the ramdisk, so the kernel goes last:

```
1. Clean flash the ROM, finish setup, boot once.
2. Patch + flash Magisk/KernelSU on the STOCK boot image. Confirm root.
3. THEN flash AnyKernel3-*.zip last.
```

Other ways to silently lose the custom kernel:

- Flashing the AnyKernel3 zip **during** ROM install (before first boot) — the
  ROM's own `boot` image wins.
- Taking an OTA — it rewrites `boot`.

**Verifying.** `uname -r` is *not* sufficient: this kernel deliberately reports
the same release string as stock, so it reads identically either way. Check the
build banner instead:

```bash
adb shell cat /proc/version          # ours says droidspaces@github-actions
                                     # stock says build-user@build-host
adb shell "su -c 'zcat /proc/config.gz | grep SYSVIPC'"
```

### 1. The kernel release string must match the stock one exactly

The stock vendor modules carry a `vermagic` string equal to the kernel release,
and the kernel rejects any module whose vermagic differs. These trees leave
`CONFIG_LOCALVERSION_AUTO` off, so `scripts/setlocalversion` appends a bare `+`
when the tree sits on no annotated tag (a `--depth=1` clone has none) and
`-dirty` when it has uncommitted changes (applying the patches makes it dirty).
The release then picks up junk suffixes, **no vendor module loads at all**, and
the phone bootloops with no display, touch or storage.

This is not hypothetical — it is exactly what the first release did:

```
flashed build   5.4.268-perf-g522228bf6cdf-dirty    (both suffixes)
stock / needed  5.4.268-perf
```

`build.sh` writes `.scmversion` with precisely the suffix needed to reproduce
`EXPECTED_RELEASE`, and `verify_kernelrelease` fails the build on any mismatch
or on a stray `+` / `-dirty`. Check any build with:

```bash
cat kernel/out/include/config/kernel.release   # must equal EXPECTED_RELEASE
strings Image | grep -m1 'Linux version'
```

### 2. The padding slots may already be taken

The SYSVIPC patch parks `sysv_sem` / `sysv_shm` in three of `task_struct`'s
eight `ANDROID_KABI_RESERVE` slots. If this vendor already used one of them for
a field of its own, the ABI moves anyway and the vendor modules refuse to load.
Re-run the workflow with a different set — the **kabi_slots** input, or locally:

```bash
KABI_SLOTS=3_4_5 ./build.sh && ./package.sh
KABI_SLOTS=1_2_3 ./build.sh && ./package.sh
```

The artifact and release names carry the slots used (`kabi6_7_8`), so builds
are easy to tell apart.

### 3. Capture the reason

A bootlooping device usually still gives up its last kernel log:

```bash
fastboot oem dmesg                       # some bootloaders only
adb shell dmesg | grep -iE 'module|symbol|version magic'
```

`version magic ... should be ...` or `disagrees about version of symbol` in
that output means the release string or the kABI moved.

---

### After either option

Open the Droidspaces app → **Settings → Requirements → Check Requirements**.
Everything under `[MUST HAVE]` and `[RECOMMENDED]` should pass, except
`--cpus` / `--pids-limit`, which need the two kABI-breaking options listed
above.

---

## Credits

- [LineageOS/android_kernel_xiaomi_sm8350](https://github.com/LineageOS/android_kernel_xiaomi_sm8350) — kernel source for DerpFest v17 (`lineage-24.0`)
- [DerpFest-Devices/kernel_xiaomi_sm8350](https://github.com/DerpFest-Devices/kernel_xiaomi_sm8350) — kernel source for the older DerpFest v14 (`14`)
- [ravindu644/Droidspaces-OSS](https://github.com/ravindu644/Droidspaces-OSS) — Droidspaces, kernel configuration guide, kABI patches
- [ravindu644/Android-Kernel-Tutorials](https://github.com/ravindu644/Android-Kernel-Tutorials) — the qGKI build script this repo's `build.sh` is adapted from (GPL-2.0-or-later)
- [osm0sis/AnyKernel3](https://github.com/osm0sis/AnyKernel3) — flashable zip template used by `package.sh`

---

## License

Same as the upstream kernel: **GPL-2.0**. Patches keep their original
`Signed-off-by:` lines.
