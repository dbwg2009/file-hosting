<#
.SYNOPSIS
  Locks MCS-NOMAD into an Eos-only kiosk (Windows 11 Pro, Assigned Access "restricted user experience").
  Run in an ADMIN PowerShell, signed in as mcsdrama, after Eos is installed and set up (7.1 steps 1-20).

.DESCRIPTION
  - Kiosk account: "MCS Show" (local standard user, created and auto-signed-in by Windows)
  - Only Eos (every .exe under C:\Program Files\ETC) and the watchdog may run for that account
  - No taskbar, no Start, no Explorer, no Settings, no Task Manager, no PowerShell for that account
  - EosWatchdog.exe starts Eos at sign-in and restarts it within ~5 s if it closes
  - mcsdrama (admin) is not affected: Ctrl+Alt+Del > Sign out > Other user > mcsdrama

  -Edit     opens C:\MCS-Kiosk\kiosk.ini in Notepad (wallpaper, what happens when Eos closes, ...)
            Saved changes apply within 2 s while the kiosk is running; no re-run needed
  -ShowTaskbar   rerun with this to show the (locked-down) taskbar; rerun without it to hide it
  -OnEosExit Relaunch|Nothing|SignOut|Restart|Shutdown, -Wallpaper 'D:\pic.jpg', -WallpaperStyle Fill|Fit|...,
  -ExitMessage 'text', -RelaunchDelaySeconds 3, -StartDelaySeconds 0, -BackgroundColour '0 0 0'
            set the same kiosk.ini values from the command line
  -Remove   takes the kiosk off (Windows then needs a restart)
  -Status   shows what is applied
  -ExtraApps 'C:\path\x.exe'   also allow another program (e.g. one Eos opens that got blocked)
#>
[CmdletBinding(DefaultParameterSetName = 'Set')]
param(
    [Parameter(ParameterSetName = 'Set')][string]$EosRoot = 'C:\Program Files\ETC',
    [Parameter(ParameterSetName = 'Set')][string]$Launcher,
    [Parameter(ParameterSetName = 'Set')][string]$LauncherArgs,
    [Parameter(ParameterSetName = 'Set')][string]$WatchProcess = 'Eos',
    [Parameter(ParameterSetName = 'Set')][string[]]$ExtraApps = @(),
    [Parameter(ParameterSetName = 'Set')][string]$KioskName = 'MCS Show',
    [Parameter(ParameterSetName = 'Set')][string]$ShowsRoot = 'C:\MCS-Shows',
    [Parameter(ParameterSetName = 'Set')][switch]$ShowTaskbar,
    # kiosk.ini settings (also editable by hand: .\Set-EosKiosk.ps1 -Edit)
    [Parameter(ParameterSetName = 'Set')][ValidateSet('Relaunch', 'Nothing', 'SignOut', 'Restart', 'Shutdown')][string]$OnEosExit,
    [Parameter(ParameterSetName = 'Set')][int]$RelaunchDelaySeconds = -1,
    [Parameter(ParameterSetName = 'Set')][string]$ExitMessage,
    [Parameter(ParameterSetName = 'Set')][string]$Wallpaper,
    [Parameter(ParameterSetName = 'Set')][ValidateSet('Fill', 'Fit', 'Stretch', 'Centre', 'Tile', 'Span')][string]$WallpaperStyle,
    [Parameter(ParameterSetName = 'Set')][string]$BackgroundColour,
    [Parameter(ParameterSetName = 'Set')][int]$StartDelaySeconds = -1,
    [Parameter(ParameterSetName = 'Edit')][switch]$Edit,
    [Parameter(ParameterSetName = 'Remove')][switch]$Remove,
    [Parameter(ParameterSetName = 'Status')][switch]$Status,
    [string]$KioskDir = 'C:\MCS-Kiosk'
)

$ErrorActionPreference = 'Stop'
function Step($m) { Write-Host "`n== $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "   OK  $m" -ForegroundColor Green }
function Warn($m) { Write-Host "   !!  $m" -ForegroundColor Yellow }

$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this in an ADMIN PowerShell (right-click PowerShell > Run as administrator).'
}

