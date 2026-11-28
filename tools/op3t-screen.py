#!/usr/bin/env python3
"""Screen mirror for the OnePlus 3T iOS port (kernel patch 0187, sweetscreen=FPS).

The phone sends its scanout buffer, halved to 540x960 RGB565, one row per UDP
datagram to 192.168.7.1:5141:
    "SCRN" | u32 frame | u16 row | u16 rows | u16 width | u16 0 | width*2 bytes
This rebuilds frames, writes OUT_DIR/latest.png (atomically) for each frame,
and serves http://HOST:8765/ — a page that reloads the image twice a second.

    python3 -I tools/op3t-screen.py [--host ADDR] [OUT_DIR]   (defaults 0.0.0.0, logs/screen)

The page has no login: on 0.0.0.0 anyone on your network can view the phone's
screen. Use --host 127.0.0.1 to keep it on this PC.

Needs the USB Ethernet link up (tools/op3t-usblog.sh sets 192.168.7.1) and, with
ufw active: sudo ufw allow in on enp14s0u2 from 192.168.7.2 to any port 5141 proto udp
"""
import http.server
import os
import socket
import struct
import sys
import threading
import time
import zlib

args = sys.argv[1:]
HOST = '0.0.0.0'
if '--host' in args:
    i = args.index('--host')
    HOST = args[i + 1]
    del args[i:i + 2]
OUT = args[0] if args else 'logs/screen'
os.makedirs(OUT, exist_ok=True)
PNG = os.path.join(OUT, 'latest.png')


def write_png(path, w, h, rows):
    raw = bytearray()
    for y in range(h):
        raw.append(0)                       # filter: none
        line = rows[y]
        if line is None:
            raw += b'\x00' * (w * 3)
            continue
        for x in range(w):
            v = line[2 * x] | (line[2 * x + 1] << 8)
            r, g, b = (v >> 11) & 31, (v >> 5) & 63, v & 31
            raw += bytes(((r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2)))

    def chunk(t, d):
        return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    data = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress(bytes(raw), 6)) + chunk(b'IEND', b''))
    tmp = path + '.tmp'
    with open(tmp, 'wb') as f:
        f.write(data)
    os.replace(tmp, path)


PAGE = b'''<!doctype html><meta charset=utf-8><title>OP3T screen</title>
<style>body{margin:0;background:#111;display:grid;place-items:center;height:100vh}
img{max-height:96vh;image-rendering:auto;border-radius:12px}</style>
<img id=s src=latest.png><script>
setInterval(()=>{const i=new Image();i.onload=()=>s.src=i.src;i.src='latest.png?'+Date.now()},500)
</script>'''


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith('/latest.png'):
            try:
                body = open(PNG, 'rb').read()
            except OSError:
                self.send_error(404)
                return
            ctype = 'image/png'
        else:
            body, ctype = PAGE, 'text/html'
        self.send_response(200)
        self.send_header('Content-Type', ctype)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def serve():
    http.server.ThreadingHTTPServer((HOST, 8765), H).serve_forever()


threading.Thread(target=serve, daemon=True).start()
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
s.bind(('0.0.0.0', 5141))
print(f'listening on UDP 5141; view http://{HOST}:8765/  (PNG: {PNG})', flush=True)
# One persistent canvas. The kernel (0189) sends only rows that changed, so
# when a new frame number starts, the canvas holds the whole previous frame:
# publish the PNG only then, never mid-frame (a timer write mixes two frames).
# A frame whose rows never all arrive is still published after 1 s.
s.settimeout(0.25)
rows, w, h, cur, fresh, last_png, last_print = None, 0, 0, None, 0, 0.0, 0.0
while True:
    try:
        d, _ = s.recvfrom(65535)
    except socket.timeout:
        d = b''
    now = time.time()
    if len(d) >= 16 and d[:4] == b'SCRN':
        frame, row, nrows, width, _ = struct.unpack_from('<IHHHH', d, 4)
        if rows is None or (width, nrows) != (w, h):
            w, h = width, nrows
            rows = [None] * h
        if frame != cur:
            if cur is not None and fresh:
                write_png(PNG, w, h, rows)
                last_png = now
                fresh = 0
            cur = frame
        if row < h and len(d) >= 16 + 2 * w:
            rows[row] = d[16:16 + 2 * w]
            fresh += 1
    elif rows is not None and fresh and now - last_png >= 1.0:
        write_png(PNG, w, h, rows)          # quiet link: flush the last frame
        last_png = now
        fresh = 0
    if rows is not None and now - last_print > 10:
        print(f'{time.strftime("%T")} frame {cur}: canvas {sum(r is not None for r in rows)}/{h} rows', flush=True)
        last_print = now
