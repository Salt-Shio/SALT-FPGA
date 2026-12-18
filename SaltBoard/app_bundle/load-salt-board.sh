#!/bin/bash
# load-salt-board.sh: load one SaltBoard bitstream and u-dma-buf on the KV260 (SALT-FPGA docs/SNN/Plan,
# PS-PL Plan Part 2 transfer on board; Part 5 network on board: one bitstream per model version).
# Runs on the board, not on the PC. Safe to run again; run it again with the other version to switch.
#
# Files next to this script (copy the whole app_bundle folder to the board):
#   salt-board-wrap.bit.bin, salt-board-saturate.bit.bin : SaltBoard/scripts/build_bitstream.tcl <version> copies
#                        them here (not in git); the chosen one is installed as salt-board.bit.bin, the name the .dtbo
#                        asks for, so the app name and the .dtbo are the same for both versions
#   salt-board.dtbo    : dtc -@ -I dts -O dtb -o salt-board.dtbo salt-board.dts (not in git)
#   shell.json
#   u-dma-buf.ko       : u-dma-buf v5.9.0 (github.com/ikwzm/udmabuf, commit 0c45271c2331a002baedb9253dcfda9155802dad),
#                        built in WSL against the board kernel source (not in git):
#                          make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- KERNEL_SRC=~/petalinux/linux-xlnx all
#
# Usage (no sudo in front: the commands that need it use sudo themselves, as GENX320's load script does):
#   bash load-salt-board.sh <wrap|saturate>
# Then: sudo ./net_test cases/net_cases_<wrap|saturate>.txt
set -e

VERSION="$1"
if [ "$VERSION" != wrap ] && [ "$VERSION" != saturate ]; then
	echo "usage: bash load-salt-board.sh <wrap|saturate>" >&2
	exit 2
fi

BUNDLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME=salt-board
BITSTREAM="$BUNDLE_DIR/$APP_NAME-$VERSION.bit.bin"
if [ ! -f "$BITSTREAM" ]; then
	echo "$BITSTREAM not found: build it with SaltBoard/scripts/build_bitstream.tcl $VERSION" >&2
	exit 2
fi
BUFFER_BYTES=1048576   # spec item 8: 1 MB receive buffer

echo "[1/3] u-dma-buf: ${BUFFER_BYTES}-byte buffer udmabuf0"
if lsmod | grep -q '^u_dma_buf'; then
	echo "      already loaded, skipping insmod"
else
	sudo insmod "$BUNDLE_DIR/u-dma-buf.ko" udmabuf0=$BUFFER_BYTES
fi
echo "      phys_addr $(cat /sys/class/u-dma-buf/udmabuf0/phys_addr), size $(cat /sys/class/u-dma-buf/udmabuf0/size)"

echo "[2/3] install and load the app ($VERSION)"
sudo mkdir -p /lib/firmware/xilinx/$APP_NAME
sudo cp "$BITSTREAM" /lib/firmware/xilinx/$APP_NAME/$APP_NAME.bit.bin
sudo cp "$BUNDLE_DIR/$APP_NAME.dtbo" "$BUNDLE_DIR/shell.json" /lib/firmware/xilinx/$APP_NAME/
sudo xmutil unloadapp || true
sudo xmutil loadapp $APP_NAME
sleep 1

# The .dtbo asks 124998749 Hz (the rate Vivado computed); the board reported 124999999 Hz on 2026-12-10
# (Record of PS-PL Plan Part 2). Either is fine: k = 125 only shifts when events are sent.
echo "[3/3] pl_clk0 rate (the board reported 124999999 before)"
RATE_FILE=$(find /sys/devices/platform -path '*clocking0*' -name set_rate 2>/dev/null | head -1)
if [ -n "$RATE_FILE" ]; then
	echo "      $(cat "$RATE_FILE") Hz ($RATE_FILE)"
else
	echo "      clocking0 not found under /sys/devices/platform: check that the overlay was applied (dmesg)"
fi
