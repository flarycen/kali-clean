#!/usr/bin/env bash
# kali-clean — a simple, out-of-the-box i3 build for Kali with the tooling for
# Active Directory, Windows and Linux work. Inspired by xct and Pebl3.
#
# Run as your normal user (never root):   ./install.sh
#
# Safety rules this script follows:
#   * APT never removes a package: every transaction is simulated first and
#     run with --no-remove; anything that would remove something is skipped.
#   * Installed packages are not upgraded (--no-upgrade); existing config
#     files are kept (--force-confold).
#   * No system configuration changes besides `chsh` to zsh (if needed) and
#     adding you to the docker group (for bloodhound-cli); no services enabled,
#     no boot/network changes. Everything else lives in your home directory,
#     and replaced dotfiles are backed up.
#   * Only the desktop basics are mandatory. Every tool is best-effort: a
#     missing package or a failed download is reported, never fatal.
#   * Safe to re-run: missing tools are added, and the ones in ~/tools (git
#     clones, GitHub releases, pipx) are brought up to date.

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
readonly KC_SHARE="$HOME/.local/share/kali-clean"
readonly MANAGED_BIN="$KC_SHARE/bin"
readonly TOOLS="$HOME/tools"
readonly WRAPPER_MARK='# kali-clean managed wrapper'
readonly SYSTEM_PATH='/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'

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
    alacritty zsh tmux ncurses-term rofi feh dunst libnotify-bin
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
    htop neovim tree pv ncdu shellcheck ansifilter python-is-python3 zip 7zip p7zip-full
    xxd openvpn wireguard-tools network-manager-openvpn network-manager-openvpn-gnome
    bind9-dnsutils whois traceroute net-tools tcpdump faketime ntpsec-ntpdate ruby grc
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
    redis-tools default-mysql-client postgresql-client sqlite3 sqsh freerdp3-x11 freerdp-x11
    # web
    burpsuite ffuf gobuster feroxbuster sqlmap wpscan cewl webshells laudanum
    # passwords
    hashcat hashcat-utils john hashid name-that-hash hydra medusa cupp crunch
    wordlists seclists payloadsallthethings gpp-decrypt
    # active directory / windows
    impacket-scripts python3-impacket netexec evil-winrm evil-winrm-py certipy-ad
    bloodhound-ce-python bloodyad coercer krbrelayx mitm6 responder dploot python3-pypykatz
    sharphound rubeus mimikatz powersploit nishang powercat windows-binaries
    # python modules used by the tools in ~/tools (python3-gssapi: Kerberos for evil-winrm-py)
    python3-ldap3 python3-ldap python3-pyasn1 python3-rich python3-pycryptodome
    python3-dnspython python3-six python3-gssapi
    # shells / pivoting / file transfer
    netcat-traditional ncat socat rlwrap penelope sshpass proxychains4 sshuttle
    chisel chisel-common-binaries ligolo-ng ligolo-ng-common-binaries
    goshs wsgidav python3-pyftpdlib
    # privesc / exploits / misc
    peass pspy metasploit-framework exploitdb libimage-exiftool-perl wireshark tshark
)

# ============================================================== output helpers
C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_WHITE=$'\033[97m'

export PATH="$LOCAL_BIN:$MANAGED_BIN:$PATH"
mkdir -p -- "$STATE_DIR" "$BACKUP_ROOT"
: > "$ISSUES_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1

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
}

choose_wallpaper() {
    local input=''
    [[ -t 0 ]] || return 0
    cat <<'MENU'

Wallpaper (change any time with Mod+Shift+B)
  1  Contour   dark topographic lines (default)
  2  Black     solid near-black
  3  Dots      faint dot grid
  4  Grid      fine line grid
  5  Grain     subtle film grain
MENU
    read -r -p 'Wallpaper [1]: ' input || input=''
    case "${input:-1}" in
        1) WALLPAPER_CHOICE='contour.png' ;;
        2) WALLPAPER_CHOICE='black.png' ;;
        3) WALLPAPER_CHOICE='dots.png' ;;
        4) WALLPAPER_CHOICE='grid.png' ;;
        5) WALLPAPER_CHOICE='grain.png' ;;
        *) info "Unknown choice '$input'; using Contour." ;;
    esac
}

start_sudo() {
    info 'Asking for sudo once (kept alive while the installer runs)...'
    sudo -v
    ( while kill -0 "$$" 2>/dev/null; do sudo -n -v 2>/dev/null || exit 0; sleep 50; done ) &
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
    dpkg-query -W -f='${Package}\t${Status}\n' -- "$@" 2>/dev/null \
        | awk -F'\t' '$2 == "install ok installed" {print $1}'
    return 0
}

# Succeeds only if APT can install the packages without removing anything.
apt_simulate() {
    local out
    APT_REASON=''
    if ! out="$(LC_ALL=C apt-get -s -q install --no-upgrade -- "$@" 2>&1)"; then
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
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -- "$@"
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
        ok "$label: already installed"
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
    die "i3 cannot be installed without removing other packages (${APT_REASON:-install failed}).
    Nothing was removed. Bring Kali up to date first, then run ./install.sh again:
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
            ok "All ${#APT_TODO[@]} missing package(s) can be installed"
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
    audit="$(sudo dpkg --audit 2>&1 || true)"
    [[ -z "$audit" ]] || die "dpkg reports unfinished package operations. Fix them first (sudo dpkg --configure -a):
$audit"
    sudo apt-get check -q >/dev/null || die 'APT reports broken dependencies. Fix them first (sudo apt --fix-broken install).'
}

install_packages() {
    section 'Packages'
    info 'Refreshing package lists...'
    sudo apt-get update -q || die 'apt-get update failed. Check your network and /etc/apt/sources.list.'
    apt_health
    ok 'APT/dpkg are healthy'
    preflight_packages

    install_window_manager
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
    apt_health
}

# VMware's user agent carries copies (tmux, Firefox, ...) to the host; i3 starts it at
# login. On a VMware desktop where it is not running yet, it starts now, so copying to
# the host works without logging out first.
start_vmware_agent() {
    is_vmware || return 0
    [[ -n "${DISPLAY:-}" ]] || return 0
    have vmware-user-suid-wrapper || return 0
    if pgrep -u "$(id -u)" -f 'vmtoolsd -n vmusr' >/dev/null 2>&1; then
        return 0
    fi
    if setsid -f vmware-user-suid-wrapper </dev/null >/dev/null 2>&1; then
        ok 'VMware clipboard agent started: copies reach the host'
    else
        warn 'Could not start the VMware clipboard agent; it starts at your next login'
    fi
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
        ok 'Docker and Compose v2 are already installed'
    fi
}

