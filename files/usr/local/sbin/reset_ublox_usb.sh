#!/bin/bash
# Power-cycle the u-blox receiver over USB before the driver starts, so a wedged
# receiver gets a clean start. Always exits 0: no receiver must not stop the service.
for dev in /sys/bus/usb/devices/*; do
  [ "$(cat "$dev/idVendor" 2>/dev/null)" = "1546" ] || continue
  if [ -w "$dev/authorized" ]; then
    echo 0 > "$dev/authorized"
    sleep 1
    echo 1 > "$dev/authorized"
    echo "reset_ublox_usb: power-cycled $(basename "$dev")"
  fi
done
exit 0
