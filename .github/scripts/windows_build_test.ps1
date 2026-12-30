# Runs build/windows.ps1 to the end, past the Flutter check where
# windows_version_test.ps1 stops it. A stand-in Flutter leaves behind the build
# directory a case lays out, and a stand-in Inno Setup writes the setup, so the
# guards between the build and the download run on every pull request and not
# first in the release that publishes (#858). The launcher is compiled by the
# real csc.exe, which Windows carries; windows_launcher_test.ps1 runs it.
#
# The script runs in this process, as the version test runs it, so a refusal
# arrives as the sentence it throws. `scripts-windows` in ci.yml runs this.
# By hand:
#
#   powershell -ExecutionPolicy Bypass -File .github\scripts\windows_build_test.ps1
$ErrorActionPreference = "Stop"
# Compress-Archive draws a progress bar per file, which in Windows PowerShell
# takes longer than the compression.
$ProgressPreference = "SilentlyContinue"
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$Work = Join-Path ([System.IO.Path]::GetTempPath()) "qunleashed-build-test-$PID"
$Root = "$Work\root"
$Script = "$Root\.github\scripts\build\windows.ps1"
$Fixture = "$Work\fixture"
$Calls = "$Work\calls.txt"
$Flutter = "$Work\bin\flutter.ps1"
$Iscc = "$Work\bin\iscc.ps1"
$Download = "$Root\dist\qunleashed_0.21.0_windows_x64.exe"
$script:Failed = 0

# What a healthy `flutter build windows --release` leaves in the build
# directory: the app, the two libraries the fixture native.dart opens, each
# with its PDB, the runtime, and what only a linker reads.
$Healthy = @(
    "qunleashed.exe", "qunleashed.pdb", "alpha.dll", "alpha.pdb", "beta.dll", "beta.pdb",
    "flutter_windows.dll", "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll",
    "alpha.lib", "alpha.exp", "data\icudtl.dat", "data\flutter_assets\AssetManifest.bin")
# And what of it the download's ZIP carries, with the setup beside the app.
$Shipped = @(
    "alpha.dll", "beta.dll", "data/flutter_assets/AssetManifest.bin", "data/icudtl.dat",
    "flutter_windows.dll", "msvcp140.dll", "qunleashed.exe", "setup.exe",
    "vcruntime140.dll", "vcruntime140_1.dll")

# Every variable the suite sets, at the value each case starts from. The
# places Inno Setup is looked for keep their own; one case empties them.
$Baseline = [ordered]@{
    TEMP = "$Work\temp"; TMP = "$Work\temp"; ISCC_PATH = $Iscc; STUB_FIXTURE = $Fixture; STUB_CALLS = $Calls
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
    Write-Host "      windows.ps1: $script:Outcome"
    $script:Failed++
}

# Lays out what the stand-in Flutter leaves: the healthy build less $Omit, plus
# $Add. Each file holds its own name.
function Set-Fixture([string[]]$Omit = @(), [string[]]$Add = @()) {
    Remove-Item -Recurse -Force $Fixture -ErrorAction SilentlyContinue
    foreach ($name in $Healthy + $Add) {
        if ($Omit -contains $name) { continue }
        $path = Join-Path $Fixture $name
        New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
        [System.IO.File]::WriteAllText($path, $name)
    }
}

function Set-NativeDart([string[]]$Lines) {
    $body = @("DynamicLibrary openNativeLibrary(String base) => throw UnimplementedError();") + $Lines
    [System.IO.File]::WriteAllText("$Root\lib\services\native.dart", ($body -join "`n") + "`n")
}

# A healthy build with nothing set by CI, less $Omit and plus $Add.
function Reset-Case([string[]]$Omit = @(), [string[]]$Add = @()) {
    Set-Fixture $Omit $Add
    Set-NativeDart "final _alpha = openNativeLibrary('alpha');", "final _beta = openNativeLibrary('beta');"
    Copy-Item "$Repo\windows\packaging\launcher.cs" "$Root\windows\packaging" -Force
    foreach ($name in $Baseline.Keys) { [Environment]::SetEnvironmentVariable($name, $Baseline[$name]) }
}

# Runs the copy, and answers "built" or "refused: " and what it threw. What it
# wrote with Write-Host goes into $script:Said.
function Invoke-Build {
    Remove-Item -Recurse -Force "$Root\build", "$Root\dist", $Calls -ErrorAction SilentlyContinue
    $script:Said = @()
    try {
        & $Script -FlutterBin $Flutter 6>&1 | ForEach-Object { $script:Said += "$_" }
        $script:Outcome = "built"
    }
    catch {
        $script:Outcome = "refused: $_"
    }
    return $script:Outcome
}

# How the stand-ins were called, one line each: "flutter <args>", "iscc <args>".
function Get-Calls([string]$Tool) {
    return @(Get-Content $Calls -ErrorAction SilentlyContinue | Where-Object { $_ -like "$Tool *" })
}

