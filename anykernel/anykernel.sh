### AnyKernel3 Ramdisk Mod Script
## osm0sis @ xda-developers
##
## Droidspaces kernel for the Xiaomi 11T Pro (vili / 2107113SG, SM8350 lahaina)

### AnyKernel setup
# global properties
properties() { '
kernel.string=Droidspaces kernel for Xiaomi 11T Pro (vili)
do.devicecheck=1
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
device.name1=vili
device.name2=2107113SG
device.name3=2107113SI
device.name4=vili_global
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties


### AnyKernel install
## boot files attributes
boot_attributes() {
set_perm_recursive 0 0 755 644 $RAMDISK/*;
set_perm_recursive 0 0 750 750 $RAMDISK/init* $RAMDISK/sbin;
} # end attributes

# boot shell variables
# vili is A/B (no recovery partition), boot header v3, dtb lives inside boot.img.
BLOCK=boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh;

# boot install
# Unpack the ramdisk too: that is what lets AK3 re-apply an existing Magisk /
# KernelSU patch to the new Image instead of silently dropping root.
dump_boot;

# No ramdisk edits needed: every Droidspaces requirement is compiled into the
# kernel by configs/droidspaces.config. The stock ramdisk is repacked as-is.

write_boot;
## end boot install
