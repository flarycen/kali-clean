~/tools — kali-clean
====================

Every attacker-side tool runs by name from any directory, also as name.py
(secretsdump.py, GetUserSPNs.py, ssh2john.py, gettgtpkinit.py ...). `sudo NAME`
works too. ./install.sh keeps everything here up to date.

Hand a file to a target:   serve ~/tools/windows/potatoes
(prints wget / iwr lines for your VPN IP, then serves the folder over HTTP)

windows/   for Windows targets
  sharp/                 Rubeus, Seatbelt, SharpUp, Certify, Snaffler, SharpView, Whisker,
                         SharpGPOAbuse, SharpDPAPI, SharpChrome, SharpLAPS, SweetPotato,
                         Inveigh  (.NET 4.7 AnyCPU, nightly builds from SharpCollection)
  potatoes/              GodPotato, PrintSpoofer, JuicyPotato, JuicyPotatoNG
  RunasCs/  LaZagne/  PrivescCheck/  kerbrute/
  Sysinternals/          PsExec, procdump, accesschk (32- and 64-bit)
  winpeas/               winPEAS exe/bat/ps1
  sharphound/            SharpHound (or download the matching one in BloodHound:
                         Settings > Download Collectors)
  mimikatz/  rubeus/  PowerSploit/ (PowerView, PowerUp)  powercat/  nishang/
  binaries/              nc.exe, plink.exe, wget.exe ...
  nc/                    nc.exe, nc64.exe
  Inveigh/  DomainPasswordSpray/  LAPSToolkit/  PowerUpSQL/  Invoke-TheHash/

linux/     for Linux targets
  linpeas.sh  pspy/  LinEnum/  linux-smart-enumeration/ (lse.sh)
  linux-exploit-suggester/ (linux-exploit-suggester.sh)

pivot/     chisel/ (every OS)  ligolo-ng/ (agents + proxy, same version as ligolo-proxy)

ad/        the scripts behind targetedKerberoast.py, gettgtpkinit.py, getnthash.py,
           gets4uticket.py, gMSADumper.py, PetitPotam.py, noPac.py, CVE-2021-1675.py,
           windapsearch.py
passwords/ username-anarchy, firefox_decrypt
web/       webshells, laudanum

Wordlists: ~/wordlists (rockyou.txt, SecLists, PayloadsAllTheThings)
