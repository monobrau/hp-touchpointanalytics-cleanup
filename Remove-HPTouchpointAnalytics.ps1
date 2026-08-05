#Requires -Version 5.1
<#
.SYNOPSIS
    Detects and removes the HP Touchpoint Analytics (HP Insights Analytics) service and client software.

.DESCRIPTION
    Finds the HP Touchpoint Analytics Windows service (HpTouchpointAnalyticsService), its registered
    uninstall entry, Task Scheduler tasks, published DriverStore package (hpanalyticscomp.inf), and
    leftover Program Files / ProgramData folders. Runs the vendor uninstaller when present, stops and
    deletes the service, removes the scheduled tasks and DriverStore package, and cleans up remaining
    files. Dry-run by default.

.PARAMETER Delete
    Actually remove/uninstall matched items. Without this switch, only reports findings.

.PARAMETER SkipUninstaller
    Do not attempt to run the vendor TAInstaller.exe / registry uninstall string.

.PARAMETER SkipDriverPackage
    Do not remove the published hpanalyticscomp.inf DriverStore package via pnputil.

.PARAMETER RemoveSupportAssistant
    Also detect and uninstall HP Support Assistant / HP Support Solutions Framework, the parent
    software that silently redelivers HP Touchpoint Analytics. Off by default because it removes
    more than the analytics telemetry component (driver updates, warranty checks, diagnostics).

.PARAMETER BlockReinstall
    Add Windows Device Installation Restrictions to block HP Touchpoint Analytics software-component
    packages from reinstalling via Windows Update (SWC\HPAnalytics and SWC\HPA000C). Requires
    elevation. When combined with -Delete, also enables -RemoveSupportAssistant automatically.
#>
[CmdletBinding()]
param(
    [switch]$Delete,
    [switch]$SkipUninstaller,
    [switch]$SkipDriverPackage,
    [switch]$RemoveSupportAssistant,
    [switch]$BlockReinstall
)

Set-StrictMode -Off
$ErrorActionPreference = 'Stop'

$ScriptVersion = '1.2.0'

if ($env:OS -notlike '*Windows*' -and -not $IsWindows) {
    Write-Output "ERROR: This script supports Windows endpoints only."
    return
}

$ServiceNamePattern = 'touchpointanalytics|hptpanalytics'
$DisplayNamePattern = 'HP\s*Touchpoint\s*Analytics|HP\s*Insights\s*Analytics'
$TaskNamePattern = 'touchpoint.*analytics|hp.*insights.*analytics'
$DriverInfNamePattern = 'hpanalyticscomp\.inf'
$InstallFolderNamePattern = 'touchpoint.*analytics|insights.*analytics'
$HPSADisplayNamePattern = 'HP Support Assistant|HP Support Solutions Framework'
$HPSARegistryKeys = @(
    'HKLM:\SOFTWARE\WOW6432Node\HP\HPActiveSupport',
    'HKLM:\SOFTWARE\WOW6432Node\Hewlett-Packard\HPActiveSupport',
    'HKLM:\SOFTWARE\HP\HPActiveSupport',
    'HKLM:\SOFTWARE\Hewlett-Packard\HPActiveSupport'
)
$BlockedDeviceIds = @(
    'SWC\HPAnalytics',
    'SWC\HPA000C'
)
$DeviceInstallRestrictionsKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions'
$DeviceInstallDenyKey = Join-Path $DeviceInstallRestrictionsKey 'DenyDeviceIDs'

if ($BlockReinstall -and $Delete) {
    $RemoveSupportAssistant = $true
}

function Get-BlockedDeviceInstallIds {
    if (-not (Test-Path -LiteralPath $DeviceInstallDenyKey)) {
        return @()
    }

    $existing = Get-ItemProperty -Path $DeviceInstallDenyKey -ErrorAction SilentlyContinue
    if (-not $existing) {
        return @()
    }

    $present = New-Object System.Collections.Generic.List[string]
    foreach ($property in $existing.PSObject.Properties) {
        if ($property.Name -match '^(PSPath|PSParentPath|PSChildName|PSDrive|PSProvider)$') {
            continue
        }

        $value = [string]$property.Value
        if ($value) {
            [void]$present.Add($value)
        }
    }

    return $present
}

function Get-MissingBlockedDeviceInstallIds {
    $present = @(Get-BlockedDeviceInstallIds)
    $BlockedDeviceIds | Where-Object { $present -notcontains $_ }
}

