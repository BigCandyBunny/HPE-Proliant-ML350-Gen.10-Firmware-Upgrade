#!/bin/bash
# Build a GPT/UEFI SPP boot stick for HPE ProLiant ML350 Gen10.
# Run as: sudo bash /Users/leifnaess/Downloads/spp-usb-build.sh
# Plan: ~/.claude/plans/i-am-working-on-moonlit-feather.md

set -euo pipefail

# The invoking shell's cwd may have been deleted by an earlier run (it was the
# old SPP_BOOT mount). cp(1) refuses to run without a valid cwd; mv(1) does not.
cd /

DISK=disk4
SGDISK=/opt/homebrew/bin/sgdisk
SRC=/Volumes/SPP2026070000
B=/Volumes/SPP_BOOT
FAIL=0
START=${1:-1}

say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAIL=1; }

[ "$(id -u)" -eq 0 ] || { echo "must run under sudo"; exit 1; }
[ -x "$SGDISK" ]     || { echo "ABORT: $SGDISK missing (brew install gptfdisk)"; exit 1; }

# ---------------------------------------------------------------- Phase 0
say "Phase 0 — preflight"
NAME=$(diskutil info "$DISK" | awk -F': *' '/Device \/ Media Name/{print $2}' | xargs)
SIZE=$(diskutil info "$DISK" | awk -F'exactly | 512-Byte' '/Disk Size/{print $2}')
REMOV=$(diskutil info "$DISK" | awk -F': *' '/Removable Media/{print $2}' | xargs)
echo "  $DISK = '$NAME', $SIZE sectors, removable=$REMOV"
[ "$NAME" = "Flash Drive FIT" ] || { echo "ABORT: $DISK is not the Flash Drive FIT"; exit 1; }
[ "$REMOV" = "Removable" ]      || { echo "ABORT: $DISK is not removable"; exit 1; }
[ "$SIZE" = "125313283" ]       || { echo "ABORT: unexpected size $SIZE"; exit 1; }
[ -d "$SRC" ]                   || { echo "ABORT: $SRC not mounted"; exit 1; }
echo "  source: $SRC  ($(du -sh "$SRC" 2>/dev/null | cut -f1))"
echo "  starting at phase $START"

if [ "$START" -le 2 ]; then
echo
echo "  *** THIS WILL ERASE ALL OF $DISK ***"
echo "  Ctrl-C within 10s to abort."
sleep 10
fi

# ---------------------------------------------------------------- Phase 1
if [ "$START" -le 1 ]; then
say "Phase 1 — repartition (GPT)"
diskutil unmountDisk force "/dev/$DISK"
"$SGDISK" --zap-all "/dev/$DISK"
"$SGDISK" -n 1:2048:+29G -t 1:EF00 -c 1:SPP_BOOT "/dev/$DISK"
"$SGDISK" -n 2:0:0       -t 2:0700 -c 2:SPARE    "/dev/$DISK"
"$SGDISK" -p "/dev/$DISK"

# wait for macOS to publish the new partition nodes
for i in $(seq 1 30); do
  [ -e "/dev/${DISK}s1" ] && [ -e "/dev/${DISK}s2" ] && break
  diskutil unmountDisk force "/dev/$DISK" >/dev/null 2>&1 || true
  sleep 1
done
[ -e "/dev/${DISK}s1" ] || { echo "ABORT: /dev/${DISK}s1 never appeared — eject/reinsert and rerun"; exit 1; }
diskutil list "$DISK"
fi

# ---------------------------------------------------------------- Phase 2
if [ "$START" -le 2 ]; then
say "Phase 2 — format"
diskutil unmountDisk force "/dev/$DISK" >/dev/null 2>&1 || true
newfs_msdos -F 32 -v SPP_BOOT "/dev/r${DISK}s1"
newfs_exfat  -v SPARE          "/dev/r${DISK}s2"
fi

# ---------------------------------------------------------------- Phase 3
say "Phase 3 — mount ESP"
if ! mount | grep -q "^/dev/${DISK}s1 on $B "; then
  mkdir -p "$B"
  diskutil mount -mountPoint "$B" "/dev/${DISK}s1" 2>/dev/null \
    || mount -t msdos "/dev/${DISK}s1" "$B"
fi
# msdosfs.kext can still be loading; give the mount table time to settle
for i in $(seq 1 15); do
  mount | grep -q "^/dev/${DISK}s1 on $B " && break
  sleep 1
done
mount | grep "^/dev/${DISK}s1 on $B " \
  || { echo "ABORT: /dev/${DISK}s1 is not mounted at $B"; exit 1; }

if [ "$START" -le 3 ]; then
say "Phase 3 — copy (~9.3 GB, this takes a while)"
mdutil -i off "$B" >/dev/null 2>&1 || true
COPYFILE_DISABLE=1 ditto --norsrc --noextattr --noacl "$SRC" "$B"
echo "  copy done"
fi

