#!/bin/bash
# Install a file into the local iOS root image (research/ios16-root.img) and
# record which 1 MiB chunks changed, so tools/op3t-root-push.sh can update the
# phone's userdata with just those chunks (the image and the phone match).
#
#   sudo tools/op3t-root-install.sh SRC DEST_IN_ROOT MODE [OWNER:GROUP]
#   e.g. sudo tools/op3t-root-install.sh research/sweetgl/sweetgl.dylib /usr/lib/sweetgl.dylib 755
#
# Writes research/root-changed-chunks.txt (chunk indexes) for op3t-root-push.sh.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
src=$(realpath "$1") dest=$2 mode=$3 owner=${4:-0:0}
cd "$(dirname "$0")/.."
IMG=research/ios16-root.img
OUT=research/root-changed-chunks.txt
[[ -f $IMG ]] || { echo "no $IMG" >&2; exit 1; }
hashes() {
	python3 -I -c '
import hashlib, sys
with open(sys.argv[1], "rb") as f:
    while True:
        b = f.read(1 << 20)
        if not b:
            break
        print(hashlib.sha1(b).hexdigest())
' "$IMG"
}
echo "hashing $IMG (before)..."
hashes > research/.chunks-before
mnt=$(mktemp -d)
trap 'mountpoint -q "$mnt" && umount "$mnt"; rmdir "$mnt" 2>/dev/null || true' EXIT
mount -t hfsplus -o loop,force "$IMG" "$mnt"
install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$src" "$mnt$dest"
ls -l "$mnt$dest"
sync
umount "$mnt"
echo "hashing $IMG (after)..."
hashes > research/.chunks-after
paste -d' ' research/.chunks-before research/.chunks-after | awk '$1 != $2 {print NR - 1}' > "$OUT"
chmod 644 "$OUT" research/.chunks-before research/.chunks-after
echo "$(wc -l < "$OUT") changed 1 MiB chunks -> $OUT (push with tools/op3t-root-push.sh)"
