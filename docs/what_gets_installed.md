# What gets installed

Every file and service `setup_rover.sh` puts on the system, and where each one comes from in this repository.

## What gets installed

| Path | Purpose | Installed by |
|---|---|---|
| `~/rover_workspace/` | ROS 2 workspace and source repos | `setup_rover.sh` |
| `~/rover_setup.log` | Full output of every install step | `setup_rover.sh` |
| `/etc/udev/rules.d/55-roverrobotics.rules` | Stable `/dev` names for ESCs, IMU, LIDAR, GPS, read/write for the `dialout` group only (the installer adds you to it); read access to a PS4/PS5 controller's raw reports, so the input manager can stop the robot when the controller link stalls | `setup_rover.sh` |
| `/etc/udev/rules.d/70-rover-gamepad.rules` | Rumble access for any other gamepad, through evdev force feedback. Separate from the 55- file because it matches `ID_INPUT_JOYSTICK`, which udev only sets at `60-input-id.rules` | `setup_rover.sh` |
| `/etc/udev/rules.d/99-can-usb.rules` | Renames the USB-CAN adapter to `rovercan` | both |
| `/etc/modules-load.d/gs_usb.conf` | Loads `gs_usb` at boot (Jetson only) | `setup_rover.sh` |
| `/usr/sbin/enablecan` | Brings the CAN link up; resets the adapter only if the link is down, bus-off or silent | both |
| `/etc/systemd/system/can.service` | Runs `enablecan` at boot | both |
| `/usr/sbin/can-watchdog` + `.service` + `.timer` | Restarts `can.service` if the link drops or goes bus-off | `setup_rover.sh` |
| `/usr/sbin/can-selftest` | Three-stage CAN check: adapter loopback, which VESCs are on the bus, and bitrate; writes a log to `/tmp` | `setup_rover.sh` |
| `/usr/local/sbin/reset_realsense_usb.sh` | Power-cycles the camera over USB before each start | `setup_rover.sh` (RealSense service) |
| `/etc/sudoers.d/rover-realsense` | NOPASSWD for that one reset script | `setup_rover.sh` (RealSense service) |
| `/etc/systemd/system/rover-realsense.service` | Starts the camera node at boot | `setup_rover.sh` (RealSense service) |
| `/usr/sbin/realsense-watchdog` + `.service` + `.timer`, `/usr/local/sbin/realsense-probe` | Restarts the camera if frames stop | `setup_rover.sh` (RealSense service) |
| `/usr/local/sbin/reset_bno055_usb.sh`, `/etc/sudoers.d/rover-bno055` | Flushes the IMU serial port before each IMU start, and power-cycles the bridge over USB when the port is missing entirely | `setup_rover.sh` (IMU) |
| `/etc/systemd/system/rover-bno055.service` | Runs the IMU when it is switched on, waits for one that appears late at boot and restarts it if it exits | `setup_rover.sh` (IMU) |
| `/usr/local/sbin/rover-imu-active` | The on/off check `rover-bno055` runs at each start | `setup_rover.sh` (IMU) |
| `/usr/sbin/imu-watchdog` + `.service` + `.timer`, `/usr/local/sbin/imu-probe` | Restarts the IMU if `/imu/data` stops, and reports when only removing the sensor's power can help | `setup_rover.sh` (IMU) |
| `/var/log/rover-imu-events.log` | One line per IMU escalation and recovery, kept so the record outlives a power cycle | `imu-watchdog` |
| `/etc/environment`, `~/.bashrc` | `RMW_IMPLEMENTATION`, `CYCLONEDDS_URI` | `setup_rover.sh` (Cyclone DDS) |
| `/etc/environment`, `~/.bashrc` | `RMW_IMPLEMENTATION`, `ZENOH_SESSION_CONFIG_URI`, `ZENOH_ROUTER_CONFIG_URI` | `setup_rover.sh` (Zenoh) |
| `/etc/zenoh/rover_router.json5`, `/etc/zenoh/rover_session.json5` | Router and node settings, loopback only (with the 3D lidar the router also listens on the robot's networks, port 7447) | `setup_rover.sh` (Zenoh) |
| `/etc/systemd/system/rover-zenohd.service`, `/usr/sbin/rover-zenohd` | The Zenoh router every ROS node discovers through | `setup_rover.sh` (Zenoh) |
| `/etc/cyclonedds/rover.xml` | Loopback for the robot's own traffic, network ports optional | `setup_rover.sh` (Cyclone DDS) |
| `/etc/sysctl.d/60-rover-ros.conf` | Larger limit for socket receive buffers, so camera images arrive | `setup_rover.sh` (Cyclone DDS) |
| `loginctl enable-linger` for your user | ROS keeps working when you log out | `setup_rover.sh` |
| `/etc/systemd/system/lo-multicast.service` | Multicast on loopback at boot | `setup_rover.sh` (Cyclone DDS) |
| `/etc/environment`, `~/.bashrc` | `ROS_DOMAIN_ID` | `setup_rover.sh` (ROS domain) |
| `/etc/systemd/system/rover-ublox.service` | Runs the GPS when it is switched on | `setup_rover.sh` (GPS) |
| `/usr/local/sbin/rover-gps-active` | The on/off check `rover-ublox` runs at each start | `setup_rover.sh` (GPS) |
| `/usr/local/sbin/reset_ublox_usb.sh`, `/etc/sudoers.d/rover-ublox` | Power-cycles the receiver over USB before each start | `setup_rover.sh` (GPS) |
| `/usr/sbin/gps-watchdog` + `.service` + `.timer`, `/usr/local/sbin/gps-probe` | Restarts the GPS if `/fix` stops | `setup_rover.sh` (GPS) |
| `/etc/udev/rules.d/56-rover-ublox.rules` | Starts the GPS when the receiver is plugged in | `setup_rover.sh` (GPS) |
| `~/rover_workspace/src/sick_scan_xd` | SICK's 3D lidar driver, built from source | `setup_rover.sh` (3D lidar) |
| `/etc/default/rover-lidar-network` | The lidar's port, its address and this computer's address on the lidar network | `setup_rover.sh` (3D lidar) |
| `/usr/sbin/rover-lidar-network`, `/etc/systemd/system/rover-lidar-network.service` | Gives the lidar's port its address at every boot, before the driver; no gateway or DNS on it | `setup_rover.sh` (3D lidar) |
| NetworkManager connection `rover-lidar` | The lidar port's saved settings, so it comes back when the cable is plugged in again | `rover-lidar-network` |
| `/usr/sbin/roverrobotics` | Sources ROS and the workspace, launches the driver | `setup_rover.sh` |
| `/etc/systemd/system/roverrobotics.service` | Starts the driver at boot | `setup_rover.sh` |

## Where the installed files come from

Every file `setup_rover.sh` writes onto the system (the services and timers, the watchdogs,
`enablecan`, `can-selftest`, the extra udev rules) is a normal file under `files/`, at the path
it is installed to: `files/etc/systemd/system/can.service` becomes
`/etc/systemd/system/can.service`. A word like `@WORKSPACE_DIR@` is replaced at install time with
the installer's value (here, the workspace path); everything else is copied as it is. To change
what gets installed, edit the file under `files/`.

The three main udev rules are in `udev/` and are copied as they are. To install them by hand,
from the repository folder:

```bash
sudo cp udev/55-roverrobotics.rules udev/70-rover-gamepad.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules && sudo udevadm trigger
```
