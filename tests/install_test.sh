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

# --- option without its value ----------------------------------------------------------
timeout 10 ./setup_rover.sh -y -r > /tmp/run4.log 2>&1
rc=$?
check "-r without a value exits 1 (got $rc)" [ "$rc" -eq 1 ]
check "-r without a value says so" grep -q "needs a value" /tmp/run4.log

echo
if [ "$FAILED" -eq 0 ]; then echo "ALL CHECKS PASSED (ROS 2 $ROS_DISTRO)"; else echo "SOME CHECKS FAILED (ROS 2 $ROS_DISTRO)"; fi
exit $FAILED
