param([string]$ExePath = '')
$ErrorActionPreference = 'Stop'
if (-not $ExePath) { $ExePath = Join-Path $PSScriptRoot 'GlassDrop.exe' }
if (-not (Test-Path -LiteralPath $ExePath)) { throw 'GlassDrop.exe was not found beside this script.' }
$resolvedExe = (Resolve-Path -LiteralPath $ExePath).Path
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run PowerShell as administrator once to add the private-network firewall rule.'
}
$ruleName = 'GlassDrop-LAN-HTTPS'
$existing = Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue
if ($existing) {
    Set-NetFirewallRule -Name $ruleName -Enabled True -Profile Private -Action Allow
    $existing | Get-NetFirewallApplicationFilter | Set-NetFirewallApplicationFilter -Program $resolvedExe
    $existing | Get-NetFirewallAddressFilter | Set-NetFirewallAddressFilter -RemoteAddress LocalSubnet
} else {
    New-NetFirewallRule -Name $ruleName -DisplayName 'GlassDrop HTTPS (Private LAN only)' -Direction Inbound -Action Allow -Profile Private -Protocol TCP -LocalPort 39875 -RemoteAddress LocalSubnet -Program $resolvedExe | Out-Null
}
Write-Host 'GlassDrop can now receive HTTPS connections from the local subnet on private networks.'
