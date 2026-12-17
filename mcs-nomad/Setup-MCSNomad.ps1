<#
.SYNOPSIS
  MCS-NOMAD full set-up (install manual MCS-INS-001: 7.1, 7.4, 7.5, A.2, A.3).
  Start it with RUN-ME.cmd (asks for admin). Signed in as mcsdrama.

.DESCRIPTION
  Menu of 6 phases, run in order. Every phase is safe to run again.
  Pauses where a person has to do something (drivers, activation, Eos install, Eos settings).
  Log: C:\MCS-Setup\logs.   Progress: C:\MCS-Setup\state.json.
#>
[CmdletBinding()]
param([string]$Run)   # e.g. -Run 3  or  -Run A  (skips the menu)

$ErrorActionPreference = 'Stop'
$Root     = $PSScriptRoot
$SetupDir = 'C:\MCS-Setup'
$State    = "$SetupDir\state.json"

# ---- values from the install manual ---------------------------------------------------------
$PcName     = 'MCS-NOMAD'
$AdminUser  = 'mcsdrama'
$LxIP       = '10.101.100.101'      # onboard Realtek LAN, DESK-SW P2
$CtrlIP     = '10.102.100.101'      # Intel AC 3168 Wi-Fi
$PiIP       = '10.102.10.30'        # mcs-ctrl-pi: DNS, time, root CA
$Ssid       = 'MCSHall-Show'
$CertHost   = 'certs.mcs.home.arpa'
$EosRoot    = 'C:\Program Files\ETC'
$ShowsRoot  = 'C:\MCS-Shows'
# ---------------------------------------------------------------------------------------------

function Step($m)  { Write-Host "`n== $m" -ForegroundColor Cyan }
function Ok($m)    { Write-Host "   OK    $m" -ForegroundColor Green }
function Warn($m)  { Write-Host "   !!    $m" -ForegroundColor Yellow; $script:Warnings++ }
function Todo($m)  { Write-Host "   TODO  $m" -ForegroundColor Magenta }
function Ask($q)   { (Read-Host "   ?     $q") }
function Yes($q)   { (Ask "$q (y/n)") -match '^y' }
function Pause-For($what, [string[]]$lines) {
    Write-Host "`n   >>> DO THIS NOW: $what" -ForegroundColor Magenta
    foreach ($l in $lines) { Write-Host "       - $l" -ForegroundColor Magenta }
    do { $a = Ask 'Type done when finished, or skip' } until ($a -match '^(done|skip)$')
    return ($a -eq 'done')
}

function Get-State {
    if (Test-Path $State) { $o = Get-Content $State -Raw | ConvertFrom-Json; $h = @{}; $o.PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }; return $h }
    return @{}
}
function Set-Done([int]$n) {
    $s = Get-State; $s["$n"] = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    $s | ConvertTo-Json | Set-Content $State
}

# =============================================================================================
function Phase1 {   # Pre-flight
    Step '1. Pre-flight'
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [int]$cv.CurrentBuildNumber
    if ($cv.EditionID -in @('Professional', 'Enterprise', 'Education', 'IoTEnterprise', 'IoTEnterpriseS', 'EnterpriseS')) { Ok "edition $($cv.EditionID)" }
    else { Warn "edition $($cv.EditionID): kiosk needs Pro or better" }
    if ($build -ge 22621) { Ok "Windows 11 build $build ($($cv.DisplayVersion))" } else { Warn "build ${build}: needs Windows 11 22H2 or later for the kiosk" }
    if ($env:USERNAME -eq $AdminUser) { Ok "signed in as $AdminUser" } else { Warn "signed in as $env:USERNAME, manual says $AdminUser (local admin)" }
    $lic = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL AND Name LIKE 'Windows%'" | Select-Object -First 1
    if ($lic.LicenseStatus -eq 1) { Ok 'Windows activated' } else { Warn 'Windows NOT activated: do it in phase 2, online, before the show network' }
    if ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System').EnableLUA -eq 1) { Ok 'UAC on' } else { Warn 'UAC off: kiosk needs it on' }
    foreach ($f in 'mcs-backup\nomad\Setup-MCSBackup.ps1', 'mcs-backup\nomad\tools\restic.exe', 'nomad-kiosk\Set-EosKiosk.ps1') {
        if (Test-Path (Join-Path $Root $f)) { Ok "found $f" } else { Warn "missing $f (unzip the whole folder)" }
    }
    $csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    if (Test-Path $csc) { Ok '.NET Framework compiler present (kiosk watchdog)' } else { Warn "no $csc" }
    $eos = Get-ChildItem $EosRoot -Recurse -Filter 'Eos.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($eos) { Ok "Eos installed: $($eos.FullName) $($eos.VersionInfo.ProductVersion)" } else { Todo 'Eos not installed yet (phase 3)' }
    $ad = Get-NetAdapter -Physical -ErrorAction SilentlyContinue
    $ad | ForEach-Object { Write-Host ("         adapter  {0,-12} {1,-45} {2}" -f $_.Name, $_.InterfaceDescription, $_.Status) }
    Set-Done 1
}

