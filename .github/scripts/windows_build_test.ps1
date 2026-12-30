# Runs build/windows.ps1 to the end, past the Flutter check where
# windows_version_test.ps1 stops it. A stand-in Flutter leaves behind the build
# directory a case lays out, and a stand-in Inno Setup has the real one check
# each call before it writes the setup, so the guards between the build and
# the download run on every pull request and not first in the release that
# publishes (#858). It needs Inno Setup 6.3 or later. The real csc.exe, which
# Windows carries, compiles the launcher; this suite checks only that it leads
# the download, and windows_launcher_test.ps1 runs it.
#
# Each run is the copy in a runspace of its own, in this process: a refusal
# arrives as the sentence it throws, and the script sees none of this suite's
# variables, as it sees none in the release step's fresh session.
# `scripts-windows` in ci.yml runs this. By hand:
#
#   powershell -ExecutionPolicy Bypass -File .github\scripts\windows_build_test.ps1
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression

$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$Work = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed-build-test-$PID"
$Root = "$Work\root"
$Copy = "$Root\.github\scripts\build\windows.ps1"
$Fixture = "$Work\fixture"
$Calls = "$Work\calls.txt"
$Flutter = "$Work\bin\flutter.ps1"
$Iscc = "$Work\bin\iscc.ps1"
$Download = "$Root\dist\qunleashed_0.21.0_windows_x64.exe"
$Release = "$Root\build\windows\x64\runner\Release"
# The folder windows.ps1 builds the setup and the launcher in, and removes.
# Its $PID is this one's: the runspace is in this process.
$BuildTemp = "$Work\temp\qunleashed-build-$PID"
$script:Failed = 0

# What a healthy `flutter build windows --release` leaves in the build
# directory: the app, the two libraries the fixture native.dart opens, each
# with its PDB, the runtime, and what only a linker reads.
$Healthy = @(
    "qunleashed.exe", "qunleashed.pdb", "alpha.dll", "alpha.pdb", "beta.dll", "beta.pdb",
    "flutter_windows.dll", "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll",
    "alpha.lib", "alpha.exp", "data\app.so", "data\icudtl.dat", "data\flutter_assets\AssetManifest.bin")
# And what of it the download's ZIP carries, with the setup beside the app.
$Shipped = @(
    "alpha.dll", "beta.dll", "data/", "data/app.so", "data/flutter_assets/", "data/flutter_assets/AssetManifest.bin", "data/icudtl.dat",
    "flutter_windows.dll", "msvcp140.dll", "qunleashed.exe", "qunleashed_setup.exe",
    "vcruntime140.dll", "vcruntime140_1.dll")

