# Jetson CAN Setup - Quickstart

Setup for USB-CAN (gs_usb) -> VESC on a Jetson. Target: L4T R36.x, kernel `5.15.x-tegra`,
candleLight-family adapter (USB ID `1d50:606f`), VESC on classic CAN at 500 kbps.

## 1. Verify system

```bash
uname -r                                   # 5.15.x-tegra
zcat /proc/config.gz | grep CAN_GS_USB     # "not set" -> build needed (stock JetPack 6 and 7); =m or =y -> go to step 4
ls /lib/modules/$(uname -r)/build          # headers must exist; else apt install nvidia-l4t-kernel-headers
```

## 2. Build gs_usb.ko out-of-tree

Source tag must match `uname -r` major.minor (`v5.15` for 5.15.x, `v6.8` for 6.8.x, ...).

```bash
mkdir -p ~/gs_usb_build && cd ~/gs_usb_build
wget https://raw.githubusercontent.com/torvalds/linux/v5.15/drivers/net/can/usb/gs_usb.c
printf 'obj-m := gs_usb.o\nKDIR := /lib/modules/$(shell uname -r)/build\nPWD := $(shell pwd)\n\nall:\n\t$(MAKE) -C $(KDIR) M=$(PWD) modules\n\nclean:\n\t$(MAKE) -C $(KDIR) M=$(PWD) clean\n' > Makefile
make
```

"Compiler differs from the one used to build the kernel" is a harmless warning.

## 3. Install and load

```bash
sudo mkdir -p /lib/modules/$(uname -r)/updates
sudo cp gs_usb.ko /lib/modules/$(uname -r)/updates/
sudo depmod -a
sudo modprobe gs_usb
lsmod | grep gs_usb
```

The `tainting kernel: signature missing` warning is expected for OOT modules.

## 4. Stable name, enablecan and can.service

```bash
cd ~/rover_install_scripts_ros2 && ./jetson/setup_jetson_can.sh
ip -br link show rovercan    # expect UP,LOWER_UP,ECHO (interface only, not the VESCs)
```

This installs the same files as `setup_rover.sh`. Do not write them by hand: an older copy
would replace the installer's version. (The script also does steps 1-3 when they are needed.)

## 5. ROS config

`device_port: "rovercan"` in the active robot config under
`~/rover_workspace/src/roverrobotics_ros2/roverrobotics_driver/config/<model>_config.yaml`.
Rebuild: `cd ~/rover_workspace && colcon build` (without `--symlink-install`, like `setup_rover.sh`).

## 6. Reboot test

```bash
sudo reboot
# after login:
ip -br link show rovercan    # UP,LOWER_UP expected
candump rovercan             # VESC telemetry streaming
```

---

## Gotchas worth remembering

- **Kernel upgrade breaks the module.** `apt upgrade` of `nvidia-l4t-kernel` changes
  `uname -r`; your `.ko` no longer matches. Rebuild + reinstall as in steps 2-3.
  Prevent with `sudo apt-mark hold nvidia-l4t-kernel nvidia-l4t-kernel-headers`.
- **`LOWER_UP` is not proof the VESCs are alive.** It only means the adapter's link
  layer is up, and it appears with nothing else on the bus. The real test is
  `candump rovercan`; no frames means check VESC power, wiring polarity, 120 ohm
  termination, and that the VESC is configured for 500k classic CAN (not FD).
- **Swapping adapters**: any `1d50:606f` device matches the rule - plug-and-play
  interchangeable. Different VID/PID? Change `CAN_VID` / `CAN_PID` in
  `lib/can.sh` and run the script again.
- **Different bitrate**: change `CAN_BITRATE` in `lib/can.sh` and run the script again.
- **Rule debug**: `udevadm test /sys/class/net/canN` shows what rules fire and what
  env vars are set. Look for a line naming your rule file - its absence means no
  match. `systemd v249` (shipped on this L4T) does **not** have `udevadm verify`;
  don't bother looking for it.
- **can0 on this machine is on-chip MTTCAN**, not the USB adapter. MTTCAN is
  currently unwired; don't confuse its bus-off errors for USB-CAN problems.
