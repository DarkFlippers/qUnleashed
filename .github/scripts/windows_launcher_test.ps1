# Runs windows/packaging/launcher.cs, the front of the Windows download, over a
# stand-in for the app: what it unpacks, what it reuses, what it puts back when
# something took a file out of the unpacked copy, and the app's own update. Not
# the setup's switches, which windows_smoke_test.ps1 has.
#
# Needs 64-bit Windows and nothing else - csc.exe is part of it. The Windows
# release job runs this before it builds the download; no pull request job is
# on Windows, so run it by hand after a change to the launcher:
#
#   powershell -ExecutionPolicy Bypass -File .github\scripts\windows_launcher_test.ps1
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

$Launcher = Join-Path $PSScriptRoot "..\..\windows\packaging\launcher.cs"
$Work = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed-launcher-test-$PID"
$OldTemp = $env:TEMP, $env:TMP
$Csc = "${env:SystemRoot}\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$script:Failed = 0

function Assert-That([bool]$Holds, [string]$What) {
    if ($Holds) { Write-Host "ok    $What"; return }
    Write-Host "FAIL  $What"
    Get-Content "$Work\temp\qunleashed-launch-error.txt" -ErrorAction SilentlyContinue | Write-Host
    $script:Failed++
}

function Invoke-Csc {
    & $Csc /nologo @args
    if ($LASTEXITCODE -ne 0) { throw "csc.exe failed with exit code $LASTEXITCODE." }
}

# Puts a download together from $Work\payload.zip, as windows.ps1 does. Each
# under a name of its own: one that just ran can still be held.
function New-Download([string]$Path) {
    $marker = [System.Text.Encoding]::ASCII.GetBytes("`r`n__QUNLEASHED_PAYLOAD_BELOW__`r`n")
    [System.IO.File]::WriteAllBytes($Path, [byte[]](
            [System.IO.File]::ReadAllBytes("$Work\stub.exe") + $marker +
            [System.IO.File]::ReadAllBytes("$Work\payload.zip")))
}

# The launcher's exit code, which is the app's. One that shows a box waits for
# somebody to close it, so it is stopped once it has written what the box says:
# the answer is that text.
function Start-Download([string]$Path = "$Work\download.exe", [string[]]$Arguments) {
    $told = "$Work\temp\qunleashed-launch-error.txt"
    Remove-Item $told -ErrorAction SilentlyContinue
    $start = @{ FilePath = $Path; PassThru = $true; WindowStyle = "Hidden" }
    if ($Arguments) { $start.ArgumentList = $Arguments }
    $process = Start-Process @start
    $null = $process.Handle
    foreach ($i in 1..200) {
        if ($process.WaitForExit(100)) { return $process.ExitCode }
        if (Test-Path $told) { break }
    }
    Start-Sleep -Milliseconds 300
    $process.Kill()
    $process.WaitForExit()
    if (Test-Path $told) { return Get-Content $told -Raw }
    return "nothing in 20 seconds"
}

# A payload in which the file named comes a second time, a byte long. It stands
# in for an antivirus: once unpacked, the first is not there as packed.
function Add-Taken([string]$Name) {
    $zip = [System.IO.Compression.ZipFile]::Open("$Work\payload.zip", "Update")
    $entry = $zip.CreateEntry($Name.ToUpper()).Open()
    $entry.WriteByte(0)
    $entry.Dispose()
    $zip.Dispose()
}