# The real Inno Setup, found where windows.ps1 looks, before ISCC_PATH points
# at the stand-in.
$RealIscc = @($env:ISCC_PATH, (Get-Command iscc -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1),
    (Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6\ISCC.exe"), (Join-Path $env:ProgramFiles "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe")) |
    Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $RealIscc) {
    throw "This suite has the real ISCC.exe check each call windows.ps1 makes to Inno Setup, and found none. Install Inno Setup 6.3 or later, or set ISCC_PATH."
}

# Every variable the suite sets, at the value each case starts from. Inno
# Setup is the stand-in; the other places it is looked for keep their own,
# and one case empties them.
$Baseline = [ordered]@{
    TEMP = "$Work\temp"; TMP = "$Work\temp"; ISCC_PATH = $Iscc; STUB_REAL_ISCC = $RealIscc
    STUB_FIXTURE = $Fixture; STUB_CALLS = $Calls
    STUB_BUILD_DIR = $null; STUB_FLUTTER_EXIT = $null; STUB_ISCC_DOES = $null
    QUNLEASHED_ASSET_VERSION = $null; QUNLEASHED_VERSION_NAME = $null; QUNLEASHED_FLUTTER_BUILD_ARGS = $null
}
foreach ($name in "Path", "ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA") {
    $Baseline[$name] = [Environment]::GetEnvironmentVariable($name)
}
# And what each was before, put back at the end.
$Saved = @{}
foreach ($name in $Baseline.Keys) { $Saved[$name] = [Environment]::GetEnvironmentVariable($name) }

function Assert-That($Holds, [string]$What) {
    if ($Holds) { Write-Host "ok    $What"; return }
    Write-Host "FAIL  $What"
    Write-Host "      $script:Outcome"
    $script:Said | Select-Object -Last 5 | ForEach-Object { Write-Host "      > $_" }
    $script:Failed++
}

function Set-NativeDart([string[]]$Lines) {
    $body = @("DynamicLibrary openNativeLibrary(String base) => throw UnimplementedError();") + $Lines
    [System.IO.File]::WriteAllText("$Root\lib\services\native.dart", ($body -join "`n") + "`n")
}

# A healthy build with nothing set by CI: the stand-in Flutter leaves $Healthy
# less $Omit, plus $Add, each file holding its own name.
function Reset-Case([string[]]$Omit = @(), [string[]]$Add = @()) {
    Remove-Item -Recurse -Force $Fixture -ErrorAction SilentlyContinue
    foreach ($name in $Healthy + $Add) {
        if ($Omit -contains $name) { continue }
        $path = Join-Path $Fixture $name
        New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
        [System.IO.File]::WriteAllText($path, $name)
    }
    Set-NativeDart "final _alpha = openNativeLibrary('alpha');", "final _beta = openNativeLibrary('beta');"
    Copy-Item "$Repo\windows\packaging\launcher.cs" "$Root\windows\packaging" -Force
    foreach ($name in $Baseline.Keys) { [Environment]::SetEnvironmentVariable($name, $Baseline[$name]) }
}

# Runs the copy with $ErrorActionPreference at Stop in its global scope, as
# GitHub's pwsh shell sets it. Answers "built", "refused: " and what
# windows.ps1 threw, or "failed: " and any other error, with the file and line
# it came from. What the script printed, csc's and Inno Setup's output among
# it, goes into $script:Said in order.
function Invoke-Build {
    Remove-Item -Recurse -Force "$Root\build", "$Root\dist", $Calls -ErrorAction SilentlyContinue
    $shell = [powershell]::Create().AddCommand($Copy).AddParameter("FlutterBin", $Flutter)
    $shell.Runspace.SessionStateProxy.SetVariable("ErrorActionPreference", "Stop")
    $shell.Commands.Commands[0].MergeMyResults(
        [System.Management.Automation.Runspaces.PipelineResultTypes]::Information,
        [System.Management.Automation.Runspaces.PipelineResultTypes]::Output)
    $output = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    try {
        $shell.Invoke($null, $output)
        $script:Outcome = "built"
    }
    catch {
        $thrown = $_.Exception.InnerException
        $record = $thrown.ErrorRecord
        $file = [System.IO.Path]::GetFileName($record.InvocationInfo.ScriptName)
        if ($thrown.WasThrownFromThrowStatement -and $file -eq "windows.ps1") { $script:Outcome = "refused: $record" }
        elseif ($record) { $script:Outcome = "failed: $record ($($file):$($record.InvocationInfo.ScriptLineNumber))" }
        else { $script:Outcome = "failed: $($_.Exception.Message)" }
    }
    finally {
        $script:Said = @($output | ForEach-Object { "$_" })
        $shell.Dispose()
    }
    return $script:Outcome
}

# By code point: Sort-Object follows the culture, and PowerShell 7's puts
# vcruntime140_1.dll before vcruntime140.dll where 5.1's does not.
function Get-Sorted([string[]]$Names) {
    $sorted = [string[]]$Names.Clone()
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    return , $sorted
}

# How the stand-ins were called, one line each: "flutter <args>", "iscc <args>".
function Get-Calls([string]$Tool) {
    return @(Get-Content $Calls -ErrorAction SilentlyContinue | Where-Object { $_ -like "$Tool *" })
}

# The entries of the ZIP after the download's marker, found the way the
# launcher finds it: the first one.
# The names in the download's ZIP, sorted; with -Text each file's as
# "name=what it holds".
function Read-Payload([switch]$Text) {
    if (-not (Test-Path $Download)) { return @() }
    $bytes = [System.IO.File]::ReadAllBytes($Download)
    $marker = "`r`n__QUNLEASHED_PAYLOAD_BELOW__`r`n"
    $at = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes).IndexOf($marker, [StringComparison]::Ordinal)
    if ($at -lt 0) { return @() }
    $start = $at + $marker.Length
    $stream = New-Object System.IO.MemoryStream ($bytes, $start, ($bytes.Length - $start))
    $zip = New-Object System.IO.Compression.ZipArchive ($stream)
    try {
        return Get-Sorted @($zip.Entries | ForEach-Object {
            if (-not $Text -or $_.FullName -like "*/") { return $_.FullName }
            $reader = New-Object System.IO.StreamReader ($_.Open())
            try { "$($_.FullName)=$($reader.ReadToEnd().TrimEnd())" } finally { $reader.Dispose() }
        })
    }
    finally {
        $zip.Dispose()
    }
}

