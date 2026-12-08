# shellcheck shell=bash
# lib/realsense.sh: JetPack/CUDA and the Intel RealSense SDK, ROS wrapper, service and watchdog.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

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
            # the pinned realsense-ros does not build against an older SDK
            local have rs_default=no
            have=$(sed -n 's/^Version: *//p' /usr/local/lib/pkgconfig/realsense2.pc 2>/dev/null)
            if [ "$(printf '%s\n' "${have:-0}" "${LIBREALSENSE_VERSION#v}" | sort -V | head -n1)" != "${LIBREALSENSE_VERSION#v}" ]; then
                rs_default=yes
                print_yellow "  librealsense ${have:-of unknown version} is older than $LIBREALSENSE_VERSION, which the ROS wrapper needs"
            fi
            ask_yes_no "librealsense already appears installed.\nRebuild it (the longest step)?" $rs_default rs_rebuild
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

        # the pinned release (LIBREALSENSE_VERSION in setup_rover.sh), not master
        cd "$HOME" || return 1
        wget -qO libuvc_installation.sh \
            "$LIBREALSENSE_REPO/raw/$LIBREALSENSE_VERSION/scripts/libuvc_installation.sh" || {
            print_red "  Could not download libuvc_installation.sh ($LIBREALSENSE_VERSION)"; return 1; }

        # Intel's script builds whatever master is that day (it downloads master.zip), even
        # from a release tag; build the same release instead. Unpinned is no fallback.
        local rs_src="librealsense-${LIBREALSENSE_VERSION#v}"
        sed -i -e "s|^wget .*/archive/master\\.zip\$|wget -O master.zip $LIBREALSENSE_REPO/archive/refs/tags/$LIBREALSENSE_VERSION.zip|" \
               -e "s|librealsense-master|$rs_src|" libuvc_installation.sh
        if ! grep -q "/archive/refs/tags/$LIBREALSENSE_VERSION\.zip\$" libuvc_installation.sh || \
           grep -qE 'archive/master|librealsense-master' libuvc_installation.sh; then
            print_red "  Could not pin the librealsense source to $LIBREALSENSE_VERSION in"
            print_red "  libuvc_installation.sh; upstream may have changed"
            return 1
        fi
        print_italic "  librealsense $LIBREALSENSE_VERSION"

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

        # Intel's script makes a swap file when the system has none. A container
        # cannot turn swap on, and under 'bash -e' the failed swapon ends the build.
        if [ "$IN_CONTAINER" = true ]; then
            sed -i '/swapon --show | wc -l/,/^fi$/d' libuvc_installation.sh
            if grep -q 'swapon' libuvc_installation.sh; then
                print_yellow "  libuvc_installation.sh still sets up swap; upstream may have changed"
            fi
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
        # amd64 and is already configured by tools/ros2_installation.sh, so try it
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
        # the ROS packages carry no udev rules, so only a logged-in desktop user could open the camera
        if curl -fsSL "$LIBREALSENSE_REPO/raw/$LIBREALSENSE_VERSION/config/99-realsense-libusb.rules" -o /tmp/99-realsense-libusb.rules; then
            sudo install -m 644 /tmp/99-realsense-libusb.rules /etc/udev/rules.d/99-realsense-libusb.rules
            rm -f /tmp/99-realsense-libusb.rules
            sudo udevadm control --reload-rules >/dev/null 2>&1; sudo udevadm trigger >/dev/null 2>&1
        else
            print_yellow "  Could not download the camera's udev rules; the boot service may not be able to open it"
        fi
        return 0
    fi

    print_italic "  building realsense-ros in the workspace"
    mkdir -p "$WORKSPACE_DIR/src"
    clone_or_update "$REALSENSE_ROS_REPO" "$REALSENSE_ROS_VERSION" \
                    "$WORKSPACE_DIR/src/realsense-ros"
    rm -f "$WORKSPACE_DIR/src/realsense-ros/COLCON_IGNORE"     # left by tools/uninstall.sh --realsense
    require_source realsense-ros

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
    render_template usr/local/sbin/reset_realsense_usb.sh | sudo tee /usr/local/sbin/reset_realsense_usb.sh >/dev/null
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

    render_template etc/systemd/system/rover-realsense.service | sudo tee /etc/systemd/system/rover-realsense.service >/dev/null

    add_ros_env /etc/systemd/system/rover-realsense.service

    create_realsense_watchdog

    sudo systemctl daemon-reload
    sudo systemctl enable rover-realsense.service
    sudo systemctl enable --now realsense-watchdog.timer
}

# The node can stay up while publishing nothing, which systemd cannot see; judge the topic.
create_realsense_watchdog() {
    render_template usr/local/sbin/realsense-probe | sudo tee /usr/local/sbin/realsense-probe >/dev/null
    sudo chmod +x /usr/local/sbin/realsense-probe

    render_template usr/sbin/realsense-watchdog | sudo tee /usr/sbin/realsense-watchdog >/dev/null
    sudo chmod +x /usr/sbin/realsense-watchdog

    render_template etc/systemd/system/realsense-watchdog.service | sudo tee /etc/systemd/system/realsense-watchdog.service >/dev/null

    render_template etc/systemd/system/realsense-watchdog.timer | sudo tee /etc/systemd/system/realsense-watchdog.timer >/dev/null
}