try {
    # A folder with no file of its own is an entry of its own in the ZIP.
    New-Item -ItemType Directory -Path "$Work\app\data\packages\deep", "$Work\temp" | Out-Null

    # Stands in for the app: exits with 0 when the files beside it are as
    # packed, and with 5 - Windows' own box, for the real one - when not.
    @'
using System;
using System.IO;
internal static class App
{
    private static int Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        try
        {
            return File.ReadAllText(Path.Combine(dir, "flutter_windows.dll")) == "the engine"
                && File.ReadAllText(Path.Combine(dir, @"data\packages\deep\asset.txt")) == "an asset" ? 0 : 5;
        }
        catch (IOException)
        {
            return 5;
        }
    }
}
'@ | Set-Content "$Work\app.cs" -Encoding ASCII
    Invoke-Csc /target:winexe "/out:$Work\app\qunleashed.exe" "$Work\app.cs"
    [System.IO.File]::WriteAllText("$Work\app\flutter_windows.dll", "the engine")
    [System.IO.File]::WriteAllText("$Work\app\data\packages\deep\asset.txt", "an asset")
    [System.IO.File]::WriteAllText("$Work\app\empty.txt", "")
    [System.IO.File]::WriteAllText("$Work\app\one_tool.dll", "for one tool")

    Compress-Archive -Path "$Work\app\*" -DestinationPath "$Work\payload.zip"
    Invoke-Csc /target:winexe "/out:$Work\stub.exe" /reference:System.IO.Compression.dll `
        /reference:System.IO.Compression.FileSystem.dll $Launcher
    New-Download "$Work\download.exe"

    $env:TEMP = $env:TMP = "$Work\temp"

    Assert-That ((Start-Download) -eq 0) "a first start unpacks the app and runs it"
    $copy = (Get-ChildItem "$Work\temp" -Directory -Filter "qunleashed-self-*").FullName
    if (-not $copy) { throw "No unpacked copy to go on with." }
    $list = "$copy\.qunleashed_payload_extracted"
    Assert-That (-not (Test-Path "$copy\payload.zip")) "and leaves no ZIP behind"

    # A whole copy is not unpacked again: that would write the ZIP here.
    $written = (Get-Item $copy).LastWriteTimeUtc
    Assert-That ((Start-Download) -eq 0) "a second start runs it again"
    Assert-That ((Get-Item $copy).LastWriteTimeUtc -eq $written) "and writes nothing"

    Remove-Item "$copy\flutter_windows.dll"
    [System.IO.File]::WriteAllText("$copy\one_tool.dll", "FOR ONE TOOL")
    Assert-That ((Start-Download) -eq 0) "a library that was removed is put back"
    Assert-That ((Get-Content "$copy\one_tool.dll") -ceq "FOR ONE TOOL") "and a file that is there is not written again"

    Remove-Item "$copy\data" -Recurse
    Assert-That ((Start-Download) -eq 0) "and so is a folder"

    [System.IO.File]::WriteAllText("$copy\flutter_windows.dll", "the eng")
    Assert-That ((Start-Download) -eq 0) "and a file that was cut short"

    # A copy that is running holds its files.
    Remove-Item "$copy\data\packages\deep\asset.txt"
    $held = [System.IO.File]::Open("$copy\flutter_windows.dll", "Open", "Read", "Read")
    try {
        Assert-That ((Start-Download) -eq 0) "while another file of the copy is in use"

        Remove-Item $list
        Remove-Item "$copy\empty.txt"
        Assert-That ((Start-Download) -eq 0) "also when the list of files is gone"
        Assert-That (Test-Path "$copy\empty.txt") "and the rest of the copy is whole again"
    }
    finally {
        $held.Dispose()
    }

    # Without a whole list, a file of the right size can still be a wrong one.
    foreach ($case in @(
            @{ List = $null; What = "a copy that was not finished" },
            @{ List = ""; What = "one with an empty list" },
            @{ List = ((Get-Content $list)[0..1] -join "`n"); What = "and one with a list cut short" })) {
        Remove-Item $list -ErrorAction SilentlyContinue
        if ($null -ne $case.List) { [System.IO.File]::WriteAllText($list, $case.List) }
        [System.IO.File]::WriteAllText("$copy\flutter_windows.dll", "XXXXXXXXXX")
        Assert-That ((Start-Download) -eq 0) "$($case.What) is unpacked from the start"
    }

    # Nothing can be put back, as on a full disk. The app does without the file.
    Remove-Item "$copy\one_tool.dll"
    New-Item -ItemType Directory "$copy\payload.zip" | Out-Null
    Assert-That ((Start-Download) -eq 0) "a repair that fails does not stop the app"
    Remove-Item "$copy\payload.zip"

    # Or only that one cannot.
    $held = [System.IO.File]::Open("$copy\one_tool.dll", "Create", "Write", "None")
    try {
        Remove-Item "$copy\qunleashed.exe"
        Assert-That ((Start-Download) -eq 0) "a file that cannot be put back stops neither the others nor the app"
    }
    finally {
        $held.Dispose()
    }
    Assert-That ((Get-ChildItem "$Work\temp" -Directory).Count -eq 1) "all of that in one folder"

    $ready = "$Work\ready.txt"
    [System.IO.File]::WriteAllText($ready, "")
    Assert-That ((Start-Download -Arguments "--update", "--ready=$ready") -eq 0) "an update starts the app"
    Assert-That ((Get-Content $ready -Raw) -match "ended with code 0") "and tells the updating app how it ended"
    Assert-That ((Get-ChildItem "$Work\temp" -Directory).Count -eq 1) "and removes the folder it ran in"

    Add-Taken "one_tool.dll"
    New-Download "$Work\taken_tool.exe"
    Assert-That ((Start-Download "$Work\taken_tool.exe") -eq 0) "a file taken at once that the app does without stops nothing"

    Add-Taken "flutter_windows.dll"
    New-Download "$Work\taken_engine.exe"
    Assert-That ((Start-Download "$Work\taken_engine.exe") -match "flutter_windows\.dll is missing from ") "one it needs is named in a box"

    # Alone, as the box names the first that is missing.
    $zip = [System.IO.Compression.ZipFile]::Open("$Work\payload.zip", "Update")
    $zip.GetEntry("FLUTTER_WINDOWS.DLL").Delete()
    $zip.GetEntry("ONE_TOOL.DLL").Delete()
    $zip.Dispose()
    Add-Taken "qunleashed.exe"
    New-Download "$Work\taken_app.exe"
    Assert-That ((Start-Download "$Work\taken_app.exe") -match "qunleashed\.exe is missing from ") "and so is the app itself"
}
finally {
    $env:TEMP, $env:TMP = $OldTemp
    Remove-Item $Work -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:Failed) { throw "$($script:Failed) check(s) failed." }
Write-Host "The launcher holds."
