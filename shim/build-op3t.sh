#!/bin/bash
# Build the OnePlus 3T shim (Pixel 1 shim + -DOP3T): start.S + pixel.c + pstore.c + console.c, wrapped in
# a stock-style v0 boot.img by tools/mkboot-v0.sh.
# A PAYLOAD (tools/mkpayload.py, or tools/mkstub-payload.py with
# out/op3t/stub.bin) is appended to the Image at _end (see pixel.c).
# Usage: [WDT_SECS=120] shim/build-op3t.sh STOCK_BOOT.img [PAYLOAD]   -> shim/out/op3t-boot.img
# WDT_SECS: APSS watchdog bite after the jump (0 = off; see pixel.c).
set -euo pipefail
stock=$(realpath "$1")
payload=${2:+$(realpath "$2")}
cd "$(dirname "$0")"
X=aarch64-linux-gnu-
command -v ${X}gcc >/dev/null || X=aarch64-elf-	# macOS Homebrew
CFLAGS="-O2 -ffreestanding -nostdlib -fno-pic -mgeneral-regs-only -mstrict-align -fno-stack-protector -Wall -Wextra -DPIXEL1 -DOP3T -DWDT_SECS=${WDT_SECS:-120}"
mkdir -p out/op3t
for f in start.S pixel.c pstore.c console.c fdt.c loader.c; do
	${X}gcc $CFLAGS -c $f -o out/op3t/${f%.*}.o
done
# No relocation pass at runtime: only start.o's image_size may be absolute.
abs=$(${X}readelf -r out/op3t/pixel.o out/op3t/pstore.o out/op3t/console.o out/op3t/fdt.o out/op3t/loader.o | grep -c ABS64 || true)
[ "$abs" = 0 ] || { echo "error: $abs absolute relocations in C objects" >&2; exit 1; }
${X}gcc $CFLAGS -static -T shim.ld -Wl,--build-id=none -Wl,--no-warn-rwx-segments -Wl,-N \
	out/op3t/start.o out/op3t/pixel.o out/op3t/pstore.o out/op3t/console.o out/op3t/fdt.o out/op3t/loader.o -o out/op3t/shim.elf
${X}objcopy -O binary out/op3t/shim.elf out/op3t/Image
size=$(${X}nm out/op3t/shim.elf | awk '$3=="_end"{print $1}')
truncate -s $((16#$size)) out/op3t/Image
[ -z "$payload" ] || cat "$payload" >> out/op3t/Image
../tools/mkboot-v0.sh "$stock" out/op3t/Image out/op3t-boot.img
# Loader test "kernel" (shim/stub.c), same link rules.
${X}gcc $CFLAGS -c stub.c -o out/op3t/stub.o
${X}gcc $CFLAGS -static -T shim.ld -Wl,--build-id=none -Wl,--no-warn-rwx-segments -Wl,-N \
	out/op3t/stub.o out/op3t/pstore.o -o out/op3t/stub.elf
${X}objcopy -O binary out/op3t/stub.elf out/op3t/stub.bin
size=$(${X}nm out/op3t/stub.elf | awk '$3=="_end"{print $1}')
truncate -s $((16#$size)) out/op3t/stub.bin
