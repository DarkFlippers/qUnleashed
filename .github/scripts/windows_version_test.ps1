# Checks that build/windows.ps1 reads pubspec's version by the rule
# pubspec_version.sh has, which it cannot run (#39). The cases are the ones in
# pubspec_version_test.sh: a new one goes into both.
#
# Runs a copy of the script, which stops where it looks for Flutter: it is
# given one that is not there. `scripts-windows` in ci.yml runs this. By hand:
#
#   powershell -ExecutionPolicy Bypass -File .github\scripts\windows_version_test.ps1
$ErrorActionPreference = "Stop"

$Work = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed-version-test-$PID"
$Copy = "$Work\.github\scripts\build\windows.ps1"
$NoFlutter = "$Work\no-flutter"
$script:Failed = 0

# What windows.ps1 names its files after, or why it stopped before it knew.
function Read-Version([string]$Pubspec) {
    [System.IO.File]::WriteAllText("$Work\pubspec.yaml", "name: qunleashed`n$Pubspec`n")
    $VersionName = $null
    try { . $Copy -FlutterBin $NoFlutter } catch { $stopped = "$_" }
    if ($stopped -eq "Flutter executable not found: $NoFlutter") { return $VersionName }
    return "refused: $stopped"
}

function Assert-Reads([string]$Pubspec, [string]$Want) {
    $got = Read-Version $Pubspec
    $line = $Pubspec -replace "`r", '\r' -replace "`n", '\n'
    if ($got -ceq $Want) { Write-Host "ok    '$line' -> $got"; return }
    Write-Host "FAIL  '$line' -> '$got' (want '$Want')"
    $script:Failed++
}

$saved = $env:QUNLEASHED_ASSET_VERSION, $env:QUNLEASHED_VERSION_NAME
try {
    New-Item -ItemType Directory -Force (Split-Path $Copy) | Out-Null
    Copy-Item (Join-Path $PSScriptRoot "build\windows.ps1") $Copy
    $env:QUNLEASHED_ASSET_VERSION = $null
    $env:QUNLEASHED_VERSION_NAME = $null

    Assert-Reads "version: 0.20.1" "0.20.1"
    Assert-Reads "version: 0.10.11" "0.10.11"
    Assert-Reads "version: 0.20.1+108370" "0.20.1"
    Assert-Reads "version: 0.20.1 # the next" "0.20.1"
    Assert-Reads "version:0.20.1" "0.20.1"
    Assert-Reads "version: 0.20.1`r" "0.20.1"
    Assert-Reads "version: 01.08.09" "1.8.9"
    Assert-Reads "version: 0.010.0" "0.10.0"
    Assert-Reads "version: 0.20.1`nversion: 9.9.9" "0.20.1"
    Assert-Reads "x:`n  version: 9.9.9`n# version: 8.8.8`nversion: 0.20.1" "0.20.1"

    $refused = "refused: pubspec.yaml version must be major.minor.patch, not '{0}'."
    Assert-Reads "x: y" ($refused -f "")
    foreach ($line in "version:", "version: 0.20", "version: 0.20.1.2", "version: 0.20.1-rc1",
        'version: "0.20.1"', "version: 0.20.1~x") {
        Assert-Reads $line ($refused -f $line)
    }
    Assert-Reads "Version: 0.20.1" ($refused -f "")
    Assert-Reads "version: 0.20`nversion: 0.20.1" ($refused -f "version: 0.20")

    # What CI sets comes before pubspec, the asset version first.
    $env:QUNLEASHED_VERSION_NAME = "0.21.0"
    Assert-Reads "version: 0.20.1" "0.21.0"
    $env:QUNLEASHED_ASSET_VERSION = "0.21.0-dev.110010"
    Assert-Reads "version: 0.20.1" "0.21.0-dev.110010"
} finally {
    $env:QUNLEASHED_ASSET_VERSION, $env:QUNLEASHED_VERSION_NAME = $saved
    Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}

if ($script:Failed) { throw "$($script:Failed) check(s) failed." }
Write-Host "All windows.ps1 version checks passed."
