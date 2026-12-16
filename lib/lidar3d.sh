# shellcheck shell=bash
# lib/lidar3d.sh: SICK multiScan 3D lidar: its driver (sick_scan_xd, built from source), the
# Ethernet port it is plugged into, and rover-lidar-network.service, which gives that port its
# address at every boot.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.
#
# The lidar has a fixed address (192.168.0.1) and sends its points to this computer over UDP, so
# the port it is plugged into needs an address on the same network. That port gets no gateway and
# no DNS: the internet, and the laptops that look at the robot's topics, stay on WiFi (or on the
# other Ethernet port).

LIDAR3D_CONF=/etc/default/rover-lidar-network
LIDAR3D_PROFILE=rover-lidar
LIDAR3D_DEFAULT_IP=192.168.0.1        # the multiScan's factory address
LIDAR3D_DEFAULT_PC_IP=192.168.0.101   # this computer on the lidar network

valid_ipv4() {
    local IFS=. o
    # shellcheck disable=SC2206  # split on the dots on purpose
    local parts=($1)
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    for o in "${parts[@]}"; do [ "$o" -le 255 ] || return 1; done
}

# 192.168.0.101 -> 192.168.0 (the lidar network is a /24)
ipv4_net24() { echo "${1%.*}"; }

# A value saved by an earlier run (LIDAR_PORT, LIDAR_IP, LIDAR_PC_IP)
lidar3d_saved() { sed -n "s/^$1=//p" "$LIDAR3D_CONF" 2>/dev/null | tail -n 1; }

