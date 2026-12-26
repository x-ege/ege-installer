# EGE Installer Build Script (NSIS)
# 使用 NSIS 打包 HTA 安装界面
#
# 用法:
#   .\build.ps1                                    # 使用 xege_libs/version.txt 中的版本号
#   .\build.ps1 -Version "1.2.3"                   # 手动指定版本号（覆盖 version.txt）
#   .\build.ps1 -XegeLibsPath "C:\path\to\libs"    # 自定义库路径 (CI)

param(
    [string]$OutputDir = "dist",
    [string]$Version,                              # 可选：手动指定版本（优先级高于 version.txt）
    [string]$ProductVersion,                       # NSIS-compatible version (X.X.X.X)
    [string]$XegeLibsPath                          # 可选：自定义 xege_libs 路径
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptDir
$SrcDir = Join-Path $ProjectRoot "src"

# 验证目录是否是有效的 EGE 库目录
function Test-EgeLibsDirectory {
    param([string]$Path)
    
    if (-not (Test-Path $Path)) {
        return $false
    }
    
    # 检查必需的目录和文件
    $requiredDirs = @("include", "lib")
    $requiredFiles = @("version.txt")
    
    foreach ($dir in $requiredDirs) {
        if (-not (Test-Path (Join-Path $Path $dir))) {
            return $false
        }
    }
    
    foreach ($file in $requiredFiles) {
        if (-not (Test-Path (Join-Path $Path $file))) {
            return $false
        }
    }
    
    # 额外验证：检查 include 目录下是否有 ege.h
    $egeHeader = Join-Path $Path "include\ege.h"
    if (-not (Test-Path $egeHeader)) {
        return $false
    }
    
    return $true
}

# 确定 EGE 库目录
if ($XegeLibsPath) {
    # 处理 Unix 风格路径 (如 /c/Users/...)
    if ($XegeLibsPath -match "^/([a-zA-Z])/") {
        $driveLetter = $matches[1].ToUpper()
        $XegeLibsPath = $XegeLibsPath -replace "^/[a-zA-Z]/", "${driveLetter}:\\"
        $XegeLibsPath = $XegeLibsPath.Replace("/", "\")
    }
    if (-not (Test-EgeLibsDirectory $XegeLibsPath)) {
        Write-Host "Error: Invalid EGE libs directory: $XegeLibsPath" -ForegroundColor Red
        Write-Host "" 
        Write-Host "Please ensure the directory contains:" -ForegroundColor Yellow
        Write-Host "  - include/ (with ege.h)" -ForegroundColor Gray
        Write-Host "  - lib/" -ForegroundColor Gray
        Write-Host "  - version.txt" -ForegroundColor Gray
        Write-Host "" 
        exit 1
    }
    $EgeLibsDir = $XegeLibsPath
} else {
    # 尝试多个可能的路径
    $ParentDir = Split-Path -Parent $ProjectRoot
    $candidatePaths = @(
        (Join-Path $ParentDir "xege_libs"),  # ../xege_libs (默认)
        $ParentDir                            # .. (如果父目录本身就是 xege-sdk)
    )
    
    $EgeLibsDir = $null
    foreach ($candidate in $candidatePaths) {
        if (Test-EgeLibsDirectory $candidate) {
            $EgeLibsDir = $candidate
            break
        }
    }
    
    if (-not $EgeLibsDir) {
        Write-Host "Error: Could not find valid EGE libs directory." -ForegroundColor Red
        Write-Host ""
        Write-Host "Searched locations:" -ForegroundColor Yellow
        foreach ($path in $candidatePaths) {
            Write-Host "  - $path" -ForegroundColor Gray
        }
        Write-Host ""
        Write-Host "Please ensure the directory contains:" -ForegroundColor Yellow
        Write-Host "  - include/ (with ege.h)" -ForegroundColor Gray
        Write-Host "  - lib/" -ForegroundColor Gray
        Write-Host "  - version.txt" -ForegroundColor Gray
        Write-Host ""
        Write-Host "Or specify path explicitly with -XegeLibsPath parameter" -ForegroundColor Yellow
        exit 1
    }
}

# The installer is a Windows-only distribution. Fail before assembling an
# incomplete payload; never silently reuse an older or cross-platform library.
$WindowsLibDirs = @("msvc", "mingw64", "codeblocks", "redpanda")
$RequiredPayload = @(
    "include\ege.h", "include\graphics.h", "include\ege\types.h",
    "include\ege\stdint.h", "include\ege\egecontrolbase.h", "include\ege\button.h",
    "include\ege\label.h", "include\ege\sys_edit.h", "include\ege\fps.h",
    "include\ege\camera_capture.h",
    "lib\msvc\x86\graphics.lib", "lib\msvc\x86\graphicsd.lib",
    "lib\msvc\x64\graphics.lib", "lib\msvc\x64\graphicsd.lib",
    "lib\mingw64\libgraphics.a", "lib\codeblocks\libgraphics.a",
    "lib\redpanda\libgraphics.a"
)
foreach ($relativePath in $RequiredPayload) {
    $file = Join-Path $EgeLibsDir $relativePath
    if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
        (Get-Item -LiteralPath $file).Length -le 0) {
        throw "Incomplete XEGE Windows SDK payload: $relativePath"
    }
}

# 从 xege_libs/version.txt 读取 EGE 库版本号
$VersionSource = "default"
if (-not $Version) {
    $versionFilePath = Join-Path $EgeLibsDir "version.txt"
    if (Test-Path $versionFilePath) {
        try {
            $Version = (Get-Content $versionFilePath -Raw).Trim()
            $VersionSource = "version.txt"
        } catch {
            $Version = "1.0.0"
            $VersionSource = "fallback (version.txt read error)"
        }
    } else {
        $Version = "1.0.0"
        $VersionSource = "fallback (version.txt not found)"
    }
} else {
    $VersionSource = "parameter"
}

# Current 26.12 distribution has independent CLion and Red Panda archives
# and must carry the complete SDK redistribution/source notices. Preserve the
# historical 25.11 PR baseline build without pretending it is 26.12.
$versionPrefix = [regex]::Match($Version, '^\d+\.\d+')
$RequiresCurrentPayload = $versionPrefix.Success -and ([version]$versionPrefix.Value -ge [version]'26.12')
$LegalFiles = @("LICENSE", "THIRD_PARTY_NOTICES.md", "source-commit.txt", "source-submodules.txt")
$LegalDirs = @("licenses", "source")
if ($RequiresCurrentPayload) {
    $WindowsLibDirs += "clion"
    $sourceVersion = [regex]::Match($Version, '^\d+\.\d+\.\d+').Value
    if (!$sourceVersion) { throw "Current SDK source version invalid: $Version" }
    $CurrentRequired = @("lib\clion\libgraphics.a") + $LegalFiles +
        @("source\xege-$sourceVersion-source.tar.gz")
    foreach ($relativePath in $CurrentRequired) {
        $file = Join-Path $EgeLibsDir $relativePath
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -le 0) {
            throw "Incomplete current XEGE SDK or redistribution payload: $relativePath"
        }
    }
    if (-not (Get-ChildItem -LiteralPath (Join-Path $EgeLibsDir "licenses") -File -Recurse)) {
        throw "Missing third-party license texts"
    }
}

