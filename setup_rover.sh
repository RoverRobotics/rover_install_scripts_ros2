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
REALSENSE_ROS_REPO=https://github.com/IntelRealSense/realsense-ros.git
REALSENSE_ROS_BRANCH=ros2-master
WORKSPACE_NAME=rover_workspace
WORKSPACE_DIR="$HOME/$WORKSPACE_NAME"
ROVER_ROS2_DIR="$WORKSPACE_DIR/src/roverrobotics_ros2"

# Script location, not $PWD, so udev/ and docs/ resolve from any directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASEDIR="$SCRIPT_DIR"

CAN_IFACE=rovercan   # stable udev name; canN is not stable across boots
CAN_VID=1d50         # gs_usb: CANable / candleLight / InnoMaker USB2CAN V3.3
CAN_PID=606f
CAN_BITRATE=500000
CAN_DBITRATE=2000000

#########################################################################
#                          HELPER FUNCTIONS                             #
#########################################################################
RED="\e[31m"
GREEN="\e[32m"
YELLOW="\e[33m"
BOLD="\e[1m"
ITALICBLUE="\e[3;94m"
BOLDBLUE="\e[1;94m"
ENDCOLOR="\e[0m"

print_red() {
    echo -e "$RED${1} $ENDCOLOR"
}
print_green() {
    echo -e "$GREEN${1} $ENDCOLOR"
}
print_yellow() {
    echo -e "$YELLOW${1} $ENDCOLOR"
}
print_bold() {
    echo -e "$BOLD${1} $ENDCOLOR"
}
print_italic() {
    echo -e "$ITALICBLUE${1} $ENDCOLOR"
}
print_boldblue(){
    echo -e "$BOLDBLUE${1} $ENDCOLOR"
}
print_next_install() {
    install_number=$((install_number+1))
    local t=""
    [ -n "$INSTALL_START" ] && t="   ($(fmt_dur $((SECONDS-INSTALL_START))) elapsed)"
    print_bold "[$install_number/$install_total]: ${1}${t}"
}

INSTALL_LOG="$HOME/rover_setup.log"
APT_LOCK_CONF=/etc/apt/apt.conf.d/90rover-installer-lock-wait

fmt_dur() { printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )); }

# Run a long command with its output in $INSTALL_LOG and a live status line:
# spinner, bar, elapsed and remaining time against the usual duration ($2 s).
run_with_progress() {
    local label="$1" est="$2"; shift 2
    echo "=== $(date '+%F %T') $label: $*" >> "$INSTALL_LOG"
    if [ ! -t 1 ]; then
        echo "  $label (usually about $(fmt_dur "$est"))..."
        "$@" >> "$INSTALL_LOG" 2>&1
        local rc=$?
        [ $rc -eq 0 ] && echo "  done: $label" || echo "  FAILED: $label (details in $INSTALL_LOG)"
        return $rc
    fi
    local mark; mark=$(wc -l < "$INSTALL_LOG")
    "$@" >> "$INSTALL_LOG" 2>&1 &
    # shellcheck disable=SC1003  # the spinner's last character is a literal backslash
    local pid=$! start=$SECONDS spin='|/-\' i=0 c el pct fill bar left line cols w=20
    trap 'kill $pid 2>/dev/null; printf "\n"; exit 130' INT
    while kill -0 "$pid" 2>/dev/null; do
        el=$((SECONDS - start))
        pct=$(( est > 0 ? el * 100 / est : 0 )); [ $pct -gt 99 ] && pct=99
        fill=$(( pct * w / 100 ))
        bar=$(printf '%*s' "$fill" '' | tr ' ' '#')$(printf '%*s' $((w - fill)) '' | tr ' ' '.')
        if [ "$el" -le "$est" ]; then left="about $(fmt_dur $((est - el))) left"
        else left="taking longer than usual"; fi
        cols=$(tput cols 2>/dev/null || echo 80)
        c=${spin:i%4:1}; i=$((i + 1))
        line=$(printf '  %s %s  [%s] %3d%%  %s elapsed, %s' "$c" "$label" "$bar" "$pct" "$(fmt_dur $el)" "$left")
        printf '\r\033[K%s' "${line:0:$((cols - 1))}"
        sleep 0.25
    done
    wait "$pid"; local rc=$?
    trap - INT
    el=$((SECONDS - start))
    printf '\r\033[K'
    if [ $rc -eq 0 ]; then
        print_green "  done: $label ($(fmt_dur $el))"
    else
        print_red "  FAILED: $label after $(fmt_dur $el). Its last output (full log: $INSTALL_LOG):"
        tail -n +$((mark + 1)) "$INSTALL_LOG" | tail -n 15 | sed 's/^/    /'
    fi
    return $rc
}

# Output is hidden behind the progress line, so a password prompt would be too:
# ask once up front and keep the sudo timestamp fresh until the installer exits.
start_sudo_keepalive() {
    [ -n "$SUDO_KEEPALIVE_STARTED" ] && return 0
    SUDO_KEEPALIVE_STARTED=1
    sudo -v || { print_red "This installer needs sudo."; exit 1; }
    ( while kill -0 $$ 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) &
}

# apt fails at once when another apt holds the lock (unattended-upgrades, NVIDIA's
# docker setup after nvidia-jetpack). Wait up to 10 min instead, for this run only;
# the file also covers the apt calls inside Intel's RealSense script.
start_apt_lock_wait() {
    [ -n "$APT_LOCK_WAIT_STARTED" ] && return 0
    APT_LOCK_WAIT_STARTED=1
    echo 'DPkg::Lock::Timeout "600";' | sudo tee "$APT_LOCK_CONF" >/dev/null
    trap 'sudo -n rm -f "$APT_LOCK_CONF"' EXIT
}

# Parallel jobs for the RealSense build: one per core, at most one per 2 GB of RAM
# so a small Jetson does not run out of memory, never fewer than Intel's 2.
build_jobs() {
    local cores mem_gb jobs
    cores=$(nproc 2>/dev/null || echo 2)
    mem_gb=$(awk '/MemTotal/ {print int($2 / 1048576)}' /proc/meminfo 2>/dev/null)
    if [ -z "$mem_gb" ] || [ "$mem_gb" -le 0 ]; then
        jobs=2
    else
        jobs=$cores
        [ $((mem_gb / 2)) -lt "$jobs" ] && jobs=$((mem_gb / 2))
    fi
    [ "$jobs" -lt 2 ] && jobs=2
    echo "$jobs"
}

#########################################################################
#                          USAGE / ARGUMENTS                            #
#########################################################################
usage() {
    cat <<EOF_USAGE
Rover Robotics ROS 2 setup

Usage: ./setup_rover.sh [options]

With no options the script is fully interactive (whiptail menus when
available, plain prompts otherwise).

Options:
  -r, --robot TYPE     mini_2wd | mini | miti_65 | miti | zero | pro | max | mega
  -w, --max-wheel IN   MAX wheel size in inches: 13 | 15
                       (MAX only; selects the config and URDF)
  -g, --gamepad PAD    ps4 | ps5. Which controller the teleop launch uses.
  -d, --distro NAME    ROS 2 distro (humble, jazzy). Default: the one installed,
                       or the one matching Ubuntu (22.04 humble, 24.04 jazzy)
      --install-ros    If that ROS 2 is missing, install it without asking
                       (runs ros2_installation.sh)
      --with-service   Start the driver at boot (roverrobotics.service)
      --with-can       Set up the USB-CAN adapter: can.service, can-watchdog,
                       can-selftest (CAN robots; default yes)
      --no-can         Skip the CAN setup without being asked
      --with-imu       BNO055 IMU driver; with --with-service also flushes the
                       IMU serial port before each driver start
      --with-lidar     RPLIDAR S2 driver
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
EOF_USAGE
}

ARG_ROBOT=""
ARG_DISTRO=""
ARG_IMU=""
ARG_LIDAR=""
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

while [ $# -gt 0 ]; do
    case "$1" in
        -r|--robot)    need_value "$@"; ARG_ROBOT="$2"; shift 2 ;;
        -w|--max-wheel) need_value "$@"; ARG_MAXWHEEL="$2"; shift 2 ;;
        -g|--gamepad)  need_value "$@"; ARG_GAMEPAD="$2"; shift 2 ;;
        -d|--distro)   need_value "$@"; ARG_DISTRO="$2"; shift 2 ;;
        --with-imu)    ARG_IMU=true; shift ;;
        --with-lidar)  ARG_LIDAR=true; shift ;;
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

valid_domain_id() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -le 101 ]; }
if [ -n "$ARG_DOMAIN" ] && ! valid_domain_id "$ARG_DOMAIN"; then
    print_red "--domain-id must be a number from 0 to 101 (got '$ARG_DOMAIN')"
    exit 1
fi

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

early_yesno() {
    # Usage: early_yesno "question" yes|no ; returns 0 for yes
    if [ "$EARLY_WT" = true ]; then
        local def=""; [ "$2" = no ] && def="--defaultno"
        whiptail --backtitle "$EARLY_BACK" --title "ROS 2" $def --yesno "$1" 16 74
        return
    fi
    local yn hint="Y/n"; [ "$2" = no ] && hint="y/N"
    read -r -p "$(echo -e "$1") [$hint]: " yn
    case "${yn:-$2}" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

offer_ros_install() {
    local d="$1"
    if [ "$ASSUME_YES" = true ] && [ "$ARG_INSTALL_ROS" != true ]; then
        print_red "ROS 2 $d is not installed. Add --install-ros to install it, or run:"
        echo "    ./ros2_installation.sh -d $d"
        exit 1
    fi
    if [ "$ARG_INSTALL_ROS" != true ] && ! early_yesno \
"ROS 2 $d is not installed on this computer.

Ubuntu ${UBUNTU_VERSION:-unknown} uses ROS 2 $d, and the rover driver will use
its '$d' branch.

Install ROS 2 $d (desktop) now? It takes 15 to 30 minutes." yes; then
        echo "Nothing was changed. Install ROS 2 later with:"
        echo "    ./ros2_installation.sh -d $d"
        exit 0
    fi
    print_bold "Installing ROS 2 $d with ros2_installation.sh"
    # the ROS install is the first apt work on a bare computer, so it waits for the lock too
    start_sudo_keepalive
    start_apt_lock_wait
    local yflag=""; [ "$ASSUME_YES" = true ] && yflag="-y"
    if ! bash "$SCRIPT_DIR/ros2_installation.sh" -d "$d" -p desktop $yflag || [ ! -d "/opt/ros/$d" ]; then
        print_red "ROS 2 $d installation did not complete; see the messages above."
        exit 1
    fi
    print_green "ROS 2 $d installed"
    echo ""
}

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

yes_no() { [ "$1" = true ] && echo "yes" || echo "no"; }

install_summary() {
    local pad="${gamepad^^}"
    [ "$use_jp6" = true ] && pad="$pad, JetPack 6 map"
    local dds="Fast DDS"
    [ "$rmw_choice" = cyclone ] && dds="Cyclone DDS"
    [ "$rmw_choice" = zenoh ]   && dds="Zenoh (experimental)"
    local rs; rs=$(yes_no "$install_realsense_opt")
    [ "$install_rs_service" = true ] && rs="yes, starts at boot with watchdog"
    echo "Platform:          $PLATFORM_DESC"
    echo "Robot:             $device_type${max_variant:+ ($max_variant)}"
    echo "Controller:        $pad"
    echo "ROS 2:             $ROS_DISTRO, $dds${ros_domain_id:+, ROS_DOMAIN_ID $ros_domain_id}"
    echo "Workspace:         $WORKSPACE_DIR"
    # shellcheck disable=SC2154  # install_repo is set by ask_yes_no before confirm_install runs
    echo "Driver repository: $(yes_no "$install_repo")"
    echo "Driver at boot:    $(yes_no "$install_service")"
    [ "$is_can_robot" = true ] && \
    echo "CAN adapter:       $(yes_no "$install_can")"
    echo "BNO055 IMU:        $(yes_no "$install_imu")"
    echo "RealSense camera:  $rs"
    [ "$install_jetpack" = true ] && \
    echo "JetPack + CUDA:    yes, installed before the camera SDK"
    echo "RPLidar S2:        $(yes_no "$install_s2")"
    echo "u-blox GPS:        $(yes_no "$install_gps")"
    echo "Udev rules:        $(yes_no "$install_udev")"
}

print_install_settings() {
    print_bold "====================================="
    print_bold "Installation settings"
    print_bold "-------------------------------------"
    while IFS= read -r line; do print_boldblue "$line"; done < <(install_summary)
    print_bold "====================================="
    echo ""
}

confirm_install() {
    [ "$ASSUME_YES" = true ] && return 0
    if [ "$USE_WHIPTAIL" = true ]; then
        whiptail --backtitle "$WT_BACK" --title "Step 4 of 4 · Review" --yes-button "Install" --no-button "Cancel" \
            --yesno "$(install_summary)\n\nNothing has been changed yet." 22 74 || { echo "Cancelled. Nothing was changed."; exit 0; }
    else
        print_install_settings
        read -r -p "Install with these settings? [Y/n]: " yn
        case "${yn:-y}" in [Yy]*) ;; *) echo "Cancelled. Nothing was changed."; exit 0 ;; esac
    fi
}

WT_BACK="Rover Robotics ROS 2 setup  |  Ubuntu ${UBUNTU_VERSION:-?}  |  $PLATFORM_DESC  |  ROS 2 $ROS_DISTRO"

# UI helper: use whiptail if available, otherwise fall back to plain read
if command -v whiptail >/dev/null 2>&1 && [ "$ASSUME_YES" != true ]; then
    USE_WHIPTAIL=true
else
    USE_WHIPTAIL=false
fi

ask_yes_no() {
    # Usage: ask_yes_no "Question text" default_yes_or_no result_var_name
    local question="$1"
    local default="$2"   # "yes" or "no"
    local __resultvar="$3"
    local answer

    if [ "$ASSUME_YES" = true ]; then
        answer="$default"
    elif [ "$USE_WHIPTAIL" = true ]; then
        local height=10
        local width=70
        if [ "$default" = "no" ]; then
            whiptail --backtitle "$WT_BACK" --title "Rover Setup" --defaultno --yesno "$question" $height $width
        else
            whiptail --backtitle "$WT_BACK" --title "Rover Setup" --yesno "$question" $height $width
        fi
        local exitstatus=$?
        if [ $exitstatus -eq 0 ]; then
            answer="yes"
        else
            answer="no"
        fi
    else
        # Fallback to CLI
        while true; do
            if [ "$default" = "no" ]; then
                read -r -p "$question [y/N]: " yn
                yn=${yn:-n}
            else
                read -r -p "$question [Y/n]: " yn
                yn=${yn:-y}
            fi
            case "$yn" in
                [Yy]* ) answer="yes"; break ;;
                [Nn]* ) answer="no"; break ;;
                * ) echo "Please answer yes or no." ;;
            esac
        done
    fi

    # sets the caller's variable (named in $3) without eval
    if [ "$answer" = "yes" ]; then
        printf -v "$__resultvar" '%s' true
    else
        printf -v "$__resultvar" '%s' false
    fi
}