# =============================================================================================
function Phase2 {   # Bench: online
    Step '2. Bench set-up (this phase needs internet)'

    if ($env:COMPUTERNAME -ne $PcName) {
        Rename-Computer -NewName $PcName -Force
        Ok "PC renamed to $PcName (takes effect after restart)"; $script:NeedRestart = $true
    } else { Ok "PC name $PcName" }

    $lic = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL AND Name LIKE 'Windows%'" | Select-Object -First 1
    Pause-For 'drivers, updates, activation (online)' @(
        'AMD chipset driver (amd.com)',
        'NVIDIA Studio driver (nvidia.com)',
        'Intel AC 3168 Wi-Fi and Realtek LAN drivers (MSI B550M PRO-VDH WIFI support page)',
        'Settings > Windows Update: install everything, restart, repeat until clean',
        $(if ($lic.LicenseStatus -eq 1) { 'Windows is already activated' } else { 'Settings > System > Activation: activate NOW (never via the show network)' }),
        'BIOS (Del): A-XMP on; Restore after AC Power Loss = Power On; ErP Disabled; NVMe first'
    ) | Out-Null

    # 7.1.5 Updates off (= gpedit Configure Automatic Updates: Disabled)
    $au = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    New-Item $au -Force | Out-Null
    Set-ItemProperty $au -Name NoAutoUpdate -Value 1 -Type DWord
    Ok 'automatic updates disabled (policy)'

    # 7.1.6 Power
    $hp = '8c5e7fda-e8bf-4a96-9a85-cf48e3263fdc'
    if (-not ((powercfg /list) -match $hp)) { $null = powercfg -duplicatescheme $hp }
    $plan = ((powercfg /list) | Select-String 'High performance|Hohe Leistung' | Select-Object -First 1)
    $guid = if ($plan -and ($plan.Line -match '([0-9a-f-]{36})')) { $Matches[1] } else { $hp }
    powercfg /setactive $guid
    powercfg /change standby-timeout-ac 0
    powercfg /change hibernate-timeout-ac 0
    powercfg /change monitor-timeout-ac 0
    powercfg /hibernate off
    powercfg /setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0   # USB selective suspend off
    powercfg /setacvalueindex SCHEME_CURRENT 501a4d13-42af-4429-9fd1-a8218c268e20 ee12f906-d277-404b-b6da-e5fa1a576df5 0   # PCIe link state PM off
    powercfg /setactive SCHEME_CURRENT
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -Value 0 -Type DWord
    Ok 'High performance; sleep, hibernate, display-off never; Fast Startup off; USB suspend off; PCIe PM off'

    # 7.1.7 Device Manager: "Allow the computer to turn off this device" off, adapters + USB root hubs
    $ids = @(Get-NetAdapter -Physical | ForEach-Object PnPDeviceID) +
           @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'Root Hub' } | ForEach-Object InstanceId)
    $n = 0
    Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceEnable -ErrorAction SilentlyContinue | ForEach-Object {
        $inst = $_
        if ($ids | Where-Object { $_ -and $inst.InstanceName.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }) {
            if ($inst.Enable) { Set-CimInstance -InputObject $inst -Property @{ Enable = $false }; $n++ }
        }
    }
    Ok "device power-off unticked on $n device(s) (adapters, USB root hubs)"

    # 7.1.8 Startup: OneDrive out, for this user and any new user (kiosk)
    $od = Get-Process OneDrive -ErrorAction SilentlyContinue; if ($od) { $od | Stop-Process -Force }
    $odp = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive'; New-Item $odp -Force | Out-Null
    Set-ItemProperty $odp -Name DisableFileSyncNGSC -Value 1 -Type DWord
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        winget uninstall --id Microsoft.OneDrive -e --silent --accept-source-agreements | Out-Null
    }
    reg load 'HKU\MCSDefault' 'C:\Users\Default\NTUSER.DAT' | Out-Null
    reg delete 'HKU\MCSDefault\Software\Microsoft\Windows\CurrentVersion\Run' /v OneDriveSetup /f | Out-Null
    [gc]::Collect(); Start-Sleep 1
    reg unload 'HKU\MCSDefault' | Out-Null
    Ok 'OneDrive removed / blocked'
    Todo 'Do Not Disturb on (Settings > System > Notifications) and Task Manager > Startup apps: disable the rest'

    Set-Done 2
}

