# shellcheck shell=bash
# lib/workspace.sh: The rover workspace: apt packages, rosdep, and the per-robot patches applied before colcon build.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

# Configs ship device_port: "can0"; follow the udev rename. Local edit --
# clone_or_update shelves it across a pull and puts it back.
# With arguments: only those config files.
patch_device_port() {
    local cfgdir="$ROVER_ROS2_DIR/roverrobotics_driver/config"
    local patched=0 files=("$@")

    [ -d "$cfgdir" ] || return 0

    # Only the CAN robots. zero / pro use /dev/rover-* serial ports.
    [ ${#files[@]} -gt 0 ] || files=(miti_config.yaml mini_config.yaml
                                     mega_config.yaml max_65_config.yaml max_100_config.yaml
                                     max_130_config.yaml max_150_config.yaml)
    for f in "${files[@]}"; do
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

# The installer's own edits go back before the driver is updated, so that only the user's edits
# can clash with the update: a clash costs the whole file, tuned gains included.
# patch_device_port and the pad map step make them again after the update.
driver_configs_unpatch() {
    local f
    unpatched_configs=()
    [ -d "$ROVER_ROS2_DIR/.git" ] || return 0
    for f in "$ROVER_ROS2_DIR"/roverrobotics_driver/config/*_config.yaml; do
        grep -qs "device_port: *\"$CAN_IFACE\"" "$f" || continue
        # upstream's own "rovercan" is not the installer's edit
        git -C "$ROVER_ROS2_DIR" show "HEAD:roverrobotics_driver/config/${f##*/}" 2>/dev/null |
            grep 'device_port: *"can0"' >/dev/null || continue
        unpatched_configs+=("${f##*/}")
        sed -i "/device_port:/ s|\"$CAN_IFACE\"|\"can0\"|g" "$f"
    done
    multiscan_unpatch                     # the 3D lidar keys in accessories.yaml (lib/lidar3d.sh)
    local errors="$INSTALL_ERRORS"       # an edited map is judged later, against the map wanted now
    restore_stock_configs >/dev/null
    INSTALL_ERRORS="$errors"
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

# True when config file $1 is exactly as some commit of $2 had it, so not edited by the user.
# Without git history there is nothing to compare with, and the answer is yes.
pad_config_is() {
    local hash
    git -C "$ROVER_ROS2_DIR" rev-parse -q --git-dir >/dev/null 2>&1 || return 0
    hash=$(git -C "$ROVER_ROS2_DIR" hash-object "roverrobotics_driver/config/$1") || return 0
    git -C "$ROVER_ROS2_DIR" rev-list --objects --all -- "roverrobotics_driver/config/$2" | grep -q "^$hash"
}

# $1 has the user's own changes. Say so, and make it an install error when the user chose a map ($2)
# but the buttons still follow the other one ($3): the emergency stop is then on another button.
keep_edited_pad_config() {
    local wanted other
    wanted=$(diff "$1" "$2" | grep -c '^[<>]')
    other=$(diff "$1" "$3" | grep -c '^[<>]')
    if [ "$wanted" -le "$other" ] || { [ -z "$pad_map_saved" ] && [ "$pad_map_chosen" != true ]; }; then
        print_italic "  ${1##*/} has your own changes; left as it is"
        return
    fi
    print_red "  ${1##*/} has your own changes and NOT the gamepad map you chose"
    print_red "  The emergency stop can be on another button. Copy your changes, then run:"
    print_red "    git -C $ROVER_ROS2_DIR checkout HEAD -- roverrobotics_driver/config/${1##*/}"
    print_red "  and this installer again."
    INSTALL_ERRORS="${INSTALL_ERRORS}  - ${1##*/}: the gamepad map was not changed, because the file has your own changes\n"
}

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
        if [ -f "$dst" ] && ! pad_config_is "${dst##*/}" "${dst##*/}" && ! pad_config_is "${dst##*/}" "${src##*/}"; then
            git -C "$ROVER_ROS2_DIR" show "HEAD:roverrobotics_driver/config/${dst##*/}" > "$JP6_BACKUP_DIR/stock.tmp" 2>/dev/null
            keep_edited_pad_config "$dst" "$src" "$JP6_BACKUP_DIR/stock.tmp"
            rm -f "$JP6_BACKUP_DIR/stock.tmp"
            continue
        fi
        # taken once only, so a re-run cannot back up an already-patched file
        [ -f "$dst" ] && [ ! -f "$bak" ] && cp "$dst" "$bak"
        cp "$src" "$dst"
        print_green "  Applied JetPack 6 map to ${pad}_controller_config.yaml"
    done
}

# Undo apply_jp6_configs: only a file that holds the JetPack 6 map is changed back
restore_stock_configs() {
    local cfg=roverrobotics_driver/config restored=0 name bak

    for pad in ps4 ps5; do
        name="${pad}_controller_config.yaml"
        bak="$JP6_BACKUP_DIR/$name.stock"
        if [ ! -f "$bak" ] || [ ! -f "$ROVER_ROS2_DIR/$cfg/$name" ]; then continue; fi
        if ! pad_config_is "$name" "${pad}_controller_config_jp6.yaml"; then
            if ! pad_config_is "$name" "$name"; then
                git -C "$ROVER_ROS2_DIR" show "HEAD:$cfg/$name" > "$JP6_BACKUP_DIR/stock.tmp" 2>/dev/null
                keep_edited_pad_config "$ROVER_ROS2_DIR/$cfg/$name" "$JP6_BACKUP_DIR/stock.tmp" \
                                       "$ROVER_ROS2_DIR/$cfg/${pad}_controller_config_jp6.yaml"
                rm -f "$JP6_BACKUP_DIR/stock.tmp"
            fi
            continue
        fi
        # the current upstream file, not a backup that may be older
        git -C "$ROVER_ROS2_DIR" checkout -q HEAD -- "$cfg/$name" 2>/dev/null || cp "$bak" "$ROVER_ROS2_DIR/$cfg/$name"
        restored=$((restored+1))
    done

    [ "$restored" -gt 0 ] && print_green "  Restored the stock gamepad map ($restored file(s))"
    return 0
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

# Must run before colcon build: launch files and configs are copied into
# install/ at build time. Runs even when the repo was not re-cloned.
driver_tree_sum() {
    find "$ROVER_ROS2_DIR/roverrobotics_driver/launch" "$ROVER_ROS2_DIR/roverrobotics_driver/config" \
         "$ROVER_ROS2_DIR/roverrobotics_description" -type f -print0 2>/dev/null | sort -z | xargs -0 md5sum 2>/dev/null | md5sum
}
