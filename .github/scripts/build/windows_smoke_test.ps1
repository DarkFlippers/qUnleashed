param(
    # The download to test. Defaults to the one windows.ps1 left in dist\.
    [string]$Download
)

# Installs, reinstalls and uninstalls the Windows download silently, through
# the download's switches, which it hands to the setup it carries - the way
# winget runs it, and for the reinstall with the app's own update's
# /CLOSEAPPLICATIONS and /WAITPID as well, less /RELAUNCH, which would start
# the app on a runner with no one to close it. Then installs again and
# uninstalls the way the app's uninstall window does, with its list of data to
# delete. Checks what each step left on the machine, and that each wrote its
# log where it was told to: in a folder whose name has a space and Cyrillic in
# it, as a profile's often does, which the download has to pass on intact. Run
# by the release job right after windows.ps1, on a runner where nothing is
# installed, before anything is uploaded: every installed copy updates itself
# by running this file, so one that cannot install is worse than none.
#
# Not covered here, and by hand only: an uninstall started from Windows, which
# hands over to the app's window (InitializeUninstall); the app's own update,
# which the download runs through the app's window (--update), and of which
# windows_launcher_test.ps1 has only the download's part; and /RELAUNCH.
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
# "smoke test" with a space, then a Cyrillic word, spelled by code point:
# Windows PowerShell reads a script with no byte order mark in the ANSI code
# page, so this one stays ASCII.
$Cyrillic = -join @([char]0x0442, [char]0x0435, [char]0x0441, [char]0x0442)
$LogDir = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed smoke $Cyrillic $PID"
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

# That [Log] was written where it was asked for, which is the download passing
# the path on whole. An uninstaller's copy writes it a moment after the
# uninstaller itself has exited, so it is waited for.
function Assert-Logged([string]$Step, [string]$Log) {
    $deadline = (Get-Date).AddMinutes(1)
    while (-not (Test-Path -LiteralPath $Log) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
    }
    if (-not (Test-Path -LiteralPath $Log)) {
        throw "${Step}: no log at $Log."
    }
}

# The pid of a process that has exited, for a /WAITPID with nothing to wait
# for: the app's own update always names one, and it may be gone already.
function Get-GonePid {
    $gone = Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "exit" -WindowStyle Hidden -PassThru
    $gone.WaitForExit()
    return $gone.Id
}