# The temporary folder the script builds the download in, which it removes.
function Test-TempLeft { return Test-Path "$Work\temp\qunleashed-build-$PID" }

# The entries of the ZIP after the download's marker, found the way the
# launcher finds it: the first one.
function Read-Payload {
    if (-not (Test-Path $Download)) { return @() }
    $bytes = [System.IO.File]::ReadAllBytes($Download)
    $marker = "`r`n__QUNLEASHED_PAYLOAD_BELOW__`r`n"
    $at = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes).IndexOf($marker, [StringComparison]::Ordinal)
    if ($at -lt 0) { return @("no marker") }
    $start = $at + $marker.Length
    $stream = New-Object System.IO.MemoryStream ($bytes, $start, ($bytes.Length - $start))
    $zip = New-Object System.IO.Compression.ZipArchive ($stream)
    try {
        # By code point: Sort-Object follows the culture, and PowerShell 7's
        # puts vcruntime140_1.dll before vcruntime140.dll where 5.1's does not.
        $names = [string[]]@($zip.Entries | ForEach-Object { $_.FullName -replace '\\', '/' } | Where-Object { $_ -notlike "*/" })
        [Array]::Sort($names, [StringComparer]::Ordinal)
        return $names
    }
    finally {
        $zip.Dispose()
    }
}

