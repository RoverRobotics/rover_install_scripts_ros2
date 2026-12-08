# Jetson CAN Setup - Beginner's Guide

This guide walks you through setting up the USB-CAN adapter on a fresh NVIDIA Jetson
so that it can talk to the VESC motor controller. If you follow every step in order,
it will work. No prior knowledge of Linux kernels, udev, or systemd is required - just
the ability to copy-paste commands into a terminal.

**Estimated time:** 20-30 minutes.

---

## What we are doing and why

The Jetson's stock Ubuntu install does not come with a driver for the USB-CAN adapter
we use (brand: Geschwister Schneider / candleLight / InnoMaker, USB ID `1d50:606f`).
Without this driver, plugging the adapter into the Jetson does nothing - the operating
system doesn't know what it is.

We will:

1. Build the missing driver ourselves (it's called `gs_usb`).
2. Install it into the system so it loads every time the Jetson boots.
3. Tell the system to give the adapter a friendly, stable name (`rovercan`) so your
   robot code can find it reliably, no matter which USB port you use.
4. Tell the system to automatically turn the CAN connection ON at boot.
5. Point the robot software at the new name.

At the end, you will plug in the USB-CAN adapter, power on the Jetson, and everything
will just work.

---

## Before you start

You need:

- A Jetson running L4T R36.x (JetPack 6) with kernel version `5.15.x-tegra`. If you
  have a different Jetson (older JetPack / different kernel), the driver source
  version in **Step 2** below needs to change - see the "Other kernel versions" box.
- The Jetson connected to the internet (to download the driver source).
- The USB-CAN adapter itself. Do not plug it in yet.
- The VESC already wired to the USB-CAN adapter (CAN-H to CAN-H, CAN-L to CAN-L,
  with proper 120-ohm termination on the bus).
- The `rover_install_scripts_ros2` repository cloned into your home directory, i.e.
  `~/rover_install_scripts_ros2/` exists. It contains some files this guide
  copy into system locations.

---

## How to open a terminal

Press `Ctrl + Alt + T`. A black window will appear with a prompt like:

```
rover@ubuntu:~$
```

Everything in this guide is typed into that terminal. To paste something from this
document into the terminal, use `Ctrl + Shift + V` (regular `Ctrl + V` does not work
in most terminals).

When a step says "run this command", select the text, copy it, paste into the
terminal, and press `Enter`.

---

## A note about `sudo` and passwords

Many commands below start with `sudo`. This is Linux's way of saying "do this as the
administrator". The first time you use `sudo` in a terminal session, it will ask for
your password. Type it (you will not see any characters appear as you type - this is
normal) and press `Enter`. It will remember the password for about 5 minutes, so you
won't have to type it every single command.

---

## Step 1 - Verify your system is the right one

Run these three commands, one at a time, and check the output:

```bash
uname -r
```

You should see something like `5.15.185-tegra`. Note down your exact version - we will
need it later. If the version starts with a different number like `6.8` or `4.9`,
**stop** and read the "Other kernel versions" box under Step 2 before continuing.

```bash
cat /etc/nv_tegra_release
```

The first line should mention `R36` (or similar). This confirms it is a Jetson running
NVIDIA L4T, not some other ARM computer.

```bash
zcat /proc/config.gz | grep CAN_GS_USB
```

You should see exactly this:

```
# CONFIG_CAN_GS_USB is not set
```

This confirms the driver is missing and we need to build it. If the output instead
says `CONFIG_CAN_GS_USB=y` or `=m`, the driver is already in the system and you can
skip to **Step 6**. The stock JetPack 6 and JetPack 7 kernels do not have it; a custom kernel may.

Also verify the Linux kernel headers are installed (we need them to build the driver):

```bash
ls /lib/modules/$(uname -r)/build
```

You should see a directory listing (lots of files). If instead you see
`No such file or directory`, install the headers:

```bash
sudo apt install nvidia-l4t-kernel-headers
```

---

## Step 2 - Download the driver source code

We need one single C source file that contains the entire driver. It comes from the
official Linux kernel repository. The version of the source **must match the major +
minor part of your kernel**. For a `5.15.x-tegra` kernel, use the `v5.15` tag.

Make a workspace and download the file:

```bash
mkdir -p ~/gs_usb_build
cd ~/gs_usb_build
wget https://raw.githubusercontent.com/torvalds/linux/v5.15/drivers/net/can/usb/gs_usb.c
```

After it finishes, run `ls` and you should see `gs_usb.c` listed. It's about 25 KB.

> **Other kernel versions**
> - If `uname -r` said `6.8.x-tegra`, change `v5.15` above to `v6.8`.
> - If you got a different kernel major.minor, use that version tag.
> - Source code lives in the Linux github: https://github.com/torvalds/linux - >   click "tags", find your version, then navigate to `drivers/net/can/usb/gs_usb.c`.

---

## Step 3 - Build the driver

A "build" means turning the source code (`.c`) into a loadable binary (`.ko`) that
the kernel can use. To do this we need a small file called a `Makefile` that tells
the build system what to compile.

Create the Makefile by pasting this **entire block** into the terminal at once and
pressing Enter (do not reformat it - the spacing must be tabs):

```bash
cd ~/gs_usb_build
printf 'obj-m := gs_usb.o\nKDIR := /lib/modules/$(shell uname -r)/build\nPWD := $(shell pwd)\n\nall:\n\t$(MAKE) -C $(KDIR) M=$(PWD) modules\n\nclean:\n\t$(MAKE) -C $(KDIR) M=$(PWD) clean\n' > Makefile
```

Now compile:

```bash
make
```

This will run for a few seconds. You will see several `CC` and `LD` lines scroll past.
At the end, if you see **no errors**, it worked.

A single warning like `the compiler differs from the one used to build the kernel`
is **harmless** - ignore it.

Verify the output file was created:

```bash
ls -la gs_usb.ko
```

You should see `gs_usb.ko` listed, about 100 KB in size.

**If this step fails with compile errors**, the most likely cause is that the source
version doesn't match your kernel. Go back to Step 2 and try a closer version tag.

---

## Step 4 - Install and load the driver

"Install" means copying the `.ko` file to a special directory so the kernel knows
where to find it. "Load" means actually activating it right now.

```bash
sudo mkdir -p /lib/modules/$(uname -r)/updates
sudo cp ~/gs_usb_build/gs_usb.ko /lib/modules/$(uname -r)/updates/
sudo depmod -a
```

The `depmod` command rebuilds the kernel's internal list of available modules so it
knows about our new one.

Now load it:

```bash
sudo modprobe gs_usb
```

You will see a warning:

```
module verification failed: signature and/or required key missing - tainting kernel
```

This is **completely normal and harmless**. It just means the driver isn't
cryptographically signed (only drivers shipped by NVIDIA are). The driver will still
work.

Verify the driver is loaded:

```bash
lsmod | grep gs_usb
```

You should see:

```
gs_usb                 24576  0
can_dev                36864  2 mttcan,gs_usb
```

If you see those two lines, the driver is loaded successfully.

---

## Step 5 - Plug in the USB-CAN adapter and confirm it is detected

Now plug the USB-CAN adapter into one of the Jetson's USB ports. Wait about 3 seconds.

Check that Linux sees it:

```bash
lsusb | grep 1d50
```

You should see a line like:

```
Bus 001 Device 006: ID 1d50:606f OpenMoko, Inc. Geschwister Schneider CAN adapter
```

If you don't see that line, try a different USB port, or check the LED on the adapter
(it should light up when plugged in).

Now check that it shows up as a CAN network interface:

```bash
ip -br link show type can
```

You should see multiple `canN` lines. One of them is the USB adapter, another is the
Jetson's built-in on-chip CAN (which we are not using). To find which one is the USB
adapter, run:

```bash
for i in {0..4}; do
  driver=$(readlink /sys/class/net/can$i/device/driver 2>/dev/null | xargs basename 2>/dev/null)
  echo "can$i: $driver"
done
```

The one that says `gs_usb` is the USB adapter. The ones that say `mttcan` are the
Jetson's built-in CAN ports (not used).

**Important:** the number the USB adapter gets (`can0`, `can1`, etc.) can change
between reboots, which is exactly why we need the next step.

---

## Step 6 - Install the stable name and the startup service

Run the installer's CAN script:

```bash
cd ~/rover_install_scripts_ros2
./jetson/setup_jetson_can.sh
```

It installs the same files as `setup_rover.sh`:

- a udev rule that names the adapter `rovercan`, whatever number the kernel gives it;
- `enablecan` and `can.service`, which turn the CAN link on at every boot;
- `can-watchdog`, which brings the link back if the adapter is unplugged and replugged;
- `can-selftest`, which tells a stuck adapter from a quiet bus.

Do not write these files by hand: an older copy would replace the installer's version.

Check that the interface is up:

```bash
ip -br link show rovercan
```

The expected output is:

```
rovercan          UP             <NOARP,UP,LOWER_UP,ECHO>
```

If you still see `canN` with a number instead of `rovercan`, unplug the adapter, wait
3 seconds and plug it back in. If that does not help, check that its USB ID is `1d50:606f`
(Step 5).

`UP` and `LOWER_UP` mean the interface is configured and the adapter's link layer is
up. Neither one says anything about the VESCs - a CAN interface shows `LOWER_UP` with
nothing else on the bus at all. To find out whether the VESCs are answering, watch the
bus with `candump rovercan` as in Step 8, or run `sudo can-selftest`.

---

## Step 7 - Point your robot config at `rovercan`

The robot driver software reads a config file to know which interface to talk to.
Edit the config for your specific robot model. For a Miti rover:

```bash
nano ~/rover_workspace/src/roverrobotics_ros2/roverrobotics_driver/config/miti_config.yaml
```

Find the line that says `device_port:` and change its value to `rovercan`:

```yaml
device_port: "rovercan"
```

Save (`Ctrl + O`, `Enter`) and exit (`Ctrl + X`).

If you run a different robot model, edit its config file instead:
`max_130_config.yaml`, `max_150_config.yaml`, `mega_config.yaml`, etc.

Rebuild the ROS workspace so the change takes effect:

```bash
cd ~/rover_workspace
colcon build      # same build mode as setup_rover.sh; mixing in --symlink-install fails on an existing install/
```

---

## Step 8 - Reboot and verify everything comes up on its own

This is the final test. Reboot:

```bash
sudo reboot
```

Wait for the Jetson to come back up, log in, open a new terminal, and run:

```bash
ip -br link show rovercan
```

You should see `rovercan UP <NOARP,UP,LOWER_UP,ECHO>` without having to run anything
manually.

Then confirm the VESCs are actually talking, which is the real test:

```bash
sudo apt install can-utils  # only needed once, if not already installed
candump rovercan
```

You should see a stream of messages scrolling by - motor controller telemetry.
Press `Ctrl + C` to stop.

**If that works, you are done.** The setup will survive every reboot from now on.

---

## Troubleshooting

### "modprobe: FATAL: Module gs_usb not found" after a reboot

Cause: a kernel upgrade changed `uname -r` and the old `.ko` no longer matches.

Fix: rebuild and reinstall:

```bash
cd ~/gs_usb_build
make clean
make
sudo cp gs_usb.ko /lib/modules/$(uname -r)/updates/
sudo depmod -a
sudo modprobe gs_usb
```

**Prevention:** freeze the kernel version so `apt upgrade` can't change it:

```bash
sudo apt-mark hold nvidia-l4t-kernel nvidia-l4t-kernel-headers
```

To unfreeze later, replace `hold` with `unhold`.

### `can.service` is in "failed" state after boot

Look at the error:

```bash
journalctl -u can.service --no-pager | tail -30
```

Common causes:

- **"rovercan did not appear within 10s"** - the udev rule isn't renaming the interface.
  Check Step 6 worked. Run `ip -br link show type can` - if you only see numbered
  `canN` with no `rovercan`, unplug and replug the adapter; if it still doesn't
  rename, check that `/etc/udev/rules.d/99-can-usb.rules` exists and the USB ID in
  it matches your adapter's ID from `lsusb`.

- **"Device or resource busy"** - the interface was already UP when the script tried
  to reconfigure it. The installer's `enablecan` brings the link DOWN first, so this
  points to an older copy: run `./jetson/setup_jetson_can.sh` again.

### `rovercan` is `UP` but `candump` shows nothing

`UP` and `LOWER_UP` describe the interface and the adapter's link layer only, not the
bus, so they appear whether or not anything else is connected. If the interface is up
but no frames arrive:

- Run `sudo can-selftest`. It loops the adapter back to itself, which needs no bus
  partner, so it tells you whether the adapter is wedged or the bus is simply quiet.
- Check the VESC is powered on.
- Check CAN-H and CAN-L are wired correctly and not swapped.
- Check the 120-ohm termination resistor is in place at both ends of the CAN bus.
- Verify the VESC is configured for 500 kbps classic CAN (not CAN-FD) in VESC Tool.

### You want to swap in a different USB-CAN adapter

If the new adapter also has USB ID `1d50:606f` (most CANable / candleLight /
InnoMaker adapters do), just unplug the old one and plug in the new one - no config
change needed.

If the new adapter has a different USB ID (check with `lsusb`), change
`CAN_VID` / `CAN_PID` at the top of `lib/can.sh`, run `./jetson/setup_jetson_can.sh` again
and replug.

### Your CAN bus runs at a different speed (not 500 kbps)

Change `CAN_BITRATE` at the top of `lib/can.sh` and run `./jetson/setup_jetson_can.sh` again. Common
values: `125000`, `250000`, `500000`, `1000000`.
