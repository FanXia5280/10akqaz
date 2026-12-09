param(
    [string]$ZigPath = "",
    [switch]$DebugBuild,
    [string]$OutputPath = "",
    [string]$BuildDirectory = "",
    [switch]$ObjectsOnly
)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if (-not $ZigPath) { $ZigPath = Join-Path $project '.tools\zig\package\zig.exe' }
if (-not (Test-Path -LiteralPath $ZigPath)) {
    throw 'Zig was not found. Download a compatible Zig compiler from https://ziglang.org/download/ and supply -ZigPath (tested: 0.14.0-dev.2456+a68119f8f).'
}
$ZigPath = (Resolve-Path -LiteralPath $ZigPath).Path
# Relative custom paths are resolved from the project root, independent of the caller.
if (-not $BuildDirectory) { $BuildDirectory = Join-Path $project 'windows\build' }
elseif (-not [IO.Path]::IsPathRooted($BuildDirectory)) { $BuildDirectory = Join-Path $project $BuildDirectory }
$build = [IO.Path]::GetFullPath($BuildDirectory)
if (-not $OutputPath) { $OutputPath = Join-Path $project 'dist\GlassDrop.exe' }
elseif (-not [IO.Path]::IsPathRooted($OutputPath)) { $OutputPath = Join-Path $project $OutputPath }
$OutputPath = [IO.Path]::GetFullPath($OutputPath)
if ([IO.Path]::GetExtension($OutputPath) -ne '.exe') { throw '-OutputPath must end in .exe.' }
if (-not $ObjectsOnly) {
    $activeOutput = @(Get-Process | Where-Object { $_.Path -and $_.Path -eq $OutputPath })
    if ($activeOutput.Count) {
        throw "The output executable is running (PID $($activeOutput.Id -join ', ')). Use -OutputPath and -BuildDirectory for an isolated build."
    }
    if (Test-Path -LiteralPath $OutputPath) {
        # Also protects an image opened through a hard link or a different path.
        try {
            $outputProbe = [IO.File]::Open($OutputPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read)
            $outputProbe.Dispose()
        } catch { throw "Cannot safely replace the output executable. Use -OutputPath for an isolated build. $($_.Exception.Message)" }
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputPath) | Out-Null
}
New-Item -ItemType Directory -Force -Path $build | Out-Null
$optimization = if ($DebugBuild) { '-O0' } else { '-O2' }
$common = @('c++','-std=c++17','-target','x86_64-windows-gnu','-DUNICODE','-D_UNICODE',$optimization)
foreach ($name in @('main','firewall','core','tls')) {
    Write-Host "Compiling $name.cpp locally..."
    & $ZigPath @common '-c' (Join-Path $project "windows\src\$name.cpp") '-o' (Join-Path $build "$name.o")
    if ($LASTEXITCODE -ne 0) { throw "Compilation failed: $name.cpp" }
}
Push-Location (Join-Path $project 'windows\assets')
try {
    & $ZigPath rc '/c65001' '/fo' (Join-Path $build 'GlassDrop.res') 'GlassDrop.rc'
    if ($LASTEXITCODE -ne 0) { throw 'Resource compilation failed.' }
} finally { Pop-Location }
if ($ObjectsOnly) { Write-Host "Object and resource compilation passed: $build"; return }
Write-Host "Linking $OutputPath locally..."
& $ZigPath 'c++' '-target' 'x86_64-windows-gnu' '-municode' '-mwindows' '-Wl,--subsystem,windows' '-static' $optimization `
    (Join-Path $build 'main.o') (Join-Path $build 'firewall.o') (Join-Path $build 'core.o') (Join-Path $build 'tls.o') `
    (Join-Path $build 'GlassDrop.res') '-o' $OutputPath `
    '-lws2_32' '-lsecur32' '-lcrypt32' '-lbcrypt' '-liphlpapi' '-lshell32' '-lole32' '-loleaut32' '-luuid' `
    '-lcomctl32' '-lcomdlg32' '-ldwmapi' '-lgdiplus' '-lgdi32' '-luser32' '-ladvapi32'
if ($LASTEXITCODE -ne 0) { throw 'Link failed.' }
Get-Item -LiteralPath $OutputPath | Select-Object FullName,Length,LastWriteTime
