#!/bin/bash
# Copy the changed 1 MiB chunks of research/ios16-root.img (listed by
# tools/op3t-root-install.sh) into the phone's userdata, from TWRP over adb,
# then check each chunk on the phone. Refuses if the phone has diverged from
# the image (iOS ran read-write since the last full write). Needs the phone in TWRP with /data and
# /sdcard unmounted (this script unmounts them).
#
#   tools/op3t-root-push.sh
set -euo pipefail
cd "$(dirname "$0")/.."
IMG=research/ios16-root.img
LIST=research/root-changed-chunks.txt
BLK=/dev/block/bootdevice/by-name/userdata
[[ -s $LIST ]] || { echo "nothing listed in $LIST" >&2; exit 1; }
adb get-state 2>/dev/null | grep -q recovery || { echo "phone is not in TWRP" >&2; exit 1; }
# grep -c exits 1 when it counts 0 (pipefail would read that as a failure): test the number.
mounted=$(adb shell 'umount /data 2>/dev/null; umount /sdcard 2>/dev/null; grep -c "$(readlink -f '"$BLK"')" /proc/mounts; true' | tr -d '\r')
[[ $mounted == 0 ]] || { echo "userdata is still mounted on the phone ($mounted mounts)" >&2; exit 1; }
# Safe only while the phone still holds the image's "before" state: once iOS
# has run read-write it writes its own metadata and files, and stale chunks
# from the PC image would corrupt the volume. Refuse unless every listed chunk
# on the phone matches research/.chunks-before.
stale=0
while read -r c; do
	r=$(adb shell "dd if=$BLK bs=1048576 skip=$c count=1 2>/dev/null | sha1sum" </dev/null | cut -c1-40)
	[[ $r == "$(sed -n "$((c + 1))p" research/.chunks-before)" ]] || stale=$((stale + 1))
done < "$LIST"
if (( stale )); then
	echo "refusing: $stale chunk(s) on the phone differ from the image's before-state (iOS has written" >&2
	echo "to the root since it was flashed). Rewrite the whole image instead." >&2
	exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
n=0
adb shell 'mkdir -p /tmp/op3t-chunks; rm -f /tmp/op3t-chunks/*'
while read -r c; do
	dd if="$IMG" of="$tmp/$c" bs=1M skip="$c" count=1 status=none
	n=$((n + 1))
done < "$LIST"
adb push "$tmp"/. /tmp/op3t-chunks/ >/dev/null
adb shell "cd /tmp/op3t-chunks && for c in \$(ls); do dd if=\$c of=$BLK bs=1048576 seek=\$c count=1 conv=notrunc 2>/dev/null || echo FAIL \$c; done; sync"
bad=0
while read -r c; do
	l=$(sha1sum "$tmp/$c" | cut -c1-40)
	r=$(adb shell "dd if=$BLK bs=1048576 skip=$c count=1 2>/dev/null | sha1sum" </dev/null | cut -c1-40)
	[[ $l == "$r" ]] || { echo "MISMATCH chunk $c"; bad=1; }
done < "$LIST"
adb shell 'rm -rf /tmp/op3t-chunks'
[[ $bad == 0 ]] && echo "wrote and verified $n chunks on the phone" || { echo "some chunks did not verify" >&2; exit 1; }
