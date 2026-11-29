param(
    [Parameter(Mandatory)] [string] $Package,
    [Parameter(Mandatory)] [string] $GameDir,
    [Parameter(Mandatory)] [string] $OutDir,
    [string] $WorkDir = (Join-Path $env:RUNNER_TEMP 'torch-smoke'),
    [string] $AllowList = (Join-Path $PSScriptRoot 'allowed-errors.txt'),
    [int] $TimeoutMinutes = 10,
    [int] $SoakSeconds = 60
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $OutDir | Out-Null
$result = [ordered]@{ status = 'fail'; reason = ''; loadSeconds = $null; errors = @(); warnings = 0; exitCode = $null }

function Read-Shared([string] $path) {
    $stream = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    try { (New-Object IO.StreamReader($stream)).ReadToEnd() } finally { $stream.Dispose() }
}

function Read-TorchLog {
    $files = Get-ChildItem (Join-Path $WorkDir 'Logs') -Filter 'Torch-*.log' -ErrorAction SilentlyContinue | Sort-Object Name
    ($files | ForEach-Object { Read-Shared $_.FullName }) -join "`n"
}

if (Test-Path $WorkDir) { Remove-Item -Recurse -Force $WorkDir }
New-Item -ItemType Directory -Force $WorkDir | Out-Null
Expand-Archive $Package $WorkDir
cmd /c mklink /J (Join-Path $WorkDir 'DedicatedServer64') (Join-Path $GameDir 'DedicatedServer64') | Out-Null
cmd /c mklink /J (Join-Path $WorkDir 'Content') (Join-Path $GameDir 'Content') | Out-Null

$instance = Join-Path $WorkDir 'Instance'
$world = Join-Path $instance 'Saves\Smoke'
New-Item -ItemType Directory -Force (Split-Path $world) | Out-Null
Copy-Item -Recurse (Join-Path $GameDir 'Content\CustomWorlds\Empty World') $world

$esc = [Security.SecurityElement]
@"
<?xml version="1.0"?>
<MyConfigDedicated xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <LoadWorld>$($esc::Escape($world))</LoadWorld>
  <ServerName>Torch PR smoke</ServerName>
  <WorldName>Torch PR smoke</WorldName>
  <IgnoreLastSession>true</IgnoreLastSession>
  <PauseGameWhenEmpty>false</PauseGameWhenEmpty>
</MyConfigDedicated>
"@ | Set-Content -Encoding UTF8 (Join-Path $instance 'SpaceEngineers-Dedicated.cfg')

@"
<?xml version="1.0"?>
<TorchConfig xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <InstancePath>$($esc::Escape($instance))</InstancePath>
  <InstanceName>Smoke</InstanceName>
  <Autostart>true</Autostart>
  <NoGui>true</NoGui>
  <RestartOnCrash>false</RestartOnCrash>
  <GetTorchUpdates>false</GetTorchUpdates>
  <GetPluginUpdates>false</GetPluginUpdates>
  <EnableAnalytics>false</EnableAnalytics>
  <AnalyticsBannerHidden>true</AnalyticsBannerHidden>
</TorchConfig>
"@ | Set-Content -Encoding UTF8 (Join-Path $WorkDir 'Torch.cfg')

$exe = Join-Path $WorkDir 'Torch.Server.exe'
$torchArgs = @('-noupdate', '-nogui', '-autostart', '-instancepath', "`"$instance`"")
$proc = Start-Process $exe -ArgumentList $torchArgs -WorkingDirectory $WorkDir -PassThru `
    -RedirectStandardOutput (Join-Path $OutDir 'startup-stdout.log') -RedirectStandardError (Join-Path $OutDir 'startup-stderr.log')

$null = $proc.Handle
$clock = [Diagnostics.Stopwatch]::StartNew()
$deadline = [TimeSpan]::FromMinutes($TimeoutMinutes)
$loadedAt = $null
try {
    while ($true) {
        Start-Sleep -Seconds 2
        $log = Read-TorchLog
        if ($log -match '(?m)^\S+\s+\[FATAL\]') { $result.reason = 'Torch logged a FATAL error'; break }
        if ($proc.HasExited) {
            $result.exitCode = $proc.ExitCode
            $result.reason = if ($loadedAt) { "Torch exited (code $($proc.ExitCode)) during the ${SoakSeconds}s soak" } else { "Torch exited (code $($proc.ExitCode)) before the world loaded" }
            break
        }
        if (-not $loadedAt -and $log -match 'Loaded torch session for') {
            $loadedAt = $clock.Elapsed
            $result.loadSeconds = [int]$loadedAt.TotalSeconds
            Write-Host "World loaded after $($result.loadSeconds)s, soaking for ${SoakSeconds}s"
        }
        if ($loadedAt -and ($clock.Elapsed - $loadedAt).TotalSeconds -ge $SoakSeconds) { $result.status = 'pass'; break }
        if ($clock.Elapsed -gt $deadline) { $result.reason = "World did not load within $TimeoutMinutes minutes"; break }
    }
}
finally {
    if (-not $proc.HasExited) { taskkill /PID $proc.Id /T /F | Out-Null }
    Start-Sleep -Seconds 2
}

$log = Read-TorchLog
$allow = @()
if (Test-Path $AllowList) {
    $allow = Get-Content $AllowList | Where-Object { $_ -and -not $_.StartsWith('#') }
}
$lines = $log -split "`r?`n"
$entry = '^\S+\s+\[(\w+)\s*\]'
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -notmatch $entry) { continue }
    $level = $Matches[1]
    if ($level -eq 'WARN') { $result.warnings++; continue }
    if ($level -ne 'ERROR' -and $level -ne 'FATAL') { continue }
    $text = $lines[$i]
    for ($j = $i + 1; $j -lt $lines.Count -and $j -le $i + 8 -and $lines[$j] -notmatch $entry; $j++) { $text += "`n" + $lines[$j] }
    if ($allow | Where-Object { $text -match $_ }) { continue }
    $result.errors += $text
}
if ($result.status -eq 'pass' -and $result.errors.Count) {
    $result.status = 'fail'
    $result.reason = "$($result.errors.Count) error(s) logged during startup"
}

Get-ChildItem (Join-Path $WorkDir 'Logs') -File -ErrorAction SilentlyContinue | Copy-Item -Destination $OutDir
$result | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $OutDir 'startup.json')
Write-Host "Startup smoke: $($result.status) $($result.reason)"
if ($result.status -ne 'pass') { exit 1 }
