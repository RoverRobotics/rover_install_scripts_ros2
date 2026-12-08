# shellcheck shell=bash
# lib/services.sh: The driver service that starts the rover at boot.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

# The robot from roverrobotics_ros2_docker, started at boot or by hand
docker_robot_running() {
    systemctl is-active --quiet rover-docker.service 2>/dev/null ||
        [ -n "$(sudo docker ps -q -f 'name=^rover-ros2$' 2>/dev/null)" ]
}

# Define the install service functions
create_startup_script() {
    # shellcheck disable=SC2034  # read by the template through render_template
    local robot_type=$1
    # absolute paths: systemd does not expand ~ or read .bashrc
    render_template usr/sbin/roverrobotics | sudo tee /usr/sbin/roverrobotics

    sudo chmod +x /usr/sbin/roverrobotics
}

create_startup_service() {
    render_template etc/systemd/system/roverrobotics.service | sudo tee /etc/systemd/system/roverrobotics.service

    local unit=/etc/systemd/system/roverrobotics.service
    add_ros_env "$unit"
    if [ "$install_imu" = true ]; then
        create_imu_service
    fi

    sudo systemctl daemon-reload
    sudo systemctl enable roverrobotics.service
}

create_imu_service() {
    if [ ! -f "$ROVER_ROS2_DIR/roverrobotics_driver/launch/imu.launch.py" ]; then
        print_yellow "  imu.launch.py is not in $ROVER_ROS2_DIR; update the driver"
        print_yellow "  repository or rover-bno055.service cannot start."
    fi
    # the IMU owns its port reset in rover-bno055.service, so the driver unit needs none
    create_bno055_reset
    create_bno055_service
    create_bno055_watchdog
    sudo systemctl daemon-reload
    sudo systemctl enable rover-bno055.service
    sudo systemctl enable --now imu-watchdog.timer
}
