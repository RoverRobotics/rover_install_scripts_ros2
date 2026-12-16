# shellcheck shell=bash
# lib/middleware.sh: ROS 2 middleware (Fast DDS, Cyclone DDS, Zenoh) and ROS_DOMAIN_ID for shells and services.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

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

# The robot's real network ports: WiFi and Ethernet with a device behind them, not
# bridges, Docker, CAN or the Jetson's USB gadget ports (usb0/usb1). Those with an address come first,
# then WiFi, which may just not be connected yet. Use only the first 3: with loopback and 4 others,
# Cyclone DDS cannot start any ROS node. The 3D lidar's port is left out: the lidar speaks no ROS,
# and with that port in the list laptops on WiFi stopped seeing the robot's topics (tested on an
# RVC rover with a multiScan).
network_interfaces() {
    local d n drv wifi=() without=() lidar_port
    lidar_port="${lidar3d_port:-$(lidar3d_saved LIDAR_PORT)}"
    for d in /sys/class/net/*; do
        n=$(basename "$d")
        [ -n "$lidar_port" ] && [ "$n" = "$lidar_port" ] && continue
        [ "$(cat "$d/type" 2>/dev/null)" = 1 ] || continue
        [ -e "$d/device" ] || continue
        drv=$(basename "$(readlink "$d/device/driver" 2>/dev/null)" 2>/dev/null)
        case "$drv" in configfs-gadget*|g_ether) continue ;; esac
        if ip -4 -o addr show dev "$n" 2>/dev/null | grep inet >/dev/null; then echo "$n"
        elif [ -d "$d/wireless" ]; then wifi+=("$n")
        else without+=("$n"); fi
    done
    [ ${#wifi[@]} -eq 0 ] || printf '%s\n' "${wifi[@]}"
    [ ${#without[@]} -eq 0 ] || printf '%s\n' "${without[@]}"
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
        for n in $(network_interfaces | head -n 3); do
            echo "        <NetworkInterface name=\"$n\" presence_required=\"false\"/>"
        done
        echo '      </Interfaces>'
        echo '    </General>'
        echo '  </Domain>'
        echo '</CycloneDDS>'
    } | sudo tee "$CYCLONE_XML" >/dev/null
    n=$(network_interfaces | tail -n +4 | tr '\n' ' ')
    [ -z "$n" ] || print_yellow "  Cyclone DDS can use 3 network ports; left out: $n(edit $CYCLONE_XML to swap them)"

    # Ubuntu's 208 KB receive buffer is smaller than one camera image: readers of a raw image
    # topic then get nothing. This is only the limit; Cyclone asks for 1 MB.
    render_template etc/sysctl.d/60-rover-ros.conf | sudo tee /etc/sysctl.d/60-rover-ros.conf >/dev/null
    [ "$IN_CONTAINER" = true ] || sudo sysctl -q -p /etc/sysctl.d/60-rover-ros.conf

    # Linux leaves multicast off on loopback; Cyclone discovery on lo needs it, at every boot
    render_template etc/systemd/system/lo-multicast.service | sudo tee /etc/systemd/system/lo-multicast.service >/dev/null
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
                    -e 's/^After=network-online.target roverrobotics.service$/After=network-online.target/' \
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
    # a failed upgrade of an installed package is no reason to drop the middleware
    try_install_package "ros-$ROS_DISTRO-rmw-cyclonedds-cpp" ||
        package_installed "ros-$ROS_DISTRO-rmw-cyclonedds-cpp" || return 1
    write_cyclone_config
    # every login shell and every service must agree, or nodes do not see each other
    set_rmw_env "RMW_IMPLEMENTATION=rmw_cyclonedds_cpp" "CYCLONEDDS_URI=file://$CYCLONE_XML"
    return 0
}

# Ubuntu deletes a user's shared memory when their last login ends. Fast DDS talks through it (and Zenoh
# and Cyclone can), so the services would stop hearing each other as soon as someone logs out. Lingering
# keeps the user's session. For every middleware: a later switch must not depend on a re-run.
keep_shared_memory() {
    # /run/systemd/system: only where systemd runs; an image build has neither logins nor services
    if [ "$IN_CONTAINER" = true ] || [ ! -d /run/systemd/system ] || [ -e "/var/lib/systemd/linger/$USER" ]; then return 0; fi
    if sudo loginctl enable-linger "$USER"; then
        mkdir -p "$JP6_BACKUP_DIR" && touch "$JP6_BACKUP_DIR/linger"     # for tools/uninstall.sh
    else
        print_red "  Could not run 'loginctl enable-linger $USER': ROS stops working when you log out"
        INSTALL_ERRORS="${INSTALL_ERRORS}  - ROS will stop working when $USER logs out (sudo loginctl enable-linger $USER)\n"
    fi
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
# With the 3D lidar (ZENOH_ROUTER_LISTEN, set in setup_rover.sh) the router also listens on the
# robot's networks, so a laptop on WiFi can link to it; 0.0.0.0 rather than [::] for the IPv6 reason above.
write_zenoh_config() {
    local before
    sudo mkdir -p "$ZENOH_DIR"
    before=$(cat "$ZENOH_ROUTER_JSON" 2>/dev/null)
    {
        echo '{'
        echo '  mode: "router",'
        echo "  listen: { endpoints: [\"${ZENOH_ROUTER_LISTEN:-tcp/127.0.0.1:7447}\"] },"
        echo '  connect: { endpoints: [] },'
        echo '  scouting: { multicast: { enabled: false }, gossip: { enabled: true } },'
        echo '}'
    } | sudo tee "$ZENOH_ROUTER_JSON" >/dev/null
    zenoh_router_changed=false
    [ -n "$before" ] && [ "$before" != "$(cat "$ZENOH_ROUTER_JSON")" ] && zenoh_router_changed=true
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
    render_template usr/sbin/rover-zenohd | sudo tee /usr/sbin/rover-zenohd >/dev/null
    sudo chmod +x /usr/sbin/rover-zenohd

    render_template etc/systemd/system/rover-zenohd.service | sudo tee /etc/systemd/system/rover-zenohd.service >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable --now rover-zenohd.service >/dev/null 2>&1
    # a running router keeps its old settings until it restarts
    if [ "$zenoh_router_changed" = true ] && systemctl is-active --quiet rover-zenohd.service 2>/dev/null; then
        sudo systemctl restart rover-zenohd.service
    fi
}

setup_zenoh() {
    try_install_package "ros-$ROS_DISTRO-rmw-zenoh-cpp" ||
        package_installed "ros-$ROS_DISTRO-rmw-zenoh-cpp" || return 1
    drop_lo_multicast
    write_zenoh_config
    create_zenohd_service
    set_rmw_env "RMW_IMPLEMENTATION=rmw_zenoh_cpp" \
                "ZENOH_SESSION_CONFIG_URI=$ZENOH_SESSION_JSON" \
                "ZENOH_ROUTER_CONFIG_URI=$ZENOH_ROUTER_JSON"
    return 0
}
