#!/usr/bin/env bash
# evil-winrm-py (and ewp) from an environment of its own. It replaces parts of pypsrp and
# works only with the version it pins; with Kali's newer one every connection ends in
# "TypeError: ... unexpected keyword argument 'retries_on_read_timeout'". install.sh keeps
# the environment current, and it is built here when it is missing.
set -euo pipefail

venv="$HOME/.local/share/kali-clean/venvs/evil-winrm-py"

# Both modules are in the environment itself, for the Python that Kali has now.
ready() {
    local python site
    python="$(readlink -e -- "$venv/bin/python")" || return 1
    site="$venv/lib/${python##*/}/site-packages"
    [[ -d "$site/evil_winrm_py" && -d "$site/pypsrp" && -f "$venv/bin/evil-winrm-py" ]]
}

if ! ready; then
    echo 'evil-winrm-py: setting up its Python environment (once)...' >&2
    rm -rf -- "$venv"
    # Kali's packages stay visible for python3-gssapi (Kerberos).
    if ! { /usr/bin/python3 -m venv --system-site-packages "$venv" \
            && "$venv/bin/pip" install -q --disable-pip-version-check --ignore-installed evil-winrm-py \
            && ready; } >&2; then
        rm -rf -- "$venv"
        echo 'evil-winrm-py: that failed (no Internet, or python3-venv missing); evil-winrm works meanwhile' >&2
        exit 1
    fi
fi
exec "$venv/bin/python" "$venv/bin/evil-winrm-py" "$@"
