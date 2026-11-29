#!/usr/bin/env python3
"""Print a one-line summary of frames on the phone's USB Ethernet link
(like `tcpdump -e -c N`, without tcpdump). Receives only; sends nothing.

    sudo python3 -I tools/op3t-sniff.py [IFACE] [COUNT]     (default enp14s0u2 40)
"""
import socket
import struct
import sys
import time

iface = sys.argv[1] if len(sys.argv) > 1 else 'enp14s0u2'
count = int(sys.argv[2]) if len(sys.argv) > 2 else 40
ETH_P_ALL = 0x0003
PACKET_OUTGOING = 4

s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(ETH_P_ALL))
s.bind((iface, 0))
s.settimeout(60)
mac = lambda b: ':'.join(f'{x:02x}' for x in b)
ip4 = lambda b: '.'.join(str(x) for x in b)
print(f'listening on {iface} for {count} frames (60 s timeout per frame)', flush=True)
n = 0
while n < count:
    try:
        f, addr = s.recvfrom(65535)
    except socket.timeout:
        print('no frame for 60 s', flush=True)
        break
    n += 1
    way = 'PC->phone' if addr[2] == PACKET_OUTGOING else 'phone->PC'
    dst, src, etype = f[0:6], f[6:12], struct.unpack('!H', f[12:14])[0]
    head = f'{time.strftime("%T")} {way} {mac(src)} > {mac(dst)} len {len(f)}'
    p = f[14:]
    if etype == 0x0800 and len(p) >= 20:
        ihl = (p[0] & 15) * 4
        proto, s_ip, d_ip = p[9], p[12:16], p[16:20]
        desc = f'IPv4 {ip4(s_ip)} > {ip4(d_ip)}'
        if proto == 17 and len(p) >= ihl + 8:
            sp, dp = struct.unpack('!HH', p[ihl:ihl + 4])
            desc += f' UDP {sp} > {dp}'
            if dp == 5140:
                desc += ' LOG: ' + p[ihl + 8:ihl + 8 + 60].decode('ascii', 'replace').replace('\n', ' | ')
            elif {sp, dp} & {67, 68}:
                desc += ' DHCP'
        elif proto == 1:
            desc += ' ICMP'
        elif proto == 6:
            desc += ' TCP'
        else:
            desc += f' proto {proto}'
    elif etype == 0x0806:
        desc = 'ARP ' + ('request' if len(p) >= 8 and p[7] == 1 else 'reply') + \
            (f' who-has {ip4(p[24:28])} tell {ip4(p[14:18])}' if len(p) >= 28 else '')
    elif etype == 0x86dd and len(p) >= 40:
        desc = f'IPv6 next-header {p[6]}'
    else:
        desc = f'ethertype 0x{etype:04x}'
    print(f'{head}  {desc}', flush=True)