# ============================================================== dotfiles
backup_path() {
    local src=$1 rel
    [[ -e "$src" || -L "$src" ]] || return 0
    rel="${src#"$HOME"/}"
    mkdir -p -- "$BACKUP_DIR/$(dirname -- "$rel")"
    cp -a -- "$src" "$BACKUP_DIR/$rel"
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

# check_configs DIR — validate the configuration files found under DIR
# (the repository before installing, your home directory afterwards).
check_configs() {
    local dir=$1 f
    for f in "$dir"/.config/i3/scripts/*.sh "$dir/.fehbg" "$dir/.config/kali-clean/bloodhound-cli.sh" \
             "$dir/.config/kali-clean/clocksync.sh" "$dir/.config/kali-clean/evil-winrm-py.sh"; do
        bash -n "$f" || die "Syntax error in $f"
    done
    sh -n "$dir/.config/kali-clean/clip-in.sh" || die "Syntax error in $dir/.config/kali-clean/clip-in.sh"
    # Colour rules for nmap, dig and Impacket (grcat rejects a bad rule at once).
    if have grcat; then
        for f in "$dir"/.config/kali-clean/paint/*; do
            printf 'kali-clean\n' | grcat "$f" >/dev/null 2>&1 || die "grcat rejected $f"
        done
    fi
    if have zsh; then
        zsh -n "$dir/.zshrc" || die "zsh rejected $dir/.zshrc"
        zsh -n "$dir/.config/kali-clean/env-sync.zsh" || die "zsh rejected $dir/.config/kali-clean/env-sync.zsh"
    fi
    for f in "$dir/.config/i3/status.py" "$dir/.config/i3/scripts/vm-autofit.py" \
             "$dir/.config/kali-clean/kcinfo.py" "$dir/.config/kali-clean/env-sync.py" \
             "$dir/.config/kali-clean/clipcheck.py"; do
        python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$f" || die "Python rejected $f"
    done
    python3 - "$dir/.config/alacritty/alacritty.toml" <<'PY' || die "$dir/.config/alacritty/alacritty.toml is not valid TOML"
import sys
try:
    import tomllib
except ImportError:  # Python < 3.11: nothing to check with
    sys.exit(0)
with open(sys.argv[1], "rb") as fh:
    tomllib.load(fh)
PY
    if have i3; then
        i3_config_ok "$dir/.config/i3/config" || die "i3 rejected $dir/.config/i3/config"
    fi
    if have tmux; then
        tmux_config_ok "$dir/.tmux.conf" || die "tmux rejected $dir/.tmux.conf"
    fi
    return 0
}

validate_shipped_configs() {
    info 'Validating the new configuration before installing it...'
    check_configs "$SCRIPT_DIR"
    python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$SCRIPT_DIR/.config/firefox/foxyproxy.json" \
        || die 'foxyproxy.json is not valid JSON'
    ok 'Configuration is valid'
}

install_dotfiles() {
    section 'Desktop configuration'
    local name src dst
    BACKUP_DIR="$BACKUP_ROOT/$(date '+%Y%m%d-%H%M%S')"
    mkdir -p -- "$BACKUP_DIR" "$HOME/.config"
    validate_shipped_configs

    # Whole directories owned by this project.
    for name in i3 alacritty rofi dunst; do
        src="$SCRIPT_DIR/.config/$name"
        dst="$HOME/.config/$name"
        [[ -d "$src" ]] || continue
        backup_path "$dst"
        rm -rf -- "$dst"
        cp -a -- "$src" "$dst"
    done

    # kali-clean helpers; session.env (your persisted variables) is kept.
    mkdir -p -- "$HOME/.config/kali-clean"
    for name in env-sync.py env-sync.zsh kcinfo.py clip-in.sh clipcheck.py bloodhound-cli.sh clocksync.sh evil-winrm-py.sh; do
        backup_path "$HOME/.config/kali-clean/$name"
        install -m 0644 -- "$SCRIPT_DIR/.config/kali-clean/$name" "$HOME/.config/kali-clean/$name"
    done
    chmod 0755 "$HOME/.config/kali-clean/env-sync.py" "$HOME/.config/kali-clean/kcinfo.py" \
        "$HOME/.config/kali-clean/clip-in.sh" "$HOME/.config/kali-clean/clipcheck.py" \
        "$HOME/.config/kali-clean/bloodhound-cli.sh" "$HOME/.config/kali-clean/clocksync.sh" \
        "$HOME/.config/kali-clean/evil-winrm-py.sh"
    # clocksync DC_IP: the clock stays on the DC's time for Kerberos (clocksync off undoes it).
    wrap clocksync bash "$HOME/.config/kali-clean/clocksync.sh" || true
    # Colour rules for nmap, dig and Impacket output (used by .zshrc through grcat).
    mkdir -p -- "$HOME/.config/kali-clean/paint"
    for src in "$SCRIPT_DIR"/.config/kali-clean/paint/*; do
        install -m 0644 -- "$src" "$HOME/.config/kali-clean/paint/${src##*/}"
    done
    # ffuf has colours of its own, off by default: on, unless you have an ffufrc already.
    if [[ ! -e "$HOME/.config/ffuf/ffufrc" ]]; then
        mkdir -p -- "$HOME/.config/ffuf"
        printf '# kali-clean: ffuf defaults (yours to change)\n[general]\n    colors = true\n' > "$HOME/.config/ffuf/ffufrc"
    fi
    # Leftovers of the old theme switcher.
    for name in themes current theme apply-theme.sh theme-menu.sh; do
        dst="$HOME/.config/kali-clean/$name"
        [[ -e "$dst" || -L "$dst" ]] || continue
        backup_path "$dst"
        rm -rf -- "$dst"
    done

    for name in .zshrc .tmux.conf .fehbg; do
        backup_path "$HOME/$name"
        cp -f -- "$SCRIPT_DIR/$name" "$HOME/$name"
    done

    # GTK: settings.ini + gtk.css only (bookmarks and anything else in gtk-3.0 stay).
    mkdir -p -- "$HOME/.config/gtk-3.0"
    for name in settings.ini gtk.css; do
        backup_path "$HOME/.config/gtk-3.0/$name"
        install -m 0644 -- "$SCRIPT_DIR/.config/gtk-3.0/$name" "$HOME/.config/gtk-3.0/$name"
    done

    # Flameshot: screenshots go to ~/Pictures/Screenshots with a timestamp name.
    mkdir -p -- "$HOME/.config/flameshot" "$HOME/Pictures/Screenshots"
    backup_path "$HOME/.config/flameshot/flameshot.ini"
    sed "s|@HOME@|$HOME|g" "$SCRIPT_DIR/.config/flameshot/flameshot.ini" > "$HOME/.config/flameshot/flameshot.ini"

    # Wallpapers: only the shipped files are managed; your own images stay.
    mkdir -p -- "$HOME/.wallpaper"
    for name in contour.png black.png dots.png grid.png grain.png; do
        install -m 0644 -- "$SCRIPT_DIR/.wallpaper/$name" "$HOME/.wallpaper/$name"
    done

    chmod 0755 "$HOME/.fehbg" "$HOME"/.config/i3/scripts/*.sh "$HOME/.config/i3/scripts/vm-autofit.py" \
        "$HOME/.config/i3/status.py"
    ok "Dotfiles installed (previous versions backed up to $BACKUP_DIR)"
}

apply_wallpaper() {
    [[ -f "$HOME/.wallpaper/$WALLPAPER_CHOICE" ]] || WALLPAPER_CHOICE='contour.png'
    ln -sfn -- "$WALLPAPER_CHOICE" "$HOME/.wallpaper/current"
    if [[ -n "${DISPLAY:-}" ]]; then
        bash "$HOME/.config/i3/scripts/set-wallpaper.sh" >/dev/null 2>&1 || true
    fi
    ok "Wallpaper: $WALLPAPER_CHOICE"
}

install_tmux_plugins() {
    local repo name dest
    mkdir -p -- "$HOME/.tmux/plugins" "$HOME/logs/tmux"
    for repo in tmux-plugins/tmux-logging tmux-plugins/tmux-resurrect; do
        name="${repo#*/}"
        dest="$HOME/.tmux/plugins/$name"
        git_get "$dest" "https://github.com/$repo.git" || warn "tmux plugin $name could not be downloaded"
    done
    ok 'tmux plugins: logging + resurrect'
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
        sudo chsh -s "$zsh_path" "$USER"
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
    timeout 90 "$bin" --headless --screenshot "$tmp/blank.png" about:blank >/dev/null 2>&1 || true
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
    install -m 0644 -- "$tmp" "$target"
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

# Older kali-clean versions shipped the presets as *managed* storage, which
# FoxyProxy treats as an administrator lock: the mode could not be changed
# from "disable". Remove that file when it is ours.
remove_foxyproxy_lock() {
    local f="$HOME/.mozilla/managed-storage/foxyproxy@eric.h.jung.json"
    [[ -f "$f" ]] && grep -qF 'kali-clean FoxyProxy presets' "$f" || return 0
    rm -f -- "$f"
    rmdir -- "$HOME/.mozilla/managed-storage" 2>/dev/null || true
    rmdir -- "$HOME/.mozilla" 2>/dev/null || true
    info 'FoxyProxy: removed the old kali-clean lock; restart Firefox once'
}

# foxyproxy_lacks_site_access PROFILE: true when Firefox has FoxyProxy
# installed without "Access your data for all websites". It needs that to
# route traffic, and Firefox grants it automatically only to add-ons that
# start as fresh installs (see extensions.startupScanScopes in user.js).
foxyproxy_lacks_site_access() {
    python3 - "$1" <<'PY'
import json, os, sys
profile, addon = sys.argv[1], 'foxyproxy@eric.h.jung'

def load(name):
    try:
        with open(os.path.join(profile, name), encoding='utf-8') as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None

db = load('extensions.json') or {}
if not any(a.get('id') == addon and a.get('active') for a in db.get('addons') or []):
    sys.exit(1)     # not installed in this profile (yet)
granted = ((load('extension-preferences.json') or {}).get(addon) or {}).get('origins') or []
sys.exit(0 if '<all_urls>' not in granted else 1)
PY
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
            id="$(xpi_id "$tmp/$slug.xpi")"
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
        mkdir -p -- "$profile/chrome" "$profile/extensions"
        backup_path "$profile/chrome/userChrome.css"
        backup_path "$profile/chrome/userContent.css"
        cp -f -- "$SCRIPT_DIR/.config/firefox/userChrome.css" "$profile/chrome/userChrome.css"
        cp -f -- "$SCRIPT_DIR/.config/firefox/userContent.css" "$profile/chrome/userContent.css"
        rm -f -- "$profile/chrome/kali-clean-theme.css"
        merge_user_js "$profile/user.js"
        for id in "${xpis[@]}"; do
            [[ -f "$profile/extensions/${id##*/}" ]] || cp -f -- "$id" "$profile/extensions/"
        done
        seed_foxyproxy "$profile"
    done
    rm -rf -- "$tmp"
    remove_foxyproxy_lock

    ok "Firefox styled (${#profiles[@]} profile(s)); add-ons load at next start"
    for profile in "${profiles[@]}"; do
        if foxyproxy_lacks_site_access "$profile"; then
            warn "FoxyProxy cannot route traffic in ${profile/#$HOME/\~} until you allow it once: about:addons > FoxyProxy > Permissions > turn on \"Access your data for all websites\""
        fi
    done
}