function Assert-Installed([string]$Step) {
    # The executable, the snapshot without which it exits with no window, the
    # engine, the MSVC runtime, crash reporting, the marker that lets it update
    # itself, and the uninstaller. sentry.dll is named because nothing else
    # would miss it: the executable does not import it - the Dart side opens
    # it at run time - so an install without it starts and reports no crash
    # (#846).
    foreach ($file in @("qunleashed.exe", "data\app.so", "flutter_windows.dll", "vcruntime140.dll", "sentry.dll", ".qunleashed-installation", "unins000.exe")) {
        if (-not (Test-Path (Join-Path $InstallDir $file))) {
            throw "${Step}: no $file in $InstallDir."
        }
    }
    # The setup is the download's, not the app's: installed, it would only be
    # dead weight in every update. dartjni.dll is `jni`'s desktop library,
    # which nothing in the app loads and which needs a Java install to load at
    # all; windows/CMakeLists.txt keeps the build from making it (#847).
    foreach ($unwanted in @("*setup.exe", "*.pdb", "dartjni.dll")) {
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
    # The folder too: anything holding it - a process started in it - leaves
    # it behind, empty.
    $deadline = (Get-Date).AddSeconds(30)
    while ((Test-Path $InstallDir) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
    }
    if (Test-Path $InstallDir) {
        throw "${Step}: $InstallDir is still there."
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
# What the notification plugin writes on a start of the app, which this test
# never starts: the [Registry] section of qunleashed.iss.
$NotificationKeys = @(
    "HKCU:\Software\Classes\AppUserModelId\com.darkflippers.qunleashed",
    "HKCU:\Software\Classes\CLSID\{d3b5f2a1-7c4e-4b9a-9f1e-2a6c8d0e4f71}",
    "HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications\Backup\com.darkflippers.qunleashed"
)
function New-NotificationKeys {
    foreach ($key in $NotificationKeys) {
        # With a key inside, as LocalServer32 is in the second.
        New-Item -Force -Path "$key\LocalServer32" -Value "smoke test" | Out-Null
    }
}
function Assert-NoNotificationKeys([string]$Step) {
    foreach ($key in $NotificationKeys) {
        if (Test-Path -LiteralPath $key) {
            throw "${Step}: $key is still in the registry."
        }
    }
}
# The [Registry] section's file types. One the app becomes the default for, and
# one it is only offered for.
function Test-Offered([string]$Extension) {
    $key = "HKCU:\Software\Classes\.$Extension\OpenWithProgids"
    return (Test-Path -LiteralPath $key) -and
        ((Get-Item -LiteralPath $key).GetValueNames() -contains "qUnleashed.$Extension")
}
function Assert-FileTypes([string]$Step) {
    foreach ($extension in @("nfc", "sub")) {
        if (-not (Test-Offered $extension)) {
            throw "${Step}: the app is not offered for .$extension."
        }
        $command = (Get-Item -LiteralPath "HKCU:\Software\Classes\qUnleashed.$extension\shell\open\command").GetValue("")
        $expected = "`"$(Join-Path $InstallDir "qunleashed.exe")`" `"%1`""
        if ($command -ne $expected) {
            throw "${Step}: .$extension opens with $command."
        }
    }
    if ((Get-Item -LiteralPath "HKCU:\Software\Classes\.nfc").GetValue("") -ne "qUnleashed.nfc") {
        throw "${Step}: the app is not the default for .nfc."
    }
    $sub = Get-Item -LiteralPath "HKCU:\Software\Classes\.sub"
    if ($sub.GetValue("") -eq "qUnleashed.sub") {
        throw "${Step}: the app took .sub, which is a subtitle too."
    }
}
function Assert-NoFileTypes([string]$Step) {
    foreach ($extension in @("nfc", "sub")) {
        if ((Test-Offered $extension) -or (Test-Path -LiteralPath "HKCU:\Software\Classes\qUnleashed.$extension")) {
            throw "${Step}: .$extension is still registered."
        }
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
    $log = Join-Path $LogDir "install.log"
    Invoke-Silently "Install" $Download $log
    Assert-Logged "Install" $log
    Assert-Installed "Install"
    Assert-NoNotificationKeys "Install"
    Assert-FileTypes "Install"

    # Over itself, as an update to the same version and as winget's repair.
    $log = Join-Path $LogDir "reinstall.log"
    Invoke-Silently "Reinstall" $Download $log "/VERYSILENT /CLOSEAPPLICATIONS /WAITPID=$(Get-GonePid)"
    Assert-Logged "Reinstall" $log
    Assert-Installed "Reinstall"

    # Silent, as winget and scripts run it: nothing is asked, and the app's
    # data stays.
    New-AppData
    New-NotificationKeys
    $log = Join-Path $LogDir "uninstall.log"
    Invoke-Silently "Uninstall" (Join-Path $InstallDir "unins000.exe") $log
    Assert-Uninstalled "Uninstall"
    Assert-Logged "Uninstall" $log
    Assert-NoNotificationKeys "Uninstall"
    Assert-NoFileTypes "Uninstall"
    Assert-Present "Uninstall" @($Settings, $Cache, $Named, $UserFile, $Shared)
    Write-Host "Uninstall: the data stayed."

    # As the app's uninstall window runs it with "Also delete its settings and
    # cache" ticked - lib/services/windows_setup/uninstall.dart - with a
    # /WAITPID for an app that has already gone: the list in UTF-8 with a
    # byte order mark, one path a line. The list is written here by hand; that
    # the app's own never names the user's files is test/windows_uninstall_test.dart.
    $log = Join-Path $LogDir "install-again.log"
    Invoke-Silently "Install again" $Download $log
    Assert-Logged "Install again" $log
    Assert-Installed "Install again"
    $list = Join-Path $LogDir "delete.txt"
    [System.IO.File]::WriteAllText($list, (@($Settings, $Cache, $Named, $ShareDir) -join "`r`n"), (New-Object System.Text.UTF8Encoding $true))
    $log = Join-Path $LogDir "uninstall-from-app.log"
    Invoke-Silently "Uninstall from the app" (Join-Path $InstallDir "unins000.exe") $log "/FROMAPP=1 /SILENT /WAITPID=$(Get-GonePid) `"/DELETEDATA=$list`""
    Assert-Uninstalled "Uninstall from the app"
    Assert-Logged "Uninstall from the app" $log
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
