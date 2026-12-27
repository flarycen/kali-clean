#!/usr/bin/env bash
# clocksync DC_IP    put the clock on a domain controller's time and keep it there
# clocksync off      back to normal time sync
#
# Kerberos fails when your clock is more than 5 minutes off the DC's ("Clock skew too
# great"), and one `sudo ntpdate DC` does not last: VMware Tools, Internet time sync and
# every reconnect put the old time back. This turns the first two off and syncs to the DC
# every 20 seconds, until `clocksync off`. After a reboot run it again.
set -euo pipefail
unit=kali-clean-clocksync

# vmware_time off|on — whether VMware Tools may set the clock.
vmware_time() {
    command -v vmware-toolbox-cmd >/dev/null 2>&1 || return 0
    if [[ $1 == off ]]; then
        sudo vmware-toolbox-cmd config set timeSync disable-all true >/dev/null || return 0
        sleep 6     # it reads its settings every 5 seconds
    else
        sudo vmware-toolbox-cmd config remove timeSync disable-all >/dev/null || return 0
    fi
}

case "${1:-}" in
    ''|-*)
        sed -n '2,3s/^# //p' "${BASH_SOURCE[0]}"
        if systemctl is-active --quiet "$unit"; then systemctl show -P Description "$unit"; fi
        ;;
    off)
        sudo systemctl stop "$unit" 2>/dev/null || true
        vmware_time on
        sudo timedatectl set-ntp true 2>/dev/null || true
        echo 'Normal time sync is back.'
        ;;
    *)
        # Ask first: without an answer nothing is changed.
        ntpdate -q -t 3 "$1" >/dev/null 2>&1 \
            || { echo "clocksync: no NTP answer from $1 (UDP 123). Is the VPN up? A SOCKS proxy cannot carry it." >&2; exit 1; }
        sudo timedatectl set-ntp false 2>/dev/null || true
        vmware_time off
        sudo ntpdate -b -t 3 "$1"
        sudo systemctl stop "$unit" 2>/dev/null || true
        # shellcheck disable=SC2016  # $1 is the unit's own argument
        sudo systemd-run --quiet --collect --unit="$unit" --description="The clock follows $1." \
            sh -c 'while sleep 20; do ntpdate -b -t 3 "$1" >/dev/null 2>&1; done' clocksync "$1"
        echo "The clock follows $1 now. Back to normal: clocksync off"
        ;;
esac
