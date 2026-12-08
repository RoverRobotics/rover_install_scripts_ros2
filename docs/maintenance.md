# Re-running, updating and uninstalling

## Re-running and updating

All scripts are safe to re-run. `setup_rover.sh` updates an existing clone in
place with `git pull --ff-only` rather than failing, and re-applies the CAN
name, wheel size, controller and gamepad map every time, so re-running after a
`git pull` is the supported way to restore them.

Anything patched into the source tree is applied **before** `colcon build`, and a
re-run rebuilds the workspace whenever it changed one of those files (for example
`-g ps4` on a robot set up for a PS5). Before building, `rosdep` installs whatever
the workspace packages declare (not the simulation package, not test-only
dependencies).

A re-run also brings the services that are already installed (driver, IMU, camera,
GPS) in line with the middleware (`--rmw`) and `ROS_DOMAIN_ID` chosen this time, and
restarts them, so the robot and your terminals keep seeing each other. Leaving
`ROS_DOMAIN_ID` empty when asked removes it (ROS default 0).

If you edit a launch file or config by hand afterwards, rebuild:

```bash
cd ~/rover_workspace && colcon build
```

## Uninstall

```bash
./tools/uninstall.sh
```

With no options it removes everything `setup_rover.sh` set up on the system:
every service and watchdog (driver, CAN, camera, GPS, Zenoh router), the helper scripts, the
sudoers entries, the udev rules, the `gs_usb` module config, the Cyclone DDS or Zenoh
setting and its config files, the `ROS_DOMAIN_ID` lines, the version hold on the GPS
driver, the install log and the workspace line in `~/.bashrc`. It keeps your
workspace, ROS 2 and the NVIDIA software.

To remove more, add any of these. Each one asks before it removes anything,
unless you add `-y`:

| Option | Also removes |
|---|---|
| `--workspace` | `~/rover_workspace` (source, build and install) |
| `--realsense` | the librealsense SDK: on a Jetson the files built into `/usr/local`, its udev rules and build files; on x86 the prebuilt packages and Intel's apt source |
| `--ros` | ROS 2: every `ros-<distro>-*` package, colcon and rosdep, the ROS apt source and keyring, and the ROS lines in `~/.bashrc` |
| `--jetpack` | NVIDIA JetPack and CUDA (`nvidia-jetpack` and everything it brought in) and the CUDA lines in `~/.bashrc`. The L4T packages the Jetson boots from are never removed |
| `--docker` | Docker, which JetPack 7 installs, and its apt source |
| `--all` | all of the above: the computer as it was before `tools/ros2_installation.sh` and `setup_rover.sh` |

```bash
./tools/uninstall.sh --workspace --realsense   # start the rover setup over, keep ROS and CUDA
./tools/uninstall.sh --all                       # back to a bare computer
```

Reboot afterwards. Packages the installer added that other software may also use,
such as build tools and system libraries, are left in place; only packages that
nothing needs any more are removed (`apt-get autoremove`). When it removes
packages it also clears the leftover configuration of those packages (packages
removed earlier by something else keep theirs) and the apt download cache, which
holds several GB after JetPack and ROS.