# The Assigned Access WMI bridge only works as SYSTEM: run a one-shot SYSTEM task.
function Invoke-AsSystem([string]$mode) {
    $applier = Join-Path $KioskDir 'Apply-AssignedAccess.ps1'
    $log     = Join-Path $KioskDir 'apply.log'
    @'
param([string]$Mode, [string]$Dir)
$log = Join-Path $Dir 'apply.log'
try {
    $obj = Get-CimInstance -Namespace 'root\cimv2\mdm\dmmap' -ClassName 'MDM_AssignedAccess'
    if (-not $obj) { throw 'MDM_AssignedAccess not available (needs Windows 11 Pro/Enterprise/Education)' }
    if ($Mode -eq 'Set') {
        Add-Type -AssemblyName System.Web
        $xml = Get-Content (Join-Path $Dir 'AssignedAccess.xml') -Raw
        $obj.Configuration = [System.Web.HttpUtility]::HtmlEncode($xml)
        Set-CimInstance -CimInstance $obj
        'OK set' | Set-Content $log
    } elseif ($Mode -eq 'Remove') {
        $obj.Configuration = $null
        Set-CimInstance -CimInstance $obj
        'OK removed' | Set-Content $log
    } else {
        $c = $obj.Configuration
        if ([string]::IsNullOrWhiteSpace($c)) { 'OK none' | Set-Content $log }
        else { "OK applied`n" + [System.Net.WebUtility]::HtmlDecode($c) | Set-Content $log }
    }
} catch { "FAIL $($_.Exception.Message)" | Set-Content $log }
'@ | Set-Content -Path $applier -Encoding UTF8
    Remove-Item $log -ErrorAction SilentlyContinue

    $name   = 'MCS Kiosk - apply (one-shot)'
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
              -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$applier`" -Mode $mode -Dir `"$KioskDir`""
    $prin   = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $name -Action $action -Principal $prin -Force | Out-Null
    Start-ScheduledTask -TaskName $name
    $t0 = Get-Date
    do { Start-Sleep -Seconds 1 } until ((Test-Path $log) -or ((Get-Date) - $t0).TotalSeconds -gt 90)
    Start-Sleep -Seconds 1
    Unregister-ScheduledTask -TaskName $name -Confirm:$false
    if (-not (Test-Path $log)) { throw 'SYSTEM task produced no result (check Task Scheduler)' }
    $r = Get-Content $log -Raw
    if ($r -notmatch '^OK') {
        throw "Assigned Access refused it: $r`nDetail: Event Viewer > Applications and Services Logs > Microsoft > Windows > AssignedAccess / AssignedAccessManager"
    }
    return $r
}

if (-not (Test-Path $KioskDir)) { New-Item -ItemType Directory -Path $KioskDir | Out-Null }

# ---------------------------------------------------------------------------
$IniPath = Join-Path $KioskDir 'kiosk.ini'
$IniDefault = @'
; MCS-NOMAD kiosk settings. Edit as mcsdrama, save: applies within 2 seconds (no restart).
; Lines starting with ; are comments.

; What happens when Eos closes:
;   Relaunch  = open Eos again after RelaunchDelaySeconds (default)
;   Nothing   = stay on the wallpaper; Win key > Eos tile opens it again
;   SignOut   = back to the sign-in screen (auto sign-in only happens after a restart)
;   Restart   = restart the PC (comes back into Eos)
;   Shutdown  = power off
OnEosExit=Relaunch
RelaunchDelaySeconds=3

; Optional pop-up shown when Eos closes (before the action). \n = new line. Blank = none.
ExitMessage=

; Wallpaper behind Eos (seen when Eos is closed). Full path to a .jpg/.png/.bmp; blank = plain colour.
; Put the picture in C:\MCS-Kiosk so the kiosk account can read it.
Wallpaper=
; Fill | Fit | Stretch | Centre | Tile | Span
WallpaperStyle=Fill
; Plain background colour, R G B (0-255)
BackgroundColour=0 0 0

