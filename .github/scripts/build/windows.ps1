param(
    [string]$FlutterBin = $env:FLUTTER_BIN
)

$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
$AppName = "qunleashed"
# The asset version, which carries the channel suffix and build number on a dev
# build so its filenames differ from the release of the same cycle. Falls back
# to the numeric name, then to pubspec.
$VersionName = $env:QUNLEASHED_ASSET_VERSION
if ([string]::IsNullOrWhiteSpace($VersionName)) {
    $VersionName = $env:QUNLEASHED_VERSION_NAME
}
if ([string]::IsNullOrWhiteSpace($VersionName)) {
    # The rule pubspec_version.sh states, which this cannot run: the first
    # version line, major.minor.patch, and any "+build" left off.
    $versionLine = Get-Content -Path (Join-Path $RootDir "pubspec.yaml") | Where-Object { $_ -cmatch '^version:' } | Select-Object -First 1
    if ([string]$versionLine -cnotmatch '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)([+\s]|$)') {
        throw "pubspec.yaml version must be major.minor.patch, not '$versionLine'."
    }
    # Through [version], which drops zero padding.
    $VersionName = [string][version]$Matches[1]
}
$DistDir = Join-Path $RootDir "dist"
$OutFile = Join-Path $DistDir "$AppName`_$VersionName`_windows_x64.exe"

if ([string]::IsNullOrWhiteSpace($FlutterBin)) {
    $flutterCommand = Get-Command flutter -ErrorAction SilentlyContinue
    if ($null -eq $flutterCommand) {
        throw "Flutter executable not found. Set FLUTTER_BIN=C:\path\to\flutter.bat."
    }
    $FlutterBin = $flutterCommand.Source
}

if (-not (Test-Path $FlutterBin)) {
    throw "Flutter executable not found: $FlutterBin"
}

# `windows_build_test.ps1` runs this script to the end on ci.yml's Windows
# runner, with a stand-in Flutter and an Inno Setup the real ISCC checks,
# and drives each guard below but csc.exe being absent (#858). Of the two
# Flutter checks above, `windows_version_test.ps1` stops at the second; the
# lookup on PATH has no test.

# The libraries the build has to give, read off `native.dart` and counted
# against the calls in it, for the reasons `check_linux_abi.sh` gives.
$NativeDart = Get-Content -Raw -Path (Join-Path $RootDir "lib\services\native.dart")
$FfiLibraries = @([regex]::Matches($NativeDart, "openNativeLibrary\('([A-Za-z0-9_]+)'\)") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
# Less one for the function's own definition.
$Openers = [regex]::Matches($NativeDart, 'openNativeLibrary\(').Count - 1
if ($FfiLibraries.Count -lt 1 -or $FfiLibraries.Count -ne $Openers) {
    throw "Found $($FfiLibraries.Count) native libraries in lib\services\native.dart and $Openers calls that open one. Does openNativeLibrary still read the way this script expects? (#341)"
}

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

Write-Host "Using Flutter: $FlutterBin"
Write-Host "Building Windows release..."

$buildArgs = @("build", "windows", "--release")
if (-not [string]::IsNullOrWhiteSpace($env:QUNLEASHED_FLUTTER_BUILD_ARGS)) {
    $buildArgs += $env:QUNLEASHED_FLUTTER_BUILD_ARGS -split "\s+"
}

Push-Location $RootDir
try {
    & $FlutterBin @buildArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter build failed with exit code $LASTEXITCODE."
    }
}
finally {
    Pop-Location
}

$buildCandidates = @(
    (Join-Path $RootDir "build\windows\x64\runner\Release"),
    (Join-Path $RootDir "build\windows\runner\Release")
)
$BuildDir = $buildCandidates | Where-Object { Test-Path (Join-Path $_ "$AppName.exe") } | Select-Object -First 1
if ([string]::IsNullOrWhiteSpace($BuildDir)) {
    throw "Expected app binary not found in: $($buildCandidates -join ', ')"
}

