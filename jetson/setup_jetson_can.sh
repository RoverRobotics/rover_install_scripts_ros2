#!/bin/bash
#########################################################################
# Script Name  : Jetson USB-CAN Setup                                   #
# Description  : Builds gs_usb kernel module, then installs the CAN     #
#                files setup_rover.sh installs (rovercan udev rule,     #
#                enablecan, can.service, can-watchdog, can-selftest)    #
#                from the same templates in files/, so the two scripts  #
#                never disagree. Files already identical are left as    #
#                they are.                                              #
# Target       : Jetson JetPack 6 or 7; builds gs_usb unless the kernel  #
#                already has it (stock kernels do not)                  #
# Adapter      : gs_usb family (VID 1d50 / PID 606f), classic CAN only  #
#                (candleLight / CANable / InnoMaker USB2CAN V3.3 etc.)  #
# Usage        : ./jetson/setup_jetson_can.sh                           #
#                (do NOT prefix with sudo; the script calls sudo as     #
#                 needed and will prompt for your password once)        #
#########################################################################

set -euo pipefail

#########################################################################
#                             CONFIG                                    #
#########################################################################

BUILD_DIR="$HOME/gs_usb_build"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"     # this script lives in jetson/

# The udev rule, enablecan and can.service come from the installer's templates (files/) and
# the CAN settings (interface name, adapter VID:PID, bitrate) from lib/can.sh, so this script
# installs exactly what setup_rover.sh installs. Both need the rest of the repository.
if [[ ! -f "$REPO_DIR/lib/can.sh" || ! -f "$REPO_DIR/lib/common.sh" || ! -d "$REPO_DIR/files" ]]; then
  echo "This script needs the rest of the rover_install_scripts_ros2 repository (lib/ and files/)." >&2
  echo "Run it from a clone: git clone https://github.com/RoverRobotics/rover_install_scripts_ros2.git" >&2
  exit 1
fi
BASEDIR="$REPO_DIR"     # read by render_template
IS_TEGRA=true           # read by create_can_service: pins gs_usb at boot on L4T
# shellcheck source-path=SCRIPTDIR/..
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/can.sh
source "$REPO_DIR/lib/can.sh"

#########################################################################
#                          HELPER FUNCTIONS                             #
#########################################################################

info()  { echo -e "\n\033[1;34m[*]\033[0m $*"; }
ok()    { echo -e "\033[1;32m[ok]\033[0m $*"; }
warn()  { echo -e "\033[1;33m[warn]\033[0m $*"; }
fail()  { echo -e "\033[1;31m[fail]\033[0m $*" >&2; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"
}

#########################################################################
#                         PREFLIGHT CHECKS                              #
#########################################################################

info "Preflight checks"

if [[ $EUID -eq 0 ]]; then
  fail "Do not run this script as root. Run as your normal user; sudo is used internally."
fi

need_cmd uname
need_cmd wget
need_cmd make
need_cmd gcc
need_cmd sudo
need_cmd ip
need_cmd systemctl
need_cmd udevadm

KERNEL_VERSION="$(uname -r)"
KERNEL_MAJOR_MINOR="$(echo "$KERNEL_VERSION" | cut -d. -f1-2)"
ok "Kernel: $KERNEL_VERSION (major.minor = $KERNEL_MAJOR_MINOR)"

# Is gs_usb already part of this kernel (built in, or a module, as in a custom kernel)?
# Then nothing is built, and the kernel headers and the source tag are not needed.
KCONFIG_GS=$( (zcat /proc/config.gz 2>/dev/null || cat "/boot/config-$KERNEL_VERSION" 2>/dev/null) \
  | grep -E "^CONFIG_CAN_GS_USB=(y|m)" || true)
