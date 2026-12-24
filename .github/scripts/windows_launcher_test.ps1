# Runs windows/packaging/launcher.cs, the front of the Windows download, over a
# stand-in for the app: what it unpacks, what it reuses, and what it puts back
# when something took a file out of the unpacked copy.
#
# Needs Windows and nothing else - csc.exe is part of it. The Windows release
# job runs this before it builds the download; no pull request job is on
# Windows, so run it by hand after a change to the launcher:
#
#   powershell -File .github\scripts\windows_launcher_test.ps1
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
    $script:Failed++
}

function Invoke-Csc {
    & $Csc /nologo @args
    if ($LASTEXITCODE -ne 0) { throw "csc.exe failed with exit code $LASTEXITCODE." }
}

# Puts a download together from $Work\payload.zip, as windows.ps1 does.
function New-Download([string]$Path) {
    $marker = [System.Text.Encoding]::ASCII.GetBytes("`r`n__QUNLEASHED_PAYLOAD_BELOW__`r`n")
    [System.IO.File]::WriteAllBytes($Path, [byte[]](
            [System.IO.File]::ReadAllBytes("$Work\stub.exe") + $marker +
            [System.IO.File]::ReadAllBytes("$Work\payload.zip")))
}

# The launcher's exit code, which is the app's. A launcher that shows a box
# waits for somebody to close it, so one still running is stopped: null.
function Start-Download([string]$Path = "$Work\download.exe", [int]$Seconds = 20) {
    $process = Start-Process $Path -PassThru -WindowStyle Hidden
    $null = $process.Handle
    if (-not $process.WaitForExit($Seconds * 1000)) {
        $process.Kill()
        return $null
    }
    return $process.ExitCode
}

try {
    New-Item -ItemType Directory -Path "$Work\app\data\deep", "$Work\temp" | Out-Null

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
                && File.ReadAllText(Path.Combine(dir, @"data\deep\asset.txt")) == "an asset" ? 0 : 5;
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
    [System.IO.File]::WriteAllText("$Work\app\data\deep\asset.txt", "an asset")
    [System.IO.File]::WriteAllText("$Work\app\empty.txt", "")

    Compress-Archive -Path "$Work\app\*" -DestinationPath "$Work\payload.zip"
    Invoke-Csc /target:winexe "/out:$Work\stub.exe" /reference:System.IO.Compression.dll `
        /reference:System.IO.Compression.FileSystem.dll $Launcher
    New-Download "$Work\download.exe"

    $env:TEMP = $env:TMP = "$Work\temp"

    Assert-That ((Start-Download) -eq 0) "a first start unpacks the app and runs it"
    $copy = (Get-ChildItem "$Work\temp" -Directory -Filter "qunleashed-self-*").FullName
    Assert-That (-not (Test-Path "$copy\payload.zip")) "and leaves no ZIP behind"

    Set-Content "$copy\kept.txt" "kept"
    Assert-That ((Start-Download) -eq 0) "a second start runs it again"
    Assert-That (Test-Path "$copy\kept.txt") "from the same copy"

    Remove-Item "$copy\flutter_windows.dll"
    Assert-That ((Start-Download) -eq 0) "a library that was removed is put back"

    Remove-Item "$copy\data" -Recurse
    Assert-That ((Start-Download) -eq 0) "and so is a folder"

    [System.IO.File]::WriteAllText("$copy\flutter_windows.dll", "the eng")
    Assert-That ((Start-Download) -eq 0) "and a file that was cut short"

    Remove-Item "$copy\qunleashed.exe"
    Assert-That ((Start-Download) -eq 0) "and the app itself"

    # A copy that is running keeps its files, and a whole one is not written to.
    Remove-Item "$copy\data\deep\asset.txt"
    $held = [System.IO.File]::Open("$copy\flutter_windows.dll", "Open", "Read", "Read")
    try {
        Assert-That ((Start-Download) -eq 0) "while another file of the copy is in use"
    }
    finally {
        $held.Dispose()
    }

    # Unpacking that did not finish leaves files nobody can vouch for.
    Remove-Item "$copy\.qunleashed_payload_extracted"
    [System.IO.File]::WriteAllText("$copy\flutter_windows.dll", "XXXXXXXXXX")
    Assert-That ((Start-Download) -eq 0) "a copy that was not finished is unpacked from the start"

    [System.IO.File]::WriteAllText("$copy\.qunleashed_payload_extracted", "")
    Remove-Item "$copy\flutter_windows.dll"
    Assert-That ((Start-Download) -eq 0) "and so is one whose list of files is gone"

    # An antivirus that takes a file at once. A second entry of the same name
    # stands in for it: once it is unpacked, the first is not there as packed.
    $zip = [System.IO.Compression.ZipFile]::Open("$Work\payload.zip", "Update")
    $entry = $zip.CreateEntry("FLUTTER_WINDOWS.DLL").Open()
    $entry.WriteByte(0)
    $entry.Dispose()
    $zip.Dispose()
    New-Download "$Work\taken.exe"
    Assert-That ($null -eq (Start-Download "$Work\taken.exe" 5)) "a file taken while unpacking is reported in a box"
    $told = Get-Content "$Work\temp\qunleashed-launch-error.txt" -Raw -ErrorAction SilentlyContinue
    Assert-That ($told -match "flutter_windows\.dll was removed as soon as it was unpacked") "which names it"
}
finally {
    $env:TEMP, $env:TMP = $OldTemp
    Remove-Item $Work -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:Failed) { throw "$($script:Failed) check(s) failed." }
Write-Host "The launcher holds."
