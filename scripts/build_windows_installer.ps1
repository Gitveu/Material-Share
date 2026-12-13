param(
    [switch]$SkipFlutterBuild,
    [string]$RustToolchain = ""
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

function Invoke-Cargo {
    param([string[]]$CargoArgs)
    if ($RustToolchain) {
        & cargo $RustToolchain @CargoArgs
    } else {
        $active = (& rustup show active-toolchain 2>$null)
        if ($active -match "-gnu" -and ((& rustup toolchain list 2>$null) -match "stable-x86_64-pc-windows-msvc")) {
            & cargo "+stable-x86_64-pc-windows-msvc" @CargoArgs
        } else {
            & cargo @CargoArgs
        }
    }
    if ($LASTEXITCODE -ne 0) { throw "cargo $($CargoArgs -join ' ') failed" }
}

function Find-ISCC {
    $cmd = Get-Command iscc -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
        "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
        "C:\Program Files\Inno Setup 6\ISCC.exe"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { return $c }
    }
    throw "Inno Setup 6 (ISCC.exe) not found. Install it with: winget install --id JRSoftware.InnoSetup --scope user"
}

Write-Host "==> 1/4 Building Rust native core (nearby_core.dll)..." -ForegroundColor Cyan
Invoke-Cargo @("build", "--release", "--manifest-path", "$Root\rust\Cargo.toml")

if (-not $SkipFlutterBuild) {
    Write-Host "==> 2/4 Building Flutter Windows Release (--tree-shake-icons)..." -ForegroundColor Cyan
    $FlutterAssetsCache = Join-Path $Root "build\flutter_assets"
    if (Test-Path $FlutterAssetsCache) { Remove-Item $FlutterAssetsCache -Recurse -Force }
    & flutter build windows --release --tree-shake-icons
    if ($LASTEXITCODE -ne 0) { throw "Flutter Windows release build failed" }
}

$ReleaseDir = Join-Path $Root "build\windows\x64\runner\Release"
$RustDll = Join-Path $Root "rust\target\release\nearby_core.dll"
Copy-Item -Path $RustDll -Destination (Join-Path $ReleaseDir "nearby_core.dll") -Force

$DistDir = Join-Path $Root "dist"
New-Item -ItemType Directory -Path $DistDir -Force | Out-Null

Write-Host "==> 3/4 Packing portable ZIP archive..." -ForegroundColor Cyan
$PortableZip = Join-Path $DistDir "MaterialShare-Portable-Windows-x64.zip"
if (Test-Path $PortableZip) { Remove-Item $PortableZip -Force }

Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory(
    $ReleaseDir,
    $PortableZip,
    [System.IO.Compression.CompressionLevel]::Optimal,
    $false
)

Write-Host "==> 4/4 Compiling Inno Setup installer (MaterialShare-Setup-Windows-x64.exe)..." -ForegroundColor Cyan
$Iscc = Find-ISCC
& $Iscc "$Root\windows\installer\material_share.iss"
if ($LASTEXITCODE -ne 0) { throw "Inno Setup build failed" }

$SetupExe = Join-Path $DistDir "MaterialShare-Setup-Windows-x64.exe"
$setupMb = [math]::Round((Get-Item $SetupExe).Length / 1MB, 2)
$zipMb = [math]::Round((Get-Item $PortableZip).Length / 1MB, 2)
Write-Host ""
Write-Host "Done!" -ForegroundColor Green
Write-Host "  Installer EXE : $SetupExe ($setupMb MB)"
Write-Host "  Portable ZIP  : $PortableZip ($zipMb MB)"
