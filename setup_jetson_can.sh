#!/bin/bash
# The Jetson CAN kernel module (gs_usb) script moved to jetson/setup_jetson_can.sh.
# This wrapper keeps the old command (./setup_jetson_can.sh) working; it runs the moved script with
# the same arguments.
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/jetson/setup_jetson_can.sh" "$@"
