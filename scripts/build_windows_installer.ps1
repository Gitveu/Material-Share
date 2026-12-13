param(
    [switch]$SkipFlutterBuild,
    [string]$RustToolchain = "+stable-x86_64-pc-windows-msvc"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

Write-Host "==> 1/4 Building Rust native core (nearby_core.dll)..." -ForegroundColor Cyan
& cargo $RustToolchain build --release --manifest-path "$Root\rust\Cargo.toml"
if ($LASTEXITCODE -ne 0) { throw "Rust core release build failed" }

if (-not $SkipFlutterBuild) {
    Write-Host "==> 2/4 Building Flutter Windows Release (--no-tree-shake-icons)..." -ForegroundColor Cyan
    & flutter build windows --release --no-tree-shake-icons
    if ($LASTEXITCODE -ne 0) { throw "Flutter Windows release build failed" }
}

$ReleaseDir = Join-Path $Root "build\windows\x64\runner\Release"
$RustDll = Join-Path $Root "rust\target\release\nearby_core.dll"
Copy-Item -Path $RustDll -Destination (Join-Path $ReleaseDir "nearby_core.dll") -Force

$DistDir = Join-Path $Root "dist"
New-Item -ItemType Directory -Path $DistDir -Force | Out-Null

Write-Host "==> 3/4 Packing release bundle into payload.zip..." -ForegroundColor Cyan
$PayloadZip = Join-Path $Root "installer\windows\payload.zip"
if (Test-Path $PayloadZip) { Remove-Item $PayloadZip -Force }

Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory(
    $ReleaseDir,
    $PayloadZip,
    [System.IO.Compression.CompressionLevel]::Optimal,
    $false
)

# Also save portable ZIP in dist/
$PortableZip = Join-Path $DistDir "QuickShare-Portable-Windows-x64.zip"
Copy-Item -Path $PayloadZip -Destination $PortableZip -Force

Write-Host "==> 4/4 Compiling single-file Portable EXE & Setup Installer EXE..." -ForegroundColor Cyan
& cargo $RustToolchain build --release --manifest-path "$Root\installer\windows\Cargo.toml"
if ($LASTEXITCODE -ne 0) { throw "Windows installer/portable build failed" }

$PortableExe = Join-Path $DistDir "QuickShare-Portable-Windows-x64.exe"
$SetupExe = Join-Path $DistDir "QuickShare-Setup-Windows-x64.exe"
Copy-Item -Path "$Root\installer\windows\target\release\quick_share_portable.exe" -Destination $PortableExe -Force
Copy-Item -Path "$Root\installer\windows\target\release\quick_share_installer.exe" -Destination $SetupExe -Force

$portableExeMb = [math]::Round((Get-Item $PortableExe).Length / 1MB, 2)
$setupMb = [math]::Round((Get-Item $SetupExe).Length / 1MB, 2)
$zipMb = [math]::Round((Get-Item $PortableZip).Length / 1MB, 2)
Write-Host ""
Write-Host "Done!" -ForegroundColor Green
Write-Host "  Portable EXE  : $PortableExe ($portableExeMb MB)"
Write-Host "  Portable ZIP  : $PortableZip ($zipMb MB)"
Write-Host "  Installer EXE : $SetupExe ($setupMb MB)"
