#!/usr/bin/env bash
# kali-clean: evil-winrm-py (and ewp) that always runs.
#
# evil-winrm-py replaces part of pypsrp with its own code and only works with
# pypsrp 0.8.1 (upstream pins it). Kali's package runs on Kali's python3-pypsrp,
# which since 0.9.0 makes every connection fail with "TypeError: ... send() got an
# unexpected keyword argument 'retries_on_read_timeout'". This runs Kali's own
# evil-winrm-py with pypsrp 0.8.1 from ~/tools/venvs/evil-winrm-py (it still sees
# Kali's other Python packages, Kerberos included), building that venv on first
# use. If Kali's own copy works as installed, it runs that instead.
set -euo pipefail

sys_path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
venv="$HOME/tools/venvs/evil-winrm-py"
cmd="$(PATH=$sys_path command -v evil-winrm-py 2>/dev/null || true)"
[[ -n "$cmd" ]] || { echo 'evil-winrm-py is not installed: sudo apt install evil-winrm-py' >&2; exit 127; }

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

if [[ -x "$venv/bin/python" ]] && "$venv/bin/python" -c "$check" 2>/dev/null; then
    exec "$venv/bin/python" "$cmd" "$@"
fi
if PATH=$sys_path python3 -c "$check" 2>/dev/null; then
    exec "$cmd" "$@"
fi

echo "evil-winrm-py: Kali's pypsrp is too new for it; adding pypsrp 0.8.1 for it alone (once)..." >&2
rm -rf -- "$venv"
mkdir -p -- "${venv%/*}"
PATH=$sys_path python3 -m venv --system-site-packages "$venv" >&2 \
    || { echo 'evil-winrm-py: needs python3-venv: sudo apt install python3-venv' >&2; exit 1; }
if ! "$venv/bin/pip" install -q --disable-pip-version-check 'pypsrp==0.8.1' >&2 \
        || ! "$venv/bin/python" -c "$check"; then
    rm -rf -- "$venv"
    echo 'evil-winrm-py: could not set up pypsrp 0.8.1 (no Internet?); use evil-winrm meanwhile' >&2
    exit 1
fi
exec "$venv/bin/python" "$cmd" "$@"
