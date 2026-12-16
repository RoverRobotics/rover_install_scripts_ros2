#!/bin/bash
#########################################################################
# Script Name	: Rover ROS2 Install Script                             #
# Description	: Sets up ROS2 software for Rover Robots                #
# Author       	: Shashank Sharma                                       #
# Email         : shashank@roverrobotics.com                            #
#########################################################################

#########################################################################
#                          VARIABLES FOR SETUP                          #
#                     EDIT TO CHANGE REPO/ROS DISTRO                    #
#########################################################################

# ROS_DISTRO will be set dynamically based on Ubuntu version
# You can still override it manually later if needed.
ROVER_REPO=https://github.com/RoverRobotics/roverrobotics_ros2.git
IMU_REPO=https://github.com/ssharma0704/bno055.git
IMU_BRANCH=fix-startup-race   # flynneva/bno055 + startup retry; upstream PR flynneva/bno055#85
RPLIDAR_REPO=https://github.com/Slamtec/rplidar_ros.git
# SICK multiScan 3D lidar driver, built from source as on the RVC robots (built with -DROS_VERSION=2)
SICK_REPO=https://github.com/SICKAG/sick_scan_xd.git
SICK_BRANCH=develop

# Pinned RealSense versions: a moving branch (master, ros2-master) changes under a robot
# between two installs. Raise both together: realsense-ros 4.X.Y needs librealsense 2.X.
# The SDK is built from this tag on a Jetson (Intel's libuvc_installation.sh and the source it
# downloads); x86 uses the packages from apt. realsense-ros is built from its tag only where
# apt has no realsense2-camera (a Jetson).
LIBREALSENSE_REPO=https://github.com/realsenseai/librealsense
LIBREALSENSE_VERSION=v2.59.2     # commit e535e2445cfd00c31f67761ec13e0f99cb31c2dc
REALSENSE_ROS_REPO=https://github.com/realsenseai/realsense-ros.git
REALSENSE_ROS_VERSION=4.59.2     # commit 960306819f45006ca3f903aa046bed32c509679a

WORKSPACE_NAME=rover_workspace
WORKSPACE_DIR="$HOME/$WORKSPACE_NAME"
ROVER_ROS2_DIR="$WORKSPACE_DIR/src/roverrobotics_ros2"

# Script location, not $PWD, so udev/ and docs/ resolve from any directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASEDIR="$SCRIPT_DIR"

# The installer's steps live in lib/, one file per topic. Sourcing only defines functions (and
# lib/can.sh's CAN settings); nothing runs until the code below calls them.
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib/common.sh
source "$BASEDIR/lib/common.sh"
# shellcheck source=lib/cli.sh
source "$BASEDIR/lib/cli.sh"
# shellcheck source=lib/questions.sh
source "$BASEDIR/lib/questions.sh"
# shellcheck source=lib/workspace.sh
source "$BASEDIR/lib/workspace.sh"
# shellcheck source=lib/middleware.sh
source "$BASEDIR/lib/middleware.sh"
# shellcheck source=lib/services.sh
source "$BASEDIR/lib/services.sh"
# shellcheck source=lib/can.sh
source "$BASEDIR/lib/can.sh"
# shellcheck source=lib/imu.sh
source "$BASEDIR/lib/imu.sh"
# shellcheck source=lib/gps.sh
source "$BASEDIR/lib/gps.sh"
# shellcheck source=lib/realsense.sh
source "$BASEDIR/lib/realsense.sh"
# shellcheck source=lib/lidar3d.sh
source "$BASEDIR/lib/lidar3d.sh"

# The CAN settings (CAN_IFACE rovercan, adapter VID:PID, bitrates) are at the top of lib/can.sh,
# shared with jetson/setup_jetson_can.sh.

#########################################################################
#                          HELPER FUNCTIONS                             #
#########################################################################

# unset in a 'docker build' step; the services and sudoers entries are written for this user
export USER="${USER:-$(id -un)}"

INSTALL_LOG="$HOME/rover_setup.log"
APT_LOCK_CONF=/etc/apt/apt.conf.d/90rover-installer-lock-wait

#########################################################################
#                          USAGE / ARGUMENTS                            #
#########################################################################

ARG_ROBOT=""
ARG_DISTRO=""
ARG_IMU=""
ARG_LIDAR=""
ARG_LIDAR3D=""
ARG_LIDAR_PORT=""
ARG_LIDAR_IP=""
ARG_LIDAR_PC_IP=""
ARG_UDEV=""
ARG_SERVICE=""
ARG_JP6=""
ARG_MAXWHEEL=""
ARG_GAMEPAD=""
ARG_REALSENSE=""
ARG_RS_SERVICE=""
ARG_CAN=""
ARG_RMW=""
ARG_INSTALL_ROS=""
ARG_JETPACK=""
ARG_GPS=""
ARG_DOMAIN=""
ASSUME_YES=false
INSTALL_ERRORS=""

while [ $# -gt 0 ]; do
    case "$1" in
        -r|--robot)    need_value "$@"; ARG_ROBOT="$2"; shift 2 ;;
        -w|--max-wheel) need_value "$@"; ARG_MAXWHEEL="$2"; shift 2 ;;
        -g|--gamepad)  need_value "$@"; ARG_GAMEPAD="$2"; shift 2 ;;
        -d|--distro)   need_value "$@"; ARG_DISTRO="$2"; shift 2 ;;
        --with-imu)    ARG_IMU=true; shift ;;
        --with-lidar)  ARG_LIDAR=true; shift ;;
        --with-3d-lidar) ARG_LIDAR3D=true; shift ;;
        --lidar-port)  need_value "$@"; ARG_LIDAR3D=true; ARG_LIDAR_PORT="$2"; shift 2 ;;
        --lidar-ip)    need_value "$@"; ARG_LIDAR3D=true; ARG_LIDAR_IP="$2"; shift 2 ;;
        --lidar-pc-ip) need_value "$@"; ARG_LIDAR3D=true; ARG_LIDAR_PC_IP="$2"; shift 2 ;;
        --with-realsense) ARG_REALSENSE=true; shift ;;
        --no-realsense)   ARG_REALSENSE=false; shift ;;
        --with-rs-service) ARG_REALSENSE=true; ARG_RS_SERVICE=true; shift ;;
        --with-service) ARG_SERVICE=true; shift ;;
        --with-can)    ARG_CAN=true; shift ;;
        --no-can)      ARG_CAN=false; shift ;;
        --with-cyclone) set_rmw_arg cyclone; shift ;;
        --install-ros) ARG_INSTALL_ROS=true; shift ;;
        --with-jetpack) ARG_JETPACK=true; shift ;;
        --no-jetpack)  ARG_JETPACK=false; shift ;;
        --no-cyclone)  set_rmw_arg fastdds; shift ;;
        --with-fastdds) set_rmw_arg fastdds; shift ;;
        --with-zenoh)  set_rmw_arg zenoh; shift ;;
        --rmw)         need_value "$@"; set_rmw_arg "$2"; shift 2 ;;
        --with-gps)    ARG_GPS=true; shift ;;
        --domain-id)   need_value "$@"; ARG_DOMAIN="$2"; shift 2 ;;
        --no-udev)     ARG_UDEV=false; shift ;;
        --jp6)         ARG_JP6=true; shift ;;
        --no-jp6)      ARG_JP6=false; shift ;;
        -y|--yes)      ASSUME_YES=true; shift ;;
        -h|--help)     usage; exit 0 ;;
        *) print_red "Unknown option: $1"; echo ""; usage; exit 1 ;;
    esac
