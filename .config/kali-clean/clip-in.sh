#!/bin/sh
# Copy stdin to the X selections CLIPBOARD and PRIMARY; tmux copies through this.
#
# Both of them, and xsel before xclip, so that a copy reaches the VMware host: VMware Tools
# asks both selections for their TIMESTAMP and sends the newer one. xclip answers with the
# text itself, which VMware rejects, and then the host gets its own old clipboard back.
data=$(cat; printf x)       # the x keeps trailing newlines
data=${data%x}

put() {
    printf '%s' "$data" | xsel --"$1" --input --logfile /dev/null >/dev/null 2>&1 ||
        printf '%s' "$data" | xclip -selection "$1" -in >/dev/null 2>&1
}
put clipboard
copied=$?
put primary

# VMware's user agent carries the copy to the host. i3 starts it at login; start it here
# if it is not running (it crashed, or VMware Tools came later).
if grep -qi vmware /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null &&
    command -v vmware-user-suid-wrapper >/dev/null 2>&1 &&
    ! pgrep -u "$(id -u)" -f 'vmtoolsd -n vmusr' >/dev/null 2>&1; then
    setsid vmware-user-suid-wrapper </dev/null >/dev/null 2>&1 &
fi
exit "$copied"
