# shellcheck shell=bash
# lib/common.sh: Output, prompts, progress display, sudo/apt helpers and templates used by every step.
# Sourced by setup_rover.sh; uses its settings and the helpers in lib/common.sh.

# Every file this installer writes onto the system (services, timers, watchdogs, CAN scripts,
# udev rules) lives under files/ at the path it is installed to, e.g.
# files/etc/systemd/system/can.service. @NAME@ in a template is replaced by the value of the
# shell variable NAME (a local of the calling function works too); everything else is copied
# as it is. Usage: render_template etc/systemd/system/can.service | sudo tee /etc/systemd/system/can.service
render_template() {
    local tmpl="$BASEDIR/files/$1" content name
    if [ ! -f "$tmpl" ]; then
        print_red "Missing template files/$1 (is the repository complete?)" >&2
        return 1
    fi
    content=$(cat "$tmpl"; echo x)          # the x keeps trailing newlines
    content=${content%x}
    for name in $(grep -oE '@[A-Za-z_][A-Za-z0-9_]*@' "$tmpl" | sort -u | tr -d @); do
        if [ -z "${!name+set}" ]; then
            print_red "files/$1 needs the variable $name, which is not set" >&2
            return 1
        fi
        content=${content//"@$name@"/"${!name}"}
    done
    printf '%s' "$content"
}

RED="\e[31m"
GREEN="\e[32m"
YELLOW="\e[33m"
BOLD="\e[1m"
ITALICBLUE="\e[3;94m"
BOLDBLUE="\e[1;94m"
ENDCOLOR="\e[0m"

print_red() {
    echo -e "$RED${1} $ENDCOLOR"
}
print_green() {
    echo -e "$GREEN${1} $ENDCOLOR"
}
print_yellow() {
    echo -e "$YELLOW${1} $ENDCOLOR"
}
print_bold() {
    echo -e "$BOLD${1} $ENDCOLOR"
}
print_italic() {
    echo -e "$ITALICBLUE${1} $ENDCOLOR"
}
print_boldblue(){
    echo -e "$BOLDBLUE${1} $ENDCOLOR"
}
print_next_install() {
    install_number=$((install_number+1))
    local t=""
    [ -n "$INSTALL_START" ] && t="   ($(fmt_dur $((SECONDS-INSTALL_START))) elapsed)"
    print_bold "[$install_number/$install_total]: ${1}${t}"
}

fmt_dur() { printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )); }

# Run a long command with its output in $INSTALL_LOG and a live status line:
# spinner, bar, elapsed and remaining time against the usual duration ($2 s).
run_with_progress() {
    local label="$1" est="$2"; shift 2
    echo "=== $(date '+%F %T') $label: $*" >> "$INSTALL_LOG"
    if [ ! -t 1 ]; then
        echo "  $label (usually about $(fmt_dur "$est"))..."
        "$@" >> "$INSTALL_LOG" 2>&1
        local rc=$?
        [ $rc -eq 0 ] && echo "  done: $label" || echo "  FAILED: $label (details in $INSTALL_LOG)"
        return $rc
    fi
    local mark; mark=$(wc -l < "$INSTALL_LOG")
    "$@" >> "$INSTALL_LOG" 2>&1 &
    # shellcheck disable=SC1003  # the spinner's last character is a literal backslash
    local pid=$! start=$SECONDS spin='|/-\' i=0 c el pct fill bar left line cols w=20
    trap 'kill $pid 2>/dev/null; printf "\n"; exit 130' INT
    while kill -0 "$pid" 2>/dev/null; do
        el=$((SECONDS - start))
        pct=$(( est > 0 ? el * 100 / est : 0 )); [ $pct -gt 99 ] && pct=99
        fill=$(( pct * w / 100 ))
        bar=$(printf '%*s' "$fill" '' | tr ' ' '#')$(printf '%*s' $((w - fill)) '' | tr ' ' '.')
        if [ "$el" -le "$est" ]; then left="about $(fmt_dur $((est - el))) left"
        else left="taking longer than usual"; fi
        cols=$(tput cols 2>/dev/null || echo 80)
        c=${spin:i%4:1}; i=$((i + 1))
        line=$(printf '  %s %s  [%s] %3d%%  %s elapsed, %s' "$c" "$label" "$bar" "$pct" "$(fmt_dur $el)" "$left")
        printf '\r\033[K%s' "${line:0:$((cols - 1))}"
        sleep 0.25
    done
    wait "$pid"; local rc=$?
    trap - INT
    el=$((SECONDS - start))
    printf '\r\033[K'
    if [ $rc -eq 0 ]; then
        print_green "  done: $label ($(fmt_dur $el))"
    else
        print_red "  FAILED: $label after $(fmt_dur $el). Its last output (full log: $INSTALL_LOG):"
        tail -n +$((mark + 1)) "$INSTALL_LOG" | tail -n 15 | sed 's/^/    /'
    fi
    return $rc
}