# =============================================================================================
function Find-Adapter([string]$name, [scriptblock]$match) {
    $a = Get-NetAdapter -Physical -Name $name -ErrorAction SilentlyContinue
    if ($a) { return $a }
    $c = @(Get-NetAdapter -Physical | Where-Object $match)
    if ($c.Count -eq 1) { Rename-NetAdapter -Name $c[0].Name -NewName $name; return (Get-NetAdapter -Name $name) }
    Write-Host "   Which adapter is $name?"
    $all = @(Get-NetAdapter -Physical); for ($i = 0; $i -lt $all.Count; $i++) { Write-Host "     $i  $($all[$i].Name)  $($all[$i].InterfaceDescription)" }
    $pick = Ask 'number'
    Rename-NetAdapter -Name $all[[int]$pick].Name -NewName $name
    return (Get-NetAdapter -Name $name)
}
function Set-StaticIP([string]$alias, [string]$ip, [string]$dns) {
    Set-NetIPInterface -InterfaceAlias $alias -AddressFamily IPv4 -Dhcp Disabled
    Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object IPAddress -ne $ip |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetRoute -InterfaceAlias $alias -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false
    if (-not (Get-NetIPAddress -InterfaceAlias $alias -IPAddress $ip -ErrorAction SilentlyContinue)) {
        New-NetIPAddress -InterfaceAlias $alias -IPAddress $ip -PrefixLength 16 | Out-Null
    }
    if ($dns) { Set-DnsClientServerAddress -InterfaceAlias $alias -ServerAddresses $dns }
    else      { Set-DnsClientServerAddress -InterfaceAlias $alias -ResetServerAddresses }
    Ok "$alias = $ip/16, no gateway, DNS $(if ($dns) { $dns } else { 'blank' })"
}

function Phase5 {   # Show network
    Step '5. Show network (PC on the show network; this drops internet)'
    if (-not (Yes 'Phases 2-4 done and ready to go offline?')) { return }

    $lx   = Find-Adapter 'LX'      { $_.InterfaceDescription -match 'Realtek' -and $_.InterfaceDescription -notmatch 'Wireless|Wi-Fi|802\.11' }
    $ctrl = Find-Adapter 'CONTROL' { $_.InterfaceDescription -match 'Wireless|Wi-Fi|802\.11|AC 3168' }
    Ok "LX = $($lx.InterfaceDescription)"
    Ok "CONTROL = $($ctrl.InterfaceDescription)"
    Set-StaticIP 'LX'      $LxIP   $null
    Set-StaticIP 'CONTROL' $CtrlIP $PiIP

    # Wi-Fi profile
    $have = (netsh wlan show profiles) -match [regex]::Escape(": $Ssid")
    if (-not $have -or (Yes "Re-enter the $Ssid passphrase?")) {
        $sec = Read-Host "   ?     $Ssid passphrase (envelope)" -AsSecureString
        $pw  = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
        $x   = [Security.SecurityElement]
        $tmp = Join-Path $env:TEMP 'mcs-wlan.xml'
        @"
<?xml version="1.0"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
  <name>$($x::Escape($Ssid))</name>
  <SSIDConfig><SSID><name>$($x::Escape($Ssid))</name></SSID></SSIDConfig>
  <connectionType>ESS</connectionType>
  <connectionMode>auto</connectionMode>
  <MSM><security>
    <authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption>
    <sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>$($x::Escape($pw))</keyMaterial></sharedKey>
  </security></MSM>
</WLANProfile>
"@ | Set-Content $tmp -Encoding UTF8
        $r = netsh wlan add profile filename="$tmp" interface="CONTROL" user=all
        Remove-Item $tmp -Force; $pw = $null
        Ok "Wi-Fi profile $Ssid (auto-connect): $($r -join ' ')"
    }
    $null = netsh wlan connect name="$Ssid" interface="CONTROL"
    $others = @((netsh wlan show profiles) | Select-String 'All User Profile\s*:\s*(.+)$' | ForEach-Object { $_.Matches[0].Groups[1].Value.Trim() } | Where-Object { $_ -ne $Ssid })
    if ($others.Count -and (Yes "Forget other Wi-Fi networks ($($others -join ', '))?")) {
        foreach ($o in $others) { $null = netsh wlan delete profile name="$o" }
        Ok 'other Wi-Fi networks forgotten'
    }

    # A.2 network profile Private (incl. 'Unidentified network', which a no-gateway LAN shows as)
    $un = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\CurrentVersion\NetworkList\Signatures\010103000F0000F0010000000F0000F0C967A3643C3AD745950DA7859209176EF5B87C875FA20DF21951640E807D7C24'
    New-Item $un -Force | Out-Null
    Set-ItemProperty $un -Name Category -Value 1 -Type DWord
    Set-ItemProperty $un -Name CategoryReadOnly -Value 0 -Type DWord
    Start-Sleep 5
    foreach ($a in 'LX', 'CONTROL') {
        try { Set-NetConnectionProfile -InterfaceAlias $a -NetworkCategory Private; Ok "$a Private" }
        catch { Todo "$a not connected yet: rerun phase 5 when it is (or it goes Private via the unidentified-network policy)" }
    }

    # A.3 time
    Set-Service w32time -StartupType Automatic; Start-Service w32time -ErrorAction SilentlyContinue
    $null = w32tm /config /manualpeerlist:$PiIP /syncfromflags:manual /reliable:no /update
    $null = w32tm /resync /nowait
    Ok "time source $PiIP"

    # 7.1.13 root CA
    $crt = Join-Path $env:TEMP 'mcs-root.crt'; Remove-Item $crt -ErrorAction SilentlyContinue
    curl.exe -s -f -m 10 -o $crt "http://$CertHost/root.crt" | Out-Null
    if (-not (Test-Path $crt)) { curl.exe -s -f -m 10 -o $crt -H "Host: $CertHost" "http://$PiIP/root.crt" | Out-Null }
    if (Test-Path $crt) {
        $c = Import-Certificate -FilePath $crt -CertStoreLocation Cert:\LocalMachine\Root
        Ok "root CA trusted: $($c.Subject)"
    } else { Warn "couldn't fetch http://$CertHost/root.crt (Pi up? Wi-Fi joined?). Rerun phase 5 later" }

    $p = Test-Connection $PiIP -Count 2 -Quiet
    if ($p) { Ok "Pi $PiIP answers" } else { Warn "Pi $PiIP not answering" }
    Set-Done 5
}

