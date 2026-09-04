# HPE SPP USB boot stick — ML350 Gen10 runbook

Built 2026-09-04 on macOS 26.6.2 (Apple silicon). Applied SPP 2026.07.00.00 to an HPE ProLiant
ML350 Gen10; run took just over an hour and completed successfully.

Companion files:
- `~/Downloads/spp-usb-build.sh` — the build script (resumable, idempotent, self-verifying)
- `~/.claude/plans/i-am-working-on-moonlit-feather.md` — the original plan

---

## 1. Why this shape

**Constraint.** HPE caps SPP USB media at 32 GB (the limit is in HPE's USB Key Utility). The stick
on hand was 64.2 GB, so it was split: a 29 GiB boot partition and a 30.8 GiB spare.

**Layout.** GPT, and partition 1 typed `EF00` (EFI System Partition) — the spec-correct target for
`\EFI\BOOT\BOOTX64.EFI` on removable media.

```
Number  Start (sector)    End (sector)  Size       Code  Name
   1            2048        60819455   29.0 GiB    EF00  SPP_BOOT   <- boots, all SPP content
   2        60819456       125313249   30.8 GiB    0700  SPARE      <- exFAT scratch, ignored by SPP
```

`sgdisk` does the partitioning, **not** `diskutil partitionDisk` — the latter always inserts its own
200 MB ESP ahead of your partitions, which is how the stick's original wrong layout arose.

Partition 1 must be **FAT32**. exFAT will not work: the SPP initrd's `HW_MODULES` list contains
`vfat` and no `exfat`.

---

## 2. Three facts that govern the build

These were established by reading the ISO and unpacking `system/initrd.img` (LZMA), not from HPE
documentation. They are the difference between a stick that boots and one that doesn't.

### 2.1 `usb/usbcreator.xml` is the authoritative recipe

The commonly-cited step — copy `grub_usb.cfg` over `grub.cfg` — is only 1 of 10 operations, and on
its own produces a stick that reaches the GRUB menu and then fails. The full set, from the
`<filesystem_commands>` block of `usb/usbcreator.xml` on the ISO:

| # | operation | why |
|---|---|---|
| 1–4 | `system/{vmlinuz,vmlinuz.sig,initrd.img,initrd.img.sig}` → partition root | `grub_usb.cfg` says `linux /vmlinuz`, `initrd /initrd.img` — the *root*, not `/system/` |
| 5 | `usb/usbkey/vesamenu.c32` → root | legacy BIOS/syslinux menu |
| 6 | `system/back.jpg` → `back.jpg` | legacy BIOS menu background |
| 7 | `usb/syslinux.cfg` → root | legacy BIOS |
| 8 | delete `efi/boot/grub.cfg` + `.sig` | the ISO version uses `media=cdrom` and `/system/vmlinuz` |
| 9–10 | `efi/boot/grub_usb.cfg` + `.sig` → `grub.cfg` + `.sig` | the USB variant |

**Every file moves with its `.sig`.** HPE's signed `bootx64.efi` pairs each file with a detached
signature; leaving a stale `grub.cfg.sig` beside a new `grub.cfg` is a boot failure.

One deviation from the XML: it names `usb/back.jpg`, which **does not exist** in this SPP. The Linux
creator script `usb/usbcreator.sh` uses `system/*.jpg` instead, so the build copies
`system/back.jpg`.

### 2.2 Boot media is found by marker file, not volume label

From `etc/initrd.default` inside `system/initrd.img`:

```sh
USBMARKERFILE=usb/sdgconfig
```

`supermount_blockdev()` walks every entry in `/proc/partitions`, mounts each as `-t vfat`, and keeps
the first one containing that file. Consequences:

- The FAT volume label is **irrelevant**. (`usbcreator.xml` declares `SPP2026070000`, which is 13
  characters and cannot even fit FAT32's 11-character label field.)
- **A second partition is harmless** — it simply fails the marker test. This is what makes the
  two-partition split safe.
- `usb/sdgconfig` must survive the build. Do not delete it.

Separately, `mount_fs()` reads `$MNTBOOT/system/squashfs.img`, so **`system/squashfs.img` (404 MB)
and `system/squashfs_sys.img` (200 MB) stay under `/system/`** — only the kernel and initrd move to
root.

### 2.3 FAT32's 4 GB file limit never binds

Largest files in this SPP: `pxe/spp2026070000/initrd.img` 447 MB, `system/squashfs.img` 404 MB,
`packages/cp071877.exe` 237 MB, `system/squashfs_sys.img` 200 MB, `system/initrd.img` 56 MB. There
is no `rootfs.img`. So no ext4/exFAT workaround is needed — and per §1, none would work anyway.

---

## 3. The build

```bash
hdiutil attach ~/Downloads/P97791_001_gen10spp-2026.07.00.00-SPP2026070000.2026_0806.19.iso
diskutil list                      # identify the stick, confirm the device name and size
sudo bash ~/Downloads/spp-usb-build.sh
```

The script runs six phases and aborts unless the target disk matches on name, sector count and
removability:

0. **Preflight** — identity check, 10 s abort window
1. **Repartition** — `sgdisk --zap-all`, then the two partitions above
2. **Format** — `newfs_msdos -F 32` on p1, `newfs_exfat` on p2
3. **Copy** — `COPYFILE_DISABLE=1 ditto --norsrc --noextattr --noacl` (~9.2 GB)
4. **Transform** — the 10 operations from §2.1
5. **Verify + eject** — 20 assertions, then a tree diff against the ISO

Resume after an interruption with a starting phase, e.g. `sudo bash ~/Downloads/spp-usb-build.sh 4`.
Phase 4 is idempotent and reports `already` for operations that previously landed.

### macOS gotchas, all hit during this build

| Symptom | Cause | Fix (already in the script) |
|---|---|---|
| `sgdisk: command not found` under sudo | `sudo` strips `/opt/homebrew/bin` from `PATH` | pin the absolute path |
| `Mountpoint /Volumes/SPP_BOOT does not exist` | `diskutil mount -mountPoint` needs the dir to pre-exist | `mkdir -p` first |
| mount check fails immediately after mounting | `msdosfs.kext` still loading; `diskutil info` lags | poll `mount` for up to 15 s |
| `cp: current working directory: No such file or directory` | the invoking shell's cwd was the volume you just reformatted; `cp` refuses a dead cwd, `mv` tolerates it | `cd /` at the top of the script |
| `._*` files littering FAT32 | AppleDouble resource forks | `COPYFILE_DISABLE=1` + `ditto --norsrc --noextattr` |
| Spotlight indexing the stick | default behaviour | `mdutil -i off` |

`/usr/bin/rsync` on macOS 26 is openrsync (protocol 29) and lacks the needed flags — use `ditto`.

### Verification

Three checks matter more than the rest; all three fail on a stick built with the `grub.cfg` copy alone:

```bash
B=/Volumes/SPP_BOOT
grep -c 'media=usb'      "$B/efi/boot/grub.cfg"   # 2  (ISO version says media=cdrom)
grep -c 'linux /vmlinuz' "$B/efi/boot/grub.cfg"   # 2  (ISO version says /system/vmlinuz)
cat "$B/usb/sdgconfig"                            # SPP2026070000
```

Then the strongest single check — anything beyond the ten §2.1 operations is a copy failure:

```bash
diff <(cd /Volumes/SPP2026070000 && find . -not -name '._*' | sed 's|^\./||' | sort) \
     <(cd "$B" && find . -not -name '._*' | sed 's|^\./||' | sort)
```

---

## 4. Running it on the server

1. Rear USB port (not the internal Type-A key header).
2. iLO remote console → power on → **F9** System Utilities → BIOS/Platform Configuration (RBSU) →
   Boot Options → **Boot Mode = UEFI Mode**.
3. **F11** One-Time Boot Menu → the USB entry.
4. At the GRUB menu, choose **Automatic Firmware Update**.
5. Expect "Copying root file system image to ramdisk" — that is the `cdcache` kernel argument
   pulling the 404 MB squashfs into RAM. Normal.
6. Runtime was **just over one hour**, unattended, ending in a successful reboot onto the new
   baseline.

### Use Automatic, not Interactive — Interactive needs a mouse

**Interactive Firmware Update presents a GUI that requires a working pointer.** Over the iLO remote
console without mouse capture, only the Smart information / SUM information screens are reachable;
the firmware update flow itself cannot be driven from the keyboard. The run was completed by
rebooting and selecting **Automatic Firmware Update** instead.

Automatic carries `TYPE=AUTOMATIC AUTOPOWEROFFONSUCCESS=no AUTOREBOOTONSUCCESS=yes` — it applies
everything applicable and reboots on success, with no prompts. That is the intended unattended path
and the one to use here.

---

## 5. Rebuilding for a future SPP

The build script hard-codes three things that change per release:

- the ISO mount point `/Volumes/SPP2026070000` (`SRC`)
- the expected `packages/` file count, 1690
- the expected `hp/swpackages/` file count, 3

Everything else is release-independent. Before trusting a new release, re-read its
`usb/usbcreator.xml` — that file is the contract, and HPE has changed it between generations. The
`usb/sdgconfig` marker mechanism (§2.2) has been stable for years but is worth a one-line check:

```bash
xz --format=lzma -dc /Volumes/<SPP>/system/initrd.img | strings | grep USBMARKERFILE
```

---

## 6. Alternative

iLO 5 Advanced virtual media can mount the SPP ISO directly over the network — no USB stick, no
partitioning, and no 32 GB limit. Worth using if the licence is present; the USB route exists for
when it is not.