# Output is hidden behind the progress line, so a password prompt would be too:
# ask once up front and keep the sudo timestamp fresh until the installer exits.
start_sudo_keepalive() {
    [ -n "$SUDO_KEEPALIVE_STARTED" ] && return 0
    SUDO_KEEPALIVE_STARTED=1
    # sudo -v can ask for a password even where every command is allowed without one
    sudo -n true 2>/dev/null || sudo -v || { print_red "This installer needs sudo."; exit 1; }
    ( while kill -0 $$ 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) &
}

# apt fails at once when another apt holds the lock (unattended-upgrades, NVIDIA's
# docker setup after nvidia-jetpack). Wait up to 10 min instead, for this run only;
# the file also covers the apt calls inside Intel's RealSense script.
start_apt_lock_wait() {
    [ -n "$APT_LOCK_WAIT_STARTED" ] && return 0
    APT_LOCK_WAIT_STARTED=1
    echo 'DPkg::Lock::Timeout "600";' | sudo tee "$APT_LOCK_CONF" >/dev/null
    trap 'sudo -n rm -f "$APT_LOCK_CONF"' EXIT
}

# Parallel jobs for the RealSense build: one per core, at most one per 2 GB of RAM
# so a small Jetson does not run out of memory, never fewer than Intel's 2.
build_jobs() {
    local cores mem_gb jobs
    cores=$(nproc 2>/dev/null || echo 2)
    mem_gb=$(awk '/MemTotal/ {print int($2 / 1048576)}' /proc/meminfo 2>/dev/null)
    if [ -z "$mem_gb" ] || [ "$mem_gb" -le 0 ]; then
        jobs=2
    else
        jobs=$cores
        [ $((mem_gb / 2)) -lt "$jobs" ] && jobs=$((mem_gb / 2))
    fi
    [ "$jobs" -lt 2 ] && jobs=2
    echo "$jobs"
}

early_yesno() {
    # Usage: early_yesno "question" yes|no ; returns 0 for yes
    if [ "$EARLY_WT" = true ]; then
        local def=""; [ "$2" = no ] && def="--defaultno"
        whiptail --backtitle "$EARLY_BACK" --title "ROS 2" $def --yesno "$1" 16 74
        return
    fi
    local yn hint="Y/n"; [ "$2" = no ] && hint="y/N"
    read -r -p "$(echo -e "$1") [$hint]: " yn
    case "${yn:-$2}" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

yes_no() { [ "$1" = true ] && echo "yes" || echo "no"; }

ask_yes_no() {
    # Usage: ask_yes_no "Question text" default_yes_or_no result_var_name
    local question="$1"
    local default="$2"   # "yes" or "no"
    local __resultvar="$3"
    local answer

    if [ "$ASSUME_YES" = true ]; then
        answer="$default"
    elif [ "$USE_WHIPTAIL" = true ]; then
        local height=10
        local width=70
        if [ "$default" = "no" ]; then
            whiptail --backtitle "$WT_BACK" --title "Rover Setup" --defaultno --yesno "$question" $height $width
        else
            whiptail --backtitle "$WT_BACK" --title "Rover Setup" --yesno "$question" $height $width
        fi
        local exitstatus=$?
        if [ $exitstatus -eq 0 ]; then
            answer="yes"
        else
            answer="no"
        fi
    else
        # Fallback to CLI
        while true; do
            if [ "$default" = "no" ]; then
                read -r -p "$question [y/N]: " yn
                yn=${yn:-n}
            else
                read -r -p "$question [Y/n]: " yn
                yn=${yn:-y}
            fi
            case "$yn" in
                [Yy]* ) answer="yes"; break ;;
                [Nn]* ) answer="no"; break ;;
                * ) echo "Please answer yes or no." ;;
            esac
        done
    fi

    # sets the caller's variable (named in $3) without eval
    if [ "$answer" = "yes" ]; then
        printf -v "$__resultvar" '%s' true
    else
        printf -v "$__resultvar" '%s' false
    fi
}