# The PDBs have to exist before there is any point excluding them, and this
# check is the important one of the two. #310 was not a bundle that shipped too
# much; it was a toolchain that produced nothing and a pipeline that reported
# success anyway. In that state the exclusion below excludes nothing, the leak
# assertion finds nothing, `sentry-cli` uploads the PEs and exits 0, and the
# Sentry step is `continue-on-error` regardless - so every gate is green and
# Windows traces are back to `guard_dispatch_icall$thunk$`. A guard that cannot
# fail is a rubber stamp; `check_ffi_exports.sh` argues the same about a regex
# that matches nothing.
#
# The runner AND our own FFI libraries, by name. The runner alone would be the
# weakest possible check: it lands here from the linker's default and would
# still be here with `CMAKE_PDB_OUTPUT_DIRECTORY` deleted, so a guard that
# names only it passes while every plugin PDB is missing.
#
# What this does NOT catch, so nobody assumes it does: appending `/Zi` before
# C is enabled replaces the C defaults with exactly ` /Zi`, which still
# produces a PDB. Every file checked here is present in that state. The
# damage there is the lost `/O2 /Ob2 /DNDEBUG /MD`, which no debug-file check
# can see; only `enable_language(C)` prevents it. Nor a library compiled without
# `/Zi`: the linker writes a PDB from `/DEBUG` alone, with no source lines in it.
$ExpectedPdbs = @("$AppName.pdb") + @($FfiLibraries | ForEach-Object { "$_.pdb" })
# The DLLs first, by a separate check, because they reach this directory by a
# different route than their PDBs: the DLLs via the install step's loop over
# the `lib/modules/cpp` targets in `windows/CMakeLists.txt`, the PDBs via
# `CMAKE_PDB_OUTPUT_DIRECTORY`. Break the loop and the PDB check below still
# passes on every file while the libraries themselves are gone. That is #338 on
# the other platform.
$ExpectedDlls = @($FfiLibraries | ForEach-Object { "$_.dll" })
$MissingDlls = $ExpectedDlls | Where-Object { -not (Test-Path (Join-Path $BuildDir $_)) }
if ($MissingDlls) {
    throw "No $($MissingDlls -join ', ') in $BuildDir, so the app cannot load them. Check the loop over the lib/modules/cpp targets in windows/CMakeLists.txt. (#338)"
}

# The MSVC runtime, which `include(InstallRequiredSystemLibraries)` in
# `windows/CMakeLists.txt` copies beside the executable. That module only warns
# when it cannot find the redistributable folder, and a bundle without these
# starts on a developer's machine and on the build runner - both have Visual
# Studio - and on nobody else's where the redistributable was never installed.
# These three are the ones Flutter's Windows release guide names.
$ExpectedRuntime = @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll")
$MissingRuntime = $ExpectedRuntime | Where-Object { -not (Test-Path (Join-Path $BuildDir $_)) }
if ($MissingRuntime) {
    throw "No $($MissingRuntime -join ', ') in $BuildDir, so the app cannot start on a machine without the Visual C++ redistributable. Check include(InstallRequiredSystemLibraries) in windows/CMakeLists.txt and that the toolchain has its Redist folder."
}

$MissingPdbs = $ExpectedPdbs | Where-Object { -not (Test-Path (Join-Path $BuildDir $_)) }
if ($MissingPdbs) {
    throw "No $($MissingPdbs -join ', ') in $BuildDir, so Sentry cannot symbolicate a Windows crash. Release must compile with /Zi and link with /DEBUG, and C must be enabled before the append - see the debug information block in windows/CMakeLists.txt. (#310)"
}
$PdbCount = @(Get-ChildItem -Path $BuildDir -Filter *.pdb -Force).Count
Write-Host "Debug files for Sentry: $PdbCount PDB(s) in the bundle."
Write-Host "Native libraries in the bundle, each with its PDB: $($FfiLibraries -join ', ')."

