# Changelog

Notable changes to the Rover Robotics ROS 2 install scripts. Dates are when the change reached
`main`. Versions follow [Semantic Versioning](https://semver.org): a new major version means a
command or option you use may have changed.

## [Unreleased]

### Added
- SICK multiScan 3D lidar (`--with-3d-lidar`, or the new checklist item): SICK's
  `sick_scan_xd` built from source (branch `develop`, Humble and Jazzy) and
  `rover-lidar-network.service`, which gives the lidar's Ethernet port its address at every
  boot, before the driver, with no gateway or DNS so WiFi keeps the internet route. The port
  is found or asked (never the one with the default route); `--lidar-port`, `--lidar-ip`
  and `--lidar-pc-ip` set it without questions. It warns when another port is on the
  lidar's network. On Jazzy the lidar is switched on in `accessories.yaml`.
- With the 3D lidar, Zenoh is suggested on Jazzy (Cyclone DDS on Humble), and the Zenoh
  router also listens on the robot's networks so a laptop on WiFi sees the topics.

### Changed
- The Cyclone DDS interface list leaves out the 3D lidar's port.
- A Zenoh router whose settings changed is restarted, so it uses them.

## [1.0.2] - 2026-12-08

### Fixed
- `jetson/setup_jetson_can.sh` wrote its own, older `enablecan` and `can.service` over the
  ones `setup_rover.sh` installs. It now installs the same files from the same templates
  (`files/`, with the CAN settings in `lib/can.sh`), including `can-watchdog` and
  `can-selftest`, and leaves them alone when they are already installed that way.
  The two Jetson CAN guides in `docs/` now use it instead of older copies of those files.
- `jetson/setup_jetson_can.sh` stopped with "Kernel headers not found" on a Jetson whose kernel
  already has `gs_usb` (a custom kernel), where nothing has to be built.
- `tools/ros2_installation.sh` wrote `/etc/apt/sources.list.d/ros2.list` even where the
  official `ros2-apt-source` package (the ROS 2 docs' method, and in the `ros:*` Docker images)
  already set up the ROS apt source, and every `apt-get update` then failed with
  "Conflicting values set for option Signed-By". It now installs `ros2-apt-source` and writes
  `ros2.list` only when GitHub cannot be reached and no other ROS source exists. A `ros2.list`
  left by an earlier version next to another ROS source is removed. `--refresh-keys` updates
  `ros2-apt-source`; `tools/uninstall.sh --ros` removes it.
- `tools/uninstall.sh` purged the leftover configuration of every removed package on the
  computer. It now purges only that of the packages the chosen options remove (ROS 2,
  librealsense, JetPack and CUDA, Docker).

- With Cyclone DDS (the default on a Jetson), programs reading raw camera images got few or none of
  them: Ubuntu's socket receive buffer is too small for an image. The installer now raises the limit.
- With Fast DDS (the default on everything but a Jetson), the robot's ROS programs stopped hearing each
  other when the last user logged out, for example by closing SSH. The installer now turns on lingering,
  for every middleware.
- With Cyclone DDS, a computer with four or more connected network ports could not start any ROS node.
- A switched-on IMU that was not connected kept the driver running for up to 15 s after a stop or shutdown.
- Re-running the installer started services that had been switched off, also next to the Docker robot.
- With Zenoh, the watchdogs could restart a healthy camera, IMU or GPS.
- Re-running the installer for another robot left the boot service starting the old one.
- The camera, IMU and GPS watchdogs could restart a sensor that had only just been restarted.
  Every run now updates the watchdogs that are already installed.
- With Fast DDS, the camera, IMU and GPS watchdogs could not see the sensor's messages and kept
  restarting a healthy sensor. They now check as the robot's user.
- Updating an older driver clone could drop all local edits, tuned gains included. Only files that
  clash with the update now take its version, and the installer names them.
- A `-y` re-run no longer resets the controller, the middleware or a quoted `ROS_DOMAIN_ID`,
  and remembers the gamepad map you chose. On a Jetson set up with Fast DDS by an earlier version,
  give `--rmw fastdds` once; without it the first run moves to Cyclone DDS. Edited controller configs are kept on a Jetson; if such a
  file still has the other map, the installer reports an error, because the emergency stop can then be
  on another button.
- `enablecan` left an adapter in listen-only or loopback mode, where the robot cannot transmit, and
  `can-watchdog` missed a bus-off on adapters that report bus errors.
- A failed download, middleware, GPS or udev step is now listed as an error instead of ending in
  "Installation process completed", and a failed workspace build is retried on the next run.
- `--with-imu` on a robot that already starts at boot now adds the IMU service; `--with-gps` works
  again on a re-run; the package lists are updated first; the installer works where `USER` is unset.
- An older librealsense on a Jetson is rebuilt, since the ROS wrapper needs the pinned release. On
  x86 the camera's udev rules are installed.
- `jetson/setup_jetson_can.sh` and `setup_jetson_gamepad.sh` reused an empty or outdated driver source.
- `tools/ros2_installation.sh` stops on an invalid `-p`, and `-y` also applies to apt's questions.
- `tools/uninstall.sh` removed packages after a "no", and `--realsense` left a workspace that could
  not build. Installing again after an uninstall sets up new terminals again.
- The scripts asked for a password, or stopped without a terminal, where sudo needs none. Without
  input to read, the menus no longer repeat forever.
- A last line without a newline in `~/.bashrc` or `/etc/environment` was joined to the installer's line.

### Removed
- The Mini 2WD and the Miti 65: `-r mini_2wd` and `-r miti_65` are refused, and the menu no longer
  offers them. A boot service set up for one of them by an older version is still switched over when
  you re-run the installer for another robot.
- The udev rule that named the Mini 2WD's motor controller (`0483:5740`) `/dev/rover-control`.

### Changed
- The RealSense source builds use fixed releases instead of moving branches: librealsense
  `v2.59.2` (Intel's `libuvc_installation.sh` and the source it builds, which was always
  `master`) and realsense-ros `4.59.2`. Both are set at the top of `setup_rover.sh`
  (`LIBREALSENSE_VERSION`, `REALSENSE_ROS_VERSION`).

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
