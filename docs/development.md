# Working on these scripts

For people changing the installer.

## How the repository is organised

| Path | What is in it |
|---|---|
| `setup_rover.sh` | The installer you run: reads the options, asks the questions, then runs each step in order |
| `lib/` | The steps, one file per topic: `common.sh` (output, prompts, progress, apt and sudo helpers), `cli.sh` (options and `--help`), `questions.sh` (robot, wheels, gamepad, components, summary), `workspace.sh` (packages, rosdep, per-robot patches), `middleware.sh` (Fast DDS, Cyclone, Zenoh, `ROS_DOMAIN_ID`), `services.sh`, `can.sh`, `imu.sh`, `gps.sh`, `realsense.sh` |
| `files/` | Every file the installer writes onto the system, at its install path (see [Where the installed files come from](what_gets_installed.md#where-the-installed-files-come-from)) |
| `udev/` | The udev rules |
| `ros2_installation.sh`, `uninstall_rover_script.sh` | Install ROS 2; remove what `setup_rover.sh` set up |
| `jetson/` | Jetson only: `setup_jetson_can.sh` and `setup_jetson_gamepad.sh` build the CAN and gamepad kernel modules (the old `./setup_jetson_*.sh` commands still work) |
| `docs/` | Every guide beyond the README's install steps (listed under [More documentation](../README.md#more-documentation)) |
| `tests/` | The install test CI runs (see [Testing changes](#testing-changes)) |

To change one part of the install, edit its file in `lib/`; `setup_rover.sh` only decides the order.

## Testing changes

Every pull request runs ShellCheck on the scripts, then installs a Rover Pro unattended in
clean ROS 2 Humble and Jazzy containers and checks the result (`tests/install_test.sh`): the
build, the udev rules and `dialout`, the launch files, a re-run with another gamepad, and a
re-run that changes nothing. It then re-runs the installer for every other robot (Zero, Mini
2WD, Mini, Miti, Miti 65, Mega, and the MAX with 13 and 15 inch wheels) and checks that each
robot's launch files load and point at a config and a URDF that exist and build. To run the same test on your computer (needs Docker):

```bash
docker run --rm -v "$PWD":/src:ro ros:jazzy-ros-base bash /src/tests/install_test.sh
```

CAN, the RealSense camera, the services and the gamepad itself need real hardware, so test
changes to those on a robot.