; Seconds to wait after sign-in before opening Eos (e.g. let the dongle/network come up)
StartDelaySeconds=0
'@
$IniBrowser = @'

; ---- Kiosk browser (MCSBrowser.exe): Pi pages only ----
; Key that opens it (or brings it forward). Ctrl/Alt/Shift/Win + letter, digit or F1-F24. Off = no browser.
; The hotkey is taken before Eos sees it: don't use an Eos shortcut (Ctrl+Alt+letters, Alt+letters, F1-F9 are Eos).
; Changing the hotkey needs a sign-out (or restart) of the kiosk account.
BrowserHotkey=Ctrl+Alt+F12
; First page, and the Home button
BrowserHome=https://mcs.home.arpa
; Hosts it may open, comma-separated, * = anything. Everything else is blocked.
BrowserAllow=mcs.home.arpa,*.mcs.home.arpa
; Extra toolbar buttons: Name|URL;Name|URL
BrowserButtons=Ontime|https://ontime.mcs.home.arpa;Docs|https://docs.mcs.home.arpa
; 0 = normal window (default); 1, 2, 3... = full-screen on that screen, counted left to right in Display settings
BrowserScreen=0
; false = remembers logins (normal profile); true = forgets everything when closed
BrowserPrivate=false
'@

function Set-IniValue([string]$key, [string]$value) {
    $lines = @(Get-Content $IniPath)
    $hit = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^\s*$([regex]::Escape($key))\s*=") { $lines[$i] = "$key=$value"; $hit = $true }
    }
    if (-not $hit) { $lines += "$key=$value" }
    $lines | Set-Content $IniPath -Encoding ASCII
    Ok "kiosk.ini: $key=$value"
}

if ($Edit) {
    if (-not (Test-Path $IniPath)) { throw "No $IniPath yet: run .\Set-EosKiosk.ps1 first." }
    Start-Process notepad.exe $IniPath
    return
}

if ($Status) {
    $r = Invoke-AsSystem 'Status'
    Write-Host $r
    $al = Get-WinEvent -LogName 'Microsoft-Windows-AppLocker/EXE and DLL' -MaxEvents 200 -ErrorAction SilentlyContinue |
          Where-Object Id -eq 8004 | Select-Object -First 15
    if ($al) {
        Step 'Recently BLOCKED for the kiosk account (add real Eos helpers with -ExtraApps)'
        $al | ForEach-Object { '{0:dd MMM HH:mm}  {1}' -f $_.TimeCreated, (($_.Message -split "`n")[0]) }
    }
    return
}

if ($Remove) {
    Step 'Removing kiosk'
    Invoke-AsSystem 'Remove' | Out-Null
    Ok 'Assigned Access removed. Restart Windows now. The "MCS Show" account is left in place (Remove-LocalUser to delete it).'
    return
}

# ---------------------------------------------------------------------------
Step 'Eos'
$wsh = New-Object -ComObject WScript.Shell
if (-not $Launcher) {
    $lnk = Get-ChildItem "$env:PUBLIC\Desktop", "$env:USERPROFILE\Desktop",
                        "$env:ProgramData\Microsoft\Windows\Start Menu\Programs" -Recurse -Filter '*.lnk' -ErrorAction SilentlyContinue |
           Where-Object { $_.BaseName -like '*Launch Eos*' } | Select-Object -First 1
    if ($lnk) {
        $sc = $wsh.CreateShortcut($lnk.FullName)
        $Launcher = $sc.TargetPath
        if (-not $PSBoundParameters.ContainsKey('LauncherArgs')) { $LauncherArgs = $sc.Arguments }
        Ok "launcher from shortcut '$($lnk.Name)'"
    }
}
if (-not $Launcher -or -not (Test-Path $Launcher)) {
    throw "Can't find the Eos launcher. Right-click 'Launch Eos Family' > Properties, copy Target, then: .\Set-EosKiosk.ps1 -Launcher '<Target>'"
}
if ((Resolve-Path $Launcher).Path -notlike "$EosRoot\*") { Warn "launcher is outside $EosRoot; it is added to the allowed list on its own" }
Ok "launcher: $Launcher $LauncherArgs"
$eosExes = @(Get-ChildItem $EosRoot -Recurse -Filter '*.exe' -ErrorAction SilentlyContinue | ForEach-Object FullName)
if (-not ($eosExes | Where-Object { [IO.Path]::GetFileNameWithoutExtension($_) -eq $WatchProcess })) {
    Warn "no $WatchProcess.exe under ${EosRoot}: the watchdog will watch the launcher only"
}
Ok "$($eosExes.Count) programs under $EosRoot will be allowed"