if [[ -n "$KCONFIG_GS" ]] || [[ "$(modinfo -n gs_usb 2>/dev/null)" == /lib/modules/"$KERNEL_VERSION"/kernel/* ]]; then
  ok "gs_usb is part of this kernel${KCONFIG_GS:+ ($KCONFIG_GS)}; skipping the out-of-tree build"
  SKIP_BUILD=1
else
  SKIP_BUILD=0
  # Choose matching Linux source tag
  case "$KERNEL_MAJOR_MINOR" in
    5.15) SRC_TAG="v5.15" ;;
    6.8)  SRC_TAG="v6.8"  ;;
    *)    fail "Unsupported kernel major.minor: $KERNEL_MAJOR_MINOR. Edit the script to add a source tag." ;;
  esac
  ok "Using Linux source tag: $SRC_TAG"

  KHEADERS="/lib/modules/$KERNEL_VERSION/build"
  if [[ ! -d "$KHEADERS" ]]; then
    fail "Kernel headers not found at $KHEADERS. Install with: sudo apt install nvidia-l4t-kernel-headers"
  fi
  ok "Kernel headers present"
fi

# Ask for sudo once so the rest of the script doesn't interrupt
info "This script needs sudo for module install, udev rule install, and systemd setup."
sudo -n true 2>/dev/null || sudo -v
( while true; do sudo -n true 2>/dev/null; sleep 30; done ) &
SUDO_KEEPALIVE_PID=$!
trap 'kill $SUDO_KEEPALIVE_PID 2>/dev/null || true' EXIT

#########################################################################
#            STEP 1 - BUILD AND INSTALL gs_usb KERNEL MODULE            #
#########################################################################

if [[ $SKIP_BUILD -eq 0 ]]; then
  info "Step 1/3 - Build gs_usb.ko"

  mkdir -p "$BUILD_DIR"
  cd "$BUILD_DIR"

  # Rebuild if no .ko, or if the .ko's vermagic doesn't match this kernel.
  NEED_BUILD=1
  if [[ -f gs_usb.ko ]]; then
    if modinfo gs_usb.ko 2>/dev/null | grep -q "vermagic:.*$KERNEL_VERSION"; then
      NEED_BUILD=0
      ok "Existing gs_usb.ko vermagic matches $KERNEL_VERSION; skipping rebuild"
    fi
  fi

  SRC_URL="https://raw.githubusercontent.com/torvalds/linux/$SRC_TAG/drivers/net/can/usb/gs_usb.c"
  # a source from another kernel version, or left by a failed download, is fetched again
  if [[ $NEED_BUILD -eq 0 ]]; then
    :   # nothing to build, so nothing to download: this also works without internet
  elif [[ ! -s gs_usb.c || "$(cat source_tag 2>/dev/null)" != "$SRC_TAG" ]]; then
    wget -q --show-progress "$SRC_URL" -O gs_usb.c.new || { rm -f gs_usb.c.new; fail "Could not download $SRC_URL"; }
    mv gs_usb.c.new gs_usb.c
    echo "$SRC_TAG" > source_tag
    ok "Downloaded gs_usb.c from $SRC_TAG"
  else
    ok "gs_usb.c already present; not re-downloading"
  fi

  # Write the Makefile (recipe lines must use tabs - printf preserves \t literals)
  cat > Makefile <<'EOF'
obj-m := gs_usb.o
KDIR := /lib/modules/$(shell uname -r)/build
PWD := $(shell pwd)

all:
	$(MAKE) -C $(KDIR) M=$(PWD) modules

clean:
	$(MAKE) -C $(KDIR) M=$(PWD) clean
EOF

  if [[ $NEED_BUILD -eq 1 ]]; then
    make clean >/dev/null 2>&1 || true
    make || fail "Build failed. Check that source tag $SRC_TAG matches your kernel."
    ok "Built gs_usb.ko"
  fi

  info "Installing gs_usb.ko to /lib/modules/$KERNEL_VERSION/updates/"
  sudo mkdir -p "/lib/modules/$KERNEL_VERSION/updates"
  sudo cp gs_usb.ko "/lib/modules/$KERNEL_VERSION/updates/"
  sudo depmod -a
  ok "Module installed"
else
  info "Step 1/3 - skipping build (driver in-tree)"
fi

info "Loading gs_usb module"
if lsmod | grep -q '^gs_usb'; then
  ok "gs_usb already loaded"
else
  sudo modprobe gs_usb || fail "Failed to modprobe gs_usb"
  ok "gs_usb loaded (the 'tainting kernel: signature missing' warning is expected)"
fi

#########################################################################
#        STEP 2 - INSTALL THE CAN FILES (same as setup_rover.sh)        #
#########################################################################

info "Step 2/3 - Install the udev rule ($CAN_IFACE), enablecan and can.service"

# gs_usb is not always autoloaded on L4T, so pin it at boot (setup_rover.sh does the same)
if ! render_template etc/modules-load.d/gs_usb.conf | cmp -s - /etc/modules-load.d/gs_usb.conf; then
  render_template etc/modules-load.d/gs_usb.conf | sudo tee /etc/modules-load.d/gs_usb.conf >/dev/null
  ok "gs_usb is loaded at every boot (/etc/modules-load.d/gs_usb.conf)"
fi

# Never write a second, different copy: the files come from the installer's templates, and
# when they are already installed exactly so (setup_rover.sh ran first) they are left alone.
if can_files_installed >/dev/null; then
  ok "Already installed, the same as setup_rover.sh installs them; not rewriting them"
  sudo systemctl enable can.service >/dev/null 2>&1 || true
  sudo systemctl restart can.service || warn "can.service did not start cleanly - check 'journalctl -u can.service'"
else
  echo "  New, or different from the installer's version (replaced):"
  can_files_installed | sed 's/^/    /' || true
  # create_can_service is the installer's own step (lib/can.sh): udev rule and live rename,
  # enablecan, can.service, can-watchdog, can-selftest, then it enables and starts them.
  # It reports nothing itself; the check below does.
  create_can_service >/dev/null 2>&1 || true
  if missing="$(can_files_installed)"; then
    ok "Installed the CAN files (bitrate $CAN_BITRATE, interface $CAN_IFACE)"
  else
    fail "Could not install: $(echo "$missing" | tr '\n' ' ')"
  fi
fi

#########################################################################
#                     STEP 3 - CHECK can.service                        #
#########################################################################

info "Step 3/3 - Check can.service"

sleep 1
if systemctl is-active --quiet can.service; then
  ok "can.service is active"
else
  warn "can.service is not active; see 'systemctl status can.service'"
fi

#########################################################################
#                          FINAL SUMMARY                                #
#########################################################################

info "Summary"

echo
echo "  Interface state:"
ip -br link show "$CAN_IFACE" 2>/dev/null | sed 's/^/    /' \
  || echo "    $CAN_IFACE not present yet (plug in adapter or reboot)"

echo
echo "  Files installed (the same as setup_rover.sh installs):"
for f in "${CAN_FILES[@]}" etc/modules-load.d/gs_usb.conf; do
  echo "    /$f"
done
[[ $SKIP_BUILD -eq 0 ]] && echo "    /lib/modules/$KERNEL_VERSION/updates/gs_usb.ko"

echo
echo "  Next steps:"
echo "    - If the adapter is plugged in and you see 'UP,LOWER_UP', you're done."
echo "    - If you see 'DOWN' or the interface is missing, unplug/replug the adapter"
echo "      and run: sudo systemctl restart can.service"
echo "    - If the link is UP but nothing answers: sudo can-selftest"
echo "    - Reboot to verify the setup survives a full boot cycle."
echo "    - Update your ROS config's device_port to: $CAN_IFACE (setup_rover.sh does this)"
echo

ok "Setup complete."
