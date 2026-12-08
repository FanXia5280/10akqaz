param([switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if (-not $SkipBuild) { & (Join-Path $PSScriptRoot 'build-windows.ps1') }
$dist = Join-Path $project 'dist'
$exe = Join-Path $dist 'GlassDrop.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw 'Build dist/GlassDrop.exe first.' }
$package = Join-Path $dist 'GlassDrop-0.1.0-Windows-x64'
New-Item -ItemType Directory -Force -Path $package | Out-Null
Copy-Item -LiteralPath $exe -Destination (Join-Path $package 'GlassDrop.exe') -Force
Copy-Item -LiteralPath (Join-Path $project 'README.md') -Destination (Join-Path $package 'README.md') -Force
Copy-Item -LiteralPath (Join-Path $project 'docs\TESTING.md') -Destination (Join-Path $package 'TESTING.md') -Force
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'allow-private-network.ps1') -Destination (Join-Path $package 'allow-private-network.ps1') -Force
$hash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  GlassDrop.exe" | Set-Content -LiteralPath (Join-Path $package 'SHA256SUMS.txt') -Encoding Ascii
$archive = Join-Path $dist 'GlassDrop-0.1.0-Windows-x64.zip'
Compress-Archive -LiteralPath $package -DestinationPath $archive -Force
Get-Item -LiteralPath $exe,$archive | Select-Object FullName,Length,LastWriteTime
Write-Host "SHA-256: $hash"