select_robot_type() {
    # Honour --robot without prompting.
    if [ -n "$ARG_ROBOT" ]; then
        case "$ARG_ROBOT" in
            mini_2wd|mini|miti_65|miti|zero|pro|max|mega) device_type="$ARG_ROBOT"; return ;;
            *) print_red "Unknown robot type: $ARG_ROBOT"; usage; exit 1 ;;
        esac
    fi

    if [ "$ASSUME_YES" = true ]; then
        print_red "--yes requires --robot TYPE (there is no safe default robot)."
        exit 1
    fi

    if [ "$USE_WHIPTAIL" = true ]; then
        choice=$(
            whiptail --backtitle "$WT_BACK" --title "Step 1 of 4 · Robot" --menu "Which rover is this?\n\nArrow keys to move, Enter to select, Esc to cancel." 20 64 8 \
                "1" "Mini 2WD   ·  2WD, serial" \
                "2" "Mini       ·  4WD, CAN" \
                "3" "MITI 65    ·  4WD, CAN" \
                "4" "MITI       ·  4WD, CAN" \
                "5" "Zero       ·  2WD, serial" \
                "6" "Pro        ·  serial" \
                "7" "MAX        ·  4WD, CAN (13 or 15 inch wheels)" \
                "8" "MEGA       ·  4WD, CAN" \
                3>&1 1>&2 2>&3
        )
        [ $? -ne 0 ] && echo "Cancelled." && exit 1

        case "$choice" in
            1) device_type="mini_2wd" ;;
            2) device_type="mini" ;;
            3) device_type="miti_65" ;;
            4) device_type="miti" ;;
            5) device_type="zero" ;;
            6) device_type="pro" ;;
            7) device_type="max" ;;
            8) device_type="mega" ;;
        esac

    else
        # fallback CLI menu
        while true; do
            echo "Select Rover Type:"
            echo "1) Mini 2WD"
            echo "2) Mini (4WD)"
            echo "3) Miti 65"
            echo "4) Miti"
            echo "5) Zero"
            echo "6) Pro"
            echo "7) Max"
            echo "8) Mega"
            read -r -p "Enter choice: " choice

            case "$choice" in
                1) device_type="mini_2wd"; break ;;
                2) device_type="mini"; break ;;
                3) device_type="miti_65"; break ;;
                4) device_type="miti"; break ;;
                5) device_type="zero"; break ;;
                6) device_type="pro"; break ;;
                7) device_type="max"; break ;;
                8) device_type="mega"; break ;;
                *) echo "Invalid choice." ;;
            esac
        done
    fi
}

# MAX wheel size -> config + URDF. Wrong radius silently scales odometry.
#   13in max_130 (r 0.1651) | 15in max_150 (r 0.1905, upstream default)
# max_65 / max_100 are no longer supported; their configs are gone from the repo.
select_max_variant() {
    max_variant=""

    if [ -n "$ARG_MAXWHEEL" ]; then
        case "$ARG_MAXWHEEL" in
            13|130|max_130)  max_variant="max_130" ;;
            15|150|max_150)  max_variant="max_150" ;;
            *) print_red "Unknown MAX wheel size: $ARG_MAXWHEEL (use 13 or 15)"; exit 1 ;;
        esac
        return
    fi

    if [ "$ASSUME_YES" = true ]; then
        print_red "--yes with --robot max requires --max-wheel (13 or 15)."
        exit 1
    fi

    if [ "$USE_WHIPTAIL" = true ]; then
        choice=$(
            whiptail --backtitle "$WT_BACK" --title "Step 1 of 4 · MAX wheels" --menu "Which wheels are fitted to this MAX?\nThe wrong size scales odometry and speed." 14 66 2 \
                "1" "13 inch   (max_130)" \
                "2" "15 inch   (max_150)" \
                3>&1 1>&2 2>&3
        )
        [ $? -ne 0 ] && echo "Cancelled." && exit 1
        case "$choice" in
            1) max_variant="max_130" ;;
            2) max_variant="max_150" ;;
        esac
    else
        while true; do
            echo "Which wheels are fitted to this MAX?"
            echo "1) 13 inch   (max_130)"
            echo "2) 15 inch   (max_150)"
            read -r -p "Enter choice: " choice
            case "$choice" in
                1) max_variant="max_130"; break ;;
                2) max_variant="max_150"; break ;;
                *) echo "Invalid choice." ;;
            esac
        done
    fi
}

# Upstream's *_teleop.launch.py files include ps5_controller.launch.py (humble and jazzy); patch_teleop_gamepad
# switches them when the robot uses a PS4 pad
select_gamepad() {
    if [ -n "$ARG_GAMEPAD" ]; then
        case "${ARG_GAMEPAD,,}" in
            ps4) gamepad="ps4"; return ;;
            ps5) gamepad="ps5"; return ;;
            *) print_red "Unknown gamepad: $ARG_GAMEPAD (use ps4 or ps5)"; exit 1 ;;
        esac
    fi

    if [ "$ASSUME_YES" = true ]; then
        gamepad="ps5"     # same as upstream, so -y without -g changes nothing
        return
    fi

    if [ "$USE_WHIPTAIL" = true ]; then
        choice=$(
            whiptail --backtitle "$WT_BACK" --title "Step 2 of 4 · Controller" --menu "Which controller will you drive this rover with?" 14 66 2 \
                "1" "PS4 / DualShock 4" \
                "2" "PS5 / DualSense" \
                3>&1 1>&2 2>&3
        )
        [ $? -ne 0 ] && echo "Cancelled." && exit 1
        case "$choice" in
            1) gamepad="ps4" ;;
            2) gamepad="ps5" ;;
        esac
    else
        while true; do
            echo "Which controller will you drive this rover with?"
            echo "1) PS4 / DualShock 4"
            echo "2) PS5 / DualSense"
            read -r -p "Enter choice: " choice
            case "$choice" in
                1) gamepad="ps4"; break ;;
                2) gamepad="ps5"; break ;;
                *) echo "Invalid choice." ;;
            esac
        done
    fi
}

# One checklist; each item installs everything it needs, services and watchdogs included.
select_components() {
    install_service=false
    install_can=$is_can_robot
    install_imu=false
    install_realsense_opt=false
    install_rs_service=false
    install_s2=false
    install_udev=true
    # Fast DDS shared memory has been seen to stop delivering messages on JP6 and JP7
    # Jetsons, which kills the gamepad, so Cyclone is the default where that was measured
    rmw_choice=fastdds
    [ "$IS_TEGRA" = true ] && rmw_choice=cyclone
    install_gps=false

    if [ "$ASSUME_YES" = true ]; then
        :
    elif [ "$USE_WHIPTAIL" = true ]; then
        local items=("SERVICE" "Start the driver at boot" OFF)
        [ "$is_can_robot" = true ] && \
            items+=("CAN" "USB-CAN adapter: bring-up, watchdog, self-test" ON)
        items+=("IMU"        "BNO055 IMU (serial flush before each driver start)" OFF
                "REALSENSE"  "Intel RealSense SDK + ROS wrapper (~45 min on Jetson)" OFF
                "RS_SERVICE" "Start the camera at boot, with USB reset and watchdog" OFF
                "LIDAR"      "RPLIDAR S2 driver" OFF)
        [ "$ROS_DISTRO" = jazzy ] && \
            items+=("GPS" "u-blox GPS driver + service; switch on in accessories.yaml" OFF)
        items+=("UDEV"       "Udev rules for sensors and serial rovers" ON)
        local choices
        choices=$(whiptail --backtitle "$WT_BACK" --title "Step 3 of 4 · Components" --checklist \
            "Choose what to set up. Space selects, Enter confirms.\nEach item installs its own services and watchdogs." \
            20 78 $(( ${#items[@]} / 3 )) "${items[@]}" 3>&1 1>&2 2>&3) \
            || { echo "Cancelled. Nothing was changed."; exit 0; }
        install_can=false
        install_udev=false
        for c in $choices; do
            case "${c//\"/}" in
                SERVICE)    install_service=true ;;
                CAN)        install_can=true ;;
                IMU)        install_imu=true ;;
                REALSENSE)  install_realsense_opt=true ;;
                RS_SERVICE) install_rs_service=true ;;
                LIDAR)      install_s2=true ;;
                GPS)        install_gps=true ;;
                UDEV)       install_udev=true ;;
            esac
        done

        # a radiolist of its own, not a checklist entry: exactly one middleware can be
        # chosen, where a checklist let two be ticked and silently kept the last one
        local rmw_items=(
            "CYCLONE"  "Cyclone DDS; robot keeps working when it loses the network" OFF
            "FASTDDS"  "Fast DDS, the ROS 2 default" OFF)
        [ "$ROS_DISTRO" = jazzy ] && \
            rmw_items+=("ZENOH" "Zenoh; EXPERIMENTAL, adds a router service" OFF)
        local i
        for ((i=0; i<${#rmw_items[@]}; i+=3)); do
            case "${rmw_items[i]}" in
                CYCLONE) [ "$rmw_choice" = cyclone ] && rmw_items[i+2]=ON ;;
                FASTDDS) [ "$rmw_choice" = fastdds ] && rmw_items[i+2]=ON ;;
                ZENOH)   [ "$rmw_choice" = zenoh ]   && rmw_items[i+2]=ON ;;
            esac
        done
        local rmw_pick
        rmw_pick=$(whiptail --backtitle "$WT_BACK" --title "Step 3b of 4 · ROS 2 middleware" --radiolist \
            "Which middleware should ROS 2 use?\nCyclone is preselected on a Jetson: Fast DDS has been seen to stop\ndelivering messages there, which kills the gamepad." \
            15 78 3 "${rmw_items[@]}" 3>&1 1>&2 2>&3) \
            || { echo "Cancelled. Nothing was changed."; exit 0; }
        case "${rmw_pick//\"/}" in
            CYCLONE) rmw_choice=cyclone ;;
            FASTDDS) rmw_choice=fastdds ;;
            ZENOH)   rmw_choice=zenoh ;;
        esac
    else
        ask_yes_no "Start the driver automatically at boot?" no install_service
        [ "$is_can_robot" = true ] && \
            ask_yes_no "Set up the USB-CAN adapter (bring-up service, watchdog, self-test)?" yes install_can
        ask_yes_no "Install the BNO055 IMU (with a serial flush before each driver start)?" no install_imu
        ask_yes_no "Install Intel RealSense support? On a Jetson the SDK build takes ~45 minutes." no install_realsense_opt
        [ "$install_realsense_opt" = true ] && \
            ask_yes_no "Start the camera at boot, with USB reset and a frame watchdog?" yes install_rs_service
        ask_yes_no "Install the RPLIDAR S2 driver?" no install_s2
        [ "$ROS_DISTRO" = jazzy ] && \
            ask_yes_no "Install the u-blox GPS driver and service? It stays off until you set\nactive: true under ublox_gps_node in accessories.yaml." no install_gps
        ask_yes_no "Install the udev rules?" yes install_udev
        local rmw_answer rmw_prompt
        rmw_prompt="Which ROS 2 middleware? cyclone, fastdds"
        [ "$ROS_DISTRO" = jazzy ] && rmw_prompt="$rmw_prompt or zenoh (experimental)"
        while :; do
            printf '%s [%s]: ' "$rmw_prompt" "$rmw_choice"
            read -r rmw_answer || rmw_answer=""
            [ -z "$rmw_answer" ] && break
            case "$rmw_answer" in
                cyclone|fastdds) rmw_choice="$rmw_answer"; break ;;
                zenoh) if [ "$ROS_DISTRO" = jazzy ]; then rmw_choice=zenoh; break
                       else echo "Zenoh is offered on Jazzy only."; fi ;;
                *) echo "Please answer cyclone, fastdds or zenoh." ;;
            esac
        done
    fi

    # command-line flags win over the menu
    [ -n "$ARG_SERVICE" ]    && install_service="$ARG_SERVICE"
    [ -n "$ARG_CAN" ]        && install_can="$ARG_CAN"
    [ -n "$ARG_IMU" ]        && install_imu="$ARG_IMU"
    [ -n "$ARG_REALSENSE" ]  && install_realsense_opt="$ARG_REALSENSE"
    [ -n "$ARG_RS_SERVICE" ] && install_rs_service="$ARG_RS_SERVICE"
    [ -n "$ARG_LIDAR" ]      && install_s2="$ARG_LIDAR"
    [ -n "$ARG_UDEV" ]       && install_udev="$ARG_UDEV"
    [ -n "$ARG_RMW" ]        && rmw_choice="$ARG_RMW"
    [ -n "$ARG_GPS" ]        && install_gps="$ARG_GPS"

    if [ "$install_gps" = true ] && [ "$ROS_DISTRO" != jazzy ]; then
        print_yellow "GPS support is available on the Jazzy branch only; skipping it on $ROS_DISTRO."
        install_gps=false
    fi

    # upstream ships Humble binaries but says it does not test them, and a Humble node
    # and a Jazzy node discover each other and then drop every message between them
    if [ "$rmw_choice" = zenoh ] && [ "$ROS_DISTRO" != jazzy ]; then
        print_yellow "Zenoh is offered on the Jazzy branch only; using Cyclone DDS on $ROS_DISTRO."
        rmw_choice=cyclone
    fi

    [ "$is_can_robot" = true ] || install_can=false
    [ "$install_rs_service" = true ] && install_realsense_opt=true
    [ "$install_realsense_opt" = true ] || install_rs_service=false

    install_jetpack=false
    if [ "$IS_TEGRA" = true ] && [ "$install_realsense_opt" = true ] && ! cuda_present; then
        if [ -n "$ARG_JETPACK" ]; then
            install_jetpack="$ARG_JETPACK"
        elif [ "$ASSUME_YES" != true ]; then
            ask_yes_no "CUDA was not found on this Jetson.\n\nThe RealSense SDK is built on this computer, and with CUDA the camera\nimage processing runs on the GPU instead of the CPU.\n\nInstall NVIDIA JetPack and CUDA first? Large download, about 20 minutes.\nWithout it the SDK is built for the CPU only." yes install_jetpack
        fi
    fi
}

cuda_present() {
    command -v nvcc >/dev/null 2>&1 || [ -x /usr/local/cuda/bin/nvcc ]
}

install_jetpack_cuda() {
    if dpkg -s nvidia-jetpack >/dev/null 2>&1; then
        print_green "  nvidia-jetpack already installed"
    elif apt-cache show nvidia-jetpack >/dev/null 2>&1; then
        print_italic "  installing nvidia-jetpack (large download)..."
        if run_with_progress "Installing nvidia-jetpack" 1200 sudo apt-get install -y nvidia-jetpack; then
            print_green "  nvidia-jetpack installed"
        else
            print_yellow "  nvidia-jetpack did not install; trying CUDA on its own"
        fi
    else
        print_yellow "  nvidia-jetpack is not in apt (L4T apt source missing?); trying CUDA on its own"
    fi
    # JetPack already brings the CUDA runtime; add only the development tools if nvcc is still missing
    if ! cuda_present; then
        run_with_progress "Installing nvidia-cuda-dev" 300 sudo apt-get install -y nvidia-cuda-dev
    fi
    if [ -d /usr/local/cuda/bin ]; then
        if ! grep -q "/usr/local/cuda/bin" ~/.bashrc 2>/dev/null; then
            # single quotes on purpose: .bashrc expands $PATH when it runs
            # shellcheck disable=SC2016
            echo 'export PATH=/usr/local/cuda/bin:$PATH' >> ~/.bashrc
            # shellcheck disable=SC2016
            echo 'export LD_LIBRARY_PATH=/usr/local/cuda/lib64:$LD_LIBRARY_PATH' >> ~/.bashrc
        fi
        export PATH=/usr/local/cuda/bin:$PATH
        export LD_LIBRARY_PATH=/usr/local/cuda/lib64:${LD_LIBRARY_PATH:-}
    fi
    cuda_present
}

# librealsense SDK. Intel ships prebuilt debs for x86 only; there is no arm64
# build in their apt repo, so a Jetson has to build from source (with CUDA when
# available).
_rs_build_deps() {
    for p in libssl-dev libusb-1.0-0-dev libudev-dev libgtk-3-dev libglfw3-dev \
             libgl1-mesa-dev libglu1-mesa-dev at libomp-dev cmake wget; do
        sudo apt-get install -y "$p"
    done
    return 0
}

