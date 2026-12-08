param(
    [string]$ZigPath = "",
    [switch]$DebugBuild
)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if (-not $ZigPath) { $ZigPath = Join-Path $project '.tools\zig\package\zig.exe' }
if (-not (Test-Path -LiteralPath $ZigPath)) {
    throw 'Zig was not found. Download a compatible Zig compiler from https://ziglang.org/download/ and supply -ZigPath (tested: 0.14.0-dev.2456+a68119f8f).'
}
$ZigPath = (Resolve-Path -LiteralPath $ZigPath).Path
$build = Join-Path $project 'windows\build'
$dist = Join-Path $project 'dist'
New-Item -ItemType Directory -Force -Path $build,$dist | Out-Null
$optimization = if ($DebugBuild) { '-O0' } else { '-O2' }
$common = @('c++','-std=c++17','-target','x86_64-windows-gnu','-DUNICODE','-D_UNICODE',$optimization)
foreach ($name in @('main','core','tls')) {
    Write-Host "Compiling $name.cpp locally..."
    & $ZigPath @common '-c' (Join-Path $project "windows\src\$name.cpp") '-o' (Join-Path $build "$name.o")
    if ($LASTEXITCODE -ne 0) { throw "Compilation failed: $name.cpp" }
}
Push-Location (Join-Path $project 'windows\assets')
try {
    & $ZigPath rc '/c65001' '/fo' (Join-Path $build 'GlassDrop.res') 'GlassDrop.rc'
    if ($LASTEXITCODE -ne 0) { throw 'Resource compilation failed.' }
} finally { Pop-Location }
Write-Host 'Linking GlassDrop.exe locally...'
& $ZigPath 'c++' '-target' 'x86_64-windows-gnu' '-municode' '-mwindows' '-Wl,--subsystem,windows' '-static' $optimization `
    (Join-Path $build 'main.o') (Join-Path $build 'core.o') (Join-Path $build 'tls.o') `
    (Join-Path $build 'GlassDrop.res') '-o' (Join-Path $dist 'GlassDrop.exe') `
    '-lws2_32' '-lsecur32' '-lcrypt32' '-lbcrypt' '-liphlpapi' '-lshell32' '-lole32' '-luuid' `
    '-lcomctl32' '-lcomdlg32' '-ldwmapi' '-lgdiplus' '-lgdi32' '-luser32' '-ladvapi32'
if ($LASTEXITCODE -ne 0) { throw 'Link failed.' }
Get-Item -LiteralPath (Join-Path $dist 'GlassDrop.exe') | Select-Object FullName,Length,LastWriteTime
