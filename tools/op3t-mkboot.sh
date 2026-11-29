#!/bin/bash
# Build the OnePlus 3T RAM-boot image: XNU + ADT (mkadt.py --op3t) + boot-args,
# packed by mkpayload.py and appended to the -DOP3T shim.
#
#   tools/op3t-mkboot.sh KERNEL STOCK_BOOT.img [profile]   -> shim/out/op3t-boot.img
#
# profile "safe" (default, first boots): no GPU, no Wi-Fi, no DDR re-clock,
#   so the first boots only exercise what the 3T port changed (display, touch,
#   keys, UFS, pstore). iOS renders on the CPU.
# profile "gpu": adds the Adreno 530 blobs from the phone and sweetgpu/sweetgl
#   (needs /usr/lib/sweetgl.dylib in the root, built on macOS).
# Live kernel log over USB Ethernet (sweetusb=2, patch 0185): run tools/sweet-usbnet.sh
# on the PC after fastboot boot; SWEETUSB=0 turns it off.
# Screen mirror (sweetscreen=FPS, patch 0187): python3 -I tools/op3t-screen.py
# Wi-Fi (QCA6174, sailfishwlan=1) is on; WIFI=0 turns it off.
# USBNET=1: internet over USB (sweetusbnet=1, run tools/op3t-share-internet.sh).
# SGLENV=VAR=VAL[,VAR=VAL]: extra backboardd environment for sweetgl (gpu profile),
#   e.g. SGLENV=SWEETGL_TRACE=1 to trace draws and dump shaders into the log.
# Boot it with: fastboot boot shim/out/op3t-boot.img  (nothing is flashed)
set -euo pipefail
kernel=$(realpath "$1") stock=$(realpath "$2") profile=${3:-safe}
cd "$(dirname "$0")/.."
FW=$(realpath ../research/fw)
O=research/op3t-boot
mkdir -p "$O"

python3 -I tools/mkadt.py "$O/op3t.adt" --op3t

ARGS="debug=0xc serial=3 cpus=4 keepsyms=1 -noprogress sweetusb=${SWEETUSB:-2} rd=ufsroot0 unentitled_ios_sim_launch=1"
ARGS+=" ignition_level=1 wdt_test=no_user_checkin ufsrw=1 rootrw=1 launchd_unsecure_cache=1 wdt=-1"
ARGS+=" sweetfb_noconsole=1 sweetsample=- sweetnull=${SWEETNULL:-backboardd} cs_enforcement_disable=1 sweetprof=-"
ARGS+=" sweetscreen=${SWEETSCREEN:-4}"
# Any reset after a panic lands in fastboot with RAM kept (patch 0176), so the
# panic text in pstore survives for TWRP; a reset into Android would erase it.
ARGS+=" sweetresetfb=1"
if [[ ${USBNET:-0} == 1 ]]; then
	# USB link as an IOKit Ethernet adapter (patch 0193): iOS runs DHCP on it.
	# Needs tools/op3t-share-internet.sh on the PC, or the phone gets no
	# address on the link and the live log / mirror have nowhere to go.
	ARGS+=" sweetusbnet=1"
fi
blobs=()
if [[ ${WIFI:-1} == 1 ]]; then
	# QCA6174 on PCIe, same wiring as the Pixel 1 (stock 3T DT: rome_vreg PM8994
	# GPIO 9, wlan_en GPIO 8, bootstrap TLMM 46, PERST 35, WAKE 37). The driver
	# reads the board id from OTP and loads WLAN-BDF-<id>, else WLAN-BDF: pack
	# every bdwlan30.bNN the 3T ships under its id.
	blobs+=(--blob WLAN-OTP="$FW/wlan/otp30.bin" --blob WLAN-FW="$FW/wlan/qwlan30.bin"
		--blob WLAN-BDF="$FW/wlan/bdwlan30.bin")
	for f in "$FW"/wlan/bdwlan30.b[0-9a-f][0-9a-f]; do
		blobs+=(--blob "WLAN-BDF-${f##*.b}=$f")
	done
	ARGS+=" sailfishwlan=1"
fi
if [[ $profile == gpu ]]; then
	# Zap shader: the 3T (MSM8996 Pro) DT loads a530_zap-pro; TZ rejects the
	# plain a530_zap metadata (PAS init_image -> -1). Same code segment.
	# CP microcode without the 4-byte version header (README step 3)
	tail -c +5 "$FW/gpu/a530_pm4.fw" > "$O/pm4.bin"
	tail -c +5 "$FW/gpu/a530_pfp.fw" > "$O/pfp.bin"
	blobs+=(--blob GPU-PM4="$O/pm4.bin" --blob GPU-PFP="$O/pfp.bin"
		--blob GPU-ZAP-MDT="$FW/gpu/a530_zap-pro.mdt" --blob GPU-ZAP-SEG="$FW/gpu/a530_zap-pro.b02")
	ARGS+=" sweetgpu=8 sweetgpuclk=600 sweetenv=backboardd:DYLD_INSERT_LIBRARIES=/usr/lib/sweetgl.dylib${SGLENV:+,$SGLENV}"
fi
(( ${#ARGS} <= 607 )) || { echo "boot-args ${#ARGS} bytes > 607: XNU truncates them" >&2; exit 1; }
echo "boot-args (${#ARGS} bytes): $ARGS"

python3 -I tools/mkpayload.py "$kernel" "$O/op3t.adt" "$O/payload" --cmdline "$ARGS" "${blobs[@]}"
size=$(stat -c %s "$O/payload")
# Measured on the 3T: LK runs us at 0x40080000 with the DTB at 0x42000000.
(( size < 0x1f00000 )) || { echo "payload $size bytes does not fit below the DTB" >&2; exit 1; }
WDT_SECS=0 shim/build-op3t.sh "$stock" "$O/payload"
sha256sum shim/out/op3t-boot.img