install_librealsense() {
    if [ "$IS_TEGRA" = true ]; then
        print_italic "  Jetson detected: building librealsense from source"

        if command -v realsense-viewer >/dev/null 2>&1; then
            ask_yes_no "librealsense already appears installed.\nRebuild it (the longest step)?" no rs_rebuild
            # shellcheck disable=SC2154  # rs_rebuild is set by ask_yes_no
            if [ "$rs_rebuild" != true ]; then
                print_green "  keeping the existing librealsense install"
                return 0
            fi
        fi

        print_yellow "  Unplug the RealSense camera before the SDK build."
        if [ "$ASSUME_YES" != true ]; then
            ask_yes_no "Camera unplugged, continue?" yes rs_go
            # shellcheck disable=SC2154  # rs_go is set by ask_yes_no
            [ "$rs_go" != true ] && { print_yellow "  RealSense SDK build skipped"; return 1; }
        fi

        run_with_progress "Installing the SDK build dependencies" 120 _rs_build_deps

        local cuda=off
        # ~/.bashrc only reaches new terminals; this run needs nvcc too, or CMake
        # fails with "Failed to detect a default CUDA architecture"
        if [ -x /usr/local/cuda/bin/nvcc ]; then
            export PATH=/usr/local/cuda/bin:$PATH
            export CUDACXX=/usr/local/cuda/bin/nvcc
        fi
        if command -v nvcc >/dev/null 2>&1; then
            cuda=on
            print_green "  CUDA found, building with CUDA support"
        else
            print_yellow "  CUDA not found, building without it"
        fi

        cd "$HOME" || return 1
        wget -qO libuvc_installation.sh \
            https://github.com/IntelRealSense/librealsense/raw/master/scripts/libuvc_installation.sh || {
            print_red "  Could not download libuvc_installation.sh"; return 1; }

        sed -i "s|cmake \\.\\./.*|cmake ../ -DFORCE_LIBUVC=true -DCMAKE_BUILD_TYPE=release -DBUILD_EXAMPLES=true -DBUILD_GRAPHICAL_EXAMPLES=true -DBUILD_WITH_CUDA=$cuda|" \
            libuvc_installation.sh

        # Intel's script prompts "Remove all RealSense cameras attached" whenever
        # /dev/video* exists, and runs under 'bash -xe'. With stdin closed the
        # read returns EOF and -e kills the build in seconds. With FORCE_LIBUVC
        # the build never touches the kernel uvc driver, so neutralize it.
        sed -i 's|^\([[:space:]]*\)read -p .*|\1true|' libuvc_installation.sh
        if grep -q '^[[:space:]]*read ' libuvc_installation.sh; then
            print_yellow "  libuvc_installation.sh still has a prompt; upstream may have changed"
        fi

        local jobs rs_est
        jobs=$(build_jobs)
        sed -i "s|^make -j[0-9]*\$|make -j$jobs|" libuvc_installation.sh
        if grep -q "^make -j$jobs\$" libuvc_installation.sh; then
            print_italic "  building with $jobs parallel jobs ($(nproc) cores, $(awk '/MemTotal/ {print int($2 / 1048576)}' /proc/meminfo) GB RAM)"
        else
            print_yellow "  could not set the build job count; upstream may have changed"
        fi
        rs_est=$(( 2700 * 2 / jobs )); [ "$rs_est" -lt 600 ] && rs_est=600

        chmod +x ./libuvc_installation.sh
        if run_with_progress "Building librealsense" "$rs_est" ./libuvc_installation.sh; then
            print_green "  librealsense installed. You can plug the camera back in."
        else
            print_red "  librealsense build failed. Verify with: realsense-viewer"
            return 1
        fi
    else
        print_italic "  Non-Jetson: installing prebuilt librealsense packages"

        # The ROS 2 apt repo carries librealsense2 for humble and jazzy on
        # amd64 and is already configured by ros2_installation.sh, so try it
        # first, so no extra keyring and no codename guessing.
        if sudo apt-get install -y "ros-$ROS_DISTRO-librealsense2" >/dev/null 2>&1; then
            print_green "  ros-$ROS_DISTRO-librealsense2 installed from the ROS repo"
            return 0
        fi

        print_yellow "  Not in the ROS repo for $ROS_DISTRO; trying Intel's apt repo"

        local codename
        # shellcheck source=/dev/null
        codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
        sudo mkdir -p /etc/apt/keyrings
        if [ ! -f /etc/apt/keyrings/librealsense.pgp ]; then
            curl -fsSL https://librealsense.intel.com/Debian/librealsense.pgp \
                | sudo tee /etc/apt/keyrings/librealsense.pgp >/dev/null || {
                print_red "  Could not fetch the Intel signing key"; return 1; }
        fi

        echo "deb [signed-by=/etc/apt/keyrings/librealsense.pgp] https://librealsense.intel.com/Debian/apt-repo $codename main" \
            | sudo tee /etc/apt/sources.list.d/librealsense.list >/dev/null

        sudo apt-get update >/dev/null 2>&1
        if sudo apt-get install -y librealsense2-utils librealsense2-dev >/dev/null 2>&1; then
            print_green "  librealsense2 installed from Intel's repo"
        else
            print_red "  Could not install librealsense2 for Ubuntu '$codename'."
            print_red "  Intel does not publish a build for every release. Options:"
            print_red "    - build from source: https://github.com/IntelRealSense/librealsense"
            print_red "    - or use a release Intel supports (jammy)"
            sudo rm -f /etc/apt/sources.list.d/librealsense.list
            sudo apt-get update >/dev/null 2>&1
            return 1
        fi
    fi
    return 0
}

# ROS 2 wrapper. On x86 the prebuilt realsense2-camera package matches the apt
# SDK; on Jetson it has to be built against the source SDK.
install_realsense_ros() {
    if [ "$IS_TEGRA" != true ] && \
       sudo apt-get install -y "ros-$ROS_DISTRO-realsense2-camera" >/dev/null 2>&1; then
        print_green "  ros-$ROS_DISTRO-realsense2-camera installed from apt"
        return 0
    fi

    print_italic "  building realsense-ros in the workspace"
    mkdir -p "$WORKSPACE_DIR/src"
    clone_or_update "$REALSENSE_ROS_REPO" "$REALSENSE_ROS_BRANCH" \
                    "$WORKSPACE_DIR/src/realsense-ros"

    # A workspace build leaves the messages out of /opt, so anything that loads
    # typesupport only from there cannot see the camera's services or actions.
    if sudo apt-get install -y "ros-$ROS_DISTRO-realsense2-camera-msgs" >/dev/null 2>&1; then
        print_green "  ros-$ROS_DISTRO-realsense2-camera-msgs installed system-wide"
    else
        print_yellow "  ros-$ROS_DISTRO-realsense2-camera-msgs unavailable; a client that reads"
        print_yellow "  typesupport only from /opt will not see the camera's services"
    fi
}

create_realsense_service() {
    sudo tee /usr/local/sbin/reset_realsense_usb.sh >/dev/null <<'EOF_RSRESET'
#!/bin/bash
# Power-cycle the RealSense over USB before the camera node starts, to recover
# from the enumeration failures the D435i is prone to. Always exits 0: no
# camera fitted must not stop the service from trying.
for dev in /sys/bus/usb/devices/*/product; do
  if grep -qi "RealSense" "$dev" 2>/dev/null; then
    usb_path=$(dirname "$dev")
    auth_file="${usb_path}/authorized"
    if [ -w "$auth_file" ]; then
      echo 0 > "$auth_file"
      sleep 1
      echo 1 > "$auth_file"
      echo "reset_realsense_usb: power-cycled $(basename "$usb_path")"
    fi
  fi
done
exit 0
EOF_RSRESET
    sudo chmod +x /usr/local/sbin/reset_realsense_usb.sh

    # The unit runs 'sudo -n' as $USER, which fails without a NOPASSWD rule.
    # Scoped to this one script rather than a blanket grant.
    echo "$USER ALL=(root) NOPASSWD: /usr/local/sbin/reset_realsense_usb.sh" \
        | sudo tee /etc/sudoers.d/rover-realsense >/dev/null
    sudo chmod 0440 /etc/sudoers.d/rover-realsense
    if ! sudo visudo -cf /etc/sudoers.d/rover-realsense >/dev/null 2>&1; then
        sudo rm -f /etc/sudoers.d/rover-realsense
        print_yellow "  sudoers drop-in failed validation and was removed;"
        print_yellow "  the service will not be able to reset the camera over USB."
    fi

    sudo tee /etc/systemd/system/rover-realsense.service >/dev/null <<EOF_RSSVC
[Unit]
Description=Intel RealSense camera ROS 2 node
Wants=network-online.target
After=network-online.target
# no burst cap: tripping it would leave the camera down until someone noticed
StartLimitIntervalSec=0

[Service]
Type=simple
User=$USER
Environment=HOME=$HOME
WorkingDirectory=$HOME
# a camera missing at boot never recovers, so let USB enumerate it first
ExecStartPre=/bin/sleep 20
# leading '-' so a missing sudoers rule cannot stop the camera starting at all
ExecStartPre=-/usr/bin/sudo -n /usr/local/sbin/reset_realsense_usb.sh
ExecStart=/bin/bash -c 'source /opt/ros/$ROS_DISTRO/setup.bash && source $WORKSPACE_DIR/install/setup.bash && exec ros2 launch realsense2_camera rs_launch.py'
Restart=always
# every restart re-runs the USB reset, so keep some distance between attempts
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF_RSSVC

    add_ros_env /etc/systemd/system/rover-realsense.service

    create_realsense_watchdog

    sudo systemctl daemon-reload
    sudo systemctl enable rover-realsense.service
    sudo systemctl enable --now realsense-watchdog.timer
}

# The node can stay up while publishing nothing, which systemd cannot see; judge the topic.
create_realsense_watchdog() {
    sudo tee /usr/local/sbin/realsense-probe >/dev/null <<'EOF_RSPROBE'
#!/usr/bin/env python3
# Exit 0 if a frame arrives on the topic within the timeout, else 1.
import sys, time
import rclpy
from rclpy.qos import qos_profile_sensor_data
from sensor_msgs.msg import Image

topic   = sys.argv[1] if len(sys.argv) > 1 else '/camera/camera/color/image_raw'
timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 15.0

rclpy.init(args=None)
node = rclpy.create_node('realsense_probe')
seen = []
# best effort: a reliable subscriber never matches an image publisher
node.create_subscription(Image, topic, lambda _m: seen.append(1),
                         qos_profile_sensor_data)

deadline = time.monotonic() + timeout
while rclpy.ok() and not seen and time.monotonic() < deadline:
    rclpy.spin_once(node, timeout_sec=0.2)

node.destroy_node()
rclpy.shutdown()
sys.exit(0 if seen else 1)
EOF_RSPROBE
    sudo chmod +x /usr/local/sbin/realsense-probe

    sudo tee /usr/sbin/realsense-watchdog >/dev/null <<'EOF_RSWD'
#!/bin/bash
# Restart rover-realsense.service when a RealSense is on USB but no frames arrive.
TOPIC=/camera/camera/color/image_raw
UNIT=rover-realsense.service
PROBE=/usr/local/sbin/realsense-probe
SETTLE=15
WAIT=6

# no camera fitted, or the unit is stopped on purpose: nothing to do
lsusb | grep -qiE '8086:0b[0-9a-f]{2}' || exit 0
systemctl is-active --quiet "$UNIT" || exit 0

# give a fresh start time to open the sensors
since=$(systemctl show "$UNIT" -p ActiveEnterTimestampMonotonic --value)
# seconds in bash arithmetic: mawk's %d saturates at 2^31 and silently disabled this check
now=$(cut -d. -f1 /proc/uptime)
[ -n "$since" ] && [ "$since" -gt 0 ] || exit 0
[ $(( now - since / 1000000 )) -ge "$SETTLE" ] || exit 0

export HOME=RUN_HOME_PLACEHOLDER
# probe with the unit's own ROS env
for kv in $(systemctl show "$UNIT" -p Environment --value); do
    case "$kv" in ROS_*|RMW_*|CYCLONEDDS_*|ZENOH_*) export "$kv" ;; esac
done
source /opt/ros/ROS_DISTRO_PLACEHOLDER/setup.bash >/dev/null 2>&1
source WORKSPACE_PLACEHOLDER/install/setup.bash   >/dev/null 2>&1

"$PROBE" "$TOPIC" "$WAIT" && exit 0
sleep 3
"$PROBE" "$TOPIC" "$WAIT" && exit 0

echo "realsense-watchdog: no frame on $TOPIC across two ${WAIT}s probes; restarting $UNIT"
systemctl restart "$UNIT"
EOF_RSWD
    sudo sed -i "s|RUN_HOME_PLACEHOLDER|$HOME|; s|ROS_DISTRO_PLACEHOLDER|$ROS_DISTRO|; s|WORKSPACE_PLACEHOLDER|$WORKSPACE_DIR|" \
        /usr/sbin/realsense-watchdog
    sudo chmod +x /usr/sbin/realsense-watchdog

    sudo tee /etc/systemd/system/realsense-watchdog.service >/dev/null <<'EOF_RSWDSVC'
[Unit]
Description=Restart rover-realsense.service if the camera has stopped publishing
After=rover-realsense.service

[Service]
Type=oneshot
TimeoutStartSec=120
ExecStart=/usr/sbin/realsense-watchdog
EOF_RSWDSVC

    sudo tee /etc/systemd/system/realsense-watchdog.timer >/dev/null <<'EOF_RSWDTMR'
[Unit]
Description=Periodically verify the RealSense is publishing frames

[Timer]
OnBootSec=20
OnUnitActiveSec=20
AccuracySec=1
Unit=realsense-watchdog.service

[Install]
WantedBy=timers.target
EOF_RSWDTMR
}

# Flushes the BNO055 UART before each driver start, so a desynced port cannot sustain a restart loop.
create_bno055_reset() {
    sudo tee /usr/local/sbin/reset_bno055_usb.sh >/dev/null <<'EOF_IMURESET'
#!/bin/bash
# Flush the BNO055 serial port; power-cycle its FT232H only if the port is missing.
# Always exits 0 so the driver still starts without an IMU.
PORT=/dev/bno055

if [ -e "$PORT" ]; then
  python3 - "$PORT" <<'PY' 2>/dev/null || true
import os, sys, termios, time
try:
    fd = os.open(sys.argv[1], os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
except OSError:
    sys.exit(0)
try:
    termios.tcflush(fd, termios.TCIOFLUSH)
    time.sleep(0.2)
    try:
        while os.read(fd, 4096):
            pass
    except OSError:
        pass
    termios.tcflush(fd, termios.TCIOFLUSH)
    print("reset_bno055_usb: flushed %s" % sys.argv[1])
finally:
    os.close(fd)
PY
  exit 0
fi

for idv in /sys/bus/usb/devices/*/idVendor; do
  dev="${idv%/idVendor}"
  [ "$(cat "$idv" 2>/dev/null)" = "0403" ] || continue
  [ "$(cat "$dev/idProduct" 2>/dev/null)" = "6014" ] || continue
  auth="$dev/authorized"
  if [ -w "$auth" ]; then
    echo 0 > "$auth"; sleep 1
    echo 1 > "$auth"
    echo "reset_bno055_usb: power-cycled FT232H at $(basename "$dev")"
    command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=5
    sleep 2   # BNO055 needs time to boot before the node opens it
  fi
done
exit 0
EOF_IMURESET
    sudo chmod +x /usr/local/sbin/reset_bno055_usb.sh

    echo "$USER ALL=(root) NOPASSWD: /usr/local/sbin/reset_bno055_usb.sh" \
        | sudo tee /etc/sudoers.d/rover-bno055 >/dev/null
    sudo chmod 0440 /etc/sudoers.d/rover-bno055
    if ! sudo visudo -cf /etc/sudoers.d/rover-bno055 >/dev/null 2>&1; then
        sudo rm -f /etc/sudoers.d/rover-bno055
        print_yellow "  sudoers drop-in failed validation and was removed;"
        print_yellow "  the driver will start without flushing the IMU port."
    fi
}

