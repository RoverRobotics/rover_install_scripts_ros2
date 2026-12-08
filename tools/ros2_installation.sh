#!/usr/bin/env bash
set -uo pipefail

#########################################################################
# Script Name   : ROS 2 Installer (Humble / Jazzy)                      #
# Description   : Installs ROS 2 on Ubuntu Jammy (22.04) or Noble       #
#                 (24.04). Idempotent, safe to re-run.                 #
# Author        : Shashank Sharma                                       #
# Email         : shashank@roverrobotics.com                            #
#########################################################################

### ---------- Defaults ----------
DISTRO=""
PACKAGE=""
FORCE=false
DO_UPGRADE=false
REFRESH_KEYS=false

### ---------- Helpers ----------
msg() { printf "\033[1;32m%s\033[0m\n" "$*"; }
warn(){ printf "\033[1;33m%s\033[0m\n" "$*"; }
err() { printf "\033[1;31m%s\033[0m\n" "$*" >&2; }

usage() {
  cat <<'EOF_USAGE'
ROS 2 installer (Humble / Jazzy) for Ubuntu Jammy / Noble

Usage: ./tools/ros2_installation.sh [options]

With no options the script prompts for the distro and package set.

Options:
  -d, --distro SEL     1 or "humble" | 2 or "jazzy"
  -p, --package SEL    1 or "desktop" | 2 or "base"
  -y, --yes            Non-interactive apt (DEBIAN_FRONTEND=noninteractive)
  -f, --force          Install even if the Ubuntu release does not match
                       the requested ROS 2 distro
      --upgrade        Also run a full 'apt-get upgrade' first. Off by
                       default: on a Jetson this can pull in an L4T or
                       kernel upgrade you did not ask for.
      --refresh-keys   Update the ROS apt source and key (the ros2-apt-source
                       package) even if they are present. Use this if
                       'apt update' reports a signature error.
  -h, --help           Show this message

Examples:
  ./tools/ros2_installation.sh                    # interactive
  ./tools/ros2_installation.sh -d 1 -p 1 -y       # humble, desktop, unattended
  ./tools/ros2_installation.sh -d jazzy -p base
  ./tools/ros2_installation.sh -d humble -p base --force
EOF_USAGE
}

map_distro() {
  local d="${1,,}"
  case "$d" in
    1|"humble") echo "humble" ;;
    2|"jazzy")  echo "jazzy"  ;;
    *) err "Invalid distro selection: '$1' (use 1=humble, 2=jazzy)"; exit 1 ;;
  esac
}

map_package() {
  local p="${1,,}"
  case "$p" in
    1|"desktop") echo "desktop" ;;
    2|"base"|"ros-base") echo "ros-base" ;;
    *) err "Invalid package selection: '$1' (use 1=desktop, 2=base)"; exit 1 ;;
  esac
}

# One at a time: a single apt-get call under 'set -e' aborted the script
# after ROS was already installed if any one package was missing.
apt_try() {
  local failed=()
  local p
  for p in "$@"; do
    if apt_get install -y "$p" >/dev/null 2>&1; then
      msg "  $p"
    else
      warn "  $p (failed)"
      failed+=("$p")
    fi
  done
  if [ ${#failed[@]} -gt 0 ]; then
    warn "Could not install: ${failed[*]}"
    return 1
  fi
  return 0
}

### ---------- ROS 2 apt source helpers ----------
# Exactly one apt source for packages.ros.org. The ROS 2 docs set it up with the
# ros2-apt-source package (/etc/apt/sources.list.d/ros2.sources, with its own key,
# updated when the key changes); the ros:* Docker images ship it too. Older versions
# of this script wrote ROS_LIST with the key in ROS_KEYRING instead. Both at once make
# every 'apt-get update' fail with "Conflicting values set for option Signed-By".
ROS_LIST="/etc/apt/sources.list.d/ros2.list"
ROS_KEYRING="/usr/share/keyrings/ros-archive-keyring.gpg"

# Working apt sources for packages.ros.org/ros2 other than ROS_LIST, one file per line:
# enabled, for packages (not only deb-src), and for this Ubuntu release
other_ros_sources() {
  local f
  for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
    [[ -f "$f" && "$f" != "$ROS_LIST" ]] || continue
    grep -qE "^[[:space:]]*deb[[:space:]].*packages\.ros\.org/ros2/ubuntu/?[[:space:]]+${UBUNTU_CODENAME}([[:space:]]|\$)" "$f" && echo "$f"
  done
  for f in /etc/apt/sources.list.d/*.sources; do
    [[ -f "$f" ]] || continue
    awk -v rel="$UBUNTU_CODENAME" 'BEGIN { RS=""; IGNORECASE=1 }
      { t = "\n" tolower($0) "\n"; gsub(/\n#[^\n]*/, "", t) }
      t ~ /packages\.ros\.org\/ros2\/ubuntu/ && t ~ /\ntypes:([^\n]*[ \t])?deb[ \t\n]/ &&
      t ~ ("\nsuites:([^\n]*[ \t])?" rel "[ \t\n]") && t !~ /\nenabled:[ \t]*(no|false|0)/ { found = 1 }
      END { exit !found }' "$f" && echo "$f"
  done
  return 0
}