# =============================================================================================
function Phase3 {   # Eos
    Step '3. Eos'
    foreach ($d in $ShowsRoot, "$ShowsRoot\Eos", "$ShowsRoot\QLab", "$ShowsRoot\WING") { if (-not (Test-Path $d)) { New-Item -ItemType Directory $d | Out-Null } }
    while (-not (Get-ChildItem $EosRoot -Recurse -Filter 'Eos.exe' -ErrorAction SilentlyContinue)) {
        if (-not (Pause-For 'install Eos' @('Eos Family v3.3.x installer (etcconnect.com), run as mcsdrama', 'Accept the defaults (C:\Program Files\ETC)'))) { Todo 'Eos skipped'; return }
    }
    $eos = Get-ChildItem $EosRoot -Recurse -Filter 'Eos.exe' | Select-Object -First 1
    Ok "Eos: $($eos.FullName) $($eos.VersionInfo.ProductVersion)"
    $rn = 'MCS Eos - Eos.exe'
    Get-NetFirewallRule -DisplayName $rn -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -DisplayName $rn -Direction Inbound -Program $eos.FullName -Action Allow -Profile Any | Out-Null
    Ok 'firewall: Eos inbound allowed'

    Pause-For 'Eos set-up (manual 6.4, 7.1 steps 14-19)' @(
        'ETCnomad key in the PROG-WING dongle port; PROG-WING USB direct to PC + its 12 V PSU',
        'Launch Eos Family once; accept any firewall prompt',
        'Shell > Settings > General: Open in "Shell" OFF; Fullscreen ETCnomad ON; Show/Media/Model Archive Path = C:\MCS-Shows\Eos',
        'Shell > Settings > Network: LX = sACN on, UDP Strings & OSC off, Mobile Apps off',
        'CONTROL = sACN off; UDP Strings & OSC on; OSC TCP 3032; Third Party OSC 3037; Mobile Apps on; Art-Net off both; Interface Delay on',
        'Patch > Protocols: sACN on, Art-Net off, priority 100',
        'Setup > System > Show Control > OSC: RX on port 8000; TX on port 53000 to 10.102.30.11',
        'Windows display settings: arrange to match desk, TS-01 main, scale 100%',
        'Control Panel > Tablet PC Settings > Setup > Touch input: tap each screen',
        'Eos: Monitor Arrangement, Configure Touch screens',
        'Load show + magic sheets (MAIN, MOVERS, FX, CUES, Mrs Pearce) into C:\MCS-Shows\Eos; save once'
    ) | Out-Null
    Set-Done 3
}

