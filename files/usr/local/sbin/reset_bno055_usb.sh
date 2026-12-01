#!/bin/bash
# Flush the BNO055 serial port; power-cycle its FT232H only if the port is missing.
# Always exits 0 so the driver still starts without an IMU.
PORT=/dev/bno055

if [ -e "$PORT" ]; then
  python3 - "$PORT" <<'PY' 2>/dev/null || true
import os, sys, termios, time
try:
    fd = os.open(sys.argv[1], os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
except OSError:
    sys.exit(0)
try:
    termios.tcflush(fd, termios.TCIOFLUSH)
    time.sleep(0.2)
    try:
        while os.read(fd, 4096):
            pass
    except OSError:
        pass
    termios.tcflush(fd, termios.TCIOFLUSH)
    print("reset_bno055_usb: flushed %s" % sys.argv[1])
finally:
    os.close(fd)
PY
  exit 0
fi

for idv in /sys/bus/usb/devices/*/idVendor; do
  dev="${idv%/idVendor}"
  [ "$(cat "$idv" 2>/dev/null)" = "0403" ] || continue
  [ "$(cat "$dev/idProduct" 2>/dev/null)" = "6014" ] || continue
  auth="$dev/authorized"
  if [ -w "$auth" ]; then
    echo 0 > "$auth"; sleep 1
    echo 1 > "$auth"
    echo "reset_bno055_usb: power-cycled FT232H at $(basename "$dev")"
    command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=5
    sleep 2   # BNO055 needs time to boot before the node opens it
  fi
done
exit 0