function Invoke-DeviceInstallBlockAction {
    param([ref]$Stats)

    $missing = @(Get-MissingBlockedDeviceInstallIds)
    if ($missing.Count -eq 0 -and (Test-Path -LiteralPath $DeviceInstallRestrictionsKey)) {
        $enabled = Get-ItemProperty -Path $DeviceInstallRestrictionsKey -Name DenyDeviceIDs -ErrorAction SilentlyContinue
        if ($enabled -and $enabled.DenyDeviceIDs -eq 1) {
            if (-not $Delete) {
                Write-Result -Type 'DeviceBlock' -Status 'ALREADY SET' -Path $DeviceInstallRestrictionsKey -Detail ($BlockedDeviceIds -join ', ')
            }
            return
        }
    }

    if (-not $Delete) {
        foreach ($deviceId in $missing) {
            Write-Result -Type 'DeviceBlock' -Status 'WOULD ADD' -Path $DeviceInstallDenyKey -Detail $deviceId
            $Stats.Value.WouldAddDeviceBlocks++
        }

        if ($missing.Count -gt 0) {
            Write-Result -Type 'DeviceBlock' -Status 'WOULD ENABLE' -Path $DeviceInstallRestrictionsKey -Detail 'DenyDeviceIDs=1; DenyDeviceIDsRetroactive=1'
            $Stats.Value.WouldEnableDeviceBlockPolicy++
        }
        return
    }

    try {
        if (-not (Test-Path -LiteralPath $DeviceInstallRestrictionsKey)) {
            New-Item -Path $DeviceInstallRestrictionsKey -Force | Out-Null
        }

        New-ItemProperty -Path $DeviceInstallRestrictionsKey -Name DenyDeviceIDs -PropertyType DWord -Value 1 -Force | Out-Null
        New-ItemProperty -Path $DeviceInstallRestrictionsKey -Name DenyDeviceIDsRetroactive -PropertyType DWord -Value 1 -Force | Out-Null

        if (-not (Test-Path -LiteralPath $DeviceInstallDenyKey)) {
            New-Item -Path $DeviceInstallDenyKey -Force | Out-Null
        }

        $nextIndex = 1
        if (Test-Path -LiteralPath $DeviceInstallDenyKey) {
            $props = Get-ItemProperty -Path $DeviceInstallDenyKey -ErrorAction SilentlyContinue
            if ($props) {
                $numericNames = $props.PSObject.Properties |
                    Where-Object { $_.Name -match '^\d+$' } |
                    ForEach-Object { [int]$_.Name }
                if ($numericNames) {
                    $nextIndex = (($numericNames | Measure-Object -Maximum).Maximum + 1)
                }
            }
        }

        foreach ($deviceId in $missing) {
            New-ItemProperty -Path $DeviceInstallDenyKey -Name ([string]$nextIndex) -PropertyType String -Value $deviceId -Force | Out-Null
            Write-Result -Type 'DeviceBlock' -Status 'ADDED' -Path $DeviceInstallDenyKey -Detail $deviceId
            $Stats.Value.AddedDeviceBlocks++
            $nextIndex++
        }

        Write-Result -Type 'DeviceBlock' -Status 'ENABLED' -Path $DeviceInstallRestrictionsKey -Detail 'DenyDeviceIDs=1; DenyDeviceIDsRetroactive=1'
        $Stats.Value.EnabledDeviceBlockPolicy++
    }
    catch {
        Write-Result -Type 'DeviceBlock' -Status 'FAILED' -Path $DeviceInstallRestrictionsKey -Detail $_.Exception.Message
        $Stats.Value.FailedDeviceBlocks++
    }
}

function Write-Result {
    param(
        [string]$Type,
        [string]$Status,
        [string]$Path,
        [string]$Detail = ''
    )

    $line = "[$Type] $Status : $Path"
    if ($Detail) {
        $line += " ($Detail)"
    }

    Write-Output $line
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-TouchpointServices {
    Get-CimInstance -ClassName Win32_Service -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match $ServiceNamePattern -or $_.DisplayName -match $DisplayNamePattern }
}

function Get-TouchpointUninstallEntries {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )

    foreach ($path in $paths) {
        Get-ItemProperty -Path $path -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and $_.DisplayName -match $DisplayNamePattern }
    }
}

function Get-TouchpointScheduledTasks {
    if (-not (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)) {
        return @()
    }

    Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match $TaskNamePattern }
}

