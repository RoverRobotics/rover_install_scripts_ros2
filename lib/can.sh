# shellcheck shell=bash
# lib/can.sh: USB-CAN adapter: udev name, gs_usb, enablecan, can.service, watchdog and self-test.
# Sourced by setup_rover.sh and jetson/setup_jetson_can.sh, which install the same files from the
# same templates; uses the helpers in lib/common.sh.

# The CAN settings, in one place for both scripts. The files/ templates read them through
# render_template.
CAN_IFACE=rovercan   # stable udev name; canN is not stable across boots
CAN_VID=1d50         # gs_usb: CANable / candleLight / InnoMaker USB2CAN V3.3
CAN_PID=606f
CAN_BITRATE=500000
CAN_DBITRATE=2000000

create_can_service() {
    # udev rule first: stable name by USB VID:PID
    render_template etc/udev/rules.d/99-can-usb.rules | sudo tee /etc/udev/rules.d/99-can-usb.rules >/dev/null
    sudo udevadm control --reload-rules >/dev/null 2>&1

    # gs_usb: only Jetson needs anything here. Mainline kernels (x86, Pi) ship
    # it and autoload from the USB modalias; L4T does not ship it at all.
    if [ "$IS_TEGRA" = true ]; then
        if modinfo gs_usb >/dev/null 2>&1; then
            # not always autoloaded on L4T, so pin it at boot
            render_template etc/modules-load.d/gs_usb.conf | sudo tee /etc/modules-load.d/gs_usb.conf >/dev/null
            sudo modprobe gs_usb 2>/dev/null
            CAN_MODULE_OK=true
        else
            CAN_MODULE_OK=false
        fi
    else
        if modinfo gs_usb >/dev/null 2>&1; then
            sudo modprobe gs_usb 2>/dev/null
            CAN_MODULE_OK=true
        else
            CAN_MODULE_OK=false
        fi
    fi

    # rename now rather than at reboot; cannot rename an interface while up
    local _i _drv
    for _i in $(ip -brief link show type can 2>/dev/null | awk '{print $1}'); do
        _drv=$(basename "$(readlink -f "/sys/class/net/$_i/device/driver" 2>/dev/null)" 2>/dev/null)
        if [ "$_drv" = "gs_usb" ] && [ "$_i" != "$CAN_IFACE" ]; then
            sudo ip link set down "$_i" 2>/dev/null
            sudo udevadm trigger --action=add --subsystem-match=net 2>/dev/null
            sleep 2
        fi
    done

    render_template usr/sbin/enablecan | sudo tee /usr/sbin/enablecan

    sudo chmod +x /usr/sbin/enablecan

    render_template etc/systemd/system/can.service | sudo tee /etc/systemd/system/can.service

    # can.service is Type=oneshot + RemainAfterExit, so systemd reports it
    # active forever once the link is up and Restart= can never fire again.
    # An adapter knocked loose mid-mission would go unnoticed; poll instead.
    render_template usr/sbin/can-watchdog | sudo tee /usr/sbin/can-watchdog

    sudo chmod +x /usr/sbin/can-watchdog

    render_template etc/systemd/system/can-watchdog.service | sudo tee /etc/systemd/system/can-watchdog.service

    render_template etc/systemd/system/can-watchdog.timer | sudo tee /etc/systemd/system/can-watchdog.timer

    # A wedged adapter and a powered-down rover look identical from outside:
    # interface UP, ERROR-ACTIVE, zero traffic, driver saying "Did not receive
    # any data from the robot". Loopback mode needs no bus partner, so it tells
    # the two apart.
    render_template usr/sbin/can-selftest | sudo tee /usr/sbin/can-selftest

    sudo chmod +x /usr/sbin/can-selftest

    sudo systemctl daemon-reload
    sudo systemctl enable can.service
    sudo systemctl enable --now can-watchdog.timer
    sudo systemctl restart can.service
}

# Every file create_can_service installs, by its path under files/ (and under /).
CAN_FILES=(etc/udev/rules.d/99-can-usb.rules usr/sbin/enablecan etc/systemd/system/can.service
           usr/sbin/can-watchdog etc/systemd/system/can-watchdog.service
           etc/systemd/system/can-watchdog.timer usr/sbin/can-selftest)

# Succeeds when every CAN file on the system is the same as its template, so a second
# installer (jetson/setup_jetson_can.sh after setup_rover.sh, or the other way round) can
# tell that there is nothing to rewrite. Prints the ones that differ or are missing.
can_files_installed() {
    local f rc=0
    for f in "${CAN_FILES[@]}"; do
        if ! render_template "$f" | cmp -s - "/$f"; then
            echo "/$f"
            rc=1
        fi
    done
    return $rc
}
