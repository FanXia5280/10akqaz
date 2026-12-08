param([string]$ExePath = '', [string]$OutputPath = '')
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if (-not $ExePath) { $ExePath = Join-Path $project 'dist\GlassDrop.exe' }
if (-not $OutputPath) { $OutputPath = Join-Path $project 'docs\windows-preview.png' }
$ExePath = (Resolve-Path -LiteralPath $ExePath).Path
$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputPath) | Out-Null
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class GlassDropWindowTest {
    public delegate bool EnumProc(IntPtr hwnd,IntPtr param);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left,Top,Right,Bottom; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback,IntPtr param);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint processId);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,StringBuilder text,int length);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd,IntPtr hdc,uint flags);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll",SetLastError=true)] public static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp,uint flags,uint timeout,out IntPtr result);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp);
    public static IntPtr MainWindow(uint processId) {
        IntPtr result=IntPtr.Zero;
        EnumWindows((h,p)=>{uint id;GetWindowThreadProcessId(h,out id);if(id==processId && IsWindowVisible(h)){var cls=new StringBuilder(256);GetClassName(h,cls,cls.Capacity);if(cls.ToString()=="GlassDrop.Window"){result=h;return false;}}return true;},IntPtr.Zero);
        return result;
    }
}
'@
function Save-AppWindow([IntPtr]$Window,[string]$Path) {
    $rect = [GlassDropWindowTest+Rect]::new()
    if (-not [GlassDropWindowTest]::GetWindowRect($Window,[ref]$rect)) { throw 'GetWindowRect failed.' }
    $bitmap = [System.Drawing.Bitmap]::new($rect.Right-$rect.Left,$rect.Bottom-$rect.Top)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        $hdc = $graphics.GetHdc()
        try { if (-not [GlassDropWindowTest]::PrintWindow($Window,$hdc,2)) { throw 'PrintWindow failed.' } }
        finally { $graphics.ReleaseHdc($hdc) }
        $bitmap.Save($Path,[System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
$app = Start-Process -FilePath $ExePath -PassThru
$window = [IntPtr]::Zero
$failure = $null
try {
    # Input-idle can occur before certificate initialization and window creation finish.
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        $app.Refresh()
        if ($app.HasExited) { throw ('GlassDrop exited during startup: '+$app.ExitCode) }
        $window = [GlassDropWindowTest]::MainWindow($app.Id)
        if ($window -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 100 }
    } while ($window -eq [IntPtr]::Zero -and [DateTime]::UtcNow -lt $deadline)
    if ($window -eq [IntPtr]::Zero) { throw 'No GlassDrop main window appeared within 30 seconds.' }
    Start-Sleep -Milliseconds 500
    Save-AppWindow $window $OutputPath
    Write-Host 'PASS: actual GlassDrop.Window appeared and rendered.'
    $scale = [GlassDropWindowTest]::GetDpiForWindow($window)/96.0
    $pages = @(
        @{ Name='receive'; Y=200 },
        @{ Name='devices'; Y=253 },
        @{ Name='settings'; Y=306 },
        @{ Name='send'; Y=147 }
    )
    foreach ($page in $pages) {
        $xpos = [int](100*$scale); $ypos = [int]($page.Y*$scale)
        $messageResult = [IntPtr]::Zero
        $sent = [GlassDropWindowTest]::SendMessageTimeout($window,0x0202,[IntPtr]::Zero,[IntPtr](($ypos -shl 16) -bor $xpos),2,3000,[ref]$messageResult)
        if ($sent -eq [IntPtr]::Zero) { throw ('Page click timed out: '+$page.Name) }
        Start-Sleep -Milliseconds 400
        $app.Refresh()
        if ($app.HasExited -or -not $app.Responding) { throw ('The application stopped responding on page: '+$page.Name) }
        $pagePath = if ($page.Name -eq 'send') { $OutputPath } else { Join-Path (Split-Path -Parent $OutputPath) ('windows-'+$page.Name+'.png') }
        Save-AppWindow $window $pagePath
        Write-Host ('PASS: responsive navigation and capture: '+$page.Name)
    }
} catch { $failure = $_ }
finally {
    $app.Refresh()
    if (-not $app.HasExited) {
        if ($window -ne [IntPtr]::Zero) { [void][GlassDropWindowTest]::PostMessage($window,0x0010,[IntPtr]::Zero,[IntPtr]::Zero) }
        if (-not $app.WaitForExit(10000)) {
            $app.Kill()
            if (-not $failure) { $failure = 'The application did not stop cleanly within 10 seconds.' }
        } elseif ($app.ExitCode -ne 0 -and -not $failure) { $failure = 'Application exit code: '+$app.ExitCode }
    }
}
if ($failure) { throw $failure }
Write-Host ('PASS: normal window close and clean exit; screenshot: '+$OutputPath)
