# MCS-NOMAD set-up

One menu, 6 phases, in order. Every phase can be run again. Log: `C:\MCS-Setup\logs`.

## Run

1. Fresh Windows 11 Pro, local admin account `mcsdrama`, internet connected.
2. Copy this folder to the Desktop.
3. Double-click `RUN-ME.cmd` → Yes to the admin prompt.
4. Type `A` (runs every phase not yet done). It stops for restarts and manual steps: restart, run `RUN-ME.cmd`, `A` again.

## Phases

| # | Phase | Network | You do by hand (script pauses) |
|---|---|---|---|
| 1 | Pre-flight checks | any | nothing |
| 2 | Bench: PC name `MCS-NOMAD`, updates off, power, device power-off, OneDrive out | internet | BIOS; AMD/NVIDIA/Intel/Realtek drivers; Windows Update to clean; activate |
| 3 | Eos: firewall, `C:\MCS-Shows` | either | install Eos v3.3.x; key in PROG-WING; Eos settings (list on screen); displays, touch, show file |
| 4 | Backups: `C:\MCS-Backup`, shares, `mcsbackup` account, USB task (SYSTEM) | any | choose `mcsbackup` password (envelope); enrol stick |
| 5 | Show network: `LX` 10.101.100.101, `CONTROL` 10.102.100.101, Wi-Fi `MCSHall-Show`, Private, time + root CA from Pi | show network | Wi-Fi passphrase (envelope) |
| 6 | Kiosk: Eos only, auto sign-in `MCS Show` | any | confirm |

Restart after 6 → boots into Eos.

## After

- Way out of the kiosk: Ctrl+Alt+Del → Sign out → Other user → `mcsdrama`.
- Pi side of backups: `mcs-backup\INSTALL.md` Part 2 (on the Pi).
- Tests: install manual 12.1, T29 and `nomad-kiosk\KIOSK.md` K1–K8.
- `restic.exe` 0.19.1 is already in `mcs-backup\nomad\tools` (SHA-256 checked against restic's release list).

## Not scripted

Do Not Disturb; Startup apps tidy; BIOS; drivers; activation; Eos install and settings. All listed on screen when the script pauses.