done

if [ -n "$ARG_DOMAIN" ] && ! valid_domain_id "$ARG_DOMAIN"; then
    print_red "--domain-id must be a number from 0 to 101 (got '$ARG_DOMAIN')"
    exit 1
fi
for ip_arg in "--lidar-ip:$ARG_LIDAR_IP" "--lidar-pc-ip:$ARG_LIDAR_PC_IP"; do
    if [ -n "${ip_arg#*:}" ] && ! valid_ipv4 "${ip_arg#*:}"; then
        print_red "${ip_arg%%:*} must be an IPv4 address like 192.168.0.101 (got '${ip_arg#*:}')"
        exit 1
    fi
done

#########################################################################
#                    DETECT UBUNTU & SUGGEST ROS2 DISTRO                #
#########################################################################
if [ -f /etc/os-release ]; then
    # shellcheck source=/dev/null
    . /etc/os-release
    UBUNTU_VERSION="$VERSION_ID"
else
    UBUNTU_VERSION=""
fi

# ROS 2 distro that matches this Ubuntu release; the driver branch has the same name
case "$UBUNTU_VERSION" in
    22.04) SUGGESTED_ROS_DISTRO="humble" ;;
    24.04) SUGGESTED_ROS_DISTRO="jazzy" ;;
    *)     SUGGESTED_ROS_DISTRO="" ;;
esac

INSTALLED_DISTROS=""
for d in humble jazzy; do
    [ -d "/opt/ros/$d" ] && INSTALLED_DISTROS="${INSTALLED_DISTROS:+$INSTALLED_DISTROS }$d"
done
echo "Detected Ubuntu ${UBUNTU_VERSION:-unknown}; ROS 2 installed: ${INSTALLED_DISTROS:-none}"

if command -v whiptail >/dev/null 2>&1 && [ "$ASSUME_YES" != true ]; then
    EARLY_WT=true
else
    EARLY_WT=false
fi
EARLY_BACK="Rover Robotics ROS 2 setup  |  Ubuntu ${UBUNTU_VERSION:-unknown}"

if [ -n "$ARG_DISTRO" ]; then
    ROS_DISTRO="$ARG_DISTRO"
    case "$ROS_DISTRO" in
        humble|jazzy) ;;
        *) print_red "Unsupported ROS 2 distro '$ROS_DISTRO' (use humble or jazzy)"; exit 1 ;;
    esac
    [ -d "/opt/ros/$ROS_DISTRO" ] || offer_ros_install "$ROS_DISTRO"
elif [ -z "$INSTALLED_DISTROS" ]; then
    if [ -z "$SUGGESTED_ROS_DISTRO" ]; then
        print_red "Ubuntu ${UBUNTU_VERSION:-unknown} is not supported."
        echo "Use Ubuntu 22.04 (ROS 2 Humble) or Ubuntu 24.04 (ROS 2 Jazzy)."
        exit 1
    fi
    ROS_DISTRO="$SUGGESTED_ROS_DISTRO"
    offer_ros_install "$ROS_DISTRO"
elif [ "$(wc -w <<< "$INSTALLED_DISTROS")" -eq 1 ]; then
    ROS_DISTRO="$INSTALLED_DISTROS"
elif [[ " $INSTALLED_DISTROS " == *" $SUGGESTED_ROS_DISTRO "* ]]; then
    ROS_DISTRO="$SUGGESTED_ROS_DISTRO"
elif [ "$EARLY_WT" = true ]; then
    ROS_DISTRO=$(whiptail --backtitle "$EARLY_BACK" --title "ROS 2" --menu \
        "More than one ROS 2 is installed. Which should the rover use?" 14 64 2 \
        humble "ROS 2 Humble (Ubuntu 22.04)" jazzy "ROS 2 Jazzy (Ubuntu 24.04)" \
        3>&1 1>&2 2>&3) || { echo "Cancelled. Nothing was changed."; exit 0; }
else
    read -r -p "More than one ROS 2 is installed ($INSTALLED_DISTROS). Which should the rover use? " ROS_DISTRO
    case "$ROS_DISTRO" in humble|jazzy) ;; *) print_red "Unknown distro '$ROS_DISTRO'"; exit 1 ;; esac
fi

if [ -n "$SUGGESTED_ROS_DISTRO" ] && [ "$ROS_DISTRO" != "$SUGGESTED_ROS_DISTRO" ]; then
    print_yellow "Note: ROS 2 $ROS_DISTRO is not the usual release for Ubuntu $UBUNTU_VERSION ($SUGGESTED_ROS_DISTRO)."
fi
echo "Using ROS 2 $ROS_DISTRO; the driver uses its '$ROS_DISTRO' branch."
echo ""

