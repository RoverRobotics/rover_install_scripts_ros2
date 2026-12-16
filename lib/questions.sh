# shellcheck shell=bash
# lib/questions.sh: The interactive choices (robot, wheels, gamepad, components, ROS_DOMAIN_ID) and the summary.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

valid_domain_id() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -le 101 ]; }

# end of input (cron, ssh without a terminal): asking again would never end
no_input() { echo; print_red "No answer to read. Give the options on the command line with -y (see --help)."; exit 1; }

offer_ros_install() {
    local d="$1"
    if [ "$ASSUME_YES" = true ] && [ "$ARG_INSTALL_ROS" != true ]; then
        print_red "ROS 2 $d is not installed. Add --install-ros to install it, or run:"
        echo "    ./tools/ros2_installation.sh -d $d"
        exit 1
    fi
    if [ "$ARG_INSTALL_ROS" != true ] && ! early_yesno \
"ROS 2 $d is not installed on this computer.

Ubuntu ${UBUNTU_VERSION:-unknown} uses ROS 2 $d, and the rover driver will use
its '$d' branch.

Install ROS 2 $d (desktop) now? It takes 15 to 30 minutes." yes; then
        echo "Nothing was changed. Install ROS 2 later with:"
        echo "    ./tools/ros2_installation.sh -d $d"
        exit 0
    fi
    print_bold "Installing ROS 2 $d with tools/ros2_installation.sh"
    # the ROS install is the first apt work on a bare computer, so it waits for the lock too
    start_sudo_keepalive
    start_apt_lock_wait
    local yflag=""; [ "$ASSUME_YES" = true ] && yflag="-y"
    if ! bash "$SCRIPT_DIR/tools/ros2_installation.sh" -d "$d" -p desktop $yflag || [ ! -d "/opt/ros/$d" ]; then
        print_red "ROS 2 $d installation did not complete; see the messages above."
        exit 1
    fi
    print_green "ROS 2 $d installed"
    echo ""
}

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
    if [ "$install_lidar3d" = true ]; then
    echo "3D lidar (SICK):   yes, driver sick_scan_xd (built from source)"
    echo "Lidar network:     rover-lidar-network.service at boot: $lidar3d_port"
    echo "                   this computer $lidar3d_pc_ip, lidar $lidar3d_ip"
    [ -n "$lidar3d_clash" ] && \
    echo "                   WARNING: clashes with $lidar3d_clash"
    fi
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
            --yesno "$(install_summary)\n\nNothing has been changed yet." "$(review_height)" 74 || { echo "Cancelled. Nothing was changed."; exit 0; }
    else
        print_install_settings
        read -r -p "Install with these settings? [Y/n]: " yn
        case "${yn:-y}" in [Yy]*) ;; *) echo "Cancelled. Nothing was changed."; exit 0 ;; esac
    fi
}

