#!/usr/bin/env bash
# kali-clean: evil-winrm-py (and ewp) that always runs.
#
# evil-winrm-py replaces part of pypsrp with its own code and only works with the
# pypsrp it pins (0.8.1). Kali's python3-pypsrp is newer, and with it every connection
# fails: "TypeError: ... send() got an unexpected keyword argument
# 'retries_on_read_timeout'". ./install.sh keeps upstream's latest release in
# ~/tools/venvs/evil-winrm-py with exactly the versions it pins (Kali's other Python
# packages stay visible, Kerberos included). This runs that, or Kali's own copy if it
# works as installed, and sets the venv up on first use when it is missing.
set -euo pipefail

sys_path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
venv="$HOME/tools/venvs/evil-winrm-py"
cmd="$(PATH=$sys_path command -v evil-winrm-py 2>/dev/null || true)"

# Exit 0 when this Python's evil-winrm-py and pypsrp fit together.
check='
import inspect, sys
try:
    import pypsrp.wsman as wsman
    from evil_winrm_py.pypsrp_ewp.wsman import _TransportHTTPEWP
except Exception:
    sys.exit(2)
takes = inspect.signature(_TransportHTTPEWP.send).parameters
fits = "retries_on_read_timeout" in takes or any(p.kind is p.VAR_KEYWORD for p in takes.values())
sys.exit(0 if fits or "retries_on_read_timeout" not in inspect.getsource(wsman.WSMan.invoke) else 1)
'
fits() { [[ -x "$1" ]] && "$1" -c "$check" 2>/dev/null; }

if fits "$venv/bin/python"; then
    [[ -x "$venv/bin/evil-winrm-py" ]] && exec "$venv/bin/evil-winrm-py" "$@"
    # A venv from an earlier kali-clean: only pypsrp 0.8.1, for Kali's own copy.
    [[ -n "$cmd" ]] && exec "$venv/bin/python" "$cmd" "$@"
fi
if [[ -n "$cmd" ]] && PATH=$sys_path python3 -c "$check" 2>/dev/null; then
    exec "$cmd" "$@"
fi

echo 'evil-winrm-py: setting up its own Python environment (once)...' >&2
rm -rf -- "$venv"
mkdir -p -- "${venv%/*}"
PATH=$sys_path python3 -m venv --system-site-packages "$venv" >&2 \
    || { echo 'evil-winrm-py: needs python3-venv: sudo apt install python3-venv' >&2; exit 1; }
if ! "$venv/bin/pip" install -q --disable-pip-version-check --ignore-installed evil-winrm-py >&2 \
        || ! fits "$venv/bin/python" || [[ ! -x "$venv/bin/evil-winrm-py" ]]; then
    rm -rf -- "$venv"
    echo 'evil-winrm-py: could not set up its Python environment (no Internet?); use evil-winrm meanwhile' >&2
    exit 1
fi
exec "$venv/bin/evil-winrm-py" "$@"
