param([switch]$SkipBuild, [string]$ExePath = '', [string]$PackageVersion = '0.1.2')
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if (-not $ExePath) {
    if (-not $SkipBuild) { & (Join-Path $PSScriptRoot 'build-windows.ps1') }
    $ExePath = Join-Path $project 'dist\GlassDrop.exe'
} elseif (-not [IO.Path]::IsPathRooted($ExePath)) {
    $ExePath = Join-Path $project $ExePath
}
if ($PackageVersion -notmatch '^\d+\.\d+\.\d+$') { throw 'PackageVersion must use MAJOR.MINOR.PATCH.' }
$ExePath = (Resolve-Path -LiteralPath $ExePath).Path
$binaryVersion = (Get-Item -LiteralPath $ExePath).VersionInfo
$actualVersion = '{0}.{1}.{2}' -f $binaryVersion.FileMajorPart,$binaryVersion.FileMinorPart,$binaryVersion.FileBuildPart
if ($actualVersion -ne $PackageVersion) { throw "Executable version $actualVersion does not match package version $PackageVersion. Build the current executable first." }
$dist = Join-Path $project 'dist'
$package = Join-Path $dist "GlassDrop-$PackageVersion-Windows-x64"
New-Item -ItemType Directory -Force -Path $package | Out-Null
Copy-Item -LiteralPath $ExePath -Destination (Join-Path $package 'GlassDrop.exe') -Force
Copy-Item -LiteralPath (Join-Path $project 'README.md') -Destination (Join-Path $package 'README.md') -Force
Copy-Item -LiteralPath (Join-Path $project 'docs\TESTING.md') -Destination (Join-Path $package 'TESTING.md') -Force
$hash = (Get-FileHash -LiteralPath (Join-Path $package 'GlassDrop.exe') -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  GlassDrop.exe" | Set-Content -LiteralPath (Join-Path $package 'SHA256SUMS.txt') -Encoding Ascii
$archive = Join-Path $dist "GlassDrop-$PackageVersion-Windows-x64.zip"
Compress-Archive -LiteralPath $package -DestinationPath $archive -Force
Get-Item -LiteralPath (Join-Path $package 'GlassDrop.exe'),$archive | Select-Object FullName,Length,LastWriteTime
Write-Host "SHA-256: $hash"