# ---------------------------------------------------------------- Phase 4
# Idempotent: safe to re-run after a partial pass.
say "Phase 4 — HPE usbcreator.xml transform"
xmv() {  # src dst
  if   [ -e "$1" ]; then mv "$1" "$2"; echo "  moved    ${1#$B/} -> ${2#$B/}"
  elif [ -e "$2" ]; then echo "  already  ${2#$B/}"
  else bad "neither ${1#$B/} nor ${2#$B/} exists"; fi
}
xmv "$B/system/initrd.img"       "$B/initrd.img"
xmv "$B/system/initrd.img.sig"   "$B/initrd.img.sig"
xmv "$B/system/vmlinuz"          "$B/vmlinuz"
xmv "$B/system/vmlinuz.sig"      "$B/vmlinuz.sig"
xmv "$B/usb/usbkey/vesamenu.c32" "$B/vesamenu.c32"
if [ -e "$B/back.jpg" ]; then echo "  already  back.jpg"
else cp "$B/system/back.jpg" "$B/back.jpg"; echo "  copied   system/back.jpg -> back.jpg"; fi
xmv "$B/usb/syslinux.cfg"        "$B/syslinux.cfg"
# grub swap is naturally idempotent: only fires while grub_usb.cfg still exists
if [ -e "$B/efi/boot/grub_usb.cfg" ]; then
  rm -f "$B/efi/boot/grub.cfg" "$B/efi/boot/grub.cfg.sig"
  mv "$B/efi/boot/grub_usb.cfg"     "$B/efi/boot/grub.cfg"
  mv "$B/efi/boot/grub_usb.cfg.sig" "$B/efi/boot/grub.cfg.sig"
  echo "  swapped  grub_usb.cfg{,.sig} -> grub.cfg{,.sig}"
else
  echo "  already  grub.cfg swapped"
fi

# ---------------------------------------------------------------- Phase 5
say "Phase 5 — clean"
dot_clean -m "$B" 2>/dev/null || true
rm -rf "$B/.Spotlight-V100" "$B/.fseventsd"

say "Phase 5 — verify"
for f in vmlinuz vmlinuz.sig initrd.img initrd.img.sig syslinux.cfg vesamenu.c32 back.jpg; do
  [ -f "$B/$f" ] && ok "root/$f  ($(stat -f %z "$B/$f") bytes)" || bad "root/$f MISSING"
done
for f in bootx64.efi bootx64.efi.sig grub.cfg grub.cfg.sig; do
  [ -f "$B/efi/boot/$f" ] && ok "efi/boot/$f  ($(stat -f %z "$B/efi/boot/$f") bytes)" || bad "efi/boot/$f MISSING"
done
[ ! -e "$B/efi/boot/grub_usb.cfg" ] && ok "grub_usb.cfg consumed" || bad "grub_usb.cfg still present"

n=$(grep -c 'media=usb' "$B/efi/boot/grub.cfg" || true)
[ "$n" = "2" ] && ok "grub.cfg has 2x media=usb" || bad "grub.cfg media=usb count=$n (want 2) — WRONG CONFIG"
n=$(grep -c 'linux /vmlinuz' "$B/efi/boot/grub.cfg" || true)
[ "$n" = "2" ] && ok "grub.cfg loads /vmlinuz from root" || bad "grub.cfg /vmlinuz count=$n (want 2)"

m=$(cat "$B/usb/sdgconfig" 2>/dev/null || echo MISSING)
[ "$m" = "SPP2026070000" ] && ok "media marker usb/sdgconfig = $m" || bad "usb/sdgconfig = $m"

for f in squashfs.img squashfs_sys.img; do
  [ -f "$B/system/$f" ] && ok "system/$f  ($(stat -f %z "$B/system/$f") bytes)" || bad "system/$f MISSING"
done

n=$(ls "$B/packages" | wc -l | xargs)
[ "$n" = "1690" ] && ok "packages/ = 1690 files" || bad "packages/ = $n (want 1690)"
n=$(ls "$B/hp/swpackages" 2>/dev/null | wc -l | xargs)
[ "$n" = "3" ] && ok "hp/swpackages/ = 3 files" || bad "hp/swpackages/ = $n (want 3)"

n=$(find "$B" -type f -size +4000000k | wc -l | xargs)
[ "$n" = "0" ] && ok "no file exceeds 4 GB" || bad "$n file(s) over 4 GB on FAT32"

say "Phase 5 — tree diff vs ISO (expect ONLY the 10 Phase-4 moves)"
diff <(cd "$SRC" && find . -not -name '._*' | sed 's|^\./||' | sort) \
     <(cd "$B"   && find . -not -name '._*' | sed 's|^\./||' | sort) || true

say "Phase 5 — partition table"
"$SGDISK" -p "/dev/$DISK"
df -h "$B"

say "RESULT"
if [ "$FAIL" -eq 0 ]; then
  printf '  \033[32mALL CHECKS PASSED\033[0m — ejecting\n'
  diskutil eject "/dev/$DISK"
  echo "  Stick ejected. Proceed to Phase 6 (boot the server)."
else
  printf '  \033[31mONE OR MORE CHECKS FAILED\033[0m — stick left mounted at %s for inspection\n' "$B"
  exit 1
fi
