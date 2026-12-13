<#
.SYNOPSIS
  Locks MCS-NOMAD into an Eos-only kiosk (Windows 11 Pro, Assigned Access "restricted user experience").
  Run in an ADMIN PowerShell, signed in as MCS-LX, after Eos is installed and set up (7.1 steps 1-20).

.DESCRIPTION
  - Kiosk account: "MCS Show" (local standard user, created and auto-signed-in by Windows)
  - Only Eos (every .exe under C:\Program Files\ETC) and the watchdog may run for that account
  - No taskbar, no Start, no Explorer, no Settings, no Task Manager, no PowerShell for that account
  - EosWatchdog.exe starts Eos at sign-in and restarts it within ~5 s if it closes
  - MCS-LX (admin) is not affected: Ctrl+Alt+Del > Sign out > Other user > MCS-LX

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
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;

static class EosWatchdog
{
    static bool Running(string name, int session)
    {
        return Process.GetProcessesByName(name).Any(p => { try { return p.SessionId == session; } catch { return false; } });
    }

    static void Main()
    {
        bool fresh;
        var mutex = new Mutex(true, "Local\\MCSEosWatchdog", out fresh);
        if (!fresh) return;
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string[] cfg = File.ReadAllLines(Path.Combine(dir, "watchdog.txt"));
        string exe = cfg[0].Trim();
        string args = cfg.Length > 1 ? cfg[1].Trim() : "";
        string watch = cfg.Length > 2 && cfg[2].Trim() != "" ? cfg[2].Trim() : "Eos";
        string launcherName = Path.GetFileNameWithoutExtension(exe);
        int session = Process.GetCurrentProcess().SessionId;
        while (true)
        {
            if (Running(watch, session) || Running(launcherName, session)) { Thread.Sleep(5000); continue; }
            try
            {
                var psi = new ProcessStartInfo(exe, args);
                psi.UseShellExecute = false;
                psi.WorkingDirectory = Path.GetDirectoryName(exe);
                Process.Start(psi);
            }
            catch (Exception e)
            {
                try { File.AppendAllText(Path.Combine(Path.GetTempPath(), "EosWatchdog.log"), DateTime.Now + "  " + e.Message + Environment.NewLine); } catch { }
            }
            Thread.Sleep(30000);   // give Eos time to come up before checking again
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
Ok $exe

# Kiosk account may read/run C:\MCS-Kiosk, not change it
& icacls $KioskDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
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
foreach ($p in @($eosExes) + @((Resolve-Path $Launcher).Path) + $ExtraApps) {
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
      <Taskbar ShowTaskbar="false" />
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
Write-Host 'Get out: Ctrl+Alt+Del > Sign out > Other user > MCS-LX.'
Write-Host 'Something Eos needs got blocked? As MCS-LX: .\Set-EosKiosk.ps1 -Status, then rerun with -ExtraApps ''<path>''.'