function Get-TouchpointDriverPackages {
    if (-not (Get-Command pnputil.exe -ErrorAction SilentlyContinue)) {
        return @()
    }

    $output = & pnputil.exe /enum-drivers 2>$null
    if (-not $output) {
        return @()
    }

    $results = New-Object System.Collections.Generic.List[pscustomobject]
    $publishedName = $null

    foreach ($line in $output) {
        if ($line -match '^Published\s+Name\s*:\s*(.+)$') {
            $publishedName = $Matches[1].Trim()
        }
        elseif ($line -match '^Original\s+Name\s*:\s*(.+)$') {
            $originalName = $Matches[1].Trim()
            if ($publishedName -and $originalName -match $DriverInfNamePattern) {
                [void]$results.Add([pscustomobject]@{ PublishedName = $publishedName; OriginalName = $originalName })
            }
        }
    }

    return $results
}

function Get-TouchpointInstallFolders {
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData) |
        Where-Object { $_ } | Select-Object -Unique

    $folders = New-Object System.Collections.Generic.List[string]

    foreach ($root in $roots) {
        $hpRoot = Join-Path $root 'HP'
        if (-not (Test-Path -LiteralPath $hpRoot)) {
            continue
        }

        Get-ChildItem -LiteralPath $hpRoot -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match $InstallFolderNamePattern } |
            ForEach-Object { [void]$folders.Add($_.FullName) }
    }

    return $folders
}

function Get-HPSupportAssistantUninstallEntries {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )

    foreach ($path in $paths) {
        Get-ItemProperty -Path $path -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and $_.DisplayName -match $HPSADisplayNamePattern }
    }
}

function Get-HPSupportAssistantUninstallerPaths {
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | Select-Object -Unique
    $vendorFolders = @('HP\HP Support Framework', 'Hewlett-Packard\HP Support Framework')

    $paths = New-Object System.Collections.Generic.List[string]
    foreach ($root in $roots) {
        foreach ($vendor in $vendorFolders) {
            $exe = Join-Path $root (Join-Path $vendor 'UninstallHPSA.exe')
            if (Test-Path -LiteralPath $exe) {
                [void]$paths.Add($exe)
            }
        }
    }

    return $paths
}

function Get-HPSupportAssistantPresentRegistryKeys {
    $HPSARegistryKeys | Where-Object { Test-Path -LiteralPath $_ }
}

function Get-SilentUninstallArguments {
    param(
        [string]$Exe,
        [string]$Arguments
    )

    if ($Exe -match 'TAInstaller\.exe$') {
        return '--uninstall --ignore-deployers'
    }

    if ($Arguments -match '(?i)/quiet|/qn|/silent|/verysilent|/s\b') {
        return $Arguments
    }

    return ($Arguments + ' /quiet /norestart').Trim()
}

function Invoke-UninstallCommandLine {
    param([string]$CommandLine)

    if ([string]::IsNullOrWhiteSpace($CommandLine)) {
        throw 'Empty uninstall command line'
    }

    if ($CommandLine -match '^\s*"(?<exe>[^"]+)"\s*(?<args>.*)$') {
        $exe = $Matches['exe']
        $arguments = $Matches['args']
    }
    elseif ($CommandLine -match '^\s*(?<exe>\S+)\s*(?<args>.*)$') {
        $exe = $Matches['exe']
        $arguments = $Matches['args']
    }
    else {
        throw "Unable to parse uninstall command line: $CommandLine"
    }

    $arguments = Get-SilentUninstallArguments -Exe $exe -Arguments $arguments

    $proc = Start-Process -FilePath $exe -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
    if ($proc.ExitCode -ne 0) {
        throw "Uninstaller exited with code $($proc.ExitCode)"
    }
}

function Invoke-UninstallEntryAction {
    param(
        [object]$Entry,
        [ref]$Stats
    )

    $displayName = $Entry.DisplayName
    $commandLine = if ($Entry.QuietUninstallString) { $Entry.QuietUninstallString } else { $Entry.UninstallString }

    if (-not $Delete) {
        Write-Result -Type 'Uninstaller' -Status 'WOULD RUN' -Path $displayName -Detail $commandLine
        $Stats.Value.WouldRunUninstalls++
        return
    }

    try {
        Invoke-UninstallCommandLine -CommandLine $commandLine
        Write-Result -Type 'Uninstaller' -Status 'RAN' -Path $displayName -Detail $commandLine
        $Stats.Value.RanUninstalls++
    }
    catch {
        Write-Result -Type 'Uninstaller' -Status 'FAILED' -Path $displayName -Detail $_.Exception.Message
        $Stats.Value.FailedUninstalls++
    }
}