# Wired ports with a network card behind them: not WiFi, bridges, Docker, CAN or the Jetson's USB
# gadget ports (usb0/usb1), the same rule network_interfaces uses
lidar3d_ethernet_ports() {
    local d n drv
    for d in "${SYS_CLASS_NET:-/sys/class/net}"/*; do
        n=$(basename "$d")
        [ "$(cat "$d/type" 2>/dev/null)" = 1 ] || continue
        [ -e "$d/device" ] || continue
        [ -d "$d/wireless" ] && continue
        drv=$(basename "$(readlink "$d/device/driver" 2>/dev/null)" 2>/dev/null)
        case "$drv" in configfs-gadget*|g_ether) continue ;; esac
        echo "$n"
    done
}

# Ports that carry a default route: the internet (or the laptops) are reached through them,
# so the lidar network must never be put there
default_route_ports() {
    ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") print $(i + 1)}' | sort -u
}

port_has_cable() { [ "$(cat "${SYS_CLASS_NET:-/sys/class/net}/$1/carrier" 2>/dev/null)" = 1 ]; }

# Other ports with an address on the lidar's network (WiFi at home is often 192.168.0.x): the
# two networks would clash, and either the lidar or that network stops working
lidar3d_subnet_clash() {
    local net port="$1"
    net=$(ipv4_net24 "$2")
    ip -4 -o addr show 2>/dev/null | awk -v p="$port" -v net="$net" \
        '$2 != p && $2 != "lo" { split($4, a, "/"); split(a[1], o, "."); if (o[1] "." o[2] "." o[3] == net) print $2 " (" a[1] ")" }'
}

# The port, the lidar's address and this computer's address: from the options, else from the
# last run, else found or asked. Sets lidar3d_port, lidar3d_ip, lidar3d_pc_ip, lidar3d_clash.
select_lidar3d_network() {
    local ports=() free=() live=() p routed choice answer
    lidar3d_ip="${ARG_LIDAR_IP:-$(lidar3d_saved LIDAR_IP)}"
    lidar3d_ip="${lidar3d_ip:-$LIDAR3D_DEFAULT_IP}"
    lidar3d_pc_ip="${ARG_LIDAR_PC_IP:-$(lidar3d_saved LIDAR_PC_IP)}"
    lidar3d_pc_ip="${lidar3d_pc_ip:-$LIDAR3D_DEFAULT_PC_IP}"
    lidar3d_port="${ARG_LIDAR_PORT:-$(lidar3d_saved LIDAR_PORT)}"

    [ "$ASSUME_YES" = true ] || lidar3d_explain

    mapfile -t ports < <(lidar3d_ethernet_ports)
    routed=$(default_route_ports)
    for p in "${ports[@]}"; do
        grep -qx "$p" <<<"$routed" && continue
        free+=("$p")
        port_has_cable "$p" && live+=("$p")
    done

    if [ -n "$ARG_LIDAR_PORT" ]; then
        printf '%s\n' "${ports[@]}" | grep -qx "$lidar3d_port" || {
            print_red "--lidar-port $lidar3d_port is not a wired network port here (found: ${ports[*]:-none})"; exit 1; }
    elif [ -n "$lidar3d_port" ] && printf '%s\n' "${free[@]}" | grep -qx "$lidar3d_port"; then
        :   # the port of the last run, still there and still free
    elif [ ${#free[@]} -eq 1 ]; then
        lidar3d_port="${free[0]}"
    elif [ ${#live[@]} -eq 1 ]; then
        lidar3d_port="${live[0]}"
    elif [ ${#free[@]} -eq 0 ]; then
        print_red "No free wired network port for the 3D lidar."
        [ ${#ports[@]} -gt 0 ] && print_red "  ${ports[*]} carries this computer's internet route, so the lidar network cannot go there."
        print_red "  Plug the lidar into another Ethernet port (a USB Ethernet adapter works), or give --lidar-port."
        print_red "  Nothing was changed."
        exit 1
    elif [ "$ASSUME_YES" = true ]; then
        print_red "Several free wired ports (${free[*]}) and none or several with a cable in: give --lidar-port."
        exit 1
    elif [ "$USE_WHIPTAIL" = true ]; then
        local items=()
        for p in "${free[@]}"; do
            if port_has_cable "$p"; then items+=("$p" "cable plugged in"); else items+=("$p" "no cable"); fi
        done
        choice=$(whiptail --backtitle "$WT_BACK" --title "3D lidar · Network port" --menu \
            "Which wired network port is the 3D lidar plugged into?\n\nPorts that carry the internet route are not listed." \
            16 70 ${#free[@]} "${items[@]}" 3>&1 1>&2 2>&3) || { echo "Cancelled. Nothing was changed."; exit 0; }
        lidar3d_port="$choice"
    else
        echo "Free wired network ports: ${free[*]} (cable plugged in: ${live[*]:-none})"
        while true; do
            read -r -p "Which one is the 3D lidar plugged into? " answer || no_input
            printf '%s\n' "${free[@]}" | grep -qx "$answer" && { lidar3d_port="$answer"; break; }
            echo "Please type one of: ${free[*]}"
        done
    fi

    if [ -n "$ARG_LIDAR_PORT" ] && grep -qx "$lidar3d_port" <<<"$routed"; then
        print_red "--lidar-port $lidar3d_port carries this computer's internet route; the lidar needs a port of its own."
        exit 1
    fi

    # this computer's address: only its last number is asked; the first three are the lidar's
    # network, shared by both (the last run's number, or 101, is the default)
    if [ -z "$ARG_LIDAR_PC_IP" ] && [ "$ASSUME_YES" != true ]; then
        local net last problem_text
        net=$(ipv4_net24 "$lidar3d_ip")
        last="${lidar3d_pc_ip##*.}"
        [ "$(ipv4_net24 "$lidar3d_pc_ip")" = "$net" ] || last="${LIDAR3D_DEFAULT_PC_IP##*.}"
        local text="The 3D lidar and this computer share one network: $net.x\n\n    3D lidar:        $lidar3d_ip   (fixed, set in the lidar)\n    This computer:   $net.___   on port $lidar3d_port\n\nrover-lidar-network.service gives $lidar3d_port this address at every boot.\n\nLast number for this computer (2-254, not ${lidar3d_ip##*.}):"
        while true; do
            if [ "$USE_WHIPTAIL" = true ]; then
                answer=$(whiptail --backtitle "$WT_BACK" --title "3D lidar · This computer's address" --inputbox "$text" 16 76 \
                    "$last" 3>&1 1>&2 2>&3) || { echo "Cancelled. Nothing was changed."; exit 0; }
            else
                echo -e "\n$text"
                read -r -p "Last number [$last]: " answer || no_input
                answer=${answer:-$last}
            fi
            answer="${answer// /}"
            if [[ "$answer" =~ ^[0-9]{1,3}$ ]] && lidar3d_check_ips "$lidar3d_ip" "$net.$answer" >/dev/null; then
                lidar3d_pc_ip="$net.$((10#$answer))"
                break
            fi
            problem_text="Please enter a number from 2 to 254 (not ${lidar3d_ip##*.}, that is the lidar)."
            if [ "$USE_WHIPTAIL" = true ]; then
                whiptail --backtitle "$WT_BACK" --title "3D lidar · This computer's address" --msgbox "$problem_text" 8 72
            else
                echo "$problem_text"
            fi
        done
    fi
    local problem
    problem=$(lidar3d_check_ips "$lidar3d_ip" "$lidar3d_pc_ip") || { print_red "$problem"; exit 1; }

    lidar3d_clash=$(lidar3d_subnet_clash "$lidar3d_port" "$lidar3d_ip" | paste -sd ' ' -)
    if [ -n "$lidar3d_clash" ]; then
        local warn net
        net=$(ipv4_net24 "$lidar3d_ip")
        warn="Another network port is already on $net.x:\n    $lidar3d_clash\n\nThe two networks would clash: the lidar, or that network, stops working.\nChange the lidar's address (SICK's web page or SOPAS) to another\nnetwork, then re-run with --lidar-ip and --lidar-pc-ip."
        if [ "$USE_WHIPTAIL" = true ]; then
            whiptail --backtitle "$WT_BACK" --title "3D lidar · Network clash" --msgbox "$warn" 14 78
        else
            print_yellow "$warn"
        fi
    fi
}

# Before the lidar questions: what choosing the 3D lidar sets up, the network service included
lidar3d_explain() {
    local step3="The lidar switched on in accessories.yaml,\n     so it starts with the robot driver."
    [ "$ROS_DISTRO" = jazzy ] || step3="On Humble the robot driver does not start it:\n     run its own launch command (shown at the end)."
    local text="Choosing the 3D lidar sets up three things:

  1. SICK's driver (sick_scan_xd), built from source in the workspace.

  2. A NETWORK SERVICE: rover-lidar-network.service
     At every boot, before the robot driver, it gives the lidar's
     Ethernet port a fixed address on the lidar's network.
     No gateway on that port: WiFi keeps the internet route.

  3. $step3

Next: the network port, then this computer's address on it."
    if [ "$USE_WHIPTAIL" = true ]; then
        whiptail --backtitle "$WT_BACK" --title "3D lidar · What gets set up" --msgbox "$text" 20 76
    else
        echo -e "\n$text\n"
    fi
}

# Prints the problem and fails when the two addresses do not work together
lidar3d_check_ips() {
    local lidar="$1" pc="$2"
    valid_ipv4 "$lidar" || { echo "The lidar address '$lidar' is not an IPv4 address."; return 1; }
    valid_ipv4 "$pc" || { echo "'$pc' is not an IPv4 address like $LIDAR3D_DEFAULT_PC_IP."; return 1; }
    [ "$(ipv4_net24 "$pc")" = "$(ipv4_net24 "$lidar")" ] ||
        { echo "$pc is not on the lidar's network: use $(ipv4_net24 "$lidar").2 to $(ipv4_net24 "$lidar").254."; return 1; }
    [ "$pc" != "$lidar" ] || { echo "$pc is the lidar's own address; pick another one."; return 1; }
    case "${pc##*.}" in 0|255) echo "$pc cannot be used (.0 and .255 are reserved)."; return 1 ;; esac
    return 0
}

# SICK's driver, from source like on the RVC robots: branch develop, built with -DROS_VERSION=2
install_sick_scan_xd() {
    mkdir -p "$WORKSPACE_DIR/src"
    clone_or_update "$SICK_REPO" "$SICK_BRANCH" "$WORKSPACE_DIR/src/sick_scan_xd"
    require_source sick_scan_xd
}

# The settings file the service reads, then the service itself, started once now
create_lidar3d_network_service() {
    {
        echo "# The SICK 3D lidar's network, read by /usr/sbin/rover-lidar-network at every boot."
        echo "# Written by setup_rover.sh; re-run it (--lidar-port, --lidar-ip, --lidar-pc-ip) to change."
        echo "LIDAR_PORT=$lidar3d_port"
        echo "LIDAR_IP=$lidar3d_ip"
        echo "LIDAR_PC_IP=$lidar3d_pc_ip"
        echo "PROFILE=$LIDAR3D_PROFILE"
    } | sudo tee "$LIDAR3D_CONF" >/dev/null

    render_template usr/sbin/rover-lidar-network | sudo tee /usr/sbin/rover-lidar-network >/dev/null
    sudo chmod +x /usr/sbin/rover-lidar-network
    render_template etc/systemd/system/rover-lidar-network.service | sudo tee /etc/systemd/system/rover-lidar-network.service >/dev/null

    [ -d /run/systemd/system ] || return 0     # an image build: started at the robot's first boot
    sudo systemctl daemon-reload
    sudo systemctl enable rover-lidar-network.service >/dev/null 2>&1
    [ "$IN_CONTAINER" = true ] && return 0      # the host owns the network ports
    sudo systemctl restart rover-lidar-network.service
}

# The driver's jazzy branch starts the multiScan from accessories.yaml (key multiscan). Only the
# keys the installer owns are set; everything else in the file stays the user's.
#   multiscan_patch KEY...   (default: active hostname udp_receiver_ip)
multiscan_config() { echo "$ROVER_ROS2_DIR/roverrobotics_driver/config/accessories.yaml"; }
multiscan_supported() { grep -qs '^multiscan:' "$(multiscan_config)"; }

# the value the installer writes for one key
multiscan_value() {
    case "$1" in
        active) echo "true" ;;
        hostname) echo "\"$lidar3d_ip\"" ;;
        udp_receiver_ip) echo "\"$lidar3d_pc_ip\"" ;;
    esac
}

multiscan_patch() {
    local f keys=("$@") key
    f=$(multiscan_config)
    multiscan_supported || return 0
    [ ${#keys[@]} -gt 0 ] || keys=(active hostname udp_receiver_ip)
    for key in "${keys[@]}"; do
        # only inside the multiscan: block; keeps the indent and the comment after the value
        sed -i -E "/^multiscan:/,/^[^[:space:]#]/ s#^([[:space:]]+$key:[[:space:]]*)(\"[^\"]*\"|[A-Za-z0-9.]+)#\1$(multiscan_value "$key")#" "$f"
    done
}

# Before the driver is updated: the keys that still hold the installer's values (from the last
# run's settings file) go back to the repository's, so they cannot clash with the update.
# Sets multiscan_unpatched to the keys it put back, for multiscan_patch after the update.
multiscan_unpatch() {
    local f head key current mine
    multiscan_unpatched=()
    f=$(multiscan_config)
    [ -f "$LIDAR3D_CONF" ] && [ -d "$ROVER_ROS2_DIR/.git" ] && multiscan_supported || return 0
    head=$(git -C "$ROVER_ROS2_DIR" show HEAD:roverrobotics_driver/config/accessories.yaml 2>/dev/null) || return 0
    local lidar3d_ip lidar3d_pc_ip       # the values of the last run, for multiscan_value
    lidar3d_ip=$(lidar3d_saved LIDAR_IP); lidar3d_pc_ip=$(lidar3d_saved LIDAR_PC_IP)
    for key in active hostname udp_receiver_ip; do
        current=$(multiscan_key "$key" < "$f")
        mine=$(multiscan_value "$key")
        [ "$current" = "$mine" ] || continue
        [ "$current" = "$(multiscan_key "$key" <<<"$head")" ] && continue
        sed -i -E "/^multiscan:/,/^[^[:space:]#]/ s#^([[:space:]]+$key:[[:space:]]*)(\"[^\"]*\"|[A-Za-z0-9.]+)#\1$(multiscan_key "$key" <<<"$head")#" "$f"
        multiscan_unpatched+=("$key")
    done
}

# KEY's value in the multiscan: block of accessories.yaml on stdin
multiscan_key() {
    awk -v k="$1" '/^multiscan:/ {b = 1; next} b && /^[^[:space:]#]/ {b = 0}
        b && $1 == k ":" {print $2; exit}'
}
