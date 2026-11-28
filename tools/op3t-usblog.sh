#!/bin/bash
# Live kernel log from the OnePlus 3T over USB Ethernet (sweetusb=2, patches
# 0185/0186), without sudo: waits for the phone's CDC-ECM interface (host MAC
# 02:00:5e:77:ee:01), gives it 192.168.7.1/24 through NetworkManager for this
# session only (`nmcli device modify`: nothing is saved), then appends every
# UDP datagram on port 5140 to LOGFILE and echoes it.
#
#   tools/op3t-usblog.sh logs/bootN/live.txt     (start it before fastboot boot)
set -euo pipefail
out=${1:?usage: op3t-usblog.sh LOGFILE}
mkdir -p "$(dirname "$out")"
MAC=02:00:5e:77:ee:01
echo "waiting for the phone's USB Ethernet ($MAC)..."
while :; do
	dev=$(ip -br link | awk -v m="$MAC" 'tolower($3)==m {print $1; exit}')
	[[ -n $dev ]] && break
	sleep 0.5
done
echo "$(date +%T) $dev is up"
nmcli device modify "$dev" ipv4.method manual ipv4.addresses 192.168.7.1/24 ipv6.method disabled >/dev/null
until ip -br addr show "$dev" | grep -q 192.168.7.1; do sleep 0.2; done
echo "$(date +%T) 192.168.7.1 on $dev; logging to $out"
exec python3 -I -u -c '
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", 5140))
f = open(sys.argv[1], "ab", buffering=0)
while True:
    d, _ = s.recvfrom(65535)
    f.write(d)
    sys.stdout.buffer.write(d); sys.stdout.flush()
' "$out"
