#!/bin/bash
# Installs a Rover Pro with setup_rover.sh in a clean ROS 2 container, the way a user would,
# and checks the result. Run by CI (.github/workflows/ci.yml) in ros:humble-ros-base and
# ros:jazzy-ros-base; to run it by hand (throwaway container, from the repository root):
#
#   docker run --rm -v "$PWD":/src:ro ros:jazzy-ros-base bash /src/tests/install_test.sh
#
# What it checks:
#   1. a fresh unattended install (-y, udev on) exits 0, builds the rover packages, puts the
#      user in dialout and installs the udev rules, and the driver launch files load
#   2. a re-run with -g ps4 rebuilds, and the installed teleop launch then uses the PS4 pad
#   3. the same command again changes nothing, so it does not rebuild
#   4. every other robot (re-run with -r): zero, mini_2wd, mini, miti, miti_65, mega, and max
#      with 13 and 15 inch wheels. For each: exit 0, its launch files load, and the installed
#      <robot>.launch.py points at a config and a URDF that exist, and the URDF builds (xacro).
#      For the MAX, the wheel choice reaches max.launch.py and max_teleop.launch.py.
#      CAN robots run with --no-can: the CAN adapter itself needs real hardware.
#   5. jetson/setup_jetson_can.sh writes no CAN files of its own, and the check it uses to leave
#      files that are already installed alone (rendered templates count, an edited one does not)
#   6. tools/ros2_installation.sh leaves exactly one apt source for packages.ros.org and no
#      "Conflicting values set for option Signed-By": over an old ros2.list, on a re-run, and
#      without ros2-apt-source
#   7. tools/uninstall.sh purges the leftover config only of packages it removed, not others
# Not covered (needs real hardware or systemd): CAN, RealSense, services, the gamepad itself.

# no set -u: ROS setup.bash reads unset variables
export DEBIAN_FRONTEND=noninteractive
export USER="${USER:-$(id -un)}"

SRC="${SRC:-/src}"
FAILED=0
# check "what" command...   passes when the command succeeds
# (the command's own output goes to /tmp/checks.log)
check() { local what="$1"; shift; if "$@" >>/tmp/checks.log 2>&1; then echo "PASS: $what"; else echo "FAIL: $what"; FAILED=1; fi; }
# check_not "what" command...   passes when the command fails
check_not() { local what="$1"; shift; if "$@" >>/tmp/checks.log 2>&1; then echo "FAIL: $what"; FAILED=1; else echo "PASS: $what"; fi; }

echo "::group::Prepare the container"
apt-get update -qq
apt-get install -y -qq sudo git udev >/dev/null
# a writable copy, as a user would have after git clone
WORK=$(mktemp -d)
cp -a "$SRC/." "$WORK/"
cd "$WORK" || exit 1
echo "::endgroup::"

OPTS=(--robot pro -y --no-realsense --no-can --no-jetpack)
WS="$HOME/rover_workspace"
TELEOP="$WS/install/roverrobotics_driver/share/roverrobotics_driver/launch/pro_teleop.launch.py"
pad() { grep -ho "ps[45]_controller.launch.py" "$TELEOP" 2>/dev/null | head -1; }
builds() { grep -c "Building the workspace" "$1"; }

# --- 1. fresh install ---------------------------------------------------------------
echo "::group::1. Fresh install (ROS 2 $ROS_DISTRO)"
./setup_rover.sh "${OPTS[@]}" > /tmp/run1.log 2>&1
rc=$?
cat /tmp/run1.log
echo "::endgroup::"
check "fresh install exits 0 (got $rc)" [ "$rc" -eq 0 ]
check_not "no errors reported" grep -q "WITH ERRORS" /tmp/run1.log
check_not "apt-utils installed first (no delayed package configuration)" \
    grep -q "delaying package configuration" /tmp/run1.log
check "default pad is PS5 (got '$(pad)')" [ "$(pad)" = "ps5_controller.launch.py" ]
check "$USER is in dialout" grep -qw dialout <<<"$(id -nG "$USER")"
check "udev rules give the serial ports to dialout" \
    [ "$(grep -c 'GROUP:="dialout"' /etc/udev/rules.d/55-roverrobotics.rules 2>/dev/null)" -ge 7 ]
check_not "no 0777 udev rule" grep -q 'MODE:="0777"' /etc/udev/rules.d/55-roverrobotics.rules

# shellcheck source=/dev/null
source "/opt/ros/$ROS_DISTRO/setup.bash"
# shellcheck source=/dev/null
check "workspace install/setup.bash sources" source "$WS/install/setup.bash"
for p in roverrobotics_driver roverrobotics_description roverrobotics_input_manager; do
    check "package $p built" ros2 pkg prefix "$p"
done
for lf in pro.launch.py pro_teleop.launch.py navigation_launch.py; do
    check "$lf loads" timeout 60 ros2 launch roverrobotics_driver "$lf" --show-args
