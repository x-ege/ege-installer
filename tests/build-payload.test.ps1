# Actual NSIS build and archive checks (Windows PowerShell, NSIS, 7-Zip).
# No installer is executed and no real IDE is modified.
param(
    [Parameter(Mandatory=$true)][string]$SdkRoot,
    [string]$OldSdkRoot
)
$ErrorActionPreference = "Stop"
$SdkRoot = (Resolve-Path -LiteralPath $SdkRoot).Path
if ($OldSdkRoot) { $OldSdkRoot = (Resolve-Path -LiteralPath $OldSdkRoot).Path }
$repo = Split-Path -Parent $PSScriptRoot
$sevenZip = (Get-Command 7z.exe -ErrorAction SilentlyContinue).Source
if (!$sevenZip) { $sevenZip = Join-Path $env:ProgramFiles "7-Zip\7z.exe" }
if (!(Test-Path $sevenZip)) { throw "7-Zip required" }
$work = Join-Path ([IO.Path]::GetTempPath()) ("ege-installer-payload-review-" + [Guid]::NewGuid())
New-Item -ItemType Directory $work | Out-Null
try {
    foreach ($dir in @("scripts","src","assets")) {
        Copy-Item -LiteralPath (Join-Path $repo $dir) -Destination $work -Recurse
    }
    $build = Join-Path $work 'scripts\build.ps1'
    function Assert-SameFile([string]$Expected,[string]$Actual) {
        if (!(Test-Path -LiteralPath $Actual -PathType Leaf)) { throw "Missing extracted file: $Actual" }
        if ((Get-FileHash -LiteralPath $Expected -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $Actual -Algorithm SHA256).Hash) {
            throw "Payload bytes differ: $Actual"
        }
    }
    function Test-Payload([string]$InputRoot,[string]$Display,[bool]$Current,[bool]$UseDefault=$false) {
        $sourceVersion = (Get-Content -LiteralPath (Join-Path $InputRoot "version.txt") -Raw).Trim()
        if ($UseDefault) {
            & $build -XegeLibsPath $InputRoot
        } else {
            & $build -XegeLibsPath $InputRoot -Version $Display -ProductVersion "26.12.0.0"
        }
        $exe = Join-Path $work "dist\ege-installer-$Display.exe"
        if (!(Test-Path -LiteralPath $exe)) { throw "Installer not produced: $exe" }
        $numeric = if ($UseDefault) { [version]$sourceVersion } else { [version]"26.12.0.0" }
        $expectedBuild = if ($numeric.Build -lt 0) { 0 } else { $numeric.Build }
        $expectedRevision = if ($numeric.Revision -lt 0) { 0 } else { $numeric.Revision }
        $pe = (Get-Item -LiteralPath $exe).VersionInfo
        if ($pe.ProductMajorPart -ne $numeric.Major -or $pe.ProductMinorPart -ne $numeric.Minor -or
            $pe.ProductBuildPart -ne $expectedBuild -or $pe.ProductPrivatePart -ne $expectedRevision) {
            throw "Wrong PE numeric product version for display $Display"
        }
        $out = Join-Path $work ("extracted-" + $Display + "-" + [Guid]::NewGuid())
        & $sevenZip x -y "-o$out" $exe | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Archive extraction failed: $exe" }
        $root = Join-Path $out '$0'
        $libs = Join-Path $root 'libs'
        Assert-SameFile (Join-Path $InputRoot "version.txt") (Join-Path $libs "version.txt")
        if ((Get-Content -LiteralPath (Join-Path $root 'version.txt') -Raw) -notmatch ("(?m)^Version: " + [regex]::Escape($Display) + "\s*$")) {
            throw "Wrong installer display version: $Display"
        }
        $expectedDirs = @("msvc","mingw64","redpanda","codeblocks")
        if ($Current) { $expectedDirs += "clion" }
        $actualDirs = @(Get-ChildItem -LiteralPath (Join-Path $libs "lib") -Directory | ForEach-Object Name)
        if (Compare-Object $expectedDirs $actualDirs) { throw "Unexpected toolchain payload: $actualDirs" }
        if ($Current) {
            foreach ($file in @("LICENSE","THIRD_PARTY_NOTICES.md","source-commit.txt","source-submodules.txt",
                "lib\clion\libgraphics.a","lib\mingw64\compiler-target.txt","lib\mingw64\compiler-version.txt",
                "source\xege-$sourceVersion-source.tar.gz")) {
                Assert-SameFile (Join-Path $InputRoot $file) (Join-Path $libs $file)
            }
            foreach ($file in Get-ChildItem -LiteralPath (Join-Path $InputRoot 'licenses') -Recurse -File) {
                $relative = $file.FullName.Substring($InputRoot.Length + 1)
                Assert-SameFile $file.FullName (Join-Path $libs $relative)
            }
        } else {
            if (Test-Path -LiteralPath (Join-Path $libs "source")) { throw "Historical payload incorrectly selected current source" }
        }
        Write-Host "PASS source=$((Get-Content (Join-Path $InputRoot 'version.txt') -Raw).Trim()) display=$Display"
    }

    $currentVersion = (Get-Content -LiteralPath (Join-Path $SdkRoot "version.txt") -Raw).Trim()
    Test-Payload $SdkRoot $currentVersion $true $true
    foreach ($display in @("1.2.3","26.12.1","26.12.0-pr16")) {
        Test-Payload $SdkRoot $display $true
    }
    if ($OldSdkRoot) { Test-Payload $OldSdkRoot "26.12.0" $false }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
