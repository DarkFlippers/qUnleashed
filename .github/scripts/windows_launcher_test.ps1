# Runs windows/packaging/launcher.cs, the front of the Windows download, over a
# stand-in for the app: what it unpacks, what it reuses, what it puts back when
# something took a file out of the unpacked copy, and the app's own update. Not
# the setup's switches, which windows_smoke_test.ps1 has.
#
# Needs 64-bit Windows and nothing else - csc.exe is part of it. `scripts-windows`
# in ci.yml runs it, and the release job before it builds the download. By hand:
#
#   powershell -ExecutionPolicy Bypass -File .github\scripts\windows_launcher_test.ps1
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

$Launcher = Join-Path $PSScriptRoot "..\..\windows\packaging\launcher.cs"
$Work = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed-launcher-test-$PID"
$OldTemp = $env:TEMP, $env:TMP
$Csc = "${env:SystemRoot}\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$script:Failed = 0

function Assert-That($Holds, [string]$What) {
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

# Adds an empty file to the payload.
function Add-Entry([string]$Name) {
    $zip = [System.IO.Compression.ZipFile]::Open("$Work\payload.zip", "Update")
    $zip.CreateEntry($Name).Open().Dispose()
    $zip.Dispose()
}

# The payload's [Name] a second time, in capitals and empty. Windows takes the
# two names for one file, so once unpacked the first is not there as packed. It
# stands in for an antivirus.
function Add-Taken([string]$Name) {
    Add-Entry $Name.ToUpper()
}

try {
    # A folder with no file of its own, which has an entry of its own in the
    # ZIP like every folder.
    New-Item -ItemType Directory -Path "$Work\app\data\packages\deep", "$Work\temp" | Out-Null

    # Stands in for the app: exits with 0 when the two files it needs are as
    # packed, and with 5 - Windows' own box, for the real one - when not. It
    # does without the others. --exit=N ends it with N.
    @'
using System;
using System.IO;
internal static class App
{
    private static int Main(string[] args)
    {
        foreach (string arg in args)
        {
            if (arg.StartsWith("--exit=")) return int.Parse(arg.Substring(7));
        }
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

    # Written as windows.ps1 writes the download's: names with `/`, and an
    # entry for each folder.
    $zip = [System.IO.Compression.ZipFile]::Open("$Work\payload.zip", "Create")
    foreach ($name in Get-ChildItem -LiteralPath "$Work\app" -Recurse -Force -Name) {
        $path = Join-Path "$Work\app" $name
        $entry = $name -replace '\\', '/'
        if (Test-Path -LiteralPath $path -PathType Container) { $null = $zip.CreateEntry("$entry/") }
        else { $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $path, $entry) }
    }
    $zip.Dispose()
    Invoke-Csc /target:winexe "/out:$Work\stub.exe" /reference:System.IO.Compression.dll `
        /reference:System.IO.Compression.FileSystem.dll $Launcher
    New-Download "$Work\download.exe"

    Copy-Item "$Work\payload.zip" "$Work\whole.zip"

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

    # A copy that is running holds its files. This one could still be deleted.
    Remove-Item "$copy\data\packages\deep\asset.txt"
    $held = [System.IO.File]::Open("$copy\flutter_windows.dll", "Open", "Read", "Read, Delete")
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

    # Windows takes this for the app, and refuses to start it.
    $size = (Get-Item "$copy\qunleashed.exe").Length
    Remove-Item "$copy\qunleashed.exe"
    [System.IO.File]::WriteAllBytes("$copy\qunleashed.exe", [byte[]]::new($size))
    $told = Start-Download
    Assert-That ($told -match "Win32Exception" -and $told -notmatch "one_tool") "an app that Windows refuses is not put down to another file"
    Remove-Item "$copy\qunleashed.exe"
    Assert-That ((Start-Download) -match "qunleashed\.exe is missing or incomplete in [^']+'[^']+payload\.zip'") "one that is gone is named, with why it cannot be put back"
    Remove-Item "$copy\payload.zip"

    # Or only that one cannot.
    $held = [System.IO.File]::Open("$copy\one_tool.dll", "Create", "Write", "None")
    try {
        Assert-That ((Start-Download) -eq 0) "a file that cannot be put back stops neither the others nor the app"
    }
    finally {
        $held.Dispose()
    }
    $null = Start-Download
    Assert-That ((Get-Content "$copy\one_tool.dll") -ceq "for one tool") "and the next start puts that one back"

    # As when a second double-click comes while the first still unpacks.
    $first = New-Object System.Threading.Mutex($true, "Local\$(Split-Path $copy -Leaf)")
    $second = Start-Process "$Work\download.exe" -PassThru -WindowStyle Hidden
    $null = $second.Handle
    Assert-That (-not $second.WaitForExit(1500)) "a second start waits for the first to unpack"
    $first.ReleaseMutex()
    $first.Dispose()
    Assert-That ($second.WaitForExit(20000) -and $second.ExitCode -eq 0) "and then runs the app"

    Assert-That ((Get-ChildItem "$Work\temp" -Directory).Count -eq 1) "all of that in one folder"
    Assert-That ((Start-Download -Arguments "--exit=7") -eq 7) "an app that ends with an error, all its files there, gets no box"

    $ready = "$Work\ready.txt"
    $update = "--update", "--ready=`"$ready`""
    [System.IO.File]::WriteAllText($ready, "")
    Assert-That ((Start-Download -Arguments ($update + "--exit=7")) -eq 7) "an update starts the app"
    Assert-That ((Get-Content $ready -Raw) -match "ended with code 7") "and tells the updating app how it ended"
    Assert-That ((Get-ChildItem "$Work\temp" -Directory).Count -eq 1) "and removes the folder it ran in"

    # This one cannot be written: it goes below another file.
    Add-Entry "empty.txt/refused"
    New-Download "$Work\refused.exe"
    Assert-That ((Start-Download "$Work\refused.exe") -eq 0) "a file refused at the first start does not stop it"
    Assert-That (Select-String "$Work\temp\*\.qunleashed_payload_extracted" -Pattern "refused" -Quiet) "and stays listed, for the next start to try again"
    [System.IO.File]::WriteAllText($ready, "")
    Assert-That ((Start-Download "$Work\refused.exe" $update) -eq 1) "but it does stop an update"
    Assert-That ((Get-Content $ready -Raw) -match "could not start the update window") "and the updating app is told"

    # The engine's own header, which ends in its name, begins 30 bytes before it.
    $bytes = [System.IO.File]::ReadAllBytes("$Work\whole.zip")
    $name = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes).IndexOf("flutter_windows.dll")
    $bytes[$name - 30] = 0
    [System.IO.File]::WriteAllBytes("$Work\payload.zip", $bytes)
    New-Download "$Work\damaged.exe"
    Assert-That ((Start-Download "$Work\damaged.exe") -match "^System\.IO\.InvalidDataException") "a damaged download is not put down to an antivirus"

    Copy-Item "$Work\whole.zip" "$Work\payload.zip"
    Add-Taken "one_tool.dll"
    New-Download "$Work\taken_tool.exe"
    Assert-That ((Start-Download "$Work\taken_tool.exe") -eq 0) "a file taken at once that the app does without stops nothing"

    Add-Taken "flutter_windows.dll"
    New-Download "$Work\taken_engine.exe"
    Assert-That ((Start-Download "$Work\taken_engine.exe") -match "flutter_windows\.dll is missing or incomplete in ") "one it needs is named in a box"

    Add-Taken "qunleashed.exe"
    New-Download "$Work\taken_app.exe"
    Assert-That ((Start-Download "$Work\taken_app.exe") -match "qunleashed\.exe is missing or incomplete in ") "and so is the app itself"
}
finally {
    $env:TEMP, $env:TMP = $OldTemp
    Remove-Item $Work -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:Failed) { throw "$($script:Failed) check(s) failed." }
Write-Host "The launcher holds."