$LogFile = Join-Path $ProjectRoot "logs\build.log"

# 初始化日志
New-Item -ItemType Directory -Path (Join-Path $ProjectRoot "logs") -Force | Out-Null
"=== Build started at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ===" | Out-File $LogFile

# 如果未提供产品版本，从 Version 中生成
if (-not $ProductVersion) {
    $ProductVersion = $Version -replace "[^0-9.]", "" -replace "\.+", "."
    # 移除前导零
    try {
        $ProductVersion = ($ProductVersion.Split('.') | ForEach-Object { [int]$_ }) -join '.'
    } catch { }
    if ($ProductVersion -notmatch "^\d+\.\d+\.\d+") {
        $ProductVersion = "1.0.0"
    }
    # 确保是 4 段版本号
    $parts = $ProductVersion.Split('.')
    if ($parts.Length -eq 3) {
        $ProductVersion = "$ProductVersion.0"
    } elseif ($parts.Length -lt 3) {
        $ProductVersion = "1.0.0.0"
    }
}

function Log($msg, $color) {
    if ($color) {
        Write-Host $msg -ForegroundColor $color
    } else {
        Write-Host $msg
    }
    $msg | Out-File $LogFile -Append
}

Log "=== EGE Installer Build Script (NSIS) ==="
Log "Project Root: $ProjectRoot"
Log "Source Dir: $SrcDir"
Log "EGE Libs Dir: $EgeLibsDir"
Log "Display Version: $Version (source: $VersionSource)"
Log "Product Version: $ProductVersion"
Log ""

# 检查 NSIS
$nsisPath = $null
$nsisPaths = @(
    "C:\Program Files (x86)\NSIS\makensis.exe",
    "C:\Program Files\NSIS\makensis.exe",
    (Get-Command "makensis.exe" -ErrorAction SilentlyContinue).Source
)

foreach ($path in $nsisPaths) {
    if ($path -and (Test-Path $path)) {
        $nsisPath = $path
        break
    }
}

if (-not $nsisPath) {
    Log "Error: NSIS not found."
    Log ""
    Log "请安装 NSIS："
    Log "  1. 下载: https://nsis.sourceforge.io/Download"
    Log "  2. 或使用 winget: winget install NSIS.NSIS"
    Log "  3. 或使用 scoop: scoop install nsis"
    Log ""
    exit 1
}

Log "Using NSIS: $nsisPath"

# EgeLibsDir 已在前面通过 Test-EgeLibsDirectory 验证，这里不需要再次检查

# 创建输出目录
$OutputPath = Join-Path $ProjectRoot $OutputDir
if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath | Out-Null
}

# 创建临时打包目录（在项目内，NSIS 脚本使用相对路径）
$TempDir = Join-Path $ProjectRoot "temp"
if (Test-Path $TempDir) {
    Remove-Item -Recurse -Force $TempDir
}
New-Item -ItemType Directory -Path $TempDir | Out-Null