# A last line without a newline would be joined to the next line appended
end_with_newline() {
    if [ -s "$1" ] && [ -n "$(tail -c1 "$1")" ]; then
        if [ -w "$1" ]; then echo >> "$1"; else echo | sudo tee -a "$1" >/dev/null; fi
    fi
}

# Clone, or update in place. Plain `git clone` fails when the dir exists.
clone_or_update() {
    local url="$1"
    local branch="$2"     # a branch or a tag; may be empty for the repo default
    local dest="$3"
    local name
    name="$(basename "$dest")"

    if [ -d "$dest/.git" ]; then
        print_italic "  $name already present, updating"
        local updated=true        # judged by the checkout or pull below: a tag that is already here needs no network
        run_with_progress "Fetching $name" 20 git -C "$dest" fetch --prune --tags origin

        # patch_* below edits tracked files, so --ff-only would refuse and the robot
        # would silently keep old code. Shelve, fast-forward, restore.
        local stashed=0
        if ! git -C "$dest" diff --quiet 2>/dev/null; then
            if git -C "$dest" stash push -q -m "rover-setup $(date +%F)" 2>/dev/null; then
                stashed=1
                print_italic "  Shelved local changes to $name"
            else
                print_red "  Could not shelve local changes in $dest"
                print_red "  $name NOT updated: it keeps the code already on disk"
                INSTALL_ERRORS="${INSTALL_ERRORS}  - $name was not updated\n"
                return 0
            fi
        fi

        if [ -n "$branch" ] && git -C "$dest" rev-parse -q --verify "refs/tags/$branch" >/dev/null; then
            # a pinned tag: check it out, there is nothing to pull
            if git -C "$dest" checkout -q "$branch" >/dev/null 2>&1; then
                print_green "  $name at $branch"
            else
                updated=false
                print_red "  Could not check out $branch in $name: it keeps the code already on disk"
                print_red "    inspect with: git -C $dest status"
            fi
        else
            if { [ -z "$branch" ] || git -C "$dest" checkout "$branch" >/dev/null 2>&1; } &&
               git -C "$dest" pull --ff-only >/dev/null 2>&1; then
                print_green "  Updated $name"
            else
                updated=false
                print_red "  Could not fast-forward $name: it keeps the code already on disk"
                print_red "    inspect with: git -C $dest status"
            fi
        fi
        [ "$updated" = true ] || INSTALL_ERRORS="${INSTALL_ERRORS}  - $name was not updated (details in $INSTALL_LOG)\n"

        if [ "$stashed" -eq 1 ]; then
            if git -C "$dest" stash pop -q >/dev/null 2>&1; then
                print_green "  Restored local changes to $name"
            else
                # keep every local change that fits; only the clashing files take the update
                local clash
                clash=$(git -C "$dest" diff --name-only --diff-filter=U)
                while IFS= read -r file; do
                    [ -n "$file" ] || continue
                    if git -C "$dest" cat-file -e "HEAD:$file" 2>/dev/null; then
                        git -C "$dest" checkout -q HEAD -- "$file"
                        print_red "  Your changes to $file clash with the update; it now has the updated version"
                        case "$file" in */config/*) INSTALL_ERRORS="${INSTALL_ERRORS}  - your changes to $file were not kept (git -C $dest stash show -p)\n" ;; esac
                    else
                        git -C "$dest" rm -q -f --cached -- "$file" >/dev/null 2>&1
                        rm -f "${dest:?}/$file"
                        print_italic "  $file was removed by the update"
                    fi
                done <<< "$clash"
                git -C "$dest" reset -q
                print_yellow "  A copy of all your changes is kept: git -C $dest stash show -p"
            fi
        fi
        return 0
    fi

    if [ -d "$dest" ]; then
        print_yellow "  $dest exists but is not a git repository. Leaving it alone."
        return 1
    fi

    if [ -n "$branch" ]; then
        run_with_progress "Cloning $name" 30 git clone "$url" -b "$branch" "$dest"
    else
        run_with_progress "Cloning $name" 30 git clone "$url" "$dest"
    fi

    if [ $? -ne 0 ]; then
        print_red "  Failed to clone $name${branch:+ (branch: $branch)}"
        return 1
    fi
    print_green "  Successfully cloned $name"
    return 0
}

package_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'ok installed'; }

try_install_package() {
    local package=$1
    if run_with_progress "Installing $package" 45 sudo apt-get install -y "$package"; then
        return 0
    else
        print_red "Error encountered while installing $package."
        return 1
    fi
}