# The IMU gets its own service, like the GPS: a wedged sensor must not stop the robot driving,
# and every restart then re-flushes or re-enumerates its USB bridge on the way back up.
create_bno055_service() {
    local accessories="$WORKSPACE_DIR/install/roverrobotics_driver/share/roverrobotics_driver/config/accessories.yaml"

    sudo tee /usr/local/sbin/rover-imu-active >/dev/null <<EOF_IMUACTIVE
#!/usr/bin/env python3
# Exit 0 if bno055 is set active in the installed accessories.yaml, else 1.
import sys
import time
import yaml
try:
    with open('$accessories') as f:
        cfg = yaml.safe_load(f) or {}
except OSError:
    sys.exit(1)
imu = (cfg.get('bno055') or {}).get('ros__parameters') or {}
if imu.get('active', False) is True:
    sys.exit(0)
print('rover-bno055: IMU is off (active: false under bno055 in accessories.yaml)')
# systemd 249 (Jammy) has no restart backoff, so without this pause a switched-off
# sensor is skipped and retried every 3 s forever. --no-wait is for callers that
# only want the answer, like imu-watchdog.
if '--no-wait' not in sys.argv:
    time.sleep(30)
sys.exit(1)
EOF_IMUACTIVE
    sudo chmod +x /usr/local/sbin/rover-imu-active

    sudo tee /etc/systemd/system/rover-bno055.service >/dev/null <<EOF_IMUSVC
[Unit]
Description=BNO055 IMU ROS 2 node
Wants=network-online.target
# ordering only: no PartOf, so a driver restart does not bounce the IMU and an IMU
# problem never reaches the driver
After=network-online.target roverrobotics.service
# never give up: the IMU can wedge or be unplugged and come back
StartLimitIntervalSec=0

[Service]
Type=simple
User=$USER
Environment=HOME=$HOME
WorkingDirectory=$HOME
ExecCondition=/usr/local/sbin/rover-imu-active
# flush the port, or re-enumerate the FT232H if the port is gone, before every start
ExecStartPre=-/usr/bin/sudo -n /usr/local/sbin/reset_bno055_usb.sh
# the bridge may enumerate late at boot or after the reset
ExecStartPre=/bin/bash -c 'for i in \$(seq 30); do [ -e /dev/bno055 ] && exit 0; sleep 1; done; echo "rover-bno055: /dev/bno055 not found"; exit 1'
ExecStart=/bin/bash -c 'source /opt/ros/$ROS_DISTRO/setup.bash && source $WORKSPACE_DIR/install/setup.bash && exec ros2 launch roverrobotics_driver imu.launch.py'
Restart=always
# a missing sensor backs off through the 30 s device wait below, not through
# RestartSteps/RestartMaxDelaySec, which systemd 249 on Jammy ignores
RestartSec=3
KillMode=mixed
KillSignal=SIGINT
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
EOF_IMUSVC

    add_ros_env /etc/systemd/system/rover-bno055.service
}

# The node can stay up while publishing nothing, which systemd cannot see; judge the topic.
create_bno055_watchdog() {
    sudo tee /usr/local/sbin/imu-probe >/dev/null <<'EOF_IMUPROBE'
#!/usr/bin/env python3
# Exit 0 if an IMU sample arrives on the topic within the timeout, else 1.
import sys, time
import rclpy
from rclpy.qos import qos_profile_sensor_data
from sensor_msgs.msg import Imu

topic   = sys.argv[1] if len(sys.argv) > 1 else '/imu/data'
timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 6.0

rclpy.init(args=None)
node = rclpy.create_node('imu_probe')
seen = []
# best effort: the IMU driver publishes with sensor data QoS
node.create_subscription(Imu, topic, lambda _m: seen.append(1),
                         qos_profile_sensor_data)

deadline = time.monotonic() + timeout
while rclpy.ok() and not seen and time.monotonic() < deadline:
    rclpy.spin_once(node, timeout_sec=0.2)

node.destroy_node()
rclpy.shutdown()
sys.exit(0 if seen else 1)
EOF_IMUPROBE
    sudo chmod +x /usr/local/sbin/imu-probe

    sudo tee /usr/sbin/imu-watchdog >/dev/null <<'EOF_IMUWD'
#!/bin/bash
# Restart rover-bno055.service when the IMU topic goes quiet, and say so plainly when
# software has run out of options. Overridable by env for testing.
TOPIC=${IMU_TOPIC:-/imu/data}
UNIT=${IMU_UNIT:-rover-bno055.service}
PROBE=/usr/local/sbin/imu-probe
SETTLE=${IMU_SETTLE:-45}
WAIT=${IMU_WAIT:-6}
# consecutive failed cycles before we stop blaming software
ATTEMPTS=${IMU_ATTEMPTS:-5}
STATE=${IMU_STATE:-/run/rover-imu-watchdog.fails}
FLAG=${IMU_FLAG:-/run/rover-imu-unrecoverable}
# the flag above is in /run, which is cleared by a reboot, and so is the journal's memory
# of why: this file is the record that survives the power cycle the escalation asks for
EVENTS=${IMU_EVENTS:-/var/log/rover-imu-events.log}

note() {
    printf '%s %s\n' "$(date -Is)" "$1" >> "$EVENTS" 2>/dev/null || return 0
    # one line an event, but never let it grow without limit
    if [ "$(wc -l < "$EVENTS" 2>/dev/null || echo 0)" -gt 400 ]; then
        tail -n 200 "$EVENTS" > "$EVENTS.tmp" 2>/dev/null &&
            mv "$EVENTS.tmp" "$EVENTS" 2>/dev/null
    fi
}

# switched off in accessories.yaml: nothing to do
/usr/local/sbin/rover-imu-active --no-wait >/dev/null 2>&1 || exit 0
# 'activating' counts: with the sensor missing the unit never leaves its device wait,
# and that is exactly when the bridge needs reporting
case "$(systemctl is-active "$UNIT")" in
    active|activating) ;;
    *) exit 0 ;;
esac

# a bridge missing from the USB bus is conclusive whenever it happens, including a boot
# with no IMU attached, where the unit never reaches active and so has no timestamp to
# measure against: say so once, and no restart can help
if ! lsusb | grep -qi '0403:6014'; then
    if [ ! -e "$FLAG" ]; then
        echo "imu-watchdog: FT232H 0403:6014 is not on the USB bus; the IMU bridge or its cable needs attention, a restart cannot fix this"
        date -Is > "$FLAG"
        note "UNRECOVERABLE: FT232H 0403:6014 not on the USB bus; bridge or cable needs attention"
    fi
    exit 0
fi

# past here the topic is judged, so do not judge a start that is still coming up
since=$(systemctl show "$UNIT" -p ActiveEnterTimestampMonotonic --value)
# seconds in bash arithmetic: mawk's %d saturates at 2^31 and silently disabled this check
now=$(cut -d. -f1 /proc/uptime)
[ -n "$since" ] && [ "$since" -gt 0 ] || exit 0
[ $(( now - since / 1000000 )) -ge "$SETTLE" ] || exit 0

export HOME=RUN_HOME_PLACEHOLDER
# probe with the unit's own ROS env
for kv in $(systemctl show "$UNIT" -p Environment --value); do
    case "$kv" in ROS_*|RMW_*|CYCLONEDDS_*|ZENOH_*) export "$kv" ;; esac
done
source /opt/ros/ROS_DISTRO_PLACEHOLDER/setup.bash >/dev/null 2>&1
source WORKSPACE_PLACEHOLDER/install/setup.bash   >/dev/null 2>&1

for try in 1 2; do
    if "$PROBE" "$TOPIC" "$WAIT"; then
        if [ -e "$FLAG" ] || [ -e "$STATE" ]; then
            note "recovered: $TOPIC publishing again after $(cat "$STATE" 2>/dev/null || echo 0) failed cycle(s)"
        fi
        rm -f "$STATE" "$FLAG"
        exit 0
    fi
    [ "$try" = 1 ] && sleep 3
done

fails=$(( $(cat "$STATE" 2>/dev/null || echo 0) + 1 ))
echo "$fails" > "$STATE"

echo "imu-watchdog: nothing on $TOPIC across two ${WAIT}s probes (failed cycle $fails); restarting $UNIT"
systemctl restart "$UNIT"

if [ "$fails" -ge "$ATTEMPTS" ] && [ ! -e "$FLAG" ]; then
    echo "imu-watchdog: IMU still quiet after $fails recovery cycles; it needs its power removed (a USB re-enumeration cannot reset a latched sensor)"
    date -Is > "$FLAG"
    note "UNRECOVERABLE: still quiet after $fails recovery cycles; the sensor needs its power removed"
fi
exit 0
EOF_IMUWD
    sudo sed -i "s|RUN_HOME_PLACEHOLDER|$HOME|; s|ROS_DISTRO_PLACEHOLDER|$ROS_DISTRO|; s|WORKSPACE_PLACEHOLDER|$WORKSPACE_DIR|" \
        /usr/sbin/imu-watchdog
    sudo chmod +x /usr/sbin/imu-watchdog

    sudo tee /etc/systemd/system/imu-watchdog.service >/dev/null <<'EOF_IMUWDSVC'
[Unit]
Description=Recover the BNO055 if the IMU has stopped publishing
After=rover-bno055.service

[Service]
Type=oneshot
TimeoutStartSec=120
ExecStart=/usr/sbin/imu-watchdog
EOF_IMUWDSVC

    sudo tee /etc/systemd/system/imu-watchdog.timer >/dev/null <<'EOF_IMUWDTMR'
[Unit]
Description=Periodically verify the IMU is publishing

[Timer]
OnBootSec=60
OnUnitActiveSec=30
AccuracySec=1
Unit=imu-watchdog.service

[Install]
WantedBy=timers.target
EOF_IMUWDTMR
}

