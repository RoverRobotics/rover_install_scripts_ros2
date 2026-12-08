# shellcheck shell=bash
# lib/gps.sh: u-blox GPS driver, service and watchdog.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

install_gps_driver() {
    # already there: apt refuses to touch a held package, and would report a failure
    package_installed "ros-$ROS_DISTRO-ublox-gps" ||
        try_install_package "ros-$ROS_DISTRO-ublox-gps" || return 1
    # settings live in accessories.yaml; hold the driver so an upgrade cannot change how it reads them
    sudo apt-mark hold "ros-$ROS_DISTRO-ublox-gps" >/dev/null
    return 0
}

create_gps_service() {
    # shellcheck disable=SC2034  # read by the template through render_template
    local accessories="$WORKSPACE_DIR/install/roverrobotics_driver/share/roverrobotics_driver/config/accessories.yaml"

    # ExecCondition: exit 0 runs the GPS, 1 skips the service without a failure or a restart
    render_template usr/local/sbin/rover-gps-active | sudo tee /usr/local/sbin/rover-gps-active >/dev/null
    sudo chmod +x /usr/local/sbin/rover-gps-active

    render_template usr/local/sbin/reset_ublox_usb.sh | sudo tee /usr/local/sbin/reset_ublox_usb.sh >/dev/null
    sudo chmod +x /usr/local/sbin/reset_ublox_usb.sh

    echo "$USER ALL=(root) NOPASSWD: /usr/local/sbin/reset_ublox_usb.sh" \
        | sudo tee /etc/sudoers.d/rover-ublox >/dev/null
    sudo chmod 0440 /etc/sudoers.d/rover-ublox
    if ! sudo visudo -cf /etc/sudoers.d/rover-ublox >/dev/null 2>&1; then
        sudo rm -f /etc/sudoers.d/rover-ublox
        print_yellow "  sudoers drop-in failed validation and was removed;"
        print_yellow "  the service will not be able to reset the GPS over USB."
    fi

    render_template etc/systemd/system/rover-ublox.service | sudo tee /etc/systemd/system/rover-ublox.service >/dev/null
    add_ros_env /etc/systemd/system/rover-ublox.service

    # start the GPS as soon as the receiver is plugged in
    render_template etc/udev/rules.d/56-rover-ublox.rules | sudo tee /etc/udev/rules.d/56-rover-ublox.rules >/dev/null
    sudo udevadm control --reload-rules >/dev/null 2>&1

    create_gps_watchdog

    sudo systemctl daemon-reload
    sudo systemctl enable rover-ublox.service
    sudo systemctl enable --now gps-watchdog.timer
}

# The driver can stay up while publishing nothing, which systemd cannot see; judge /fix.
create_gps_watchdog() {
    render_template usr/local/sbin/gps-probe | sudo tee /usr/local/sbin/gps-probe >/dev/null
    sudo chmod +x /usr/local/sbin/gps-probe

    render_template usr/sbin/gps-watchdog | sudo tee /usr/sbin/gps-watchdog >/dev/null
    sudo chmod +x /usr/sbin/gps-watchdog

    render_template etc/systemd/system/gps-watchdog.service | sudo tee /etc/systemd/system/gps-watchdog.service >/dev/null

    render_template etc/systemd/system/gps-watchdog.timer | sudo tee /etc/systemd/system/gps-watchdog.timer >/dev/null
}
