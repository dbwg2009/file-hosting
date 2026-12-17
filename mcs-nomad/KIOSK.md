# MCS-NOMAD: Eos kiosk

Windows 11 Pro → Assigned Access, restricted user experience (multi-app kiosk), one allowed app set (Eos), taskbar hidden, auto sign-in. Shell Launcher is Enterprise/Education/IoT only: not available on Pro.

| Account | Type | Gets |
|---|---|---|
| `MCS Show` | Standard, no password, auto sign-in | Eos only. No taskbar, Start, Explorer, Settings, Task Manager, PowerShell |
| `mcsdrama` | Admin (envelope) | Normal Windows. Not affected by the kiosk |

Files: `Set-EosKiosk.ps1` (this folder). Installs to `C:\MCS-Kiosk` (watchdog, config, logs).

## Before

Build sheet 7.1 steps 1–20 done, as `mcsdrama`. Then, in Eos (Shell → Settings → General):

| Setting | Value |
|---|---|
| Open in "Shell" E.C.U. | Off (boots straight into Primary) |
| Fullscreen ETCnomad | On |
| Show / Media / Model Archive Path | `C:\MCS-Shows\Eos` |

Launch Eos once as `mcsdrama`, close it, accept any firewall prompt (Private).

## Install (admin PowerShell, as mcsdrama)

```powershell
cd <USB>\nomad-kiosk
Unblock-File .\Set-EosKiosk.ps1
.\Set-EosKiosk.ps1
Restart-Computer
```

Launcher not found → right-click **Launch Eos Family** → Properties → copy Target:

```powershell
.\Set-EosKiosk.ps1 -Launcher 'C:\Program Files\ETC\EosFamily\v3\<target>.exe'
```

## Backup task (must redo after kiosk)

The USB-stick task must run as SYSTEM, or it never fires while `MCS Show` is signed in:

```powershell
cd <USB>\mcs-backup\nomad
.\Setup-MCSBackup.ps1
```

Stick feedback under the kiosk = Windows message box over Eos ("MCS backup: done … safe to pull"). Pi pull/push over SMB is unaffected.

## First boot checks

| # | Check | Pass |
|---|---|---|
| K1 | Power on, hands off | Signs in as `MCS Show`, Eos opens full-screen on all 3 screens, Primary, no taskbar |
| K2 | Eos: exit to Windows | Eos back within ~5 s (per `OnEosExit`) |
| K3 | Win, Win+R, Win+E, Ctrl+Shift+Esc, right-click desktop | Nothing usable opens |
| K4 | Eos: save show, then open it | Saved in `C:\MCS-Shows\Eos` |
| K5 | Eos output: sACN on `LX`, iRFR/OSC on `CONTROL` | As T-tests 7/9 |
| K6 | Plug `MCS-BACKUP` stick | Message box "done", stick log written |
| K7 | Ctrl+Alt+Del → Sign out → Other user → `mcsdrama` | Normal desktop |
| K8 | Restart from `mcsdrama` | Back into kiosk |
| K9 | Ctrl+Alt+F12; Ontime button; try a link off the Pi; Ctrl+Alt+B in Eos | Browser window opens; Ontime loads, no cert warning; off-Pi blocked; Eos Intensity Block still works |

K1 fails and Eos shows a blocked-app message, or something in Eos won't open:

```powershell
# as mcsdrama, admin
.\Set-EosKiosk.ps1 -Status                       # lists what got blocked
.\Set-EosKiosk.ps1 -ExtraApps 'C:\path\blocked.exe'
```

