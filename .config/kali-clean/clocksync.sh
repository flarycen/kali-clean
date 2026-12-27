#!/usr/bin/env bash
# clocksync DC_IP    put the clock on a domain controller's time and keep it there
# clocksync off      back to normal time sync
#
# Kerberos fails when your clock is more than 5 minutes off the DC's ("Clock skew too
# great"), and one `sudo ntpdate DC` does not last: the VM's guest tools, Internet time
# sync and every reconnect put the old time back. This turns the first two off and syncs to
# the DC every 20 seconds, until `clocksync off`. After a reboot run it again.
set -euo pipefail
unit=kali-clean-clocksync
state="${XDG_STATE_HOME:-$HOME/.local/state}/kali-clean/clocksync.env"

# guest_tools off|on — whether VMware Tools or VirtualBox's guest service may set the clock.
guest_tools() {
    if command -v vmware-toolbox-cmd >/dev/null 2>&1; then
        if [[ $1 == on ]]; then
            sudo vmware-toolbox-cmd config remove timeSync disable-all >/dev/null 2>&1 || true
        elif sudo vmware-toolbox-cmd config set timeSync disable-all true >/dev/null 2>&1; then
            sleep 6     # it reads its settings every 5 seconds
        fi
    fi
    if pgrep -x VBoxService >/dev/null; then
        sudo pkill -x VBoxService
        sleep 1
        if [[ $1 == on ]]; then sudo VBoxService; else sudo VBoxService --disable-timesync; fi
    fi
}

case "${1:-}" in
    ''|-*)
        sed -n '2,3s/^# //p' "${BASH_SOURCE[0]}"
        if systemctl is-active --quiet "$unit"; then systemctl show -P Description "$unit"; fi
        ;;
    off)
        sudo systemctl stop "$unit" 2>/dev/null || true
        guest_tools on
        # Internet time sync only where it was on before.
        if grep -qsx 'ntp=yes' "$state"; then sudo timedatectl set-ntp true; fi
        rm -f -- "$state"
        echo 'Normal time sync is back.'
        ;;
    *)
        # Ask first: without an answer nothing is changed.
        ntpdate -q -t 3 "$1" >/dev/null 2>&1 \
            || { echo "clocksync: no NTP answer from $1 (UDP 123). Is the VPN up? A SOCKS proxy cannot carry it." >&2; exit 1; }
        if [[ "$(timedatectl show -p NTP --value 2>/dev/null)" == yes ]]; then
            mkdir -p -- "${state%/*}"
            echo 'ntp=yes' > "$state"
            sudo timedatectl set-ntp false
        fi
        guest_tools off
        sudo ntpdate -b -t 3 "$1"
        sudo systemctl stop "$unit" 2>/dev/null || true
        # shellcheck disable=SC2016  # $1 is the unit's own argument
        sudo systemd-run --quiet --collect --unit="$unit" --description="The clock follows $1." \
            sh -c 'while sleep 20; do ntpdate -b -t 3 "$1" >/dev/null 2>&1; done' clocksync "$1"
        echo "The clock follows $1 now. Back to normal: clocksync off"
        ;;
esac
