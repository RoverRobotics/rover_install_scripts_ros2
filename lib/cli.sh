# shellcheck shell=bash
# lib/cli.sh: Command-line options: help text and value checks.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

usage() {
    cat <<EOF_USAGE
Rover Robotics ROS 2 setup

Usage: ./setup_rover.sh [options]

With no options the script is fully interactive (whiptail menus when
available, plain prompts otherwise).

Options:
  -r, --robot TYPE     mini | miti | zero | pro | max | mega
  -w, --max-wheel IN   MAX wheel size in inches: 13 | 15
                       (MAX only; selects the config and URDF)
  -g, --gamepad PAD    ps4 | ps5. Which controller the teleop launch uses.
  -d, --distro NAME    ROS 2 distro (humble, jazzy). Default: the one installed,
                       or the one matching Ubuntu (22.04 humble, 24.04 jazzy)
      --install-ros    If that ROS 2 is missing, install it without asking
                       (runs tools/ros2_installation.sh)
      --with-service   Start the driver at boot (roverrobotics.service)
      --with-can       Set up the USB-CAN adapter: can.service, can-watchdog,
                       can-selftest (CAN robots; default yes)
      --no-can         Skip the CAN setup without being asked
      --with-imu       BNO055 IMU driver; with --with-service also flushes the
                       IMU serial port before each driver start
      --with-lidar     RPLIDAR S2 driver
      --with-3d-lidar  SICK multiScan 3D lidar: sick_scan_xd built from source
                       (branch develop), and rover-lidar-network.service, which
                       gives the lidar's Ethernet port its address at every boot.
                       No gateway or DNS on that port: WiFi keeps the internet
                       route. Suggests Zenoh on Jazzy (Cyclone on Humble)
      --lidar-port IF  The Ethernet port the 3D lidar is plugged into. Default:
                       the only free one, or the only one with a cable in
                       (never the port that carries the internet route)
      --lidar-ip IP    The 3D lidar's address (default 192.168.0.1)
      --lidar-pc-ip IP This computer's address on the lidar network
                       (default 192.168.0.101)
      --with-realsense Intel RealSense SDK and ROS wrapper
      --no-realsense   Skip RealSense without being asked
      --with-rs-service  Start the camera at boot: rover-realsense.service,
                       USB reset, boot delay and a frame watchdog
                       (implies --with-realsense)
      --rmw NAME       ROS 2 middleware: cyclone, fastdds or zenoh. Cyclone is the
                       default on a Jetson, where Fast DDS has been seen to stop
                       delivering messages shortly after start; Fast DDS is the
                       default elsewhere. Cyclone and Zenoh are set up so the robot
                       keeps working when it loses the network: traffic on the robot
                       goes over loopback, WiFi/Ethernet are optional
      --with-cyclone   Same as --rmw cyclone
      --no-cyclone     Same as --rmw fastdds (also --with-fastdds)
      --with-zenoh     Same as --rmw zenoh. EXPERIMENTAL and Jazzy only: it adds a
                       rover-zenohd.service that every ROS node needs for discovery,
                       and a Humble computer cannot exchange messages with it
      --domain-id N    ROS_DOMAIN_ID (0-101) for this computer: ~/.bashrc,
                       /etc/environment and every service. Default: keep the
                       one already in ~/.bashrc
      --with-gps       u-blox GPS (ZED-F9P) driver and rover-ublox.service with
                       a data watchdog (Jazzy only). Switched on or off with
                       'active' under ublox_gps_node in accessories.yaml
      --with-jetpack   Jetson + RealSense: install JetPack and CUDA first if
                       CUDA is missing, so the camera SDK builds with CUDA
      --no-jetpack     Never offer JetPack/CUDA
      --no-udev        Skip the udev rules (they are installed by default)
      --jp6            Force the JetPack 6 gamepad button/axis mapping
      --no-jp6         Force the stock gamepad button/axis mapping
  -y, --yes            Non-interactive. Accept defaults for anything not
                       given on the command line.
  -h, --help           Show this message

Examples:
  ./setup_rover.sh
  ./setup_rover.sh --robot miti --gamepad ps5 --with-service -y
  ./setup_rover.sh -r max -w 13 -g ps5 -d humble --with-imu -y
  ./setup_rover.sh -r miti -g ps5 --with-service --with-imu --with-rs-service --with-cyclone -y
  ./setup_rover.sh -r max -w 13 -g ps5 --with-service --with-gps --domain-id 29 -y
  ./setup_rover.sh -r miti -g ps5 --with-service --with-3d-lidar --lidar-port eth1 -y
EOF_USAGE
}

# One middleware per run. Two different middleware flags in one command line is a
# mistake, not a preference, and last-flag-wins would hide it.
set_rmw_arg() {
    case "$1" in
        cyclone|fastdds|zenoh) ;;
        *) print_red "--rmw must be cyclone, fastdds or zenoh (got '$1')"; exit 1 ;;
    esac
    if [ -n "$ARG_RMW" ] && [ "$ARG_RMW" != "$1" ]; then
        print_red "Two middleware options in one command line: '$ARG_RMW' and '$1'. Pick one."
        exit 1
    fi
    ARG_RMW="$1"
}

# An option that takes a value must have one: without it, `shift 2` fails and the loop never ends
need_value() {
    if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
        print_red "Option $1 needs a value (see --help)"
        exit 1
    fi
}
