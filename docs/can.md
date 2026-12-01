# CAN: setup, interface naming and adapters that need a replug

How `setup_rover.sh` sets up the USB-CAN adapter on the CAN robots (Mini, Miti, Miti 65, MAX, Mega). For a Jetson, build the CAN module first: [README, Step 2](../README.md#step-2-build-the-can-kernel-module-jetson-only). For diagnosing a CAN bus, see [CAN_Diagnostics.md](CAN_Diagnostics.md).

## CAN setup

Offered for every CAN-connected model (Mini, Miti, Miti 65, Max, Mega), and
ticked by default. See [CAN interface naming](#can-interface-naming) below.

<details>
<summary>Non-interactive options</summary>

```
-r, --robot TYPE     mini_2wd | mini | miti_65 | miti | zero | pro | max | mega
-w, --max-wheel IN   MAX wheel size in inches: 13 | 15
-g, --gamepad PAD    ps4 | ps5
-d, --distro NAME    ROS 2 distro (humble, jazzy)
    --with-service   Start the driver at boot
    --with-can       Set up the USB-CAN adapter (CAN robots; default yes)
    --no-can         Skip the CAN setup
    --with-imu       BNO055 IMU (serial flush before each start with --with-service)
    --with-lidar     RPLIDAR S2 driver
    --with-realsense Intel RealSense SDK and ROS wrapper
    --no-realsense   Skip RealSense without being asked
    --with-rs-service  Start the camera at boot, with watchdog (implies --with-realsense)
    --rmw NAME       ROS 2 middleware: cyclone (default on a Jetson), fastdds
                     or zenoh (experimental, Jazzy only). --with-cyclone,
                     --no-cyclone (or --with-fastdds) and --with-zenoh are kept
                     as aliases
    --with-cyclone   Use Cyclone DDS, set up so the robot
                     keeps working when it loses the network
    --domain-id N    ROS_DOMAIN_ID 0-101 (default: keep the one in ~/.bashrc)
    --with-gps       u-blox GPS driver and service (Jazzy only)
    --with-jetpack   Jetson + RealSense: install JetPack and CUDA if CUDA is missing
    --no-jetpack     Never install JetPack/CUDA
    --no-udev        Skip the udev rules
    --install-ros    Install the matching ROS 2 if it is missing (runs tools/ros2_installation.sh)
    --jp6            Force the JetPack 6 gamepad mapping
    --no-jp6         Force the stock gamepad mapping
-y, --yes            Non-interactive
-h, --help           Show usage
```

```bash
./setup_rover.sh --robot miti --gamepad ps5 --with-service -y
./setup_rover.sh -r max -w 13 -g ps5 --with-imu -y
./setup_rover.sh -r miti -g ps5 --with-service --with-imu --with-rs-service --with-cyclone -y
./setup_rover.sh -r max -w 13 -g ps5 --with-service --with-cyclone --domain-id 29 --with-gps -y
```

`--yes` requires `--robot`, and `--robot max` also requires `--max-wheel`.
There is no safe default for either.

</details>

## CAN interface naming

Most M-series rovers (Mini, Miti, Max, Mega) connect over a USB-CAN adapter
(`1d50:606f`: CANable / candleLight / InnoMaker USB2CAN V3.3).

The kernel's `canN` names are **not stable**. On the Jetson AGX Orin the two
onboard `mttcan` controllers and the USB adapter race for `can0`/`can1`/`can2`
at boot: the same adapter can come up as `can2` on one boot and `can0` on the
next. Anything pinned to a `canN` name will, on some boots, bind to an onboard
controller with nothing wired to it. That interface comes up `UP` and
`ERROR-ACTIVE` and looks perfectly healthy, but carries no data, and the driver
logs `Did not receive any data from the robot`, indistinguishable from a
genuinely failed bus.

`udev/99-can-usb.rules` therefore binds the adapter to the fixed name
**`rovercan`** by USB vendor and product ID, and `setup_rover.sh` updates
`device_port` in the robot's config to match. The same name is used by
`enablecan`, `can-watchdog`, `jetson/setup_jetson_can.sh` and the driver config, so
everything agrees.

> **Note:** that config edit is local to your clone. Running `git pull` inside
> `~/rover_workspace/src/roverrobotics_ros2` reverts `device_port` to `can0`.
> Re-run `setup_rover.sh` afterwards, or re-apply it by hand.

The adapters used on these rovers support **classic CAN only**: not CAN-FD and
not `berr-reporting`. `enablecan` tries CAN-FD first and falls back, reporting
which mode it settled on.

## USB-CAN adapters that need a replug

Not all `1d50:606f` adapters behave the same. Some boards come back cleanly
from a warm reboot; others enumerate, bind to `gs_usb` and bring the interface
`UP`, but their CAN core stays dead until the module is physically unplugged
and plugged back in.

A **canable.io CANable** was measured in this state on a Jetson AGX Orin
(L4T R39). It failed loopback, meaning it could not receive even its own
frames, so the fault was in the adapter rather than the bus. None of the
following recovered it:

- toggling `/sys/bus/usb/devices/<dev>/authorized`
- `usbreset` (USBDEVFS_RESET port-reset signalling)
- unbinding and rebinding the `gs_usb` driver
- unbinding and rebinding the USB device, forcing full re-enumeration
- reloading the `gs_usb` kernel module
- rebinding the parent hub
- cutting the port's VBUS with `uhubctl` (port status confirmed `off`)

Only a physical replug cleared it. If your adapter behaves this way, either
reflash its firmware (these boards expose a DFU interface) or use one that
survives a reboot. The **InnoMaker USB2CAN V3.3** does.

`sudo can-selftest` identifies the condition at stage 1 instead of sending you
looking at cables.

The same can happen to an adapter that is running: on a Jetson Orin Nano, a USB
reset of a `1d50:606f` adapter that was up and receiving left it dead twice in a
row, while resets of a freshly plugged adapter worked. `enablecan` therefore leaves
a working adapter alone: if `rovercan` is up, not bus-off, and a frame arrives within
2 seconds, it skips the reset. Re-running the installer or restarting `can.service`
on a running robot no longer touches the adapter.