#########################################################################
#                DETECT PLATFORM (JETSON / L4T / JETPACK 6)             #
#########################################################################
# Everything below works on Intel/AMD x86, Raspberry Pi and Jetson alike;
# these two flags only select the parts that genuinely differ.
#   IS_TEGRA -> gs_usb must be built (L4T ships none; mainline kernels do),
#               and librealsense must be built from source (no arm64 debs)
#   IS_JP6   -> use the _jp6 gamepad map (JP6 joydev order differs)
# In a container the host owns the kernel modules, udev, swap and the CAN interface, so
# the steps and checks for those are skipped there. A 'docker build' step has none of the
# usual markers, so an image build sets ROVER_IN_CONTAINER=1.
IN_CONTAINER=false
if [ "${ROVER_IN_CONTAINER:-}" = 1 ] || [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then
    IN_CONTAINER=true
fi

IS_TEGRA=false
IS_JP6=false
L4T_RELEASE=""
if [ -f /etc/nv_tegra_release ]; then
    IS_TEGRA=true
    # "# R36 (release), REVISION: 3.0, GCID: ..."
    L4T_RELEASE=$(head -n1 /etc/nv_tegra_release | grep -o '^# R[0-9]\+' | grep -o '[0-9]\+')
    if [ -n "$L4T_RELEASE" ] && [ "$L4T_RELEASE" -ge 36 ]; then
        IS_JP6=true
    fi
fi

if [ "$IS_TEGRA" = true ]; then
    PLATFORM_DESC="Jetson (L4T R${L4T_RELEASE:-?}, $(uname -m))"
else
    PLATFORM_DESC="$(uname -m) (non-Jetson)"
fi
echo "Detected platform: $PLATFORM_DESC"

# Packages that the script will check/install
packages=(
    "apt-utils"    # first: without it apt prints "debconf: delaying package configuration" for every package
    "ros-$ROS_DISTRO-slam-toolbox"
    "ros-$ROS_DISTRO-navigation2"
    "ros-$ROS_DISTRO-nav2-bringup"
    "ros-$ROS_DISTRO-robot-localization"
    "ros-$ROS_DISTRO-robot-state-publisher"
    "ros-$ROS_DISTRO-joint-state-publisher"
    "ros-$ROS_DISTRO-xacro"
    "ros-$ROS_DISTRO-joy-linux"
    "python3-rosdep"   # installs whatever the workspace packages declare (run_rosdep)
    "python3-serial"
    "python3-smbus"
    "git"
    "net-tools"
    "setserial"    # 55-roverrobotics.rules RUN+= needs it
    "can-utils"    # candump / cansend
)

WT_BACK="Rover Robotics ROS 2 setup  |  Ubuntu ${UBUNTU_VERSION:-?}  |  $PLATFORM_DESC  |  ROS 2 $ROS_DISTRO"

# UI helper: use whiptail if available, otherwise fall back to plain read
if command -v whiptail >/dev/null 2>&1 && [ "$ASSUME_YES" != true ]; then
    USE_WHIPTAIL=true
else
    USE_WHIPTAIL=false
fi

CYCLONE_XML=/etc/cyclonedds/rover.xml
ZENOH_DIR=/etc/zenoh
ZENOH_SESSION_JSON=$ZENOH_DIR/rover_session.json5
ZENOH_ROUTER_JSON=$ZENOH_DIR/rover_router.json5
# how long a node waits for the router at startup, one attempt a second
ZENOH_ROUTER_WAIT=30

# cp, not rm+mv, so the _jp6 sources survive a re-run. Backups live outside
# the repo: CMakeLists does install(DIRECTORY config), which would copy them.
JP6_BACKUP_DIR="$WORKSPACE_DIR/.rover_setup_backup"
PAD_MAP_CHOICE="$JP6_BACKUP_DIR/jp6_choice"     # the pad map the user chose (flag or answer), kept for later runs
RMW_SAVED="$JP6_BACKUP_DIR/rmw_choice"         # the middleware, kept for later runs
BUILD_NEEDED="$JP6_BACKUP_DIR/build_needed"     # there until colcon build succeeds

# A failed clone leaves no directory: report it, or the build "succeeds" without the package
require_source() {
    [ -d "$WORKSPACE_DIR/src/$1" ] || INSTALL_ERRORS="${INSTALL_ERRORS}  - $1 was not downloaded (details in $INSTALL_LOG)\n"
}

[ "$ASSUME_YES" != true ] && clear

#########################################################################
#                          INSTALL PROCESS                              #
#########################################################################

if [ "$USE_WHIPTAIL" = true ]; then
    whiptail --backtitle "$WT_BACK" --title "Welcome" --msgbox \
"This installer sets up the Rover Robotics ROS 2 driver on this computer.

You will choose:
  1. the robot
  2. the controller
  3. what to install: autostart, CAN, IMU, camera, 2D/3D lidar, DDS
  4. then review everything before anything is installed

Nothing changes until you select Install on the review screen.
Esc cancels at any point." 18 72
fi

# Robot type selection (TUI/CLI)
select_robot_type

# MAX wheel size selects both the config and the URDF
if [ "$device_type" = "max" ]; then
    select_max_variant
fi

# applies to every robot
select_gamepad

# defaults from the detected L4T release, or from the last choice
pad_map_saved=$(cat "$PAD_MAP_CHOICE" 2>/dev/null)
pad_map_chosen=false
if [ -n "$ARG_JP6" ]; then
    use_jp6="$ARG_JP6"
    pad_map_chosen=true
elif [ -n "$pad_map_saved" ] && { [ "$ASSUME_YES" = true ] || [ "$IS_JP6" != true ]; }; then
    use_jp6="$pad_map_saved"
elif [ "$IS_JP6" = true ]; then
    pad_map_default=yes; [ "$pad_map_saved" = false ] && pad_map_default=no
    [ "$ASSUME_YES" = true ] || pad_map_chosen=true
    ask_yes_no "Detected JetPack 6 (L4T R${L4T_RELEASE}).\nUse the JetPack 6 gamepad button/axis mapping?\n\nSay yes unless your sticks and triggers come out swapped." $pad_map_default use_jp6
else
    # Not a JetPack 6 machine, so the stock map is right. No prompt: --jp6 is
    # there if a particular kernel turns out to enumerate the pad differently.
    use_jp6=false
fi

#########################################################################
#              DETECT EXISTING WORKSPACE / ROVER ROS2 REPO              #
#########################################################################
existing_workspace=false
existing_rover_repo=false

if [ -d "$WORKSPACE_DIR" ]; then
    existing_workspace=true
    print_italic "Detected existing workspace at $WORKSPACE_DIR"
    if [ -d "$ROVER_ROS2_DIR" ]; then
        existing_rover_repo=true
        print_italic "Detected existing roverrobotics_ros2 repository in $ROVER_ROS2_DIR"
    fi
    echo ""

    # Ask if they even want to continue when workspace exists
    ask_yes_no "You already have '$WORKSPACE_NAME' created.\nDo you still want to proceed with this installer?" yes continue_install
    # shellcheck disable=SC2154  # continue_install is set by ask_yes_no
    if [ "$continue_install" != true ]; then
        echo "Exiting without changes."
        exit 0
    fi
fi

# Decide about installing roverrobotics_ros2 repo
if [ "$existing_workspace" = true ] && [ "$existing_rover_repo" = true ]; then
    # Workspace + rover repo already present
    ask_yes_no "roverrobotics_ros2 already exists in your workspace.\nDo you want to update it from remote?" no install_repo
elif [ "$existing_workspace" = true ] && [ "$existing_rover_repo" = false ]; then
    # Workspace exists but no rover repo
    ask_yes_no "Workspace exists but roverrobotics_ros2 is not present.\nDo you want to clone the Rover Robotics ros2 repository?" yes install_repo
else
    # No workspace yet - original behavior
    ask_yes_no "Would you like to install the Rover Robotics ros2 repository?" yes install_repo
fi

is_can_robot=false
case "$device_type" in
    miti|mini|max|mega) is_can_robot=true ;;
