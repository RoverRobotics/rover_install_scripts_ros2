# shellcheck shell=bash
# lib/imu.sh: BNO055 IMU service, USB reset and watchdog.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

# Flushes the BNO055 UART before each driver start, so a desynced port cannot sustain a restart loop.
create_bno055_reset() {
    render_template usr/local/sbin/reset_bno055_usb.sh | sudo tee /usr/local/sbin/reset_bno055_usb.sh >/dev/null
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
    # shellcheck disable=SC2034  # read by the template through render_template
    local accessories="$WORKSPACE_DIR/install/roverrobotics_driver/share/roverrobotics_driver/config/accessories.yaml"

    render_template usr/local/sbin/rover-imu-active | sudo tee /usr/local/sbin/rover-imu-active >/dev/null
    sudo chmod +x /usr/local/sbin/rover-imu-active

    render_template etc/systemd/system/rover-bno055.service | sudo tee /etc/systemd/system/rover-bno055.service >/dev/null

    add_ros_env /etc/systemd/system/rover-bno055.service
}

# The node can stay up while publishing nothing, which systemd cannot see; judge the topic.
create_bno055_watchdog() {
    render_template usr/local/sbin/imu-probe | sudo tee /usr/local/sbin/imu-probe >/dev/null
    sudo chmod +x /usr/local/sbin/imu-probe

    render_template usr/sbin/imu-watchdog | sudo tee /usr/sbin/imu-watchdog >/dev/null
    sudo chmod +x /usr/sbin/imu-watchdog

    render_template etc/systemd/system/imu-watchdog.service | sudo tee /etc/systemd/system/imu-watchdog.service >/dev/null

    render_template etc/systemd/system/imu-watchdog.timer | sudo tee /etc/systemd/system/imu-watchdog.timer >/dev/null
}