# =============================================================================================
function Phase4 {   # Backups
    Step '4. Backups (manual 7.4)'
    $nomad = Join-Path $Root 'mcs-backup\nomad'
    & (Join-Path $nomad 'Setup-MCSBackup.ps1')
    if (Yes 'Enrol the MCS-BACKUP USB stick now? (plug it in first)') {
        Get-Volume | Where-Object { $_.DriveType -eq 'Removable' -and $_.DriveLetter } |
            ForEach-Object { Write-Host "     $($_.DriveLetter):  '$($_.FileSystemLabel)'  $([math]::Round($_.Size / 1GB, 1)) GB  $($_.FileSystem)" }
        $l = Ask 'drive letter'
        if ($l -match '^[A-Za-z]$') { & 'C:\MCS-Backup\scripts\Enrol-MCSBackupStick.ps1' -DriveLetter $l; Todo 'take the stick out' }
    } else { Todo 'enrol later: C:\MCS-Backup\scripts\Enrol-MCSBackupStick.ps1 -DriveLetter E' }
    & 'C:\MCS-Backup\scripts\Test-MCSBackup.ps1'
    Todo 'Pi side: mcs-backup/INSTALL.md Part 2 (on the Pi). Pi lines above FAIL until then'
    Set-Done 4
}

# =============================================================================================
function Phase6 {   # Kiosk
    Step '6. Kiosk (manual 7.5). LAST.'
    Write-Host '   After the next restart this PC signs in as "MCS Show" and runs only Eos.'
    Write-Host "   Way out: Ctrl+Alt+Del > Sign out > Other user > $AdminUser."
    if (-not (Yes 'Lock it down now?')) { return }
    & (Join-Path $Root 'nomad-kiosk\Set-EosKiosk.ps1')
    $script:NeedRestart = $true
    Set-Done 6
}

# =============================================================================================
New-Item -ItemType Directory "$SetupDir\logs" -Force | Out-Null
Start-Transcript -Path ("$SetupDir\logs\setup-{0:yyyyMMdd-HHmmss}.txt" -f (Get-Date)) | Out-Null
$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Not admin. Start with RUN-ME.cmd.' }
Get-ChildItem $Root -Recurse -File | Unblock-File
$script:NeedRestart = $false
$script:Warnings = 0

$names = @{ 1 = 'Pre-flight checks'; 2 = 'Bench (online): name, drivers/updates/activation, updates off, power, OneDrive';
            3 = 'Eos: install, firewall, settings'; 4 = 'Backups: folders, shares, mcsbackup account, USB task, stick';
            5 = 'Show network (goes offline): LX/CONTROL IPs, Wi-Fi, Private, time, root CA'; 6 = 'Kiosk (last)' }

function Invoke-Phase([int]$n) {
    try { & "Phase$n" } catch { Write-Host "`n   FAILED phase $n : $($_.Exception.Message)" -ForegroundColor Red; Write-Host "   Fix it and run phase $n again." -ForegroundColor Red; return $false }
    return $true
}

$choice = $Run
while ($true) {
    if (-not $choice) {
        $s = Get-State
        Write-Host "`n================ MCS-NOMAD set-up ================" -ForegroundColor White
        foreach ($i in 1..6) { $d = if ($s["$i"]) { "done $($s["$i"])" } else { '' }; Write-Host ("  {0}  {1,-72} {2}" -f $i, $names[$i], $d) }
        Write-Host '  A  Run every phase not yet done, in order'
        Write-Host '  Q  Quit'
        $choice = Read-Host 'Choose'
    }
    if ($choice -match '^[qQ]$') { break }
    if ($choice -match '^[aA]$') {
        $s = Get-State
        foreach ($i in 1..6) {
            if ($s["$i"] -and $i -ne 1) { continue }
            if (-not (Invoke-Phase $i)) { break }
            if (-not (Get-State)["$i"]) { Write-Host "`n   Phase $i not finished. Stopped." -ForegroundColor Yellow; break }
            if ($script:NeedRestart -and $i -lt 6) { Write-Host "`n   Restart needed. Restart, then run RUN-ME.cmd > A again." -ForegroundColor Yellow; break }
        }
    } elseif ($choice -match '^[1-6]$') { Invoke-Phase ([int]$choice) | Out-Null }
    $choice = $null
    if ($Run) { break }
}

if ($script:NeedRestart -and (Yes 'Restart now?')) { Stop-Transcript | Out-Null; Restart-Computer -Force }
Stop-Transcript | Out-Null
