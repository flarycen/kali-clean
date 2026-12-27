# kali-clean

A simple, out-of-the-box i3 build for Kali: black, minimal and fast, with the tooling for Active Directory, Windows and Linux work already in place. Inspired by [xct](https://github.com/xct/kali-clean) and [Pebl3](https://github.com/Pebl3/kali-clean), built and tailored.

## Install

Open Firefox once and close it (that creates the profile the theme and add-ons go into). Then, as your normal user, not root:

```bash
git clone https://github.com/flarycen/kali-clean
cd kali-clean
./install.sh
```

Pick a wallpaper, wait for **Done**, reboot and choose **i3** at the login screen. To update later: `git pull && ./install.sh`.

The installer never removes packages. On the system itself it only makes zsh your login shell, adds you to the `docker` group (for BloodHound CE) and unpacks `/usr/share/wordlists/rockyou.txt`. Every dotfile it replaces is backed up in `~/.local/state/kali-clean/backups`, and your old desktop stays in the session menu of the login screen.

On a Windows host running VMware, run this once in PowerShell so Ctrl+E (power off), Ctrl+R (reset) and Ctrl+Z (suspend) can't hit the VM when it doesn't have the keyboard. It sits in the tray and starts at login; inside the VM the keys keep working:

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/flarycen/kali-clean/main/host/vmware-hotkey-guard.ps1 -OutFile $env:TEMP\vmware-hotkey-guard.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File $env:TEMP\vmware-hotkey-guard.ps1 -Install
```

## Shortcuts

`Mod` is the Windows (Super) key.

| Keys | |
| --- | --- |
| `Mod+Enter` | terminal, in the folder of the focused terminal |
| `Mod+d` | launcher |
| `Mod+Shift+F` | Firefox with FoxyProxy (Burp `:8080`, SOCKS `:9050` / `:1080`) |
| `Mod+Shift+N` | file manager |
| `Print` / `Mod+Shift+P` | screenshot: select an area, `Ctrl+S` saves it to `~/Pictures/Screenshots`, `Ctrl+C` copies it |
| `Mod+Shift+B` | wallpaper |
| `Mod+Shift+X` | lock |
| `Mod+arrows` | go to the window in that direction; with `Shift` it moves there |
| `Mod+h` / `Mod+v` | the next window opens beside / below |
| `Mod+f` / `Mod+r` | full screen / resize with the arrows, `Esc` ends it |
| `Mod+Shift+Q` | close window |
| `Mod+1` … `Mod+0` | workspaces; with `Shift` the window moves there |
| `Mod+Shift+E` | log out |

tmux keeps every stock binding (the prefix is `Ctrl-b`) and adds `prefix + Alt-Shift-P` (save everything in the pane to `~/logs/tmux`), `prefix + P` (log the pane from now on) and `prefix + Ctrl-s` / `prefix + Ctrl-r` (save / restore sessions). Selecting text with the mouse copies it, straight to the host clipboard too; in copy mode `Enter` or `y` does the same.

| Command | |
| --- | --- |
| `export ip=10.0.20.10` | the target: `$ip` in every shell, and shown in the bar |
| `serve windows` / `serve linux` | hand a target its files (winPEAS, potatoes, linpeas ...) over HTTP, with the download lines to paste |
| `clocksync DC_IP` / `clocksync off` | keep the clock on the DC's time for Kerberos |
| `bloodhound-cli install` | BloodHound CE on http://127.0.0.1:8888 |
| `clear reverse history` | empty the command history (Ctrl+R) in every open shell |

Tools run by typing their name, also as `name.py` where that is the usual spelling (`secretsdump.py`). VPN files go in `~/vpn`.

## Look

Near-black, JetBrains Mono, square 1px borders and a white border on the focused window. The prompt is just the folder you are in and a dot (red after a failed command). Typed text is white and bold, and a command or file that exists is underlined, so a typo shows before you press Enter. nmap, dig and Impacket output is coloured on what matters: open ports, hosts, hashes, passwords. In tmux every pane looks the same, and a white line marks the focused one. The top bar shows CPU, RAM, disk, VPN IP, target and time (a click on an address copies it), and the desktop follows the VMware window size.

![Desktop](desktop.png)
![tmux](tmux.png)