done

# --- 2. re-run with another pad ------------------------------------------------------
echo "::group::2. Re-run with -g ps4"
./setup_rover.sh "${OPTS[@]}" -g ps4 > /tmp/run2.log 2>&1
rc=$?
cat /tmp/run2.log
echo "::endgroup::"
check "re-run with -g ps4 exits 0 (got $rc)" [ "$rc" -eq 0 ]
check "re-run with -g ps4 rebuilds" [ "$(builds /tmp/run2.log)" -gt 0 ]
check "installed teleop now uses PS4 (got '$(pad)')" [ "$(pad)" = "ps4_controller.launch.py" ]

# --- 3. nothing changed ---------------------------------------------------------------
echo "::group::3. Same command again"
./setup_rover.sh "${OPTS[@]}" -g ps4 > /tmp/run3.log 2>&1
rc=$?
cat /tmp/run3.log
echo "::endgroup::"
check "unchanged re-run exits 0 (got $rc)" [ "$rc" -eq 0 ]
check "unchanged re-run does not rebuild" [ "$(builds /tmp/run3.log)" -eq 0 ]

# --- 4. every other robot ----------------------------------------------------------------
SHARE_DRV="$WS/install/roverrobotics_driver/share/roverrobotics_driver"
SHARE_DESC="$WS/install/roverrobotics_description/share/roverrobotics_description"

# installed <robot>.launch.py -> its config and URDF exist, and the URDF builds
check_robot_files() {
    local robot="$1" lf cfg urdf
    lf="$SHARE_DRV/launch/$robot.launch.py"
    cfg=$(grep -oE "'[a-z0-9_]+_config\.yaml'" "$lf" | head -1 | tr -d "'")
    urdf=$(grep -oE "urdf/[a-z0-9_]+\.urdf" "$lf" | head -1)
    check "$robot: launch file names a config ($cfg)" [ -n "$cfg" ]
    check "$robot: config $cfg is installed" [ -f "$SHARE_DRV/config/$cfg" ]
    check "$robot: URDF $urdf is installed" [ -f "$SHARE_DESC/${urdf:-none}" ]
    check "$robot: URDF $urdf builds (xacro)" xacro "$SHARE_DESC/$urdf"
}
check_robot_files pro

robot_run() {   # robot_run <name> <setup_rover.sh options...>
    local name="$1" log="/tmp/robot_$1.log" robot rc
    shift
    robot="${name%%_wheel*}"
    echo "::group::4. Re-run as $name"
    ./setup_rover.sh "${OPTS_COMMON[@]}" "$@" > "$log" 2>&1
    rc=$?
    cat "$log"
    echo "::endgroup::"
    check "$name: re-run exits 0 (got $rc)" [ "$rc" -eq 0 ]
    check_not "$name: no errors reported" grep -q "WITH ERRORS" "$log"
    # shellcheck source=/dev/null
    source "$WS/install/setup.bash"
    check "$name: $robot.launch.py loads" timeout 60 ros2 launch roverrobotics_driver "$robot.launch.py" --show-args
    check "$name: ${robot}_teleop.launch.py loads" \
        timeout 60 ros2 launch roverrobotics_driver "${robot}_teleop.launch.py" --show-args
    check_robot_files "$robot"
}

OPTS_COMMON=(-y --no-realsense --no-can --no-jetpack)
for robot in zero mini_2wd mini miti miti_65 mega; do
    robot_run "$robot" -r "$robot"
done
for wheel in 13 15; do
    robot_run "max_wheel$wheel" -r max -w "$wheel"
    check "max -w $wheel: max.launch.py uses max_${wheel}0_config.yaml" \
        grep -q "'max_${wheel}0_config.yaml'" "$SHARE_DRV/launch/max.launch.py"
    check "max -w $wheel: max.launch.py uses max_${wheel}0.urdf" \
        grep -q "urdf/max_${wheel}0.urdf" "$SHARE_DRV/launch/max.launch.py"
    check "max -w $wheel: max_teleop.launch.py uses max_${wheel}0_config.yaml" \
        grep -q "'max_${wheel}0_config.yaml'" "$SHARE_DRV/launch/max_teleop.launch.py"
    check_not "max -w $wheel: patch found the paths it rewrites (no 'hand-edited' warning)" \
        grep -q "hand-edited" "/tmp/robot_max_wheel$wheel.log"
done

# --- the helper scripts live in jetson/ and tools/; only setup_rover.sh is at the top -----------
check "only setup_rover.sh is at the top level" [ "$(ls ./*.sh)" = "./setup_rover.sh" ]
check "jetson/setup_jetson_gamepad.sh --help names its own path" \
    grep -q "jetson/setup_jetson_gamepad.sh" <<<"$(./jetson/setup_jetson_gamepad.sh --help)"