try {
    New-Item -ItemType Directory -Force "$Root\.github\scripts\build", "$Root\lib\services",
        "$Root\windows\packaging", "$Root\windows\runner\resources", "$Work\bin", "$Work\temp" | Out-Null
    Copy-Item (Join-Path $PSScriptRoot "build\windows.ps1") $Copy
    Copy-Item "$Repo\windows\packaging\qunleashed.iss", "$Repo\windows\packaging\installation-marker.txt" "$Root\windows\packaging"
    Copy-Item "$Repo\LICENSE" $Root
    Copy-Item "$Repo\windows\runner\resources\app_icon.ico" "$Root\windows\runner\resources"
    [System.IO.File]::WriteAllText("$Root\pubspec.yaml", "name: qunleashed`nversion: 0.21.0`n")

    # Flutter, run from the root the way windows.ps1 runs flutter.bat. It
    # builds where Flutter does now, or where it did before the x64 folder.
    Set-Content -Path $Flutter -Encoding ASCII -Value @'
Add-Content -Path $env:STUB_CALLS -Value "flutter $args"
if ($env:STUB_FLUTTER_EXIT) { exit ([int]$env:STUB_FLUTTER_EXIT) }
$dir = "build\windows\x64\runner\Release"
if ($env:STUB_BUILD_DIR) { $dir = $env:STUB_BUILD_DIR }
$out = Join-Path (Get-Location) $dir
New-Item -ItemType Directory -Force $out | Out-Null
Copy-Item -Recurse -Force "$env:STUB_FIXTURE\*" $out
exit 0
'@
    # ISCC.exe. The real one checks the call first, told to write nothing, so
    # what it refuses in a release - a define missing, a file the script
    # names, a version it cannot use - it refuses here; its errors go to the
    # script's output. Then the setup is written where /DOutputDir and
    # /DOutputBaseFilename say, unless the case has it write nothing.
    Set-Content -Path $Iscc -Encoding ASCII -Value @'
Add-Content -Path $env:STUB_CALLS -Value "iscc $args"
$ErrorActionPreference = "Continue"
& $env:STUB_REAL_ISCC /O- @args 2>&1 | ForEach-Object { "$_" }
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$define = @{}
foreach ($arg in $args) { if ($arg -match '^/D([^=]+)=(.*)$') { $define[$Matches[1]] = $Matches[2] } }
if ($env:STUB_ISCC_DOES -ne "nothing") {
    Set-Content -Path (Join-Path $define.OutputDir "$($define.OutputBaseFilename).exe") -Value "setup"
}
exit 0
'@

    # === What reaches the download ===

    Reset-Case
    Assert-That ((Invoke-Build) -eq "built") "a healthy build is built"
    $entries = Read-Payload
    Assert-That (($entries -join ",") -ceq ($Shipped -join ",")) "the download's ZIP holds the bundle and the setup, and nothing only a build needs"
    # Each fixture file holds its own name, and the stand-in's setup "setup".
    $held = Get-Sorted @($Shipped | ForEach-Object {
        if ($_ -like "*/") { $_ } elseif ($_ -like "*_setup.exe") { "$_=setup" } else { "$_=$($_ -replace '/', '\')" }
    })
    Assert-That (((Read-Payload -Text) -join ",") -ceq ($held -join ",")) "each file in the download's ZIP holds what the build gave it"
    Assert-That ((Test-Path $Download) -and [System.IO.File]::ReadAllBytes($Download)[0..1] -join "," -ceq "77,90") "the download starts with the compiled launcher"
    $flutterCalls = @(Get-Calls flutter)
    Assert-That ($flutterCalls.Count -eq 1 -and $flutterCalls[0] -ceq "flutter build windows --release") "Flutter is asked once for a release build"
    $isccCalls = @(Get-Calls iscc)
    Assert-That ($isccCalls.Count -eq 1 -and $isccCalls[0].Contains("/DSourceDir=$Release ") -and
        $isccCalls[0].Contains("/DAppVersion=0.21.0 ") -and $isccCalls[0].Contains("/DNumericVersion=0.21.0.0 ")) "Inno Setup is given the build directory and pubspec's version"
    # So that "removed" below is about a folder that was there.
    Assert-That ($isccCalls.Count -eq 1 -and $isccCalls[0].Contains("/DOutputDir=$BuildTemp ")) "the setup is built in the script's temporary folder"
    $left = @(Get-ChildItem $Release -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($Release.Length + 1) })
    Assert-That (((Get-Sorted $left) -join ",") -ceq ((Get-Sorted $Healthy) -join ",")) "the build directory is left as Flutter left it, for the Sentry upload to read"
    Assert-That ($script:Said -contains "Debug files for Sentry: 3 PDB(s) in the bundle.") "the PDBs left for Sentry are counted"
    Assert-That (-not (Test-Path $BuildTemp)) "the temporary folder is removed"

    Reset-Case
    $env:QUNLEASHED_ASSET_VERSION = "0.21.0-dev.110010"
    $env:QUNLEASHED_FLUTTER_BUILD_ARGS = "--dart-define-from-file=build.json `t --obfuscate"
    Assert-That ((Invoke-Build) -eq "built") "a dev build is built"
    Assert-That (Test-Path "$Root\dist\qunleashed_0.21.0-dev.110010_windows_x64.exe") "a dev build's download is named after the asset version"
    $flutterCalls = @(Get-Calls flutter)
    Assert-That ($flutterCalls.Count -eq 1 -and $flutterCalls[0] -ceq "flutter build windows --release --dart-define-from-file=build.json --obfuscate") "the build arguments CI sets reach Flutter"
    $isccCalls = @(Get-Calls iscc)
    Assert-That ($isccCalls.Count -eq 1 -and $isccCalls[0].Contains("/DAppVersion=0.21.0-dev.110010 ") -and $isccCalls[0].Contains("/DNumericVersion=0.21.0.0 ")) "the setup gets the asset version, and four numbers for its version resource"

    Reset-Case
    $env:STUB_BUILD_DIR = "build\windows\runner\Release"
    $result = Invoke-Build
    $isccCalls = @(Get-Calls iscc)
    Assert-That ($result -eq "built" -and $isccCalls.Count -eq 1 -and $isccCalls[0].Contains("/DSourceDir=$Root\build\windows\runner\Release ")) "a build where Flutter put it before the x64 folder is found"

    # A hidden file at the top and one inside a folder are both packed:
    # Compress-Archive, which wrote the ZIP before #864, stopped the build on
    # the first and left the second out.
    Reset-Case
    (Get-Item "$Fixture\flutter_windows.dll").Attributes = "Hidden"
    (Get-Item "$Fixture\data\flutter_assets\AssetManifest.bin").Attributes = "Hidden"
    $built = (Invoke-Build) -eq "built"
    $packed = if ($built) { Read-Payload }
    Assert-That ($built -and $packed -contains "flutter_windows.dll") "a hidden file at the top of the bundle is packed"
    Assert-That ($built -and $packed -contains "data/flutter_assets/AssetManifest.bin") "a hidden file inside a folder of the bundle is packed"

    Reset-Case -Add "qunleashed_setup.exe"
    Assert-That ((Invoke-Build) -like "refused: The download's ZIP has qunleashed_setup.exe more than once. Is a stale copy left in *") "a stale setup left in the build directory is refused, not shipped beside the new one"

    # === What Sentry gets (#310) ===

    Reset-Case -Omit "qunleashed.pdb", "alpha.pdb", "beta.pdb"
    Assert-That ((Invoke-Build) -like "refused: No qunleashed.pdb, alpha.pdb, beta.pdb in *, so Sentry cannot symbolicate a Windows crash.*(#310)") "a build with no PDBs is refused, each named"
    Assert-That ((Get-Calls iscc).Count -eq 0) "a build with no PDBs stops before Inno Setup"

    Reset-Case -Omit "beta.pdb"
    Assert-That ((Invoke-Build) -like "refused: No beta.pdb in *(#310)") "a library's PDB missing beside the app's is refused"

    # === What the app needs beside it ===

    Reset-Case -Omit "alpha.dll"
    Assert-That ((Invoke-Build) -like "refused: No alpha.dll in *, so the app cannot load them.*(#338)") "a library missing beside its PDB is refused (#338)"

    Reset-Case -Omit "alpha.dll", "alpha.pdb"
    Assert-That ((Invoke-Build) -like "refused: No alpha.dll in *(#338)") "a library missing with its PDB is named as missing, not as undebuggable"

    Reset-Case -Omit "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll"
    Assert-That ((Invoke-Build) -like "refused: No vcruntime140.dll, vcruntime140_1.dll, msvcp140.dll in *, so the app cannot start on a machine without the Visual C++ redistributable.*") "the runtime DLLs missing are refused, each named"

    Reset-Case -Omit "msvcp140.dll"
    Assert-That ((Invoke-Build) -like "refused: No msvcp140.dll in *") "one runtime DLL missing is refused"

    # === The download's own checks ===

    Reset-Case
    $env:QUNLEASHED_ASSET_VERSION = "nightly"
    Assert-That ((Invoke-Build) -ceq "refused: Cannot derive a numeric version from 'nightly' for the version resources.") "an asset version with no numbers in it is refused"

    # -Exclude sees only the top level, so this one is in the ZIP.
    Reset-Case -Add "data\stray.pdb"
    Assert-That ((Invoke-Build) -like "refused: Build-only files leaked into the download and would ship to users: data*stray.pdb") "a PDB below the top level is refused before it ships"
    Assert-That (-not (Test-Path "$Root\dist\*") -and -not (Test-Path $BuildTemp)) "a refused download is not written, and the temporary folder is removed"

    # A directory where a library should be passes the build directory's
    # Test-Path; only the ZIP's own check sees that no such file is there.
    Reset-Case -Omit "beta.dll" -Add "beta.dll\x"
    Assert-That ((Invoke-Build) -like "refused: The download's ZIP has no beta.dll at its top level*") "a ZIP missing a library is refused"

    # The .iss's own guard, which the real ISCC runs: no snapshot for
    # main.cpp to load.
    Reset-Case -Omit "data\app.so"
    Assert-That ((Invoke-Build) -ceq "refused: Inno Setup failed with exit code 2." -and ($script:Said -join "`n") -like "*SourceDir has no data\app.so*") "Inno Setup failing stops the build"
    Assert-That (-not (Test-Path "$Root\dist\*") -and -not (Test-Path $BuildTemp)) "after Inno Setup fails, nothing is written and the temporary folder is removed"

    Reset-Case
    $env:STUB_ISCC_DOES = "nothing"
    Assert-That ((Invoke-Build) -like "refused: Inno Setup reported success but wrote no *\qunleashed_setup.exe.") "Inno Setup writing no setup stops the build"

    Reset-Case
    [System.IO.File]::WriteAllText("$Root\windows\packaging\launcher.cs", "class Broken {")
    Assert-That ((Invoke-Build) -ceq "refused: C# compilation failed with exit code 1.") "the launcher failing to compile stops the build"
    Assert-That (-not (Test-Path "$Root\dist\*") -and -not (Test-Path $BuildTemp)) "after the launcher fails, nothing is written and the temporary folder is removed"

    # Every place the script looks, emptied.
    Reset-Case
    foreach ($name in "ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA") {
        [Environment]::SetEnvironmentVariable($name, "$Work\empty")
    }
    $env:ISCC_PATH = $null
    $env:Path = "$env:SystemRoot\System32"
    Assert-That ((Invoke-Build) -like "refused: Inno Setup's ISCC.exe was not found*") "no Inno Setup stops the build"

    # === Up to finding the build directory ===

    Reset-Case
    $env:STUB_FLUTTER_EXIT = "3"
    Assert-That ((Invoke-Build) -ceq "refused: Flutter build failed with exit code 3.") "a failed Flutter build stops it"

    Reset-Case -Omit "qunleashed.exe"
    Assert-That ((Invoke-Build) -like "refused: Expected app binary not found in: *") "a build with no app stops it"

    Reset-Case
    Set-NativeDart "final _alpha = openNativeLibrary('alpha');", "final _named = openNativeLibrary(name);"
    Assert-That ((Invoke-Build) -like "refused: Found 1 native libraries in lib\services\native.dart and 2 calls that open one.*") "a native.dart call the pattern cannot read is refused"
    Assert-That ((Get-Calls flutter).Count -eq 0) "a native.dart the script cannot read stops it before the build"
}
finally {
    foreach ($name in $Saved.Keys) { [Environment]::SetEnvironmentVariable($name, $Saved[$name]) }
    Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}

if ($script:Failed) { throw "$($script:Failed) check(s) failed." }
Write-Host "All windows.ps1 build checks passed."