# From here on, the one download: `windows/packaging/launcher.cs`, then a
# marker, then a ZIP of the bundle with the Inno setup beside it.
# Started with the setup's switches it runs that setup, and otherwise the app -
# see the launcher's header and ADR 0018. The setup goes in first because the
# ZIP carries it.
$TempDir = Join-Path ([System.IO.Path]::GetTempPath()) "$AppName-build-$PID"
# Not "setup": Windows' application compatibility shims every setup.exe to
# load DLLs such as version.dll unsafely, as Inno Setup warns (#863).
# launcher.cs and the app's WindowsSetupController use the same name.
$SetupName = "qunleashed_setup"
$SetupExe = Join-Path $TempDir "$SetupName.exe"
$PayloadZip = Join-Path $TempDir "payload.zip"
$VersionSource = Join-Path $TempDir "version.cs"
$StubExe = Join-Path $TempDir "launcher.exe"
$Marker = [System.Text.Encoding]::ASCII.GetBytes("`r`n__QUNLEASHED_PAYLOAD_BELOW__`r`n")

# Required, on a developer's machine too: without the setup the download can
# neither install nor update anything. An installed copy would still find it
# by name and download it, and its update window would not open: the copy
# says the update failed, and stays as it was.
$IsccCandidates = @(
    $env:ISCC_PATH,
    (Get-Command iscc -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1),
    (Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:ProgramFiles "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe")
)
$Iscc = $IsccCandidates | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path $_) } | Select-Object -First 1
if ([string]::IsNullOrWhiteSpace($Iscc)) {
    throw "Inno Setup's ISCC.exe was not found, and the Windows download carries the setup it builds. Install Inno Setup 6.3 or later, or set ISCC_PATH."
}

# Four numeric parts for the version resources of the setup and the download,
# which allow nothing else: `0.18.2-dev.109780` becomes `0.18.2.0`. The build
# number cannot ride in the fourth part - each is capped at 65535 and 0014 §6's
# numbers are all above that - so the full version goes in AppVersion and in
# the download's product version, which are what the uninstall entry and
# winget read.
$NumericName = ($VersionName -split '[-+]')[0]
if ($NumericName -notmatch '^\d+\.\d+\.\d+$') {
    throw "Cannot derive a numeric version from '$NumericName' for the version resources."
}

if (Test-Path $TempDir) {
    Remove-Item -Recurse -Force $TempDir
}
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

