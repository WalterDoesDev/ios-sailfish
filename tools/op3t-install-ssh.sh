#!/bin/bash
# Install SSH (root, key login only, USB link only) into the local iOS root
# image research/ios16-root.img, from the ssh-tools CI artifact in
# research/ssh-tools/ (dropbear, dropbearkey, scp, dash, toybox + applet list).
#
#   sudo tools/op3t-install-ssh.sh [PUBKEY]      (default: the sudo user's ~/.ssh/id_*.pub)
#
# Then write the image to the phone (full rewrite) and boot with USBNET=1 plus
# tools/op3t-share-internet.sh on the PC; log in with: ssh root@192.168.7.2
set -euo pipefail
trap 'echo "op3t-install-ssh: failed at line $LINENO: $BASH_COMMAND" >&2' ERR
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
cd "$(dirname "$0")/.."
IMG=research/ios16-root.img
T=research/ssh-tools
home=$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)
# (ls exits non-zero when some of these key types do not exist: that is fine)
key=${1:-$(ls "$home"/.ssh/id_ed25519.pub "$home"/.ssh/id_ecdsa.pub "$home"/.ssh/id_rsa.pub 2>/dev/null | head -1 || true)}
echo "public key: $key"
[[ -n $key && -s $key ]] || { echo "no SSH public key: run ssh-keygen -t ed25519 first" >&2; exit 1; }
for f in dropbear dropbearkey scp dash; do [[ -s $T/$f ]] || { echo "missing $T/$f" >&2; exit 1; }; done

mnt=$(mktemp -d)
trap 'mountpoint -q "$mnt" && umount "$mnt"; rmdir "$mnt" 2>/dev/null || true' EXIT
fsck.hfsplus -fy "$IMG" >/dev/null 2>&1 || true
mount -t hfsplus -o loop,force "$IMG" "$mnt"
R=$mnt

install -D -m 755 -o 0 -g 0 "$T/dropbear" "$R/usr/sbin/dropbear"
install -D -m 755 -o 0 -g 0 "$T/dropbearkey" "$R/usr/bin/dropbearkey"
install -D -m 755 -o 0 -g 0 "$T/scp" "$R/usr/bin/scp"
install -D -m 755 -o 0 -g 0 "$T/dash" "$R/usr/bin/dash"
[[ -e $R/bin/sh || -L $R/bin/sh ]] || ln -s /usr/bin/dash "$R/bin/sh"
echo "/bin/sh -> $(readlink "$R/bin/sh" || echo existing binary)"
if [[ -s $T/toybox ]]; then
	install -D -m 755 -o 0 -g 0 "$T/toybox" "$R/usr/bin/toybox"
	n=0
	while read -r a; do
		[[ -n $a && $a != toybox ]] || continue
		# never shadow an existing iOS binary
		[[ -e $R/usr/bin/$a || -e $R/bin/$a || -e $R/usr/sbin/$a || -e $R/sbin/$a ]] && continue
		ln -s toybox "$R/usr/bin/$a" && n=$((n + 1))
	done < "$T/toybox-applets.txt"
	echo "toybox: $n applet links in /usr/bin"
else
	echo "toybox not built: shell has dash built-ins only"
fi

# root: key login, shell /bin/sh
install -d -m 700 -o 0 -g 0 "$R/private/var/root/.ssh"
install -m 600 -o 0 -g 0 "$key" "$R/private/var/root/.ssh/authorized_keys"
install -d -m 700 -o 0 -g 0 "$R/private/etc/dropbear"
for pw in "$R/private/etc/master.passwd" "$R/private/etc/passwd"; do
	[[ -f $pw ]] || continue
	echo "before: $(grep '^root:' "$pw")"
	sed -i -E 's#^(root:([^:]*:){'"$([[ $pw == *master* ]] && echo 8 || echo 5)"'})[^:]*$#\1/bin/sh#' "$pw"
	echo "after:  $(grep '^root:' "$pw")"
done

# launchd job, in the job cache this port boots from (launchd_unsecure_cache=1)
python3 -I - "$R/System/Library/xpc/launchd.plist" <<'EOF'
import plistlib, sys
path = sys.argv[1]
raw = open(path, 'rb').read()
fmt = plistlib.FMT_BINARY if raw.startswith(b'bplist') else plistlib.FMT_XML
pl = plistlib.loads(raw)
key = '/System/Library/LaunchDaemons/com.op3t.dropbear.plist'
pl['LaunchDaemons'][key] = {
    'Label': 'com.op3t.dropbear',
    # foreground, log to stderr, host keys on first use, no passwords at all,
    # listen only on the USB Ethernet address (192.168.7.2 from the PC's DHCP)
    'ProgramArguments': ['/usr/sbin/dropbear', '-F', '-E', '-R', '-s', '-g', '-p', '192.168.7.2:22'],
    'UserName': 'root',
    'RunAtLoad': True,
    'KeepAlive': True,
    'ThrottleInterval': 10,
}
open(path, 'wb').write(plistlib.dumps(pl, fmt=fmt))
print(f'launchd.plist: added {key} ({"binary" if fmt == plistlib.FMT_BINARY else "xml"})')
EOF
sync
umount "$mnt"
fsck.hfsplus -fy "$IMG" >/dev/null 2>&1 || true
echo "done: SSH installed into $IMG for key $(basename "$key"). Next: rewrite the phone's root."