# ROS_LIST is ours: drop it when another file already configures the repository
drop_duplicate_ros_list() {
  local others
  others="$(other_ros_sources)"
  if [[ -f "$ROS_LIST" && -n "$others" ]]; then
    sudo rm -f "$ROS_LIST"
    msg "Removed $ROS_LIST: the ROS repository is already set up in $(echo "$others" | tr '\n' ' ')"
  fi
  if [[ "$(echo "$others" | grep -c .)" -gt 1 ]]; then
    warn "More than one apt source for packages.ros.org: $(echo "$others" | tr '\n' ' ')"
    warn "apt may report 'Conflicting values set for option Signed-By'; keep only one of them."
  fi
}

# The official ros2-apt-source package, latest release (as the ROS 2 docs install it)
ros2_apt_source_deb() {
  local ver deb
  ver="$(curl -fsSL https://api.github.com/repos/ros-infrastructure/ros-apt-source/releases/latest \
         | grep -F '"tag_name"' | awk -F'"' '{print $4}')"
  [[ -n "$ver" ]] || return 1
  deb="$(mktemp --suffix=.deb)"
  if curl -fsSL -o "$deb" \
       "https://github.com/ros-infrastructure/ros-apt-source/releases/download/${ver}/ros2-apt-source_${ver}.${UBUNTU_CODENAME}_all.deb" \
     && sudo dpkg -i "$deb" >/dev/null; then
    rm -f "$deb"
    msg "Installed ros2-apt-source $ver (the ROS apt source and key)"
    return 0
  fi
  rm -f "$deb"
  return 1
}

fetch_ros_key() {
  msg "Installing ROS keyring..."
  if ! sudo curl -fsSL https://raw.githubusercontent.com/ros/rosdistro/master/ros.key -o "$ROS_KEYRING"; then
    err "Failed to download the ROS signing key. Check your internet connection."
    exit 1
  fi
}

# ros2-apt-source when possible; ROS_LIST only when GitHub cannot be reached, and
# never next to another source for the same repository
install_ros_apt_source() {
  local others
  others="$(other_ros_sources)"
  if [[ -n "$others" ]]; then
    if [[ "$REFRESH_KEYS" == true ]] && dpkg -s ros2-apt-source >/dev/null 2>&1; then
      ros2_apt_source_deb || warn "Could not update ros2-apt-source; keeping the installed one."
    elif [[ "$REFRESH_KEYS" == true ]] && echo "$others" | tr '\n' '\0' | xargs -0 grep -qsF "$ROS_KEYRING"; then
      fetch_ros_key
    elif [[ "$REFRESH_KEYS" == true ]]; then
      warn "The ROS apt source in $(echo "$others" | tr '\n' ' ')uses its own key, which this script does not replace."
    else
      msg "ROS apt source already set up: $(echo "$others" | tr '\n' ' ')"
    fi
    return 0
  fi
  # a ros2.sources the user disabled stays disabled, so check that there is a working source now
  if ros2_apt_source_deb && [[ -n "$(other_ros_sources)" ]]; then
    return 0
  fi
  warn "Could not set up ros2-apt-source (is GitHub reachable?); writing $ROS_LIST instead."
  if [[ ! -f "$ROS_KEYRING" || "$REFRESH_KEYS" == true ]]; then
    fetch_ros_key
  fi
  local repo_line
  repo_line="deb [arch=$(dpkg --print-architecture) signed-by=${ROS_KEYRING}] http://packages.ros.org/ros2/ubuntu ${UBUNTU_CODENAME} main"
  if [[ ! -f "$ROS_LIST" ]] || ! grep -Fq "$repo_line" "$ROS_LIST"; then
    msg "Configuring ROS APT repository..."
    echo "$repo_line" | sudo tee "$ROS_LIST" >/dev/null
  fi
}

