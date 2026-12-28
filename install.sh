#!/usr/bin/env bash
# kali-clean — a simple, out-of-the-box i3 build for Kali with the tooling for
# Active Directory, Windows and Linux work. Inspired by xct and Pebl3.
#
# Run as your normal user (never root):   ./install.sh
#
# Safety rules this script follows:
#   * APT never removes a package: every transaction is simulated first and run with
#     --no-remove; anything that would remove something is skipped.
#   * An installed package is upgraded only where a new one needs it (--no-upgrade);
#     existing config files are kept (--force-confold).
#   * On the system itself it only sets zsh as your login shell, adds you to the docker
#     group (for bloodhound-cli) and unpacks rockyou.txt in /usr/share/wordlists. No boot
#     or network changes. Everything else lives in your home directory, and every dotfile
#     it replaces is backed up.
#   * Only the desktop basics are mandatory. Every tool is best-effort: a missing package
#     or a failed download is reported, never fatal.
#   * Safe to re-run; that is also how you update.

set -Eeuo pipefail
IFS=$'\n\t'
umask 022

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
readonly SCRIPT_DIR
readonly STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/kali-clean"
readonly LOG_FILE="$STATE_DIR/install.log"
readonly ISSUES_FILE="$STATE_DIR/issues.txt"
readonly BACKUP_ROOT="$STATE_DIR/backups"
readonly LOCAL_BIN="$HOME/.local/bin"
# What the commands run stays out of sight here: programs without a package (bin), the
# code of Python tools (src), their environments (venvs), release archives (dl), and the
# files for targets (windows, linux: `serve windows`).
readonly KC_SHARE="$HOME/.local/share/kali-clean"
readonly MANAGED_BIN="$KC_SHARE/bin"
readonly SRC="$KC_SHARE/src"
readonly VENVS="$KC_SHARE/venvs"
readonly DL="$KC_SHARE/dl"
readonly WRAPPER_MARK='# kali-clean managed wrapper'
readonly SYSTEM_PATH='/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'

USER="${USER:-$(id -un)}"
WALLPAPER_CHOICE='contour.png'
BACKUP_DIR=''
SUDO_KEEPALIVE_PID=''

# ============================================================== packages
# The only hard requirement is an i3 window manager: Kali's i3 desktop, or
# plain i3 when that metapackage cannot be installed without removing anything.
readonly WM_PACKAGE='kali-desktop-i3'
readonly -a WM_FALLBACK_PACKAGES=( i3-wm i3lock )

# What the desktop configuration uses (installed first, best-effort).
readonly -a CORE_PACKAGES=(
    alacritty zsh tmux rofi feh dunst libnotify-bin
    xclip xdotool x11-xserver-utils fonts-jetbrains-mono
    git curl ca-certificates jq unzip python3 file iproute2
)

# Only needed for the Python tools installed into your home (pipx, PKINITtools).
readonly -a PYTHON_TOOLING_PACKAGES=( python3-venv pipx )

# Desktop polish and everyday tools (best-effort).
readonly -a DESKTOP_PACKAGES=(
    papirus-icon-theme flameshot thunar lxpolkit network-manager-gnome unclutter
    xsel pulseaudio-utils playerctl brightnessctl gnome-themes-extra librsvg2-common
    zsh-autosuggestions zsh-syntax-highlighting fzf zoxide bat fd-find ripgrep eza btop
    neovim tree pv ansifilter python-is-python3 zip 7zip xxd
    openvpn wireguard-tools network-manager-openvpn network-manager-openvpn-gnome
    bind9-dnsutils whois traceroute net-tools tcpdump faketime ntpsec-ntpdate ruby
)

# Kali's own default toolset first; it covers much of what the list below names.
readonly -a KALI_META_PACKAGES=( kali-linux-default )

# The toolset for Active Directory, Windows and Linux targets (best-effort; anything
# not in your Kali snapshot is reported). Listed even when kali-linux-default has it,
# so each one is still tried on its own if the metapackage cannot be installed.
readonly -a SECURITY_PACKAGES=(
    # scanning / services
    nmap rustscan nbtscan dnsrecon dnsenum whatweb wafw00f nikto
    smtp-user-enum swaks snmp onesixtyone ssh-audit sslscan
    ftp lftp tftp-hpa telnet nfs-common cifs-utils
    smbclient samba-common-bin smbmap enum4linux enum4linux-ng polenum
    ldap-utils ldeep python3-ldapdomaindump krb5-user ipmitool
    redis-tools default-mysql-client postgresql-client sqlite3 freerdp3-x11 freerdp-x11
    # web
    burpsuite ffuf gobuster feroxbuster sqlmap wpscan cewl webshells laudanum
    # passwords
    hashcat hashcat-utils john hashid name-that-hash hydra medusa cupp crunch
    wordlists seclists payloadsallthethings gpp-decrypt
    # active directory / windows
    impacket-scripts python3-impacket netexec evil-winrm certipy-ad
    bloodhound-ce-python bloodyad coercer krbrelayx mitm6 responder python3-dploot python3-pypykatz
    sharphound mimikatz powersploit nishang powercat windows-binaries g++-mingw-w64-x86-64-win32
    # python modules the tools below import (python3-gssapi: Kerberos for evil-winrm-py)
    python3-ldap3 python3-pyasn1 python3-rich python3-pycryptodome
    python3-dnspython python3-six python3-gssapi
    # shells / pivoting / file transfer
    netcat-traditional ncat socat rlwrap penelope sshpass proxychains4 sshuttle
    chisel chisel-common-binaries ligolo-ng ligolo-ng-common-binaries
    goshs python3-wsgidav python3-pyftpdlib
    # privesc / exploits / misc
    peass pspy metasploit-framework exploitdb libimage-exiftool-perl wireshark tshark
)

# Tools without a package: cloned from GitHub.
readonly -a GITHUB_TOOLS=(
    ShutdownRepo/targetedKerberoast micahvandeusen/gMSADumper topotam/PetitPotam Ridter/noPac
    cube0x0/CVE-2021-1675 dirkjanm/PKINITtools unode/firefox_decrypt urbanadventurer/username-anarchy
)

# ============================================================== output helpers
C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'
C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_WHITE=$'\033[97m'

export PATH="$LOCAL_BIN:$MANAGED_BIN:$PATH"

section() { printf '\n%s%s== %s%s\n' "$C_BOLD" "$C_WHITE" "$*" "$C_RESET"; }
info()    { printf '%s[+]%s %s\n' "$C_WHITE" "$C_RESET" "$*"; }
ok()      { printf '%s[✓]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn()    { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; printf '%s\n' "$*" >> "$ISSUES_FILE"; }
die()     { printf '%s[x]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }

on_error() {
    local code=$? line=${1:-?}
    printf '%s[x]%s Stopped at install.sh line %s (exit %s). Nothing was removed.\n    Log: %s\n' \
        "$C_RED" "$C_RESET" "$line" "$code" "$LOG_FILE" >&2
    exit "$code"
}
trap 'on_error "$LINENO"' ERR

cleanup() {
    [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
}
trap cleanup EXIT

# Run a best-effort step in a subshell: inside it any error stops that step
# (set -e), but the failure is only reported and the install goes on.
optional() {
    local desc=$1 rc
    shift
    trap - ERR
    set +e
    ( set -e; "$@" )
    rc=$?
    set -e
    trap 'on_error "$LINENO"' ERR
    if (( rc != 0 )); then
        warn "$desc did not finish cleanly (exit $rc); see $LOG_FILE"
    fi
    return 0
}

have() { command -v -- "$1" >/dev/null 2>&1; }

# Join arguments with single spaces (IFS is newline/tab in this script).
words() { local IFS=' '; printf '%s' "$*"; }

# ============================================================== preflight
require_normal_user() {
    [[ ${EUID:-$(id -u)} -ne 0 ]] || die 'Run ./install.sh as your normal Kali user, not root (it asks for sudo itself).'
    have sudo || die 'sudo is required.'
}

require_kali() {
    [[ -r /etc/os-release ]] || die 'Cannot identify the operating system.'
    local id='' pretty=''
    id="$(. /etc/os-release && printf '%s' "${ID:-}")"
    pretty="$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-unknown}")"
    [[ "$id" == kali ]] || die "This installer only supports Kali Linux (found: $pretty)."
    [[ -f "$SCRIPT_DIR/.config/i3/config" && -f "$SCRIPT_DIR/.zshrc" ]] \
        || die 'The files next to install.sh are missing. Clone the whole repository and run it there.'
}

choose_wallpaper() {
    local input=''
    # An update keeps the wallpaper you have.
    if [[ -f "$HOME/.wallpaper/current" ]]; then
        WALLPAPER_CHOICE=''
        return 0
    fi
    [[ -t 0 ]] || return 0
    cat <<'MENU'

Wallpaper (change any time with Mod+Shift+B)
  1  Contour   dark topographic lines (default)
  2  Black     solid near-black
  3  Dots      faint dot grid
  4  Grid      fine line grid
MENU
    read -r -p 'Wallpaper [1]: ' input || input=''
    case "${input:-1}" in
        1) WALLPAPER_CHOICE='contour.png' ;;
        2) WALLPAPER_CHOICE='black.png' ;;
        3) WALLPAPER_CHOICE='dots.png' ;;
        4) WALLPAPER_CHOICE='grid.png' ;;
        *) info "Unknown choice '$input'; using Contour." ;;
    esac
}