select_robot_type() {
    # Honour --robot without prompting.
    if [ -n "$ARG_ROBOT" ]; then
        case "$ARG_ROBOT" in
            mini|miti|zero|pro|max|mega) device_type="$ARG_ROBOT"; return ;;
            mini_2wd|miti_65) print_red "The $ARG_ROBOT is no longer supported by this installer."; exit 1 ;;
            *) print_red "Unknown robot type: $ARG_ROBOT"; usage; exit 1 ;;
        esac
    fi

    if [ "$ASSUME_YES" = true ]; then
        print_red "--yes requires --robot TYPE (there is no safe default robot)."
        exit 1
    fi

    if [ "$USE_WHIPTAIL" = true ]; then
        choice=$(
            whiptail --backtitle "$WT_BACK" --title "Step 1 of 4 · Robot" --menu "Which rover is this?\n\nArrow keys to move, Enter to select, Esc to cancel." 18 64 6 \
                "1" "Mini       ·  4WD, CAN" \
                "2" "MITI       ·  4WD, CAN" \
                "3" "Zero       ·  2WD, serial" \
                "4" "Pro        ·  serial" \
                "5" "MAX        ·  4WD, CAN (13 or 15 inch wheels)" \
                "6" "MEGA       ·  4WD, CAN" \
                3>&1 1>&2 2>&3
        )
        [ $? -ne 0 ] && echo "Cancelled." && exit 1

        case "$choice" in
            1) device_type="mini" ;;
            2) device_type="miti" ;;
            3) device_type="zero" ;;
            4) device_type="pro" ;;
            5) device_type="max" ;;
            6) device_type="mega" ;;
        esac

    else
        # fallback CLI menu
        while true; do
            echo "Select Rover Type:"
            echo "1) Mini"
            echo "2) Miti"
            echo "3) Zero"
            echo "4) Pro"
            echo "5) Max"
            echo "6) Mega"
            read -r -p "Enter choice: " choice || [ -n "$choice" ] || no_input

            case "$choice" in
                1) device_type="mini"; break ;;
                2) device_type="miti"; break ;;
                3) device_type="zero"; break ;;
                4) device_type="pro"; break ;;
                5) device_type="max"; break ;;
                6) device_type="mega"; break ;;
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
            read -r -p "Enter choice: " choice || [ -n "$choice" ] || no_input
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
        # -y without -g keeps the installed choice; ps5 is upstream's default
        gamepad="ps5"
        grep -qs "/ps4_controller.launch.py" "$ROVER_ROS2_DIR/roverrobotics_driver/launch/${device_type}_teleop.launch.py" && gamepad="ps4"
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
            read -r -p "Enter choice: " choice || [ -n "$choice" ] || no_input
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
    install_lidar3d=false
    install_udev=true
    # Fast DDS shared memory has been seen to stop delivering messages on JP6 and JP7
    # Jetsons, which kills the gamepad, so Cyclone is the default where that was measured
    rmw_choice=fastdds
    [ "$IS_TEGRA" = true ] && rmw_choice=cyclone
    # a re-run keeps the middleware set up before, unless another is chosen
    # (Fast DDS is the ROS default and leaves no line in ~/.bashrc, so the choice is also saved)
    local rmw_earlier=true
    case "$(grep -oE '^export RMW_IMPLEMENTATION=rmw_[a-z]+' ~/.bashrc 2>/dev/null | tail -1)$(cat "$RMW_SAVED" 2>/dev/null)" in
        *rmw_cyclonedds*) rmw_choice=cyclone ;;
        *rmw_zenoh*)      rmw_choice=zenoh ;;
        *rmw_fastrtps*)   rmw_choice=fastdds ;;
        cyclone|fastdds|zenoh) rmw_choice=$(cat "$RMW_SAVED") ;;
        *) rmw_earlier=false ;;
    esac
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
                "LIDAR"      "RPLIDAR S2 driver" OFF
                "LIDAR3D"    "SICK multiScan 3D lidar + its network service at boot" "$(on_off "$ARG_LIDAR3D")")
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
                LIDAR3D)    install_lidar3d=true ;;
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
        local rmw_text="Which middleware should ROS 2 use?\nCyclone is preselected on a Jetson: Fast DDS has been seen to stop\ndelivering messages there, which kills the gamepad."
        if [ "$install_lidar3d" = true ] && [ -z "$ARG_RMW" ]; then
            rmw_choice=$(lidar3d_rmw)
            rmw_text="Which middleware should ROS 2 use?\nWith the 3D lidar, $(lidar3d_rmw_name) is preselected: the robot keeps working without\nWiFi, and a laptop on WiFi still sees every topic, the lidar's points too."
            [ "$ROS_DISTRO" = jazzy ] && rmw_items[${#rmw_items[@]}-2]="Zenoh; recommended with the 3D lidar, adds a router"
        fi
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
            "$rmw_text" 15 78 3 "${rmw_items[@]}" 3>&1 1>&2 2>&3) \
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
        local lidar3d_default=no; [ "$ARG_LIDAR3D" = true ] && lidar3d_default=yes
        ask_yes_no "Install the SICK multiScan 3D lidar (driver, built from source, and the\nnetwork on its own Ethernet port)?" "$lidar3d_default" install_lidar3d
        [ "$install_lidar3d" = true ] && [ -z "$ARG_RMW" ] && rmw_choice=$(lidar3d_rmw)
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
    [ -n "$ARG_LIDAR3D" ]    && install_lidar3d="$ARG_LIDAR3D"
    [ -n "$ARG_UDEV" ]       && install_udev="$ARG_UDEV"
    [ -n "$ARG_RMW" ]        && rmw_choice="$ARG_RMW"
    [ -n "$ARG_GPS" ]        && install_gps="$ARG_GPS"

    # -y with the 3D lidar: the middleware it works best with, unless one was set up before
    # (a re-run never switches the middleware of a robot on its own)
    if [ "$ASSUME_YES" = true ] && [ "$install_lidar3d" = true ] && [ -z "$ARG_RMW" ] && [ "$rmw_earlier" = false ]; then
        rmw_choice=$(lidar3d_rmw)
    fi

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

# ROS_DOMAIN_ID: the flag, else the one already in ~/.bashrc, else ask (empty = ROS default 0)
select_domain_id() {
    local existing
    existing=$(grep -oE "^export ROS_DOMAIN_ID=[\"']?[0-9]+" ~/.bashrc 2>/dev/null | tail -1 | grep -oE '[0-9]+$')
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
            read -r -p "ROS_DOMAIN_ID for this robot, 0-101 (empty = ROS default)${existing:+ [$existing]}: " answer || [ -n "$answer" ] ||
                [ -z "$existing" ] || valid_domain_id "$existing" || no_input
            answer=${answer:-$existing}
        fi
        if [ -z "$answer" ] || valid_domain_id "$answer"; then
            ros_domain_id="$answer"
            return
        fi
        [ "$USE_WHIPTAIL" = true ] || echo "Please enter a number from 0 to 101, or leave it empty."
    done
}

on_off() { [ "$1" = true ] && echo ON || echo OFF; }

# The middleware suggested with the 3D lidar: Zenoh on Jazzy (its router is then reachable from
# WiFi, like on the RVC robots), Cyclone on Humble, where this installer offers no Zenoh. Both keep
# the robot's own traffic on loopback.
lidar3d_rmw() { if [ "$ROS_DISTRO" = jazzy ]; then echo zenoh; else echo cyclone; fi; }
lidar3d_rmw_name() { if [ "$ROS_DISTRO" = jazzy ]; then echo Zenoh; else echo "Cyclone DDS"; fi; }

# The review box grows with the summary (3D lidar lines, JetPack) so no line falls off the end
review_height() {
    local h=$(( $(install_summary | wc -l) + 8 ))
    [ "$h" -lt 22 ] && h=22
    echo "$h"
}