### ---------- Parse args ----------
# An option that takes a value must have one: without it, `shift 2` fails and the loop never ends
need_value() {
  if [[ $# -lt 2 || -z "$2" || "$2" == -* ]]; then
    echo "Option $1 needs a value (see --help)" >&2
    exit 1
  fi
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--distro)     need_value "$@"; DISTRO="$2"; shift 2 ;;
    -p|--package)    need_value "$@"; PACKAGE="$2"; shift 2 ;;
    -y|--yes)        export DEBIAN_FRONTEND=noninteractive; shift ;;
    -f|--force)      FORCE=true; shift ;;
    --upgrade)       DO_UPGRADE=true; shift ;;
    --refresh-keys)  REFRESH_KEYS=true; shift ;;
    -h|--help)       usage; exit 0 ;;
    *) err "Unknown option: $1"; echo; usage; exit 1 ;;
  esac
done

# sudo drops DEBIAN_FRONTEND, so pass it on explicitly
apt_get() { sudo env ${DEBIAN_FRONTEND:+DEBIAN_FRONTEND="$DEBIAN_FRONTEND"} apt-get "$@"; }

### ---------- Detect OS ----------
# /etc/os-release, not lsb_release. That binary lives in lsb-release, which
# this script installs further down.
if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  UBUNTU_CODENAME="${VERSION_CODENAME:-${UBUNTU_CODENAME:-}}"
else
  UBUNTU_CODENAME=""
fi

if [[ -z "$UBUNTU_CODENAME" ]]; then
  err "Could not determine the Ubuntu codename from /etc/os-release."
  exit 1
fi

### ---------- Interactive prompts if missing ----------
if [[ -z "$DISTRO" ]]; then
  echo "Choose ROS 2 distro:"
  echo "  [1] Humble (Ubuntu 22.04 jammy)"
  echo "  [2] Jazzy  (Ubuntu 24.04 noble)"
  read -r DISTRO
fi
DISTRO="$(map_distro "$DISTRO")" || exit 1

if [[ -z "$PACKAGE" ]]; then
  echo "Choose package set:"
  echo "  [1] desktop"
  echo "  [2] base (ros-base)"
  read -r PACKAGE
fi
INSTALL_PACKAGE="$(map_package "$PACKAGE")" || exit 1

### ---------- OS guard ----------
case "$DISTRO" in
  humble) REQUIRED_OS="jammy" ;;
  jazzy)  REQUIRED_OS="noble" ;;
esac

if [[ "$UBUNTU_CODENAME" != "$REQUIRED_OS" && "$FORCE" != true ]]; then
  warn "=================================================="
  warn "Requested ROS 2 '$DISTRO' expects Ubuntu '$REQUIRED_OS'."
  warn "Detected: '$UBUNTU_CODENAME'. Use --force to continue anyway."
  warn "=================================================="
  exit 1
fi

msg "Proceeding with: ROS 2 '$DISTRO' ($INSTALL_PACKAGE) on Ubuntu '$UBUNTU_CODENAME'"

### ---------- Pre-reqs ----------
# a ROS_LIST left by an older version of this script next to ros2-apt-source fails this update
drop_duplicate_ros_list
apt_get update
# apt-utils first, so debconf configures the packages below right away (no "delaying package configuration")
apt_get install -y apt-utils
apt_get install -y curl gnupg2 lsb-release software-properties-common build-essential locales
sudo add-apt-repository -y universe