# ---------------------------------------------------------------------------
Step 'Watchdog'
$cs = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

// Runs as the kiosk account. Settings: kiosk.ini beside this exe, re-read every few seconds.
static class EosWatchdog
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool SystemParametersInfo(uint action, uint param, string vparam, uint winIni);
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool ExitWindowsEx(uint flags, uint reason);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBox(IntPtr h, string text, string caption, uint type);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr h, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool LookupPrivilegeValue(string sys, string name, out long luid);
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    struct TokPriv { public int Count; public long Luid; public int Attr; }
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [StructLayout(LayoutKind.Sequential)]
    struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }
    [DllImport("user32.dll")]
    static extern int GetMessage(out MSG msg, IntPtr hWnd, uint min, uint max);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokPriv newState, int len, IntPtr prev, IntPtr retLen);

    static string Dir = AppDomain.CurrentDomain.BaseDirectory;
    static string LogFile = Path.Combine(Path.GetTempPath(), "EosWatchdog.log");

    static void Log(string m) { try { File.AppendAllText(LogFile, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + m + Environment.NewLine); } catch { } }

    static Dictionary<string, string> ReadIni()
    {
        var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            foreach (var raw in File.ReadAllLines(Path.Combine(Dir, "kiosk.ini")))
            {
                var l = raw.Trim();
                if (l == "" || l.StartsWith(";") || l.StartsWith("#") || l.StartsWith("[")) continue;
                int i = l.IndexOf('=');
                if (i > 0) d[l.Substring(0, i).Trim()] = l.Substring(i + 1).Trim();
            }
        }
        catch (Exception e) { Log("kiosk.ini: " + e.Message); }
        return d;
    }
    static string S(Dictionary<string, string> d, string k, string def) { string v; return d.TryGetValue(k, out v) && v != "" ? v : def; }
    static int N(Dictionary<string, string> d, string k, int def) { int v; return int.TryParse(S(d, k, ""), out v) ? v : def; }

    static bool Running(string name, int session)
    {
        return Process.GetProcessesByName(name).Any(p => { try { return p.SessionId == session; } catch { return false; } });
    }

    static string appliedWallpaper = null;
    static void ApplyWallpaper(Dictionary<string, string> c)
    {
        string path = S(c, "Wallpaper", "");
        string style = S(c, "WallpaperStyle", "Fill");
        string colour = S(c, "BackgroundColour", "0 0 0");
        string key = path + "|" + style + "|" + colour;
        if (key == appliedWallpaper) return;
        appliedWallpaper = key;
        try
        {
            using (var k = Registry.CurrentUser.CreateSubKey(@"Control Panel\Colors")) k.SetValue("Background", colour);
            string ws = "10", tile = "0";
            switch (style.ToLowerInvariant())
            {
                case "fit": ws = "6"; break;
                case "stretch": ws = "2"; break;
                case "centre": case "center": ws = "0"; break;
                case "tile": ws = "0"; tile = "1"; break;
                case "span": ws = "22"; break;
            }
            using (var k = Registry.CurrentUser.CreateSubKey(@"Control Panel\Desktop")) { k.SetValue("WallpaperStyle", ws); k.SetValue("TileWallpaper", tile); }
            if (path != "" && !File.Exists(path)) { Log("wallpaper not found: " + path); path = ""; }
            SystemParametersInfo(0x14, 0, path, 3);   // SPI_SETDESKWALLPAPER, update ini + broadcast
            Log("wallpaper: " + (path == "" ? "(none, colour " + colour + ")" : path) + " " + style);
        }
        catch (Exception e) { Log("wallpaper: " + e.Message); }
    }

    static void ExitWindows(uint flags)
    {
        try
        {
            IntPtr tok;
            if (OpenProcessToken(Process.GetCurrentProcess().Handle, 0x28, out tok))
            {
                var tp = new TokPriv { Count = 1, Attr = 2 };
                LookupPrivilegeValue(null, "SeShutdownPrivilege", out tp.Luid);
                AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
            }
        }
        catch { }
        if (!ExitWindowsEx(flags, 0x80000000)) Log("ExitWindowsEx failed: " + Marshal.GetLastWin32Error());
    }

    static void Start(string exe, string args)
    {
        try
        {
            var psi = new ProcessStartInfo(exe, args);
            psi.UseShellExecute = false;
            psi.WorkingDirectory = Path.GetDirectoryName(exe);
            Process.Start(psi);
            Log("started " + exe);
        }
        catch (Exception e) { Log("start failed: " + e.Message); }
    }

    // Hotkey (kiosk.ini BrowserHotkey, e.g. Ctrl+Alt+F12; Ctrl+Alt+B is Eos Intensity Block) opens or brings forward the kiosk browser
    static void HotkeyThread(string spec)
    {
        uint mods = 0x4000, vk = 0;   // MOD_NOREPEAT
        foreach (var part in spec.Split(new[] { '+' }).Select(x => x.Trim().ToUpperInvariant()))
        {
            if (part == "CTRL" || part == "CONTROL") mods |= 2;
            else if (part == "ALT") mods |= 1;
            else if (part == "SHIFT") mods |= 4;
            else if (part == "WIN") mods |= 8;
            else if (part.Length == 1 && char.IsLetterOrDigit(part[0])) vk = part[0];
            else if (part.StartsWith("F") && part.Length <= 3) { int f; if (int.TryParse(part.Substring(1), out f) && f >= 1 && f <= 24) vk = (uint)(0x6F + f); }
        }
        if (vk == 0) { Log("BrowserHotkey not understood: " + spec); return; }
        if (!RegisterHotKey(IntPtr.Zero, 1, mods, vk)) { Log("hotkey " + spec + " not registered (in use?): " + Marshal.GetLastWin32Error()); return; }
        Log("hotkey " + spec + " opens the browser");
        string browser = Path.Combine(Dir, "MCSBrowser.exe");
        MSG m;
        while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0)
        {
            if (m.message == 0x0312 && File.Exists(browser)) Start(browser, "");   // WM_HOTKEY; a 2nd copy just brings the 1st forward
        }
    }

    static void Main()
    {
        bool fresh;
        var mutex = new Mutex(true, "Local\\MCSEosWatchdog", out fresh);
        string[] cfg = File.ReadAllLines(Path.Combine(Dir, "watchdog.txt"));
        string exe = cfg[0].Trim();
        string args = cfg.Length > 1 ? cfg[1].Trim() : "";
        string watch = cfg.Length > 2 && cfg[2].Trim() != "" ? cfg[2].Trim() : "Eos";
        string launcherName = Path.GetFileNameWithoutExtension(exe);
        int session = Process.GetCurrentProcess().SessionId;
        if (!fresh)
        {
            // Started again from the Start-menu tile: just open Eos if it isn't open
            if (!Running(watch, session) && !Running(launcherName, session)) Start(exe, args);
            return;
        }

        var c = ReadIni();
        ApplyWallpaper(c);
        string hk = S(c, "BrowserHotkey", "Ctrl+Alt+F12");
        if (hk.ToLowerInvariant() != "off" && File.Exists(Path.Combine(Dir, "MCSBrowser.exe")))
        {
            var t = new Thread(() => HotkeyThread(hk)); t.IsBackground = true; t.Start();
        }
        Thread.Sleep(N(c, "StartDelaySeconds", 0) * 1000);
        Start(exe, args);
        Thread.Sleep(30000);
        bool wasUp = true;

        while (true)
        {
            Thread.Sleep(2000);
            GC.KeepAlive(mutex);
            c = ReadIni();
            ApplyWallpaper(c);
            bool up = Running(watch, session) || Running(launcherName, session);
            if (up) { wasUp = true; continue; }
            if (!wasUp) continue;           // already handled this close
            wasUp = false;

            string action = S(c, "OnEosExit", "Relaunch").ToLowerInvariant();
            int delay = N(c, "RelaunchDelaySeconds", 3);
            string msg = S(c, "ExitMessage", "");
            Log("Eos closed; OnEosExit=" + action);
            if (msg != "") MessageBox(IntPtr.Zero, msg.Replace("\\n", "\n"), "MCS Hall", 0x40040);   // info, topmost

            switch (action)
            {
                case "signout":  ExitWindows(0x0 | 0x4); return;          // EWX_LOGOFF | FORCE
                case "restart":  ExitWindows(0x2 | 0x4); return;          // EWX_REBOOT | FORCE
                case "shutdown": ExitWindows(0x8 | 0x4); return;          // EWX_POWEROFF | FORCE
                case "nothing":  continue;                                // stay on the wallpaper; Start-menu Eos tile relaunches
                default:
                    Thread.Sleep(Math.Max(0, delay) * 1000);
                    Start(exe, args);
                    Thread.Sleep(30000);
                    wasUp = true;
                    break;
            }
        }
    }
}
'@
$csFile = Join-Path $KioskDir 'EosWatchdog.cs'
$exe    = Join-Path $KioskDir 'EosWatchdog.exe'
$cs | Set-Content $csFile -Encoding UTF8
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { throw "csc.exe not found at $csc (.NET Framework 4.8 is part of Windows 11)" }
Get-Process EosWatchdog -ErrorAction SilentlyContinue | Stop-Process -Force
$out = & $csc /nologo /target:winexe /optimize "/out:$exe" $csFile 2>&1
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $exe)) { throw "watchdog compile failed:`n$out" }
@($Launcher, $LauncherArgs, $WatchProcess) | Set-Content (Join-Path $KioskDir 'watchdog.txt') -Encoding ASCII

