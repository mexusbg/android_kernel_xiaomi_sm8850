### AnyKernel3 Ramdisk Mod Script
## nezha-kernel (Xiaomi 17 / sm8850, GKI 6.12 android16-6, 4k)

### AnyKernel setup
# global properties
properties() { '
kernel.string=nezha-kernel
do.devicecheck=1
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
device.name1=nezha
device.name2=popsicle
device.name3=pandora
device.name4=pudding
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties


### Target slot selection
# Always flash the slot that will boot NEXT:
#   - first install / normal update: next boot = running slot  -> active
#   - OTA installed, not rebooted yet: update_engine has already marked the
#     other slot active for next boot                          -> inactive
#   - flashed as OTA postinstall (/postinstall/tmp)            -> inactive (AK3 core)
# Manual override: put "-active" or "-inactive" in the zip file name.
# (A firmware guard further down refuses a mismatched stock kernel.)
nezha_slot_reason="";
case "$(basename "$ZIPFILE" .zip)" in
  *-inactive*) SLOT_SELECT=inactive; nezha_slot_reason="forced by zip name";;
  *-active*)   SLOT_SELECT=active;   nezha_slot_reason="forced by zip name";;
esac;

if [ ! "$SLOT_SELECT" -a ! -d /postinstall/tmp ]; then
  nezha_cur=$(getprop ro.boot.slot_suffix 2>/dev/null);
  nezha_next="";
  # 1) boot control HAL: which slot is marked active for next boot
  if command -v bootctl >/dev/null 2>&1; then
    case "$(bootctl get-active-boot-slot 2>/dev/null)" in
      0) nezha_next=_a;;
      1) nezha_next=_b;;
    esac;
  fi;
  if [ "$nezha_cur" -a "$nezha_next" ]; then
    if [ "$nezha_next" != "$nezha_cur" ]; then
      SLOT_SELECT=inactive; nezha_slot_reason="pending OTA: next boot slot $nezha_next (running $nezha_cur)";
    else
      SLOT_SELECT=active; nezha_slot_reason="no pending OTA: next boot slot = running $nezha_cur";
    fi;
  # 2) Virtual A/B: an applied-but-unbooted OTA leaves the snapshot "unverified"
  #    and update_engine has ALREADY switched the active slot to the other one.
  #    bootctl's HAL is unreachable on some devices (e.g. nezha: the only bootctl
  #    is KSU's shim, which errors), so read the snapshot state directly. Only the
  #    pre-reboot "unverified" state means the other slot boots next; "merging"
  #    means we are already ON the new slot, so it must NOT count as pending.
  elif command -v snapshotctl >/dev/null 2>&1 \
       && snapshotctl dump 2>/dev/null | grep -qi 'Update state: unverified'; then
    SLOT_SELECT=inactive; nezha_slot_reason="pending OTA (snapshot unverified): flashing the other slot";
  # 3) fallback: update_engine status (flag name differs across builds; best-effort)
  elif command -v update_engine_client >/dev/null 2>&1 \
       && update_engine_client --status 2>&1 | grep -q UPDATED_NEED_REBOOT; then
    SLOT_SELECT=inactive; nezha_slot_reason="update_engine: UPDATED_NEED_REBOOT";
  else
    SLOT_SELECT=active; nezha_slot_reason="no OTA signal found (default)";
  fi;
fi;
[ "$nezha_slot_reason" ] || nezha_slot_reason="OTA postinstall environment";