Eos opens in Shell or windowed: set the 3 Eos settings above again from inside the kiosk (they're in Eos, not Windows).

## Kiosk settings

As `mcsdrama`, admin PowerShell, in this folder:

```powershell
.\Set-EosKiosk.ps1 -Edit        # opens C:\MCS-Kiosk\kiosk.ini in Notepad
```

Save → applies within 2 s, no restart. Same values from the command line (also re-applies the kiosk):

```powershell
.\Set-EosKiosk.ps1 -Wallpaper 'D:\poster.jpg' -WallpaperStyle Fill
.\Set-EosKiosk.ps1 -OnEosExit Nothing -ExitMessage 'Eos closed. Win key > Eos to reopen.'
```

| Key | Values | Default |
|---|---|---|
| `OnEosExit` | `Relaunch`, `Nothing` (stay on wallpaper; Win key → Eos tile reopens), `SignOut`, `Restart`, `Shutdown` | `Relaunch` |
| `RelaunchDelaySeconds` | seconds | `3` |
| `ExitMessage` | pop-up text when Eos closes, `\n` = new line; action runs after OK | blank |
| `Wallpaper` | full path, `.jpg/.png/.bmp` (`-Wallpaper` copies it into `C:\MCS-Kiosk`) | blank |
| `WallpaperStyle` | `Fill`, `Fit`, `Stretch`, `Centre`, `Tile`, `Span` | `Fill` |
| `BackgroundColour` | `R G B` | `0 0 0` |
| `StartDelaySeconds` | wait after sign-in before opening Eos | `0` |

### Kiosk browser (Pi pages)

**Ctrl+Alt+F12** in the kiosk opens `MCSBrowser` (Edge engine, WebView2) as a normal window. (Not Ctrl+Alt+B: that's Eos Intensity Block.) It only opens `*.mcs.home.arpa`; everything else, downloads, right-click and dev tools are blocked. The toolbar has Home, Back, Fwd, Reload, Ontime, Docs and Close. Ctrl+Alt+F12 again brings it to the front. Logins are remembered.

| Key | Values | Default |
|---|---|---|
| `BrowserHotkey` | `Ctrl`/`Alt`/`Shift`/`Win` + letter, digit or F-key; `Off`. Not an Eos shortcut (Ctrl+Alt+letters, Alt+letters, F1–F9) | `Ctrl+Alt+F12` (change needs a sign-out) |
| `BrowserHome` | URL | `https://mcs.home.arpa` |
| `BrowserAllow` | hosts, comma-separated, `*` wildcard | `mcs.home.arpa,*.mcs.home.arpa` |
| `BrowserButtons` | `Name\|URL;Name\|URL` | Ontime, Docs |
| `BrowserScreen` | `0` window; `1`,`2`,`3`… full-screen, counted left→right in Display settings | `0` |
| `BrowserPrivate` | `true` forget on close; `false` remember logins | `false` |

Full-screen on one screen: Settings → System → Display, note the order left to right, set `BrowserScreen`.
tiny11 / no Edge: copy the `WebView2Runtime` folder from `MCSBrowser-tiny11.zip` into `browser\` before running the script; it is signature-checked, then copied to `C:\MCS-Kiosk`. The script grants `ALL APPLICATION PACKAGES` and `ALL RESTRICTED APPLICATION PACKAGES` read/run on `C:\MCS-Kiosk` (without it: error 0x80080005). The exe prefers an installed WebView2 runtime and falls back to the bundled one.
WebView2 runtime updated (Windows Update while online) → rerun `.\Set-EosKiosk.ps1`: its program paths change.

Needs a re-run (not kiosk.ini): taskbar `-ShowTaskbar` (rerun without it to hide); allowed programs `-ExtraApps`.
Watchdog log (kiosk account): `C:\Users\<kiosk>\AppData\Local\Temp\EosWatchdog.log`.

## Maintenance

| Task | How |
|---|---|
| Get to Windows | Ctrl+Alt+Del → Sign out → Other user → `mcsdrama` |
| Eos update | As `mcsdrama`. Install, then rerun `.\Set-EosKiosk.ps1` (new exes must be re-listed). Restart |
| Windows update | As `mcsdrama`, per 7.1 step 3–4 |
| Kiosk off | `.\Set-EosKiosk.ps1 -Remove`, restart |
| Current config | `.\Set-EosKiosk.ps1 -Status` |
| Kiosk errors | Event Viewer → Applications and Services Logs → Microsoft → Windows → AssignedAccess, AssignedAccessManager, AppLocker → EXE and DLL |

## Limits

- Ctrl+Alt+Del still offers Sign out / Switch user / Power: anyone can reach the sign-in screen; only `mcsdrama` (password) gets Windows.
- Anyone can power off from the sign-in screen.
- If the ETC launcher stays running after Eos closes, the watchdog waits for it to close before relaunching.
- Kiosk needs UAC on. Sign-in from console only (no RDP).

## Sources

- [Assigned Access overview (editions incl. Pro)](https://learn.microsoft.com/en-us/windows/configuration/assigned-access/)
- [Assigned Access XML: AutoLaunch, AutoLogonAccount](https://learn.microsoft.com/windows/configuration/assigned-access/configuration-file)
- [Restricted user experience quickstart (remove snippet)](https://learn.microsoft.com/en-us/windows/configuration/assigned-access/quickstart-restricted-user-experience)
- [Shell Launcher (Enterprise/Education/IoT only)](https://learn.microsoft.com/windows/configuration/shell-launcher)
- [ETCnomad with Eos (launcher, dongle)](https://www.etcconnect.com/webdocs/Controls/ETCnomadSetupGuide/Content/UsingETCnomadWithEos.htm)
- [ECU Settings → General](https://etcconnect.com/webdocs/controls/eosfamilyonlinehelp/en-us/content/31_Eos_Configuration_Utility/Settings_General.htm)
- [ETC forum: dedicated Nomad PC (ETC: not officially supported)](https://community.etcconnect.com/control_consoles/eos-family-consoles/f/eos-family/39487/creating-a-dedicated-nomad-pc)