esac

select_components
[ "$install_lidar3d" = true ] && select_lidar3d_network
select_domain_id

# With the 3D lidar the Zenoh router also listens on the robot's networks, as on the RVC robots, so
# a laptop on WiFi links to it (port 7447). The robot's own nodes still use 127.0.0.1.
ZENOH_ROUTER_LISTEN="tcp/127.0.0.1:7447"
if [ "$install_lidar3d" = true ] || [ -f "$LIDAR3D_CONF" ]; then
    ZENOH_ROUTER_LISTEN="tcp/0.0.0.0:7447"
fi

install_number=0
install_total=2

[ "$install_repo" = true ]    && install_total=$((install_total+1))
[ "$install_service" = true ] && install_total=$((install_total+1))
[ "$install_udev" = true ]    && install_total=$((install_total+1))
[ "$install_imu" = true ]     && install_total=$((install_total+1))
[ "$install_s2" = true ]      && install_total=$((install_total+1))
[ "$install_lidar3d" = true ] && install_total=$((install_total+2))
[ "$install_realsense_opt" = true ] && install_total=$((install_total+1))
[ "$install_rs_service" = true ]    && install_total=$((install_total+1))
[ "$install_can" = true ]           && install_total=$((install_total+1))
[ "$rmw_choice" != fastdds ]        && install_total=$((install_total+1))
[ "$install_jetpack" = true ]       && install_total=$((install_total+1))
[ -n "$ros_domain_id" ]             && install_total=$((install_total+1))
[ "$install_gps" = true ]           && install_total=$((install_total+2))

[ "$ASSUME_YES" != true ] && clear

confirm_install
[ "$USE_WHIPTAIL" = true ] || [ "$ASSUME_YES" = true ] && print_install_settings