### AnyKernel install
## boot files attributes
boot_attributes() {
set_perm_recursive 0 0 755 644 $RAMDISK/*;
set_perm_recursive 0 0 750 750 $RAMDISK/init* $RAMDISK/sbin;
} # end attributes

# boot shell variables (GKI kernel lives in boot; ramdisk is in init_boot, untouched)
BLOCK=boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;
# This is a ramdisk-less GKI boot. AK3's Magisk auto-detection runs
# "magiskboot cpio ramdisk.cpio test" on a ramdisk that isn't there; the result
# can be mis-read as "Magisk detected", sending flash_boot down a patch path
# that keeps/patches the stock appended DTB and bloats the repacked kernel. We
# never want that path (our kernel has KSU built in), so skip the check.
NO_MAGISK_CHECK=1;

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh;

ui_print " " "Target slot: ${SLOT:-?} (${SLOT_SELECT:-active})" "Reason: $nezha_slot_reason" " ";

# boot install
split_boot; # kernel only, no ramdisk unpack

# Drop stock's appended DTB: our kernel ships in the zip as "Image-dtb", so
# ak3-core's flash_boot removes split_img/kernel_dtb for us (case *-dtb). This
# device takes its DTB from dtbo, and the running kernel boots with none
# appended, so the repacked boot is our Image only (no 20MB dtb re-append, no
# bloat) on every flasher - no reliance on $SPLITIMG paths here.

### Firmware guard
# This kernel matches ONE stock kernel (KMI + identity), recorded at build
# time in nezha-stock-release. OTAs normally keep the same stock kernel, so
# this passes silently. It only blocks when the target slot holds a stock
# kernel of another sublevel or KMI generation (e.g. 6.12.69-android16-6 ->
# 6.12.80-android16-6): its vendor modules may need symbols this build lacks
# (no wifi/modem, or no boot). Same sublevel + KMI generation with another
# build number only warns: the KMI is frozen and this build exports the full
# symbol set. A non-stock kernel in the slot can't tell us the firmware, so
# only warn. Override: "-force" in the zip name.
# Read the banner of the kernel currently in the target slot. Different flashers
# expose the dump differently, so try several sources: the raw dumped boot image
# ($BOOTIMG), the split-off kernel, and (last resort) the live block device. Use
# grep -a (strings isn't on every flasher). If none yield a banner, nezha_have is
# empty and the guard fails open (skips) rather than blocking a legitimate flash.
nezha_want=$(cat "$AKHOME/nezha-stock-release" 2>/dev/null);
nezha_have="";
for nezha_src in "$BOOTIMG" $(ls "$SPLITIMG"/kernel* 2>/dev/null | grep -v kernel_dtb) "$BLOCK"; do
  [ -e "$nezha_src" ] || continue;
  nezha_have=$(grep -a -o -m1 'Linux version [^ ]*' "$nezha_src" 2>/dev/null | cut -d' ' -f3);
  [ "$nezha_have" ] && break;
done;
nezha_wkmi=$(echo "$nezha_want" | cut -d- -f1-3); # 6.12.69-android16-6
case "$(basename "$ZIPFILE" .zip)" in *-force*) nezha_force=1;; esac;
if [ ! "$nezha_want" -o ! "$nezha_have" ]; then
  ui_print "Firmware guard: cannot read kernel versions, skipped";
elif [ "$nezha_have" = "$nezha_want" ]; then
  ui_print "Firmware guard: OK ($nezha_have)";
else
  case "$nezha_have" in
    "$nezha_wkmi"-g*-ab*)
      ui_print "Firmware guard: stock build changed, same KMI ($nezha_wkmi)" \
        "  was $nezha_want" "  now $nezha_have" "  flashing (KMI frozen)";;
    *-android*-g*-ab*)
      if [ "$nezha_force" ]; then
        ui_print "Firmware guard: MISMATCH, forced by zip name";
      else
        abort "Firmware mismatch - nothing flashed." \
          "Slot $SLOT stock kernel: $nezha_have" \
          "This zip is built for:  $nezha_want" \
          "Rebuild for the new firmware (nezha/fetch-stock.sh)," \
          "or add -force to the zip name.";
      fi;;
    *) ui_print "Firmware guard: slot has custom kernel ($nezha_have)" \
         "  cannot verify firmware; this zip is for $nezha_want";;
  esac;
fi;

flash_boot; # kernel only, no ramdisk repack
## end boot install

### Build stamp (identity-neutral)
# Record which build this is in a FILE, never in the kernel version: uname,
# /proc/version and config.gz stay byte-identical to stock (module vermagic
# depends on uname, and the whole point is to be indistinguishable). /data is
# mounted when flashing live (KSU manager / Kernel Flasher); in recovery it may
# not be, so this is best-effort and never fails the flash. Read it any time
# with: cat /data/adb/nezha_build
if [ -f "$AKHOME/nezha-build" ]; then
  if mkdir -p /data/adb 2>/dev/null && cp -f "$AKHOME/nezha-build" /data/adb/nezha_build 2>/dev/null; then
    chmod 600 /data/adb/nezha_build 2>/dev/null;
    ui_print " " "Build stamp -> /data/adb/nezha_build";
  else
    ui_print " " "Build stamp: /data not writable here; flash live to record it";
  fi;
fi;
