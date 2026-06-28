<#
.SYNOPSIS
    FPS Tweaker - Windows & Fortnite optimization utility for low latency and high FPS.

.DESCRIPTION
    A GUI utility that lets you individually pick well-known, reversible Windows and
    Fortnite tweaks aimed at minimizing input delay / network latency and maximizing FPS.

    Every change is backed up before being applied (registry values, files and custom
    state are recorded to %LOCALAPPDATA%\FpsTweaker). A one-click Revert restores the
    original state, and an optional System Restore Point is created before applying.

    Nothing destructive is performed: Windows Defender, system files and security
    settings are never touched.

.NOTES
    Run as Administrator. Requires Windows 10/11.
#>

[CmdletBinding()]
param(
    # Headless helpers (useful for scripting / testing). Default launches the GUI.
    [switch]$ListTweaks,
    [string[]]$Apply,
    [string[]]$Revert,
    [switch]$RevertAll,
    [switch]$NoRestorePoint
)

$script:AppName    = 'FPS Tweaker'
$script:Version    = '1.0.0'
$script:DataDir    = Join-Path $env:LOCALAPPDATA 'FpsTweaker'
$script:StateFile  = Join-Path $script:DataDir 'applied-state.json'
$script:LogFile    = Join-Path $script:DataDir 'fpstweaker.log'

#region ---------------------------------------------------------------- infra

function Initialize-AppData {
    if (-not (Test-Path $script:DataDir)) {
        New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null
    }
}

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = ('{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message)
    try { Add-Content -Path $script:LogFile -Value $line -ErrorAction SilentlyContinue } catch {}
    if ($script:LogCallback) { & $script:LogCallback $line }
    Write-Verbose $line
}

