#!/bin/bash
# The Jetson PlayStation gamepad kernel module script moved to jetson/setup_jetson_gamepad.sh.
# This wrapper keeps the old command (./setup_jetson_gamepad.sh) working; it runs the moved script with
# the same arguments.
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/jetson/setup_jetson_gamepad.sh" "$@"