# Kiosk browser (WebView2 = Edge engine, built into Windows 11)
$bsrc = Join-Path $PSScriptRoot 'browser'
$browserExe = Join-Path $KioskDir 'MCSBrowser.exe'
$wvExes = @()
if (Test-Path "$bsrc\MCSBrowser.cs") {
    Get-Process MCSBrowser -ErrorAction SilentlyContinue | Stop-Process -Force
    Copy-Item "$bsrc\Microsoft.Web.WebView2.Core.dll", "$bsrc\Microsoft.Web.WebView2.WinForms.dll", "$bsrc\WebView2Loader.dll" $KioskDir -Force
    $bout = & $csc /nologo /target:winexe /optimize /platform:x64 "/out:$browserExe" `
            /r:System.Windows.Forms.dll /r:System.Drawing.dll `
            "/r:$KioskDir\Microsoft.Web.WebView2.Core.dll" "/r:$KioskDir\Microsoft.Web.WebView2.WinForms.dll" "$bsrc\MCSBrowser.cs" 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $browserExe)) { throw "browser compile failed:`n$bout" }
    Ok $browserExe
    # Engine: bundled Fixed Version runtime (browser\WebView2Runtime, needed on tiny11 / no Edge), else the installed one
    $rtSrc = Join-Path $bsrc 'WebView2Runtime'
    $rtDst = Join-Path $KioskDir 'WebView2Runtime'
    if (Test-Path "$rtSrc\msedgewebview2.exe") {
        if (-not (Test-Path "$rtSrc\msedge.dll")) { throw "WebView2Runtime is incomplete (no msedge.dll). Use the latest MCS-Add-Browser.zip." }
        $badSig = @(Get-ChildItem $rtSrc -Recurse -Include '*.exe', '*.dll' | Get-AuthenticodeSignature | Where-Object Status -ne 'Valid')
        if ($badSig.Count) { throw "WebView2Runtime: $($badSig.Count) file(s) without a valid signature, e.g. $($badSig[0].Path) ($($badSig[0].Status)). Not installed." }
        Ok 'WebView2Runtime: all signatures valid'
        if (Test-Path $rtDst) { Remove-Item $rtDst -Recurse -Force }
        Copy-Item $rtSrc $rtDst -Recurse -Force
        Get-ChildItem $rtDst -Recurse -File | Unblock-File
        $wvRoot = $rtDst
    } elseif (Test-Path "$rtDst\msedgewebview2.exe") {
        $wvRoot = $rtDst
    } else {
        $wvRoot = "${env:ProgramFiles(x86)}\Microsoft\EdgeWebView\Application"
    }
    $wvExes = @(Get-ChildItem $wvRoot -Recurse -Filter '*.exe' -ErrorAction SilentlyContinue | ForEach-Object FullName)
    if ($wvExes.Count) { Ok "WebView2 engine in ${wvRoot}: $($wvExes.Count) programs allowed" }
    else { Warn "no WebView2 engine (tiny11 has none): put the WebView2Runtime folder in browser\ beside this script and rerun" }
} else { Warn "no browser\MCSBrowser.cs beside this script: kiosk browser skipped" }
Ok $exe
if (-not (Test-Path $IniPath)) { ($IniDefault + $IniBrowser) | Set-Content $IniPath -Encoding ASCII; Ok "settings: $IniPath (defaults)" }
else {
    if (-not (Select-String -Path $IniPath -Pattern '^\s*BrowserHotkey\s*=' -Quiet)) { Add-Content $IniPath $IniBrowser -Encoding ASCII; Ok 'settings: browser section added' }
    Ok "settings: $IniPath (kept)"
}
if ($Wallpaper) {
    if (-not (Test-Path $Wallpaper)) { throw "Wallpaper not found: $Wallpaper" }
    $wpDest = Join-Path $KioskDir ('wallpaper' + [IO.Path]::GetExtension($Wallpaper))
    if ((Resolve-Path $Wallpaper).Path -ne $wpDest) { Copy-Item $Wallpaper $wpDest -Force }
    Set-IniValue 'Wallpaper' $wpDest
}
if ($OnEosExit)                   { Set-IniValue 'OnEosExit' $OnEosExit }
if ($RelaunchDelaySeconds -ge 0)  { Set-IniValue 'RelaunchDelaySeconds' $RelaunchDelaySeconds }
if ($PSBoundParameters.ContainsKey('ExitMessage')) { Set-IniValue 'ExitMessage' $ExitMessage }
if ($WallpaperStyle)              { Set-IniValue 'WallpaperStyle' $WallpaperStyle }
if ($BackgroundColour)            { Set-IniValue 'BackgroundColour' $BackgroundColour }
if ($StartDelaySeconds -ge 0)     { Set-IniValue 'StartDelaySeconds' $StartDelaySeconds }

