#!/bin/bash
# Build the iOS 16.7.16 (iPhone 8, 20H392) root image for the OnePlus 3T on Linux.
# Run as your normal user from the repo root; it asks for sudo where it needs it
# (FUSE mounts, loop mount, root-owned files):
#
#   tools/op3t-build-root.sh /path/to/iPhone_4.7_P3_16.7.16_20H392_Restore.ipsw
#
# Output: research/ios16-root.img (raw HFS+, 16G) and research/ios16-root.simg
# (sparse, for `fastboot flash userdata`). Nothing is written to the phone.
#
# First-boot scope: no sweetgl.dylib (GPU GL needs the macOS iPhoneOS SDK) and
# no HEIC->PNG wallpapers (needs macOS sips). iOS renders on the CPU.
set -euo pipefail
ipsw=$(realpath "$1")
cd "$(dirname "$0")/.."
R=$PWD
W=$R/research/ipsw-8
OUT=$R/research/ios16-root.img
mkdir -p "$W"

# Identified from the IPSW's BuildManifest.plist (D20AP, Erase identity)
OS=087-86684-044.dmg SYSOS=087-86580-047.dmg APPOS=087-86715-047.dmg

echo "== 1/5 extracting disk images from the IPSW"
for f in $OS $SYSOS $APPOS; do
	[[ -s $W/$f ]] || unzip -o -q "$ipsw" "$f" -d "$W"
done

echo "== 2/5 building the HFS+ root (tools/mkiosroot.sh; ~20-40 min)"
if [[ -e $OUT ]]; then
	# Resume: a finished mkiosroot.sh copy holds ~180k files; a partial one is rebuilt by hand.
	files=$(python3 -I -c 'import struct,sys; f=open(sys.argv[1],"rb"); f.seek(1056); print(struct.unpack(">I", f.read(4))[0])' "$OUT")
	(( files > 100000 )) || { echo "$OUT has only $files files: remove it to rebuild" >&2; exit 1; }
	echo "$OUT already built ($files files): resuming at step 3"
else
	tools/mkiosroot.sh "$W/$OS" "$W/$SYSOS" "$W/$APPOS" "$OUT" 16G
fi

echo "== 3/5 applying bring-up tweaks (tools/sweet-root-tweaks.py)"
mnt=$(mktemp -d)
trap 'mountpoint -q "$mnt" && sudo umount "$mnt"; rmdir "$mnt" 2>/dev/null || true' EXIT
# Linux hfsprogs often reports "Volume header needs minor repair (1, 0)" on a
# fresh journaled volume and exits non-zero even after fixing it: not fatal.
sudo fsck.hfsplus -fy "$OUT" || echo "(fsck.hfsplus exit $?: continuing, the volume is mounted with -o force)"
sudo mount -t hfsplus -o loop,force "$OUT" "$mnt"
sudo python3 -I tools/sweet-root-tweaks.py "$mnt"

echo "== 4/5 moving staged stock apps into /Applications"
if sudo test -d "$mnt/private/var/staged_system_apps"; then
	for app in "$mnt"/private/var/staged_system_apps/*.app; do
		[[ -e $app ]] || continue
		name=${app##*/}
		sudo test -e "$mnt/Applications/$name" || sudo mv "$app" "$mnt/Applications/"
	done
fi
sync
sudo umount "$mnt"
sudo fsck.hfsplus -fy "$OUT" || true

echo "== 5/5 converting to a sparse image"
python3 -I tools/img2simg.py "$OUT" "${OUT%.img}.simg"
sha256sum "${OUT%.img}.simg" | tee "${OUT%.img}.simg.sha256"
echo "done: ${OUT%.img}.simg"