try {
    Write-Host "Using Inno Setup: $Iscc"
    & $Iscc /Qp `
        "/DAppVersion=$VersionName" `
        "/DNumericVersion=$NumericName.0" `
        "/DSourceDir=$BuildDir" `
        "/DOutputDir=$TempDir" `
        "/DOutputBaseFilename=$SetupName" `
        "/DRepoRoot=$RootDir" `
        (Join-Path $RootDir "windows\packaging\qunleashed.iss")
    if ($LASTEXITCODE -ne 0) {
        throw "Inno Setup failed with exit code $LASTEXITCODE."
    }
    if (-not (Test-Path $SetupExe)) {
        throw "Inno Setup reported success but wrote no $SetupExe."
    }

    # The bundle minus what only a build needs, and the setup beside the
    # executable. `windows/CMakeLists.txt` collects every target's PDB into
    # this directory so one upload covers the whole application; they are for
    # Sentry, not for a download, and they outweigh the thing being shipped.
    # The upload step runs after this script and reads the directory, not the
    # archive, so excluding them here costs nothing. The libraries and export
    # files are for the linker, and nothing loads them. qunleashed.iss
    # excludes the same three.
    #
    # `-Exclude` sees only the top level: directories go in whole, and the
    # check below refuses a build-only file inside one. Entries are named with
    # `/`, and each folder has one of its own, so an empty one reaches the
    # download too.
    #
    # Every listing has `-Force`, so a hidden or system file goes in like any
    # other: one silently absent from the shipped ZIP is the same class of
    # fault as one silently present in it. That is why the ZIP is written here
    # and not by Compress-Archive, which lists and reads without `-Force`: it
    # left a hidden file inside a folder out without a word, and, under the
    # Stop preference GitHub's pwsh sets, stopped the build on one at the top
    # (#864).
    $BuildOnly = @("*.pdb", "*.lib", "*.exp")
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    function Add-ToPayload($Zip, $Item, [string]$Name) {
        if ($Item.PSIsContainer) {
            $null = $Zip.CreateEntry("$Name/")
            foreach ($child in Get-ChildItem -LiteralPath $Item.FullName -Force) {
                Add-ToPayload $Zip $child "$Name/$($child.Name)"
            }
        }
        else {
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $Zip, $Item.FullName, $Name, [System.IO.Compression.CompressionLevel]::Optimal)
        }
    }
    $payload = [System.IO.Compression.ZipFile]::Open($PayloadZip, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($item in @(Get-ChildItem -Path $BuildDir -Exclude $BuildOnly -Force) + @(Get-Item -LiteralPath $SetupExe)) {
            Add-ToPayload $payload $item $item.Name
        }
    }
    finally {
        $payload.Dispose()
    }

    # The exclusion above is the only thing standing between a debug file and
    # a user, so it is asserted rather than trusted: a PDB nested inside a
    # subdirectory would slip past `-Exclude`, which only sees the top level.
    # And the app, its libraries and the setup have to be at the top: the
    # launcher looks for the app and the setup there, and the app opens its
    # libraries from beside itself.
    $zip = [System.IO.Compression.ZipFile]::OpenRead($PayloadZip)
    try {
        # `@(...)` because member enumeration over a one-entry collection
        # yields a scalar, and `-like` on a scalar returns a bool - the throw
        # below would then say "True" instead of naming the file.
        $entries = @($zip.Entries.FullName)
    }
    finally {
        $zip.Dispose()
    }
    $leaked = @($BuildOnly | ForEach-Object { $entries -like $_ })
    if ($leaked) {
        throw "Build-only files leaked into the download and would ship to users: $($leaked -join ', ')"
    }
    # A name twice is a stale file left in the build directory, an old setup
    # say, beside the one this run made: the launcher's setup lookup takes the
    # first, and its unpacking writes one over the other.
    $twice = @($entries | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($twice) {
        throw "The download's ZIP has $($twice -join ', ') more than once. Is a stale copy left in ${BuildDir}?"
    }
    foreach ($required in @("$AppName.exe", "$SetupName.exe") + $ExpectedDlls) {
        if ($entries -notcontains $required) {
            throw "The download's ZIP has no $required at its top level, where the launcher or the app looks for it."
        }
    }

    # The version resource the launcher would otherwise lack, so Explorer's
    # Properties, SmartScreen and winget's tooling see what the file is.
    @"
using System.Reflection;
[assembly: AssemblyTitle("qUnleashed")]
[assembly: AssemblyProduct("qUnleashed")]
[assembly: AssemblyCompany("DarkFlippers")]
[assembly: AssemblyVersion("$NumericName.0")]
[assembly: AssemblyFileVersion("$NumericName.0")]
[assembly: AssemblyInformationalVersion("$VersionName")]
"@ | Set-Content -Path $VersionSource -Encoding ASCII

    $cscPath = "${env:SystemRoot}\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    if (-not (Test-Path $cscPath)) {
        $cscPath = "${env:SystemRoot}\Microsoft.NET\Framework\v4.0.30319\csc.exe"
    }
    if (-not (Test-Path $cscPath)) {
        throw "csc.exe not found. Cannot compile the launcher."
    }
    & $cscPath /nologo /target:winexe /out:"$StubExe" `
        /win32icon:"$(Join-Path $RootDir 'windows\runner\resources\app_icon.ico')" `
        /reference:"System.IO.Compression.dll" `
        /reference:"System.IO.Compression.FileSystem.dll" `
        "$(Join-Path $RootDir 'windows\packaging\launcher.cs')" `
        "$VersionSource"
    if ($LASTEXITCODE -ne 0) {
        throw "C# compilation failed with exit code $LASTEXITCODE."
    }

    $stubBytes = [System.IO.File]::ReadAllBytes($StubExe)
    $stream = [System.IO.File]::Create($OutFile)
    try {
        $stream.Write($stubBytes, 0, $stubBytes.Length)
        $stream.Write($Marker, 0, $Marker.Length)
        $payload = [System.IO.File]::OpenRead($PayloadZip)
        try {
            $payload.CopyTo($stream)
        }
        finally {
            $payload.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }
}
finally {
    Remove-Item -Recurse -Force $TempDir -ErrorAction SilentlyContinue
}

Write-Host "Built the Windows download:"
Write-Host $OutFile
