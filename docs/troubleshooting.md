# Troubleshooting

Common problems after an install and how to fix them. First run the checks in [Verify the install](../README.md#verify-the-install).

## Troubleshooting

For CAN faults specifically, [docs/CAN_Diagnostics.md](CAN_Diagnostics.md) is the
full procedure: what to check before touching the robot, the commands with the output a
healthy robot prints, how to tell a wrong bitrate from a dead bus, and which counters
and log lines are misleading.

| Symptom | Likely cause | What to do |
|---|---|---|
| `rovercan` does not exist | udev rename has not run since the adapter was plugged in | Unplug/replug the adapter, or reboot |
| `rovercan` does not exist, Jetson | `gs_usb` not built for the L4T kernel | Run `./jetson/setup_jetson_can.sh` |
| `rovercan` does not exist, x86 or Pi | Module missing from the kernel | `sudo apt-get install linux-modules-extra-$(uname -r)` |
| Interface is up but `candump` is silent | Adapter wedged, or rover unpowered | `sudo can-selftest` tells you which |
| Adapter works, then dies after every reboot | Some boards wedge on a warm reboot | See [USB-CAN adapters that need a replug](can.md#usb-can-adapters-that-need-a-replug) |
| Bus worked, then went silent mid-run | Adapter knocked loose, or a wiring or power glitch put the bus in bus-off | `can-watchdog.timer` re-runs `can.service` within 10 s, including after a bus-off, which the USB-CAN adapter cannot recover from by itself; see `journalctl -u can-watchdog` |
| `Did not receive any data from the robot` | Same as above | Same as above |
| `RTNETLINK answers: Operation not supported` | CAN-FD options on a classic-CAN adapter | Expected; `enablecan` falls back automatically |
| Sticks and triggers swapped | Wrong gamepad map for this kernel | Re-run with `--jp6` or `--no-jp6` |
| Controller does nothing | Teleop launch pointed at the other pad | Re-run with `-g ps4` or `-g ps5` |
| Odometry distance is consistently off | Wrong MAX wheel size | Re-run with `-w 13` or `-w 15` |
| Driver dies at boot, works by hand | Driver started before the CAN bus | `journalctl -u roverrobotics.service`; the unit is ordered `After=can.service` and retries every 5 s |
| Wheels keep turning for about a second after the service stops | Unit installed by an older `setup_rover.sh`, without the graceful-stop settings | Re-run `./setup_rover.sh --with-service`; the unit now sets `KillMode=mixed`, `KillSignal=SIGINT`, `TimeoutStopSec=15`, so the driver can brake the motors as it exits |
| Wheels coast for about a second after the driver crashes | A hard crash or `kill -9` cannot send the brake; the VESCs hold the last command until their own timeout, then release | In VESC Tool, set a *Timeout Brake Current* on each VESC so it brakes instead of coasting when commands stop |
| `UnicodeDecodeError` from colcon or rosdep | Non-UTF-8 locale | Re-run `./tools/ros2_installation.sh`, which configures the locale |
| `Permission denied` opening `/dev/rover-pro`, `/dev/rover-control`, `/dev/bno055` or another robot port from a terminal | The ports belong to the `dialout` group, and your login session started before the installer added you to it | Log out and in again (or reboot). Check with `id -nG`; if `dialout` is missing: `sudo usermod -aG dialout $USER` |
| `apt update` signature error | Stale ROS keyring | `./tools/ros2_installation.sh --refresh-keys` |
| A step shows `FAILED` | See the lines printed under it | The whole output of that step is in `~/rover_setup.log` |
| A step sits at 99%, `taking longer than usual` | Slow download or a slower computer, not a hang while the spinner turns | Wait; check `tail -f ~/rover_setup.log` in a second terminal to watch it |
| udev `/dev` symlinks missing | `setserial` not installed | Re-run `./setup_rover.sh`; it is in the package list |
| Camera node starts then dies repeatedly | D435i USB enumeration failure | `rover-realsense.service` power-cycles it each start; check `journalctl -u rover-realsense` |
| `librealsense2` has no install candidate | Intel publishes no build for this Ubuntu release | Build from source, or use a release Intel supports |
| Sensor installed but no topics | `active: false` in `accessories.yaml` | Set `active: true` for that sensor and rebuild |
| Controller and robot stop when the robot leaves the WiFi, recover when it is back | ROS traffic tied to the WiFi address (`ddsi_udp_conn_write ... failed` in the log) | Re-run with `--rmw cyclone`; see [Cyclone DDS](install_options.md#cyclone-dds-and-losing-the-network) |
| On Zenoh: every node starts but no node sees another | the router is not running | `systemctl status rover-zenohd`, then `ros2 daemon stop` and try again |
| On Zenoh: topics are listed but no messages arrive | one computer is on Humble and the other on Jazzy | not fixable in configuration - put both on the same ROS 2 version, or use Cyclone |
| A laptop cannot see the robot's topics | Different `ROS_DOMAIN_ID` or DDS on the laptop, or the robot software started with no network | Use the robot's domain and the same DDS; restart `roverrobotics` after the network is up |
| `rover-ublox` shows "skipped" | GPS switched off | Expected; set `active: true` under `ublox_gps_node` to switch it on |
| `rover-ublox: /dev/ublox-gps not found` | Receiver unplugged or not a `1546:01a9` u-blox | Plug it in; it starts by itself. For another receiver, add its ID to the udev rules |

After changing a config or updating the driver, restart the service instead of
rebooting:

```bash
sudo systemctl restart roverrobotics.service
```

## Known limitations

- The `_neo` URDF variants (`max_130_neo`, `max_150_neo`, `miti_neo`) are a different chassis, not a different wheel size. The installer does not select them; set them by hand in the launch file if you have that chassis.
- MAX 6.5 inch and 10 inch are no longer supported (not selectable, and no configs upstream).
- `device_port`, the MAX wheel size and the controller choice are edits to your local clone of `roverrobotics_ros2`. A `git pull` reverts them.
