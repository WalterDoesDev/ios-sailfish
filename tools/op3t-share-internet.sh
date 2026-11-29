#!/bin/bash
# Share this PC's internet with the OnePlus 3T over its USB Ethernet link
# (kernel boot-arg sweetusbnet=1: iOS sees a wired Ethernet adapter and asks
# for an address by DHCP).
#
#   sudo tools/op3t-share-internet.sh start [UPLINK]   (UPLINK default: the default-route interface)
#   sudo tools/op3t-share-internet.sh stop
#
# start: waits for the phone's link, gives it 192.168.7.1/24, enables IPv4
# forwarding (runtime only), adds NAT in its own nftables table "op3t", adds
# ufw rules (DHCP/DNS in on the USB link; forwarding USB <-> UPLINK), then runs
# dnsmasq in the foreground: DHCP 192.168.7.2 for the phone, router and DNS
# 192.168.7.1 (DNS forwarded to this PC's resolvers). Ctrl-C stops dnsmasq;
# then run "stop" to remove the forwarding, NAT and ufw rules again.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
MAC_PC=02:00:5e:77:ee:01        # host side of the gadget (CDC-ECM)
MAC_PHONE=02:00:5e:77:ee:02
mode=${1:-start}

usb_dev() { ip -br link | awk -v m="$MAC_PC" 'tolower($3)==m {print $1; exit}'; }
# Our dnsmasq (left running when "start" was Ctrl-C'd in another terminal
# keeps 192.168.7.1:53/67 and blocks the next start). Matches only this
# script's options, never another dnsmasq on the system.
kill_ours() {
	local p
	for p in $(pgrep -f 'dnsmasq .*--listen-address=192.168.7.1' || true); do
		kill "$p" 2>/dev/null && echo "stopped old dnsmasq $p"
	done
	# the address keeper started by "start"
	for p in $(pgrep -f 'op3t-share-internet keeper' || true); do
		kill "$p" 2>/dev/null && echo "stopped address keeper $p"
	done
	sleep 0.5
}
uplink=${2:-$(ip route show default | awk '{print $5; exit}')}

ufw_rules() {   # $1 = allow | "delete allow"
	local dev=$2
	ufw $1 in on "$dev" to any port 67 proto udp comment op3t-dhcp >/dev/null
	ufw $1 in on "$dev" to any port 53 comment op3t-dns >/dev/null
	ufw route $1 in on "$dev" out on "$uplink" comment op3t-out >/dev/null
	ufw route $1 in on "$uplink" out on "$dev" comment op3t-back >/dev/null
}

if [[ $mode == stop ]]; then
	kill_ours
	dev=$(usb_dev); dev=${dev:-enp14s0u2}
	nft delete table ip op3t 2>/dev/null && echo "NAT table op3t removed" || true
	ufw_rules "delete allow" "$dev" 2>/dev/null || true
	echo "ufw rules for $dev removed"
	sysctl -qw net.ipv4.ip_forward=0 && echo "IPv4 forwarding off"
	exit 0
fi

kill_ours
echo "uplink: $uplink"
echo "waiting for the phone's USB Ethernet ($MAC_PC)..."
until dev=$(usb_dev) && [[ -n $dev ]]; do sleep 0.5; done
echo "$(date +%T) $dev is up"
if ! ip -4 addr show "$dev" | grep -q 192.168.7.1/24; then
	nmcli device modify "$dev" ipv4.method manual ipv4.addresses 192.168.7.1/24 ipv6.method disabled >/dev/null 2>&1 ||
		ip addr add 192.168.7.1/24 dev "$dev"
fi
until ip -4 addr show "$dev" | grep -q 192.168.7.1/24; do sleep 0.2; done

sysctl -qw net.ipv4.ip_forward=1
nft delete table ip op3t 2>/dev/null || true
nft -f - <<EOF
table ip op3t {
	chain post {
		type nat hook postrouting priority srcnat; policy accept;
		ip saddr 192.168.7.0/24 oifname "$uplink" masquerade
	}
}
EOF
ufw_rules allow "$dev"
echo "forwarding on, NAT 192.168.7.0/24 -> $uplink, ufw rules added"
# Every phone reboot re-creates the USB interface without its address: put
# 192.168.7.1 back whenever the link reappears (dnsmasq --bind-dynamic
# follows it; the ufw rules match the unchanged interface name).
(
	exec -a "op3t-share-internet keeper" bash -c '
	while sleep 1; do
		d=$(ip -br link | awk -v m="'"$MAC_PC"'" "tolower(\$3)==m {print \$1; exit}")
		[[ -n $d ]] || continue
		ip -4 addr show "$d" | grep -q 192.168.7.1/24 && continue
		nmcli device modify "$d" ipv4.method manual ipv4.addresses 192.168.7.1/24 ipv6.method disabled >/dev/null 2>&1 ||
			ip addr add 192.168.7.1/24 dev "$d" 2>/dev/null
		echo "$(date +%T) phone link back on $d: 192.168.7.1 restored"
	done'
) &
echo "running dnsmasq on $dev (Ctrl-C to stop; then: sudo $0 stop)"
exec dnsmasq --keep-in-foreground --log-dhcp --log-facility=- --conf-file=/dev/null \
	--interface="$dev" --bind-dynamic --listen-address=192.168.7.1 --except-interface=lo \
	--dhcp-range=192.168.7.2,192.168.7.2,255.255.255.0,12h \
	--dhcp-host="$MAC_PHONE",192.168.7.2 \
	--dhcp-option=option:router,192.168.7.1 \
	--dhcp-option=option:dns-server,192.168.7.1 \
	--dhcp-authoritative