# Kiosk account may read/run C:\MCS-Kiosk, not change it
# S-1-15-2-1 / S-1-15-2-2 = ALL (RESTRICTED) APPLICATION PACKAGES: the WebView2 engine's sandboxed processes need read/run
& icacls $KioskDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' '*S-1-15-2-1:(OI)(CI)RX' '*S-1-15-2-2:(OI)(CI)RX' | Out-Null
Ok "$KioskDir locked (Users read/run only)"

# Start-menu shortcut (needed for the Start pin)
$lnkPath = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Eos (kiosk).lnk"
$s = $wsh.CreateShortcut($lnkPath); $s.TargetPath = $exe; $s.WorkingDirectory = $KioskDir; $s.Save()

# ---------------------------------------------------------------------------
Step 'Show files, firewall'
foreach ($d in @($ShowsRoot, "$ShowsRoot\Eos")) { if (-not (Test-Path $d)) { New-Item -ItemType Directory $d | Out-Null } }
& icacls $ShowsRoot /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
Ok "$ShowsRoot writable by the kiosk account"
foreach ($e in $eosExes | Where-Object { [IO.Path]::GetFileNameWithoutExtension($_) -in @($WatchProcess, [IO.Path]::GetFileNameWithoutExtension($Launcher)) }) {
    $rn = "MCS Eos - $([IO.Path]::GetFileName($e))"
    Get-NetFirewallRule -DisplayName $rn -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -DisplayName $rn -Direction Inbound -Program $e -Action Allow -Profile Any | Out-Null
    Ok "firewall: $rn"
}

