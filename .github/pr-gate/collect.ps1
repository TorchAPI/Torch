param(
    [Parameter(Mandatory)] [string] $OutDir
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $OutDir | Out-Null

function Get-Lines([string] $path) {
    if (Test-Path $path) { @(Get-Content $path | Where-Object { $_.Trim() } | Sort-Object -Unique) } else { @() }
}

function Skipped([string] $why) { [ordered]@{ status = 'skip'; summary = $why; details = @() } }

$checks = [ordered]@{}

$errors = Get-Lines (Join-Path $OutDir 'msbuild-errors.log')
$warnings = Get-Lines (Join-Path $OutDir 'msbuild-warnings.log')
$checks.build = switch ($env:BUILD_OUTCOME) {
    'success' { [ordered]@{ status = 'pass'; summary = "0 errors, $($warnings.Count) warnings"; details = @() } }
    'failure' { [ordered]@{ status = 'fail'; summary = "$($errors.Count) errors"; details = @($errors | Select-Object -First 30) } }
    default { [ordered]@{ status = 'fail'; summary = 'Did not run: an earlier step (SE download, NuGet restore) failed'; details = @() } }
}

$xml = Join-Path $OutDir 'tests.xml'
if ($env:TESTS_OUTCOME -eq 'skipped' -or -not $env:TESTS_OUTCOME) {
    $checks.tests = Skipped 'Not run because the build failed'
} elseif (-not (Test-Path $xml)) {
    $checks.tests = [ordered]@{ status = 'fail'; summary = 'Test runner produced no results'; details = @() }
} else {
    [xml] $doc = Get-Content $xml -Raw
    $asm = @($doc.assemblies.assembly)
    $total = ($asm | Measure-Object -Property total -Sum).Sum
    $failed = ($asm | Measure-Object -Property failed -Sum).Sum
    $skipped = ($asm | Measure-Object -Property skipped -Sum).Sum
    $details = @()
    foreach ($e in @($doc.SelectNodes('//errors/error'))) {
        $details += "$($e.name): $($e.failure.message)"
    }
    foreach ($t in @($doc.SelectNodes("//test[@result='Fail']"))) {
        $details += "$($t.name)`n  $(($t.failure.message -split "`n" | Select-Object -First 4) -join "`n  ")"
    }
    $ok = $failed -eq 0 -and $details.Count -eq 0 -and $total -gt 0
    $checks.tests = [ordered]@{
        status = if ($ok) { 'pass' } else { 'fail' }
        summary = "$($total - $failed - $skipped)/$total passed" + $(if ($skipped) { ", $skipped skipped" } else { '' })
        details = @($details | Select-Object -First 40)
    }
}

$startupJson = Join-Path $OutDir 'startup.json'
if ($env:STARTUP_OUTCOME -eq 'skipped' -or -not $env:STARTUP_OUTCOME) {
    $checks.startup = Skipped 'Not run because the build failed'
} elseif (-not (Test-Path $startupJson)) {
    $checks.startup = [ordered]@{ status = 'fail'; summary = 'Smoke script crashed before writing results'; details = @() }
} else {
    $s = Get-Content $startupJson -Raw | ConvertFrom-Json
    $checks.startup = [ordered]@{
        status = $s.status
        summary = if ($s.status -eq 'pass') { "World loaded in $($s.loadSeconds)s, no errors, $($s.warnings) warnings" } else { $s.reason }
        details = @($s.errors | Select-Object -First 20)
    }
}

$result = [ordered]@{
    sha = $env:HEAD_SHA
    pr = [int]$env:PR_NUMBER
    runUrl = $env:RUN_URL
    checks = $checks
}
$result | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 (Join-Path $OutDir 'result.json')

$icon = @{ pass = '✅'; fail = '❌'; skip = '⏭️' }
$summary = @('### PR gate', '', '| Check | Result | |', '|---|---|---|')
foreach ($k in $checks.Keys) { $summary += "| $k | $($icon[$checks[$k].status]) $($checks[$k].status) | $($checks[$k].summary) |" }
$summary -join "`n" | Add-Content $env:GITHUB_STEP_SUMMARY

if ($checks.Values | Where-Object { $_.status -eq 'fail' }) { exit 1 }
