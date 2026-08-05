# HP Touchpoint Analytics Cleanup

PowerShell utility for detecting and removing the HP Touchpoint Analytics (also branded "HP Insights
Analytics") service and client software from Windows endpoints. Designed to run from the
**ConnectWise Control (ScreenConnect) command console** by pulling the script directly from GitHub.

## Background

HP Touchpoint Analytics is a telemetry component HP pushes to many HP endpoints (often silently, via
Windows Update as a "SoftwareComponent" driver package). It runs as `HpTouchpointAnalyticsService` and
is a common source of security alerts because `sc.exe start hptouchpointanalyticsservice` and similar
service-control activity can be flagged by EDR as suspicious process behavior, even though the service
itself is legitimate HP bloatware rather than malware.

## What it does

- Detects the `HpTouchpointAnalyticsService` Windows service (matched by service name or display name)
- Detects the registered **Programs and Features** uninstall entry, if present
- Detects Task Scheduler tasks related to Touchpoint/Insights Analytics
- Detects the published **DriverStore** package (`hpanalyticscomp.inf`) HP uses to deliver the service
- Detects leftover install folders under `Program Files`, `Program Files (x86)`, and `ProgramData`
- Runs the vendor uninstaller (`TAInstaller.exe --uninstall --ignore-deployers`, or the registry
  `UninstallString`/`QuietUninstallString`) when available
- Stops and deletes the service, removes the scheduled tasks, uninstalls the DriverStore package via
  `pnputil`, and removes remaining install folders
- Optionally (`-RemoveSupportAssistant`) also detects and uninstalls **HP Support Assistant** / **HP
  Support Solutions Framework** — the parent application that silently redelivers HP Touchpoint
  Analytics — and cleans up its leftover `HPActiveSupport` registry keys
- Optionally (`-BlockReinstall`) adds Windows Device Installation Restrictions for `SWC\HPAnalytics` and
  `SWC\HPA000C` to block Windows Update redelivery; with `-Delete`, also enables `-RemoveSupportAssistant`
- **Dry-run by default** — reports findings without changing anything until `-Delete` is used

## Why HP Touchpoint Analytics keeps coming back

HP Touchpoint Analytics is typically redelivered by one of two mechanisms:

1. **HP Support Assistant** checking for and silently installing HP software updates
2. **Windows Update**, which can push it as an `SWC\HPAnalytics` "SoftwareComponent" driver package

Running this script without `-RemoveSupportAssistant` removes the current installation but does not
prevent either delivery mechanism from reinstalling it later. Use `-Delete -BlockReinstall` for the
strongest local cleanup (removal, Windows Update device block, and automatic `-RemoveSupportAssistant`).
See [Troubleshooting](#troubleshooting) for manual GPO/Intune options.

## Safety

- Only targets components matching HP Touchpoint Analytics / HP Insights Analytics naming — does not
  touch unrelated HP software (e.g. HP Support Assistant, printer drivers, HP Wolf Security)
- DriverStore package removal uses `pnputil /delete-driver ... /uninstall /force` rather than deleting
  `System32\DriverStore\FileRepository` folders directly, which avoids corrupting the driver store
- Each action (uninstaller, service, task, driver, folder) is attempted independently and reported
  separately, so a failure in one step does not stop the rest of the cleanup from being reported

## Requirements

- **Windows endpoints only** (PowerShell 5.1+)
- Must run **elevated (as Administrator)** to stop/delete the service, run the uninstaller, and remove
  the DriverStore package. Without elevation the script still reports findings but actions will fail.
- Outbound HTTPS to `raw.githubusercontent.com`
- HP frequently reinstalls this component via Windows Update (`SWC\HPAnalytics` software component). This
  script removes what is present at run time; consider blocking that device/driver via Windows Update
  device installation restrictions or WSUS/Intune driver exclusion policies if you need to prevent
  reinstallation.

## ScreenConnect command console (Windows)

The SC command tab runs in `cmd` by default with a 10-second timeout. Use hashbang modifiers so
PowerShell runs with enough time and output space.

Replace `monobrau/hp-touchpointanalytics-cleanup` if you fork or rename the repository.

Use `ScriptBlock` invocation so `-Delete` binds correctly. Add a cache-buster query string so endpoints
do not run a stale cached copy from GitHub CDN.

### Dry-run (recommended first)

```powershell
#!ps
#timeout=120000
#maxlength=100000
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$repo = 'monobrau/hp-touchpointanalytics-cleanup'
$url = "https://raw.githubusercontent.com/$repo/main/Remove-HPTouchpointAnalytics.ps1?v=1.2.0"
$script = (Invoke-WebRequest -Uri $url -UseBasicParsing).Content
& ([ScriptBlock]::Create($script))
```

### Delete matched items

```powershell
#!ps
#timeout=120000
#maxlength=100000
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$repo = 'monobrau/hp-touchpointanalytics-cleanup'
$url = "https://raw.githubusercontent.com/$repo/main/Remove-HPTouchpointAnalytics.ps1?v=1.2.0"
$script = (Invoke-WebRequest -Uri $url -UseBasicParsing).Content
& ([ScriptBlock]::Create($script)) -Delete
```

### Windows fallback (if `#!ps` fails)

Use this on **Windows only** when the hashbang is not routed to PowerShell:

```text
#!cmd
#timeout=120000
#maxlength=100000
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; $url = 'https://raw.githubusercontent.com/monobrau/hp-touchpointanalytics-cleanup/main/Remove-HPTouchpointAnalytics.ps1?v=1.1.0'; $script = (Invoke-WebRequest -Uri $url -UseBasicParsing).Content; & ([ScriptBlock]::Create($script)) -Delete }"
```

For dry-run, remove `-Delete` from the end of the `-Command` block.

Output should begin with `=== HP Touchpoint Analytics Removal v1.2.0 ===`.

## Local usage

```powershell
# Report only
.\Remove-HPTouchpointAnalytics.ps1

# Remove matched items (run elevated)
.\Remove-HPTouchpointAnalytics.ps1 -Delete

# Skip the vendor uninstaller or DriverStore package removal
.\Remove-HPTouchpointAnalytics.ps1 -Delete -SkipUninstaller
.\Remove-HPTouchpointAnalytics.ps1 -Delete -SkipDriverPackage

# Also remove HP Support Assistant to stop it from redelivering Touchpoint Analytics
.\Remove-HPTouchpointAnalytics.ps1 -Delete -RemoveSupportAssistant

# Remove, block Windows Update redelivery, and auto-enable -RemoveSupportAssistant
.\Remove-HPTouchpointAnalytics.ps1 -Delete -BlockReinstall
```

## Parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `-Delete` | off | Remove/uninstall matched service, tasks, driver package, and folders |
| `-SkipUninstaller` | off | Do not run `TAInstaller.exe` / the registry uninstall string |
| `-SkipDriverPackage` | off | Do not remove the `hpanalyticscomp.inf` DriverStore package via `pnputil` |
| `-RemoveSupportAssistant` | off | Also uninstall HP Support Assistant / HP Support Solutions Framework and clean up its leftover registry keys |
| `-BlockReinstall` | off | Block `SWC\HPAnalytics` / `SWC\HPA000C` via Device Installation Restrictions; with `-Delete`, also enables `-RemoveSupportAssistant` |

## Example output

```text
=== HP Touchpoint Analytics Removal v1.2.0 ===
Mode: DRY-RUN
Running as Administrator: True

Services found: 1
Uninstall entries found: 1
Scheduled tasks found: 1
DriverStore packages found: 1
Install folders found: 2

[Uninstaller] WOULD RUN : HP Touchpoint Analytics Client (C:\Program Files\HP\HP Touchpoint Analytics Client\TAInstaller.exe --uninstall --ignore-deployers --show-ui)
[Service] WOULD STOP/DELETE : HpTouchpointAnalyticsService (HP Touchpoint Analytics, state Running)
[ScheduledTask] WOULD REMOVE : \HP\HP Touchpoint Analytics Client
[Driver] WOULD REMOVE : oem123.inf (hpanalyticscomp.inf)
[Folder] WOULD REMOVE : C:\Program Files\HP\HP Touchpoint Analytics Client
[Folder] WOULD REMOVE : C:\ProgramData\HP\HP Touchpoint Analytics Client

=== Summary ===
Uninstallers would run: 1
Services would remove: 1
Scheduled tasks would remove: 1
Driver packages would remove: 1
Folders would remove: 2
No changes made. Re-run with -Delete to remove matched items.
```

With `-RemoveSupportAssistant`, findings also include lines like:

```text
[Uninstaller] WOULD RUN : HP Support Assistant (C:\Program Files (x86)\HP\HP Support Framework\UninstallHPSA.exe /s /v/qn UninstallKeepPreferences=FALSE)
[RegistryKey] WOULD REMOVE : HKLM:\SOFTWARE\WOW6432Node\HP\HPActiveSupport
```

## Troubleshooting

- **Command times out in SC:** Increase `#timeout=` (milliseconds).
- **Actions report FAILED:** Confirm the session is elevated (Administrator). ScreenConnect sessions
  running as the logged-in user are not elevated by default.
- **Service reappears after a reboot, Windows Update, or HP Support Assistant check:** Re-run with
  `-Delete -BlockReinstall`. If HP Support Assistant is not installed and it still reappears, HP is
  delivering it as a driver via Windows Update; the script's `-BlockReinstall` sets local Device
  Installation Restrictions, or block the `SWC\HPAnalytics` device ID via GPO/Intune fleet-wide.
- **`ps: illegal argument`:** The guest is **macOS** (or non-Windows). This script is Windows-only.
- **Output truncated:** Increase `#maxlength=` or run locally and review full output.
- **TLS errors:** The SC one-liner sets TLS 1.2 explicitly; ensure the endpoint can reach GitHub.

## License

MIT — see [LICENSE](LICENSE).
