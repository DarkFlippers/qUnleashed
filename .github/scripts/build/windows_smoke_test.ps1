param(
    # The download to test. Defaults to the one windows.ps1 left in dist\.
    [string]$Download
)

# Installs, reinstalls and uninstalls the Windows download the way the app's
# own update and winget run it - silently, through the download's switches,
# which it hands to the setup it carries - and checks what each step left on
# the machine. Then installs again and uninstalls the way the app's uninstall
# window does, with its list of data to delete. Run by the release job right after windows.ps1, on a runner
# where nothing is installed, before anything is uploaded: every installed
# copy updates itself by running this file, so one that cannot install is
# worse than none.
#
# Not run on a developer's machine unless asked: it installs into, and then
# removes, the same %LOCALAPPDATA%\Programs\qUnleashed a real install uses,
# and deletes from the same %APPDATA% folder the app keeps its settings in.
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
# Where the app keeps its settings: `getApplicationSupportDirectory`, from the
# company and product names in windows/runner/Runner.rc.
$SupportDir = Join-Path $env:APPDATA "com.darkflippers\qUnleashed"
$ShareDir = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed_share"

if ((Test-Path $UninstallKey) -or (Test-Path (Join-Path $InstallDir "qunleashed.exe"))) {
    throw "qUnleashed is already installed here, so this test would prove nothing and then uninstall it. Run it on a machine without one."
}
if ((Test-Path $SupportDir) -or (Test-Path $ShareDir)) {
    throw "qUnleashed has left data on this machine, which this test would delete. Run it on a machine without any."
}
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

# Runs [File] silently with its log at [Log], waits, and fails on a non-zero
# exit code. Through Process rather than Start-Process: -PassThru can report
# no exit code at all, and -Wait waits for every process the child started,
# which after an update includes the app.
function Invoke-Silently([string]$Step, [string]$File, [string]$Log, [string]$Switches = "/VERYSILENT") {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $File
    $info.Arguments = "$Switches /SUPPRESSMSGBOXES /NORESTART `"/LOG=$Log`""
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

# The uninstaller copies itself to %TEMP% and lets the copy do the work, so
# its own exit says little: what it removed is polled for instead.
function Assert-Uninstalled([string]$Step) {
    $deadline = (Get-Date).AddMinutes(2)
    while (((Test-Path $UninstallKey) -or (Test-Path (Join-Path $InstallDir "qunleashed.exe"))) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
    }
    if (Test-Path $UninstallKey) {
        throw "${Step}: the uninstall entry is still there."
    }
    if (Test-Path (Join-Path $InstallDir "qunleashed.exe")) {
        throw "${Step}: qunleashed.exe is still in $InstallDir."
    }
    if (Test-Path $Shortcut) {
        throw "${Step}: the Start menu shortcut is still there."
    }
    Write-Host "${Step}: removed."
}

# Settings and cache as the app leaves them, one folder named in Cyrillic
# because the list is read as UTF-8, and the user's own files where they go
# when Documents will not open: inside the support folder, which is why the
# app lists that folder by what is in it.
$Settings = Join-Path $SupportDir "shared_preferences.json"
$Cache = Join-Path $SupportDir "http_cache"
# A Cyrillic name, spelled by code point: Windows PowerShell reads a script
# with no byte order mark in the ANSI code page, so this one stays ASCII.
$Named = Join-Path $SupportDir (-join @([char]0x043A, [char]0x0435, [char]0x0448))
$UserFile = Join-Path $SupportDir "qUnleashed\keep.txt"
$Shared = Join-Path $ShareDir "shared.txt"
function New-AppData {
    foreach ($file in @($Settings, (Join-Path $Cache "entry"), (Join-Path $Named "entry"), $UserFile, $Shared)) {
        New-Item -ItemType File -Force -Path $file | Out-Null
    }
}
function Assert-Present([string]$Step, [string[]]$Paths) {
    foreach ($path in $Paths) {
        if (-not (Test-Path -LiteralPath $path)) {
            throw "${Step}: $path is gone."
        }
    }
}

try {
    Invoke-Silently "Install" $Download (Join-Path $LogDir "install.log")
    Assert-Installed "Install"

    # Over itself, as an update to the same version and as winget's repair.
    Invoke-Silently "Reinstall" $Download (Join-Path $LogDir "reinstall.log")
    Assert-Installed "Reinstall"

    # Silent, as winget and scripts run it: nothing is asked, and the app's
    # data stays.
    New-AppData
    Invoke-Silently "Uninstall" (Join-Path $InstallDir "unins000.exe") (Join-Path $LogDir "uninstall.log")
    Assert-Uninstalled "Uninstall"
    Assert-Present "Uninstall" @($Settings, $Cache, $Named, $UserFile, $Shared)
    Write-Host "Uninstall: the data stayed."

    # As the app's uninstall window runs it with "Also delete its settings and
    # cache" ticked - lib/services/windows_setup/uninstall.dart - less the
    # /WAITPID, since no app is running to wait for: the list in UTF-8 with a
    # byte order mark, one path a line. The user's own files are not on it.
    Invoke-Silently "Install again" $Download (Join-Path $LogDir "install-again.log")
    Assert-Installed "Install again"
    $list = Join-Path $LogDir "delete.txt"
    [System.IO.File]::WriteAllText($list, (@($Settings, $Cache, $Named, $ShareDir) -join "`r`n"), (New-Object System.Text.UTF8Encoding $true))
    Invoke-Silently "Uninstall from the app" (Join-Path $InstallDir "unins000.exe") (Join-Path $LogDir "uninstall-from-app.log") "/FROMAPP=1 /SILENT `"/DELETEDATA=$list`""
    Assert-Uninstalled "Uninstall from the app"
    $deadline = (Get-Date).AddMinutes(1)
    while ((Test-Path -LiteralPath $list) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
    }
    foreach ($path in @($Settings, $Cache, $Named, $ShareDir, $list)) {
        if (Test-Path -LiteralPath $path) {
            throw "Uninstall from the app: $path is still there."
        }
    }
    Assert-Present "Uninstall from the app" @($UserFile)
    Write-Host "Uninstall from the app: deleted what it was told to, and kept the user's files."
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
    Remove-Item -Recurse -Force $SupportDir -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $ShareDir -ErrorAction SilentlyContinue
}