# ============================================================== tool helpers
# git_get DEST URL [PATH...] — shallow clone, or fast-forward an existing clone to
# upstream (a clone with changes of yours that the update would touch stays as it is).
# With PATHs only those files are checked out, and a sparse clone fetches nothing else;
# a full clone made by an earlier version is replaced by that unless it holds changes.
git_get() {
    local dest=$1 url=$2
    shift 2
    if (($#)) && [[ -d "$dest/.git" && "$(git -C "$dest" config --bool core.sparseCheckout 2>/dev/null || true)" != true ]]; then
        if ! is_own_clone "$dest" "$url"; then
            warn "${dest/#"$HOME"/\~} holds changes of yours; left as it is (not updated)"
            return 0
        fi
        info "${dest/#"$HOME"/\~}: keeping only the files in use..."
        rm -rf -- "$dest"
    fi
    if [[ -d "$dest/.git" ]]; then
        if (($#)); then
            git -C "$dest" sparse-checkout set --no-cone "$@" >/dev/null 2>&1 || true
        fi
        GIT_TERMINAL_PROMPT=0 timeout 300 git -C "$dest" pull -q --ff-only >/dev/null 2>&1 || true
        return 0
    fi
    if [[ -e "$dest" ]]; then
        warn "$dest exists and is not a git checkout; left untouched"
        return 0
    fi
    mkdir -p -- "$(dirname -- "$dest")"
    if (($# == 0)); then
        GIT_TERMINAL_PROMPT=0 timeout 900 git clone -q --depth 1 -- "$url" "$dest"
        return
    fi
    if GIT_TERMINAL_PROMPT=0 timeout 900 git clone -q --depth 1 --filter=blob:none --sparse -- "$url" "$dest" \
            && git -C "$dest" sparse-checkout set --no-cone "$@" >/dev/null 2>&1; then
        return 0
    fi
    rm -rf -- "$dest"
    return 1
}

# is_own_clone DIR URL — DIR is a clone of URL with nothing of yours in it.
is_own_clone() {
    local dir=$1 url=$2
    [[ -d "$dir/.git" ]] || return 1
    [[ "$(git -C "$dir" remote get-url origin 2>/dev/null || true)" == "$url" ]] || return 1
    [[ -z "$(git -C "$dir" status --porcelain 2>/dev/null || printf 'unknown')" ]]
}

# A file in ~/.local/bin that kali-clean created earlier and may replace.
is_managed_command() {
    local path=$1 link
    if [[ -L "$path" ]]; then
        link="$(readlink -- "$path" 2>/dev/null || true)"
        case "$link" in
            /usr/bin/impacket-*|"$MANAGED_BIN"/*|"$TOOLS"/*|"$KC_SHARE"/*) return 0 ;;
        esac
        return 1
    fi
    [[ -f "$path" ]] && head -n 3 -- "$path" 2>/dev/null \
        | grep -qE "^(${WRAPPER_MARK}|# kali-clean managed \.py entry point|# made by add-py-names\.sh)\$"
}

# wrap NAME INTERPRETER TARGET [--over-system] — ~/.local/bin/NAME runs TARGET (with
# INTERPRETER, if given). Never replaces your own files and never hides a command the
# system already has, unless --over-system (only for a system command that is broken).
wrap() {
    local name=$1 interp=$2 target=$3 dest existing
    dest="$LOCAL_BIN/$name"
    [[ -n "$name" && "$name" != */* ]] || return 1
    [[ -e "$target" ]] || return 1
    existing="$(PATH="$SYSTEM_PATH" command -v -- "$name" 2>/dev/null || true)"
    if [[ -n "$existing" && "$existing" != "$dest" && "${4:-}" != --over-system ]]; then
        return 0
    fi
    if [[ -e "$dest" || -L "$dest" ]]; then
        if is_managed_command "$dest"; then
            rm -f -- "$dest"
        else
            return 0
        fi
    fi
    mkdir -p -- "$LOCAL_BIN"
    {
        printf '#!/usr/bin/env bash\n%s\n' "$WRAPPER_MARK"
        if [[ -n "$interp" ]]; then
            printf 'exec %q %q "$@"\n' "$interp" "$target"
        else
            printf 'exec %q "$@"\n' "$target"
        fi
    } > "$dest"
    chmod 0755 "$dest"
}

# alias_cmd NAME TARGET_COMMAND — NAME runs an existing command.
alias_cmd() {
    local path
    path="$(PATH="$LOCAL_BIN:$SYSTEM_PATH" command -v -- "$2" 2>/dev/null || true)"
    [[ -n "$path" && "$path" != "$LOCAL_BIN/$1" ]] || return 0
    wrap "$1" '' "$path" || true
}

safe_link() {
    local target=$1 link=$2 current
    [[ -e "$target" ]] || return 0
    mkdir -p -- "$(dirname -- "$link")"
    if [[ -L "$link" ]]; then
        current="$(readlink -- "$link" 2>/dev/null || true)"
        [[ "$current" == "$target" ]] && return 0
        case "$current" in
            /usr/share/*) ln -sfn -- "$target" "$link" ;;
        esac
        return 0
    fi
    [[ -e "$link" ]] && return 0
    ln -s -- "$target" "$link"
}

# gh_release OWNER/REPO REGEX DEST_DIR — the assets of the latest release whose names
# match REGEX. A newer release is downloaded on the next run, and files of the previous
# release that it no longer has are removed (only those).
gh_release() {
    local repo=$1 regex=$2 dest=$3 json tag name url digest state tmp actual f
    local -i i absent=0 failed=0
    local -a auth=() names=() urls=() digests=()
    local -A latest=()
    [[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
    json="$(curl -fsSL --retry 3 --connect-timeout 20 -H 'Accept: application/vnd.github+json' "${auth[@]}" \
        "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null)" || {
        warn "GitHub: no release info for $repo (offline or rate-limited; set GITHUB_TOKEN and re-run)"
        return 0
    }
    tag="$(jq -r '.tag_name // ""' <<< "$json" 2>/dev/null || true)"
    while IFS=$'\t' read -r name url digest; do
        [[ -n "$name" && -n "$url" && "$name" != */* ]] || continue
        names+=("$name"); urls+=("$url"); digests+=("$digest")
    done < <(jq -r --arg re "$regex" \
        '.assets[]? | select(.name | test($re)) | [.name, .browser_download_url, (.digest // "")] | @tsv' \
        <<< "$json" 2>/dev/null || true)
    if ((${#names[@]} == 0)); then
        warn "GitHub: no asset of $repo matched /$regex/"
        return 0
    fi
    mkdir -p -- "$dest" "$STATE_DIR/releases"
    state="$STATE_DIR/releases/$(printf '%s %s' "$repo" "$dest" | md5sum | cut -c1-16)"
    for name in "${names[@]}"; do
        [[ -s "$dest/$name" ]] || absent=1
    done
    if ((absent == 0)) && [[ -f "$state" && "$(head -n 1 -- "$state")" == "$tag" ]]; then
        return 0
    fi
    for i in "${!names[@]}"; do
        name="${names[i]}"
        tmp="$(mktemp -- "$dest/.kc-download.XXXXXX")"
        if ! curl -fsSL --retry 3 --connect-timeout 20 -o "$tmp" "${urls[i]}" 2>/dev/null; then
            rm -f -- "$tmp"
            warn "GitHub: download failed for $repo/$name"
            failed=1
            continue
        fi
        if [[ "${digests[i]}" == sha256:* ]]; then
            actual="$(sha256sum -- "$tmp" | awk '{print $1}')"
            if [[ "$actual" != "${digests[i]#sha256:}" ]]; then
                rm -f -- "$tmp"
                warn "GitHub: checksum mismatch for $repo/$name; discarded"
                failed=1
                continue
            fi
        fi
        chmod 0644 -- "$tmp"
        mv -f -- "$tmp" "$dest/$name"
    done
    # Recorded only when everything arrived, so a failed download is retried next run.
    if ((failed == 0)); then
        if [[ -f "$state" ]]; then
            for name in "${names[@]}"; do latest["$name"]=1; done
            while IFS= read -r f; do
                if [[ -n "$f" && "$f" != */* && -z "${latest[$f]+set}" ]]; then
                    rm -f -- "$dest/$f"
                fi
            done < <(tail -n +2 -- "$state")
        fi
        printf '%s\n' "$tag" "${names[@]}" > "$state"
    fi
    return 0
}

# release_zip OWNER/REPO REGEX DIR — like gh_release, then the .exe files of the zip
# are unpacked into DIR (the zip itself is kept in DIR/.zip).
release_zip() {
    local repo=$1 regex=$2 dir=$3 zip
    gh_release "$repo" "$regex" "$dir/.zip"
    for zip in "$dir/.zip"/*.zip; do
        [[ -f "$zip" ]] || continue
        if ! unzip -q -o -j "$zip" '*.exe' -d "$dir" >/dev/null 2>&1; then
            warn "Could not unpack ${zip##*/}"
            continue
        fi
        # Earlier versions left the zip itself next to the programs.
        if [[ -f "$dir/${zip##*/}" ]]; then
            rm -f -- "$dir/${zip##*/}"
        fi
    done
    return 0
}

# fetch_file URL DEST — download URL to DEST, or replace DEST when the server has a
# newer copy (If-Modified-Since against the server's own timestamp).
fetch_file() {
    local url=$1 dest=$2 tmp
    local -a since=()
    [[ -s "$dest" ]] && since=(-z "$dest")
    mkdir -p -- "$(dirname -- "$dest")"
    tmp="$(mktemp -- "$(dirname -- "$dest")/.kc-download.XXXXXX")"
    if ! curl -fsSL --retry 3 --connect-timeout 20 -R "${since[@]}" -o "$tmp" "$url" 2>/dev/null; then
        rm -f -- "$tmp"
        return 1
    fi
    if [[ -s "$tmp" ]]; then
        chmod 0644 -- "$tmp"
        mv -f -- "$tmp" "$dest"
    else
        rm -f -- "$tmp"
    fi
    return 0
}

pipx_has() {
    pipx list --short 2>/dev/null | awk '{print $1}' | grep -qx -- "$1"
}

# pipx_get NAME SPEC [INJECT...] — install NAME from SPEC with pipx, or update it.
pipx_get() {
    local pkg=$1 spec=$2
    shift 2
    have pipx || return 1
    if pipx_has "$pkg"; then
        timeout 900 pipx upgrade "$pkg" >/dev/null 2>&1 || info "pipx: $pkg kept as it is (no update available right now)"
        return 0
    fi
    timeout 900 pipx install --quiet "$spec" >/dev/null 2>&1 || { warn "pipx: could not install $pkg"; return 0; }
    if (($#)); then
        pipx inject --quiet "$pkg" "$@" >/dev/null 2>&1 || warn "pipx: could not add $(words "$@") to $pkg"
    fi
    return 0
}

# ============================================================== retired tools
# Earlier versions installed these; they are not part of the toolset any more. Only
# what kali-clean put there itself goes: a clone of exactly that repository with nothing
# of yours in it, files with the names it downloaded, its own command wrappers and
# pipx installs from the same source. Anything else stays and is reported.
readonly -a RETIRED_CLONES=(
    'passwords/mimipenguin|https://github.com/huntergregal/mimipenguin.git'
    'web/XXEinjector|https://github.com/enjoiz/XXEinjector.git'
    'linux/static-binaries|https://github.com/andrew-d/static-binaries.git'
    'windows/JAWS|https://github.com/411Hall/JAWS.git'
    'windows/SessionGopher|https://github.com/Arvanaghi/SessionGopher.git'
    'windows/ADRecon|https://github.com/adrecon/ADRecon.git'
    'windows/Invoke-DOSfuscation|https://github.com/danielbohannon/Invoke-DOSfuscation.git'
    'pivot/rpivot|https://github.com/klsecservices/rpivot.git'
    'pivot/ptunnel-ng|https://github.com/utoni/ptunnel-ng.git'
    'pivot/dnscat2-powershell|https://github.com/lukebaggett/dnscat2-powershell.git'
)
readonly -a RETIRED_DOWNLOADS=(
    'windows/PingCastle|PingCastle*.zip'
    'pivot/SocksOverRDP|SocksOverRDP*.zip'
    'windows/potatoes|RoguePotato*.zip'
)
readonly -a RETIRED_COMMANDS=( XXEinjector.rb xxeinjector odat.py )
readonly -a RETIRED_PIPX=(
    'o365spray|git+https://github.com/0xZDH/o365spray.git'
    'pre2k|git+https://github.com/garrettfoster13/pre2k.git'
    'droopescan|droopescan'
    'bashfuscator|git+https://github.com/Bashfuscator/Bashfuscator.git'
)

retire_old_tools() {
    local entry dir url glob f name spec venvs
    local -a gone=()
    for entry in "${RETIRED_CLONES[@]}"; do
        dir="$TOOLS/${entry%%|*}"
        url="${entry#*|}"
        [[ -e "$dir" || -L "$dir" ]] || continue
        if is_own_clone "$dir" "$url"; then
            rm -rf -- "$dir"
            gone+=("${dir##*/}")
        else
            warn "Kept ${dir/#"$HOME"/\~}: kali-clean no longer installs it, but it holds changes or files of yours"
        fi
    done
    for entry in "${RETIRED_DOWNLOADS[@]}"; do
        dir="$TOOLS/${entry%%|*}"
        glob="${entry#*|}"
        [[ -d "$dir" && ! -L "$dir" ]] || continue
        for f in "$dir"/$glob; do
            [[ -f "$f" ]] || continue
            rm -f -- "$f"
            gone+=("${f##*/}")
        done
        rmdir -- "$dir" 2>/dev/null || true
    done
    for name in "${RETIRED_COMMANDS[@]}"; do
        if is_managed_command "$LOCAL_BIN/$name"; then
            rm -f -- "$LOCAL_BIN/$name"
        fi
    done
    if have pipx; then
        venvs="$(pipx list --json 2>/dev/null || true)"
        for entry in "${RETIRED_PIPX[@]}"; do
            name="${entry%%|*}"
            spec="${entry#*|}"
            [[ "$(jq -r --arg n "$name" '.venvs[$n].metadata.main_package.package_or_url // ""' \
                <<< "$venvs" 2>/dev/null || true)" == "$spec" ]] || continue
            if pipx uninstall "$name" >/dev/null 2>&1; then
                gone+=("$name")
            fi
        done
    fi
    if ((${#gone[@]})); then
        ok "Removed tools kali-clean no longer installs: $(words "${gone[@]}")"
    fi
    return 0
}

# Earlier versions also made ~/htb, ~/hacksmarter and ~/labs. Their empty folders go;
# one with anything of yours in it stays (move what you need into ~/vpn).
retire_platform_dirs() {
    local top sub dir
    for top in htb hacksmarter labs; do
        dir="$HOME/$top"
        [[ -d "$dir" && ! -L "$dir" ]] || continue
        for sub in vpn machines challenges academy notes loot screenshots tools labs; do
            if [[ -d "$dir/$sub" && ! -L "$dir/$sub" ]]; then
                rmdir -- "$dir/$sub" 2>/dev/null || true
            fi
        done
        if ! rmdir -- "$dir" 2>/dev/null; then
            warn "Kept ~/$top: kali-clean no longer uses it, but it holds files of yours (move what you need into ~/vpn)"
        fi
    done
    return 0
}

# ============================================================== tools
setup_directories() {
    mkdir -p -- "$TOOLS"/{windows,linux,pivot,ad,web,passwords,venvs} "$HOME/wordlists" "$HOME/vpn" \
        "$HOME/logs/tmux" "$HOME/Pictures/Screenshots" "$LOCAL_BIN" "$MANAGED_BIN"
}

install_wordlists() {
    local tmp
    safe_link /usr/share/seclists "$HOME/wordlists/SecLists"
    safe_link /usr/share/payloadsallthethings "$HOME/wordlists/PayloadsAllTheThings"
    safe_link /usr/share/wordlists "$HOME/wordlists/kali"
    if [[ ! -e "$HOME/wordlists/rockyou.txt" ]]; then
        if [[ -f /usr/share/wordlists/rockyou.txt.gz ]]; then
            info 'Unpacking rockyou.txt into ~/wordlists...'
            tmp="$HOME/wordlists/.rockyou.$$"
            gzip -dc /usr/share/wordlists/rockyou.txt.gz > "$tmp" && mv -f -- "$tmp" "$HOME/wordlists/rockyou.txt"
        elif [[ -f /usr/share/wordlists/rockyou.txt ]]; then
            safe_link /usr/share/wordlists/rockyou.txt "$HOME/wordlists/rockyou.txt"
        fi
    fi
    ok 'Wordlists: ~/wordlists (rockyou, SecLists, PayloadsAllTheThings)'
}

# Every Impacket example as NAME, NAME.py and lowercase name (secretsdump,
# secretsdump.py, getuserspns ...). Wrappers call Kali's /usr/bin/impacket-*.
install_impacket_names() {
    local src base short lower
    local -a launchers=()
    mapfile -t launchers < <(find /usr/bin -maxdepth 1 -name 'impacket-*' -perm -u+x 2>/dev/null | sort)
    ((${#launchers[@]})) || { warn 'Impacket launchers not found (/usr/bin/impacket-*)'; return 0; }
    for src in "${launchers[@]}"; do
        base="${src##*/}"
        short="${base#impacket-}"
        [[ -n "$short" && "$short" != "$base" ]] || continue
        wrap "$short" '' "$src" || true
        wrap "$short.py" '' "$src" || true
        lower="${short,,}"
        [[ "$lower" == "$short" ]] || wrap "$lower" '' "$src" || true
    done
    ok "Impacket: ${#launchers[@]} tools as name, name.py and lowercase"
}

# John the Ripper ships ssh2john, office2john, ... as commands; most guides call
# them ssh2john.py, office2john.py, pdf2john.pl. Add those spellings, using the
# extension of the script each command really runs.
install_john_names() {
    local f name real kind
    for f in /usr/share/john/*2john*.py /usr/share/john/*2john*.pl; do
        [[ -f "$f" ]] || continue
        name="${f##*/}"
        case "$name" in
            *.py) wrap "$name" /usr/bin/python3 "$f" || true ;;
            *.pl) wrap "$name" /usr/bin/perl "$f" || true ;;
        esac
    done
    for f in /usr/bin/*2john; do
        [[ -x "$f" ]] || continue
        name="${f##*/}"
        real="$(readlink -f -- "$f" 2>/dev/null || printf '%s' "$f")"
        case "$real" in
            *.py) kind=py ;;
            *.pl) kind=pl ;;
            *)
                kind=''
                if head -c 200 -- "$real" 2>/dev/null | head -n 1 | grep -q python; then
                    kind=py
                elif head -c 200 -- "$real" 2>/dev/null | head -n 1 | grep -q perl; then
                    kind=pl
                fi
                ;;
        esac
        [[ -n "$kind" ]] && { wrap "$name.$kind" '' "$f" || true; }
    done
    return 0
}

install_command_names() {
    install_john_names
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
    # CrackMapExec is discontinued; NetExec (nxc) is its successor with the same syntax.
    if have crackmapexec; then
        alias_cmd cme crackmapexec
    else
        alias_cmd crackmapexec nxc
        alias_cmd cme nxc
    fi
    ok 'Tool names: *2john.py/.pl, Responder.py, krbrelayx.py, certipy, cme, evil-winrm.py, xfreerdp, ...'
}

# .NET tools for Windows targets: SharpCollection's nightly builds, only these, for
# .NET 4.7 (AnyCPU). A sparse clone fetches just these files and updates them on re-run.
readonly -a SHARP_TOOLS=(
    Rubeus Seatbelt SharpUp Certify Snaffler SharpView Whisker SharpGPOAbuse
    SharpDPAPI SharpChrome SharpLAPS SweetPotato Inveigh
)

install_sharpcollection() {
    local t
    local -a paths=()
    for t in "${SHARP_TOOLS[@]}"; do
        paths+=("/NetFramework_4.7_Any/$t.exe")
    done
    git_get "$TOOLS/windows/SharpCollection" https://github.com/Flangvik/SharpCollection.git "${paths[@]}" \
        || { warn 'SharpCollection clone failed'; return 0; }
    safe_link "$TOOLS/windows/SharpCollection/NetFramework_4.7_Any" "$TOOLS/windows/sharp"
    return 0
}

install_git_tools() {
    local d
    info 'Fetching GitHub tools into ~/tools (shallow clones, updated on re-run)...'
    # Active Directory (attacker side)
    git_get "$TOOLS/ad/targetedKerberoast" https://github.com/ShutdownRepo/targetedKerberoast.git || warn 'targetedKerberoast clone failed'
    git_get "$TOOLS/ad/PKINITtools" https://github.com/dirkjanm/PKINITtools.git || warn 'PKINITtools clone failed'
    git_get "$TOOLS/ad/gMSADumper" https://github.com/micahvandeusen/gMSADumper.git || warn 'gMSADumper clone failed'
    git_get "$TOOLS/ad/PetitPotam" https://github.com/topotam/PetitPotam.git || warn 'PetitPotam clone failed'
    git_get "$TOOLS/ad/noPac" https://github.com/Ridter/noPac.git || warn 'noPac clone failed'
    git_get "$TOOLS/ad/CVE-2021-1675" https://github.com/cube0x0/CVE-2021-1675.git || warn 'CVE-2021-1675 clone failed'
    git_get "$TOOLS/ad/windapsearch" https://github.com/ropnop/windapsearch.git || warn 'windapsearch clone failed'
    # Passwords
    git_get "$TOOLS/passwords/username-anarchy" https://github.com/urbanadventurer/username-anarchy.git || warn 'username-anarchy clone failed'
    git_get "$TOOLS/passwords/firefox_decrypt" https://github.com/unode/firefox_decrypt.git || warn 'firefox_decrypt clone failed'
    # Linux targets
    git_get "$TOOLS/linux/LinEnum" https://github.com/rebootuser/LinEnum.git || warn 'LinEnum clone failed'
    git_get "$TOOLS/linux/linux-smart-enumeration" https://github.com/diego-treitos/linux-smart-enumeration.git \
        /lse.sh /README.md /LICENSE || warn 'lse clone failed'
    git_get "$TOOLS/linux/linux-exploit-suggester" https://github.com/The-Z-Labs/linux-exploit-suggester.git || warn 'les clone failed'
    # Windows targets
    install_sharpcollection
    git_get "$TOOLS/windows/nc" https://github.com/int0x33/nc.exe.git || warn 'nc.exe clone failed'
    git_get "$TOOLS/windows/Inveigh" https://github.com/Kevin-Robertson/Inveigh.git || warn 'Inveigh clone failed'
    git_get "$TOOLS/windows/DomainPasswordSpray" https://github.com/dafthack/DomainPasswordSpray.git || warn 'DomainPasswordSpray clone failed'
    git_get "$TOOLS/windows/LAPSToolkit" https://github.com/leoloobeek/LAPSToolkit.git || warn 'LAPSToolkit clone failed'
    git_get "$TOOLS/windows/PowerUpSQL" https://github.com/NetSPI/PowerUpSQL.git \
        /PowerUpSQL.ps1 /PowerUpSQL.psd1 /PowerUpSQL.psm1 /README.md /LICENSE || warn 'PowerUpSQL clone failed'
    git_get "$TOOLS/windows/Invoke-TheHash" https://github.com/Kevin-Robertson/Invoke-TheHash.git || warn 'Invoke-TheHash clone failed'

    # Commands for the attacker-side scripts (Kali's python3 modules provide their imports).
    d="$TOOLS/ad"
    wrap targetedKerberoast.py /usr/bin/python3 "$d/targetedKerberoast/targetedKerberoast.py" || true
    wrap gMSADumper.py /usr/bin/python3 "$d/gMSADumper/gMSADumper.py" || true
    wrap PetitPotam.py /usr/bin/python3 "$d/PetitPotam/PetitPotam.py" || true
    wrap noPac.py /usr/bin/python3 "$d/noPac/noPac.py" || true
    wrap noPac-scanner.py /usr/bin/python3 "$d/noPac/scanner.py" || true
    wrap CVE-2021-1675.py /usr/bin/python3 "$d/CVE-2021-1675/CVE-2021-1675.py" || true
    wrap printnightmare.py /usr/bin/python3 "$d/CVE-2021-1675/CVE-2021-1675.py" || true
    wrap windapsearch.py /usr/bin/python3 "$d/windapsearch/windapsearch.py" || true
    wrap username-anarchy /usr/bin/ruby "$TOOLS/passwords/username-anarchy/username-anarchy" || true
    wrap firefox_decrypt.py /usr/bin/python3 "$TOOLS/passwords/firefox_decrypt/firefox_decrypt.py" || true
    wrap firefox_decrypt /usr/bin/python3 "$TOOLS/passwords/firefox_decrypt/firefox_decrypt.py" || true
    ok 'GitHub tools ready in ~/tools'
}

# PKINITtools needs minikerberos + an OpenSSL-3-compatible oscrypto: own venv.
install_pkinittools() {
    local venv="$TOOLS/venvs/pkinittools" src="$TOOLS/ad/PKINITtools" f
    [[ -d "$src" ]] || return 0
    if ! python3 -c 'import ensurepip, venv' >/dev/null 2>&1; then
        warn 'PKINITtools: python3-venv is not installed (see the APT notes); skipped'
        return 0
    fi
    if [[ ! -x "$venv/bin/python" ]] || ! "$venv/bin/python" -c 'import minikerberos, oscrypto, impacket' >/dev/null 2>&1; then
        info 'Building the PKINITtools Python environment...'
        rm -rf -- "$venv"
        python3 -m venv "$venv"
        "$venv/bin/pip" install -q --upgrade pip >/dev/null
        "$venv/bin/pip" install -q impacket minikerberos 'oscrypto @ git+https://github.com/wbond/oscrypto.git' >/dev/null
    fi
    for f in gettgtpkinit.py getnthash.py gets4uticket.py; do
        wrap "$f" "$venv/bin/python" "$src/$f" || true
    done
    ok 'PKINITtools: gettgtpkinit.py, getnthash.py, gets4uticket.py'
}

# evil-winrm-py only works with the pypsrp it pins (0.8.1). Kali's package runs it on
# Kali's newer python3-pypsrp, where every connection fails with a TypeError. Upstream's
# latest release goes into ~/tools/venvs/evil-winrm-py with exactly the versions it pins
# (Kali's other Python packages stay visible: Kerberos through python3-gssapi), updated
# on re-run. evil-winrm-py and ewp run ~/.config/kali-clean/evil-winrm-py.sh, which uses
# that, or Kali's own copy if it ever works as installed.
install_evil_winrm_py() {
    local venv="$TOOLS/venvs/evil-winrm-py" launcher="$HOME/.config/kali-clean/evil-winrm-py.sh"
    local latest current out name
    [[ -x "$launcher" ]] || return 0
    if ! python3 -c 'import ensurepip, venv' >/dev/null 2>&1; then
        warn 'evil-winrm-py: python3-venv is not installed (see the APT notes); skipped'
        return 0
    fi
    latest="$(curl -fsSL --retry 2 --connect-timeout 20 https://pypi.org/pypi/evil-winrm-py/json 2>/dev/null \
        | jq -r '.info.version // ""' 2>/dev/null || true)"
    current="$("$venv/bin/python" -c 'import importlib.metadata as m; print(m.version("evil-winrm-py"))' 2>/dev/null || true)"
    if [[ ! -x "$venv/bin/evil-winrm-py" || ( -n "$latest" && "$current" != "$latest" ) ]]; then
        info "evil-winrm-py: installing ${latest:-the latest release} into ~/tools/venvs/evil-winrm-py..."
        [[ -x "$venv/bin/python" ]] || PATH="$SYSTEM_PATH" python3 -m venv --system-site-packages "$venv"
        if ! "$venv/bin/pip" install -q --disable-pip-version-check --ignore-installed evil-winrm-py >/dev/null 2>&1; then
            warn 'evil-winrm-py: could not install the latest release (offline?); the launcher retries on first use'
        fi
    fi
    for name in evil-winrm-py ewp; do
        wrap "$name" bash "$launcher" --over-system || true
    done
    [[ -x "$LOCAL_BIN/evil-winrm-py" ]] || return 0
    # A closed local port must end in a network error, not a TypeError.
    out="$(timeout 300 "$LOCAL_BIN/evil-winrm-py" -i 127.0.0.1 --port 9 -u kali-clean -p check 2>&1 || true)"
    if grep -qE 'TypeError|could not set up|needs python3-venv' <<< "$out"; then
        warn 'evil-winrm-py: still broken (see: evil-winrm-py -i 127.0.0.1); use evil-winrm meanwhile'
    else
        current="$("$venv/bin/python" -c 'import importlib.metadata as m; print(m.version("evil-winrm-py"))' 2>/dev/null || true)"
        ok "evil-winrm-py: works${current:+ ($current, pypsrp 0.8.1 in its own venv)}"
    fi
}

install_pipx_tools() {
    have pipx || { warn 'pipx is not installed (see the APT notes); pipx tools skipped'; return 0; }
    info 'Python tools with pipx (isolated, in your home; updated on re-run)...'
    pipx_get pywhisker 'git+https://github.com/ShutdownRepo/pywhisker.git'
    pipx_get adidnsdump adidnsdump
    pipx_get defaultcreds-cheat-sheet defaultcreds-cheat-sheet
    pipx_get git-dumper git-dumper
    pipx_get uploadserver uploadserver
    pipx_get wesng wesng
    # Kali's python3-pypykatz / wsgidav usually bring these commands already.
    if pipx_has pypykatz || ! PATH="$SYSTEM_PATH" command -v pypykatz >/dev/null 2>&1; then
        pipx_get pypykatz pypykatz
    fi
    if pipx_has wsgidav || ! PATH="$SYSTEM_PATH" command -v wsgidav >/dev/null 2>&1; then
        pipx_get wsgidav wsgidav cheroot
    fi
    alias_cmd pywhisker.py pywhisker
    ok 'pipx tools: pywhisker, adidnsdump, creds, git-dumper, uploadserver, wes, pypykatz, wsgidav'
}

# PsExec, procdump and accesschk (32/64-bit) from Microsoft's live share; a newer copy
# there replaces yours on the next run.
readonly -a SYSINTERNALS_TOOLS=( PsExec.exe PsExec64.exe procdump.exe procdump64.exe accesschk.exe accesschk64.exe )

install_sysinternals() {
    local dir="$TOOLS/windows/Sysinternals" name f
    local -a failed=()
    local -A wanted=()
    mkdir -p -- "$dir"
    # Earlier versions unpacked the whole Sysinternals Suite here (Eula.txt is part of it).
    if [[ -f "$dir/Eula.txt" ]]; then
        for name in "${SYSINTERNALS_TOOLS[@]}"; do wanted["${name,,}"]=1; done
        for f in "$dir"/*; do
            [[ -f "$f" && ! -L "$f" ]] || continue
            name="${f##*/}"
            [[ -n "${wanted[${name,,}]+set}" ]] && continue
            rm -f -- "$f"
        done
    fi
    for name in "${SYSINTERNALS_TOOLS[@]}"; do
        fetch_file "https://live.sysinternals.com/$name" "$dir/$name" || failed+=("$name")
    done
    if ((${#failed[@]})); then
        warn "Sysinternals: could not download $(words "${failed[@]}") from live.sysinternals.com"
    fi
    return 0
}

install_release_binaries() {
    local w="$TOOLS/windows" dl="$MANAGED_BIN/dl"
    info 'Release binaries from GitHub (latest release, updated on re-run)...'
    gh_release ropnop/kerbrute '^kerbrute_(linux_amd64|windows_amd64\.exe)$' "$dl"
    if [[ -s "$dl/kerbrute_linux_amd64" ]]; then
        install -m 0755 -- "$dl/kerbrute_linux_amd64" "$MANAGED_BIN/kerbrute"
        wrap kerbrute '' "$MANAGED_BIN/kerbrute" || true
    fi
    if [[ -s "$dl/kerbrute_windows_amd64.exe" ]]; then
        mkdir -p -- "$w/kerbrute"
        install -m 0644 -- "$dl/kerbrute_windows_amd64.exe" "$w/kerbrute/kerbrute_windows_amd64.exe"
    fi
    gh_release ropnop/go-windapsearch '^windapsearch-linux-amd64$' "$dl"
    if [[ -s "$dl/windapsearch-linux-amd64" ]]; then
        install -m 0755 -- "$dl/windapsearch-linux-amd64" "$MANAGED_BIN/windapsearch"
        wrap windapsearch '' "$MANAGED_BIN/windapsearch" || true
    fi
    gh_release BeichenDream/GodPotato '^GodPotato.*\.exe$' "$w/potatoes"
    gh_release itm4n/PrintSpoofer '^PrintSpoofer(32|64)\.exe$' "$w/potatoes"
    gh_release ohpe/juicy-potato '^JuicyPotato.*\.exe$' "$w/potatoes"
    release_zip antonioCoco/JuicyPotatoNG '\.zip$' "$w/potatoes"
    release_zip antonioCoco/RunasCs '\.zip$' "$w/RunasCs"
    gh_release AlessandroZ/LaZagne '^LaZagne.*\.exe$' "$w/LaZagne"
    gh_release itm4n/PrivescCheck '^PrivescCheck\.ps1$' "$w/PrivescCheck"
    install_sysinternals
    ok 'Release binaries: kerbrute, windapsearch, potatoes, RunasCs, LaZagne, PrivescCheck, Sysinternals'
}

# bloodhound-cli (SpecterOps) runs BloodHound CE in Docker. The command is the
# kali-clean wrapper ~/.config/kali-clean/bloodhound-cli.sh, which starts Docker
# when a command needs it and covers the docker group until your next login.
install_bloodhound_cli() {
    local arch dl tmp
    case "$(dpkg --print-architecture 2>/dev/null)" in
        amd64) arch=amd64 ;;
        arm64) arch=arm64 ;;
        *) warn 'bloodhound-cli: no release for this CPU architecture'; return 0 ;;
    esac
    dl="$MANAGED_BIN/dl/bloodhound-cli-linux-$arch.tar.gz"
    gh_release SpecterOps/bloodhound-cli '^bloodhound-cli-linux-'"$arch"'\.tar\.gz$' "$MANAGED_BIN/dl"
    [[ -s "$dl" ]] || return 0
    tmp="$(mktemp -d)"
    if tar -xzf "$dl" -C "$tmp" bloodhound-cli 2>/dev/null && [[ -s "$tmp/bloodhound-cli" ]]; then
        install -m 0755 -- "$tmp/bloodhound-cli" "$MANAGED_BIN/bloodhound-cli"
    fi
    rm -rf -- "$tmp"
    if [[ ! -x "$MANAGED_BIN/bloodhound-cli" ]]; then
        warn 'bloodhound-cli: the release archive did not contain the program'
        return 0
    fi
    wrap bloodhound-cli bash "$HOME/.config/kali-clean/bloodhound-cli.sh" || true
    configure_bloodhound_cli
    join_docker_group
    if have docker && ! docker compose version >/dev/null 2>&1; then
        warn 'bloodhound-cli needs Docker Compose v2: sudo apt install docker-compose'
    elif ! have docker && ! have podman; then
        warn 'bloodhound-cli needs Docker: sudo apt install docker.io docker-compose'
    fi
    ok 'bloodhound-cli: BloodHound CE in Docker (bloodhound-cli install, UI http://127.0.0.1:8888)'
}

# First-time defaults only; an existing bloodhound-cli setup is left alone.
configure_bloodhound_cli() {
    local dir="$HOME/.config/bloodhound"
    [[ -e "$dir/.env" || -e "$dir/bloodhound.config.json" ]] && return 0
    mkdir -p -- "$dir"
    cat > "$dir/.env" <<'EOF'
# kali-clean defaults for bloodhound-cli; Docker Compose reads this file.
# BloodHound UI on 127.0.0.1:8888, so 8080 stays free for Burp.
BLOODHOUND_PORT=8888
# neo4j off 7474/7687, which Kali's own bloodhound package (neo4j) uses.
NEO4J_WEB_PORT=7475
NEO4J_DB_PORT=7688
EOF
    "$MANAGED_BIN/bloodhound-cli" config set root_url http://127.0.0.1:8888 >/dev/null 2>&1 \
        || warn 'bloodhound-cli: run once: bloodhound-cli config set root_url http://127.0.0.1:8888'
}

# env_value VALUE — a value from a Docker Compose .env line: surrounding quotes go, and
# so does an inline " # comment" after an unquoted value.
env_value() {
    local v=$1
    if [[ "$v" == \"*\" || "$v" == \'*\' ]]; then
        v="${v:1:${#v}-2}"
    else
        v="${v%%[[:space:]]#*}"
        v="${v%"${v##*[![:space:]]}"}"
    fi
    printf '%s' "$v"
}

# NetExec can mark accounts it compromises as owned in BloodHound's graph database
# (bh_enabled in ~/.nxc/nxc.conf, off by default). Its defaults expect that database on
# 127.0.0.1:7687; bloodhound-cli runs it where ~/.config/bloodhound/.env says (7688 with
# kali-clean's defaults). Only settings still at NetExec's own defaults are changed.
configure_netexec_bloodhound() {
    local env="$HOME/.config/bloodhound/.env" conf="$HOME/.nxc/nxc.conf" default changed
    local port=7687 user=neo4j pass=bloodhoundcommunityedition line
    PATH="$SYSTEM_PATH" command -v nxc >/dev/null 2>&1 || return 0
    if [[ -r "$env" ]]; then
        while IFS= read -r line; do
            line="${line%$'\r'}"
            case "$line" in
                NEO4J_DB_PORT=*) port="$(env_value "${line#*=}")" ;;
                NEO4J_USER=*) user="$(env_value "${line#*=}")" ;;
                NEO4J_SECRET=*) pass="$(env_value "${line#*=}")" ;;
            esac
        done < "$env"
    fi
    if [[ ! "$port" =~ ^[0-9]+$ || -z "$user" || -z "$pass" ]]; then
        warn "NetExec: could not read bloodhound-cli's database settings from ${env/#"$HOME"/\~}"
        return 0
    fi
    if [[ ! -f "$conf" ]]; then
        # NetExec's own default config, as its first run would copy it.
        default="$(PATH="$SYSTEM_PATH" python3 -c 'import os, nxc; print(os.path.join(os.path.dirname(nxc.__file__), "data", "nxc.conf"))' 2>/dev/null || true)"
        [[ -n "$default" && -f "$default" ]] || return 0
        mkdir -p -- "${conf%/*}"
        install -m 0644 -- "$default" "$conf"
    fi
    changed="$(python3 - "$conf" "$port" "$user" "$pass" <<'PYEOF'
import os, re, sys, tempfile
path, port, user, secret = sys.argv[1:5]
defaults = {"bh_uri": "127.0.0.1", "bh_port": "7687", "bh_user": "neo4j", "bh_pass": "bloodhoundcommunityedition"}
wanted = {"bh_uri": "127.0.0.1", "bh_port": port, "bh_user": user, "bh_pass": secret}
with open(path, encoding="utf-8", errors="surrogateescape") as f:
    lines = f.read().splitlines(keepends=True)
section, header, seen, changed = None, None, set(), []
for i, line in enumerate(lines):
    m = re.match(r"\s*\[([^\]]+)\]\s*$", line)
    if m:
        section = m.group(1).strip()
        if section == "BloodHound":
            header = i
        continue
    if section != "BloodHound":
        continue
    m = re.match(r"(\s*)(bh_uri|bh_port|bh_user|bh_pass)(\s*[=:]\s*)(.*?)\s*$", line)
    if not m:
        continue
    key, value = m.group(2), m.group(4)
    seen.add(key)
    if value != wanted[key] and value == defaults[key]:
        lines[i] = f"{m.group(1)}{key}{m.group(3)}{wanted[key]}\n"
        changed.append(key)
missing = [k for k in wanted if k not in seen]
if missing:
    block = [f"{k} = {wanted[k]}\n" for k in missing]
    if header is None:
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        lines += ["\n", "[BloodHound]\n", "bh_enabled = False\n"] + block
    else:
        lines[header + 1:header + 1] = block
    changed += missing
if changed:
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".nxc.conf.")
    with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.writelines(lines)
    os.chmod(tmp, os.stat(path).st_mode & 0o7777)
    os.replace(tmp, path)
print(" ".join(changed))
PYEOF
)" || { warn 'NetExec: could not update ~/.nxc/nxc.conf'; return 0; }
    ok "NetExec: BloodHound settings match bloodhound-cli (graph database 127.0.0.1:$port)${changed:+; set $changed}"
}

# bloodhound-cli talks to Docker as you, which takes the docker group (Kali's
# documented setup). A login session picks it up at the next login; the wrapper
# covers the current one.
join_docker_group() {
    getent group docker >/dev/null 2>&1 || return 0
    id -nG "$USER" | tr ' ' '\n' | grep -qx docker && return 0
    if sudo usermod -aG docker "$USER"; then
        ok "Added $USER to the docker group (for bloodhound-cli)"
    else
        warn "Could not add $USER to the docker group; bloodhound-cli will say how"
    fi
}

link_transfer_dirs() {
    local w="$TOOLS/windows" l="$TOOLS/linux" p="$TOOLS/pivot"
    safe_link /usr/share/windows-resources "$w/kali-windows-resources"
    safe_link /usr/share/windows-resources/binaries "$w/binaries"
    safe_link /usr/share/windows-resources/mimikatz "$w/mimikatz"
    safe_link /usr/share/windows-resources/rubeus "$w/rubeus"
    if [[ -d /usr/share/windows-resources/powersploit ]]; then
        safe_link /usr/share/windows-resources/powersploit "$w/PowerSploit"
    else
        safe_link /usr/share/powersploit "$w/PowerSploit"
    fi
    safe_link /usr/share/windows-resources/powercat "$w/powercat"
    safe_link /usr/share/nishang "$w/nishang"
    safe_link /usr/share/sharphound "$w/sharphound"
    safe_link /usr/share/peass/winpeas "$w/winpeas"
    safe_link /usr/share/peass/linpeas/linpeas.sh "$l/linpeas.sh"
    safe_link /usr/share/pspy "$l/pspy"
    safe_link /usr/share/chisel-common-binaries "$p/chisel"
    safe_link /usr/share/ligolo-ng-common-binaries "$p/ligolo-ng"
    safe_link /usr/share/webshells "$TOOLS/web/webshells"
    safe_link /usr/share/laudanum "$TOOLS/web/laudanum"
    install -m 0644 -- "$SCRIPT_DIR/tools/README.txt" "$TOOLS/README.txt"
    ok 'Transfer folders: ~/tools/windows, ~/tools/linux, ~/tools/pivot (see ~/tools/README.txt)'
}

install_tools() {
    section 'Tools'
    setup_directories
    optional 'Old folders' retire_platform_dirs
    optional 'Retired tools' retire_old_tools
    optional 'Wordlists' install_wordlists
    optional 'Impacket names' install_impacket_names
    optional 'GitHub tools' install_git_tools
    optional 'PKINITtools' install_pkinittools
    optional 'evil-winrm-py' install_evil_winrm_py
    optional 'pipx tools' install_pipx_tools
    optional 'Release binaries' install_release_binaries
    optional 'bloodhound-cli' install_bloodhound_cli
    optional 'NetExec + BloodHound' configure_netexec_bloodhound
    optional 'Command names' install_command_names
    optional 'Transfer folders' link_transfer_dirs
}

# ============================================================== verification
verify_desktop() {
    section 'Checks'
    check_configs "$HOME"
    python3 "$HOME/.config/i3/status.py" --once >/dev/null || die 'The i3 bar status script failed its self-test'
    python3 "$HOME/.config/i3/scripts/vm-autofit.py" --self-test >/dev/null \
        || warn 'The VMware resize helper failed its self-test (the desktop will not follow the window size)'
    bash "$HOME/.config/i3/scripts/set-wallpaper.sh" --check || warn 'Wallpaper check failed'
    local missing=() tool
    for tool in alacritty zsh tmux rofi; do
        have "$tool" || missing+=("$tool")
    done
    ((${#missing[@]} == 0)) || warn "Desktop: not installed (see the APT notes): $(words "${missing[@]}")"
    ok 'i3, bar, zsh, tmux and wallpaper checks passed'
}

readonly -a EXPECTED_COMMANDS=(
    nmap rustscan ffuf gobuster feroxbuster whatweb nikto wpscan sqlmap burpsuite
    nxc netexec evil-winrm evil-winrm-py certipy-ad certipy bloodyad bloodhound-ce-python
    bloodhound-cli docker kerbrute windapsearch windapsearch.py ldapsearch ldapdomaindump ldeep
    enum4linux enum4linux-ng smbclient smbmap rpcclient responder Responder.py mitm6 coercer krbrelayx.py
    PetitPotam.py gettgtpkinit.py getnthash.py targetedKerberoast.py pywhisker gMSADumper.py noPac.py
    CVE-2021-1675.py adidnsdump pypykatz secretsdump.py GetUserSPNs.py GetNPUsers.py psexec.py wmiexec.py
    smbexec.py ntlmrelayx.py smbserver.py mssqlclient.py lookupsid.py ticketer.py raiseChild.py
    hashcat john ssh2john.py office2john.py hydra cewl cupp username-anarchy creds gpp-decrypt
    msfconsole msfvenom searchsploit chisel ligolo-proxy sshuttle proxychains4 socat rlwrap penelope
    xfreerdp3 swaks smtp-user-enum onesixtyone snmpwalk ipmitool linpeas wes uploadserver goshs
    git-dumper firefox_decrypt.py clocksync
)

report_commands() {
    local cmd
    local -a missing=()
    for cmd in "${EXPECTED_COMMANDS[@]}"; do
        PATH="$LOCAL_BIN:$MANAGED_BIN:$SYSTEM_PATH" command -v -- "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if ((${#missing[@]})); then
        warn "Commands not available: $(words "${missing[@]}")"
    fi
    ok "$(( ${#EXPECTED_COMMANDS[@]} - ${#missing[@]} ))/${#EXPECTED_COMMANDS[@]} key commands available from any directory"
}

# hashcat -I lists the devices it can crack on. None means every attack stops at once.
check_hashcat() {
    have hashcat || return 0
    local out devices
    local -a envs=()
    # The same switch .zshrc makes: Mesa's rusticl on its own shows no device without it.
    if [[ -e /etc/OpenCL/vendors/rusticl.icd && ! -e /etc/OpenCL/vendors/pocl.icd ]]; then
        envs=("RUSTICL_ENABLE=${RUSTICL_ENABLE:-llvmpipe}")
    fi
    out="$(cd /tmp && env "${envs[@]}" timeout 120 hashcat -I 2>&1 || true)"
    devices="$(grep -c 'Backend Device ID' <<< "$out" || true)"
    if ((devices > 0)); then
        ok "hashcat: $devices OpenCL device(s) to crack on (hashcat -I)"
    else
        warn 'hashcat: no OpenCL device, so every attack stops at once. Fix: sudo apt install pocl-opencl-icd'
    fi
}

print_summary() {
    printf '\n%s%sDone.%s Reboot (or log out) and pick %si3%s at the login screen.\n\n' \
        "$C_BOLD" "$C_GREEN" "$C_RESET" "$C_BOLD" "$C_RESET"
    printf '  %-16s %s\n' 'Tools' "$TOOLS  (index: ~/tools/README.txt)"
    printf '  %-16s %s\n' 'VPN files' "$HOME/vpn"
    printf '  %-16s %s\n' 'Wordlists' "$HOME/wordlists"
    printf '  %-16s %s\n' 'tmux logs' "$HOME/logs/tmux  (prefix + P)"
    printf '  %-16s %s\n' 'Screenshots' "$HOME/Pictures/Screenshots  (Print)"
    printf '  %-16s %s\n' 'Backups' "${BACKUP_DIR:-$BACKUP_ROOT}"
    printf '  %-16s %s\n' 'Log' "$LOG_FILE"
    if [[ -s "$ISSUES_FILE" ]]; then
        printf '\n%sNotes (%s) — nothing here breaks the desktop:%s\n' "$C_YELLOW" "$(wc -l < "$ISSUES_FILE")" "$C_RESET"
        sed 's/^/  - /' "$ISSUES_FILE"
    fi
    if ((BLOCKED_TOTAL > 0)); then
        printf '\n%s%s package(s) were skipped because installing them would have removed\n' "$C_YELLOW" "$BLOCKED_TOTAL"
        printf 'packages you have (Kali is behind its repository). To add them:%s\n' "$C_RESET"
        printf '    sudo apt update && sudo apt full-upgrade -y && sudo reboot\n'
        printf '    then run ./install.sh again (it only adds what is missing).\n'
    fi
    printf '\n%sBloodHound CE: bloodhound-cli install (Docker, UI http://127.0.0.1:8888)%s\n' "$C_DIM" "$C_RESET"
    if is_vmware; then
        printf '%sWindows host: host/vmware-hotkey-guard.ps1 stops VMware'"'"'s Ctrl+E/R/Z from powering off, resetting or suspending this VM (README)%s\n' \
            "$C_DIM" "$C_RESET"
    fi
}

# ============================================================== main
main() {
    if (($#)); then
        case "$1" in
            -h|--help) sed -n '2,20p' "$0"; return 0 ;;
            *) die 'This installer takes no options. Run: ./install.sh' ;;
        esac
    fi
    require_normal_user
    require_kali
    choose_wallpaper
    start_sudo

    install_packages
    install_dotfiles
    apply_wallpaper
    optional 'tmux plugins' install_tmux_plugins
    reload_running_tmux
    optional 'VMware clipboard' start_vmware_agent
    configure_login_shell
    optional 'Firefox' install_firefox
    install_tools

    verify_desktop
    report_commands
    optional 'hashcat check' check_hashcat
    print_summary
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