# ---------------------------------------------------------------------------
Step 'Assigned Access configuration'
$allowed = [System.Collections.Generic.List[string]]::new()
$browserApps = if (Test-Path $browserExe) { @($browserExe) + $wvExes } else { @() }
foreach ($p in @($eosExes) + @((Resolve-Path $Launcher).Path) + $browserApps + $ExtraApps) {
    if ($p -and -not $allowed.Contains($p)) { $allowed.Add($p) }
}
$esc  = [Security.SecurityElement]
$apps = ($allowed | ForEach-Object { "          <App DesktopAppPath=`"$($esc::Escape($_))`" />" }) -join "`r`n"
$guid = '{6E6F6D61-642D-4B69-6F73-6B2D4D435331}'
$xml = @"
<?xml version="1.0" encoding="utf-8"?>
<AssignedAccessConfiguration xmlns="http://schemas.microsoft.com/AssignedAccess/2017/config" xmlns:rs5="http://schemas.microsoft.com/AssignedAccess/201810/config" xmlns:v3="http://schemas.microsoft.com/AssignedAccess/2020/config" xmlns:v5="http://schemas.microsoft.com/AssignedAccess/2022/config">
  <Profiles>
    <Profile Id="$guid">
      <AllAppsList>
        <AllowedApps>
          <App DesktopAppPath="$($esc::Escape($exe))" rs5:AutoLaunch="true" />
$apps
        </AllowedApps>
      </AllAppsList>
      <v5:StartPins><![CDATA[{"pinnedList":[{"desktopAppLink":"%ALLUSERSPROFILE%\\Microsoft\\Windows\\Start Menu\\Programs\\Eos (kiosk).lnk"}]}]]></v5:StartPins>
      <Taskbar ShowTaskbar="$(if ($ShowTaskbar) { 'true' } else { 'false' })" />
    </Profile>
  </Profiles>
  <Configs>
    <Config>
      <AutoLogonAccount rs5:DisplayName="$($esc::Escape($KioskName))" />
      <DefaultProfile Id="$guid" />
    </Config>
  </Configs>
</AssignedAccessConfiguration>
"@
$xmlPath = Join-Path $KioskDir 'AssignedAccess.xml'
$xml | Set-Content $xmlPath -Encoding UTF8
$null = [xml]$xml   # well-formed check
Ok "$xmlPath ($($allowed.Count + 1) programs)"
Invoke-AsSystem 'Set' | Out-Null
Ok 'applied'

# Kiosk needs UAC on
if ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System').EnableLUA -ne 1) {
    Warn 'UAC is off: Assigned Access needs it on. Turn it on and restart.'
}

Write-Host "`nDone. Restart: Windows signs in as '$KioskName' and opens Eos." -ForegroundColor Green
Write-Host 'Get out: Ctrl+Alt+Del > Sign out > Other user > mcsdrama.'
Write-Host 'Change wallpaper / what happens when Eos closes / browser: .\Set-EosKiosk.ps1 -Edit'
Write-Host 'Kiosk browser (Pi pages): Ctrl+Alt+F12'
Write-Host 'Something Eos needs got blocked? As mcsdrama: .\Set-EosKiosk.ps1 -Status, then rerun with -ExtraApps ''<path>''.'