check "jetson/setup_jetson_can.sh is executable" [ -x jetson/setup_jetson_can.sh ]
check "tools/ros2_installation.sh --help names its own path" \
    grep -q "tools/ros2_installation.sh" <<<"$(./tools/ros2_installation.sh --help)"
check "tools/uninstall.sh --help names its own path" \
    grep -q "tools/uninstall.sh" <<<"$(./tools/uninstall.sh --help)"

# --- 5. CAN files: jetson/setup_jetson_can.sh and setup_rover.sh install the same ones -------
# (the Jetson script itself needs a Jetson; this checks the shared templates and the check it uses)
check_not "jetson/setup_jetson_can.sh writes no enablecan or can.service of its own" \
    grep -qE 'tee /(usr/sbin/enablecan|etc/systemd/system/can\.service)' jetson/setup_jetson_can.sh
can_check() {   # can_check <bash code>: run it with lib/common.sh and lib/can.sh loaded
    # shellcheck disable=SC2016  # expanded by the inner bash
    bash -c 'BASEDIR=$1; source lib/common.sh; source lib/can.sh; eval "$2"' _ "$WORK" "$1"
}
# shellcheck disable=SC2016  # expanded by the inner bash
can_check 'for f in "${CAN_FILES[@]}"; do mkdir -p "/$(dirname "$f")"; render_template "$f" > "/$f"; done'
check "CAN files rendered from files/ count as installed" can_check can_files_installed
echo "# edited by hand" >> /usr/sbin/enablecan
check "a changed enablecan is reported" grep -qx /usr/sbin/enablecan <<<"$(can_check can_files_installed)"
check_not "a changed enablecan does not count as installed" can_check can_files_installed

# --- 6. ROS apt source: never a second one next to ros2-apt-source -------------------------------
ros_sources() { grep -lsE '^[^#]*packages\.ros\.org/ros2/ubuntu' /etc/apt/sources.list /etc/apt/sources.list.d/*; }
ros_install_run() {   # ros_install_run <label>: run tools/ros2_installation.sh, then check the sources
    echo "::group::6. tools/ros2_installation.sh ($1)"
    ./tools/ros2_installation.sh -d "$ROS_DISTRO" -p base -y > "/tmp/ros_$1.log" 2>&1
    local rc=$?
    cat "/tmp/ros_$1.log"
    apt-get update > "/tmp/ros_$1_update.log" 2>&1
    echo "::endgroup::"
    check "ros2_installation.sh ($1) exits 0 (got $rc)" [ "$rc" -eq 0 ]
    check "($1) exactly one apt source for packages.ros.org (got: $(ros_sources | tr '\n' ' '))" \
        [ "$(ros_sources | grep -c .)" -eq 1 ]
    check_not "($1) apt update reports no conflicting Signed-By" grep -q "Conflicting values" "/tmp/ros_$1_update.log"
}
# an older version of the script wrote ros2.list next to the image's ros2-apt-source
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/ros-archive-keyring.gpg] http://packages.ros.org/ros2/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") main" \
    > /etc/apt/sources.list.d/ros2.list
check "an old ros2.list reproduces the Signed-By conflict" \
    grep -q "Conflicting values" <<<"$(apt-get update 2>&1)"
ros_install_run old-ros2-list
check_not "the old ros2.list is removed" [ -e /etc/apt/sources.list.d/ros2.list ]
ros_install_run rerun
# without ros2-apt-source the script installs it (or, if GitHub cannot be reached, writes ros2.list)
apt-get purge -y -qq ros2-apt-source >/dev/null 2>&1
ros_install_run no-apt-source

# --- 7. uninstall purges only the leftover config of what it removes ------------------------------
# nano has a config file (/etc/nanorc), so removing it leaves it in state rc
apt-get install -y -qq nano >/dev/null 2>&1 && apt-get remove -y -qq nano >/dev/null 2>&1
rc_state() { dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null | tr -d ' '; }
check "nano is removed with its config left (state rc, got '$(rc_state nano)')" [ "$(rc_state nano)" = rc ]
echo "::group::7. tools/uninstall.sh -y --realsense"
./tools/uninstall.sh -y --realsense > /tmp/uninstall.log 2>&1
cat /tmp/uninstall.log
echo "::endgroup::"
check "uninstall leaves an unrelated removed package's config alone (nano: '$(rc_state nano)')" \
    [ "$(rc_state nano)" = rc ]

# --- option without its value ----------------------------------------------------------
timeout 10 ./setup_rover.sh -y -r > /tmp/run4.log 2>&1
rc=$?
check "-r without a value exits 1 (got $rc)" [ "$rc" -eq 1 ]
check "-r without a value says so" grep -q "needs a value" /tmp/run4.log

echo
if [ "$FAILED" -eq 0 ]; then echo "ALL CHECKS PASSED (ROS 2 $ROS_DISTRO)"; else echo "SOME CHECKS FAILED (ROS 2 $ROS_DISTRO)"; fi
exit $FAILED