function Test-IsAdmin {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Invoke-SelfElevate {
    # Re-launch the current script (or compiled exe) elevated.
    $isExe = -not [string]::IsNullOrEmpty([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) `
             -and ($PSCommandPath -eq $null -or $PSCommandPath -eq '')
    try {
        if ($isExe) {
            $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
            Start-Process -FilePath $exe -Verb RunAs
        } else {
            $psi = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
            Start-Process -FilePath 'powershell.exe' -ArgumentList $psi -Verb RunAs
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Invoke($null) 2>$null
        Write-Log "Elevation cancelled or failed: $_" 'ERROR'
    }
}

function Get-State {
    if (Test-Path $script:StateFile) {
        try {
            $raw = Get-Content $script:StateFile -Raw -ErrorAction Stop
            if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
            $obj = $raw | ConvertFrom-Json
            $h = @{}
            foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
            return $h
        } catch { return @{} }
    }
    return @{}
}

function Save-State {
    param([hashtable]$State)
    Initialize-AppData
    ($State | ConvertTo-Json -Depth 12) | Set-Content -Path $script:StateFile -Encoding UTF8
}

function New-RestorePoint {
    param([string]$Description = 'FPS Tweaker - before applying tweaks')
    try {
        # System Restore is only available on client SKUs and must be enabled.
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        Checkpoint-Computer -Description $Description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Write-Log "System Restore Point created: $Description"
        return $true
    } catch {
        Write-Log "Could not create a restore point ($_). Continuing with per-tweak backups." 'WARN'
        return $false
    }
}

#endregion

#region ------------------------------------------------------------ registry helpers

function ConvertTo-PsRegPath {
    param([string]$Path)
    $map = @{
        'HKLM' = 'HKLM:'; 'HKEY_LOCAL_MACHINE' = 'HKLM:'
        'HKCU' = 'HKCU:'; 'HKEY_CURRENT_USER' = 'HKCU:'
        'HKCR' = 'HKCR:'; 'HKEY_CLASSES_ROOT' = 'HKCR:'
        'HKU'  = 'HKU:' ; 'HKEY_USERS' = 'HKU:'
    }
    foreach ($k in $map.Keys) {
        if ($Path -like "$k\*") { return ($Path -replace "^$k\\", ($map[$k] + '\')) }
    }
    return $Path
}

function Get-RegValueBackup {
    param([string]$Path, [string]$Name)
    $ps = ConvertTo-PsRegPath $Path
    $entry = [ordered]@{ Path = $Path; Name = $Name; Existed = $false; Type = $null; Value = $null }
    if (Test-Path -LiteralPath $ps) {
        try {
            $item = Get-Item -LiteralPath $ps -ErrorAction Stop
            if ($item.GetValueNames() -contains $Name) {
                $entry.Existed = $true
                $entry.Type    = $item.GetValueKind($Name).ToString()
                $entry.Value   = $item.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            }
        } catch {}
    }
    return $entry
}

function Set-RegValue {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    $ps = ConvertTo-PsRegPath $Path
    if (-not (Test-Path -LiteralPath $ps)) { New-Item -Path $ps -Force | Out-Null }
    New-ItemProperty -LiteralPath $ps -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Restore-RegValue {
    param($Backup)
    $ps = ConvertTo-PsRegPath $Backup.Path
    if ($Backup.Existed) {
        if (-not (Test-Path -LiteralPath $ps)) { New-Item -Path $ps -Force | Out-Null }
        New-ItemProperty -LiteralPath $ps -Name $Backup.Name -Value $Backup.Value -PropertyType $Backup.Type -Force | Out-Null
    } else {
        if (Test-Path -LiteralPath $ps) {
            Remove-ItemProperty -LiteralPath $ps -Name $Backup.Name -ErrorAction SilentlyContinue
        }
    }
}

#endregion

#region ----------------------------------------------------------- helper utilities

function Get-NetworkInterfaceKeys {
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
    if (-not (Test-Path $base)) { return @() }
    Get-ChildItem $base | Where-Object {
        $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
        $p.IPAddress -or $p.DhcpIPAddress
    } | ForEach-Object { $_.PSPath }
}

function Find-FortniteExe {
    $candidates = @(
        "$env:ProgramFiles\Epic Games\Fortnite\FortniteGame\Binaries\Win64\FortniteClient-Win64-Shipping.exe",
        "${env:ProgramFiles(x86)}\Epic Games\Fortnite\FortniteGame\Binaries\Win64\FortniteClient-Win64-Shipping.exe"
    )
    # Discover via Epic's LauncherInstalled.dat
    $dat = "$env:ProgramData\Epic\UnrealEngineLauncher\LauncherInstalled.dat"
    if (Test-Path $dat) {
        try {
            $j = Get-Content $dat -Raw | ConvertFrom-Json
            foreach ($app in $j.InstallationList) {
                if ($app.AppName -like '*Fortnite*' -and $app.InstallLocation) {
                    $candidates += (Join-Path $app.InstallLocation 'FortniteGame\Binaries\Win64\FortniteClient-Win64-Shipping.exe')
                }
            }
        } catch {}
    }
    foreach ($c in $candidates) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

function Get-FortniteConfigPath {
    return (Join-Path $env:LOCALAPPDATA 'FortniteGame\Saved\Config\WindowsClient\GameUserSettings.ini')
}

function Set-IniValue {
    param([string[]]$Lines, [string]$Section, [string]$Key, [string]$Value)
    $out = New-Object System.Collections.Generic.List[string]
    $inSection = $false; $written = $false; $sectionSeen = $false
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if ($t -match '^\[(.+)\]$') {
            if ($inSection -and -not $written) { $out.Add("$Key=$Value"); $written = $true }
            $inSection = ($matches[1] -eq $Section)
            if ($inSection) { $sectionSeen = $true }
            $out.Add($line); continue
        }
        if ($inSection -and ($t -match "^\s*$([regex]::Escape($Key))\s*=")) {
            if (-not $written) { $out.Add("$Key=$Value"); $written = $true }
            continue
        }
        $out.Add($line)
    }
    if ($inSection -and -not $written) { $out.Add("$Key=$Value"); $written = $true }
    if (-not $sectionSeen) {
        $out.Add("[$Section]"); $out.Add("$Key=$Value")
    }
    return $out.ToArray()
}

#endregion

#region ------------------------------------------------------------- tweak catalog

function Get-TweakCatalog {
    $tweaks = New-Object System.Collections.Generic.List[object]

    # ----- Helper to add a registry-based tweak -----
    function Add-RegTweak($id,$name,$cat,$risk,$reboot,$desc,$ops,$recommended) {
        $tweaks.Add([pscustomobject]@{
            Id=$id; Name=$name; Category=$cat; Risk=$risk; RebootRequired=$reboot
            Description=$desc; Type='Reg'; Ops=$ops; Recommended=$recommended
            Apply=$null; Revert=$null
        })
    }
    function Add-CustomTweak($id,$name,$cat,$risk,$reboot,$desc,$apply,$revert,$recommended) {
        $tweaks.Add([pscustomobject]@{
            Id=$id; Name=$name; Category=$cat; Risk=$risk; RebootRequired=$reboot
            Description=$desc; Type='Custom'; Ops=$null; Recommended=$recommended
            Apply=$apply; Revert=$revert
        })
    }

    # ============================ WINDOWS - INPUT =============================
    Add-RegTweak 'mouse-accel' 'Disable Mouse Acceleration (raw input)' 'Windows' 'Safe' $false `
        'Turns off "Enhance pointer precision" so mouse movement maps 1:1 to motion - critical for consistent aim.' @(
            @{Path='HKCU\Control Panel\Mouse'; Name='MouseSpeed';      Type='String'; Value='0'}
            @{Path='HKCU\Control Panel\Mouse'; Name='MouseThreshold1'; Type='String'; Value='0'}
            @{Path='HKCU\Control Panel\Mouse'; Name='MouseThreshold2'; Type='String'; Value='0'}
        ) $true

    Add-RegTweak 'menu-delay' 'Remove Menu Show Delay' 'Windows' 'Safe' $false `
        'Sets MenuShowDelay to 0 for instant context menus / a snappier desktop.' @(
            @{Path='HKCU\Control Panel\Desktop'; Name='MenuShowDelay'; Type='String'; Value='0'}
        ) $false

    Add-RegTweak 'visual-fx' 'Visual Effects: Best Performance' 'Windows' 'Safe' $false `
        'Disables window animations and fades that cost frames and add visual latency.' @(
            @{Path='HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects'; Name='VisualFXSetting'; Type='DWord'; Value=2}
            @{Path='HKCU\Control Panel\Desktop'; Name='UserPreferencesMask'; Type='Binary'; Value=@(0x90,0x12,0x03,0x80,0x10,0x00,0x00,0x00)}
            @{Path='HKCU\Control Panel\Desktop\WindowMetrics'; Name='MinAnimate'; Type='String'; Value='0'}
        ) $false

    # ============================ WINDOWS - SCHEDULING / GPU ==================
    Add-RegTweak 'win32-priority' 'Optimize CPU Scheduling for Foreground (Win32PrioritySeparation)' 'Windows' 'Safe' $false `
        'Sets Win32PrioritySeparation=38 (0x26) to bias CPU time toward the active game window.' @(
            @{Path='HKLM\SYSTEM\CurrentControlSet\Control\PriorityControl'; Name='Win32PrioritySeparation'; Type='DWord'; Value=38}
        ) $true

    Add-RegTweak 'mmcss-games' 'Boost "Games" Task Priority (MMCSS)' 'Windows' 'Safe' $false `
        'Raises the GPU/CPU priority the multimedia scheduler assigns to games for smoother frame delivery.' @(
            @{Path='HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name='GPU Priority'; Type='DWord'; Value=8}
            @{Path='HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name='Priority';     Type='DWord'; Value=6}
            @{Path='HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name='Scheduling Category'; Type='String'; Value='High'}
            @{Path='HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name='SFIO Priority'; Type='String'; Value='High'}
        ) $true

    Add-RegTweak 'hags' 'Enable Hardware-Accelerated GPU Scheduling (HAGS)' 'Windows' 'Moderate' $true `
        'Lets the GPU manage its own VRAM scheduling, reducing latency on supported GPUs. Requires reboot.' @(
            @{Path='HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'; Name='HwSchMode'; Type='DWord'; Value=2}
        ) $true

    Add-RegTweak 'gpu-tdr' 'Increase GPU TDR Delay' 'Windows' 'Moderate' $true `
        'Raises the driver timeout to reduce spurious "display driver stopped responding" resets under heavy load.' @(
            @{Path='HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'; Name='TdrDelay'; Type='DWord'; Value=10}
        ) $false

    # ============================ WINDOWS - NETWORK ==========================
    Add-RegTweak 'net-throttle' 'Disable Network Throttling + Max System Responsiveness' 'Windows' 'Safe' $false `
        'Removes the multimedia network throttle and sets SystemResponsiveness=0 so games get full network/CPU priority.' @(
            @{Path='HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'; Name='NetworkThrottlingIndex'; Type='DWord'; Value=0xFFFFFFFF}
            @{Path='HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'; Name='SystemResponsiveness';   Type='DWord'; Value=0}
        ) $true

    Add-CustomTweak 'nagle' 'Disable Nagle''s Algorithm (TcpAck / TCPNoDelay)' 'Windows' 'Moderate' $false `
        'Disables packet coalescing on every active network adapter to cut a few ms of network input delay in online games.' `
        {
            $changed = @()
            foreach ($key in (Get-NetworkInterfaceKeys)) {
                foreach ($n in 'TcpAckFrequency','TCPNoDelay') {
                    $path = ($key -replace '^Microsoft\.PowerShell\.Core\\Registry::','')
                    $b = Get-RegValueBackup $path $n
                    $changed += $b
                    New-ItemProperty -LiteralPath $key -Name $n -Value 1 -PropertyType DWord -Force | Out-Null
                }
            }
            return @{ RegBackups = $changed }
        } `
        {
            param($ctx)
            foreach ($b in $ctx.RegBackups) { Restore-RegValue $b }
        } $true

    # ============================ WINDOWS - POWER ============================
    Add-CustomTweak 'power-ultimate' 'Activate Ultimate / High Performance Power Plan' 'Windows' 'Safe' $false `
        'Switches Windows to the highest-performance power plan so the CPU never down-clocks while gaming.' `
        {
            $prev = (powercfg /getactivescheme) -replace '.*GUID:\s*([0-9a-fA-F-]+).*','$1'
            # Try to create the hidden Ultimate Performance plan; fall back to High Performance.
            $ult = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
            powercfg -duplicatescheme $ult 2>$null | Out-Null
            $active = $ult
            $check = powercfg /list
            if ($check -notmatch $ult) { $active = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' } # High Performance
            powercfg /setactive $active | Out-Null
            return @{ PreviousScheme = $prev.Trim() }
        } `
        {
            param($ctx)
            if ($ctx.PreviousScheme) { powercfg /setactive $ctx.PreviousScheme | Out-Null }
        } $true

    Add-CustomTweak 'usb-suspend' 'Disable USB Selective Suspend' 'Windows' 'Safe' $false `
        'Stops Windows from powering down USB devices - prevents mouse/keyboard micro-stutters.' `
        {
            $sub='2a737441-1930-4402-8d77-b2bebba308a3'; $set='48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
            powercfg /setacvalueindex SCHEME_CURRENT $sub $set 0 | Out-Null
            powercfg /setdcvalueindex SCHEME_CURRENT $sub $set 0 | Out-Null
            powercfg /setactive SCHEME_CURRENT | Out-Null
            return @{ Restore = $true }
        } `
        {
            $sub='2a737441-1930-4402-8d77-b2bebba308a3'; $set='48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
            powercfg /setacvalueindex SCHEME_CURRENT $sub $set 1 | Out-Null
            powercfg /setdcvalueindex SCHEME_CURRENT $sub $set 1 | Out-Null
            powercfg /setactive SCHEME_CURRENT | Out-Null
        } $true

    Add-RegTweak 'power-throttling' 'Disable CPU Power Throttling' 'Windows' 'Safe' $false `
        'Prevents Windows from throttling background-classified threads, keeping clocks high for the game.' @(
            @{Path='HKLM\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling'; Name='PowerThrottlingOff'; Type='DWord'; Value=1}
        ) $false

    # ============================ WINDOWS - GAME DVR / GAME MODE ==============
    Add-RegTweak 'gamedvr-off' 'Disable Game DVR / Background Recording' 'Windows' 'Safe' $false `
        'Turns off the Game DVR capture pipeline that silently records gameplay and steals GPU performance.' @(
            @{Path='HKCU\System\GameConfigStore'; Name='GameDVR_Enabled'; Type='DWord'; Value=0}
            @{Path='HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR'; Name='AppCaptureEnabled'; Type='DWord'; Value=0}
            @{Path='HKLM\SOFTWARE\Policies\Microsoft\Windows\GameDVR'; Name='AllowGameDVR'; Type='DWord'; Value=0}
        ) $true

    Add-RegTweak 'game-mode' 'Enable Windows Game Mode' 'Windows' 'Safe' $false `
        'Lets Windows prioritize the foreground game and suppress background interruptions.' @(
            @{Path='HKCU\SOFTWARE\Microsoft\GameBar'; Name='AutoGameModeEnabled'; Type='DWord'; Value=1}
            @{Path='HKCU\SOFTWARE\Microsoft\GameBar'; Name='AllowAutoGameMode';   Type='DWord'; Value=1}
        ) $true

    Add-RegTweak 'fse-off' 'Force Fullscreen Exclusive (disable FSE optimizations)' 'Windows' 'Moderate' $false `
        'Sets the Game Config Store so games run true fullscreen exclusive, lowering present latency.' @(
            @{Path='HKCU\System\GameConfigStore'; Name='GameDVR_FSEBehaviorMode'; Type='DWord'; Value=2}
            @{Path='HKCU\System\GameConfigStore'; Name='GameDVR_HonorUserFSEBehaviorMode'; Type='DWord'; Value=1}
            @{Path='HKCU\System\GameConfigStore'; Name='GameDVR_DXGIHonorFSEWindowsCompatible'; Type='DWord'; Value=1}
        ) $false

    # ============================ WINDOWS - AGGRESSIVE =======================
    Add-CustomTweak 'svc-diagtrack' 'Disable Telemetry Service (DiagTrack)' 'Windows' 'Aggressive' $false `
        'Stops and disables the Connected User Experiences / Telemetry service to free background CPU & network.' `
        {
            $svc = Get-Service -Name 'DiagTrack' -ErrorAction SilentlyContinue
            $prev = if ($svc) { $svc.StartType.ToString() } else { $null }
            if ($svc) {
                Stop-Service -Name 'DiagTrack' -Force -ErrorAction SilentlyContinue
                Set-Service -Name 'DiagTrack' -StartupType Disabled -ErrorAction SilentlyContinue
            }
            return @{ PreviousStartType = $prev }
        } `
        {
            param($ctx)
            if ($ctx.PreviousStartType) {
                Set-Service -Name 'DiagTrack' -StartupType $ctx.PreviousStartType -ErrorAction SilentlyContinue
            }
        } $false

    Add-CustomTweak 'svc-sysmain' 'Disable SysMain (Superfetch)' 'Windows' 'Aggressive' $false `
        'Disables SysMain prefetching, which can cause disk spikes mid-match on some systems.' `
        {
            $svc = Get-Service -Name 'SysMain' -ErrorAction SilentlyContinue
            $prev = if ($svc) { $svc.StartType.ToString() } else { $null }
            if ($svc) {
                Stop-Service -Name 'SysMain' -Force -ErrorAction SilentlyContinue
                Set-Service -Name 'SysMain' -StartupType Disabled -ErrorAction SilentlyContinue
            }
            return @{ PreviousStartType = $prev }
        } `
        {
            param($ctx)
            if ($ctx.PreviousStartType) {
                Set-Service -Name 'SysMain' -StartupType $ctx.PreviousStartType -ErrorAction SilentlyContinue
            }
        } $false

    Add-RegTweak 'telemetry-policy' 'Set Telemetry Level to Minimum' 'Windows' 'Aggressive' $false `
        'Applies the policy that requests the lowest allowed Windows telemetry collection level.' @(
            @{Path='HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection'; Name='AllowTelemetry'; Type='DWord'; Value=0}
        ) $false

    # ================================ FORTNITE ===============================
    Add-CustomTweak 'fn-performance-ini' 'Fortnite: Apply Low-Latency GameUserSettings' 'Fortnite' 'Safe' $false `
        'Backs up your GameUserSettings.ini, then disables VSync, turns off dynamic resolution and lowers heavy graphics groups (shadows, post-processing, effects) for max FPS. Frame limit set to 240.' `
        {
            $cfg = Get-FortniteConfigPath
            if (-not (Test-Path $cfg)) { throw "GameUserSettings.ini not found. Launch Fortnite once, then apply." }
            $bak = "$cfg.fpstweaker.bak"
            if (-not (Test-Path $bak)) { Copy-Item $cfg $bak -Force }
            $lines = Get-Content $cfg
            $sec = '/Script/FortniteGame.FortGameUserSettings'
            $kv = @{
                'bUseVSync'='False'; 'bUseDynamicResolution'='False'; 'FrameRateLimit'='240.000000'
                'sg.ResolutionQuality'='100.000000'; 'sg.ViewDistanceQuality'='2'
                'sg.ShadowQuality'='0'; 'sg.PostProcessQuality'='0'; 'sg.TextureQuality'='1'
                'sg.EffectsQuality'='0'; 'sg.FoliageQuality'='0'
            }
            foreach ($k in $kv.Keys) { $lines = Set-IniValue $lines $sec $k $kv[$k] }
            Set-Content -Path $cfg -Value $lines -Encoding UTF8
            return @{ ConfigPath = $cfg; BackupPath = $bak }
        } `
        {
            param($ctx)
            if ($ctx.BackupPath -and (Test-Path $ctx.BackupPath)) {
                Copy-Item $ctx.BackupPath $ctx.ConfigPath -Force
            }
        } $true

    Add-CustomTweak 'fn-fse' 'Fortnite: Disable Fullscreen Optimizations for FortniteClient' 'Fortnite' 'Safe' $false `
        'Sets the AppCompat layer so the Fortnite executable runs without fullscreen optimizations (lower present latency).' `
        {
            $exe = Find-FortniteExe
            if (-not $exe) { throw "FortniteClient-Win64-Shipping.exe not found. Install/launch Fortnite first." }
            $path = 'HKCU\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
            $b = Get-RegValueBackup $path $exe
            Set-RegValue $path $exe '~ DISABLEDXMAXIMIZEDWINDOWEDMODE' 'String'
            return @{ RegBackups = @($b) }
        } `
        {
            param($ctx)
            foreach ($b in $ctx.RegBackups) { Restore-RegValue $b }
        } $true

    Add-CustomTweak 'fn-highprio' 'Fortnite: Run Client at High CPU Priority' 'Fortnite' 'Moderate' $false `
        'Adds an Image File Execution Options entry so Windows always launches the Fortnite client at High priority.' `
        {
            $exe = Find-FortniteExe
            if (-not $exe) { throw "FortniteClient-Win64-Shipping.exe not found. Install/launch Fortnite first." }
            $name = Split-Path $exe -Leaf
            $path = "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$name\PerfOptions"
            $b = Get-RegValueBackup $path 'CpuPriorityClass'
            Set-RegValue $path 'CpuPriorityClass' 3 'DWord'
            return @{ RegBackups = @($b) }
        } `
        {
            param($ctx)
            foreach ($b in $ctx.RegBackups) { Restore-RegValue $b }
        } $false

    return $tweaks
}

#endregion

#region ------------------------------------------------------------- engine

function Invoke-ApplyTweak {
    param([object]$Tweak, [hashtable]$State)
    Write-Log "Applying: $($Tweak.Name)"
    try {
        if ($State.ContainsKey($Tweak.Id)) {
            Write-Log "  already applied - skipping (revert first to re-apply)" 'WARN'
            return $true
        }
        if ($Tweak.Type -eq 'Reg') {
            $backups = @()
            foreach ($op in $Tweak.Ops) {
                $backups += (Get-RegValueBackup $op.Path $op.Name)
                Set-RegValue $op.Path $op.Name $op.Value $op.Type
            }
            $State[$Tweak.Id] = @{ Type='Reg'; RegBackups=$backups; AppliedAt=(Get-Date).ToString('o') }
        } else {
            $ctx = & $Tweak.Apply
            if ($null -eq $ctx) { $ctx = @{} }
            $h = @{}
            if ($ctx -is [hashtable]) { $h = $ctx } else { foreach ($p in $ctx.PSObject.Properties) { $h[$p.Name]=$p.Value } }
            $h['Type'] = 'Custom'; $h['AppliedAt'] = (Get-Date).ToString('o')
            $State[$Tweak.Id] = $h
        }
        Write-Log "  OK"
        return $true
    } catch {
        Write-Log "  FAILED: $_" 'ERROR'
        return $false
    }
}

function Invoke-RevertTweak {
    param([object]$Tweak, [hashtable]$State)
    Write-Log "Reverting: $($Tweak.Name)"
    if (-not $State.ContainsKey($Tweak.Id)) {
        Write-Log "  not applied - nothing to revert" 'WARN'
        return $true
    }
    try {
        $entry = $State[$Tweak.Id]
        $h = @{}
        if ($entry -is [hashtable]) { $h = $entry } else { foreach ($p in $entry.PSObject.Properties) { $h[$p.Name]=$p.Value } }

        if ($h['Type'] -eq 'Reg' -or ($Tweak.Type -eq 'Reg')) {
            foreach ($b in $h['RegBackups']) { Restore-RegValue $b }
        }
        if ($Tweak.Type -eq 'Custom' -and $Tweak.Revert) {
            & $Tweak.Revert ([pscustomobject]$h)
        }
        $State.Remove($Tweak.Id)
        Write-Log "  OK"
        return $true
    } catch {
        Write-Log "  FAILED: $_" 'ERROR'
        return $false
    }
}

#endregion

#region ------------------------------------------------------------- headless mode

function Invoke-Headless {
    Initialize-AppData
    $catalog = Get-TweakCatalog
    if ($ListTweaks) {
        $catalog | Select-Object Id, Category, Risk, RebootRequired, Name | Format-Table -AutoSize
        return
    }
    $state = Get-State
    if ($RevertAll) { $Revert = ($state.Keys | ForEach-Object { $_ }) }
    if (-not $NoRestorePoint -and $Apply) { New-RestorePoint | Out-Null }
    foreach ($id in $Apply)  { $t = $catalog | Where-Object Id -eq $id; if ($t) { Invoke-ApplyTweak  $t $state } else { Write-Log "Unknown tweak id: $id" 'ERROR' } }
    foreach ($id in $Revert) { $t = $catalog | Where-Object Id -eq $id; if ($t) { Invoke-RevertTweak $t $state } else { Write-Log "Unknown tweak id: $id" 'ERROR' } }
    Save-State $state
    Write-Log "Done. Reboot recommended if you changed scheduling/GPU tweaks."
}

#endregion

#region ------------------------------------------------------------- GUI

function Show-Gui {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    Initialize-AppData
    $catalog = Get-TweakCatalog
    $state   = Get-State

    $clrBg     = [System.Drawing.Color]::FromArgb(30,30,33)
    $clrPanel  = [System.Drawing.Color]::FromArgb(43,43,48)
    $clrText   = [System.Drawing.Color]::FromArgb(235,235,235)
    $clrAccent = [System.Drawing.Color]::FromArgb(0,153,255)
    $clrGreen  = [System.Drawing.Color]::FromArgb(76,175,80)
    $clrAmber  = [System.Drawing.Color]::FromArgb(255,170,0)

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "$script:AppName v$script:Version"
    $form.Size = New-Object System.Drawing.Size(900,640)
    $form.StartPosition = 'CenterScreen'
    $form.BackColor = $clrBg
    $form.ForeColor = $clrText
    $form.Font = New-Object System.Drawing.Font('Segoe UI',9)

    $header = New-Object System.Windows.Forms.Label
    $header.Text = "Pick the tweaks you want, then Apply. Every change is backed up and reversible."
    $header.Dock = 'Top'; $header.Height = 34; $header.TextAlign = 'MiddleLeft'
    $header.Padding = New-Object System.Windows.Forms.Padding(12,0,0,0)
    $header.BackColor = $clrPanel; $header.ForeColor = $clrAccent
    $header.Font = New-Object System.Drawing.Font('Segoe UI',10,[System.Drawing.FontStyle]::Bold)
    $form.Controls.Add($header)

    # bottom action bar
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = 'Bottom'; $bar.Height = 96; $bar.BackColor = $clrPanel
    $form.Controls.Add($bar)

    $log = New-Object System.Windows.Forms.TextBox
    $log.Multiline = $true; $log.ReadOnly = $true; $log.ScrollBars = 'Vertical'
    $log.Dock = 'Bottom'; $log.Height = 120
    $log.BackColor = [System.Drawing.Color]::FromArgb(20,20,22); $log.ForeColor = $clrGreen
    $log.Font = New-Object System.Drawing.Font('Consolas',8)
    $form.Controls.Add($log)
    $script:LogCallback = { param($l) $log.AppendText($l + "`r`n") }

    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = 'Fill'
    $form.Controls.Add($tabs)
    $tabs.BringToFront()

    $checkRefs = @{}   # id -> checkbox

    function New-CategoryTab($category) {
        $tab = New-Object System.Windows.Forms.TabPage
        $tab.Text = $category; $tab.BackColor = $clrBg

        $split = New-Object System.Windows.Forms.SplitContainer
        $split.Dock = 'Fill'; $split.Orientation = 'Vertical'
        $split.SplitterDistance = 540; $split.BackColor = $clrBg
        $tab.Controls.Add($split)

        $panel = New-Object System.Windows.Forms.FlowLayoutPanel
        $panel.Dock = 'Fill'; $panel.AutoScroll = $true; $panel.FlowDirection = 'TopDown'
        $panel.WrapContents = $false; $panel.BackColor = $clrBg
        $panel.Padding = New-Object System.Windows.Forms.Padding(8)
        $split.Panel1.Controls.Add($panel)

        $desc = New-Object System.Windows.Forms.TextBox
        $desc.Multiline = $true; $desc.ReadOnly = $true; $desc.Dock = 'Fill'
        $desc.BackColor = $clrPanel; $desc.ForeColor = $clrText; $desc.BorderStyle = 'None'
        $desc.Font = New-Object System.Drawing.Font('Segoe UI',9)
        $desc.Text = "Hover or click a tweak to see what it does."
        $split.Panel2.Controls.Add($desc)

        foreach ($t in ($catalog | Where-Object Category -eq $category)) {
            $cb = New-Object System.Windows.Forms.CheckBox
            $riskTag = switch ($t.Risk) { 'Aggressive' {' [AGGRESSIVE]'} 'Moderate' {' [moderate]'} default {''} }
            $rebootTag = if ($t.RebootRequired) { ' (reboot)' } else { '' }
            $cb.Text = "$($t.Name)$riskTag$rebootTag"
            $cb.AutoSize = $true; $cb.ForeColor = if ($t.Risk -eq 'Aggressive') { $clrAmber } else { $clrText }
            $cb.Tag = $t
            if ($state.ContainsKey($t.Id)) { $cb.Checked = $true; $cb.Font = New-Object System.Drawing.Font('Segoe UI',9,[System.Drawing.FontStyle]::Bold) }
            $d = $t.Description; $info = "$($t.Name)`r`n`r`nRisk: $($t.Risk)$(if($t.RebootRequired){' | Reboot required'})`r`nStatus: $(if($state.ContainsKey($t.Id)){'APPLIED'}else{'not applied'})`r`n`r`n$d"
            $cb.Add_MouseEnter({ $desc.Text = $info }.GetNewClosure())
            $cb.Add_Click({ $desc.Text = $info }.GetNewClosure())
            $panel.Controls.Add($cb)
            $checkRefs[$t.Id] = $cb
        }
        $tabs.TabPages.Add($tab)
    }

    New-CategoryTab 'Windows'
    New-CategoryTab 'Fortnite'

    # ---- selection helper buttons ----
    function New-Button($text,$x,$w,$color) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $text; $b.Left = $x; $b.Top = 8; $b.Width = $w; $b.Height = 30
        $b.FlatStyle = 'Flat'; $b.BackColor = $color; $b.ForeColor = [System.Drawing.Color]::White
        $b.FlatAppearance.BorderSize = 0
        $b.Font = New-Object System.Drawing.Font('Segoe UI',9,[System.Drawing.FontStyle]::Bold)
        return $b
    }

    $btnRecommended = New-Button 'Select Recommended' 12 150 ([System.Drawing.Color]::FromArgb(60,60,66))
    $btnAll  = New-Button 'Select All'  170 90  ([System.Drawing.Color]::FromArgb(60,60,66))
    $btnNone = New-Button 'Clear'       268 70  ([System.Drawing.Color]::FromArgb(60,60,66))
    $chkRestore = New-Object System.Windows.Forms.CheckBox
    $chkRestore.Text = 'Create System Restore Point before applying'
    $chkRestore.Checked = $true; $chkRestore.AutoSize = $true; $chkRestore.Left = 350; $chkRestore.Top = 14
    $chkRestore.ForeColor = $clrText

    $btnApply  = New-Button 'Apply Selected'  12  150 $clrGreen
    $btnApply.Top = 50
    $btnRevert = New-Button 'Revert Selected' 170 150 ([System.Drawing.Color]::FromArgb(200,80,40))
    $btnRevert.Top = 50
    $btnRevertAll = New-Button 'Revert ALL Applied' 328 160 ([System.Drawing.Color]::FromArgb(150,40,40))
    $btnRevertAll.Top = 50

    $bar.Controls.AddRange(@($btnRecommended,$btnAll,$btnNone,$chkRestore,$btnApply,$btnRevert,$btnRevertAll))

    $btnAll.Add_Click({  foreach ($cb in $checkRefs.Values) { $cb.Checked = $true } })
    $btnNone.Add_Click({ foreach ($cb in $checkRefs.Values) { $cb.Checked = $false } })
    $btnRecommended.Add_Click({
        foreach ($t in $catalog) { $checkRefs[$t.Id].Checked = [bool]$t.Recommended }
    })

    $getSelected = { $catalog | Where-Object { $checkRefs[$_.Id].Checked } }

    $refreshChecks = {
        foreach ($t in $catalog) {
            $cb = $checkRefs[$t.Id]
            if ($state.ContainsKey($t.Id)) { $cb.Font = New-Object System.Drawing.Font('Segoe UI',9,[System.Drawing.FontStyle]::Bold) }
            else { $cb.Font = New-Object System.Drawing.Font('Segoe UI',9,[System.Drawing.FontStyle]::Regular) }
        }
    }

    $btnApply.Add_Click({
        $sel = & $getSelected | Where-Object { -not $state.ContainsKey($_.Id) }
        if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('Nothing new selected to apply.','FPS Tweaker'); return }
        if ([System.Windows.Forms.MessageBox]::Show("Apply $($sel.Count) tweak(s)?",'Confirm','YesNo','Question') -ne 'Yes') { return }
        if ($chkRestore.Checked) { Write-Log 'Creating restore point...'; New-RestorePoint | Out-Null }
        $ok=0; foreach ($t in $sel) { if (Invoke-ApplyTweak $t $state) { $ok++ } }
        Save-State $state; & $refreshChecks
        [System.Windows.Forms.MessageBox]::Show("Applied $ok of $($sel.Count). A reboot is recommended.",'FPS Tweaker')
    })

    $btnRevert.Add_Click({
        $sel = & $getSelected | Where-Object { $state.ContainsKey($_.Id) }
        if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('No applied tweaks selected to revert.','FPS Tweaker'); return }
        $ok=0; foreach ($t in $sel) { if (Invoke-RevertTweak $t $state) { $ok++ } }
        Save-State $state; & $refreshChecks
        [System.Windows.Forms.MessageBox]::Show("Reverted $ok of $($sel.Count).",'FPS Tweaker')
    })

    $btnRevertAll.Add_Click({
        $applied = $catalog | Where-Object { $state.ContainsKey($_.Id) }
        if (-not $applied) { [System.Windows.Forms.MessageBox]::Show('Nothing has been applied.','FPS Tweaker'); return }
        if ([System.Windows.Forms.MessageBox]::Show("Revert ALL $($applied.Count) applied tweak(s)?",'Confirm','YesNo','Warning') -ne 'Yes') { return }
        $ok=0; foreach ($t in $applied) { if (Invoke-RevertTweak $t $state) { $ok++ } }
        Save-State $state; & $refreshChecks
        [System.Windows.Forms.MessageBox]::Show("Reverted $ok of $($applied.Count).",'FPS Tweaker')
    })

    Write-Log "$script:AppName v$script:Version ready. Backups stored in $script:DataDir"
    [void]$form.ShowDialog()
}

#endregion

# ----------------------------------------------------------------- entrypoint
$headless = $ListTweaks -or $Apply -or $Revert -or $RevertAll

if (-not (Test-IsAdmin)) {
    if ($headless) {
        Write-Warning 'Administrator rights are required. Re-run this from an elevated prompt.'
        return
    }
    Invoke-SelfElevate
    return
}

if ($headless) { Invoke-Headless } else { Show-Gui }