Log ""
Log "Building package..."
Log "Temp directory: $TempDir"

try {
    # 生成 Dev-C++ 模板图标
    Log "  Generating Dev-C++ template icon..."
    $iconScriptPath = Join-Path $ScriptDir "generate-icon.ps1"
    if (Test-Path $iconScriptPath) {
        try {
            & $iconScriptPath
            $iconPath = Join-Path $ProjectRoot "assets\templates\devcpp\ege-template.ico"
            if (Test-Path $iconPath) {
                $iconSize = (Get-Item $iconPath).Length
                Log "    Generated: ege-template.ico ($iconSize bytes)"
            } else {
                Log "    Warning: Icon not generated" "Yellow"
            }
        } catch {
            Log "    Warning: Failed to generate icon - $($_.Exception.Message)" "Yellow"
        }
    } else {
        Log "    Warning: Icon generator script not found" "Yellow"
    }

    # 复制安装程序源文件
    Log "  Copying installer files..."
    $InstallDir = Join-Path $TempDir "installer"
    New-Item -ItemType Directory -Path $InstallDir | Out-Null
    
    Copy-Item "$SrcDir\setup.hta" $InstallDir -Force
    Copy-Item "$SrcDir\detector.js" $InstallDir -Force
    Copy-Item "$SrcDir\installer.js" $InstallDir -Force
    Copy-Item "$SrcDir\ui.js" $InstallDir -Force

    # 复制 assets（图标 / 模板 / 文档等）到临时根目录，供 NSIS 解压到 $TEMP\...\assets
    Log "  Copying assets..."
    $AssetsDir = Join-Path $ProjectRoot "assets"
    if (-not (Test-Path $AssetsDir)) {
        throw "Assets directory not found: $AssetsDir"
    }
    Copy-Item $AssetsDir (Join-Path $TempDir "assets") -Recurse -Force
    
    # 验证文件
    $htaSize = (Get-Item "$InstallDir\setup.hta").Length
    Log "  setup.hta: $htaSize bytes"
    
    # 复制 EGE 库文件
    Log "  Copying EGE library files..."
    $LibsDir = Join-Path $TempDir "libs"
    New-Item -ItemType Directory -Path $LibsDir | Out-Null
    
    Copy-Item "$EgeLibsDir\include" "$LibsDir\include" -Recurse
    $WindowsLibPath = Join-Path $LibsDir "lib"
    New-Item -ItemType Directory -Path $WindowsLibPath | Out-Null
    foreach ($libDir in $WindowsLibDirs) {
        Copy-Item -LiteralPath (Join-Path (Join-Path $EgeLibsDir "lib") $libDir) -Destination $WindowsLibPath -Recurse
    }

    # NSIS recursively extracts libs/, including exact license and source files.
    if ($RequiresCurrentPayload) {
        foreach ($relativePath in ($LegalFiles + $LegalDirs)) {
            Copy-Item -LiteralPath (Join-Path $EgeLibsDir $relativePath) -Destination $LibsDir -Recurse
        }
    }

    # 创建版本信息文件
    @"
EGE Installer
Version: $Version
Build Date: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
"@ | Out-File -FilePath "$TempDir\version.txt" -Encoding UTF8
    
    # 调用 NSIS 编译
    Log "  Compiling with NSIS..."
    $nsiScript = Join-Path $ScriptDir "installer.nsi"
    
    # 切换到脚本目录执行 NSIS（因为 nsi 文件使用相对路径）
    Push-Location $ScriptDir
    
    try {
        $nsisArgs = @(
            "/DVERSION=$Version",
            "/DPRODUCT_VERSION=$ProductVersion",
            "/V2",
            $nsiScript
        )
        Log "  NSIS arguments: $($nsisArgs -join ' ')"
        $output = & $nsisPath $nsisArgs 2>&1
        $exitCode = $LASTEXITCODE
        
        Log "  NSIS output:"
        $output | ForEach-Object { Log "    $_" }
        
        if ($exitCode -ne 0) {
            throw "NSIS compilation failed with exit code $exitCode"
        }
    } finally {
        Pop-Location
    }
    
    $FinalPath = Join-Path $OutputPath "ege-installer-$Version.exe"
    
    if (-not (Test-Path $FinalPath)) {
        throw "Output file not created: $FinalPath"
    }
    
    Log ""
    Log "Build completed!"
    Log "Output: $FinalPath"
    
    # 显示文件大小
    $fileSize = (Get-Item $FinalPath).Length
    $fileSizeKB = [math]::Round($fileSize / 1024, 2)
    $fileSizeMB = [math]::Round($fileSize / 1024 / 1024, 2)
    Log "Size: $fileSizeMB MB ($fileSizeKB KB)"
    
} catch {
    Log "ERROR: $_"
    throw
} finally {
    # 注：不删除临时目录，保留用于调试检查
    # Temp 目录路径: $TempDir
    Log ""
    Log "Temp directory retained at: $TempDir"
}