### ---------- Locale ----------
# ROS 2 needs UTF-8; on LANG=C colcon and rosdep raise UnicodeDecodeError
if ! locale | grep -qiE 'LANG=.*(UTF-8|utf8)'; then
  msg "Configuring en_US.UTF-8 locale..."
  sudo locale-gen en_US en_US.UTF-8
  sudo update-locale LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8
  export LANG=en_US.UTF-8
  export LC_ALL=en_US.UTF-8
fi

### ---------- Optional full upgrade ----------
if [[ "$DO_UPGRADE" == true ]]; then
  msg "Running full system upgrade (--upgrade)..."
  apt_get update
  apt_get -y upgrade
else
  msg "Skipping full system upgrade (pass --upgrade to enable)."
fi

### ---------- ROS 2 APT source ----------
install_ros_apt_source
drop_duplicate_ros_list

if ! apt_get update; then
  err "'apt-get update' failed."
  err "If the error mentions an expired or invalid signature, re-run with --refresh-keys."
  exit 1
fi

### ---------- Install ROS 2 ----------
PKG_NAME="ros-${DISTRO}-${INSTALL_PACKAGE}"
msg "Installing ${PKG_NAME} ..."
if ! apt_get install -y "${PKG_NAME}"; then
  err "Failed to install ${PKG_NAME}."
  err "Check that '${UBUNTU_CODENAME}' actually has packages for ROS 2 '${DISTRO}'."
  exit 1
fi

# reported individually: a missing package is a warning, not a dead script
msg "Installing development tools..."
apt_try \
  python3-argcomplete \
  python3-colcon-clean \
  python3-colcon-common-extensions \
  python3-rosdep \
  python3-vcstool \
  ros-dev-tools \
  || warn "Some development tools were not installed (see above). ROS 2 itself is fine."

### ---------- rosdep init/update (idempotent) ----------
if [[ ! -e /etc/ros/rosdep/sources.list.d/20-default.list ]]; then
  msg "Initializing rosdep..."
  sudo rosdep init || warn "rosdep init failed; you can retry it later."
fi
rosdep update || warn "rosdep update failed; you can retry it later."

### ---------- Shell setup ----------
BASHRC="$HOME/.bashrc"
ROS_SOURCE_LINE="source /opt/ros/${DISTRO}/setup.bash"
COLCON_SOURCE_LINE="source /usr/share/colcon_argcomplete/hook/colcon-argcomplete.bash"

# a last line without a newline would be joined to the line appended here
if [[ -s "$BASHRC" && -n "$(tail -c1 "$BASHRC")" ]]; then echo >> "$BASHRC"; fi
if ! grep -Fq "$ROS_SOURCE_LINE" "$BASHRC"; then
  echo "$ROS_SOURCE_LINE" >> "$BASHRC"
  msg "Appended to ~/.bashrc: $ROS_SOURCE_LINE"
fi
if [[ -f /usr/share/colcon_argcomplete/hook/colcon-argcomplete.bash ]] \
   && ! grep -Fq "$COLCON_SOURCE_LINE" "$BASHRC"; then
  echo "$COLCON_SOURCE_LINE" >> "$BASHRC"
  msg "Appended to ~/.bashrc: $COLCON_SOURCE_LINE"
fi

# Source for current session safely (avoid set -u issues in ROS setup)
set +u
if [[ -f "/opt/ros/${DISTRO}/setup.bash" ]]; then
  # shellcheck disable=SC1090
  source "/opt/ros/${DISTRO}/setup.bash"
fi
set -u

msg "Success! Installed ROS 2 '${DISTRO}' (${INSTALL_PACKAGE})."
echo
echo "ROS 2 '${DISTRO}' (${INSTALL_PACKAGE}) installed on Ubuntu '${UBUNTU_CODENAME}'."
echo "Open a new terminal, or run:  source /opt/ros/${DISTRO}/setup.bash"
echo
echo "Next step, set up your rover:"
echo "    ./setup_rover.sh"
