# Rover Robotics ROS 2 Installation Scripts

## About

- Sets up a Rover Robotics robot with ROS 2: installs ROS 2, clones and builds the rover workspace,
  configures the robot for its wheels and controller, installs udev rules, and can start the driver
  and sensors at boot.
- Works on Ubuntu 22.04 with ROS 2 Humble and Ubuntu 24.04 with ROS 2 Jazzy, on Intel/AMD x86,
  Raspberry Pi and NVIDIA Jetson. The installer detects which and adapts.
- For a real robot. To try the robots in simulation (Gazebo), use
  [Rover Land](https://github.com/RoverRobotics/rover_land) instead; it needs none of this.
- To run the robot in a container instead, for example ROS 2 Jazzy on a JetPack 6 Jetson, use
  [roverrobotics_ros2_docker](https://github.com/RoverRobotics/roverrobotics_ros2_docker): it runs
  this installer inside its image.

> [!IMPORTANT]
> Run the scripts as your normal user, **not with `sudo`**: they call `sudo` themselves where needed.
> On a Jetson, the robot's buttons depend on the controller driver: before driving, lift the wheels
> off the ground and test the emergency stop.

## Contents

Each section below is collapsed: click ▶ (the "Show …" line under a heading) to expand it.

- [About](#about)
- [New here? Start with this](#new-here-start-with-this)
  - [What you need](#what-you-need)
  - [Step 1: Install everything](#step-1-install-everything)
  - [Step 2: Check that it works](#step-2-check-that-it-works)
  - [Step 3: Everyday commands](#step-3-everyday-commands)
  - [Step 4: Change a setting](#step-4-change-a-setting)
  - [Where things are](#where-things-are)
- [Before you begin](#before-you-begin)
- [Step 1: Install ROS 2](#step-1-install-ros-2)
- [Step 2: Build the CAN kernel module (Jetson only)](#step-2-build-the-can-kernel-module-jetson-only)
- [Step 3: Set up the rover](#step-3-set-up-the-rover)
  - [Robot model](#robot-model)
  - [MAX wheel size (MAX only)](#max-wheel-size-max-only)
  - [Controller: PS4 or PS5](#controller-ps4-or-ps5)
  - [Components](#components)
  - [The BNO055 IMU driver](#the-bno055-imu-driver)
  - [Turning sensors on](#turning-sensors-on)
  - [While it installs](#while-it-installs)
  - [Waiting for apt](#waiting-for-apt)
- [Verify the install](#verify-the-install)
  - [CAN self-test](#can-self-test)
- [More documentation](#more-documentation)
- [Need help?](#need-help)

## New here? Start with this

<details>
<summary>Show the quick start for first-time users</summary>

This section takes you from a fresh computer to a robot that drives, and shows where everything
lives. You do not need to read the rest of this page to get started.

### What you need

- The robot's computer with Ubuntu 22.04 or 24.04, connected to the internet.
- A user that can use `sudo` (it asks for your password once).
- Time: from about 15 minutes to over an hour, depending on whether ROS 2 is already installed and
  whether the Intel RealSense camera is built from source (about 45 minutes more on a Jetson).

### Step 1: Install everything

```bash
git clone https://github.com/RoverRobotics/rover_install_scripts_ros2
cd rover_install_scripts_ros2
chmod +x *.sh
./jetson/setup_jetson_can.sh     # NVIDIA Jetson with a CAN robot only
./setup_rover.sh
```

`setup_rover.sh` asks for your robot, your controller (PS4 or PS5) and what to install. Pick
**Start the driver at boot** so the robot starts by itself. It offers to install ROS 2 if it is
missing. Nothing is installed until you select **Install** on the last screen. Reboot when it
finishes.

### Step 2: Check that it works

```bash
systemctl status roverrobotics          # expect: active (running)
ros2 topic hz /odometry/wheels          # in a new terminal; expect: a steady rate
```

Then lift the wheels off the ground, press the emergency stop on the controller, and check that
the wheels stop.

### Step 3: Everyday commands

| To do this | Run |
| --- | --- |
| See whether the robot software is running | `systemctl status roverrobotics` |
| Restart it | `sudo systemctl restart roverrobotics` |
| Watch its messages live (Ctrl+C to quit) | `journalctl -u roverrobotics -f` |
| Check the CAN adapter and the motor controllers | `sudo can-selftest` |
| Change the robot, controller or what is installed | `./setup_rover.sh` again |
| Remove what the installer set up | `./tools/uninstall.sh` |

### Step 4: Change a setting

Settings such as speed limits and which sensors are on live in the robot's config files (see
[Where things are](#where-things-are)). After editing one, rebuild and restart:

```bash
cd ~/rover_workspace && colcon build
sudo systemctl restart roverrobotics
```

### Where things are

| Folder or file | What it holds |
| --- | --- |
| `~/rover_workspace` | The robot software, built here |
| `~/rover_workspace/src/roverrobotics_ros2/roverrobotics_driver/config/` | The robot's settings, and `accessories.yaml` with the sensor switches |
| `~/rover_setup.log` | The full output of the last install |
| `/etc/systemd/system/roverrobotics.service` | Starts the robot software at boot |
| `~/.bashrc` | The lines that set up ROS 2 in every new terminal |

[What gets installed](docs/what_gets_installed.md) lists every file and service.

</details>

## Before you begin

<details>
<summary>Show the requirements</summary>

| | |
|---|---|
| **Operating system** | Ubuntu 22.04 (Jammy) or Ubuntu 24.04 (Noble) |
| **ROS 2** | Humble (on Jammy) or Jazzy (on Noble) |
| **Hardware** | Intel/AMD x86, Raspberry Pi, or NVIDIA Jetson (AGX Orin / Orin Nano). The installer detects which and adapts. |
| **Network** | Internet connection required |
| **Privileges** | A user with `sudo`. Do **not** run the scripts with `sudo`; they call it themselves where needed. |

```bash
git clone https://github.com/RoverRobotics/rover_install_scripts_ros2
cd rover_install_scripts_ros2
chmod +x *.sh
```

</details>

## Step 1: Install ROS 2

<details>
<summary>Show which ROS 2 is used, and how to install it on its own</summary>

Optional: `setup_rover.sh` (Step 3) checks for ROS 2 and offers to install it.

| Ubuntu | ROS 2 | Driver branch used |
|---|---|---|
| 22.04 | Humble | `humble` |
| 24.04 | Jazzy | `jazzy` |

If ROS 2 is already installed, the installer uses it and the matching driver
branch. If both are installed, it uses the one that matches Ubuntu. If none is
installed, it offers to install the right one by running `tools/ros2_installation.sh`
(desktop package set). Other Ubuntu releases are not supported.

To install ROS 2 on its own, for example to choose the smaller `base` package
set:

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

## Step 2: Build the CAN kernel module (Jetson only)

<details>
<summary>Show why a Jetson needs it, and what the script does</summary>

**Only NVIDIA Jetson boards need this step.** Intel/AMD x86 machines and
Raspberry Pi already ship the `gs_usb` module in the stock Ubuntu kernel and
autoload it when the adapter is plugged in, so there is nothing to do.

The stock Jetson kernels do **not** ship `gs_usb`: not JetPack 6, and not JetPack 7 either (checked on
JetPack 7.2.1, L4T 39.2.1, on an Orin). A custom kernel may have it built in; the script below checks
with `modinfo gs_usb` and builds nothing then. Without it the USB-CAN adapter
enumerates as a USB device but never produces a CAN network interface, so the
rover looks dead on the bus.

```bash
./jetson/setup_jetson_can.sh
```

This builds `gs_usb` for the running kernel if it is missing, then installs the same CAN files
as `setup_rover.sh` (the `rovercan` udev rule, `enablecan`, `can.service`,
`can-watchdog` and `can-selftest`, from the same templates), so the two never
disagree; files that are already installed that way are left alone. For a PS4/PS5 controller,
`./jetson/setup_jetson_gamepad.sh --install` does the same for the pad driver. Neither needs a reflash.

If you are building a base image from scratch and want the drivers inside the
kernel itself, see
[kernel_customization_jetpack6.md](docs/kernel_customization_jetpack6.md) or
[kernel_customization_jetpack7.md](docs/kernel_customization_jetpack7.md).
On a robot that is already running, use the scripts above instead.

If you skip this step on a Jetson, `setup_rover.sh` will detect the missing
module and tell you.

</details>

## Step 3: Set up the rover

<details>
<summary>Show the robot, controller and component choices</summary>

```bash
./setup_rover.sh
```

The installer walks you through four steps: robot, controller, components,
and a review screen. **Nothing is installed until you select Install on the
review screen**; Esc cancels at any point. If the ROS 2 distro installed on
the computer is the one the Ubuntu version calls for, it is used without asking.
`./setup_rover.sh --help` lists the options for an install without questions (`-y`).

More detail on each choice (gamepad mapping, `ROS_DOMAIN_ID`, Cyclone DDS and Zenoh, GPS,
RealSense, the 3D lidar) is in [docs/install_options.md](docs/install_options.md); the CAN setup is in
[docs/can.md](docs/can.md).

### Robot model

`Mini`, `Miti`, `Zero`, `Pro`, `Max`, `Mega`.

### MAX wheel size (MAX only)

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

### Controller: PS4 or PS5

Every `*_teleop.launch.py` in `roverrobotics_ros2` ships pointed at
`ps5_controller.launch.py`. The installer repoints them at whichever pad you
select, so a PS4 (DualShock 4) works without hand-editing a launch file. With `-y`
and no `-g`, the installer keeps the PS5.

### Components

One checklist. Each item sets up everything it needs, including its services
and watchdogs, and nothing it does not.

| Item | Default | What it sets up |
|---|---|---|
| **Start the driver at boot** | off | `roverrobotics.service`, which launches the driver at boot, restarts it if it exits, and stops it gracefully so it brakes the motors |
| **USB-CAN adapter** (CAN robots only) | on | `rovercan` udev rule, `can.service`, `can-watchdog` (restarts CAN if the link drops or the bus goes bus-off) and `can-selftest`; see [CAN interface naming](docs/can.md#can-interface-naming) |
| **BNO055 IMU** | off | the patched IMU driver and, together with **Start the driver at boot**, `rover-bno055.service`, which runs the IMU on its own so that losing it never stops the robot: it clears the serial port before each start, waits for an IMU that appears late at boot, and restarts it if it exits. Also `imu-watchdog`, which restarts the IMU if `/imu/data` stops and reports when only removing the sensor's power can help. The IMU stays off until you switch it on in `accessories.yaml` |
| **Intel RealSense** | off | the librealsense SDK and ROS wrapper; see [Intel RealSense](docs/install_options.md#intel-realsense-optional) |
| **Start the camera at boot** | off | `rover-realsense.service` with a boot delay and a USB reset, and `realsense-watchdog`, which restarts the camera if frames stop. Selects RealSense too |
| **RPLIDAR S2** | off | the lidar driver |
| **SICK multiScan 3D lidar** | off | SICK's driver `sick_scan_xd` (built from source) and `rover-lidar-network.service`, which gives the lidar's Ethernet port its own address at every boot, with no gateway, so WiFi keeps the internet route. Shows what it sets up, then asks which port (only when it cannot tell) and the last number of this computer's address on the lidar network (`192.168.0.___`). On Jazzy it switches the lidar on in `accessories.yaml` and suggests Zenoh. See [3D lidar](docs/install_options.md#sick-multiscan-3d-lidar) |
| **u-blox GPS** (Jazzy only) | off | the u-blox GPS driver and `rover-ublox.service`, with a data watchdog. The GPS stays off until you switch it on; see [GPS](docs/install_options.md#gps-jazzy-only) |
| **Udev rules** | on | stable `/dev` names for the ESCs, IMU, lidar and GPS |
| **ROS 2 middleware** | Cyclone DDS on a Jetson, Fast DDS elsewhere | `cyclone`, `fastdds` or `zenoh`. Cyclone is set up so the robot keeps working when it loses the network; see [Cyclone DDS](docs/install_options.md#cyclone-dds-and-losing-the-network). It is the default on a Jetson, where Fast DDS has been seen to stop delivering messages shortly after start. Zenoh is **experimental** and offered on Jazzy only; see [Zenoh](docs/install_options.md#zenoh-experimental) |

The installer also asks for a **ROS_DOMAIN_ID**; see [ROS domain](docs/install_options.md#ros-domain).

### The BNO055 IMU driver

The BNO055 driver comes from `ssharma0704/bno055` branch `fix-startup-race`:
upstream `flynneva/bno055` plus a retry of the serial connect and sensor setup,
submitted upstream as flynneva/bno055 pull request 85. Upstream can exit at boot
before the IMU's serial port appears. The branch also makes that retry reach its
later attempts, which an already-declared parameter and an exit inside the sensor
setup used to prevent, and makes the driver give up after a few seconds of failed
reads rather than stay running and publish nothing when the sensor goes away.

### Turning sensors on

Installing a sensor driver does not switch it on by itself: set `active: true`
for that sensor in `roverrobotics_driver/config/accessories.yaml`, since a sensor
is only started when its `active` flag is true. The IMU and the GPS each read that
same file from their own launch file, `imu.launch.py` and `gps.launch.py`, run by
their own service; the other sensors are started by `accessories.launch.py` with
the robot software.

### While it installs

After you select Install the installer asks for your sudo password once and
keeps it valid until it finishes, so it never stops halfway for a password.

Each long step shows one live line instead of scrolling output:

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
- The full output of every step is written to **`~/rover_setup.log`**.
- `[n/total]` counts the main steps, with the total time so far. The installer
  also prints an estimate of the whole install once you select Install.

Run without a terminal (for example `-y` with the output redirected to a file),
the installer prints a plain line when each step starts and ends instead of the
live line.

### Waiting for apt

Only one program can install packages at a time. Ubuntu's
automatic updates, and on JetPack 7 NVIDIA's own Docker setup after
`nvidia-jetpack`, can be installing at the same moment, and apt normally fails at
once with `Could not get lock`. For the length of the install the installer adds
`/etc/apt/apt.conf.d/90rover-installer-lock-wait`, so every apt command, including
the ones inside Intel's RealSense script, waits up to 10 minutes instead. The
file is removed when the installer exits, whether it finished, failed or was
cancelled.

</details>

## Verify the install

<details>
<summary>Show the checks for CAN, the driver, odometry, the controller, the camera and the services</summary>

```bash
source ~/rover_workspace/install/setup.bash
```

**CAN bus.** Expect `UP` and `ERROR-ACTIVE`, and traffic from the VESCs:

```bash
ip -details link show rovercan
candump rovercan
```

If the interface is up but `candump` shows nothing, run the [CAN self-test](#can-self-test)
rather than guessing.

**Driver.** Launch it by hand (use your robot's name):

```bash
ros2 launch roverrobotics_driver miti_teleop.launch.py
```

**Odometry.** Expect a steady rate:

```bash
ros2 topic hz /odometry/wheels
```

**Gamepad.** Expect axis values to change as you move the sticks:

```bash
ros2 topic echo /joy
```

**Camera** (if installed):

```bash
ros2 topic hz /camera/camera/color/image_raw
realsense-viewer          # Jetson source build only
```

**Services**:

```bash
systemctl status can.service roverrobotics.service rover-realsense.service
journalctl -u roverrobotics.service -f
```

### CAN self-test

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

## More documentation

<details>
<summary>Show the other guides in this repository</summary>

| Document | What is in it |
|---|---|
| [Install options](docs/install_options.md) | Gamepad mapping, `ROS_DOMAIN_ID`, Cyclone DDS and losing the network, Zenoh, GPS, RealSense, the SICK 3D lidar |
| [CAN](docs/can.md) | How the USB-CAN adapter is set up, its stable `rovercan` name, adapters that need a replug |
| [What gets installed](docs/what_gets_installed.md) | Every file and service the installer adds, and where it comes from |
| [Troubleshooting](docs/troubleshooting.md) | Common problems and fixes, known limitations |
| [Re-running, updating and uninstalling](docs/maintenance.md) | What a re-run changes, and how to remove everything |
| [CAN diagnostics](docs/CAN_Diagnostics.md) | Finding a CAN bus fault step by step |
| [Jetson CAN setup](docs/jetson_can_setup.md) ([quick start](docs/jetson_can_setup_quickstart.md)) | The CAN setup on a Jetson by hand |
| [Jetson kernel: JetPack 6](docs/kernel_customization_jetpack6.md), [JetPack 7](docs/kernel_customization_jetpack7.md) | Building a Jetson kernel with CAN and gamepad support |
| [Working on these scripts](docs/development.md) | How the repository is organised, and the tests CI runs |
| [Changelog](CHANGELOG.md) | What changed in each release, and commands that moved |

</details>

## Need help?

Check the [Rover Robotics documentation](https://roverrobotics.com) or open a
discussion on [GitHub](https://github.com/RoverRobotics).