function Invoke-HPSAUninstallerAction {
    param(
        [string]$ExePath,
        [ref]$Stats
    )

    if (-not $Delete) {
        Write-Result -Type 'HPSA-Uninstaller' -Status 'WOULD RUN' -Path $ExePath
        $Stats.Value.WouldRunUninstalls++
        return
    }

    try {
        Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.Path -and $_.Path -match 'HP Support (Assistant|Framework)' } |
            Stop-Process -Force -ErrorAction SilentlyContinue

        $proc = Start-Process -FilePath $ExePath -ArgumentList '/s /v/qn UninstallKeepPreferences=FALSE' -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
        if ($proc.ExitCode -ne 0) {
            throw "Uninstaller exited with code $($proc.ExitCode)"
        }

        Write-Result -Type 'HPSA-Uninstaller' -Status 'RAN' -Path $ExePath
        $Stats.Value.RanUninstalls++
    }
    catch {
        Write-Result -Type 'HPSA-Uninstaller' -Status 'FAILED' -Path $ExePath -Detail $_.Exception.Message
        $Stats.Value.FailedUninstalls++
    }
}

function Invoke-RegistryKeyAction {
    param(
        [string]$Path,
        [ref]$Stats
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    if (-not $Delete) {
        Write-Result -Type 'RegistryKey' -Status 'WOULD REMOVE' -Path $Path
        $Stats.Value.WouldRemoveRegistryKeys++
        return
    }

    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        Write-Result -Type 'RegistryKey' -Status 'REMOVED' -Path $Path
        $Stats.Value.RemovedRegistryKeys++
    }
    catch {
        Write-Result -Type 'RegistryKey' -Status 'FAILED' -Path $Path -Detail $_.Exception.Message
        $Stats.Value.FailedRegistryKeys++
    }
}

function Invoke-ServiceAction {
    param(
        [object]$Service,
        [ref]$Stats
    )

    $name = $Service.Name

    if (-not $Delete) {
        Write-Result -Type 'Service' -Status 'WOULD STOP/DELETE' -Path $name -Detail ("{0}, state {1}" -f $Service.DisplayName, $Service.State)
        $Stats.Value.WouldRemoveServices++
        return
    }

    try {
        if ($Service.State -eq 'Running') {
            Stop-Service -Name $name -Force -ErrorAction Stop
        }

        $scOutput = & sc.exe delete $name 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Result -Type 'Service' -Status 'REMOVED' -Path $name -Detail $Service.DisplayName
            $Stats.Value.RemovedServices++
        }
        else {
            Write-Result -Type 'Service' -Status 'FAILED' -Path $name -Detail ("sc delete exit {0}: {1}" -f $LASTEXITCODE, ($scOutput -join ' '))
            $Stats.Value.FailedServices++
        }
    }
    catch {
        Write-Result -Type 'Service' -Status 'FAILED' -Path $name -Detail $_.Exception.Message
        $Stats.Value.FailedServices++
    }
}

function Invoke-ScheduledTaskAction {
    param(
        [object]$Task,
        [ref]$Stats
    )

    $path = "$($Task.TaskPath)$($Task.TaskName)"

    if (-not $Delete) {
        Write-Result -Type 'ScheduledTask' -Status 'WOULD REMOVE' -Path $path
        $Stats.Value.WouldRemoveTasks++
        return
    }

    try {
        Unregister-ScheduledTask -TaskName $Task.TaskName -TaskPath $Task.TaskPath -Confirm:$false -ErrorAction Stop
        Write-Result -Type 'ScheduledTask' -Status 'REMOVED' -Path $path
        $Stats.Value.RemovedTasks++
    }
    catch {
        Write-Result -Type 'ScheduledTask' -Status 'FAILED' -Path $path -Detail $_.Exception.Message
        $Stats.Value.FailedTasks++
    }
}