start_sudo() {
    info 'Asking for sudo once (kept alive while the installer runs)...'
    sudo -n true 2>/dev/null || sudo -v
    ( while kill -0 "$$" 2>/dev/null; do sudo -n -v || exit 0; sleep 50; done ) >/dev/null 2>&1 &
    SUDO_KEEPALIVE_PID=$!
}

is_vmware() {
    if have systemd-detect-virt && [[ "$(systemd-detect-virt 2>/dev/null || true)" == vmware ]]; then
        return 0
    fi
    grep -qi vmware /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null
}

# ============================================================== apt
APT_REASON=''
APT_LAST_OUT=''
APT_REMOVALS=''
APT_GOOD=()
APT_BLOCKED=()
APT_BROKEN=()
BLOCKED_TOTAL=0
declare -A APT_CANDIDATE=()

# One apt-cache call for many packages; apt_available() then needs no lookup.
apt_load_candidates() {
    local pkg val
    while IFS=$'\t' read -r pkg val; do
        [[ -n "$pkg" ]] && APT_CANDIDATE["$pkg"]="$val"
    done < <(LC_ALL=C apt-cache policy -- "$@" 2>/dev/null \
        | awk '/^[^ ].*:$/ {sub(/:$/, ""); p = $0; next} /^  Candidate:/ {print p "\t" $2}')
    return 0
}

apt_available() {
    local candidate
    if [[ -n "${APT_CANDIDATE[$1]+set}" ]]; then
        candidate="${APT_CANDIDATE[$1]}"
    else
        candidate="$(LC_ALL=C apt-cache policy -- "$1" 2>/dev/null | awk '/Candidate:/ {print $2; exit}')"
    fi
    [[ -n "$candidate" && "$candidate" != "(none)" ]]
}

pkg_installed() {
    dpkg-query -W -f='${Status}' -- "$1" 2>/dev/null | grep -q 'install ok installed'
}

# Print which of the given packages are installed (one dpkg-query call).
installed_of() {
    # dpkg-query exits 1 as soon as one of them is unknown.
    dpkg-query -W -f='${Package}\t${Status}\n' -- "$@" 2>/dev/null \
        | awk -F'\t' '$2 == "install ok installed" {print $1}' || true
}

# Succeeds only if APT can install the packages without removing anything.
apt_simulate() {
    local out
    APT_REASON=''
    if ! out="$(LC_ALL=C apt-get -s -q install --no-upgrade \
            -o APT::Get::Show-User-Simulation-Note=no -- "$@" 2>&1)"; then
        APT_LAST_OUT="$out"
        APT_REASON="$(grep -E '^(E:| )' <<< "$out" | head -n 3 | tr -s ' \n' ' ')"
        APT_REASON="${APT_REASON:-dependency problem}"
        return 1
    fi
    APT_LAST_OUT="$out"
    if grep -q '^Remv ' <<< "$out"; then
        APT_REASON="would remove: $(awk '/^Remv / {print $2}' <<< "$out" | paste -sd ' ' -)"
        return 1
    fi
    return 0
}

apt_do_install() {
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-upgrade --no-remove \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        -o DPkg::Lock::Timeout=600 -- "$@"
}

