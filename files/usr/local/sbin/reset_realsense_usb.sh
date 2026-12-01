#!/bin/bash
# Power-cycle the RealSense over USB before the camera node starts, to recover
# from the enumeration failures the D435i is prone to. Always exits 0: no
# camera fitted must not stop the service from trying.
for dev in /sys/bus/usb/devices/*/product; do
  if grep -qi "RealSense" "$dev" 2>/dev/null; then
    usb_path=$(dirname "$dev")
    auth_file="${usb_path}/authorized"
    if [ -w "$auth_file" ]; then
      echo 0 > "$auth_file"
      sleep 1
      echo 1 > "$auth_file"
      echo "reset_realsense_usb: power-cycled $(basename "$usb_path")"
    fi
  fi
done
exit 0