function Invoke-DriverPackageAction {
    param(
        [object]$Package,
        [ref]$Stats
    )

    if (-not $Delete) {
        Write-Result -Type 'Driver' -Status 'WOULD REMOVE' -Path $Package.PublishedName -Detail $Package.OriginalName
        $Stats.Value.WouldRemoveDrivers++
        return
    }

    try {
        $result = & pnputil.exe /delete-driver $Package.PublishedName /uninstall /force 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Result -Type 'Driver' -Status 'REMOVED' -Path $Package.PublishedName -Detail $Package.OriginalName
            $Stats.Value.RemovedDrivers++
        }
        else {
            Write-Result -Type 'Driver' -Status 'FAILED' -Path $Package.PublishedName -Detail ("pnputil exit {0}: {1}" -f $LASTEXITCODE, ($result -join ' '))
            $Stats.Value.FailedDrivers++
        }
    }
    catch {
        Write-Result -Type 'Driver' -Status 'FAILED' -Path $Package.PublishedName -Detail $_.Exception.Message
        $Stats.Value.FailedDrivers++
    }
}

function Invoke-FolderAction {
    param(
        [string]$Path,
        [ref]$Stats
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    if (-not $Delete) {
        Write-Result -Type 'Folder' -Status 'WOULD REMOVE' -Path $Path
        $Stats.Value.WouldRemoveFolders++
        return
    }

    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        Write-Result -Type 'Folder' -Status 'REMOVED' -Path $Path
        $Stats.Value.RemovedFolders++
    }
    catch {
        Write-Result -Type 'Folder' -Status 'FAILED' -Path $Path -Detail $_.Exception.Message
        $Stats.Value.FailedFolders++
    }
}

$isAdmin = Test-IsAdministrator
$mode = if ($Delete) { 'DELETE' } else { 'DRY-RUN' }

Write-Output "=== HP Touchpoint Analytics Removal v$ScriptVersion ==="
Write-Output "Mode: $mode"
Write-Output "Running as Administrator: $isAdmin"
Write-Output ''

if (-not $isAdmin) {
    Write-Output 'WARNING: Not running elevated. Service, uninstaller, and driver package actions will likely fail. Re-run as Administrator.'
    Write-Output ''
}

$services = @(Get-TouchpointServices)
$uninstallEntries = if ($SkipUninstaller) { @() } else { @(Get-TouchpointUninstallEntries) }
$scheduledTasks = @(Get-TouchpointScheduledTasks)
$driverPackages = if ($SkipDriverPackage) { @() } else { @(Get-TouchpointDriverPackages) }
$installFolders = @(Get-TouchpointInstallFolders)

$hpsaUninstallEntries = if ($RemoveSupportAssistant) { @(Get-HPSupportAssistantUninstallEntries) } else { @() }
$hpsaUninstallerPaths = if ($RemoveSupportAssistant) { @(Get-HPSupportAssistantUninstallerPaths) } else { @() }
$hpsaRegistryKeys = if ($RemoveSupportAssistant) { @(Get-HPSupportAssistantPresentRegistryKeys) } else { @() }

Write-Output ("Services found: {0}" -f $services.Count)
Write-Output ("Uninstall entries found: {0}{1}" -f $uninstallEntries.Count, $(if ($SkipUninstaller) { ' (skipped)' } else { '' }))
Write-Output ("Scheduled tasks found: {0}" -f $scheduledTasks.Count)
Write-Output ("DriverStore packages found: {0}{1}" -f $driverPackages.Count, $(if ($SkipDriverPackage) { ' (skipped)' } else { '' }))
Write-Output ("Install folders found: {0}" -f $installFolders.Count)
if ($RemoveSupportAssistant) {
    Write-Output ("HP Support Assistant uninstall entries found: {0}" -f $hpsaUninstallEntries.Count)
    Write-Output ("HP Support Assistant leftover registry keys found: {0}" -f $hpsaRegistryKeys.Count)
}
if ($BlockReinstall) {
    Write-Output ("Missing Windows Update device blocks: {0}" -f (@(Get-MissingBlockedDeviceInstallIds).Count))
    if ($Delete) {
        Write-Output 'BlockReinstall: -RemoveSupportAssistant is enabled automatically with -Delete.'
    }
}
Write-Output ''

$nothingFound = $services.Count -eq 0 -and $uninstallEntries.Count -eq 0 -and $scheduledTasks.Count -eq 0 `
    -and $driverPackages.Count -eq 0 -and $installFolders.Count -eq 0 -and $hpsaUninstallEntries.Count -eq 0 `
    -and $hpsaUninstallerPaths.Count -eq 0 -and $hpsaRegistryKeys.Count -eq 0 -and -not $BlockReinstall

if ($nothingFound) {
    Write-Output 'No HP Touchpoint Analytics components detected on this system.'
    return
}