# Sort packages into APT_GOOD (installable without removing anything),
# APT_BLOCKED (would remove an installed package) and APT_BROKEN (dependency
# problems). Binary search, so only a few simulations are needed.
apt_partition() {
    (($#)) || return 0
    if apt_simulate "$@"; then
        APT_GOOD+=("$@")
        return 0
    fi
    if (($# == 1)); then
        if [[ "$APT_REASON" == 'would remove: '* ]]; then
            APT_BLOCKED+=("$1")
            APT_REMOVALS+=" ${APT_REASON#would remove: }"
        else
            APT_BROKEN+=("$1")
        fi
        return 0
    fi
    local half=$(( $# / 2 ))
    apt_partition "${@:1:half}"
    apt_partition "${@:half+1}"
}

# Packages from the arguments that are not installed yet but are in the repo.
APT_TODO=()
apt_collect_todo() {
    local label=$1 pkg
    shift
    local -A present=()
    local -a missing=()
    APT_TODO=()
    while IFS= read -r pkg; do
        [[ -n "$pkg" ]] && present["$pkg"]=1
    done < <(installed_of "$@")
    for pkg in "$@"; do
        [[ -n "${present[$pkg]+set}" ]] && continue
        if apt_available "$pkg"; then
            APT_TODO+=("$pkg")
        else
            missing+=("$pkg")
        fi
    done
    if ((${#missing[@]})) && [[ -n "$label" ]]; then
        warn "$label: not in your Kali repositories, skipped: $(words "${missing[@]}")"
    fi
    return 0
}

# apt_install_set LABEL PKG... — install everything that can be installed
# without removing or upgrading what you have; report the rest. Never fatal.
apt_install_set() {
    local label=$1 pkg removals
    shift
    apt_collect_todo "$label" "$@"
    if ((${#APT_TODO[@]} == 0)); then
        ok "$label: nothing to install"
        return 0
    fi
    local -a todo=("${APT_TODO[@]}")

    info "$label: installing ${#todo[@]} package(s)..."
    if apt_simulate "${todo[@]}" && apt_do_install "${todo[@]}"; then
        ok "$label: done"
        return 0
    fi

    info "$label: not all of them can be installed as-is; checking which can..."
    APT_GOOD=(); APT_BLOCKED=(); APT_BROKEN=(); APT_REMOVALS=''
    apt_partition "${todo[@]}"
    if ((${#APT_BLOCKED[@]})); then
        removals="$(tr ' ' '\n' <<< "$APT_REMOVALS" | sed '/^$/d' | sort -u | tr '\n' ' ')"
        BLOCKED_TOTAL=$(( BLOCKED_TOTAL + ${#APT_BLOCKED[@]} ))
        warn "$label: skipped $(words "${APT_BLOCKED[@]}") (installing would remove: ${removals% })"
    fi
    if ((${#APT_BROKEN[@]})); then
        warn "$label: skipped, dependency problems in the repository: $(words "${APT_BROKEN[@]}")"
    fi
    ((${#APT_GOOD[@]})) || return 0
    if apt_simulate "${APT_GOOD[@]}" && apt_do_install "${APT_GOOD[@]}"; then
        ok "$label: done (some packages skipped, see notes)"
        return 0
    fi
    # Last resort: one at a time, each simulated again first.
    for pkg in "${APT_GOOD[@]}"; do
        pkg_installed "$pkg" && continue
        if apt_simulate "$pkg" && apt_do_install "$pkg"; then
            :
        else
            warn "$label: could not install $pkg (${APT_REASON:-install failed})"
        fi
    done
    return 0
}

# The one hard requirement. Falls back to plain i3 when Kali's i3 desktop
# metapackage cannot be installed without removing something.
install_window_manager() {
    local wm_only="${WM_FALLBACK_PACKAGES[0]}"
    if pkg_installed "$WM_PACKAGE" || pkg_installed "$wm_only"; then
        ok 'Window manager: i3 already installed'
        return 0
    fi
    info "Window manager: installing $WM_PACKAGE..."
    if apt_available "$WM_PACKAGE" && apt_simulate "$WM_PACKAGE" && apt_do_install "$WM_PACKAGE"; then
        ok "Window manager: $WM_PACKAGE"
        return 0
    fi
    [[ "$APT_REASON" == 'would remove: '* ]] && BLOCKED_TOTAL=$(( BLOCKED_TOTAL + 1 ))
    warn "Window manager: $WM_PACKAGE cannot be installed safely (${APT_REASON:-not in your repositories}); trying plain i3 instead"
    if apt_simulate "${WM_FALLBACK_PACKAGES[@]}" && apt_do_install "${WM_FALLBACK_PACKAGES[@]}"; then
        ok 'Window manager: i3'
        return 0
    fi
    if apt_simulate "$wm_only" && apt_do_install "$wm_only"; then
        ok 'Window manager: i3'
        return 0
    fi
    die "i3 could not be installed (${APT_REASON:-see the messages above}). Nothing was removed.
    Check your network and bring Kali up to date, then run ./install.sh again:
        sudo apt update && sudo apt full-upgrade -y && sudo reboot"
}

# Kali is a rolling release: if it has not been upgraded for a while, newer
# packages need newer libraries than the installed ones. Explain that before
# anything is installed instead of failing halfway.
preflight_packages() {
    local answer upgrades
    local -a everything=("$WM_PACKAGE" "${CORE_PACKAGES[@]}" "${PYTHON_TOOLING_PACKAGES[@]}" \
        "${DESKTOP_PACKAGES[@]}" "${KALI_META_PACKAGES[@]}" "${SECURITY_PACKAGES[@]}")
    info 'Checking what can be installed...'
    apt_load_candidates "${everything[@]}"
    apt_collect_todo '' "${everything[@]}"
    ((${#APT_TODO[@]})) || return 0
    local -a pool=("${APT_TODO[@]}") broken=() keep=()
    local -A drop=()
    local _ pkg
    # A package with broken dependencies makes APT stop before it reports
    # removals, so drop the ones it names and look again (a few rounds).
    for _ in 1 2 3 4 5; do
        if apt_simulate "${pool[@]}"; then
            ok "${#pool[@]} of ${#APT_TODO[@]} missing package(s) can be installed"
            return 0
        fi
        [[ "$APT_REASON" == 'would remove: '* ]] && break
        mapfile -t broken < <(grep -oE '^ [^ ]+ :' <<< "$APT_LAST_OUT" | awk '{print $1}' | sed 's/:.*$//')
        ((${#broken[@]})) || return 0
        drop=()
        for pkg in "${broken[@]}"; do drop["$pkg"]=1; done
        keep=()
        for pkg in "${pool[@]}"; do [[ -n "${drop[$pkg]+set}" ]] || keep+=("$pkg"); done
        ((${#keep[@]} < ${#pool[@]})) || return 0
        pool=("${keep[@]}")
        ((${#pool[@]})) || return 0
    done
    [[ "$APT_REASON" == 'would remove: '* ]] || return 0

    upgrades="$(LC_ALL=C apt-get -s -q dist-upgrade 2>/dev/null | grep -c '^Inst ' || true)"
    # Nothing waiting: then it is a package of yours that conflicts with one of ours.
    [[ "${upgrades:-0}" != 0 ]] || return 0
    printf '\n%s[!] Your Kali is behind its repository%s (%s upgrade(s) waiting).\n' "$C_YELLOW" "$C_RESET" "${upgrades:-?}"
    printf '    Some new packages need newer versions of what is installed, so APT would\n'
    printf '    have to remove packages to add them. kali-clean never does that: those\n'
    printf '    packages are skipped and listed at the end. Everything else is installed.\n'
    printf '    To get the complete toolset, stop now (n) and run:\n'
    printf '        %ssudo apt update && sudo apt full-upgrade -y && sudo reboot%s\n' "$C_BOLD" "$C_RESET"
    printf '    then ./install.sh again.\n\n'
    if [[ -t 0 ]]; then
        read -r -p 'Continue now and skip those packages? [Y/n] ' answer || answer=''
        if [[ "$answer" =~ ^[Nn] ]]; then
            info 'Stopped before installing anything.'
            exit 0
        fi
    fi
    return 0
}

apt_health() {
    local audit
    audit="$(dpkg --audit 2>/dev/null || true)"
    [[ -z "$audit" ]] || die "dpkg reports unfinished package operations. Fix them first (sudo dpkg --configure -a):
$audit"
    sudo apt-get check -q -o DPkg::Lock::Timeout=600 >/dev/null \
        || die 'APT reports broken dependencies. Fix them first (sudo apt --fix-broken install).'
}

install_packages() {
    section 'Packages'
    info 'Refreshing package lists...'
    sudo apt-get update -q || die 'apt-get update failed. Check your network and /etc/apt/sources.list.'
    apt_health
    ok 'APT/dpkg are healthy'
    preflight_packages

    install_window_manager
    have i3lock || apt_install_set 'Screen lock' i3lock
    apt_install_set 'Desktop core' "${CORE_PACKAGES[@]}"
    apt_install_set 'Python tooling' "${PYTHON_TOOLING_PACKAGES[@]}"
    apt_install_set 'Desktop extras' "${DESKTOP_PACKAGES[@]}"
    if is_vmware; then
        apt_install_set 'VMware integration' open-vm-tools-desktop
    fi
    apt_install_set 'Kali default toolset' "${KALI_META_PACKAGES[@]}"
    apt_install_set 'Toolset' "${SECURITY_PACKAGES[@]}"
    install_hashcat_runtime
    install_docker_packages
    [[ -z "$(dpkg --audit 2>/dev/null || true)" ]] \
        || warn 'dpkg has unfinished packages; finish them with: sudo dpkg --configure -a'
}

# hashcat needs an OpenCL runtime, and a VM has no GPU it can use, so it cracks on
# the CPU: through PoCL, or through Mesa's rusticl on a Kali snapshot without PoCL
# (.zshrc then sets RUSTICL_ENABLE=llvmpipe, without which rusticl shows no device).
install_hashcat_runtime() {
    have hashcat || return 0
    if pkg_installed pocl-opencl-icd || apt_available pocl-opencl-icd; then
        apt_install_set 'hashcat CPU runtime (PoCL)' pocl-opencl-icd
        if pkg_installed pocl-opencl-icd; then return 0; fi
    fi
    if pkg_installed mesa-opencl-icd || apt_available mesa-opencl-icd; then
        apt_install_set 'hashcat CPU runtime (Mesa rusticl)' mesa-opencl-icd
        if pkg_installed mesa-opencl-icd; then return 0; fi
    fi
    warn 'hashcat: no OpenCL CPU runtime could be installed (pocl-opencl-icd or mesa-opencl-icd), so it has no device to crack on'
}

# Docker engine and the Compose v2 plugin, for bloodhound-cli. Whatever Docker
# you already have (e.g. docker-ce from Docker's own repository) is kept.
install_docker_packages() {
    local -a pkgs=()
    have docker || pkgs+=(docker.io)
    docker compose version >/dev/null 2>&1 || pkgs+=(docker-compose)
    if ((${#pkgs[@]})); then
        apt_install_set 'Docker (bloodhound-cli)' "${pkgs[@]}"
    else
        ok 'Docker (bloodhound-cli): nothing to install'
    fi
}

# ============================================================== dotfiles
backup_path() {
    local src=$1 rel="${1#"$HOME"/}"
    [[ -e "$src" || -L "$src" ]] || return 0
    mkdir -p -- "$BACKUP_DIR/$(dirname -- "$rel")"
    cp -a -- "$src" "$BACKUP_DIR/$rel"
}

# put SRC DST — install one file of the build. A different one that is there is backed up
# first; a file that is a link (dotfiles repository) is replaced, not written through.
put() {
    local mode=0644
    [[ -x "$1" ]] && mode=0755
    [[ ! -L "$2" ]] && cmp -s -- "$1" "$2" && return 0
    backup_path "$2"
    rm -f -- "$2"
    install -D -m "$mode" -- "$1" "$2"
}

# i3 -C does not always set an exit code, so also look for ERROR lines.
i3_config_ok() {
    local out
    out="$(i3 -C -c "$1" 2>&1)" || { printf '%s\n' "$out" >&2; return 1; }
    if grep -q 'ERROR' <<< "$out"; then
        printf '%s\n' "$out" >&2
        return 1
    fi
    return 0
}

# tmux_config_ok FILE — load FILE into a private, throwaway tmux server.
tmux_config_ok() {
    local sock="kc-check-$$-$RANDOM" out rc=0
    out="$(tmux -L "$sock" -f /dev/null new-session -d -s check 'sleep 10' \; source-file "$1" 2>&1)" || rc=$?
    tmux -L "$sock" kill-server >/dev/null 2>&1 || true
    ((rc == 0)) || printf '%s\n' "$out" >&2
    return "$rc"
}

# i3 and tmux differ between Kali versions: look before anything of yours is replaced.
check_configs() {
    if have i3 && ! i3_config_ok "$SCRIPT_DIR/.config/i3/config"; then
        warn 'Your i3 version complains about the new configuration (see above)'
    fi
    if have tmux && ! tmux_config_ok "$SCRIPT_DIR/.tmux.conf"; then
        warn 'Your tmux version complains about the new configuration (see above)'
    fi
}

install_dotfiles() {
    section 'Desktop configuration'
    local name src dst tmp
    BACKUP_DIR="$BACKUP_ROOT/$(date '+%Y%m%d-%H%M%S')"
    check_configs

    # Whole folders of this build.
    for name in i3 alacritty rofi dunst; do
        src="$SCRIPT_DIR/.config/$name"
        dst="$HOME/.config/$name"
        [[ ! -L "$dst" ]] && diff -rq -- "$src" "$dst" >/dev/null 2>&1 && continue
        backup_path "$dst"
        rm -rf -- "$dst"
        mkdir -p -- "$HOME/.config"
        cp -a -- "$src" "$dst"
    done
    # Single files; whatever else is in their folders stays.
    while IFS= read -r name; do
        put "$SCRIPT_DIR/$name" "$HOME/$name"
    done < <(cd -- "$SCRIPT_DIR" && find .zshrc .tmux.conf .wallpaper .config/gtk-3.0 .config/kali-clean \
        -type f -not -path '*/__pycache__/*')
    tmp="$(mktemp)"
    sed "s|@HOME@|$HOME|g" "$SCRIPT_DIR/.config/flameshot/flameshot.ini" > "$tmp"
    # Flameshot 14 asks a desktop portal for the screen, which i3 does not have; with this
    # key it takes the picture itself. Older versions do not know the key and complain.
    if grep -qa useX11LegacyScreenshot "$(command -v flameshot)" 2>/dev/null; then
        sed -i 's/^\[General\]$/&\nuseX11LegacyScreenshot=true/' "$tmp"
    fi
    put "$tmp" "$HOME/.config/flameshot/flameshot.ini"
    rm -f -- "$tmp"
    # ffuf has colours of its own, off by default: on, unless you have an ffufrc already.
    if [[ ! -e "$HOME/.config/ffuf/ffufrc" ]]; then
        mkdir -p -- "$HOME/.config/ffuf"
        printf '# kali-clean: ffuf defaults (yours to change)\n[general]\n    colors = true\n' > "$HOME/.config/ffuf/ffufrc"
    fi
    mkdir -p -- "$HOME/Pictures/Screenshots"
    ok 'Dotfiles installed'
}

apply_wallpaper() {
    [[ -z "$WALLPAPER_CHOICE" ]] || ln -sfn -- "$WALLPAPER_CHOICE" "$HOME/.wallpaper/current"
    if [[ -n "${DISPLAY:-}" ]]; then
        bash "$HOME/.config/i3/scripts/set-wallpaper.sh" >/dev/null 2>&1 || true
    fi
    ok "Wallpaper: ${WALLPAPER_CHOICE:-the one you have}"
}

install_tmux_plugins() {
    git_get tmux-logging tmux-plugins/tmux-logging
    git_get tmux-resurrect tmux-plugins/tmux-resurrect
}

# A running tmux keeps its old settings (copy command, bindings) until it
# reloads ~/.tmux.conf; without this, a re-run changes nothing in open sessions.
reload_running_tmux() {
    have tmux || return 0
    tmux has-session 2>/dev/null || return 0
    if tmux source-file "$HOME/.tmux.conf" >/dev/null 2>&1; then
        ok 'Reloaded the running tmux with the new ~/.tmux.conf'
    else
        warn 'Could not reload the running tmux; run: tmux source-file ~/.tmux.conf'
    fi
}

configure_login_shell() {
    local zsh_path
    zsh_path="$(command -v zsh 2>/dev/null || true)"
    if [[ -z "$zsh_path" ]]; then
        warn 'zsh is not installed (see the APT notes); login shell unchanged'
        return 0
    fi
    if [[ "$(getent passwd "$USER" | cut -d: -f7)" != "$zsh_path" ]]; then
        grep -Fxq "$zsh_path" /etc/shells || { warn "$zsh_path is not in /etc/shells; login shell unchanged"; return 0; }
        info "Setting zsh as the login shell for $USER..."
        sudo chsh -s "$zsh_path" "$USER" \
            || { warn "Could not set zsh as the login shell; run: chsh -s $zsh_path"; return 0; }
    fi
    ok 'Login shell: zsh'
}

# ============================================================== firefox
firefox_bin() {
    local b
    for b in firefox-esr firefox; do
        have "$b" && { printf '%s' "$b"; return 0; }
    done
    return 1
}

# Where Firefox keeps profiles.ini. Since Firefox 147 (and Kali's ESR 153) a
# new profile lives in $XDG_CONFIG_HOME/mozilla/firefox (~/.config/...);
# older versions, or systems that already have ~/.mozilla/firefox, use that.
firefox_roots() {
    local xdg="${XDG_CONFIG_HOME:-}"
    # Firefox ignores a relative or empty XDG_CONFIG_HOME, so do the same.
    [[ "$xdg" == /* ]] || xdg="$HOME/.config"
    printf '%s\n' "$HOME/.mozilla/firefox" "$xdg/mozilla/firefox"
}

# Every profile directory listed in any profiles.ini (relative paths are
# relative to the folder that holds that profiles.ini). Printed once each.
firefox_profiles() {
    local root line path
    local -A seen=()
    while IFS= read -r root; do
        [[ -f "$root/profiles.ini" ]] || continue
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            [[ $line == Path=* ]] || continue
            path="${line#Path=}"
            [[ "$path" == /* ]] || path="$root/$path"
            [[ -d "$path" ]] || continue
            path="$(cd -- "$path" && pwd -P)"
            [[ -n "${seen[$path]+set}" ]] && continue
            seen["$path"]=1
            printf '%s\n' "$path"
        done < "$root/profiles.ini"
    done < <(firefox_roots)
    return 0
}

firefox_roots_text() {
    local root out=''
    while IFS= read -r root; do
        out+="${out:+ or }${root/#$HOME/\~}"
    done < <(firefox_roots)
    printf '%s' "$out"
}

ensure_firefox_profile() {
    local bin tmp
    [[ -n "$(firefox_profiles)" ]] && return 0
    bin="$(firefox_bin)" || return 1
    # A running Firefox without a profile we can see: do not start another one.
    pgrep -u "$USER" -f '(^|/)firefox(-esr)?( |$)' >/dev/null 2>&1 && return 1
    info 'Creating a Firefox profile (one headless start)...'
    tmp="$(mktemp -d)"
    timeout --foreground 90 "$bin" --headless --screenshot "$tmp/blank.png" about:blank >/dev/null 2>&1 || true
    rm -rf -- "$tmp"
    [[ -n "$(firefox_profiles)" ]]
}

# Replace only the kali-clean block of an existing user.js.
merge_user_js() {
    local target=$1 tmp
    tmp="$(mktemp)"
    if [[ -f "$target" ]]; then
        awk '/^\/\/ >>> kali-clean/ {skip=1} !skip {print} /^\/\/ <<< kali-clean/ {skip=0}' "$target" > "$tmp"
    fi
    {
        printf '// >>> kali-clean (managed block, re-written by install.sh)\n'
        cat "$SCRIPT_DIR/.config/firefox/user.js"
        printf '// <<< kali-clean\n'
    } >> "$tmp"
    put "$tmp" "$target"
    rm -f -- "$tmp"
}

xpi_id() {
    unzip -p "$1" manifest.json 2>/dev/null | python3 -c '
import json, re, sys
raw = sys.stdin.read()
try:
    m = json.loads(raw)
    s = m.get("browser_specific_settings") or m.get("applications") or {}
    print(s.get("gecko", {}).get("id", ""))
except ValueError:
    hit = re.search(r"\"gecko\"\s*:\s*\{[^}]*\"id\"\s*:\s*\"([^\"]+)\"", raw)
    print(hit.group(1) if hit else "")
'
}

# FoxyProxy presets (Burp :8080, SOCKS5 :9050 and :1080) as normal, editable
# settings. The first time an add-on starts in a profile, Firefox imports
# <profile>/browser-extension-data/<id>/storage.js into its storage (the legacy
# storage.local migration in ExtensionStorageIDB.sys.mjs). A profile where
# FoxyProxy already started keeps its own settings.
seed_foxyproxy() {
    local profile=$1 id='foxyproxy@eric.h.jung' dir
    dir="$profile/browser-extension-data/$id"
    grep -qF "\"extensions.webextensions.ExtensionStorageIDB.migrated.$id\", true" \
        "$profile/prefs.js" 2>/dev/null && return 0
    [[ -e "$dir/storage.js" || -e "$dir/storage.js.migrated" ]] && return 0
    mkdir -p -- "$dir"
    install -m 0600 -- "$SCRIPT_DIR/.config/firefox/foxyproxy.json" "$dir/storage.js"
}

install_firefox() {
    section 'Firefox'
    local profile slug tmp id
    local -a profiles=() xpis=()
    if ! ensure_firefox_profile; then
        warn "Firefox: no profile found in $(firefox_roots_text). Open Firefox once, close it, then re-run ./install.sh."
        return 0
    fi
    mapfile -t profiles < <(firefox_profiles)
    ((${#profiles[@]})) || { warn 'No Firefox profile directory found.'; return 0; }

    # Add-ons from addons.mozilla.org (signed): FoxyProxy, Wappalyzer, Cookie-Editor.
    tmp="$(mktemp -d)"
    for slug in foxyproxy-standard wappalyzer cookie-editor; do
        if curl -fsSL --retry 3 --connect-timeout 20 -o "$tmp/$slug.xpi" \
            "https://addons.mozilla.org/firefox/downloads/latest/$slug/latest.xpi"; then
            id="$(xpi_id "$tmp/$slug.xpi" || true)"
            if [[ -n "$id" ]]; then
                mv -- "$tmp/$slug.xpi" "$tmp/$id.xpi"
                xpis+=("$tmp/$id.xpi")
            else
                warn "Firefox add-on $slug: could not read its id"
            fi
        else
            warn "Firefox add-on $slug: download failed"
        fi
    done

    for profile in "${profiles[@]}"; do
        mkdir -p -- "$profile/extensions"
        put "$SCRIPT_DIR/.config/firefox/userChrome.css" "$profile/chrome/userChrome.css"
        put "$SCRIPT_DIR/.config/firefox/userContent.css" "$profile/chrome/userContent.css"
        merge_user_js "$profile/user.js"
        for id in "${xpis[@]}"; do
            [[ -f "$profile/extensions/${id##*/}" ]] || cp -f -- "$id" "$profile/extensions/"
        done
        seed_foxyproxy "$profile"
    done
    rm -rf -- "$tmp"
    ok "Firefox: theme and ${#xpis[@]} add-ons (${#profiles[@]} profile(s)); they load at its next start"
}

# ============================================================== tool helpers
# Commits in the clone DIR that did not come from its origin: yours.
own_commits() {
    local -a upstream=()
    # Where an earlier version's update moved the clone to; that is upstream's too.
    [[ ! -s "$1/.git/FETCH_HEAD" ]] || upstream=(FETCH_HEAD)
    git -C "$1" rev-list --all HEAD --not --remotes "${upstream[@]}" 2>/dev/null || echo '?'
}

# git_get NAME OWNER/REPO — a shallow clone in src/NAME, or that clone brought up to
# date. Offline, or with changes of yours in it, it stays as it is.
git_get() {
    local dest="$SRC/$1" url="https://github.com/$2.git"
    export GIT_TERMINAL_PROMPT=0
    if git -C "$dest" rev-parse -q --verify HEAD >/dev/null 2>&1 && [[ -d "$dest/.git" ]]; then
        if ! git -C "$dest" diff --quiet HEAD 2>/dev/null || [[ -n "$(own_commits "$dest")" ]]; then
            warn "${dest/#$HOME/\~} has changes of yours, so it was not updated"
        elif timeout --foreground 300 git -C "$dest" fetch -q --depth 1 origin \
                +HEAD:refs/remotes/origin/latest >/dev/null 2>&1; then
            git -C "$dest" reset -q --hard refs/remotes/origin/latest >/dev/null 2>&1 || true
        fi
        return 0
    fi
    # Moved into place when complete, so an interrupted one is simply made again.
    rm -rf -- "$dest" "$dest.new"
    if timeout --foreground 900 git clone -q --depth 1 -- "$url" "$dest.new" >/dev/null 2>&1; then
        mv -- "$dest.new" "$dest"
    else
        rm -rf -- "$dest.new"
        warn "Could not download ${url%.git}; run ./install.sh again later"
    fi
}

# fetch URL FILE — download URL to FILE, or replace FILE when the server has a newer copy.
fetch() {
    local url=$1 file=$2 tmp
    local -a newer=()
    [[ -s "$file" ]] && newer=(-z "$file")
    tmp="$(mktemp -- "${file%/*}/.download.XXXXXX")"
    # A login page or proxy may answer with a web page instead.
    if curl -fsSL --retry 3 --connect-timeout 20 -R "${newer[@]}" -o "$tmp" -- "$url" 2>/dev/null \
            && [[ -s "$tmp" ]] && ! head -c 300 -- "$tmp" | grep -qaiE '<(!doctype )?html'; then
        chmod 0644 -- "$tmp"
        mv -f -- "$tmp" "$file"
    else
        rm -f -- "$tmp"
    fi
    [[ -s "$file" ]] || warn "Could not download ${file##*/} from ${url%%/releases/*}; run ./install.sh again later"
}

# gh_file OWNER/REPO ASSET DIR — ASSET of the project's latest release, into DIR.
gh_file() { fetch "https://github.com/$1/releases/latest/download/$2" "$3/$2"; }

# gh_raw OWNER/REPO PATH DIR — one file of a repository, into DIR.
gh_raw() { fetch "https://raw.githubusercontent.com/$1/HEAD/$2" "$3/${2##*/}"; }

# pipx_get NAME SPEC [INJECT...] — install NAME from SPEC with pipx, or update it.
pipx_get() {
    local pkg=$1 spec=$2
    shift 2
    if ! pipx list --short 2>/dev/null | grep -q "^$pkg "; then
        timeout --foreground 900 pipx install --quiet "$spec" >/dev/null 2>&1 \
            || { warn "pipx: could not install $pkg"; return 0; }
    elif ! timeout --foreground 900 pipx upgrade "$pkg" >/dev/null 2>&1 \
            && ! "$(pipx environment --value PIPX_LOCAL_VENVS)/$pkg/bin/python" -m pip --version >/dev/null 2>&1; then
        # Kali moved to a newer Python: the environment is dead and has to be rebuilt.
        timeout --foreground 900 pipx reinstall "$pkg" >/dev/null 2>&1 \
            || warn "pipx: $pkg does not start; run: pipx reinstall $pkg"
    fi
    (($# == 0)) || pipx inject --quiet "$pkg" "$@" >/dev/null 2>&1 || warn "pipx: could not add $(words "$@") to $pkg"
}

on_system() { PATH="$SYSTEM_PATH" command -v -- "$1" >/dev/null 2>&1; }

# A file in ~/.local/bin that kali-clean made and may replace.
is_managed_command() {
    [[ -f "$1" && ! -L "$1" ]] && head -n 3 -- "$1" 2>/dev/null | grep -qxF -- "$WRAPPER_MARK"
}

# wrap NAME WORD... — ~/.local/bin/NAME runs WORD... with its own arguments; the last WORD
# is the program's file. A file of yours is never replaced, and a command the system has is
# never hidden (except with OVER_SYSTEM=1, for one that does not work there).
wrap() {
    local name=$1 dest="$LOCAL_BIN/$1"
    shift
    [[ -e "${!#}" ]] || return 0
    if [[ -e "$dest" || -L "$dest" ]]; then
        is_managed_command "$dest" || return 0
        rm -f -- "$dest"
    fi
    if [[ -z "${OVER_SYSTEM:-}" ]] && on_system "$name"; then return 0; fi
    {
        printf '#!/usr/bin/env bash\n%s\nexec' "$WRAPPER_MARK"
        printf ' %q' "$@"
        printf ' "$@"\n'
    } > "$dest.new"
    chmod 0755 "$dest.new"
    mv -f -- "$dest.new" "$dest"
}

# alias_cmd NAME COMMAND — NAME runs an existing command.
alias_cmd() {
    local path
    path="$(PATH="$LOCAL_BIN:$SYSTEM_PATH" command -v -- "$2" 2>/dev/null || true)"
    [[ -z "$path" || "$path" == "$LOCAL_BIN/$1" ]] || wrap "$1" "$path"
}

# Commands of ours whose program is gone go too.
prune_commands() {
    local f line
    local -a cmd=()
    for f in "$LOCAL_BIN"/*; do
        is_managed_command "$f" || continue
        line="$(sed -n 's/^exec \(.*\) "\$@"$/\1/p' -- "$f")"
        # shellcheck disable=SC2162  # without -r, read undoes printf %q
        IFS=' ' read -a cmd <<< "$line"
        ((${#cmd[@]})) || continue
        # Only where our programs are; anything else is a variation of yours.
        case "${cmd[-1]}" in
            /usr/*|"$HOME"/.local/*|"$HOME"/.config/*|"$HOME"/tools/*) [[ -e "${cmd[-1]}" ]] || rm -f -- "$f" ;;
        esac
    done
}

# ============================================================== earlier versions
# Earlier versions kept tools, wordlists and logs in ~/tools, ~/wordlists and ~/logs. Now
# only ~/vpn is left. This takes away what the installer had put there, name by name, and
# only once the new copies are all here. Everything else stays and is reported.
old_clones() {      # FOLDER OWNER/REPO...
    cat <<'EOF'
tools/ad ShutdownRepo/targetedKerberoast dirkjanm/PKINITtools micahvandeusen/gMSADumper topotam/PetitPotam Ridter/noPac cube0x0/CVE-2021-1675 ropnop/windapsearch
tools/linux rebootuser/LinEnum diego-treitos/linux-smart-enumeration The-Z-Labs/linux-exploit-suggester andrew-d/static-binaries
tools/passwords urbanadventurer/username-anarchy unode/firefox_decrypt huntergregal/mimipenguin
tools/web enjoiz/XXEinjector
tools/windows Flangvik/SharpCollection int0x33/nc.exe Kevin-Robertson/Inveigh dafthack/DomainPasswordSpray leoloobeek/LAPSToolkit NetSPI/PowerUpSQL
tools/windows Kevin-Robertson/Invoke-TheHash 411Hall/JAWS Arvanaghi/SessionGopher adrecon/ADRecon danielbohannon/Invoke-DOSfuscation
tools/pivot klsecservices/rpivot utoni/ptunnel-ng lukebaggett/dnscat2-powershell
.tmux/plugins tmux-plugins/tmux-logging tmux-plugins/tmux-resurrect
EOF
}
readonly -a OLD_LINKS=(
    tools/windows/{kali-windows-resources,binaries,mimikatz,rubeus,PowerSploit,powercat,nishang}
    tools/windows/{sharphound,winpeas,sharp} tools/linux/{linpeas.sh,pspy}
    tools/pivot/{chisel,ligolo-ng} tools/web/{webshells,laudanum}
    wordlists/{SecLists,PayloadsAllTheThings,kali,rockyou.txt}
)
readonly -a OLD_FILES=(
    tools/windows/potatoes/{GodPotato-NET{2,35,4},PrintSpoofer{32,64},JuicyPotato,JuicyPotatoNG}.exe
    tools/windows/potatoes/{RoguePotato,RogueOxidResolver}.exe
    tools/windows/potatoes/{,.zip/}{JuicyPotatoNG,RoguePotato}.zip
    tools/windows/RunasCs/{RunasCs.exe,RunasCs_net2.exe,{,.zip/}RunasCs.zip}
    tools/windows/LaZagne/LaZagne.exe tools/windows/PrivescCheck/PrivescCheck.ps1
    tools/windows/kerbrute/kerbrute_windows_amd64.exe
    tools/windows/Sysinternals/{PsExec,procdump,accesschk}{,64}.exe
)
readonly -a OLD_FOLDERS=(
    tools/windows/{potatoes,RunasCs}/.zip tools/windows/{potatoes,RunasCs,LaZagne,PrivescCheck}
    tools/windows/{kerbrute,PingCastle,Sysinternals} tools/pivot/SocksOverRDP
    tools/{ad,linux,passwords,pivot,venvs,web,windows} wordlists logs/tmux logs
    .tmux/plugins .tmux
)

# is_untouched_clone DIR OWNER/REPO — the clone the installer made, without a changed file, a
# file, a commit or a worktree of yours. Anything git has to say about it counts as a no.
is_untouched_clone() {
    [[ -d "$1/.git" && ! -L "$1" && -O "$1" && ! -e "$1/.git/worktrees" ]] \
        && [[ "$(git -C "$1" config --get remote.origin.url 2>/dev/null)" == "https://github.com/$2.git" ]] \
        && [[ -z "$(git -C "$1" -c status.showUntrackedFiles=all status --porcelain --ignored -- . \
            ':(exclude,glob)**/__pycache__/**' 2>&1 || echo '?')" ]] \
        && [[ -z "$(own_commits "$1")" ]]
}

tidy_home() {
    local t="$HOME/tools" d kept='' folder repo
    local -a repos=()
    # Every one of those versions left its index here.
    [[ -f "$t/README.txt" && "$(head -n 1 -- "$t/README.txt")" == */tools*kali-clean* ]] || return 0
    for d in "${GITHUB_TOOLS[@]##*/}" tmux-logging tmux-resurrect; do
        [[ -d "$SRC/$d/.git" ]] || repos+=("$d")
    done
    pkinittools_ready || repos+=(PKINITtools)
    if ((${#repos[@]})); then
        info 'The old tools folder stays until every new copy is here: run ./install.sh again later'
        return 0
    fi
    info 'Clearing the folders earlier versions made in your home directory...'
    while IFS=' ' read -r folder d; do
        IFS=' ' read -r -a repos <<< "$d"
        for repo in "${repos[@]}"; do
            d="$HOME/$folder/${repo#*/}"
            d="${d%.exe}"
            is_untouched_clone "$d" "$repo" || continue
            # A tool that was once started with sudo left files of root in it.
            rm -rf -- "$d" 2>/dev/null || sudo rm -rf -- "$d"
        done
    done < <(old_clones)
    for d in "${OLD_LINKS[@]}"; do
        [[ "$(readlink -- "$HOME/$d")" != @(/usr/share/*|"$t"/*) ]] || rm -f -- "$HOME/$d"
    done
    rm -rf -- "$t"/venvs/{evil-winrm-py,pkinittools}
    d="$HOME/wordlists/rockyou.txt"
    if [[ ! "$d" -ef /usr/share/wordlists/rockyou.txt ]] && cmp -s -- "$d" /usr/share/wordlists/rockyou.txt; then
        rm -f -- "$d"
    fi
    # Downloads go to the backups, because one could be yours under the same name. The first
    # versions unpacked the whole Sysinternals Suite; that folder moves as it is.
    for d in "${OLD_FILES[@]}" "$t"/windows/PingCastle/PingCastle_[0-9]*.zip "$t"/pivot/SocksOverRDP/SocksOverRDP*.zip; do
        d="${d#"$HOME"/}"
        [[ "$d" != */Sysinternals/* || ! -f "$t/windows/Sysinternals/Eula.txt" ]] || d=tools/windows/Sysinternals
        [[ -e "$HOME/$d" ]] || continue
        mkdir -p -- "$BACKUP_DIR/${d%/*}"
        mv -- "$HOME/$d" "$BACKUP_DIR/${d%/*}/"
    done
    rm -f -- "$HOME/.config/kali-clean/clipcheck.py"
    rm -rf -- "$HOME/.cache/kali-clean/cwd" "$MANAGED_BIN/dl" "$STATE_DIR/releases"
    # Only our own folders, and only when they are empty.
    for d in "${OLD_FOLDERS[@]}"; do
        [[ -L "$HOME/$d" ]] || rmdir -- "$HOME/$d" 2>/dev/null || true
    done
    # The index goes last, to the backups too: you may have added notes to it.
    mkdir -p -- "$BACKUP_DIR/tools"
    mv -- "$t/README.txt" "$BACKUP_DIR/tools/"
    [[ -L "$t" ]] || rmdir -- "$t" 2>/dev/null || true
    info "What it had downloaded there is in ${BACKUP_DIR/#$HOME/\~}/tools"
    for d in tools wordlists; do
        [[ ! -d "$HOME/$d" || -L "$HOME/$d" ]] || kept+="${kept:+ and }~/$d"
    done
    [[ -z "$kept" ]] || warn "Files of yours are still in $kept, which kali-clean no longer uses"
}

# ============================================================== tools
setup_directories() {
    mkdir -p -- "$HOME/vpn" "$LOCAL_BIN" "$MANAGED_BIN" "$SRC" "$VENVS" "$DL" "$KC_SHARE"/{windows,linux}
    rm -f -- "$KC_SHARE"/{dl,windows,linux}/.download.*
}

# rockyou.txt next to the .gz, where every guide expects it.
install_wordlists() {
    local list=/usr/share/wordlists/rockyou.txt
    if [[ -f "$list.gz" && ! -e "$list" ]]; then
        info "Unpacking $list..."
        sudo gzip -dk -- "$list.gz"
    fi
}

# Every Impacket example as NAME, NAME.py and in lowercase (secretsdump, secretsdump.py,
# getuserspns ...), all running Kali's /usr/bin/impacket-NAME.
install_impacket_names() {
    local src name
    local -a launchers=()
    mapfile -t launchers < <(find /usr/bin -maxdepth 1 -name 'impacket-*' | sort)
    ((${#launchers[@]})) || { warn 'Impacket is not installed (/usr/bin/impacket-*)'; return 0; }
    for src in "${launchers[@]}"; do
        name="${src#/usr/bin/impacket-}"
        wrap "$name" "$src"
        wrap "$name.py" "$src"
        [[ "${name,,}" == "$name" ]] || wrap "${name,,}" "$src"
    done
    ok "Impacket: ${#launchers[@]} tools as name, name.py and lowercase"
}

# The other spellings people know a tool by.
install_command_names() {
    local f
    # ssh2john.py, office2john.py, pdf2john.pl ...
    for f in /usr/share/john/*2john*.py; do wrap "${f##*/}" /usr/bin/python3 "$f"; done
    for f in /usr/share/john/*2john*.pl; do wrap "${f##*/}" /usr/bin/perl "$f"; done
    alias_cmd Responder.py responder
    alias_cmd RunFinger.py responder-RunFinger
    alias_cmd MultiRelay.py responder-MultiRelay
    alias_cmd krbrelayx.py krbrelayx
    alias_cmd addspn.py addspn
    alias_cmd dnstool.py dnstool
    alias_cmd printerbug.py printerbug
    alias_cmd certipy certipy-ad
    alias_cmd bloodyAD bloodyad
    alias_cmd bloodyAD.py bloodyad
    alias_cmd evil-winrm.py evil-winrm-py
    alias_cmd enum4linux-ng.py enum4linux-ng
    alias_cmd pywhisker.py pywhisker
    alias_cmd xfreerdp xfreerdp3
    # CrackMapExec is discontinued; NetExec is its successor with the same syntax.
    alias_cmd crackmapexec nxc
    alias_cmd cme nxc
    wrap clocksync bash "$HOME/.config/kali-clean/clocksync.sh"
}

# Tools that live on GitHub only. Kali's Python modules provide what they import; -W hides
# the warnings new Pythons give about old code.
install_github_tools() {
    local repo name script
    info 'Tools from GitHub...'
    for repo in "${GITHUB_TOOLS[@]}"; do git_get "${repo#*/}" "$repo"; done
    while IFS=' ' read -r name script; do
        wrap "$name" /usr/bin/python3 -W ignore::SyntaxWarning "$SRC/$script"
    done <<'EOF'
targetedKerberoast.py targetedKerberoast/targetedKerberoast.py
gMSADumper.py gMSADumper/gMSADumper.py
PetitPotam.py PetitPotam/PetitPotam.py
noPac.py noPac/noPac.py
noPac-scanner.py noPac/scanner.py
CVE-2021-1675.py CVE-2021-1675/CVE-2021-1675.py
firefox_decrypt firefox_decrypt/firefox_decrypt.py
firefox_decrypt.py firefox_decrypt/firefox_decrypt.py
EOF
    wrap username-anarchy /usr/bin/ruby "$SRC/username-anarchy/username-anarchy"
}

# PKINITtools needs a newer oscrypto than Kali packages, so it gets its own environment.
pkinittools_ready() {
    "$VENVS/pkinittools/bin/python" -c 'import minikerberos, oscrypto, impacket' >/dev/null 2>&1
}

install_pkinittools() {
    local venv="$VENVS/pkinittools" name
    [[ -f "$SRC/PKINITtools/gettgtpkinit.py" ]] || return 0
    if ! pkinittools_ready; then
        info 'PKINITtools: building its Python environment...'
        rm -rf -- "$venv"
        python3 -m venv "$venv"
        timeout --foreground 900 "$venv/bin/pip" install -q --disable-pip-version-check impacket minikerberos \
            'oscrypto @ git+https://github.com/wbond/oscrypto.git' >/dev/null
    fi
    for name in gettgtpkinit.py getnthash.py gets4uticket.py; do
        wrap "$name" "$venv/bin/python" -W ignore::SyntaxWarning "$SRC/PKINITtools/$name"
    done
}

# evil-winrm-py works only with the pypsrp version it pins, and Kali's is newer; its
# launcher runs it from an environment of its own (evil-winrm-py.sh says more).
install_evil_winrm_py() {
    local venv="$VENVS/evil-winrm-py" launcher="$HOME/.config/kali-clean/evil-winrm-py.sh" latest current out
    latest="$(curl -fsSL --retry 2 --connect-timeout 10 https://pypi.org/pypi/evil-winrm-py/json 2>/dev/null \
        | jq -r '.info.version // empty' 2>/dev/null || true)"
    current="$("$venv/bin/python" -c 'from importlib.metadata import version; print(version("evil-winrm-py"))' 2>/dev/null || true)"
    # A new release: the launcher builds the environment again.
    if [[ -n "$latest" && "$latest" != "$current" ]]; then rm -rf -- "$venv"; fi
    OVER_SYSTEM=1 wrap evil-winrm-py bash "$launcher"
    OVER_SYSTEM=1 wrap ewp bash "$launcher"
    info 'evil-winrm-py: checking it...'
    # The same path as a real connection: a closed local port has to end in a network error.
    out="$(timeout --foreground 600 "$LOCAL_BIN/evil-winrm-py" -i 127.0.0.1 --port 9 -u kali-clean -p check 2>&1 || true)"
    if grep -qi 'connect' <<< "$out" && ! grep -q 'TypeError' <<< "$out"; then
        ok 'evil-winrm-py: works'
    else
        warn "evil-winrm-py does not start: $(tail -n 1 <<< "$out")"
    fi
}

install_pipx_tools() {
    have pipx || { warn 'pipx is not installed (see the APT notes); pipx tools skipped'; return 0; }
    info 'Python tools with pipx...'
    on_system certipy-ad || on_system certipy || pipx_get certipy-ad certipy-ad
    on_system pywhisker || pipx_get pywhisker 'git+https://github.com/ShutdownRepo/pywhisker.git'
    on_system adidnsdump || pipx_get adidnsdump adidnsdump
    on_system creds || pipx_get defaultcreds-cheat-sheet defaultcreds-cheat-sheet
    on_system git-dumper || pipx_get git-dumper git-dumper
    on_system uploadserver || pipx_get uploadserver uploadserver
    on_system wes || pipx_get wesng wesng chardet
    on_system pypykatz || pipx_get pypykatz pypykatz
    on_system wsgidav || pipx_get wsgidav wsgidav cheroot
}

# Programs that only exist as GitHub releases (kerbrute and windapsearch for amd64 only).
install_binaries() {
    if [[ "$(dpkg --print-architecture)" == amd64 ]]; then
        gh_file ropnop/kerbrute kerbrute_linux_amd64 "$DL"
        gh_file ropnop/go-windapsearch windapsearch-linux-amd64 "$DL"
        [[ ! -s "$DL/kerbrute_linux_amd64" ]] || install -m 0755 -- "$DL/kerbrute_linux_amd64" "$MANAGED_BIN/kerbrute"
        [[ ! -s "$DL/windapsearch-linux-amd64" ]] || install -m 0755 -- "$DL/windapsearch-linux-amd64" "$MANAGED_BIN/windapsearch"
    fi
    wrap kerbrute "$MANAGED_BIN/kerbrute"
    wrap windapsearch "$MANAGED_BIN/windapsearch"
}

# target_file DIR NAME FILE... — DIR/NAME in our folders is a copy of the FILE that exists
# (a copy, because impacket-smbserver refuses links that lead out of its share).
target_file() {
    local dest="$KC_SHARE/$1/$2" name=$2 f
    shift 2
    for f in "$@"; do
        [[ -f "$f" ]] || continue
        cp -u --preserve=timestamps -- "$f" "$dest"
        chmod 0644 -- "$dest"
    done
    [[ -s "$dest" ]] || warn "Not found on this Kali, so \`serve\` cannot offer it: $name"
}

# What runs on a target rather than here, one flat folder per system: `serve windows` and
# `serve linux` hand them out. Kali's own copies where it has them.
install_target_files() {
    local w="$KC_SHARE/windows" l="$KC_SHARE/linux" win=/usr/share/windows-resources share=/usr/share name
    info 'Files for targets (serve windows, serve linux)...'
    for name in Rubeus Certify Seatbelt Snaffler SharpGPOAbuse SharpDPAPI Inveigh; do
        gh_raw Flangvik/SharpCollection "NetFramework_4.7_Any/$name.exe" "$w"
    done
    gh_file BeichenDream/GodPotato GodPotato-NET4.exe "$w"
    gh_file itm4n/PrintSpoofer PrintSpoofer64.exe "$w"
    gh_file ohpe/juicy-potato JuicyPotato.exe "$w"
    gh_file itm4n/PrivescCheck PrivescCheck.ps1 "$w"
    gh_file AlessandroZ/LaZagne LaZagne.exe "$w"
    gh_file antonioCoco/RunasCs RunasCs.zip "$DL"
    [[ ! -s "$DL/RunasCs.zip" ]] || unzip -q -o -j "$DL/RunasCs.zip" RunasCs.exe -d "$w"
    gh_raw int0x33/nc.exe nc64.exe "$w"
    for name in PsExec64 procdump64 accesschk64; do
        fetch "https://live.sysinternals.com/$name.exe" "$w/$name.exe"
    done
    target_file windows winPEASx64.exe "$share/peass/winpeas/winPEASx64.exe"
    target_file windows winPEAS.bat "$share/peass/winpeas/winPEAS.bat"
    target_file windows SharpHound.exe "$share/sharphound/SharpHound.exe"
    target_file windows mimikatz.exe "$win/mimikatz/x64/mimikatz.exe"
    target_file windows PowerView.ps1 "$win/powersploit/Recon/PowerView.ps1"
    target_file windows PowerUp.ps1 "$win/powersploit/Privesc/PowerUp.ps1"
    target_file windows powercat.ps1 "$win/powercat/powercat.ps1"
    target_file windows chisel.exe "$share"/chisel-common-binaries/chisel_*_windows_amd64{,.exe}
    target_file windows ligolo-agent.exe "$share"/ligolo-ng-common-binaries/ligolo-ng_agent_*_windows_amd64{,.exe}

    target_file linux linpeas.sh "$share/peass/linpeas/linpeas.sh"
    target_file linux pspy64 "$share/pspy/pspy64"
    target_file linux chisel "$share"/chisel-common-binaries/chisel_*_linux_amd64
    target_file linux ligolo-agent "$share"/ligolo-ng-common-binaries/ligolo-ng_agent_*_linux_amd64
    gh_raw diego-treitos/linux-smart-enumeration lse.sh "$l"
    gh_raw The-Z-Labs/linux-exploit-suggester linux-exploit-suggester.sh "$l"
    ok "Files for targets: $(find "$w" -type f | wc -l) for Windows, $(find "$l" -type f | wc -l) for Linux"
}

install_bloodhound_cli() {
    local arch dir="$HOME/.config/bloodhound" archive
    arch="$(dpkg --print-architecture)"
    archive="bloodhound-cli-linux-$arch.tar.gz"
    gh_file SpecterOps/bloodhound-cli "$archive" "$DL"
    [[ -s "$DL/$archive" ]] || return 0
    tar -xzf "$DL/$archive" -C "$MANAGED_BIN" bloodhound-cli
    chmod 0755 "$MANAGED_BIN/bloodhound-cli"
    wrap bloodhound-cli bash "$HOME/.config/kali-clean/bloodhound-cli.sh"
    # First time only: the web interface on 8888, so 8080 stays free for Burp. neo4j keeps
    # its standard port and login, which are also NetExec's defaults.
    if [[ ! -e "$dir/.env" && ! -e "$dir/bloodhound.config.json" ]]; then
        mkdir -p -- "$dir"
        printf 'BLOODHOUND_PORT=8888\n' > "$dir/.env"
        "$MANAGED_BIN/bloodhound-cli" config set root_url http://127.0.0.1:8888 >/dev/null 2>&1 \
            || warn 'bloodhound-cli: run once: bloodhound-cli config set root_url http://127.0.0.1:8888'
    fi
    if getent group docker >/dev/null && ! id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
        if sudo usermod -aG docker "$USER"; then
            ok "Added $USER to the docker group (for bloodhound-cli)"
        else
            warn "Could not add $USER to the docker group; run: sudo usermod -aG docker $USER"
        fi
    fi
    docker compose version >/dev/null 2>&1 || have podman \
        || warn 'bloodhound-cli needs Docker with Compose v2: sudo apt install docker.io docker-compose'
}

install_tools() {
    section 'Tools'
    optional 'Folders' setup_directories
    optional 'Wordlists' install_wordlists
    optional 'Impacket names' install_impacket_names
    optional 'GitHub tools' install_github_tools
    optional 'PKINITtools' install_pkinittools
    optional 'evil-winrm-py' install_evil_winrm_py
    optional 'pipx tools' install_pipx_tools
    optional 'Release binaries' install_binaries
    optional 'bloodhound-cli' install_bloodhound_cli
    optional 'Command names' install_command_names
    optional 'Files for targets' install_target_files
    optional 'Old folders' tidy_home
    optional 'Old commands' prune_commands
}

# ============================================================== checks
readonly -a EXPECTED_COMMANDS=(
    i3 alacritty zsh tmux rofi nmap rustscan ffuf gobuster feroxbuster whatweb nikto wpscan sqlmap
    burpsuite nxc evil-winrm evil-winrm-py certipy bloodyad bloodhound-ce-python bloodhound-cli docker
    kerbrute windapsearch ldapsearch ldapdomaindump ldeep enum4linux-ng smbclient smbmap rpcclient
    responder mitm6 coercer krbrelayx.py PetitPotam.py gettgtpkinit.py targetedKerberoast.py pywhisker
    gMSADumper.py noPac.py CVE-2021-1675.py adidnsdump pypykatz secretsdump.py GetUserSPNs.py
    psexec.py ntlmrelayx.py smbserver.py mssqlclient.py hashcat john ssh2john.py hydra cewl cupp
    username-anarchy creds msfconsole searchsploit chisel ligolo-proxy sshuttle proxychains4 socat
    rlwrap penelope xfreerdp3 swaks onesixtyone snmpwalk linpeas wes uploadserver goshs git-dumper
    firefox_decrypt clocksync x86_64-w64-mingw32-gcc
)

check_commands() {
    local cmd arch
    local -a missing=()
    arch="$(dpkg --print-architecture)"
    for cmd in "${EXPECTED_COMMANDS[@]}"; do
        # Their projects publish them for amd64 only.
        [[ "$arch" != amd64 && "$cmd" == @(kerbrute|windapsearch) ]] && continue
        PATH="$LOCAL_BIN:$SYSTEM_PATH" command -v -- "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if ((${#missing[@]})); then
        warn "Not available: $(words "${missing[@]}")"
    else
        ok 'Every tool runs by typing its name'
    fi
    python3 "$HOME/.config/i3/status.py" --once >/dev/null 2>&1 || warn 'The top bar does not start (~/.config/i3/status.py --once)'
}

# hashcat -I lists the devices it can crack on. None means every attack stops at once.
check_hashcat() {
    have hashcat || return 0
    local -a envs=()
    # The same switch .zshrc makes: Mesa's rusticl on its own shows no device without it.
    if [[ -e /etc/OpenCL/vendors/rusticl.icd && ! -e /etc/OpenCL/vendors/pocl.icd ]]; then
        envs=("RUSTICL_ENABLE=${RUSTICL_ENABLE:-llvmpipe}")
    fi
    if (cd /tmp && env "${envs[@]}" timeout --foreground 120 hashcat -I 2>&1 || true) | grep -c 'Backend Device ID' >/dev/null; then
        ok 'hashcat has a device to crack on'
    else
        warn 'hashcat has no device to crack on. Fix: sudo apt install pocl-opencl-icd'
    fi
}

print_summary() {
    printf '\n%s%sDone.%s Reboot (or log out) and pick %si3%s in the session menu of the login screen.\n\n' \
        "$C_BOLD" "$C_GREEN" "$C_RESET" "$C_BOLD" "$C_RESET"
    rmdir -- "$BACKUP_DIR" 2>/dev/null || true
    printf '  %-14s %s\n' 'Targets' 'serve windows / serve linux hands them winPEAS, potatoes, linpeas ...'
    printf '  %-14s %s\n' 'BloodHound CE' 'bloodhound-cli install  (then http://127.0.0.1:8888)'
    printf '  %-14s %s\n' 'Wordlists' '/usr/share/wordlists/rockyou.txt, /usr/share/seclists'
    printf '  %-14s %s\n' 'VPN files' 'keep them in ~/vpn'
    [[ ! -d "$BACKUP_DIR" ]] || printf '  %-14s %s\n' 'Backup' "${BACKUP_DIR/#$HOME/\~}"
    printf '  %-14s %s\n' 'Log' "${LOG_FILE/#$HOME/\~}"
    if [[ -s "$ISSUES_FILE" ]]; then
        printf '\n%sSkipped or incomplete (the desktop works without them):%s\n' "$C_YELLOW" "$C_RESET"
        sed 's/^/  - /' "$ISSUES_FILE"
    fi
    if ((BLOCKED_TOTAL > 0)); then
        printf '\n%s%s package(s) were skipped because installing them would have removed\n' "$C_YELLOW" "$BLOCKED_TOTAL"
        printf 'packages you have. If Kali is behind its repository, this adds them:%s\n' "$C_RESET"
        printf '    sudo apt update && sudo apt full-upgrade -y && sudo reboot\n'
        printf '    then run ./install.sh again.\n'
    fi
}

# ============================================================== main
main() {
    if (($#)); then
        case "$1" in
            -h|--help) sed -n '2,/^$/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; return 0 ;;
            *) die 'This installer takes no options. Run: ./install.sh' ;;
        esac
    fi
    require_normal_user
    require_kali
    mkdir -p -- "$STATE_DIR"
    : > "$ISSUES_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
    choose_wallpaper
    start_sudo

    install_packages
    install_dotfiles
    apply_wallpaper
    optional 'tmux plugins' install_tmux_plugins
    reload_running_tmux
    configure_login_shell
    optional 'Firefox' install_firefox
    install_tools

    section 'Checks'
    optional 'Commands' check_commands
    optional 'hashcat' check_hashcat
    print_summary
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
