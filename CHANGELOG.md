# Changelog

Notable changes to the Rover Robotics ROS 2 install scripts. Dates are when the change reached
`main`. Versions follow [Semantic Versioning](https://semver.org): a new major version means a
command or option you use may have changed.

## [1.0.1] - 2026-12-02

### Fixed
- The RealSense build failed in a Docker image build on a Jetson without swap: Intel's script
  tries to turn on a swap file, which a container cannot do. The installer now drops that step
  when it runs in a container. A `docker build` step has no container marker, so an image build
  sets `ROVER_IN_CONTAINER=1`.
- A failed RealSense SDK build was reported as success (exit 0, no camera support). It is now
  listed as an install error and the installer exits non-zero.
- In a container, the installer no longer reports a missing `gs_usb` module or `rovercan`
  interface, or recommends a reboot: those belong to the host.
- ShellCheck 0.11 (SC2329) in `can-selftest`, and `tools/uninstall.sh` no longer prints a udev
  reload error where udev is not running.

## [1.0.0] - 2026-12-01

The first tagged release. It collects everything since ROS 2 Jazzy support arrived (#11): the
installer now sets up the whole robot (driver, CAN, camera, IMU, GPS, middleware and their
services), is tested on every change, and the repository is reorganised so only the installer
is at the top level.

### Moved: update your commands

Helper scripts moved into folders. The old commands now fail with "No such file"; there are no
wrappers at the old paths.

| Old command | New command |
|---|---|
| `./ros2_installation.sh` | `./tools/ros2_installation.sh` |
| `./uninstall_rover_script.sh` | `./tools/uninstall.sh` |
| `./setup_jetson_can.sh` | `./jetson/setup_jetson_can.sh` |
| `./setup_jetson_gamepad.sh` | `./jetson/setup_jetson_gamepad.sh` |

`./setup_rover.sh` is unchanged, as are its options. `udev/readme.txt` was removed; the command to
install the udev rules by hand is in [What gets installed](docs/what_gets_installed.md).

### Added

- **One installer for every robot** (Pro, Zero, Mini 2WD, Mini, Miti, Miti 65, Mega, MAX with 13 or
  15 inch wheels), with a menu, or unattended with options (`-r`, `-g`, `-w`, `-y`, ...). Long steps
  show one progress line and write their output to `~/rover_setup.log`; sudo is asked for once.
- **CAN on a Jetson:** `jetson/setup_jetson_can.sh` builds the `gs_usb` module without reflashing the
  kernel. The installer adds the `rovercan` udev name, `enablecan` and `can.service`,
  `can-watchdog` (restarts CAN when the link drops or goes bus-off, checks every 10 s) and
  `can-selftest` (adapter loopback, which motor controllers answer, bitrate, and a log to send).
- **Gamepad on a Jetson:** `jetson/setup_jetson_gamepad.sh` builds the PS4/PS5 controller modules.
  The PS5 mapping is the default; `-g ps4` switches.
- **Middleware choice:** Fast DDS, Cyclone DDS or Zenoh (`--rmw`). Cyclone is set up so the robot
  keeps working when it loses the network. Zenoh is Jazzy only and experimental.
- **`ROS_DOMAIN_ID` option**, written for your shell and for every robot service.
- **u-blox GPS** (Jazzy): `rover-ublox.service`, starts when the receiver is plugged in, a USB reset
  before each start and a watchdog on `/fix`. Off until you switch it on.
- **IMU as its own service** (`--with-imu` with `--with-service` gives `rover-bno055.service`) with a watchdog, so a
  lost sensor no longer stops the rest of the robot software.
- **RealSense camera:** the SDK and ROS wrapper, built in parallel on a Jetson (prebuilt packages on
  x86), with a USB reset before each start.
- **Uninstall:** `tools/uninstall.sh` removes everything the installer set up; `--workspace`,
  `--realsense`, `--ros`, `--jetpack`, `--docker` or `--all` remove more.
- **Docs:** [CAN diagnostics](docs/CAN_Diagnostics.md), Jetson kernel guides for JetPack 6 and 7
  (markdown, replacing the PDFs), and the README split into the guides under `docs/`.
- **License:** Apache 2.0 (`LICENSE`, `NOTICE`).
- **Testing:** every pull request runs ShellCheck on all scripts, then installs a Rover Pro in
  clean ROS 2 Humble and Jazzy containers and re-runs the installer for every other robot
  (`tests/install_test.sh`, 102 checks). See [Working on these scripts](docs/development.md).

### Changed

- The driver service stops with SIGINT, so the driver brakes the motors on the way out.
- `apt-utils` is installed first, and apt waits up to 10 minutes for another apt to finish.
- rosdep installs what the workspace packages declare before the build.
- Re-running with another gamepad, CAN port or MAX wheel size rebuilds the workspace so the change
  takes effect; a re-run that changes nothing does not rebuild.
- Re-running with another `--rmw` or `ROS_DOMAIN_ID` updates the services already installed.
- A failed build or failed packages end with a summary and a non-zero exit code.
- The installer is split into `lib/` and the files it installs are kept under `files/`, so each
  part can be read and changed on its own (no change to what gets installed).

### Fixed

- `--no-cyclone` and switching middleware on a re-run now take effect.
- An option given without its value (`-r`, `-g`, ...) exits with a message instead of looping.
- RealSense on a Jetson: the camera's message package is installed, so other ROS tools can read
  its services and actions.
- The Jetson kernel guides name the real fix for a broken kernel build symlink.
- `setup_jetson_gamepad.sh --keep` works.

### Security

- The robot's serial ports (motor controllers, IMU, lidar, GPS) are read/write for the `dialout`
  group only, instead of for every user; the installer adds you to `dialout`. The STMicro rule
  matches only the motor controller (`0483:5740`) instead of every STMicro serial device.

## Before 1.0.0

Untagged history on `main`, up to ROS 2 Jazzy support (#11, November 2025): the first install
scripts for Humble, the MAX, Mini 2WD and Mega setups, the u-blox GPS udev rule and the Jetson
kernel instructions for CAN.

[1.0.1]: https://github.com/RoverRobotics/rover_install_scripts_ros2/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/RoverRobotics/rover_install_scripts_ros2/compare/0044925...v1.0.0
