# Rover Robotics ROS 2 Installation Scripts

Set up a Rover Robotics platform with ROS 2 by hand, one script at a time.
These scripts install ROS 2, clone and build the rover workspace, configure the
robot for its wheels and controller, install udev rules, and optionally create
a systemd service that starts the driver at boot.

These scripts set up a real robot. To try the robots in simulation (Gazebo), use
[Rover Land](https://github.com/RoverRobotics/rover_land) instead; it needs none of this.

## Contents

- [Before you begin](#before-you-begin)
- [Quick start](#quick-start)
- [Step 1: Install ROS 2](#step-1-install-ros-2)
- [Step 2: Build the CAN kernel module (Jetson only)](#step-2-build-the-can-kernel-module-jetson-only)
- [Step 3: Set up the rover](#step-3-set-up-the-rover)
  - [Robot model](#robot-model), [MAX wheel size](#max-wheel-size-max-only), [Controller](#controller-ps4-or-ps5), [Components](#components), [Sensors](#sensors), [While it installs](#while-it-installs)
- [Verify the install](#verify-the-install)
- [More documentation](#more-documentation)
- [Need help?](#need-help)

Sections marked ▸ open when you click them.

---

## Before you begin

| | |
|---|---|
| **Operating system** | Ubuntu 22.04 (Jammy) or Ubuntu 24.04 (Noble) |
| **ROS 2** | Humble (on Jammy) or Jazzy (on Noble) |
| **Hardware** | Intel/AMD x86, Raspberry Pi, or NVIDIA Jetson (AGX Orin / Orin Nano). The installer detects which and adapts. |
| **Network** | Internet connection required |
| **Privileges** | A user with `sudo`. Do **not** run the scripts with `sudo`; they call it themselves where needed. |

## Quick start

```bash
git clone https://github.com/RoverRobotics/rover_install_scripts_ros2
cd rover_install_scripts_ros2
chmod +x *.sh
./jetson/setup_jetson_can.sh     # NVIDIA Jetson with a CAN robot only (Step 2)
./setup_rover.sh                 # asks for the robot, controller and components (Step 3)
```

`setup_rover.sh` offers to install ROS 2 if it is missing. The steps below explain each part.

---

## Step 1: Install ROS 2

Optional: `setup_rover.sh` (Step 3) checks for ROS 2 and offers to install it.

| Ubuntu | ROS 2 | Driver branch used |
|---|---|---|
| 22.04 | Humble | `humble` |
| 24.04 | Jazzy | `jazzy` |

If ROS 2 is already installed, the installer uses it and the matching driver
branch. If both are installed, it uses the one that matches Ubuntu. If none is
installed, it offers to install the right one by running `tools/ros2_installation.sh`
(desktop package set). Other Ubuntu releases are not supported.

<details>
<summary><b>Install ROS 2 on its own</b> (for example the smaller <code>base</code> package set)</summary>

```bash
./tools/ros2_installation.sh
```

You will be asked which distribution (Humble or Jazzy) and whether you want the
**desktop** or **base** package set. Pick `base` for a headless robot computer;
`desktop` adds RViz and the GUI tools.

Non-interactive options:

```
-d, --distro SEL     1 or "humble" | 2 or "jazzy"
-p, --package SEL    1 or "desktop" | 2 or "base"
-y, --yes            Non-interactive apt
-f, --force          Install even if the Ubuntu release does not match
    --upgrade        Also run a full 'apt-get upgrade' first (off by default)
    --refresh-keys   Re-download the ROS keyring (fixes signature errors)
-h, --help           Show usage
```

```bash
./tools/ros2_installation.sh -d humble -p base -y
```

`--upgrade` is off by default on purpose: on a Jetson a full upgrade can pull
in an L4T or kernel update you did not ask for.

</details>

---

## Step 2: Build the CAN kernel module (Jetson only)

**Only NVIDIA Jetson boards need this step.** Intel/AMD x86 machines and
Raspberry Pi already ship the `gs_usb` module in the stock Ubuntu kernel and
autoload it when the adapter is plugged in, so there is nothing to do.

```bash
./jetson/setup_jetson_can.sh
```

If you skip this step on a Jetson, `setup_rover.sh` will detect the missing
module and tell you.

<details>
<summary><b>Why a Jetson needs it, and what the script does</b></summary>

The stock Jetson kernels do **not** ship `gs_usb`: not JetPack 6, and not JetPack 7 either (checked on
JetPack 7.2.1, L4T 39.2.1, on an Orin). A custom kernel may have it built in; the script checks
with `modinfo gs_usb` and builds nothing then. Without it the USB-CAN adapter
enumerates as a USB device but never produces a CAN network interface, so the
rover looks dead on the bus.

The script builds `gs_usb` for the running kernel if it is missing, then installs the same CAN files
as `setup_rover.sh` (the `rovercan` udev rule, `enablecan`, `can.service`,
`can-watchdog` and `can-selftest`, from the same templates), so the two never
disagree; files that are already installed that way are left alone. For a PS4/PS5 controller,
`./jetson/setup_jetson_gamepad.sh --install` does the same for the pad driver. Neither needs a reflash.

If you are building a base image from scratch and want the drivers inside the
kernel itself, see
[kernel_customization_jetpack6.md](docs/kernel_customization_jetpack6.md) or
[kernel_customization_jetpack7.md](docs/kernel_customization_jetpack7.md).
On a robot that is already running, use the scripts above instead.

</details>

---

## Step 3: Set up the rover

```bash
./setup_rover.sh
```

The installer walks you through four steps: robot, controller, components,
and a review screen. **Nothing is installed until you select Install on the
review screen**; Esc cancels at any point. If the ROS 2 distro installed on
the computer is the one the Ubuntu version calls for, it is used without asking.

More detail on each choice (gamepad mapping, `ROS_DOMAIN_ID`, Cyclone DDS and Zenoh, GPS,
RealSense) is in [docs/install_options.md](docs/install_options.md); the CAN setup is in
[docs/can.md](docs/can.md).

### Robot model

`Mini`, `Miti`, `Zero`, `Pro`, `Max`, `Mega`.

### MAX wheel size (MAX only)

<details>
<summary><b>13 or 15 inch wheels: which config and URDF the installer sets</b></summary>

MAX wheels come in two sizes the installer supports, each needing a different
config and URDF:

| Wheels | Config | Wheel radius |
|---|---|---|
| 13 inch | `max_130_config.yaml` | 0.155 m (calibrated effective radius; nominal 0.1651) |
| 15 inch | `max_150_config.yaml` | 0.1905 m |

The 6.5 inch and 10 inch variants are no longer supported: the installer does not
offer them and `roverrobotics_ros2` no longer ships their configs.

The installer sets both the config and the URDF in `max.launch.py` to match, and
points `max_teleop.launch.py` at the same config so the controller speed limits
in it apply.
Getting this wrong does not throw an error. It silently scales odometry and
commanded velocity by the ratio of the two wheel radii.

</details>

### Controller: PS4 or PS5

Every `*_teleop.launch.py` in `roverrobotics_ros2` ships pointed at
`ps5_controller.launch.py`. The installer repoints them at whichever pad you
select, so a PS4 (DualShock 4) works without hand-editing a launch file. With `-y`
and no `-g`, the installer keeps the PS5.

### Components

One checklist. Each item sets up everything it needs, including its services
and watchdogs, and nothing it does not. The installer also asks for a **ROS_DOMAIN_ID**;
see [ROS domain](docs/install_options.md#ros-domain).

<details>
<summary><b>What each item sets up</b></summary>

| Item | Default | What it sets up |
|---|---|---|
| **Start the driver at boot** | off | `roverrobotics.service`, which launches the driver at boot, restarts it if it exits, and stops it gracefully so it brakes the motors |
| **USB-CAN adapter** (CAN robots only) | on | `rovercan` udev rule, `can.service`, `can-watchdog` (restarts CAN if the link drops or the bus goes bus-off) and `can-selftest`; see [CAN interface naming](docs/can.md#can-interface-naming) |
| **BNO055 IMU** | off | the patched IMU driver and, together with **Start the driver at boot**, `rover-bno055.service`, which runs the IMU on its own so that losing it never stops the robot: it clears the serial port before each start, waits for an IMU that appears late at boot, and restarts it if it exits. Also `imu-watchdog`, which restarts the IMU if `/imu/data` stops and reports when only removing the sensor's power can help. The IMU stays off until you switch it on in `accessories.yaml` |
| **Intel RealSense** | off | the librealsense SDK and ROS wrapper; see [Intel RealSense](docs/install_options.md#intel-realsense-optional) |
| **Start the camera at boot** | off | `rover-realsense.service` with a boot delay and a USB reset, and `realsense-watchdog`, which restarts the camera if frames stop. Selects RealSense too |
| **RPLIDAR S2** | off | the lidar driver |
| **u-blox GPS** (Jazzy only) | off | the u-blox GPS driver and `rover-ublox.service`, with a data watchdog. The GPS stays off until you switch it on; see [GPS](docs/install_options.md#gps-jazzy-only) |
| **Udev rules** | on | stable `/dev` names for the ESCs, IMU, lidar and GPS |
| **ROS 2 middleware** | Cyclone DDS on a Jetson, Fast DDS elsewhere | `cyclone`, `fastdds` or `zenoh`. Cyclone is set up so the robot keeps working when it loses the network; see [Cyclone DDS](docs/install_options.md#cyclone-dds-and-losing-the-network). It is the default on a Jetson, where Fast DDS has been seen to stop delivering messages shortly after start. Zenoh is **experimental** and offered on Jazzy only; see [Zenoh](docs/install_options.md#zenoh-experimental) |

</details>

<details>
<summary><b>About the BNO055 driver</b></summary>

The BNO055 driver comes from `ssharma0704/bno055` branch `fix-startup-race`:
upstream `flynneva/bno055` plus a retry of the serial connect and sensor setup,
submitted upstream as flynneva/bno055 pull request 85. Upstream can exit at boot
before the IMU's serial port appears. The branch also makes that retry reach its
later attempts, which an already-declared parameter and an exit inside the sensor
setup used to prevent, and makes the driver give up after a few seconds of failed
reads rather than stay running and publish nothing when the sensor goes away.

</details>

### Sensors

Installing a sensor driver does not switch it on by itself: set `active: true`
for that sensor in `roverrobotics_driver/config/accessories.yaml`, since a sensor
is only started when its `active` flag is true. The IMU and the GPS each read that
same file from their own launch file, `imu.launch.py` and `gps.launch.py`, run by
their own service; the other sensors are started by `accessories.launch.py` with
the robot software.

### While it installs

After you select Install the installer asks for your sudo password once and
keeps it valid until it finishes, so it never stops halfway for a password.
Each long step shows one live line instead of scrolling output, and the full output of
every step is written to **`~/rover_setup.log`**.

<details>
<summary><b>Reading the progress line</b></summary>

```
[4/9]: Installing NVIDIA JetPack and CUDA   (12:41 elapsed)
  / Installing nvidia-jetpack  [########............]  43%  8:36 elapsed, about 11:24 left
```

- The **spinner** turns several times a second while the step runs. If it stops
  turning, the installer itself has stopped.
- The **bar and the time left** compare the elapsed time with how long that step
  usually takes. A step running past its usual time stays at 99% and says
  `taking longer than usual` rather than looking stuck.
- A finished step leaves `done: <step> (m:ss)`. A failed step prints
  `FAILED: <step>` in red, followed by the last 15 lines that step produced.
- `[n/total]` counts the main steps, with the total time so far. The installer
  also prints an estimate of the whole install once you select Install.

Run without a terminal (for example `-y` with the output redirected to a file),
the installer prints a plain line when each step starts and ends instead of the
live line.

</details>

<details>
<summary><b>Waiting for apt</b> (when another program is installing packages)</summary>

Only one program can install packages at a time. Ubuntu's
automatic updates, and on JetPack 7 NVIDIA's own Docker setup after
`nvidia-jetpack`, can be installing at the same moment, and apt normally fails at
once with `Could not get lock`. For the length of the install the installer adds
`/etc/apt/apt.conf.d/90rover-installer-lock-wait`, so every apt command, including
the ones inside Intel's RealSense script, waits up to 10 minutes instead. The
file is removed when the installer exits, whether it finished, failed or was
cancelled.

</details>

---

## Verify the install

```bash
source ~/rover_workspace/install/setup.bash
```

| Check | Command | Expect |
|---|---|---|
| CAN bus | `ip -details link show rovercan` and `candump rovercan` | `UP` and `ERROR-ACTIVE`, traffic from the VESCs |
| Driver | `ros2 launch roverrobotics_driver miti_teleop.launch.py` | starts without errors (use your robot's name) |
| Odometry | `ros2 topic hz /odometry/wheels` | a steady rate |
| Gamepad | `ros2 topic echo /joy` | axis values change as you move the sticks |
| Camera (if installed) | `ros2 topic hz /camera/camera/color/image_raw` | about 30 Hz |
| Services | `systemctl status can.service roverrobotics.service rover-realsense.service` | `active (running)` |
| Driver log | `journalctl -u roverrobotics.service -f` | no repeating errors |

On a Jetson with the source build, `realsense-viewer` shows the camera directly.

<details>
<summary><b>The CAN interface is up but <code>candump</code> shows nothing: <code>sudo can-selftest</code></b></summary>

```bash
sudo can-selftest
```

Stage 1 puts the adapter into loopback, where it transmits to itself and needs
no rover, no VESCs and no wiring, so a failure there is the adapter itself and
nothing else. If it passes, stage 2 listens passively and names which of the
four VESCs are broadcasting, and stage 3 sweeps the common bitrates if the bus
is silent, which separates a bitrate mismatch from nothing being connected. The
whole run is written to `/tmp/can-selftest-<timestamp>.log`, and normal mode is
restored when it finishes, including if you interrupt it.

</details>

---

## More documentation

| Document | What is in it |
|---|---|
| [Install options](docs/install_options.md) | Gamepad mapping, `ROS_DOMAIN_ID`, Cyclone DDS and losing the network, Zenoh, GPS, RealSense |
| [CAN](docs/can.md) | How the USB-CAN adapter is set up, its stable `rovercan` name, adapters that need a replug |
| [What gets installed](docs/what_gets_installed.md) | Every file and service the installer adds, and where it comes from |
| [Troubleshooting](docs/troubleshooting.md) | Common problems and fixes, known limitations |
| [Re-running, updating and uninstalling](docs/maintenance.md) | What a re-run changes, and how to remove everything |
| [CAN diagnostics](docs/CAN_Diagnostics.md) | Finding a CAN bus fault step by step |
| [Jetson CAN setup](docs/jetson_can_setup.md) ([quick start](docs/jetson_can_setup_quickstart.md)) | The CAN setup on a Jetson by hand |
| [Jetson kernel: JetPack 6](docs/kernel_customization_jetpack6.md), [JetPack 7](docs/kernel_customization_jetpack7.md) | Building a Jetson kernel with CAN and gamepad support |
| [Working on these scripts](docs/development.md) | How the repository is organised, and the tests CI runs |
| [Changelog](CHANGELOG.md) | What changed in each release, and commands that moved |

---

## Need help?

Check the [Rover Robotics documentation](https://roverrobotics.com) or open a
discussion on [GitHub](https://github.com/RoverRobotics).