try {
    foreach ($dir in "$Root\.github\scripts\build", "$Root\lib\services", "$Root\windows\packaging",
        "$Root\windows\runner\resources", "$Work\bin", "$Work\temp") {
        New-Item -ItemType Directory -Force $dir | Out-Null
    }
    Copy-Item (Join-Path $PSScriptRoot "build\windows.ps1") $Script
    Copy-Item "$Repo\windows\packaging\qunleashed.iss" "$Root\windows\packaging"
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
    # ISCC.exe, which writes the setup where /DOutputDir and
    # /DOutputBaseFilename say, unless the case has it fail or write nothing.
    Set-Content -Path $Iscc -Encoding ASCII -Value @'
Add-Content -Path $env:STUB_CALLS -Value "iscc $args"
if ($env:STUB_ISCC_DOES -eq "fail") { exit 2 }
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
    $head = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($Download), 0, 2)
    Assert-That ($head -ceq "MZ") "the download starts with the compiled launcher"
    Assert-That ((Get-Calls flutter) -ceq "flutter build windows --release") "Flutter is asked for a release build"
    $iscc = @(Get-Calls iscc)
    Assert-That ($iscc.Count -eq 1 -and $iscc[0].Contains("/DSourceDir=$Root\build\windows\x64\runner\Release ") -and
        $iscc[0].Contains("/DAppVersion=0.21.0 ") -and $iscc[0].Contains("/DNumericVersion=0.21.0.0 ")) "Inno Setup is given the build directory and pubspec's version"
    # Where Test-TempLeft looks, so that "removed" is about a folder that was there.
    Assert-That ($iscc[0].Contains("/DOutputDir=$Work\temp\qunleashed-build-$PID ")) "the setup is built in the script's temporary folder"
    Assert-That ($script:Said -contains "Debug files for Sentry: 3 PDB(s) in the bundle.") "the PDBs left for Sentry are counted"
    Assert-That (-not (Test-TempLeft)) "the temporary folder is removed"

    Reset-Case
    $env:QUNLEASHED_ASSET_VERSION = "0.21.0-dev.110010"
    $env:QUNLEASHED_FLUTTER_BUILD_ARGS = "--dart-define-from-file=build.json  --obfuscate"
    Assert-That ((Invoke-Build) -eq "built") "a dev build is built"
    Assert-That (Test-Path "$Root\dist\qunleashed_0.21.0-dev.110010_windows_x64.exe") "a dev build's download is named after the asset version"
    Assert-That ((Get-Calls flutter) -ceq "flutter build windows --release --dart-define-from-file=build.json --obfuscate") "the build arguments CI sets reach Flutter"
    $iscc = @(Get-Calls iscc)
    Assert-That ($iscc[0] -match '/DAppVersion=0\.21\.0-dev\.110010 ' -and $iscc[0] -match '/DNumericVersion=0\.21\.0\.0 ') "the setup gets the asset version, and four numbers for its version resource"

    Reset-Case
    $env:STUB_BUILD_DIR = "build\windows\runner\Release"
    $outcome = Invoke-Build
    $iscc = @(Get-Calls iscc)
    Assert-That ($outcome -eq "built" -and $iscc.Count -eq 1 -and $iscc[0].Contains("/DSourceDir=$Root\build\windows\runner\Release ")) "a build where Flutter put it before the x64 folder is found"

    # A bare Get-ChildItem skips a hidden file without a word, which `-Force`
    # stops. Compress-Archive's own Get-Item, with no `-Force`, then refuses
    # the file, so either answer holds; a file left out unsaid does not. One no
    # guard names, so a refusal can only be Compress-Archive's.
    Reset-Case
    $hidden = Get-Item "$Fixture\flutter_windows.dll"
    $hidden.Attributes = $hidden.Attributes -bor [System.IO.FileAttributes]::Hidden
    $outcome = Invoke-Build
    $packed = $outcome -eq "built" -and (Read-Payload) -contains "flutter_windows.dll"
    Assert-That ($packed -or $outcome -like "refused: *flutter_windows.dll*") "a hidden file in the bundle is packed or refused, not left out"

    # === What Sentry gets (#310) ===

    Reset-Case -Omit "qunleashed.pdb", "alpha.pdb", "beta.pdb"
    Assert-That ((Invoke-Build) -like "refused: No qunleashed.pdb, alpha.pdb, beta.pdb in *, so Sentry cannot symbolicate a Windows crash.*(#310)") "a build with no PDBs is refused, each named"
    Assert-That ((Get-Calls iscc).Count -eq 0 -and -not (Test-Path "$Root\dist\*")) "a build with no PDBs stops before Inno Setup"

    Reset-Case -Omit "beta.pdb"
    Assert-That ((Invoke-Build) -like "refused: No beta.pdb in *(#310)") "a library's PDB missing beside the app's is refused"

    # === What the app needs beside it ===

    Reset-Case -Omit "alpha.dll"
    Assert-That ((Invoke-Build) -like "refused: No alpha.dll in *, so the app cannot load them.*(#338)") "a library missing beside its PDB is refused (#338)"

    Reset-Case -Omit "alpha.dll", "alpha.pdb"
    Assert-That ((Invoke-Build) -like "refused: No alpha.dll in *(#338)") "a library missing with its PDB is named as missing, not as undebuggable"

    Reset-Case -Omit "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll"
    Assert-That ((Invoke-Build) -like "refused: No vcruntime140.dll, vcruntime140_1.dll, msvcp140.dll in *, so the app cannot start on a machine without the Visual C++ redistributable.*") "the runtime DLLs missing are refused, each named"

    # === The download's own checks ===

    Reset-Case
    $env:QUNLEASHED_ASSET_VERSION = "nightly"
    Assert-That ((Invoke-Build) -ceq "refused: Cannot derive a numeric version from 'nightly' for the version resources.") "an asset version with no numbers in it is refused"

    # -Exclude sees only the top level, so this one is in the ZIP.
    Reset-Case -Add "data\stray.pdb"
    Assert-That ((Invoke-Build) -like "refused: Build-only files leaked into the download and would ship to users: data*stray.pdb") "a PDB below the top level is refused before it ships"
    Assert-That (-not (Test-Path "$Root\dist\*") -and -not (Test-TempLeft)) "a refused download is not written, and the temporary folder is removed"

    # A directory where a library should be passes the build directory's
    # Test-Path; only the ZIP's own check sees that no such file is there.
    Reset-Case -Omit "beta.dll" -Add "beta.dll\x"
    Assert-That ((Invoke-Build) -like "refused: The download's ZIP has no beta.dll at its top level*") "a ZIP missing a library is refused"

    Reset-Case
    $env:STUB_ISCC_DOES = "fail"
    Assert-That ((Invoke-Build) -ceq "refused: Inno Setup failed with exit code 2.") "Inno Setup failing stops the build"
    Assert-That (-not (Test-Path "$Root\dist\*") -and -not (Test-TempLeft)) "after Inno Setup fails, nothing is written and the temporary folder is removed"

    Reset-Case
    $env:STUB_ISCC_DOES = "nothing"
    Assert-That ((Invoke-Build) -like "refused: Inno Setup reported success but wrote no *\setup.exe.") "Inno Setup writing no setup stops the build"

    Reset-Case
    [System.IO.File]::WriteAllText("$Root\windows\packaging\launcher.cs", "class Broken {")
    Assert-That ((Invoke-Build) -ceq "refused: C# compilation failed with exit code 1.") "the launcher failing to compile stops the build"
    Assert-That (-not (Test-Path "$Root\dist\*") -and -not (Test-TempLeft)) "after the launcher fails, nothing is written and the temporary folder is removed"

    # Every place the script looks, emptied.
    Reset-Case
    foreach ($name in "ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA") {
        [Environment]::SetEnvironmentVariable($name, "$Work\empty")
    }
    $env:ISCC_PATH = $null
    $env:Path = "$env:SystemRoot\System32"
    Assert-That ((Invoke-Build) -like "refused: Inno Setup's ISCC.exe was not found*") "no Inno Setup stops the build"

    # === Before the build directory is looked at ===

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
# The stand-ins' last `exit`, which a CI step that ends in `exit $LASTEXITCODE`
# would otherwise report.
$global:LASTEXITCODE = 0
Write-Host "All windows.ps1 build checks passed."