start_sudo_keepalive
start_apt_lock_wait
INSTALL_START=$SECONDS
end_with_newline ~/.bashrc
end_with_newline /etc/environment
mkdir -p "$JP6_BACKUP_DIR" && echo "$rmw_choice" > "$RMW_SAVED"
est_total=$(( ${#packages[@]} * 30 + 120 ))
[ "$install_jetpack" = true ]       && est_total=$((est_total + 1500))
if [ "$install_realsense_opt" = true ]; then
    rs_total=$(( 2700 * 2 / $(build_jobs) )); [ "$rs_total" -lt 600 ] && rs_total=600
    est_total=$((est_total + rs_total + 200 + 900))
fi
[ "$install_repo" = true ]          && est_total=$((est_total + 300))
[ "$install_lidar3d" = true ] && [ ! -d "$WORKSPACE_DIR/install/sick_scan_xd" ] && est_total=$((est_total + 900))
print_bold "Estimated time: about $(( (est_total + 59) / 60 )) minutes. Full output goes to $INSTALL_LOG"
echo ""

# ROS Packages
print_next_install "Checking/Installing dependent packages"
# an unrelated broken apt source also fails this; the packages below show whether it matters
run_with_progress "Updating the package lists" 30 sudo apt-get update
install_ros_packages || INSTALL_ERRORS="${INSTALL_ERRORS}  - some apt packages did not install (details in $INSTALL_LOG)\n"
echo ""

if [ "$rmw_choice" = cyclone ]; then
    print_next_install "Switching ROS 2 to Cyclone DDS"
    if setup_cyclone; then
        print_green "Cyclone DDS set in ~/.bashrc, /etc/environment and the services"
        print_green "Network ports for ROS from other computers: $(network_interfaces | head -n 3 | tr '\n' ' ')(optional; loopback carries the robot's own traffic)"
    else
        rmw_choice=fastdds
        setup_fastdds
        INSTALL_ERRORS="${INSTALL_ERRORS}  - Cyclone DDS did not install; using Fast DDS\n"
        print_red "Could not install ros-$ROS_DISTRO-rmw-cyclonedds-cpp, so this computer stays on Fast DDS."
        if [ "$IS_TEGRA" = true ]; then
            # not a quiet fallback: this is the combination that killed the gamepad
            print_red "On a Jetson that is the middleware we have measured dropping messages a"
            print_red "few seconds after start, which takes the gamepad with it. Fix the apt"
            print_red "source and re-run with --rmw cyclone before driving this robot."
        fi
    fi
    echo ""
elif [ "$rmw_choice" = zenoh ]; then
    print_next_install "Switching ROS 2 to Zenoh (experimental)"
    if setup_zenoh; then
        print_green "Zenoh set in ~/.bashrc, /etc/environment and the services"
        print_green "rover-zenohd.service is the router every ROS node on this computer discovers through"
        if [ "$ZENOH_ROUTER_LISTEN" = "tcp/127.0.0.1:7447" ]; then
            print_yellow "The router listens on 127.0.0.1:7447 only, so another computer cannot see"
            print_yellow "these topics; and a Humble computer cannot exchange messages with Zenoh on Jazzy."
        else
            print_green "The router also listens on port 7447 of the robot's networks (3D lidar setup):"
            print_green "a laptop on WiFi links its own router to it and sees the topics"
            print_yellow "A Humble computer cannot exchange messages with Zenoh on Jazzy."
        fi
    else
        print_red "Could not install ros-$ROS_DISTRO-rmw-zenoh-cpp; falling back to Cyclone DDS"
        INSTALL_ERRORS="${INSTALL_ERRORS}  - Zenoh did not install\n"
        rmw_choice=cyclone
        if setup_cyclone; then
            print_green "Cyclone DDS set in ~/.bashrc, /etc/environment and the services"
        else
            rmw_choice=fastdds
            setup_fastdds
            print_red "Could not install Cyclone DDS either; this computer stays on Fast DDS"
        fi
    fi
    echo ""
else
    # chosen Fast DDS, or fell back to it: clear anything a previous run left behind
    setup_fastdds
fi

if [ -n "$ros_domain_id" ]; then
    print_next_install "Setting ROS_DOMAIN_ID=$ros_domain_id"
    setup_domain_id
    print_green "ROS_DOMAIN_ID=$ros_domain_id set in ~/.bashrc, /etc/environment and the services"
    echo ""
elif [ "$ASSUME_YES" != true ] && grep -q '^export ROS_DOMAIN_ID=' ~/.bashrc 2>/dev/null; then
    # an empty answer means the ROS default, so a value left by an earlier run goes
    sed -i '/^export ROS_DOMAIN_ID=/d' ~/.bashrc
    sudo sed -i '/^ROS_DOMAIN_ID=/d' /etc/environment
    ros2 daemon stop >/dev/null 2>&1
    print_green "ROS_DOMAIN_ID removed: this computer uses the ROS default (0)"
    echo ""
fi

# services that already exist get the same middleware and domain as the shells
refresh_unit_ros_env
keep_shared_memory

if [ "$install_gps" = true ]; then
    print_next_install "Installing the u-blox GPS driver"
    if install_gps_driver; then
        print_green "Installed ros-$ROS_DISTRO-ublox-gps (version held; apt upgrade will not change it)"
    else
        print_red "Could not install ros-$ROS_DISTRO-ublox-gps; skipping the GPS service"
        INSTALL_ERRORS="${INSTALL_ERRORS}  - the GPS driver did not install\n"
        install_gps=false
    fi
    echo ""
fi

if [ "$install_repo" = true ]; then
    print_next_install "Installing the Rover Robotics ROS2 packages"

    print_italic "Setting up rover workspace in $WORKSPACE_DIR"
    mkdir -p "$WORKSPACE_DIR/src"

    echo ""
    print_italic "Cloning Rover Robotics ROS2 packages into $WORKSPACE_DIR/src"
    echo ""
    driver_configs_unpatch
    clone_or_update "$ROVER_REPO" "$ROS_DISTRO" "$ROVER_ROS2_DIR"
    require_source roverrobotics_ros2
    echo ""
fi

driver_rebuild=false
[ -e "$BUILD_NEEDED" ] && driver_rebuild=true
if [ -d "$ROVER_ROS2_DIR" ]; then
    tree_before=$(driver_tree_sum)
    print_italic "Configuring the driver for this rover"

    if [ "$install_can" = true ]; then
        patch_device_port
    elif [ ${#unpatched_configs[@]} -gt 0 ]; then
        patch_device_port "${unpatched_configs[@]}"
    fi

    if [ "$device_type" = "max" ]; then
        patch_max_launch
    fi

    patch_teleop_gamepad

    if [ "$pad_map_chosen" = true ]; then
        mkdir -p "$JP6_BACKUP_DIR" && echo "$use_jp6" > "$PAD_MAP_CHOICE"
    fi
    if [ "$use_jp6" = true ]; then
        apply_jp6_configs
    else
        restore_stock_configs
    fi

    # jazzy starts the multiScan from accessories.yaml; humble has no entry for it
    if [ "$install_lidar3d" = true ]; then
        if multiscan_supported; then
            multiscan_patch
            print_green "  3D lidar switched on in accessories.yaml (lidar $lidar3d_ip, this computer $lidar3d_pc_ip)"
        else
            print_yellow "  This driver branch ($ROS_DISTRO) has no multiscan entry in accessories.yaml:"
            print_yellow "  the 3D lidar is started on its own (see Next steps)"
        fi
    elif [ ${#multiscan_unpatched[@]} -gt 0 ]; then
        lidar3d_ip=$(lidar3d_saved LIDAR_IP); lidar3d_pc_ip=$(lidar3d_saved LIDAR_PC_IP)
        multiscan_patch "${multiscan_unpatched[@]}"
    fi
    # launch files and configs are copied into install/ by colcon: a changed file needs a build to take effect
    if [ "$(driver_tree_sum)" != "$tree_before" ] || [ ! -d "$WORKSPACE_DIR/install/roverrobotics_driver" ]; then
        driver_rebuild=true
    fi
    echo ""
fi

if [ "$install_imu" = true ]; then
    echo ""
    print_next_install "Installing IMU Repository."
    mkdir -p "$WORKSPACE_DIR/src"
    print_italic "Cloning BNO055 packages into $WORKSPACE_DIR/src"
    [ -d "$WORKSPACE_DIR/src/bno055/.git" ] && \
        git -C "$WORKSPACE_DIR/src/bno055" remote set-url origin "$IMU_REPO"
    clone_or_update "$IMU_REPO" "$IMU_BRANCH" "$WORKSPACE_DIR/src/bno055"
    require_source bno055
fi

if [ "$install_s2" = true ]; then
    echo ""
    print_next_install "Installing RPLIDAR_S2 Repository."
    mkdir -p "$WORKSPACE_DIR/src"
    print_italic "Cloning RPLIDAR_S2 packages into $WORKSPACE_DIR/src"
    clone_or_update "$RPLIDAR_REPO" "ros2" "$WORKSPACE_DIR/src/rplidar_ros"
    require_source rplidar_ros
fi

if [ "$install_lidar3d" = true ]; then
    echo ""
    print_next_install "Installing the SICK 3D lidar driver (sick_scan_xd, $SICK_BRANCH)"
    install_sick_scan_xd
fi

if [ "$install_jetpack" = true ]; then
    echo ""
    print_next_install "Installing NVIDIA JetPack and CUDA"
    if install_jetpack_cuda; then
        print_green "CUDA available: $(nvcc --version 2>/dev/null | grep -o 'release [0-9.]*')"
    else
        print_yellow "CUDA still not found; the camera SDK will be built for the CPU only"
    fi
fi

if [ "$install_realsense_opt" = true ]; then
    echo ""
    print_next_install "Installing Intel RealSense support"
    if install_librealsense; then
        install_realsense_ros
    else
        print_yellow "  Skipping the ROS wrapper because the SDK step did not succeed"
        INSTALL_ERRORS="${INSTALL_ERRORS}  - the RealSense SDK did not install (details in $INSTALL_LOG)\n"
    fi
    echo ""
fi

if [ "$install_repo" = true ] || [ "$install_imu" = true ] || [ "$install_s2" = true ] \
   || [ "$install_lidar3d" = true ] || [ "$install_realsense_opt" = true ] || [ "$driver_rebuild" = true ]; then
    echo ""
    print_italic "Building Rover workspace packages"
    cd "$WORKSPACE_DIR" || exit 1
    # shellcheck source=/dev/null
    source "/opt/ros/$ROS_DISTRO/setup.bash" > /dev/null
    build_est=300
    [ -d "$WORKSPACE_DIR/src/realsense-ros" ] && build_est=1200
    build_args=()
    if [ -d "$WORKSPACE_DIR/src/sick_scan_xd" ]; then
        # sick_scan_xd builds for ROS 1 unless told; the leading space keeps colcon from reading it as its own option
        build_args=(--cmake-args " -DROS_VERSION=2")
        [ -d "$WORKSPACE_DIR/install/sick_scan_xd" ] || build_est=$((build_est + 900))
    fi
    run_rosdep
    mkdir -p "$JP6_BACKUP_DIR" && touch "$BUILD_NEEDED"
    run_with_progress "Building the workspace with colcon" "$build_est" colcon build "${build_args[@]}"
    if [ $? -ne 0 ]; then
        INSTALL_ERRORS="${INSTALL_ERRORS}  - the workspace did not build (colcon build; details in $INSTALL_LOG)\n"
        print_red "Failed to build workspace packages"
    else
        print_green "Successfully built packages."
        rm -f "$BUILD_NEEDED"
        # shellcheck source=/dev/null
        source "$WORKSPACE_DIR/install/setup.bash" > /dev/null
    fi
    echo ""
fi

# also when nothing was built: tools/uninstall.sh removes this line and keeps the workspace
if [ -f "$WORKSPACE_DIR/install/setup.bash" ]; then
    grep -qsF "source $WORKSPACE_DIR/install/setup.bash" ~/.bashrc ||
        echo "source $WORKSPACE_DIR/install/setup.bash" >> ~/.bashrc
fi

if [ "$install_can" = true ]; then
    print_next_install "Installing the CAN services"
    print_italic "Setting up CAN for Rover $device_type (interface: $CAN_IFACE)"
    create_can_service > /dev/null 2>&1

    if [ ! -f /etc/systemd/system/can.service ]; then
        print_red "Failed to create can.service @ /etc/systemd/system/can.service"
    else
        print_green "Successfully created can.service"
    fi

    if [ ! -f /usr/sbin/enablecan ]; then
        print_red "Failed to create enablecan @ /usr/sbin/enablecan"
    else
        print_green "Successfully created /usr/sbin/enablecan"
    fi

    if [ ! -f /etc/udev/rules.d/99-can-usb.rules ]; then
        print_red "Failed to install /etc/udev/rules.d/99-can-usb.rules"
    else
        print_green "Successfully installed 99-can-usb.rules ($CAN_IFACE)"
    fi

    if [ "$IN_CONTAINER" = true ]; then
        print_italic "In a container: gs_usb and $CAN_IFACE are set up on the host"
    elif [ "$CAN_MODULE_OK" = true ]; then
        print_green "gs_usb kernel module available"
    elif [ "$IS_TEGRA" = true ]; then
        print_red "gs_usb kernel module is NOT available on this Jetson."
        print_red "The L4T kernel does not ship it, so the USB-CAN adapter will"
        print_red "enumerate as a USB device but never produce a CAN interface."
        print_red "Build it first:"
        print_red "    $SCRIPT_DIR/jetson/setup_jetson_can.sh"
    else
        print_red "gs_usb kernel module is NOT available."
        print_red "It normally ships with the stock Ubuntu kernel. Try:"
        print_red "    sudo apt-get install linux-modules-extra-\$(uname -r)"
    fi

    # ifconfig without -a hides down interfaces; ask the kernel directly
    if [ "$IN_CONTAINER" = true ]; then
        :
    elif ip link show "$CAN_IFACE" >/dev/null 2>&1; then
        state=$(ip -brief link show "$CAN_IFACE" | awk '{print $2}')
        if [ "$state" = "UP" ]; then
            print_green "Set up $CAN_IFACE successfully (state: $state)"
        else
            print_yellow "$CAN_IFACE exists but is $state. Check the rover is powered on."
        fi
    else
        print_red "$CAN_IFACE not present. Check the USB-CAN adapter is plugged in and the"
        print_red "rover is powered on, then reboot (the udev rename needs a re-plug)."
    fi
    echo ""
fi

if [ "$install_service" = true ]; then
    print_next_install "Installing the automatic start service"

    print_italic "Creating startup script..."
    create_startup_script "$device_type" > /dev/null
    if [ -f /usr/sbin/roverrobotics ]; then
        print_green "Succeeded in creating the startup script."
    else
        print_red "Failed creating the startup script. File: /usr/sbin/roverrobotics does not exist."
    fi

    echo ""
    print_italic "Creating startup service..."
    create_startup_service > /dev/null 2>&1
    if [ -f /etc/systemd/system/roverrobotics.service ]; then
        print_green "Succeeded in creating the startup service."
        if [ "$install_imu" = true ]; then
            if [ -f /usr/local/sbin/reset_bno055_usb.sh ]; then
                print_green "Succeeded in creating the IMU serial-port reset helper"
            else
                print_red "Failed creating /usr/local/sbin/reset_bno055_usb.sh"
            fi
            if [ -f /etc/systemd/system/rover-bno055.service ]; then
                print_green "Succeeded in creating rover-bno055.service"
            else
                print_red "Failed creating /etc/systemd/system/rover-bno055.service"
            fi
            if systemctl is-enabled --quiet imu-watchdog.timer 2>/dev/null; then
                print_green "Succeeded in enabling the IMU watchdog (imu-watchdog.timer)"
            else
                print_red "Failed enabling imu-watchdog.timer"
            fi
        fi
    else
        print_red "Failed creating the startup service. File: /etc/systemd/system/roverrobotics.service does not exist."
    fi

    echo ""
fi

# a boot service from an earlier run must start the robot chosen now; a launch file of the user's own stays
# (mini_2wd and miti_65: robots of older installer versions)
if [ "$install_service" != true ] && [ -f /usr/sbin/roverrobotics ] &&
   ! grep -q "roverrobotics_driver ${device_type}_teleop.launch.py" /usr/sbin/roverrobotics; then
    sudo sed -i -E "s/(roverrobotics_driver )(mini_2wd|mini|miti_65|miti|zero|pro|max|mega)_teleop\.launch\.py/\1${device_type}_teleop.launch.py/" /usr/sbin/roverrobotics
    if grep -q "roverrobotics_driver ${device_type}_teleop.launch.py" /usr/sbin/roverrobotics; then
        sudo sed -i -E "s/^Description=Rover Robotics .* driver\$/Description=Rover Robotics $device_type driver/" /etc/systemd/system/roverrobotics.service 2>/dev/null
        sudo systemctl daemon-reload
        print_green "The driver service now starts the $device_type"
    else
        print_yellow "/usr/sbin/roverrobotics was edited by hand; check that it starts the $device_type"
    fi
    echo ""
fi

# watchdogs from an earlier version are replaced even when their option is not given again
for watchdog in realsense imu gps; do
    [ -f "/usr/sbin/$watchdog-watchdog" ] || continue
    content=$(render_template "usr/sbin/$watchdog-watchdog") && echo "$content" | sudo tee "/usr/sbin/$watchdog-watchdog" >/dev/null
done

# IMU added to a robot whose driver already starts at boot
if [ "$install_service" != true ] && [ "$install_imu" = true ] && [ -f /etc/systemd/system/roverrobotics.service ]; then
    create_imu_service > /dev/null 2>&1
    print_green "IMU service and watchdog installed"
    echo ""
fi

if [ "$install_rs_service" = true ]; then
    print_next_install "Installing rover-realsense.service"
    create_realsense_service > /dev/null 2>&1
    if [ -f /etc/systemd/system/rover-realsense.service ]; then
        print_green "Succeeded in creating rover-realsense.service"
    else
        print_red "Failed creating /etc/systemd/system/rover-realsense.service"
    fi
    if [ -f /usr/local/sbin/reset_realsense_usb.sh ]; then
        print_green "Succeeded in creating the RealSense USB reset helper"
    else
        print_red "Failed creating /usr/local/sbin/reset_realsense_usb.sh"
    fi
    if systemctl is-enabled --quiet realsense-watchdog.timer 2>/dev/null; then
        print_green "Succeeded in enabling the camera watchdog (realsense-watchdog.timer)"
    else
        print_red "Failed enabling realsense-watchdog.timer"
    fi
    echo ""
fi

if [ "$install_gps" = true ]; then
    print_next_install "Installing rover-ublox.service"
    if [ ! -f "$ROVER_ROS2_DIR/roverrobotics_driver/launch/gps.launch.py" ]; then
        print_yellow "  gps.launch.py is not in $ROVER_ROS2_DIR; update the driver"
        print_yellow "  repository (jazzy branch) or the GPS service cannot start."
    fi
    create_gps_service > /dev/null 2>&1
    if [ -f /etc/systemd/system/rover-ublox.service ]; then
        print_green "Succeeded in creating rover-ublox.service"
    else
        print_red "Failed creating /etc/systemd/system/rover-ublox.service"
    fi
    if systemctl is-enabled --quiet gps-watchdog.timer 2>/dev/null; then
        print_green "Succeeded in enabling the GPS watchdog (gps-watchdog.timer)"
    else
        print_red "Failed enabling gps-watchdog.timer"
    fi
    print_italic "  The GPS stays off until you set active: true under ublox_gps_node in accessories.yaml"
    echo ""
fi

if [ "$install_lidar3d" = true ]; then
    print_next_install "Setting up the 3D lidar network (rover-lidar-network.service)"
    lidar3d_start=$(date +%s)
    create_lidar3d_network_service
    if [ ! -f /etc/systemd/system/rover-lidar-network.service ]; then
        print_red "Failed creating /etc/systemd/system/rover-lidar-network.service"
        INSTALL_ERRORS="${INSTALL_ERRORS}  - the 3D lidar network service was not installed\n"
    elif [ "$IN_CONTAINER" = true ] || [ ! -d /run/systemd/system ]; then
        print_italic "  Installed; it sets $lidar3d_pc_ip on $lidar3d_port when the robot boots"
    else
        journalctl -u rover-lidar-network.service -o cat --since "@$lidar3d_start" 2>/dev/null | sed 's/^rover-lidar-network: /  /'
        if systemctl is-active --quiet rover-lidar-network.service; then
            print_green "  Created and enabled rover-lidar-network.service: it runs at every boot, before the driver"
            print_green "  Lidar port $lidar3d_port: this computer $lidar3d_pc_ip, lidar $lidar3d_ip (settings: $LIDAR3D_CONF)"
        else
            print_red "  rover-lidar-network.service failed (journalctl -u rover-lidar-network)"
            INSTALL_ERRORS="${INSTALL_ERRORS}  - the 3D lidar network did not come up (journalctl -u rover-lidar-network)\n"
        fi
        print_italic "  Internet route unchanged: $(ip -4 route show default 2>/dev/null | head -n 1 | awk '{print "via " $3 " on " $5}')"
    fi
    echo ""
fi

if [ "$install_udev" = true ]; then
    print_next_install "Installing the udev rules"

    # the gamepad rules hand write access to plugdev so the input manager can drive
    # the light bar and rumble; without the membership they grant nothing
    if id -nG "$USER" | grep -qw plugdev; then
        print_italic "$USER is already in plugdev"
    elif sudo usermod -aG plugdev "$USER"; then
        print_green "Added $USER to plugdev, for the controller light bar and rumble"
        print_italic "  Takes effect when the services restart, or at your next login"
    else
        print_red "Could not add $USER to plugdev: the controller light bar and rumble will not work"
    fi

    # 55-roverrobotics.rules gives the robot's serial ports (motor controller, IMU, lidar,
    # GPS) to dialout only, so the driver and its services need the membership
    if id -nG "$USER" | grep -qw dialout; then
        print_italic "$USER is already in dialout"
    elif sudo usermod -aG dialout "$USER"; then
        print_green "Added $USER to dialout, for the robot's serial ports"
        print_italic "  Takes effect when the services restart, or at your next login"
    else
        print_red "Could not add $USER to dialout: the driver cannot open the robot's serial ports"
        INSTALL_ERRORS="${INSTALL_ERRORS}  - $USER is not in dialout (sudo usermod -aG dialout $USER)\n"
    fi

    print_italic "Copying Udev rules into /etc/udev/rules.d/"
    udev_copy_ok=true
    # two files: the joystick rule needs ID_INPUT_JOYSTICK, which udev only sets
    # at 60-input-id.rules, so it cannot live in the 55- file
    for udev_rule in 55-roverrobotics.rules 70-rover-gamepad.rules; do
        sudo cp "$BASEDIR/udev/$udev_rule" "/etc/udev/rules.d/$udev_rule" || udev_copy_ok=false
    done
    if [ "$udev_copy_ok" != true ]; then
        print_red "Failed to copy Udev rules into /etc/udev/rules.d/"
        INSTALL_ERRORS="${INSTALL_ERRORS}  - the udev rules were not installed\n"
    else
        print_green "Successfully copied udev rules"

        echo ""
        print_italic "Reloading udev rules"
        sudo udevadm control --reload-rules > /dev/null
        if [ $? -ne 0 ]; then
            print_red "Failed to reload udev rules"
        else
            print_green "Successfully reloaded rules"
        fi

        echo ""
        print_italic "Triggering udev rules"
        sudo udevadm trigger > /dev/null
        if [ $? -ne 0 ]; then
            print_red "Failed to trigger udevadm"
        else
            print_green "Triggered udev rules. This works most of the time but you may need to restart."
        fi
    fi

    echo ""
fi

# Restart the services that are in use, so they take the new files and settings. One that was
# switched off stays off, and nothing starts next to the Docker robot: both would drive the motors.
services=()
for unit in can.service roverrobotics.service rover-bno055.service rover-realsense.service rover-ublox.service; do
    [ -f "/etc/systemd/system/$unit" ] || continue
    if systemctl is-enabled --quiet "$unit" 2>/dev/null || systemctl is-active --quiet "$unit" 2>/dev/null; then
        services+=("$unit")
    fi
done
if [ ${#services[@]} -gt 0 ] && docker_robot_running; then
    print_yellow "The robot is running in Docker, so these services were not restarted: ${services[*]}"
    print_yellow "Use one of the two. To keep Docker:  sudo systemctl disable --now ${services[*]}"
    echo ""
elif [ ${#services[@]} -gt 0 ]; then
    print_next_install "Restarting services for convenience"
    echo ""
    for unit in "${services[@]}"; do
        # a skipped start (a sensor switched off in accessories.yaml) is not a failure
        if sudo systemctl restart "$unit"; then
            print_green "Restarted $unit"
        else
            print_red "Failed to restart $unit (systemctl status $unit)"
        fi
    done
    echo ""
fi

if [ -n "$INSTALL_ERRORS" ]; then
    print_red "Installation finished WITH ERRORS:"
    printf '%b' "$INSTALL_ERRORS"
    print_red "The steps after a failed one may not work. Fix the error above and run this script again."
else
    print_bold "Installation process completed."
fi
echo ""
print_bold "Next steps"
print_bold "----------"
echo "  Open a new terminal (or: source $WORKSPACE_DIR/install/setup.bash)"
echo ""
echo "  Launch the driver manually:"
echo "      ros2 launch roverrobotics_driver ${device_type}_teleop.launch.py"
echo ""
echo "  This rover is configured for a ${gamepad^^} controller."
if [ "$device_type" = "max" ]; then
echo "  MAX wheels: $max_variant (config + URDF set in max.launch.py)."
fi
echo "  To change either, re-run:  ./setup_rover.sh -r $device_type -g <ps4|ps5>"
echo ""
if [ "$install_can" = true ]; then
echo "  Check the CAN bus:"
echo "      ip -details link show $CAN_IFACE      # expect UP and ERROR-ACTIVE"
echo "      candump $CAN_IFACE                    # expect traffic from the VESCs"
echo "      sudo can-selftest                  # adapter, VESCs and bitrate, with a log"
echo ""
fi
if [ "$install_realsense_opt" = true ]; then
echo "  Check the camera:"
echo "      ros2 topic hz /camera/camera/color/image_raw"
echo ""
fi
if [ "$install_rs_service" = true ]; then
echo "  The camera starts automatically at boot, and a watchdog restarts it if frames stop:"
echo "      systemctl status rover-realsense.service"
echo "      journalctl -u realsense-watchdog.service"
echo ""
fi
if [ "$rmw_choice" = cyclone ]; then
echo "  ROS 2 now uses Cyclone DDS. Open a new terminal before running ros2 commands."
echo ""
fi
if [ "$rmw_choice" = zenoh ]; then
echo "  ROS 2 now uses Zenoh, which is EXPERIMENTAL here. Open a new terminal before"
echo "  running ros2 commands, and check the router first:"
echo "      systemctl status rover-zenohd.service"
echo "      ros2 daemon stop                        # the daemon caches the old middleware"
echo "  Do not start a second router by hand: it cannot bind port 7447 and exits."
echo ""
fi
if [ -n "$ros_domain_id" ]; then
echo "  ROS_DOMAIN_ID is $ros_domain_id. Open a new terminal before running ros2 commands."
echo ""
fi
if [ "$install_gps" = true ]; then
echo "  GPS: switch it on with active: true under ublox_gps_node in"
echo "  $ROVER_ROS2_DIR/roverrobotics_driver/config/accessories.yaml, then:"
echo "      cd $WORKSPACE_DIR && colcon build && sudo systemctl restart rover-ublox"
echo "      ros2 topic hz /fix                      # expect about 8 Hz"
echo "      systemctl status rover-ublox            # 'skipped' while switched off is normal"
echo ""
fi
if [ "$install_lidar3d" = true ]; then
echo "  Check the 3D lidar (it takes about 30 s to start after power-on):"
echo "      systemctl status rover-lidar-network     # address on $lidar3d_port, does the lidar answer"
echo "      sudo ping -c 3 $lidar3d_ip               # sudo: ping needs it on some Jetson images"
if multiscan_supported; then
echo "      ros2 topic hz /sick/points               # expect about 20 Hz once the driver runs"
echo "  It starts with the driver (multiscan in accessories.yaml); switch it off there with active: false."
else
echo "  This driver branch does not start it; run it on its own:"
echo "      ros2 launch sick_scan_xd sick_multiscan.launch.py hostname:=$lidar3d_ip udp_receiver_ip:=$lidar3d_pc_ip"
fi
if [ "$rmw_choice" = zenoh ]; then
echo "  From a laptop on the same WiFi (Jazzy, same ROS_DOMAIN_ID), link to the robot's router:"
echo "      export RMW_IMPLEMENTATION=rmw_zenoh_cpp"
echo "      ZENOH_CONFIG_OVERRIDE='connect/endpoints=[\"tcp/<robot-ip>:7447\"]' ros2 run rmw_zenoh_cpp rmw_zenohd"
fi
echo ""
fi
if [ "$install_service" = true ]; then
echo "  The driver starts automatically at boot. To check or restart it:"
echo "      systemctl status roverrobotics.service"
echo "      sudo systemctl restart roverrobotics.service"
echo ""
fi
if [ "$IN_CONTAINER" != true ]; then
print_yellow "  Reboot recommended, so the udev rules, the gs_usb module and the"
print_yellow "  interface rename all take effect cleanly."
fi

# non-zero exit when a step failed, so scripts and CI that run this installer can tell
[ -z "$INSTALL_ERRORS" ]
