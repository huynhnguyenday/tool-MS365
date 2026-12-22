[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [switch]$Apply,
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')]
    [string]$Repository = 'huynhnguyenday/tool-MS365',
    [string]$InstallDirectory = '',
    [int]$ParentProcessId = 0,
    [int]$Port = 8765,
    [switch]$Restart
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
if ([string]::IsNullOrWhiteSpace($InstallDirectory)) { $InstallDirectory = $PSScriptRoot }

function Get-InstalledVersion {
    $path = Join-Path $InstallDirectory 'VERSION'
    if (-not (Test-Path -LiteralPath $path)) { return [version]'0.0.0' }
    return [version]((Get-Content -LiteralPath $path -Raw).Trim())
}

$installed = Get-InstalledVersion
$headers = @{ 'User-Agent' = 'TeamsChannelManager-Updater'; 'Cache-Control' = 'no-cache' }
try {
    $commit = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/commits/main" -Headers $headers -TimeoutSec 20
    $revision = [string]$commit.sha
}
catch {
    # Git's public ref advertisement is independent of the REST API quota.
    # Read it directly so installed machines do not need Git or a GitHub token.
    Write-Verbose 'GitHub API unavailable; checking the public Git branch reference.'
    $refs = Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/$Repository.git/info/refs?service=git-upload-pack" -Headers $headers -TimeoutSec 20
    $refText = if ($refs.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($refs.Content) } else { [string]$refs.Content }
    $revision = [regex]::Match($refText, '([a-f0-9]{40}) refs/heads/main(?:\x00|\n)').Groups[1].Value
}
if ($revision -notmatch '^[a-f0-9]{40}$') { throw 'GitHub returned an invalid commit.' }
$latest = [version]((Invoke-RestMethod -Uri "https://raw.githubusercontent.com/$Repository/$revision/VERSION" -Headers $headers -TimeoutSec 20).Trim())
$revisionPath = Join-Path $InstallDirectory '.local/installed-revision.txt'
$installedRevision = if (Test-Path -LiteralPath $revisionPath) { (Get-Content -LiteralPath $revisionPath -Raw).Trim() } else { '' }
$changed = $latest -ge $installed -and ($latest -gt $installed -or $installedRevision -ne "$Repository@$revision")
$status = [ordered]@{
    repository = $Repository
    currentVersion = $installed.ToString()
    latestVersion = $latest.ToString()
    latestRevision = $revision
    updateAvailable = $changed
}

if ($CheckOnly) {
    $status | ConvertTo-Json -Compress
    exit 0
}

if (-not $Apply) { throw 'Specify -CheckOnly or -Apply.' }
if (-not $changed) {
    Write-Host "Version $installed is already current."
    exit 0
}

if ($ParentProcessId -gt 0) {
    Wait-Process -Id $ParentProcessId -ErrorAction SilentlyContinue
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("teams-channel-update-" + [guid]::NewGuid().ToString('N'))
$zipPath = Join-Path $tempRoot 'source.zip'
$extractPath = Join-Path $tempRoot 'source'
$backupRoot = Join-Path $InstallDirectory '.update-backup'
$backupPath = Join-Path $backupRoot ("v$installed-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N'))
$copiedFiles = [System.Collections.Generic.List[string]]::new()

try {
    New-Item -ItemType Directory -Path $tempRoot, $extractPath, $backupPath -Force | Out-Null
    Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/$Repository/archive/$revision.zip" -OutFile $zipPath -Headers $headers -TimeoutSec 120
    Expand-Archive -LiteralPath $zipPath -DestinationPath $extractPath -Force
    $sourceRoot = Get-ChildItem -LiteralPath $extractPath -Directory | Select-Object -First 1
    if (-not $sourceRoot) { throw 'Downloaded package does not contain a project directory.' }
    $packageVersion = [version]((Get-Content -LiteralPath (Join-Path $sourceRoot.FullName 'VERSION') -Raw).Trim())
    if ($packageVersion -ne $latest) { throw 'Downloaded package version differs from the checked version.' }
    $manifestPath = Join-Path $sourceRoot.FullName 'UPDATE-MANIFEST.txt'
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw 'Downloaded package is missing UPDATE-MANIFEST.txt.' }
    $files = @(Get-Content -LiteralPath $manifestPath | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
    if (-not $files.Count -or @($files | Select-Object -Unique).Count -ne $files.Count) { throw 'Empty or duplicate update manifest.' }
    foreach ($relativePath in $files) {
        if ([System.IO.Path]::IsPathRooted($relativePath) -or $relativePath.Contains('..') -or $relativePath -match '[:*?<>|"\x00-\x1f]' -or $relativePath -match '(^|[/\\])\.' -or $relativePath -match '(?i)\.(csv|lnk|log|pfx|p12|pem|key|cer|crt|der|bak|backup)$') { throw "Unsafe manifest path: $relativePath" }
        $source = Join-Path $sourceRoot.FullName $relativePath
        $target = Join-Path $InstallDirectory $relativePath
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Package file missing: $relativePath" }
        if (Test-Path -LiteralPath $target -PathType Leaf) {
            $backupFile = Join-Path $backupPath $relativePath
            $backupDirectory = Split-Path -Parent $backupFile
            New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
            Copy-Item -LiteralPath $target -Destination $backupFile -Force
        }
    }
    foreach ($relativePath in $files) {
        $source = Join-Path $sourceRoot.FullName $relativePath
        $target = Join-Path $InstallDirectory $relativePath
        $targetDirectory = Split-Path -Parent $target
        New-Item -ItemType Directory -Path $targetDirectory -Force | Out-Null
        $copiedFiles.Add($relativePath)
        Copy-Item -LiteralPath $source -Destination $target -Force
    }
    & (Join-Path $InstallDirectory 'scripts/Repair-LegacyLayout.ps1') -InstallDirectory $InstallDirectory -BackupDirectory $backupPath
    New-Item -ItemType Directory -Path (Split-Path -Parent $revisionPath) -Force | Out-Null
    [IO.File]::WriteAllText($revisionPath, "$Repository@$revision")
    Write-Host "Updated Teams Channel Manager from $installed to $latest. Backup: $backupPath"
}
catch {
    foreach ($relativePath in $copiedFiles) {
        $backupFile = Join-Path $backupPath $relativePath
        $target = Join-Path $InstallDirectory $relativePath
        if (Test-Path -LiteralPath $backupFile -PathType Leaf) {
            Copy-Item -LiteralPath $backupFile -Destination $target -Force
        } elseif (Test-Path -LiteralPath $target -PathType Leaf) {
            Remove-Item -LiteralPath $target -Force
        }
    }
    throw
}
finally {
    if (Test-Path -LiteralPath $tempRoot) {
        $resolvedTempRoot = [IO.Path]::GetFullPath($tempRoot)
        if ([IO.Path]::GetDirectoryName($resolvedTempRoot) -ine [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') -or [IO.Path]::GetFileName($resolvedTempRoot) -notmatch '^teams-channel-update-[a-f0-9]{32}$' -or ((Get-Item -LiteralPath $resolvedTempRoot).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected updater temporary directory.' }
        Remove-Item -LiteralPath $resolvedTempRoot -Recurse -Force
    }
}

if ($Restart) {
    $launcher = Join-Path $InstallDirectory 'app/Start-PrivateChannelMembersUI.ps1'
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoLogo', '-NoProfile', '-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $launcher + '"'), '-Port', $Port, '-SkipUpdateCheck') -WorkingDirectory $InstallDirectory -WindowStyle Hidden
}
