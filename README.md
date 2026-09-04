# HPE ProLiant ML350 Gen10 — firmware upgrade via SPP USB

Build a GPT/UEFI USB stick that boots an HPE Service Pack for ProLiant (SPP) on an ML350 Gen10,
from macOS, within HPE's 32 GB media cap.

Applied 2026-09-04 with SPP 2026.07.00.00. The update ran unattended for just over an hour and the
server came back on the 2026.07 baseline.

## Contents

| File | What it is |
| --- | --- |
| `spp-usb-build.sh` | The build script — resumable, idempotent, 20 self-checks, ejects only on a clean pass |
| `spp-usb-runbook.md` | Full runbook: why the layout, the three governing facts, gotchas, server procedure |
| `spp-usb-runbook.html` | The same runbook as a styled standalone page |

The SPP ISO is not in this repo — download it from HPE with a valid support entitlement.

## Quick start

```bash
hdiutil attach ~/Downloads/P97791_001_gen10spp-2026.07.00.00-SPP2026070000.2026_0806.19.iso
diskutil list                       # identify the stick
# edit DISK / the identity guards in spp-usb-build.sh to match, then:
sudo bash spp-usb-build.sh
```

Resume after an interruption with a starting phase, e.g. `sudo bash spp-usb-build.sh 4`.

## The three things that are not in HPE's documentation

1. **`usb/usbcreator.xml` on the ISO is the authoritative recipe** — ten file operations, not just
   the `grub_usb.cfg` → `grub.cfg` copy usually cited. `vmlinuz` and `initrd.img` must move from
   `/system/` to the partition root, and **every file moves with its detached `.sig`**.
2. **Boot media is found by marker file, not volume label.** The initrd sets
   `USBMARKERFILE=usb/sdgconfig` and mounts every vfat partition looking for it. So the FAT label is
   irrelevant, a second partition is harmless — and the boot partition must be FAT, never exFAT.
3. **No file in this SPP exceeds 4 GB**, so FAT32's file-size limit never binds. There is no
   `rootfs.img`; the root filesystem is `system/squashfs.img` and it stays under `/system/`.

## Partition layout

```
Number  Start (sector)    End (sector)  Size       Code  Name
   1            2048        60819455   29.0 GiB    EF00  SPP_BOOT   <- boots, all SPP content
   2        60819456       125313249   30.8 GiB    0700  SPARE      <- exFAT scratch, ignored by SPP
```

`sgdisk` does the partitioning, not `diskutil partitionDisk` — the latter always inserts its own
200 MB ESP ahead of your partitions.

## At the server

Boot Mode must be UEFI (F9 → RBSU → Boot Options), then F11 → the USB entry.

**Choose Automatic Firmware Update, not Interactive.** Interactive presents a GUI needing a working
pointer; over the iLO remote console without mouse capture only the Smart information / SUM
information screens are reachable and the update flow cannot be driven from the keyboard.

See `spp-usb-runbook.md` for the rest, including six macOS-specific gotchas and how to adapt the
script to a future SPP release.
