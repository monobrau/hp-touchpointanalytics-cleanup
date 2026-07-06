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
- **Dry-run by default** — reports findings without changing anything until `-Delete` is used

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
$url = "https://raw.githubusercontent.com/$repo/main/Remove-HPTouchpointAnalytics.ps1?v=1.0.0"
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
$url = "https://raw.githubusercontent.com/$repo/main/Remove-HPTouchpointAnalytics.ps1?v=1.0.0"
$script = (Invoke-WebRequest -Uri $url -UseBasicParsing).Content
& ([ScriptBlock]::Create($script)) -Delete
```

### Windows fallback (if `#!ps` fails)

Use this on **Windows only** when the hashbang is not routed to PowerShell:

```text
#!cmd
#timeout=120000
#maxlength=100000
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; $url = 'https://raw.githubusercontent.com/monobrau/hp-touchpointanalytics-cleanup/main/Remove-HPTouchpointAnalytics.ps1?v=1.0.0'; $script = (Invoke-WebRequest -Uri $url -UseBasicParsing).Content; & ([ScriptBlock]::Create($script)) -Delete }"
```

For dry-run, remove `-Delete` from the end of the `-Command` block.

Output should begin with `=== HP Touchpoint Analytics Removal v1.0.0 ===`.

## Local usage

```powershell
# Report only
.\Remove-HPTouchpointAnalytics.ps1

# Remove matched items (run elevated)
.\Remove-HPTouchpointAnalytics.ps1 -Delete

# Skip the vendor uninstaller or DriverStore package removal
.\Remove-HPTouchpointAnalytics.ps1 -Delete -SkipUninstaller
.\Remove-HPTouchpointAnalytics.ps1 -Delete -SkipDriverPackage
```

## Parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `-Delete` | off | Remove/uninstall matched service, tasks, driver package, and folders |
| `-SkipUninstaller` | off | Do not run `TAInstaller.exe` / the registry uninstall string |
| `-SkipDriverPackage` | off | Do not remove the `hpanalyticscomp.inf` DriverStore package via `pnputil` |

## Example output

```text
=== HP Touchpoint Analytics Removal v1.0.0 ===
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

## Troubleshooting

- **Command times out in SC:** Increase `#timeout=` (milliseconds).
- **Actions report FAILED:** Confirm the session is elevated (Administrator). ScreenConnect sessions
  running as the logged-in user are not elevated by default.
- **Service reappears after a reboot or Windows Update:** HP redelivers this component as a driver
  update. Re-run the script, or block the `SWC\HPAnalytics` device/driver via device installation
  restriction policy to prevent recurrence.
- **`ps: illegal argument`:** The guest is **macOS** (or non-Windows). This script is Windows-only.
- **Output truncated:** Increase `#maxlength=` or run locally and review full output.
- **TLS errors:** The SC one-liner sets TLS 1.2 explicitly; ensure the endpoint can reach GitHub.

## License

MIT — see [LICENSE](LICENSE).
