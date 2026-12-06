param(
    # The download to test. Defaults to the one windows.ps1 left in dist\.
    [string]$Download
)

# Installs, reinstalls and uninstalls the Windows download the way the app's
# own update and winget run it - silently, through the download's switches,
# which it hands to the setup it carries - and checks what each step left on
# the machine. Run by the release job right after windows.ps1, on a runner
# where nothing is installed, before anything is uploaded: every installed
# copy updates itself by running this file, so one that cannot install is
# worse than none.
#
# Not run on a developer's machine unless asked: it installs into, and then
# removes, the same %LOCALAPPDATA%\Programs\qUnleashed a real install uses.
# docs/adr/0018-windows-installer-and-app-updates.md has the decisions.

$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
if ([string]::IsNullOrWhiteSpace($Download)) {
    $found = @(Get-ChildItem -Path (Join-Path $RootDir "dist") -Filter "qunleashed_*_windows_x64.exe")
    if ($found.Count -ne 1) {
        throw "Expected one qunleashed_*_windows_x64.exe in dist\, found $($found.Count)."
    }
    $Download = $found[0].FullName
}
$name = [System.IO.Path]::GetFileName($Download)
if ($name -notmatch '^qunleashed_(.+)_windows_x64\.exe$') {
    throw "$name is not named like the Windows download."
}
$Version = $Matches[1]

# `AppId` in qunleashed.iss, which names the uninstall entry.
$UninstallKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{99F01904-4626-4F6C-8C8B-59D47FD05AF7}_is1"
$InstallDir = Join-Path $env:LOCALAPPDATA "Programs\qUnleashed"
$Shortcut = Join-Path ([Environment]::GetFolderPath("Programs")) "qUnleashed.lnk"
$LogDir = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed-smoke-$PID"
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

if ((Test-Path $UninstallKey) -or (Test-Path (Join-Path $InstallDir "qunleashed.exe"))) {
    throw "qUnleashed is already installed here, so this test would prove nothing and then uninstall it. Run it on a machine without one."
}

# Runs [File] silently with its log at [Log], waits, and fails on a non-zero
# exit code. Through Process rather than Start-Process: -PassThru can report
# no exit code at all, and -Wait waits for every process the child started,
# which after an update includes the app.
function Invoke-Silently([string]$Step, [string]$File, [string]$Log) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $File
    $info.Arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART `"/LOG=$Log`""
    $info.UseShellExecute = $false
    $process = [System.Diagnostics.Process]::Start($info)
    if (-not $process.WaitForExit(300000)) {
        $process.Kill()
        throw "${Step}: still running after five minutes."
    }
    if ($process.ExitCode -ne 0) {
        throw "${Step}: exit code $($process.ExitCode)."
    }
}

function Assert-Installed([string]$Step) {
    # The executable, the snapshot without which it exits with no window, the
    # engine, the MSVC runtime, the marker that lets it update itself, and the
    # uninstaller.
    foreach ($file in @("qunleashed.exe", "data\app.so", "flutter_windows.dll", "vcruntime140.dll", ".qunleashed-installation", "unins000.exe")) {
        if (-not (Test-Path (Join-Path $InstallDir $file))) {
            throw "${Step}: no $file in $InstallDir."
        }
    }
    # The setup is the download's, not the app's: installed, it would only be
    # dead weight in every update.
    foreach ($unwanted in @("setup.exe", "*.pdb")) {
        $extra = @(Get-ChildItem -Path $InstallDir -Filter $unwanted -Recurse -Force)
        if ($extra.Count -gt 0) {
            throw "${Step}: $($extra[0].FullName) was installed."
        }
    }
    if (-not (Test-Path $Shortcut)) {
        throw "${Step}: no Start menu shortcut at $Shortcut."
    }
    if (-not (Test-Path $UninstallKey)) {
        throw "${Step}: no uninstall entry at $UninstallKey."
    }
    $entry = Get-ItemProperty -Path $UninstallKey
    if ($entry.DisplayVersion -ne $Version) {
        throw "${Step}: the uninstall entry says $($entry.DisplayVersion), the download is $Version."
    }
    if ($entry.UninstallString -notlike "*unins000.exe*") {
        throw "${Step}: the uninstall entry runs $($entry.UninstallString)."
    }
    Write-Host "${Step}: installed $Version in $InstallDir."
}

try {
    Invoke-Silently "Install" $Download (Join-Path $LogDir "install.log")
    Assert-Installed "Install"

    # Over itself, as an update to the same version and as winget's repair.
    Invoke-Silently "Reinstall" $Download (Join-Path $LogDir "reinstall.log")
    Assert-Installed "Reinstall"

    # The uninstaller copies itself to %TEMP% and lets the copy do the work,
    # so its own exit says little: what it removed is polled for instead.
    Invoke-Silently "Uninstall" (Join-Path $InstallDir "unins000.exe") (Join-Path $LogDir "uninstall.log")
    $deadline = (Get-Date).AddMinutes(2)
    while (((Test-Path $UninstallKey) -or (Test-Path (Join-Path $InstallDir "qunleashed.exe"))) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
    }
    if (Test-Path $UninstallKey) {
        throw "Uninstall: the uninstall entry is still there."
    }
    if (Test-Path (Join-Path $InstallDir "qunleashed.exe")) {
        throw "Uninstall: qunleashed.exe is still in $InstallDir."
    }
    if (Test-Path $Shortcut) {
        throw "Uninstall: the Start menu shortcut is still there."
    }
    Write-Host "Uninstall: removed."
}
catch {
    # The setup and the uninstaller run with no window, so their logs are the
    # only account of what they did.
    foreach ($log in @(Get-ChildItem -Path $LogDir -Filter "*.log" -ErrorAction SilentlyContinue)) {
        Write-Host "::group::$($log.Name)"
        Get-Content -Path $log.FullName -Tail 60 | Write-Host
        Write-Host "::endgroup::"
    }
    throw
}
finally {
    Remove-Item -Recurse -Force $LogDir -ErrorAction SilentlyContinue
}