# ROS_DOMAIN_ID: the flag, else the one already in ~/.bashrc, else ask (empty = ROS default 0)
select_domain_id() {
    local existing
    existing=$(grep -oE '^export ROS_DOMAIN_ID=[0-9]+' ~/.bashrc 2>/dev/null | tail -1 | cut -d= -f2)
    ros_domain_id="$existing"
    if [ -n "$ARG_DOMAIN" ]; then
        ros_domain_id="$ARG_DOMAIN"
        return
    fi
    [ "$ASSUME_YES" = true ] && return
    local answer
    while true; do
        if [ "$USE_WHIPTAIL" = true ]; then
            answer=$(whiptail --backtitle "$WT_BACK" --title "ROS_DOMAIN_ID" --inputbox \
"ROS_DOMAIN_ID keeps this robot's ROS traffic apart from other robots on the
same network. Use a different number (0-101) for each robot.

Leave empty for the ROS default (0)." 13 72 "$existing" 3>&1 1>&2 2>&3) \
                || { echo "Cancelled. Nothing was changed."; exit 0; }
        else
            read -r -p "ROS_DOMAIN_ID for this robot, 0-101 (empty = ROS default)${existing:+ [$existing]}: " answer
            answer=${answer:-$existing}
        fi
        if [ -z "$answer" ] || valid_domain_id "$answer"; then
            ros_domain_id="$answer"
            return
        fi
        [ "$USE_WHIPTAIL" = true ] || echo "Please enter a number from 0 to 101, or leave it empty."
    done
}

setup_domain_id() {
    # replace, so a re-run never leaves two different values behind
    sed -i '/^export ROS_DOMAIN_ID=/d' ~/.bashrc
    echo "export ROS_DOMAIN_ID=$ros_domain_id" >> ~/.bashrc
    sudo sed -i '/^ROS_DOMAIN_ID=/d' /etc/environment
    echo "ROS_DOMAIN_ID=$ros_domain_id" | sudo tee -a /etc/environment >/dev/null
    ros2 daemon stop >/dev/null 2>&1
    return 0
}

# Same DDS and domain in every service, or their nodes cannot see each other
add_ros_env() {
    local unit="$1"
    if [ "$rmw_choice" = cyclone ]; then
        sudo sed -i "/^Environment=HOME=/a Environment=CYCLONEDDS_URI=file://$CYCLONE_XML" "$unit"
        sudo sed -i '/^Environment=HOME=/a Environment=RMW_IMPLEMENTATION=rmw_cyclonedds_cpp' "$unit"
    elif [ "$rmw_choice" = zenoh ]; then
        sudo sed -i "/^Environment=HOME=/a Environment=ZENOH_SESSION_CONFIG_URI=$ZENOH_SESSION_JSON" "$unit"
        # wait for the router instead of starting blind: a node that wins the race warns
        # once, runs, and then only finds the rest of the graph if gossip reaches it
        sudo sed -i "/^Environment=HOME=/a Environment=ZENOH_ROUTER_CHECK_ATTEMPTS=$ZENOH_ROUTER_WAIT" "$unit"
        sudo sed -i '/^Environment=HOME=/a Environment=RMW_IMPLEMENTATION=rmw_zenoh_cpp' "$unit"
        # no router, no discovery, so every unit is ordered after it
        sudo sed -i '/^Description=/a After=rover-zenohd.service\nWants=rover-zenohd.service' "$unit"
    fi
    [ -n "$ros_domain_id" ] && \
        sudo sed -i "/^Environment=HOME=/a Environment=ROS_DOMAIN_ID=$ros_domain_id" "$unit"
    return 0
}

install_gps_driver() {
    try_install_package "ros-$ROS_DISTRO-ublox-gps" || return 1
    # settings live in accessories.yaml; hold the driver so an upgrade cannot change how it reads them
    sudo apt-mark hold "ros-$ROS_DISTRO-ublox-gps" >/dev/null
    return 0
}

create_gps_service() {
    local accessories="$WORKSPACE_DIR/install/roverrobotics_driver/share/roverrobotics_driver/config/accessories.yaml"

    # ExecCondition: exit 0 runs the GPS, 1 skips the service without a failure or a restart
    sudo tee /usr/local/sbin/rover-gps-active >/dev/null <<EOF_GPSACTIVE
#!/usr/bin/env python3
# Exit 0 if ublox_gps_node is set active in the installed accessories.yaml, else 1.
import sys
import time
import yaml
try:
    with open('$accessories') as f:
        cfg = yaml.safe_load(f) or {}
except OSError:
    sys.exit(1)
gps = (cfg.get('ublox_gps_node') or {}).get('ros__parameters') or {}
if gps.get('active', False) is True:
    sys.exit(0)
print('rover-ublox: GPS is off (active: false under ublox_gps_node in accessories.yaml)')
# systemd 249 (Jammy) has no restart backoff, so without this pause a switched-off
# receiver is skipped and retried every 3 s forever
time.sleep(30)
sys.exit(1)
EOF_GPSACTIVE
    sudo chmod +x /usr/local/sbin/rover-gps-active

    sudo tee /usr/local/sbin/reset_ublox_usb.sh >/dev/null <<'EOF_GPSRESET'
#!/bin/bash
# Power-cycle the u-blox receiver over USB before the driver starts, so a wedged
# receiver gets a clean start. Always exits 0: no receiver must not stop the service.
for dev in /sys/bus/usb/devices/*; do
  [ "$(cat "$dev/idVendor" 2>/dev/null)" = "1546" ] || continue
  if [ -w "$dev/authorized" ]; then
    echo 0 > "$dev/authorized"
    sleep 1
    echo 1 > "$dev/authorized"
    echo "reset_ublox_usb: power-cycled $(basename "$dev")"
  fi
done
exit 0
EOF_GPSRESET
    sudo chmod +x /usr/local/sbin/reset_ublox_usb.sh

    echo "$USER ALL=(root) NOPASSWD: /usr/local/sbin/reset_ublox_usb.sh" \
        | sudo tee /etc/sudoers.d/rover-ublox >/dev/null
    sudo chmod 0440 /etc/sudoers.d/rover-ublox
    if ! sudo visudo -cf /etc/sudoers.d/rover-ublox >/dev/null 2>&1; then
        sudo rm -f /etc/sudoers.d/rover-ublox
        print_yellow "  sudoers drop-in failed validation and was removed;"
        print_yellow "  the service will not be able to reset the GPS over USB."
    fi

    sudo tee /etc/systemd/system/rover-ublox.service >/dev/null <<EOF_GPSSVC
[Unit]
Description=u-blox GPS ROS 2 node
Wants=network-online.target
After=network-online.target
# never give up: a GPS can be unplugged for hours and plugged back in
StartLimitIntervalSec=0

[Service]
Type=simple
User=$USER
Environment=HOME=$HOME
WorkingDirectory=$HOME
ExecCondition=/usr/local/sbin/rover-gps-active
ExecStartPre=-/usr/bin/sudo -n /usr/local/sbin/reset_ublox_usb.sh
# the receiver may enumerate late at boot or after the reset
ExecStartPre=/bin/bash -c 'for i in \$(seq 30); do [ -e /dev/ublox-gps ] && exit 0; sleep 1; done; echo "rover-ublox: /dev/ublox-gps not found"; exit 1'
ExecStart=/bin/bash -c 'source /opt/ros/$ROS_DISTRO/setup.bash && source $WORKSPACE_DIR/install/setup.bash && exec ros2 launch roverrobotics_driver gps.launch.py'
Restart=always
# a missing receiver backs off through the 30 s device wait below, not through
# RestartSteps/RestartMaxDelaySec, which systemd 249 on Jammy ignores
RestartSec=3
KillMode=mixed
KillSignal=SIGINT
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
EOF_GPSSVC
    add_ros_env /etc/systemd/system/rover-ublox.service

    # start the GPS as soon as the receiver is plugged in
    sudo tee /etc/udev/rules.d/56-rover-ublox.rules >/dev/null <<'EOF_GPSUDEV'
# Start rover-ublox.service when the u-blox receiver appears (installed by setup_rover.sh --with-gps)
ACTION=="add", SUBSYSTEM=="tty", ATTRS{idVendor}=="1546", ATTRS{idProduct}=="01a9", TAG+="systemd", ENV{SYSTEMD_WANTS}+="rover-ublox.service"
EOF_GPSUDEV
    sudo udevadm control --reload-rules >/dev/null 2>&1

    create_gps_watchdog

    sudo systemctl daemon-reload
    sudo systemctl enable rover-ublox.service
    sudo systemctl enable --now gps-watchdog.timer
}

# The driver can stay up while publishing nothing, which systemd cannot see; judge /fix.
create_gps_watchdog() {
    sudo tee /usr/local/sbin/gps-probe >/dev/null <<'EOF_GPSPROBE'
#!/usr/bin/env python3
# Exit 0 if a message arrives on the topic within the timeout, else 1. Any fix status
# counts: no satellite fix is not a fault a restart can cure.
import sys, time
import rclpy
from rclpy.qos import qos_profile_sensor_data
from sensor_msgs.msg import NavSatFix

topic   = sys.argv[1] if len(sys.argv) > 1 else '/fix'
timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 8.0

rclpy.init(args=None)
node = rclpy.create_node('gps_probe')
seen = []
node.create_subscription(NavSatFix, topic, lambda _m: seen.append(1), qos_profile_sensor_data)

deadline = time.monotonic() + timeout
while rclpy.ok() and not seen and time.monotonic() < deadline:
    rclpy.spin_once(node, timeout_sec=0.2)

node.destroy_node()
rclpy.shutdown()
sys.exit(0 if seen else 1)
EOF_GPSPROBE
    sudo chmod +x /usr/local/sbin/gps-probe

    sudo tee /usr/sbin/gps-watchdog >/dev/null <<'EOF_GPSWD'
#!/bin/bash
# Restart rover-ublox.service when the GPS driver runs but /fix has gone silent.
TOPIC=/fix
UNIT=rover-ublox.service
PROBE=/usr/local/sbin/gps-probe
SETTLE=20
WAIT=8

# GPS switched off, stopped on purpose, or still starting: nothing to do
systemctl is-active --quiet "$UNIT" || exit 0
since=$(systemctl show "$UNIT" -p ActiveEnterTimestampMonotonic --value)
# seconds in bash arithmetic: mawk's %d saturates at 2^31 and silently disabled this check
now=$(cut -d. -f1 /proc/uptime)
[ -n "$since" ] && [ "$since" -gt 0 ] || exit 0
[ $(( now - since / 1000000 )) -ge "$SETTLE" ] || exit 0

export HOME=RUN_HOME_PLACEHOLDER
# probe with the unit's own ROS env
for kv in $(systemctl show "$UNIT" -p Environment --value); do
    case "$kv" in ROS_*|RMW_*|CYCLONEDDS_*|ZENOH_*) export "$kv" ;; esac
done
source /opt/ros/ROS_DISTRO_PLACEHOLDER/setup.bash >/dev/null 2>&1
source WORKSPACE_PLACEHOLDER/install/setup.bash   >/dev/null 2>&1

"$PROBE" "$TOPIC" "$WAIT" && exit 0
sleep 3
"$PROBE" "$TOPIC" "$WAIT" && exit 0

echo "gps-watchdog: no message on $TOPIC across two ${WAIT}s probes; restarting $UNIT"
systemctl restart "$UNIT"
EOF_GPSWD
    sudo sed -i "s|RUN_HOME_PLACEHOLDER|$HOME|; s|ROS_DISTRO_PLACEHOLDER|$ROS_DISTRO|; s|WORKSPACE_PLACEHOLDER|$WORKSPACE_DIR|" \
        /usr/sbin/gps-watchdog
    sudo chmod +x /usr/sbin/gps-watchdog

    sudo tee /etc/systemd/system/gps-watchdog.service >/dev/null <<'EOF_GPSWDSVC'
[Unit]
Description=Restart rover-ublox.service if the GPS has stopped publishing
After=rover-ublox.service

[Service]
Type=oneshot
TimeoutStartSec=120
ExecStart=/usr/sbin/gps-watchdog
EOF_GPSWDSVC

    sudo tee /etc/systemd/system/gps-watchdog.timer >/dev/null <<'EOF_GPSWDTMR'
[Unit]
Description=Periodically verify the GPS is publishing

[Timer]
OnBootSec=60
OnUnitActiveSec=30
AccuracySec=1
Unit=gps-watchdog.service

[Install]
WantedBy=timers.target
EOF_GPSWDTMR
}

CYCLONE_XML=/etc/cyclonedds/rover.xml
ZENOH_DIR=/etc/zenoh
ZENOH_SESSION_JSON=$ZENOH_DIR/rover_session.json5
ZENOH_ROUTER_JSON=$ZENOH_DIR/rover_router.json5
# how long a node waits for the router at startup, one attempt a second
ZENOH_ROUTER_WAIT=30

# The robot's real network ports: WiFi and Ethernet with a device behind them, not
# bridges, Docker, CAN or the Jetson's USB gadget ports (usb0/usb1)
network_interfaces() {
    local d n drv
    for d in /sys/class/net/*; do
        n=$(basename "$d")
        [ "$(cat "$d/type" 2>/dev/null)" = 1 ] || continue
        [ -e "$d/device" ] || continue
        drv=$(basename "$(readlink "$d/device/driver" 2>/dev/null)" 2>/dev/null)
        case "$drv" in configfs-gadget*|g_ether) continue ;; esac
        echo "$n"
    done
}

# Same-computer ROS traffic goes over loopback, which never goes away, so the pad and the
# driver keep talking when the robot leaves the network. WiFi and Ethernet are optional extras
# for laptops on the network: used when present, never required. Without this Cyclone binds
# everything to the WiFi address and all ROS traffic stops the moment WiFi drops.
write_cyclone_config() {
    local n
    sudo mkdir -p "$(dirname "$CYCLONE_XML")"
    {
        echo '<?xml version="1.0" encoding="UTF-8" ?>'
        echo '<!-- written by setup_rover.sh; re-run it after adding a network port -->'
        echo '<CycloneDDS xmlns="https://cdds.io/config">'
        echo '  <Domain Id="any">'
        echo '    <General>'
        echo '      <Interfaces>'
        echo '        <NetworkInterface name="lo" multicast="true"/>'
        for n in $(network_interfaces); do
            echo "        <NetworkInterface name=\"$n\" presence_required=\"false\"/>"
        done
        echo '      </Interfaces>'
        echo '    </General>'
        echo '  </Domain>'
        echo '</CycloneDDS>'
    } | sudo tee "$CYCLONE_XML" >/dev/null

    # Linux leaves multicast off on loopback; Cyclone discovery on lo needs it, at every boot
    sudo tee /etc/systemd/system/lo-multicast.service >/dev/null <<'EOF_LOMC'
[Unit]
Description=Enable multicast on loopback for ROS 2 (Cyclone DDS)
DefaultDependencies=no
Before=network-pre.target roverrobotics.service rover-realsense.service rover-ublox.service
Wants=network-pre.target

[Service]
Type=oneshot
ExecStart=/usr/sbin/ip link set lo multicast on
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF_LOMC
    sudo systemctl daemon-reload
    sudo systemctl enable --now lo-multicast.service >/dev/null 2>&1
}

# Services that run ROS nodes and get their middleware and domain from add_ros_env. The
# watchdogs copy theirs from these units, so they follow automatically.
ROS_ENV_UNITS=(roverrobotics.service rover-bno055.service rover-realsense.service rover-ublox.service)

# A re-run that changes the middleware or the domain must reach the services that are
# already installed, not only ~/.bashrc: units are only rewritten when their option is
# chosen again, so without this a robot keeps the old middleware in its services and
# stops seeing the terminals.
refresh_unit_ros_env() {
    local name unit refreshed=()
    for name in "${ROS_ENV_UNITS[@]}"; do
        unit="/etc/systemd/system/$name"
        [ -f "$unit" ] || continue
        sudo sed -i -e '/^Environment=RMW_IMPLEMENTATION=/d' -e '/^Environment=CYCLONEDDS_URI=/d' \
                    -e '/^Environment=ZENOH_SESSION_CONFIG_URI=/d' -e '/^Environment=ZENOH_ROUTER_CHECK_ATTEMPTS=/d' \
                    -e '/^Environment=ROS_DOMAIN_ID=/d' \
                    -e '/^After=rover-zenohd.service$/d' -e '/^Wants=rover-zenohd.service$/d' "$unit"
        add_ros_env "$unit"
        refreshed+=("$name")
    done
    # the router only matters while the services use Zenoh
    if [ "$rmw_choice" != zenoh ] && systemctl is-enabled --quiet rover-zenohd.service 2>/dev/null; then
        sudo systemctl disable --now rover-zenohd.service >/dev/null 2>&1
        print_italic "  rover-zenohd.service stopped and disabled (not using Zenoh)"
    fi
    if [ ${#refreshed[@]} -gt 0 ]; then
        sudo systemctl daemon-reload
        print_green "  Middleware and ROS_DOMAIN_ID updated in: ${refreshed[*]}"
    fi
    return 0
}

# One middleware's variables in ~/.bashrc and /etc/environment, and never two.
# A `grep -q "^RMW_IMPLEMENTATION="` guard read any existing value as "already done",
# so a second run with a different middleware left the two files disagreeing, and
# switching back to Fast DDS never removed anything.
clear_rmw_env() {
    sed -i '/^export RMW_IMPLEMENTATION=/d;/^export CYCLONEDDS_URI=/d' ~/.bashrc 2>/dev/null
    sed -i '/^export ZENOH_SESSION_CONFIG_URI=/d;/^export ZENOH_ROUTER_CONFIG_URI=/d' ~/.bashrc 2>/dev/null
    sudo sed -i '/^RMW_IMPLEMENTATION=/d;/^CYCLONEDDS_URI=/d' /etc/environment
    sudo sed -i '/^ZENOH_SESSION_CONFIG_URI=/d;/^ZENOH_ROUTER_CONFIG_URI=/d' /etc/environment
}

# /etc/environment is read by PAM and ~/.bashrc only by interactive shells, so both
# are written; the services get theirs from add_ros_env
set_rmw_env() {
    local shell_lines=("$@")
    local line
    clear_rmw_env
    for line in "${shell_lines[@]}"; do
        echo "export $line" >> ~/.bashrc
        echo "$line" | sudo tee -a /etc/environment >/dev/null
    done
    ros2 daemon stop >/dev/null 2>&1
}

# Cyclone writes a loopback config and needs multicast on lo; the other two do not,
# so a switch away from Cyclone takes that unit back off the robot
drop_lo_multicast() {
    [ -f /etc/systemd/system/lo-multicast.service ] || return 0
    sudo systemctl disable --now lo-multicast.service >/dev/null 2>&1
    sudo rm -f /etc/systemd/system/lo-multicast.service
    sudo systemctl daemon-reload
}

setup_cyclone() {
    try_install_package "ros-$ROS_DISTRO-rmw-cyclonedds-cpp" || return 1
    write_cyclone_config
    # every login shell and every service must agree, or nodes do not see each other
    set_rmw_env "RMW_IMPLEMENTATION=rmw_cyclonedds_cpp" "CYCLONEDDS_URI=file://$CYCLONE_XML"
    return 0
}

setup_fastdds() {
    drop_lo_multicast
    # back to the ROS 2 default, which is what an unset RMW_IMPLEMENTATION means
    clear_rmw_env
    ros2 daemon stop >/dev/null 2>&1
    return 0
}

# The shipped defaults already keep a node's own traffic on loopback, which is what
# /etc/cyclonedds/rover.xml had to be written to achieve. Two things are not left to
# them: the stock router listens on IPv6 ANY and dies on a box with IPv6 off, and
# "localhost" would make discovery depend on /etc/hosts resolving at boot.
write_zenoh_config() {
    sudo mkdir -p "$ZENOH_DIR"
    {
        echo '{'
        echo '  mode: "router",'
        echo '  listen: { endpoints: ["tcp/127.0.0.1:7447"] },'
        echo '  connect: { endpoints: [] },'
        echo '  scouting: { multicast: { enabled: false }, gossip: { enabled: true } },'
        echo '}'
    } | sudo tee "$ZENOH_ROUTER_JSON" >/dev/null
    {
        echo '{'
        echo '  mode: "peer",'
        echo '  connect: { endpoints: ["tcp/127.0.0.1:7447"] },'
        echo '  listen: { endpoints: ["tcp/127.0.0.1:0"] },'
        echo '  scouting: { multicast: { enabled: false }, gossip: { enabled: true } },'
        echo '}'
    } | sudo tee "$ZENOH_SESSION_JSON" >/dev/null
}

# rmw_zenohd has no RPATH and finds its own share directory through the ament index,
# so it has to start from a shell that sourced the ROS setup, like the driver wrapper
create_zenohd_service() {
    cat << EOF_ZENOHD | sudo tee /usr/sbin/rover-zenohd >/dev/null
#!/bin/bash
source /opt/ros/$ROS_DISTRO/setup.bash
export ZENOH_ROUTER_CONFIG_URI=$ZENOH_ROUTER_JSON
exec ros2 run rmw_zenoh_cpp rmw_zenohd
EOF_ZENOHD
    sudo chmod +x /usr/sbin/rover-zenohd

    cat << EOF_ZENOHDSVC | sudo tee /etc/systemd/system/rover-zenohd.service >/dev/null
[Unit]
Description=Zenoh router for ROS 2 on this computer
# every ROS node needs it to discover the others, so it comes up first
Before=roverrobotics.service rover-realsense.service rover-ublox.service rover-bno055.service
After=local-fs.target
# no burst cap; RestartSec below is the backoff
StartLimitIntervalSec=0

[Service]
Type=simple
User=$USER
Environment=HOME=$HOME
ExecStart=/bin/bash /usr/sbin/rover-zenohd
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF_ZENOHDSVC
    sudo systemctl daemon-reload
    sudo systemctl enable --now rover-zenohd.service >/dev/null 2>&1
}

setup_zenoh() {
    try_install_package "ros-$ROS_DISTRO-rmw-zenoh-cpp" || return 1
    drop_lo_multicast
    write_zenoh_config
    create_zenohd_service
    set_rmw_env "RMW_IMPLEMENTATION=rmw_zenoh_cpp" \
                "ZENOH_SESSION_CONFIG_URI=$ZENOH_SESSION_JSON" \
                "ZENOH_ROUTER_CONFIG_URI=$ZENOH_ROUTER_JSON"
    return 0
}

# Clone, or update in place. Plain `git clone` fails when the dir exists.
clone_or_update() {
    local url="$1"
    local branch="$2"     # may be empty for the repo default
    local dest="$3"
    local name
    name="$(basename "$dest")"

    if [ -d "$dest/.git" ]; then
        print_italic "  $name already present, updating"
        run_with_progress "Fetching $name" 20 git -C "$dest" fetch --all --prune

        # patch_* below edits tracked files, so --ff-only would refuse and the robot
        # would silently keep old code. Shelve, fast-forward, restore.
        local stashed=0
        if ! git -C "$dest" diff --quiet 2>/dev/null; then
            if git -C "$dest" stash push -q -m "rover-setup $(date +%F)" 2>/dev/null; then
                stashed=1
                print_italic "  Shelved local changes to $name"
            else
                print_red "  Could not shelve local changes in $dest"
                print_red "  $name NOT updated: it keeps the code already on disk"
                return 0
            fi
        fi

        if [ -n "$branch" ]; then
            git -C "$dest" checkout "$branch" >/dev/null 2>&1
        fi

        if git -C "$dest" pull --ff-only >/dev/null 2>&1; then
            print_green "  Updated $name"
        else
            print_red "  Could not fast-forward $name: it keeps the code already on disk"
            print_red "    inspect with: git -C $dest status"
        fi

        if [ "$stashed" -eq 1 ]; then
            if git -C "$dest" stash pop -q >/dev/null 2>&1; then
                print_green "  Restored local changes to $name"
            else
                git -C "$dest" reset -q
                git -C "$dest" checkout -- . >/dev/null 2>&1
                print_red "  Local changes to $name clash with the update; left stashed"
                print_red "    recover with: git -C $dest stash list; git -C $dest stash pop"
            fi
        fi
        return 0
    fi

    if [ -d "$dest" ]; then
        print_yellow "  $dest exists but is not a git repository. Leaving it alone."
        return 1
    fi

    if [ -n "$branch" ]; then
        run_with_progress "Cloning $name" 30 git clone "$url" -b "$branch" "$dest"
    else
        run_with_progress "Cloning $name" 30 git clone "$url" "$dest"
    fi

    if [ $? -ne 0 ]; then
        print_red "  Failed to clone $name${branch:+ (branch: $branch)}"
        return 1
    fi
    print_green "  Successfully cloned $name"
    return 0
}

# Configs ship device_port: "can0"; follow the udev rename. Local edit --
# clone_or_update shelves it across a pull and puts it back.
patch_device_port() {
    local cfgdir="$ROVER_ROS2_DIR/roverrobotics_driver/config"
    local patched=0

    [ -d "$cfgdir" ] || return 0

    # Only the CAN robots. mini_2wd / zero / pro use /dev/rover-* serial ports.
    for f in miti_config.yaml miti_65_config.yaml mini_config.yaml \
             mega_config.yaml max_65_config.yaml max_100_config.yaml \
             max_130_config.yaml max_150_config.yaml; do
        [ -f "$cfgdir/$f" ] || continue
        if grep -q 'device_port: *"can0"' "$cfgdir/$f"; then
            # line-scoped, so the trailing comment is fixed too
            sed -i "/device_port:/ s|\"can0\"|\"$CAN_IFACE\"|g" "$cfgdir/$f"
            patched=$((patched+1))
        fi
    done

    if [ "$patched" -gt 0 ]; then
        print_green "  Set device_port to \"$CAN_IFACE\" in $patched config file(s)"
    else
        print_italic "  device_port already set (or no CAN configs found)"
    fi
}

# Upstream hardcodes max_150 for both URDF and config. Matching max_<digits>
# keeps re-runs idempotent; _neo (different chassis) is left alone.
patch_max_launch() {
    local lf="$ROVER_ROS2_DIR/roverrobotics_driver/launch/max.launch.py"
    local cfgdir="$ROVER_ROS2_DIR/roverrobotics_driver/config"
    local urdfdir="$ROVER_ROS2_DIR/roverrobotics_description/urdf"

    [ -f "$lf" ] || { print_yellow "  max.launch.py not found, skipping"; return; }

    if [ ! -f "$cfgdir/${max_variant}_config.yaml" ]; then
        print_red "  ${max_variant}_config.yaml not found in the repo; leaving max.launch.py alone"
        return
    fi
    if [ ! -f "$urdfdir/${max_variant}.urdf" ]; then
        print_red "  ${max_variant}.urdf not found in the repo; leaving max.launch.py alone"
        return
    fi

    if grep -q "urdf/max_[0-9]\+\.urdf" "$lf"; then
        sed -i "s|urdf/max_[0-9]\+\.urdf|urdf/${max_variant}.urdf|" "$lf"
        print_green "  URDF   -> ${max_variant}.urdf"
    else
        print_yellow "  max.launch.py URDF path was hand-edited; left as-is"
    fi

    if grep -q "'max_[0-9]\+_config\.yaml'" "$lf"; then
        sed -i "s|'max_[0-9]\+_config\.yaml'|'${max_variant}_config.yaml'|" "$lf"
        print_green "  Config -> ${max_variant}_config.yaml"
    else
        print_yellow "  max.launch.py config path was hand-edited; left as-is"
    fi

    # max_teleop.launch.py reads the controller limits from the same config; older trees do not
    local tf="$ROVER_ROS2_DIR/roverrobotics_driver/launch/max_teleop.launch.py"
    if [ -f "$tf" ] && grep -q "'max_[0-9]\+_config\.yaml'" "$tf"; then
        sed -i "s|'max_[0-9]\+_config\.yaml'|'${max_variant}_config.yaml'|" "$tf"
        print_green "  Teleop -> ${max_variant}_config.yaml (controller limits)"
    fi
}

# All teleop launches, not just this robot's, so the choice holds either way
patch_teleop_gamepad() {
    local lfdir="$ROVER_ROS2_DIR/roverrobotics_driver/launch"
    local other patched=0

    [ -d "$lfdir" ] || { print_yellow "  launch directory not found, skipping"; return; }

    if [ "$gamepad" = "ps5" ]; then other="ps4"; else other="ps5"; fi

    for lf in "$lfdir"/*_teleop.launch.py; do
        [ -f "$lf" ] || continue
        if grep -q "/${other}_controller.launch.py" "$lf"; then
            sed -i "s|/${other}_controller.launch.py|/${gamepad}_controller.launch.py|g" "$lf"
            patched=$((patched+1))
        fi
    done

    if [ "$patched" -gt 0 ]; then
        print_green "  Set $patched teleop launch file(s) to ${gamepad}_controller.launch.py"
    else
        print_italic "  Teleop launches already use ${gamepad}_controller.launch.py"
    fi
}

# cp, not rm+mv, so the _jp6 sources survive a re-run. Backups live outside
# the repo: CMakeLists does install(DIRECTORY config), which would copy them.
JP6_BACKUP_DIR="$WORKSPACE_DIR/.rover_setup_backup"

apply_jp6_configs() {
    local cfgdir="$ROVER_ROS2_DIR/roverrobotics_driver/config"

    [ -d "$cfgdir" ] || { print_yellow "  Config directory not found, skipping gamepad map"; return; }
    mkdir -p "$JP6_BACKUP_DIR"

    for pad in ps4 ps5; do
        local src="$cfgdir/${pad}_controller_config_jp6.yaml"
        local dst="$cfgdir/${pad}_controller_config.yaml"
        local bak="$JP6_BACKUP_DIR/${pad}_controller_config.yaml.stock"

        if [ ! -f "$src" ]; then
            print_yellow "  ${pad}_controller_config_jp6.yaml not found, skipping"
            continue
        fi
        # taken once only, so a re-run cannot back up an already-patched file
        [ -f "$dst" ] && [ ! -f "$bak" ] && cp "$dst" "$bak"
        cp "$src" "$dst"
        print_green "  Applied JetPack 6 map to ${pad}_controller_config.yaml"
    done
}

restore_stock_configs() {
    local cfgdir="$ROVER_ROS2_DIR/roverrobotics_driver/config"
    local restored=0

    for pad in ps4 ps5; do
        local dst="$cfgdir/${pad}_controller_config.yaml"
        local bak="$JP6_BACKUP_DIR/${pad}_controller_config.yaml.stock"
        if [ -f "$bak" ]; then
            cp "$bak" "$dst"
            restored=$((restored+1))
        fi
    done

    [ "$restored" -gt 0 ] && print_green "  Restored the stock gamepad map ($restored file(s))"
    return 0
}

# Define the install service functions
create_startup_script() {
    local robot_type=$1
    # absolute paths: systemd does not expand ~ or read .bashrc
    cat << EOF2 | sudo tee /usr/sbin/roverrobotics
#!/bin/bash
# Both 'source' steps must run in the same shell as ros2 launch.

ROS_SETUP=/opt/ros/$ROS_DISTRO/setup.bash
WS_SETUP=$WORKSPACE_DIR/install/setup.bash

for f in "\$ROS_SETUP" "\$WS_SETUP"; do
  if [ ! -f "\$f" ]; then
    echo "roverrobotics: \$f not found, workspace not built?" >&2
    exit 1
  fi
done

source "\$ROS_SETUP"
source "\$WS_SETUP"

# exec so systemd supervises ros2 launch, not a wrapper shell
exec ros2 launch roverrobotics_driver ${robot_type}_teleop.launch.py
EOF2

    sudo chmod +x /usr/sbin/roverrobotics
}

create_startup_service() {
    cat << EOF3 | sudo tee /etc/systemd/system/roverrobotics.service
[Unit]
Description=Rover Robotics $device_type driver
# ordered after can.service: the driver cannot open the bus before it exists
After=can.service network.target
Wants=can.service
# no burst cap; RestartSec below is the backoff
StartLimitIntervalSec=0

[Service]
Type=simple
User=$USER
Environment=HOME=$HOME
ExecStart=/bin/bash /usr/sbin/roverrobotics
# always, not on-failure: a clean exit has still stopped driving the robot
Restart=always
RestartSec=5
# SIGINT to ros2 launch only, so it stops the driver in order and the driver brakes the motors on exit
KillMode=mixed
KillSignal=SIGINT
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
EOF3

    local unit=/etc/systemd/system/roverrobotics.service
    add_ros_env "$unit"
    if [ "$install_imu" = true ]; then
        if [ ! -f "$ROVER_ROS2_DIR/roverrobotics_driver/launch/imu.launch.py" ]; then
            print_yellow "  imu.launch.py is not in $ROVER_ROS2_DIR; update the driver"
            print_yellow "  repository or rover-bno055.service cannot start."
        fi
        # the IMU owns its port reset in rover-bno055.service, so the driver unit needs none
        create_bno055_reset
        create_bno055_service
        create_bno055_watchdog
    fi

    sudo systemctl daemon-reload
    sudo systemctl enable roverrobotics.service
    if [ "$install_imu" = true ]; then
        sudo systemctl enable rover-bno055.service
        sudo systemctl enable --now imu-watchdog.timer
    fi
}

create_can_service() {
    # udev rule first: stable name by USB VID:PID
    sudo tee /etc/udev/rules.d/99-can-usb.rules >/dev/null <<EOF_CANUDEV
# Give the USB-CAN adapter a stable name. 1d50:606f = gs_usb (CANable etc).
SUBSYSTEM=="net", ACTION=="add", ATTRS{idVendor}=="$CAN_VID", ATTRS{idProduct}=="$CAN_PID", NAME="$CAN_IFACE"
EOF_CANUDEV
    sudo udevadm control --reload-rules >/dev/null 2>&1

    # gs_usb: only Jetson needs anything here. Mainline kernels (x86, Pi) ship
    # it and autoload from the USB modalias; L4T does not ship it at all.
    if [ "$IS_TEGRA" = true ]; then
        if modinfo gs_usb >/dev/null 2>&1; then
            # not always autoloaded on L4T, so pin it at boot
            sudo tee /etc/modules-load.d/gs_usb.conf >/dev/null <<'EOF_GSUSB'
#gs_usb module
gs_usb
EOF_GSUSB
            sudo modprobe gs_usb 2>/dev/null
            CAN_MODULE_OK=true
        else
            CAN_MODULE_OK=false
        fi
    else
        if modinfo gs_usb >/dev/null 2>&1; then
            sudo modprobe gs_usb 2>/dev/null
            CAN_MODULE_OK=true
        else
            CAN_MODULE_OK=false
        fi
    fi

    # rename now rather than at reboot; cannot rename an interface while up
    local _i _drv
    for _i in $(ip -brief link show type can 2>/dev/null | awk '{print $1}'); do
        _drv=$(basename "$(readlink -f "/sys/class/net/$_i/device/driver" 2>/dev/null)" 2>/dev/null)
        if [ "$_drv" = "gs_usb" ] && [ "$_i" != "$CAN_IFACE" ]; then
            sudo ip link set down "$_i" 2>/dev/null
            sudo udevadm trigger --action=add --subsystem-match=net 2>/dev/null
            sleep 2
        fi
    done

    cat << EOF4 | sudo tee /usr/sbin/enablecan
#!/bin/bash
# Bring up the rover's USB-CAN adapter.
# IFACE is the udev name from 99-can-usb.rules, not a kernel canN name.
IFACE=$CAN_IFACE
BITRATE=$CAN_BITRATE
DBITRATE=$CAN_DBITRATE
VID=$CAN_VID
PID=$CAN_PID
reset_done=0

# root under systemd, sudo when run by hand; unconditional sudo hangs on a
# shell with no tty
if [ "\$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi

# Already up and receiving: leave it alone. A USB reset of an adapter that is running
# can wedge it until it is physically replugged.
state=\$(ip -brief link show "\$IFACE" 2>/dev/null | awk '{print \$2}')
cstate=\$(ip -details link show "\$IFACE" 2>/dev/null | grep -o 'can state [A-Z-]*' | awk '{print \$3}')
if [ "\$state" = "UP" ] && [ "\$cstate" != "BUS-OFF" ] && timeout 2 candump -n 1 "\$IFACE" >/dev/null 2>&1; then
  echo "enablecan: \$IFACE is already up and receiving; adapter left as it is"
  exit 0
fi

# USB-level reset: gs_usb will not re-open after 'ip link set down' without
# one. Match VID:PID, not the product string ("USB2CAN V3.3" varies).
for devdir in /sys/bus/usb/devices/*; do
  [ -r "\$devdir/idVendor" ] && [ -r "\$devdir/idProduct" ] || continue
  [ "\$(cat "\$devdir/idVendor")" = "\$VID" ] || continue
  [ "\$(cat "\$devdir/idProduct")" = "\$PID" ] || continue
  [ -w "\$devdir/authorized" ] || continue
  echo "enablecan: resetting USB adapter at \$(basename "\$devdir") (\$VID:\$PID)"
  echo 0 > "\$devdir/authorized"
  sleep 2
  echo 1 > "\$devdir/authorized"
  reset_done=1
done

if [ "\$reset_done" -eq 0 ]; then
  echo "enablecan: no \$VID:\$PID adapter found on the USB bus to reset" >&2
fi

# settle first, then poll: an immediate 'ip link show' can match the dying
# netdev, which then disappears before 'ip link set up'
sleep 3

for _ in \$(seq 20); do
  ip link show "\$IFACE" >/dev/null 2>&1 && break
  sleep 0.5
done

if ! ip link show "\$IFACE" >/dev/null 2>&1; then
  echo "enablecan: \$IFACE did not appear within 10s." >&2
  echo "           Either the USB-CAN adapter is not connected, or" >&2
  echo "           /etc/udev/rules.d/99-can-usb.rules is missing." >&2
  echo "           Present CAN interfaces: \$(ip -brief link show type can 2>/dev/null | awk '{print \$1}' | tr '\n' ' ')" >&2
  echo "           Diagnose with: sudo can-selftest" >&2
  exit 1
fi

# an unwired mttcan comes up UP and ERROR-ACTIVE but carries no data
drv=\$(basename "\$(readlink -f "/sys/class/net/\$IFACE/device/driver" 2>/dev/null)" 2>/dev/null)
if [ "\$drv" = "mttcan" ]; then
  echo "enablecan: WARNING: \$IFACE is an onboard mttcan controller, not the USB" >&2
  echo "           adapter. Unless something is wired to it this bus will be" >&2
  echo "           silent. Check /etc/udev/rules.d/99-can-usb.rules." >&2
elif [ -n "\$drv" ] && [ "\$drv" != "gs_usb" ]; then
  echo "enablecan: note: \$IFACE is driven by '\$drv', not gs_usb."
fi

# gs_usb supports neither CAN-FD nor berr-reporting, and 'ip' rejects the
# whole command if any one option is unsupported. Degrade a step at a time.
configure_and_up() {
  # bitrate cannot be changed while the interface is up
  \$SUDO ip link set down "\$IFACE" 2>/dev/null

  local mode
  if \$SUDO ip link set "\$IFACE" type can bitrate "\$BITRATE" sjw 2 \\
          dbitrate "\$DBITRATE" dsjw 15 berr-reporting on fd on 2>/dev/null; then
    mode="CAN-FD (\$BITRATE/\$DBITRATE)"
  elif \$SUDO ip link set "\$IFACE" type can bitrate "\$BITRATE" sjw 2 berr-reporting on 2>/dev/null; then
    mode="classic CAN (\$BITRATE) with berr-reporting"
  elif \$SUDO ip link set "\$IFACE" type can bitrate "\$BITRATE" sjw 2 2>/dev/null; then
    mode="classic CAN (\$BITRATE), no FD or berr-reporting"
  else
    return 1
  fi

  \$SUDO ip link set up "\$IFACE" 2>/dev/null || return 1
  echo "enablecan: \$IFACE configured as \$mode"
  return 0
}

# retry as a unit; piecemeal retries hide the race above
ok=0
for attempt in 1 2 3; do
  if configure_and_up; then ok=1; break; fi
  echo "enablecan: attempt \$attempt to configure \$IFACE failed; retrying in 2s" >&2
  sleep 2
done

if [ "\$ok" -ne 1 ]; then
  echo "enablecan: failed to configure and bring up \$IFACE after 3 attempts" >&2
  exit 1
fi

# verify, so Restart=on-failure can fire. Checks the LINK only; a bus with
# no other node powered still comes UP and sits in ERROR-PASSIVE. When the
# link is up but carries nothing, 'can-selftest' says whether the adapter or
# the rover is at fault.
for _ in \$(seq 10); do
  if [ "\$(ip -brief link show "\$IFACE" 2>/dev/null | awk '{print \$2}')" = "UP" ]; then
    echo "enablecan: \$IFACE is UP (if no traffic follows, run: sudo can-selftest)"
    exit 0
  fi
  sleep 0.5
done
echo "enablecan: \$IFACE did not come UP" >&2
exit 1
EOF4

    sudo chmod +x /usr/sbin/enablecan

    cat << EOF5 | sudo tee /etc/systemd/system/can.service
[Unit]
Description=Bring up CAN interface
After=network.target
Wants=network.target
# no burst cap, so an adapter plugged in later is still picked up
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=/usr/sbin/enablecan
RemainAfterExit=true
TimeoutStartSec=45
Restart=on-failure
# without this systemd retries every ~100ms and storms the journal
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF5

    # can.service is Type=oneshot + RemainAfterExit, so systemd reports it
    # active forever once the link is up and Restart= can never fire again.
    # An adapter knocked loose mid-mission would go unnoticed; poll instead.
    cat << EOF6 | sudo tee /usr/sbin/can-watchdog
#!/bin/bash
# Run from can-watchdog.timer every 10s.
IFACE=$CAN_IFACE

state=\$(ip -brief link show "\$IFACE" 2>/dev/null | awk '{print \$2}')
# a bus-off interface still reports UP, and gs_usb cannot restart itself from it (no restart-ms)
cstate=\$(ip -details link show "\$IFACE" 2>/dev/null | grep -o 'can state [A-Z-]*' | awk '{print \$3}')
[ "\$state" = "UP" ] && [ "\$cstate" != "BUS-OFF" ] && exit 0
[ "\$cstate" = "BUS-OFF" ] && state="UP but BUS-OFF"

# say whether the adapter is even plugged in
if lsusb 2>/dev/null | grep -qi "$CAN_VID:$CAN_PID"; then
    detail="adapter present on USB"
else
    detail="adapter NOT present on USB, check the cable"
fi

echo "can-watchdog: \$IFACE is \${state:-missing} (\$detail); restarting can.service"
echo "can-watchdog: if this repeats, run: sudo can-selftest"
systemctl restart can.service
EOF6

    sudo chmod +x /usr/sbin/can-watchdog

    cat << EOF7 | sudo tee /etc/systemd/system/can-watchdog.service
[Unit]
Description=Restart can.service if the CAN link has dropped
After=can.service
# not Requires=: this must still run when can.service is failed

[Service]
Type=oneshot
ExecStart=/usr/sbin/can-watchdog
EOF7

    cat << EOF8 | sudo tee /etc/systemd/system/can-watchdog.timer
[Unit]
Description=Periodically verify the CAN link is up

[Timer]
# let can.service try first at boot
OnBootSec=60
OnUnitActiveSec=10
AccuracySec=5
Unit=can-watchdog.service

[Install]
WantedBy=timers.target
EOF8

    # A wedged adapter and a powered-down rover look identical from outside:
    # interface UP, ERROR-ACTIVE, zero traffic, driver saying "Did not receive
    # any data from the robot". Loopback mode needs no bus partner, so it tells
    # the two apart.
    cat << EOF9 | sudo tee /usr/sbin/can-selftest
#!/bin/bash
# Three stages: is the adapter alive, is anything on the bus, is the bitrate right?
# Usage: sudo can-selftest
IFACE=$CAN_IFACE
BITRATE=$CAN_BITRATE
VID=$CAN_VID
PID=$CAN_PID
LOG=/tmp/can-selftest-\$(date +%Y%m%d-%H%M%S).log

if [ "\$(id -u)" -ne 0 ]; then echo "run me with sudo" >&2; exit 2; fi

# Everything below is captured to \$LOG so it can be sent on as one file.
dump_context() {
  echo "##### robot"
  echo "captured:  \$(date -Is)"
  echo "log file:  \$LOG"
  echo "host:      \$(hostname)"
  echo "kernel:    \$(uname -r)"
  echo "l4t:       \$(head -1 /etc/nv_tegra_release 2>/dev/null)"
  echo "model:     \$(cat /proc/device-tree/model 2>/dev/null | tr -d '\\0')"
  echo "uptime:    \$(uptime -p 2>/dev/null)"
  # read the config from the running driver; guessing the wrong file misleads a diagnosis
  CFG=\$(ps -eo args 2>/dev/null | grep -F 'roverrobotics_driver/roverrobotics_driver' | grep -v grep \
         | sed -n 's/.*--params-file \\([^ ]*\\).*/\\1/p' | head -1)
  if [ -n "\$CFG" ]; then
    echo "config:    \$CFG (from the running driver)"
    grep -nE 'robot_type|comm_type|device_port|serial_number' "\$CFG"
  else
    echo "config:    driver not running, so which config is loaded cannot be determined"
  fi
  echo
  echo "##### gs_usb module"
  modinfo gs_usb 2>&1 | head -4
  MODPATH=\$(modinfo -n gs_usb 2>/dev/null)
  if [ -n "\$MODPATH" ]; then
    dpkg -S "\$MODPATH" 2>/dev/null || echo "owner:     no package owns it, so a kernel upgrade will remove it"
  fi
  echo
  echo "##### usb and interface naming"
  lsusb | grep -i "\$VID:\$PID" || echo "NO \$VID:\$PID ON USB"
  echo "rovercan driver: \$(basename \$(readlink -f /sys/class/net/\$IFACE/device/driver 2>/dev/null) 2>/dev/null)"
  for i in /sys/class/net/can* /sys/class/net/\$IFACE; do
    [ -e "\$i" ] && echo "  \$(basename \$i) -> \$(basename \$(readlink -f \$i/device/driver 2>/dev/null) 2>/dev/null)"
  done
  echo
  echo "##### link, sample 1"
  CS1=\$(mktemp); CS2=\$(mktemp)
  ip -details -statistics link show "\$IFACE" 2>&1 | tee "\$CS1"
  echo
  echo "##### link, sample 2 (6 s later) - only a CHANGE here is a live fault"
  sleep 6
  ip -details -statistics link show "\$IFACE" 2>&1 | tee "\$CS2"
  echo
  echo "##### what moved between the two samples"
  diff "\$CS1" "\$CS2" || true
  rm -f "\$CS1" "\$CS2"
  echo
  echo "##### 3 s of bus traffic, driver still running"
  TALLY=\$(timeout 3 candump "\$IFACE" 2>/dev/null | awk '{print \$2}' | sort | uniq -c | sort -rn)
  echo "\${TALLY:-no frames}"
  echo
  echo "##### services"
  systemctl is-active roverrobotics.service can.service can-watchdog.timer 2>&1
  systemctl show -p NRestarts roverrobotics.service can.service 2>&1
  echo "can-watchdog interventions this boot: \$(journalctl -u can-watchdog -b --no-pager 2>/dev/null | grep -c restarting)"
  echo "ENOBUFS this boot: \$(journalctl -b --no-pager 2>/dev/null | grep -c ENOBUFS)"
  journalctl --list-boots 2>/dev/null | tail -5
  echo
  echo "##### dmesg, usb and can only"
  dmesg -T 2>/dev/null | grep -iE 'gs_usb|mttcan|rovercan|usb disconnect|EPIPE|can[0-9]' | tail -30 || echo "none"
  echo
  echo "##### driver journal, this boot"
  journalctl -u roverrobotics.service -b --no-pager 2>/dev/null | tail -30
  echo
  echo "##### can.service and can-watchdog journal, this boot"
  journalctl -u can.service -u can-watchdog -b --no-pager 2>/dev/null | tail -25
  echo
}

main() {

# captured first, so the log is complete even if a check below bails out early
dump_context

if ! lsusb 2>/dev/null | grep -qi "\$VID:\$PID"; then
  echo "RESULT: no \$VID:\$PID adapter on the USB bus."
  echo "        The module is unplugged, or the cable/port is dead."
  exit 1
fi

if ! ip link show "\$IFACE" >/dev/null 2>&1; then
  echo "RESULT: adapter is on USB but there is no '\$IFACE' interface."
  echo "        The udev rename did not run. Check /etc/udev/rules.d/99-can-usb.rules,"
  echo "        then unplug and replug the adapter."
  exit 1
fi

# Remember what to put back.
DRIVER_WAS=\$(systemctl is-active roverrobotics.service 2>/dev/null)
restore() {
  ip link set "\$IFACE" down 2>/dev/null
  # clear both test modes; leaving listen-only set would stop the robot driving
  ip link set "\$IFACE" type can bitrate "\$BITRATE" loopback off listen-only off 2>/dev/null ||
    ip link set "\$IFACE" type can bitrate "\$BITRATE" loopback off 2>/dev/null
  systemctl restart can.service >/dev/null 2>&1
  [ "\$DRIVER_WAS" = "active" ] && systemctl start roverrobotics.service >/dev/null 2>&1
  if ip -details link show "\$IFACE" 2>/dev/null | grep -qiE "listen-only|loopback"; then
    echo "WARNING: \$IFACE is still in listen-only or loopback mode; the robot will not drive." >&2
    echo "         Run: sudo systemctl restart can.service" >&2
  fi
}
trap restore EXIT

[ "\$DRIVER_WAS" = "active" ] && systemctl stop roverrobotics.service >/dev/null 2>&1
sleep 1

echo "##### stage results"
echo "Testing \$IFACE in loopback (no bus partner needed)..."
ip link set "\$IFACE" down 2>/dev/null
if ! ip link set "\$IFACE" type can bitrate "\$BITRATE" loopback on 2>/dev/null; then
  echo "RESULT: could not put \$IFACE into loopback mode."
  exit 1
fi
if ! ip link set "\$IFACE" up 2>/dev/null; then
  echo "RESULT: \$IFACE would not come up even in loopback."
  echo "        The adapter is not responding. Unplug and replug the USB-CAN module."
  exit 1
fi
sleep 1

OUT=\$(mktemp)
timeout 5 candump -n 2 "\$IFACE" > "\$OUT" 2>/dev/null &
DPID=\$!
sleep 1
for i in 1 2 3; do cansend "\$IFACE" 123#DEADBEEF 2>/dev/null; sleep 0.3; done
wait \$DPID 2>/dev/null
GOT=\$(wc -l < "\$OUT" 2>/dev/null)
rm -f "\$OUT"

echo
if [ "\${GOT:-0}" -le 0 ]; then
  echo "RESULT: ADAPTER IS WEDGED. It cannot even receive its own frames."
  echo "        This is the adapter, not the rover and not the wiring."
  echo "        Unplug the USB-CAN module and plug it back in, then:"
  echo "          sudo systemctl restart can.service"
  echo
  echo "        Some boards (notably canable.io CANable) wedge after a warm"
  echo "        reboot and are not recoverable in software: not by usbreset,"
  echo "        driver rebind, module reload, nor by cutting port power."
  echo "        Only a physical replug clears it."
  exit 1
fi
echo "STAGE 1: adapter is HEALTHY (looped back \$GOT frame(s))."
echo

# listen-only never transmits and never ACKs, so it cannot disturb a live bus
echo "STAGE 2: listening for rover traffic at \$BITRATE (passive)..."
ip link set "\$IFACE" down 2>/dev/null
if ! ip link set "\$IFACE" type can bitrate "\$BITRATE" loopback off listen-only on 2>/dev/null; then
  ip link set "\$IFACE" type can bitrate "\$BITRATE" loopback off 2>/dev/null
  echo "         (listen-only unsupported here; listening in normal mode, which ACKs)"
fi
if ! ip link set "\$IFACE" up 2>/dev/null; then
  echo "RESULT: \$IFACE would not come up for the bus check."
  exit 1
fi
sleep 1

BUS=\$(mktemp)
timeout 2 candump -n 400 "\$IFACE" > "\$BUS" 2>/dev/null
NF=\$(wc -l < "\$BUS" 2>/dev/null)

if [ "\${NF:-0}" -gt 0 ]; then
  SEEN=""; MISSING=""
  for n in 1 2 3 4; do
    if grep -qi "0000090\$n" "\$BUS"; then SEEN="\$SEEN \$n"; else MISSING="\$MISSING \$n"; fi
  done
  IDS=\$(awk '{print \$2}' "\$BUS" | sort -u | tr '\n' ' ')
  rm -f "\$BUS"
  echo "         \$NF frame(s) captured. IDs seen: \$IDS"
  echo
  if [ -z "\$MISSING" ]; then
    echo "RESULT: CAN IS HEALTHY. Adapter, wiring, bitrate and all four VESCs are live."
    echo "        Status 1 is arriving from VESC 1 2 3 4, so look past CAN:"
    echo "          journalctl -u roverrobotics.service -b | tail -40"
    echo "          systemctl show -p NRestarts roverrobotics.service"
    exit 0
  fi
  echo "RESULT: BUS IS LIVE BUT VESC\$MISSING SILENT (status 1 seen from\$SEEN)."
  echo "        Adapter and bitrate are fine, so check those controllers:"
  echo "          power and CAN lead to each silent VESC"
  echo "          its CAN ID in VESC Tool: 1=front-left 2=front-right 3=back-left 4=back-right"
  echo "          status 1 enabled on it; the driver tracks freshness on status 1 only"
  echo "        One loose lead mid-chain can silence the whole bus, so if several"
  echo "        are missing suspect a connector before the controllers."
  exit 1
fi
rm -f "\$BUS"
echo "         nothing at \$BITRATE."
echo

echo "STAGE 3: sweeping bitrates (passive, listen-only)..."
FOUND=""
for B in 125000 250000 500000 800000 1000000; do
  ip link set "\$IFACE" down 2>/dev/null
  ip link set "\$IFACE" type can bitrate "\$B" listen-only on 2>/dev/null || continue
  ip link set "\$IFACE" up 2>/dev/null || continue
  C=\$(timeout 2 candump -n 50 "\$IFACE" 2>/dev/null | wc -l)
  printf "         %-8s %s frame(s)\n" "\$B" "\$C"
  [ "\${C:-0}" -gt 0 ] && FOUND="\$B"
done
echo
if [ -n "\$FOUND" ] && [ "\$FOUND" != "\$BITRATE" ]; then
  echo "RESULT: BITRATE MISMATCH. The rover is talking at \$FOUND, this box expects \$BITRATE."
  echo "        Four VESCs agree on \$FOUND and this computer is the only node that"
  echo "        does not, so suspect this box first: set BITRATE=\$FOUND in"
  echo "        /usr/sbin/enablecan, then: sudo systemctl restart can.service"
  echo "        Only change the VESCs if \$BITRATE is genuinely the intended value,"
  echo "        in which case set all four in VESC Tool (classic CAN, not FD)."
  exit 1
fi
echo "RESULT: ADAPTER IS FINE BUT NOTHING IS TRANSMITTING, at any common bitrate."
echo "        Not the adapter and not the bitrate. Check, in this order:"
echo "          1. rover powered on and e-stop released"
echo "          2. CAN cable adapter-to-rover, seated at both ends"
echo "          3. 120 ohm termination: power off, measure CAN-H to CAN-L."
echo "             ~60 ohm = both terminators, ~120 = one, open = none or a broken lead"
echo "          4. were the VESCs ever calibrated? an uncalibrated VESC never"
echo "             puts a frame on the bus at all"
exit 1
}

main 2>&1 | tee "\$LOG"
RC=\${PIPESTATUS[0]}
chmod 644 "\$LOG" 2>/dev/null
echo
echo "Full log, including the link counters and journals: \$LOG"
echo "Send that one file; it carries no passwords or keys."
exit \$RC
EOF9

    sudo chmod +x /usr/sbin/can-selftest

    sudo systemctl daemon-reload
    sudo systemctl enable can.service
    sudo systemctl enable --now can-watchdog.timer
    sudo systemctl restart can.service
}