$stats = @{
    WouldRunUninstalls   = 0
    RanUninstalls        = 0
    FailedUninstalls     = 0
    WouldRemoveServices  = 0
    RemovedServices      = 0
    FailedServices       = 0
    WouldRemoveTasks     = 0
    RemovedTasks         = 0
    FailedTasks          = 0
    WouldRemoveDrivers   = 0
    RemovedDrivers       = 0
    FailedDrivers        = 0
    WouldRemoveFolders   = 0
    RemovedFolders       = 0
    FailedFolders        = 0
    WouldRemoveRegistryKeys = 0
    RemovedRegistryKeys     = 0
    FailedRegistryKeys      = 0
    WouldAddDeviceBlocks    = 0
    AddedDeviceBlocks       = 0
    FailedDeviceBlocks      = 0
    WouldEnableDeviceBlockPolicy = 0
    EnabledDeviceBlockPolicy     = 0
}

foreach ($entry in $uninstallEntries) {
    Invoke-UninstallEntryAction -Entry $entry -Stats ([ref]$stats)
}

foreach ($service in $services) {
    Invoke-ServiceAction -Service $service -Stats ([ref]$stats)
}

foreach ($task in $scheduledTasks) {
    Invoke-ScheduledTaskAction -Task $task -Stats ([ref]$stats)
}

foreach ($package in $driverPackages) {
    Invoke-DriverPackageAction -Package $package -Stats ([ref]$stats)
}

foreach ($folder in $installFolders) {
    Invoke-FolderAction -Path $folder -Stats ([ref]$stats)
}

if ($RemoveSupportAssistant) {
    foreach ($entry in $hpsaUninstallEntries) {
        Invoke-UninstallEntryAction -Entry $entry -Stats ([ref]$stats)
    }

    if ($hpsaUninstallEntries.Count -eq 0) {
        foreach ($exePath in $hpsaUninstallerPaths) {
            Invoke-HPSAUninstallerAction -ExePath $exePath -Stats ([ref]$stats)
        }
    }

    foreach ($key in $hpsaRegistryKeys) {
        Invoke-RegistryKeyAction -Path $key -Stats ([ref]$stats)
    }
}

if ($BlockReinstall) {
    Invoke-DeviceInstallBlockAction -Stats ([ref]$stats)
}

Write-Output ''
Write-Output '=== Summary ==='
if ($Delete) {
    Write-Output ("Uninstallers run: {0}; failed: {1}" -f $stats.RanUninstalls, $stats.FailedUninstalls)
    Write-Output ("Services removed: {0}; failed: {1}" -f $stats.RemovedServices, $stats.FailedServices)
    Write-Output ("Scheduled tasks removed: {0}; failed: {1}" -f $stats.RemovedTasks, $stats.FailedTasks)
    Write-Output ("Driver packages removed: {0}; failed: {1}" -f $stats.RemovedDrivers, $stats.FailedDrivers)
    Write-Output ("Folders removed: {0}; failed: {1}" -f $stats.RemovedFolders, $stats.FailedFolders)
    if ($RemoveSupportAssistant) {
        Write-Output ("HP Support Assistant registry keys removed: {0}; failed: {1}" -f $stats.RemovedRegistryKeys, $stats.FailedRegistryKeys)
    }
    if ($BlockReinstall) {
        Write-Output ("Device install blocks added: {0}; failed: {1}" -f $stats.AddedDeviceBlocks, $stats.FailedDeviceBlocks)
        Write-Output ("Device install restriction policy enabled: {0}" -f $stats.EnabledDeviceBlockPolicy)
    }
}
else {
    Write-Output ("Uninstallers would run: {0}" -f $stats.WouldRunUninstalls)
    Write-Output ("Services would remove: {0}" -f $stats.WouldRemoveServices)
    Write-Output ("Scheduled tasks would remove: {0}" -f $stats.WouldRemoveTasks)
    Write-Output ("Driver packages would remove: {0}" -f $stats.WouldRemoveDrivers)
    Write-Output ("Folders would remove: {0}" -f $stats.WouldRemoveFolders)
    if ($RemoveSupportAssistant) {
        Write-Output ("HP Support Assistant registry keys would remove: {0}" -f $stats.WouldRemoveRegistryKeys)
    }
    if ($BlockReinstall) {
        Write-Output ("Device install blocks would add: {0}" -f $stats.WouldAddDeviceBlocks)
        Write-Output ("Device install restriction policy would enable: {0}" -f $stats.WouldEnableDeviceBlockPolicy)
    }
    Write-Output 'No changes made. Re-run with -Delete to remove matched items.'
}
