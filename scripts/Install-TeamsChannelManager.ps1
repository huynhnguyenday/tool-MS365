[CmdletBinding()]
param([string]$ShortcutPath = '')

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$installRoot = Split-Path -Parent $PSScriptRoot
$files = Get-Content -LiteralPath (Join-Path $installRoot 'UPDATE-MANIFEST.txt') | Where-Object { $_ -and -not $_.StartsWith('#') }
foreach ($file in $files) {
    if (-not (Test-Path -LiteralPath (Join-Path $installRoot $file) -PathType Leaf)) {
        throw "Installation is incomplete. Extract the complete ZIP first. Missing: $file"
    }
}
if (-not (Get-Module -ListAvailable -Name Microsoft.Graph.Authentication)) {
    Write-Host 'Installing Microsoft.Graph.Authentication for the current Windows user...'
    if (-not (Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue)) {
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null
    }
    Install-Module Microsoft.Graph.Authentication -Repository PSGallery -Scope CurrentUser -Force -AllowClobber
}
& (Join-Path $PSScriptRoot 'Create-TeamsChannelManagerShortcut.ps1') -ShortcutPath $ShortcutPath -Force
Write-Host 'Setup complete. Open Teams Channel Manager from your Desktop.'