# Install the dependencies the workspace packages declare, instead of relying on the
# fixed apt list above. Left out on purpose: roverrobotics_gazebo (humble only; it would
# pull Gazebo onto the robot), realsense-ros (built against the source librealsense on a
# Jetson; rosdep would add a second, apt librealsense) and test-only dependencies.
run_rosdep() {
    local paths=() pkg_xml dir
    while IFS= read -r pkg_xml; do
        dir=$(dirname "$pkg_xml")
        case "$dir" in
            */roverrobotics_gazebo|*/realsense-ros|*/realsense-ros/*) continue ;;
        esac
        paths+=("$dir")
    done < <(find "$WORKSPACE_DIR/src" -name package.xml -not -path '*/.git/*' 2>/dev/null)
    [ ${#paths[@]} -gt 0 ] || return 0

    if [ ! -e /etc/ros/rosdep/sources.list.d/20-default.list ]; then
        sudo rosdep init >/dev/null 2>&1 || true
    fi
    if ! run_with_progress "Updating the rosdep database" 60 rosdep update --rosdistro "$ROS_DISTRO"; then
        print_yellow "  rosdep update failed (no internet?); building with the packages installed above"
        return 0
    fi
    if run_with_progress "Installing the workspace's declared dependencies (rosdep)" 120 \
        rosdep install -y -r --rosdistro "$ROS_DISTRO" --ignore-src --from-paths "${paths[@]}" \
            -t build -t buildtool -t build_export -t buildtool_export -t exec; then
        print_green "  Workspace dependencies installed (rosdep)"
    else
        print_yellow "  rosdep could not install every dependency; the build below shows what is missing"
    fi
}

try_install_package() {
    local package=$1
    if run_with_progress "Installing $package" 45 sudo apt-get install -y "$package"; then
        return 0
    else
        print_red "Error encountered while installing $package."
        return 1
    fi
}

install_ros_packages() {
    local error_count=0
    for pkg in "${packages[@]}"; do
        try_install_package "$pkg"
        error_count=$((error_count + $?))
    done

    if [ $error_count -gt 0 ]; then
        echo ""
        print_red "Finished checking/installing packages with $error_count error(s)."
        print_red "Check that ROS2 ($ROS_DISTRO) is installed correctly and repository sources are correct."
        return 1
    else
        echo ""
        print_green "Finished checking/installing packages successfully."
        return 0
    fi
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
  3. what to install: autostart, CAN, IMU, camera, lidar, DDS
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

# defaults from the detected L4T release
if [ -n "$ARG_JP6" ]; then
    use_jp6="$ARG_JP6"
elif [ "$IS_JP6" = true ]; then
    ask_yes_no "Detected JetPack 6 (L4T R${L4T_RELEASE}).\nUse the JetPack 6 gamepad button/axis mapping?\n\nSay yes unless your sticks and triggers come out swapped." yes use_jp6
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
    miti_65|miti|mini|max|mega) is_can_robot=true ;;
esac

select_components
select_domain_id


install_number=0
install_total=2

[ "$install_repo" = true ]    && install_total=$((install_total+1))
[ "$install_service" = true ] && install_total=$((install_total+1))
[ "$install_udev" = true ]    && install_total=$((install_total+1))
[ "$install_imu" = true ]     && install_total=$((install_total+1))
[ "$install_s2" = true ]      && install_total=$((install_total+1))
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
est_total=$(( ${#packages[@]} * 30 + 120 ))
[ "$install_jetpack" = true ]       && est_total=$((est_total + 1500))
if [ "$install_realsense_opt" = true ]; then
    rs_total=$(( 2700 * 2 / $(build_jobs) )); [ "$rs_total" -lt 600 ] && rs_total=600
    est_total=$((est_total + rs_total + 200 + 900))
fi
[ "$install_repo" = true ]          && est_total=$((est_total + 300))
print_bold "Estimated time: about $(( (est_total + 59) / 60 )) minutes. Full output goes to $INSTALL_LOG"
echo ""

# ROS Packages
print_next_install "Checking/Installing dependent packages"
install_ros_packages || INSTALL_ERRORS="${INSTALL_ERRORS}  - some apt packages did not install (details in $INSTALL_LOG)\n"
echo ""

if [ "$rmw_choice" = cyclone ]; then
    print_next_install "Switching ROS 2 to Cyclone DDS"
    if setup_cyclone; then
        print_green "Cyclone DDS set in ~/.bashrc, /etc/environment and the services"
        print_green "Network ports for ROS from other computers: $(network_interfaces | tr '\n' ' ')(optional; loopback carries the robot's own traffic)"
    else
        rmw_choice=fastdds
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
        print_yellow "The router listens on 127.0.0.1:7447 only, so another computer cannot see"
        print_yellow "these topics; and a Humble computer cannot exchange messages with Zenoh on Jazzy."
    else
        print_red "Could not install ros-$ROS_DISTRO-rmw-zenoh-cpp; falling back to Cyclone DDS"
        rmw_choice=cyclone
        if setup_cyclone; then
            print_green "Cyclone DDS set in ~/.bashrc, /etc/environment and the services"
        else
            rmw_choice=fastdds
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
elif grep -q '^export ROS_DOMAIN_ID=' ~/.bashrc 2>/dev/null; then
    # an empty answer means the ROS default, so a value left by an earlier run goes
    sed -i '/^export ROS_DOMAIN_ID=/d' ~/.bashrc
    sudo sed -i '/^ROS_DOMAIN_ID=/d' /etc/environment
    ros2 daemon stop >/dev/null 2>&1
    print_green "ROS_DOMAIN_ID removed: this computer uses the ROS default (0)"
    echo ""
fi

# services that already exist get the same middleware and domain as the shells
refresh_unit_ros_env

if [ "$install_gps" = true ]; then
    print_next_install "Installing the u-blox GPS driver"
    if install_gps_driver; then
        print_green "Installed ros-$ROS_DISTRO-ublox-gps (version held; apt upgrade will not change it)"
    else
        print_red "Could not install ros-$ROS_DISTRO-ublox-gps; skipping the GPS service"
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
    clone_or_update "$ROVER_REPO" "$ROS_DISTRO" "$ROVER_ROS2_DIR"
    echo ""
fi

# Must run before colcon build: launch files and configs are copied into
# install/ at build time. Runs even when the repo was not re-cloned.
driver_tree_sum() {
    find "$ROVER_ROS2_DIR/roverrobotics_driver/launch" "$ROVER_ROS2_DIR/roverrobotics_driver/config" \
         "$ROVER_ROS2_DIR/roverrobotics_description" -type f -print0 2>/dev/null | sort -z | xargs -0 md5sum 2>/dev/null | md5sum
}
driver_rebuild=false
if [ -d "$ROVER_ROS2_DIR" ]; then
    tree_before=$(driver_tree_sum)
    print_italic "Configuring the driver for this rover"

    if [ "$install_can" = true ]; then
        patch_device_port
    fi

    if [ "$device_type" = "max" ]; then
        patch_max_launch
    fi

    patch_teleop_gamepad

    if [ "$use_jp6" = true ]; then
        apply_jp6_configs
    else
        restore_stock_configs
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
fi

if [ "$install_s2" = true ]; then
    echo ""
    print_next_install "Installing RPLIDAR_S2 Repository."
    mkdir -p "$WORKSPACE_DIR/src"
    print_italic "Cloning RPLIDAR_S2 packages into $WORKSPACE_DIR/src"
    clone_or_update "$RPLIDAR_REPO" "ros2" "$WORKSPACE_DIR/src/rplidar_ros"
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
    fi
    echo ""
fi

if [ "$install_repo" = true ] || [ "$install_imu" = true ] || [ "$install_s2" = true ] \
   || [ "$install_realsense_opt" = true ] || [ "$driver_rebuild" = true ]; then
    echo ""
    print_italic "Building Rover workspace packages"
    cd "$WORKSPACE_DIR" || exit 1
    # shellcheck source=/dev/null
    source "/opt/ros/$ROS_DISTRO/setup.bash" > /dev/null
    build_est=300
    [ -d "$WORKSPACE_DIR/src/realsense-ros" ] && build_est=1200
    run_rosdep
    run_with_progress "Building the workspace with colcon" "$build_est" colcon build
    if [ $? -ne 0 ]; then
        INSTALL_ERRORS="${INSTALL_ERRORS}  - the workspace did not build (colcon build; details in $INSTALL_LOG)\n"
        print_red "Failed to build workspace packages"
    else
        print_green "Successfully built packages."
        grep -qF "source $WORKSPACE_DIR/install/setup.bash" ~/.bashrc ||
        echo "source $WORKSPACE_DIR/install/setup.bash" >> ~/.bashrc

        # shellcheck source=/dev/null
        source "$WORKSPACE_DIR/install/setup.bash" > /dev/null
    fi
    echo ""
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

    if [ "$CAN_MODULE_OK" = true ]; then
        print_green "gs_usb kernel module available"
    elif [ "$IS_TEGRA" = true ]; then
        print_red "gs_usb kernel module is NOT available on this Jetson."
        print_red "The L4T kernel does not ship it, so the USB-CAN adapter will"
        print_red "enumerate as a USB device but never produce a CAN interface."
        print_red "Build it first:"
        print_red "    $SCRIPT_DIR/setup_jetson_can.sh"
    else
        print_red "gs_usb kernel module is NOT available."
        print_red "It normally ships with the stock Ubuntu kernel. Try:"
        print_red "    sudo apt-get install linux-modules-extra-\$(uname -r)"
    fi

    # ifconfig without -a hides down interfaces; ask the kernel directly
    if ip link show "$CAN_IFACE" >/dev/null 2>&1; then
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


# Restarts the services if they exist
if [ -f /etc/systemd/system/roverrobotics.service ] || [ -f /etc/systemd/system/can.service ] \
   || [ -f /etc/systemd/system/rover-realsense.service ] || [ -f /etc/systemd/system/rover-ublox.service ] \
   || [ -f /etc/systemd/system/rover-bno055.service ]; then
    print_next_install "Restarting services for convenience"
    echo ""
    if [ -f /etc/systemd/system/can.service ]; then
        sudo systemctl restart can.service
        if [ $? -ne 0 ]; then
            print_red "Failed to restart can.service"
        else
            print_green "Restarted can.service"
        fi
    fi
    if [ -f /etc/systemd/system/roverrobotics.service ]; then
        sudo systemctl restart roverrobotics.service
        if [ $? -ne 0 ]; then
            print_red "Failed to restart roverrobotics.service"
        else
            print_green "Restarted roverrobotics.service"
        fi
    fi
    # the IMU runs in its own service; restart it too so it picks up a new middleware or domain
    if [ -f /etc/systemd/system/rover-bno055.service ]; then
        if sudo systemctl restart rover-bno055.service; then
            print_green "Restarted rover-bno055.service"
        else
            print_red "Failed to restart rover-bno055.service"
        fi
    fi
    if [ -f /etc/systemd/system/rover-realsense.service ]; then
        sudo systemctl restart rover-realsense.service
        if [ $? -ne 0 ]; then
            print_red "Failed to restart rover-realsense.service"
        else
            print_green "Restarted rover-realsense.service"
        fi
    fi
    if [ -f /etc/systemd/system/rover-ublox.service ]; then
        # a skipped start (GPS switched off) is not a failure
        if sudo systemctl restart rover-ublox.service; then
            print_green "Restarted rover-ublox.service"
        else
            print_red "Failed to restart rover-ublox.service (systemctl status rover-ublox)"
        fi
    fi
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
if [ "$install_service" = true ]; then
echo "  The driver starts automatically at boot. To check or restart it:"
echo "      systemctl status roverrobotics.service"
echo "      sudo systemctl restart roverrobotics.service"
echo ""
fi
print_yellow "  Reboot recommended, so the udev rules, the gs_usb module and the"
print_yellow "  interface rename all take effect cleanly."

# non-zero exit when a step failed, so scripts and CI that run this installer can tell
[ -z "$INSTALL_ERRORS" ]
