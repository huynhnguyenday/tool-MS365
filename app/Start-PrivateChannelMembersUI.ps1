[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 8765,
    [switch]$SkipUpdateCheck
)

$ErrorActionPreference = 'Stop'
# Run before loading application code so this process always uses the updated files.
if (-not $SkipUpdateCheck) {
    $installRoot = Split-Path -Parent $PSScriptRoot
    Write-Host 'Checking GitHub for updates...'
    $activeListener = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
    if ($activeListener.Count) {
        $listenerProcessIds = @($activeListener | Select-Object -ExpandProperty OwningProcess -Unique)
        $httpSysListener = $listenerProcessIds -contains 4
        if ($httpSysListener) {
            # HttpListener registers with HTTP.sys, so TCP reports System (PID 4).
            # Locate this installation's PowerShell host rather than stopping System.
            $scriptPattern = '(?i)(?:"' + [regex]::Escape($PSCommandPath) + '"|(?<!\S)' + [regex]::Escape($PSCommandPath) + '(?=\s|$))'
            $serverProcesses = @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" | Where-Object {
                $_.ProcessId -ne $PID -and $_.CommandLine -match $scriptPattern -and (
                    ($_.CommandLine -match '(?i)(?:^|\s)-Port\s+"?(\d+)"?(?=\s|$)' -and [int]$Matches[1] -eq $Port) -or
                    ($Port -eq 8765 -and $_.CommandLine -notmatch '(?i)(?:^|\s)-Port\b')
                )
            })
            $listenerProcessIds = @($listenerProcessIds | Where-Object { $_ -ne 4 }) + @($serverProcesses | Select-Object -ExpandProperty ProcessId)
            $listenerProcessIds = @($listenerProcessIds | Select-Object -Unique)
        }
        foreach ($listenerProcessId in $listenerProcessIds) {
            if ($listenerProcessId -le 4 -or $listenerProcessId -eq $PID) {
                throw "Cannot stop reserved process $listenerProcessId on port $Port. Choose another port."
            }
            Write-Host "Stopping process $listenerProcessId on port $Port..."
            try {
                Stop-Process -Id $listenerProcessId -Force -ErrorAction Stop
            } catch {
                if (Get-Process -Id $listenerProcessId -ErrorAction SilentlyContinue) {
                    throw "Could not stop process $listenerProcessId on port ${Port}: $($_.Exception.Message)"
                }
            }
        }
        $portDeadline = [DateTime]::UtcNow.AddSeconds(10)
        while ($true) {
            if ($httpSysListener) {
                # Other HTTP.sys URL registrations may keep the TCP port open.
                # Test our exact URL instead of waiting for all of PID 4 to disappear.
                $probe = New-Object System.Net.HttpListener
                try {
                    $probe.Prefixes.Add("http://127.0.0.1:$Port/")
                    $probe.Start()
                    break
                } catch {
                    if ([DateTime]::UtcNow -ge $portDeadline) { throw "Could not release the application's HTTP URL on port ${Port}: $($_.Exception.Message)" }
                } finally { $probe.Close() }
            } elseif (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) {
                break
            }
            if ([DateTime]::UtcNow -ge $portDeadline) { throw "Port $Port is still in use after stopping its listener. Try opening the shortcut again." }
            Start-Sleep -Milliseconds 200
        }
    }
    & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installRoot 'Update-TeamsChannelManager.ps1') -Apply -InstallDirectory $installRoot
    if ($LASTEXITCODE -ne 0) { Write-Warning 'Could not update from GitHub. Starting the installed version.' }
    & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Port $Port -SkipUpdateCheck
    return
}
$script:GraphConnected = $false
$script:AppToken = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
$script:GraphScopes = @(
    'Team.Create'
    'Channel.Create'
    'Files.ReadWrite.All'
    'User.Read.All'
    'Team.ReadBasic.All'
    'Channel.ReadBasic.All'
    'ChannelMember.Read.All'
    'ChannelMember.ReadWrite.All'
    'TeamMember.Read.All'
    'TeamMember.ReadWriteNonOwnerRole.All'
    'TeamMember.ReadWrite.All'
    'User.ReadBasic.All'
    'User-PasswordProfile.ReadWrite.All'
)

. (Join-Path $PSScriptRoot 'ProjectWorkspace.ps1')

function ConvertTo-SearchText {
    param([AllowNull()][string]$Value)
    $text = $Value.ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD)
    $text = [regex]::Replace($text, '\p{M}', '').Replace([string][char]0x0111, 'd')
    return [regex]::Replace($text, '[^\p{L}\p{N}]', '')
}

function Send-JsonResponse {
    param(
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)]$Value,
        [int]$StatusCode = 200
    )

    $json = ConvertTo-Json -InputObject $Value -Depth 20 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Context.Response.StatusCode = $StatusCode
    $Context.Response.ContentType = 'application/json; charset=utf-8'
    $Context.Response.ContentLength64 = $bytes.Length
    $Context.Response.Headers['Cache-Control'] = 'no-store'
    $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Context.Response.Close()
}

function Read-JsonBody {
    param([Parameter(Mandatory = $true)]$Request)

    $reader = [System.IO.StreamReader]::new($Request.InputStream, $Request.ContentEncoding)
    try {
        $raw = $reader.ReadToEnd()
        if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
        return ($raw | ConvertFrom-Json)
    }
    finally {
        $reader.Dispose()
    }
}

function Get-PasswordResetSettings {
    param([Parameter(Mandatory = $true)][string]$RootDirectory)
    $settingsPath = Join-Path $RootDirectory '.local/password-reset.json'
    if (-not (Test-Path -LiteralPath $settingsPath -PathType Leaf)) { return @{ defaultPassword = '' } }
    try {
        $settings = [IO.File]::ReadAllText($settingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -eq $settings.defaultPassword) { return @{ defaultPassword = '' } }
        if ($settings.defaultPassword -isnot [string]) { throw 'Invalid local password setting.' }
        return @{ defaultPassword = $settings.defaultPassword }
    }
    catch { throw 'Could not read local password settings. Check .local/password-reset.json or enter the password manually.' }
}

function Add-MembershipTrace {
    param($Trace, [string]$Command, [string]$Status, [string]$Detail)
    if ($null -eq $Trace) { return }
    $Trace.Add(@{
        sequence = $Trace.Count + 1
        time = [DateTimeOffset]::Now.ToString('o')
        command = $Command
        status = $Status
        detail = $Detail
    })
}

function Invoke-MembershipGraphRequest {
    param([string]$Method, [string]$Uri, $Body, $Trace, [hashtable]$Headers = @{})
    $parameters = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject'; Headers = $Headers }
    # Log only the explicit membership payload, never authentication headers or context.
    $command = "Invoke-MgGraphRequest -Method $Method -Uri '" + $Uri.Replace("'", "''") + "' -OutputType PSObject"
    if ($null -ne $Body) {
        $json = ConvertTo-Json -InputObject $Body -Depth 5 -Compress
        $parameters.Body = $json
        $parameters.ContentType = 'application/json'
        $command += " -Body '" + $json.Replace("'", "''") + "' -ContentType 'application/json'"
    }
    try {
        $response = Invoke-MgGraphRequest @parameters
        $description = if ($Method -eq 'GET') {
            if ($Uri -match '/channels\?') { 'Đọc danh sách kênh và kiểm tra kênh riêng thuộc Team đã chọn.' }
            elseif ($Uri -match '/channels/.+/members') { 'Đọc danh sách thành viên kênh để kiểm tra người dùng đã có sẵn.' }
            else { 'Đọc danh sách thành viên Team để kiểm tra tư cách thành viên và quyền hiện tại.' }
        }
        elseif ($Method -eq 'DELETE') { 'Gỡ thành viên khỏi phạm vi Team hoặc private channel trong URI.' }
        elseif ($Method -eq 'PATCH') { 'Cập nhật quyền của thành viên trong phạm vi Team hoặc private channel trong URI.' }
        elseif ($Uri -match '/channels/.+/members') { 'Thêm người dùng vào private channel với quyền trong payload.' }
        else { 'Thêm người dùng vào Team với quyền trong payload; standard channel được kế thừa.' }
        Add-MembershipTrace -Trace $Trace -Command $command -Status 'success' -Detail $description
        return $response
    }
    catch {
        Add-MembershipTrace -Trace $Trace -Command $command -Status 'error' -Detail (Get-GraphErrorText -ErrorRecord $_)
        throw
    }
}

function Get-ReleaseNotes {
    param([string]$RootDirectory, [switch]$IncludeRemote)
    $notes = @{
        currentVersion = ([IO.File]::ReadAllText((Join-Path $RootDirectory 'VERSION'))).Trim()
        localMarkdown = ''
        remoteMarkdown = ''
        warning = ''
    }
    $localPath = Join-Path $RootDirectory 'CHANGELOG.md'
    if (Test-Path -LiteralPath $localPath -PathType Leaf) {
        $notes.localMarkdown = [IO.File]::ReadAllText($localPath, [Text.Encoding]::UTF8)
    }
    else { $notes.warning = 'Không tìm thấy lịch sử phiên bản trong bản cài đặt.' }
    if ($IncludeRemote) {
        try {
            $uri = 'https://raw.githubusercontent.com/huynhnguyenday/tool-MS365/main/CHANGELOG.md'
            $remote = [string](Invoke-RestMethod -Uri $uri -TimeoutSec 8 -Headers @{ 'User-Agent' = 'TeamsChannelManager-ReleaseNotes' })
            if ($remote.Length -gt 1048576) { throw 'Release notes exceed the supported size.' }
            $notes.remoteMarkdown = $remote
        }
        catch { $notes.warning = 'Chưa tải được ghi chú bản mới từ GitHub. Lịch sử trong bản cài đặt vẫn có thể đọc bên dưới.' }
    }
    return $notes
}

function Get-ScopedMembershipUsers {
    param([string]$TeamId, [string]$ChannelId)
    $parsedTeamId = [guid]::Empty
    if (-not [guid]::TryParse($TeamId, [ref]$parsedTeamId)) { throw 'A valid team ID is required.' }
    $teamPath = "https://graph.microsoft.com/v1.0/teams/$(Get-GraphPathValue $TeamId)"
    $membersUri = "$teamPath/members"
    if ($ChannelId) {
        $channels = @(Get-GraphPages -Uri "$teamPath/channels?`$select=id,membershipType")
        if (-not ($channels | Where-Object { [string]$_.id -eq $ChannelId -and $_.membershipType -eq 'private' })) {
            throw 'Select a private channel belonging to this team.'
        }
        $membersUri = "$teamPath/channels/$(Get-GraphPathValue $ChannelId)/members"
    }
    $users = foreach ($member in Get-GraphPages -Uri $membersUri) {
        if (-not $member.userId) { continue }
        @{
            id = [string]$member.userId
            membershipId = [string]$member.id
            displayName = if ($member.displayName) { [string]$member.displayName } else { [string]$member.userId }
            userPrincipalName = if ($member.userPrincipalName) { [string]$member.userPrincipalName } else { [string]$member.email }
            email = [string]$member.email
            role = if (@($member.roles) -contains 'owner') { 'owner' } else { 'member' }
            isGuest = @($member.roles) -contains 'guest'
        }
    }
    return @($users | Sort-Object @{ Expression = { [string]$_.displayName } }, @{ Expression = { [string]$_.id } })
}

function Invoke-ExistingMembershipChange {
    param(
        [ValidateSet('remove', 'update')][string]$Operation,
        $Assignments, [hashtable]$MembersById, [string]$MembersUri,
        $Users, $Trace, [string]$ScopeName
    )
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($assignment in $Assignments) {
        $userId = [string]$assignment.userId
        $user = $Users | Where-Object { [string]$_.id -eq $userId } | Select-Object -First 1
        $result = @{ channel = $ScopeName; user = [string]$user.userPrincipalName; status = ''; detail = '' }
        try {
            if (-not $MembersById.ContainsKey($userId)) {
                $result.status = if ($Operation -eq 'remove') { 'AlreadyAbsent' } else { 'NotMember' }
                $result.detail = if ($Operation -eq 'remove') { 'Người dùng không thuộc phạm vi này; không gửi lệnh gỡ.' } else { 'Người dùng chưa là thành viên; không thể đổi quyền và không tự động thêm.' }
                Add-MembershipTrace -Trace $Trace -Status 'info' -Detail $result.detail
            }
            else {
                $member = $MembersById[$userId]
                $isOwner = @($member.roles) -contains 'owner'
                $desiredOwner = [string]$assignment.role -eq 'owner'
                if ($Operation -eq 'update' -and $isOwner -eq $desiredOwner) {
                    $result.status = 'Unchanged'
                    $result.detail = 'Quyền hiện tại đã đúng lựa chọn; không gửi lệnh cập nhật.'
                    Add-MembershipTrace -Trace $Trace -Status 'info' -Detail $result.detail
                }
                else {
                    if ($isOwner -and ($Operation -eq 'remove' -or -not $desiredOwner)) {
                        $ownerCount = @($MembersById.Values | Where-Object { @($_.roles) -contains 'owner' }).Count
                        if ($ownerCount -le 1) { throw 'Không thể gỡ hoặc hạ quyền Owner cuối cùng. Hãy chỉ định một Owner khác trước.' }
                    }
                    if ($Operation -eq 'update' -and $desiredOwner -and (@($member.roles) -contains 'guest')) {
                        throw 'Không thể nâng tài khoản Guest thành Owner.'
                    }
                    if ([string]::IsNullOrWhiteSpace([string]$member.id)) { throw 'Microsoft Graph không trả về membership ID; chưa gửi lệnh thay đổi.' }
                    $uri = "$MembersUri/$(Get-GraphPathValue ([string]$member.id))"
                    if ($Operation -eq 'remove') {
                        Invoke-MembershipGraphRequest -Method DELETE -Uri $uri -Trace $Trace | Out-Null
                        $MembersById.Remove($userId)
                        $result.status = 'Removed'
                        $result.detail = 'Đã gỡ thành viên khỏi phạm vi đã chọn.'
                    }
                    else {
                        $roles = [string[]]@()
                        if ($desiredOwner) { $roles = [string[]]@('owner') }
                        $payload = @{ '@odata.type' = '#microsoft.graph.aadUserConversationMember'; roles = $roles }
                        Invoke-MembershipGraphRequest -Method PATCH -Uri $uri -Body $payload -Trace $Trace | Out-Null
                        $MembersById[$userId] = @{ id = [string]$member.id; userId = $userId; roles = $roles }
                        $result.status = 'Updated'
                        $result.detail = "Đã cập nhật quyền thành $($assignment.role)."
                    }
                }
            }
        }
        catch {
            $result.status = 'Error'
            $result.detail = Get-GraphErrorText -ErrorRecord $_
            Add-MembershipTrace -Trace $Trace -Status 'error' -Detail $result.detail
        }
        $results.Add($result)
    }
    return $results.ToArray()
}

function Invoke-ReaddMembership {
    param([string]$UserId, [string]$Role, [hashtable]$MembersById, [string]$MembersUri, $Trace)
    $roles = [string[]]@()
    if ($Role -eq 'owner') { $roles = [string[]]@('owner') }
    $oldMember = $null
    if ($MembersById.ContainsKey($UserId)) {
        $oldMember = $MembersById[$UserId]
        if (@($oldMember.roles) -contains 'owner') {
            if (@($MembersById.Values | Where-Object { @($_.roles) -contains 'owner' }).Count -le 1) {
                throw 'Không thể gỡ Owner cuối cùng để thêm lại. Hãy chỉ định Owner khác trước.'
            }
        }
        if ($Role -eq 'owner' -and @($oldMember.roles) -contains 'guest') { throw 'Không thể nâng Guest thành Owner.' }
        if (-not $oldMember.id) { throw 'Thiếu membership ID; chưa gỡ thành viên.' }
        Invoke-MembershipGraphRequest -Method DELETE -Uri "$MembersUri/$(Get-GraphPathValue ([string]$oldMember.id))" -Trace $Trace | Out-Null
        $MembersById.Remove($UserId)
        Add-MembershipTrace -Trace $Trace -Status 'success' -Detail 'Đã gỡ thành viên để thêm lại với quyền đã chọn.'
    }
    $payload = @{ '@odata.type' = '#microsoft.graph.aadUserConversationMember'; roles = $roles; 'user@odata.bind' = "https://graph.microsoft.com/v1.0/users('$UserId')" }
    try {
        $added = Invoke-MembershipGraphRequest -Method POST -Uri $MembersUri -Body $payload -Trace $Trace
        $MembersById[$UserId] = @{ id = [string]$added.id; userId = $UserId; roles = $roles }
    }
    catch {
        $failure = Get-GraphErrorText -ErrorRecord $_
        if ($null -ne $oldMember) {
            try {
                $payload.roles = [string[]]@($oldMember.roles)
                $restored = Invoke-MembershipGraphRequest -Method POST -Uri $MembersUri -Body $payload -Trace $Trace
                $MembersById[$UserId] = @{ id = [string]$restored.id; userId = $UserId; roles = $oldMember.roles }
            }
            catch {
                throw "Đã gỡ nhưng thêm quyền mới thất bại: $failure. Khôi phục cũng thất bại: $(Get-GraphErrorText -ErrorRecord $_)"
            }
            throw "Thêm quyền mới thất bại: $failure. Đã khôi phục thành viên với quyền cũ."
        }
        throw $failure
    }
    if ($null -ne $oldMember) { return "Đã gỡ và thêm lại với quyền $Role." }
    return "Đã thêm với quyền $Role."
}

function Get-GraphPages {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [hashtable]$Headers = @{},
        $Trace = $null
    )

    $items = [System.Collections.Generic.List[object]]::new()
    $next = $Uri
    while ($next) {
        $page = Invoke-MembershipGraphRequest -Method GET -Uri $next -Headers $Headers -Trace $Trace
        foreach ($item in $page.value) { $items.Add($item) }
        $next = $page.'@odata.nextLink'
    }
    return $items.ToArray()
}

function Get-GraphPathValue {
    param([Parameter(Mandatory = $true)][string]$Value)
    return [uri]::EscapeDataString($Value)
}

function Get-GraphErrorText {
    param([Parameter(Mandatory = $true)]$ErrorRecord)

    $rawMessage = [string]$ErrorRecord.Exception.Message
    $details = [string]$ErrorRecord.ErrorDetails.Message
    if (($rawMessage + ' ' + $details) -match 'Failed to get license information for the user') {
        return 'Microsoft Graph từ chối truy cập vì không xác minh được giấy phép Office 365 của tài khoản đang kết nối. Nhờ quản trị viên kiểm tra giấy phép và trạng thái dịch vụ Microsoft Teams/SharePoint của tài khoản này, sau đó kết nối lại Microsoft 365. Quyền quản trị không thay thế giấy phép sử dụng. Nếu chỉ cần tạo Team và kênh, có thể bỏ chọn “Sao chép thư mục cấp đầu tiên” để không gọi bước đọc thư mục; các yêu cầu giấy phép khác của Microsoft 365 vẫn áp dụng. (Forbidden: Failed to get license information for the user.)'
    }
    if (-not [string]::IsNullOrWhiteSpace($details)) {
        try {
            $graphError = $details | ConvertFrom-Json
            if ($graphError.error.message) {
                $code = [string]$graphError.error.code
                if ($code) { return "$code`: $($graphError.error.message)" }
                return [string]$graphError.error.message
            }
        }
        catch { }
        return $details
    }

    if ($ErrorRecord.Exception.Response) {
        try {
            $response = $ErrorRecord.Exception.Response
            $status = [int]$response.StatusCode
            if ($response.Content) {
                $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                $graphError = $body | ConvertFrom-Json
                if ($graphError.error.message) {
                    return "$($graphError.error.code) (HTTP $status)`: $($graphError.error.message)"
                }
            }
        }
        catch { }
    }

    return $rawMessage
}

function Assert-Connected {
    $context = Get-MgContext
    if (-not $context -or -not $context.Account) {
        $script:GraphConnected = $false
        throw 'Connect to Microsoft 365 first.'
    }
    $script:GraphConnected = $true
    return $context
}

if (-not (Get-Module -ListAvailable -Name Microsoft.Graph.Authentication)) {
    throw 'Microsoft.Graph.Authentication is missing. Install it with: Install-Module Microsoft.Graph -Scope CurrentUser'
}

Import-Module Microsoft.Graph.Authentication
$scriptRoot = Split-Path -Parent $PSScriptRoot
$webRoot = Join-Path $PSScriptRoot 'web'
# The updater shipped before this layout cannot retire old paths itself.
& (Join-Path $scriptRoot 'scripts/Repair-LegacyLayout.ps1') -InstallDirectory $scriptRoot
$htmlPath = Join-Path $webRoot 'private-channel-members.html'
$cssPath = Join-Path $webRoot 'private-channel-members.css'
$versionPath = Join-Path $scriptRoot 'VERSION'
$updaterPath = Join-Path $scriptRoot 'Update-TeamsChannelManager.ps1'
if (-not (Test-Path -LiteralPath $htmlPath -PathType Leaf)) {
    throw "UI file not found: $htmlPath"
}
if (-not (Test-Path -LiteralPath $cssPath -PathType Leaf)) {
    throw "UI stylesheet not found: $cssPath"
}

$listener = [System.Net.HttpListener]::new()
$baseUrl = "http://127.0.0.1:$Port/"
$listener.Prefixes.Add($baseUrl)
try {
    $listener.Start()
}
catch {
    throw "Could not start local UI at $baseUrl. The port may already be in use. Try: .\app\Start-PrivateChannelMembersUI.ps1 -Port 8766"
}

$url = "http://127.0.0.1:$Port/"
Write-Host "Private Teams Channel Manager is running at $url"
Write-Host 'This server listens only on this computer. Keep this PowerShell window open; press Ctrl+C to stop it.'
Start-Process $url

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        try {
            $request = $context.Request
            $path = $request.Url.AbsolutePath.TrimEnd('/').ToLowerInvariant()
            if (-not $path) { $path = '/' }
            $method = $request.HttpMethod.ToUpperInvariant()

            if ($path -eq '/' -and $method -eq 'GET') {
                $html = [System.IO.File]::ReadAllText($htmlPath)
                $html = $html.Replace('__APP_TOKEN__', $script:AppToken)
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($html)
                $context.Response.ContentType = 'text/html; charset=utf-8'
                $context.Response.ContentLength64 = $bytes.Length
                $context.Response.Headers['Cache-Control'] = 'no-store'
                $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                $context.Response.Close()
                continue
            }

            $staticAssets = @{
                '/toolms.ico' = @{ File = 'toolms-shortcut.ico'; ContentType = 'image/x-icon' }
                '/favicon.ico' = @{ File = 'favicon.ico'; ContentType = 'image/x-icon' }
                '/favicon-16.png' = @{ File = 'favicon-16.png'; ContentType = 'image/png' }
                '/favicon-32.png' = @{ File = 'favicon-32.png'; ContentType = 'image/png' }
                '/private-channel-members.css' = @{ File = 'private-channel-members.css'; ContentType = 'text/css; charset=utf-8' }
                '/project-workspace.css' = @{ File = 'project-workspace.css'; ContentType = 'text/css; charset=utf-8' }
                '/project-workspace.js' = @{ File = 'project-workspace.js'; ContentType = 'application/javascript; charset=utf-8' }
                '/fontawesome.min.css' = @{ File = 'fontawesome.min.css'; ContentType = 'text/css; charset=utf-8' }
                '/fontawesome-solid.min.css' = @{ File = 'fontawesome-solid.min.css'; ContentType = 'text/css; charset=utf-8' }
                '/fa-solid-900.woff2' = @{ File = 'fa-solid-900.woff2'; ContentType = 'font/woff2' }
            }
            if ($staticAssets.ContainsKey($path) -and $method -eq 'GET') {
                $asset = $staticAssets[$path]
                $bytes = [System.IO.File]::ReadAllBytes((Join-Path $webRoot $asset.File))
                $context.Response.ContentType = $asset.ContentType
                $context.Response.ContentLength64 = $bytes.Length
                $context.Response.Headers['Cache-Control'] = 'no-store'
                $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                $context.Response.Close()
                continue
            }

            if ($path -notlike '/api/*') {
                Send-JsonResponse -Context $context -StatusCode 404 -Value @{ error = 'Not found' }
                continue
            }

            if ($request.Headers['X-Tool-Token'] -cne $script:AppToken) {
                Send-JsonResponse -Context $context -StatusCode 403 -Value @{ error = 'Invalid local session token.' }
                continue
            }

            if ($path -eq '/api/status' -and $method -eq 'GET') {
                $graphContext = Get-MgContext
                Send-JsonResponse -Context $context -Value @{
                    connected = [bool]($graphContext -and $graphContext.Account)
                    account = if ($graphContext) { $graphContext.Account } else { $null }
                    tenantId = if ($graphContext) { $graphContext.TenantId } else { $null }
                    membershipOperations = @('add', 'update', 'remove')
                    projectCreation = $true
                    passwordReset = $true
                    passwordResetOptions = $true
                    passwordResetCustomPassword = $true
                }
                continue
            }

            if ($path -eq '/api/password-settings' -and $method -eq 'GET') {
                Send-JsonResponse -Context $context -Value (Get-PasswordResetSettings -RootDirectory $scriptRoot)
                continue
            }

            if ($path -eq '/api/connect' -and $method -eq 'POST') {
                # Discard the previous Graph session before requesting the full scope set.
                if (Get-MgContext) { Disconnect-MgGraph -ErrorAction Stop | Out-Null }
                $script:GraphConnected = $false
                Connect-MgGraph -Scopes $script:GraphScopes -ContextScope Process -NoWelcome -ErrorAction Stop | Out-Null
                $graphContext = Get-MgContext
                if (-not $graphContext -or -not $graphContext.Account) {
                    throw 'Microsoft Graph sign-in did not return an account.'
                }
                $missingScopes = @($script:GraphScopes | Where-Object { $_ -notin $graphContext.Scopes })
                if ($missingScopes.Count) {
                    Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
                    throw "Microsoft Graph chưa cấp đủ quyền: $($missingScopes -join ', '). Kết nối lại và chấp thuận các quyền được yêu cầu bằng tài khoản quản trị."
                }
                $script:GraphConnected = $true
                Send-JsonResponse -Context $context -Value @{
                    connected = $true
                    account = $graphContext.Account
                    tenantId = $graphContext.TenantId
                }
                continue
            }

            if ($path -eq '/api/disconnect' -and $method -eq 'POST') {
                Disconnect-MgGraph | Out-Null
                $script:GraphConnected = $false
                Send-JsonResponse -Context $context -Value @{ connected = $false }
                continue
            }

            if ($path -eq '/api/release-notes' -and $method -eq 'GET') {
                Send-JsonResponse -Context $context -Value (Get-ReleaseNotes -RootDirectory $scriptRoot -IncludeRemote:($request.QueryString['remote'] -eq '1'))
                continue
            }

            if ($path -eq '/api/update/status' -and $method -eq 'GET') {
                if (-not (Test-Path -LiteralPath $updaterPath -PathType Leaf)) { throw 'Updater script is missing.' }
                $updateJson = & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $updaterPath -CheckOnly
                if ($LASTEXITCODE -ne 0) { throw 'Could not check GitHub for updates.' }
                Send-JsonResponse -Context $context -Value ($updateJson | ConvertFrom-Json)
                continue
            }

            if ($path -eq '/api/update/apply' -and $method -eq 'POST') {
                if (-not (Test-Path -LiteralPath $updaterPath -PathType Leaf)) { throw 'Updater script is missing.' }
                $arguments = @(
                    '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass',
                    '-File', ('"' + $updaterPath + '"'), '-Apply', '-Restart',
                    '-ParentProcessId', $PID, '-Port', $Port
                )
                Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $scriptRoot -WindowStyle Hidden
                Send-JsonResponse -Context $context -Value @{ updating = $true; message = 'Update started. The application will restart automatically.' }
                $listener.Stop()
                continue
            }

            $graphContext = Assert-Connected

            if ($path -eq '/api/projects' -and $method -eq 'POST') {
                try { $view = Start-ProjectCreation -Body (Read-JsonBody -Request $request) -Context $graphContext }
                catch { Send-JsonResponse -Context $context -StatusCode 400 -Value @{ error = (Get-GraphErrorText -ErrorRecord $_); projectAccepted = $false }; continue }
                Send-JsonResponse -Context $context -Value $view
                continue
            }
            if ($path -eq '/api/projects/job' -and $method -eq 'GET') {
                Send-JsonResponse -Context $context -Value (Get-ProjectView (Get-ProjectJob -RequestId ([string]$request.QueryString['requestId']) -Context $graphContext))
                continue
            }
            if ($path -eq '/api/projects/step' -and $method -eq 'POST') {
                $body = Read-JsonBody -Request $request
                if ($body.cursor -isnot [int] -or $body.cursor -lt 0) { throw 'Invalid workflow cursor.' }
                Send-JsonResponse -Context $context -Value (Step-ProjectCreation -Job (Get-ProjectJob -RequestId ([string]$body.requestId) -Context $graphContext) -Cursor $body.cursor)
                continue
            }

            if ($path -eq '/api/password-reset' -and $method -eq 'POST') {
                $body = Read-JsonBody -Request $request
                $ids = @($body.userIds)
                if ($body.password -isnot [string] -or [string]::IsNullOrWhiteSpace($body.password)) { throw 'Password must be a non-empty string.' }
                $newPassword = $body.password
                $forceChange = $false
                if ($null -ne $body.forceChangePasswordNextSignIn) {
                    if ($body.forceChangePasswordNextSignIn -isnot [bool]) { throw 'forceChangePasswordNextSignIn must be a boolean.' }
                    $forceChange = $body.forceChangePasswordNextSignIn
                }
                if ($body.confirmed -isnot [bool] -or $body.confirmed -ne $true) { throw 'Password reset requires explicit confirmation.' }
                if ($ids.Count -lt 1 -or $ids.Count -gt 100) { throw 'Select between 1 and 100 users.' }
                foreach ($id in $ids) {
                    if ([string]$id -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { throw 'Invalid directory user ID.' }
                }
                if ('User-PasswordProfile.ReadWrite.All' -notin $graphContext.Scopes) { throw 'Reconnect and consent to User-PasswordProfile.ReadWrite.All before resetting passwords.' }
                $results = @(foreach ($id in @($ids | Select-Object -Unique)) {
                    $resetTrace = [System.Collections.Generic.List[object]]::new()
                    $resetUri = "https://graph.microsoft.com/v1.0/users/$id"
                    # Build the displayed command separately from the real credential payload.
                    $redactedBody = @{ passwordProfile = @{ password = '[REDACTED]'; forceChangePasswordNextSignIn = $forceChange } } | ConvertTo-Json -Compress
                    $resetCommand = "Invoke-MgGraphRequest -Method PATCH -Uri '$resetUri' -Body '$redactedBody' -ContentType 'application/json'"
                    Add-MembershipTrace -Trace $resetTrace -Command $resetCommand -Status 'info' -Detail 'Gửi yêu cầu reset mật khẩu. Mật khẩu trong lệnh hiển thị đã được che; không ghi thông tin xác thực.'
                    try {
                        # Never pass the real payload to Invoke-MembershipGraphRequest, which logs request bodies.
                        $payload = @{ passwordProfile = @{ password = $newPassword; forceChangePasswordNextSignIn = $forceChange } } | ConvertTo-Json -Compress
                        Invoke-MgGraphRequest -Method PATCH -Uri $resetUri -Body $payload -ContentType 'application/json' | Out-Null
                        $message = if ($forceChange) { 'Đã reset; yêu cầu đổi mật khẩu ở lần đăng nhập tiếp theo.' } else { 'Đã reset; không bắt buộc đổi mật khẩu ở lần đăng nhập tiếp theo.' }
                        Add-MembershipTrace -Trace $resetTrace -Status 'success' -Detail $message
                        @{ id = $id; success = $true; message = $message; trace = @($resetTrace.ToArray()) }
                    }
                    catch {
                        # Do not return raw Graph exceptions, which can contain request details.
                        $message = 'Không reset được. Kiểm tra vai trò quản trị, chính sách mật khẩu và loại tài khoản trong Microsoft Entra.'
                        $statusCode = 0
                        try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
                        if ($statusCode -ge 400 -and $statusCode -le 599) { $message = "Graph trả về HTTP $statusCode. $message" }
                        Add-MembershipTrace -Trace $resetTrace -Status 'error' -Detail $message
                        @{ id = $id; success = $false; message = $message; trace = @($resetTrace.ToArray()) }
                    }
                    finally { $payload = $null }
                })
                Send-JsonResponse -Context $context -Value @{ results = $results }
                $newPassword = $null
                continue
            }

            if ($path -eq '/api/teams' -and $method -eq 'GET') {
                # /me/joinedTeams only returns teams where the signed-in user is a
                # direct member. /teams returns the tenant-wide list for supported
                # administrators and uses the already-requested Team.ReadBasic.All
                # delegated permission.
                $teamsUri = 'https://graph.microsoft.com/v1.0/teams?$select=id,displayName,description'
                $teams = @(Get-GraphPages -Uri $teamsUri | Sort-Object displayName)
                Send-JsonResponse -Context $context -Value @{ teams = @($teams | ForEach-Object {
                    @{ id = $_.id; displayName = $_.displayName; description = $_.description }
                }) }
                continue
            }

            if ($path -match '^/api/teams/([^/]+)/channels$' -and $method -eq 'GET') {
                $teamId = [uri]::UnescapeDataString($Matches[1])
                $channelsUri = "https://graph.microsoft.com/v1.0/teams/$(Get-GraphPathValue $teamId)/channels?`$select=id,displayName,description,membershipType"
                $channels = @(Get-GraphPages -Uri $channelsUri | Sort-Object displayName)
                Send-JsonResponse -Context $context -Value @{ channels = @($channels | ForEach-Object {
                    @{ id = $_.id; displayName = $_.displayName; description = $_.description; membershipType = $_.membershipType }
                }) }
                continue
            }

            if ($path -eq '/api/membership-users' -and $method -eq 'GET') {
                $teamId = [string]$request.QueryString['teamId']
                $channelId = [string]$request.QueryString['channelId']
                $userId = [string]$request.QueryString['userId']
                if ($userId) {
                    # Query this user's direct Teams instead of scanning every
                    # Team and downloading all tenant membership lists.
                    $joinedTeamsUri = "https://graph.microsoft.com/v1.0/users/$(Get-GraphPathValue $userId)/joinedTeams"
                    $joinedTeams = @(Get-GraphPages -Uri $joinedTeamsUri | Sort-Object displayName)
                    Send-JsonResponse -Context $context -Value @{
                        memberships = @($joinedTeams | ForEach-Object { @{ teamId = [string]$_.id; teamName = [string]$_.displayName } })
                        teams = @($joinedTeams | ForEach-Object { @{ id = [string]$_.id; displayName = [string]$_.displayName; description = [string]$_.description } })
                    }
                    continue
                }
                $users = @(Get-ScopedMembershipUsers -TeamId $teamId -ChannelId $channelId)
                Send-JsonResponse -Context $context -Value @{ users = $users }
                continue
            }

            if ($path -eq '/api/password-users' -and $method -eq 'GET') {
                $usersUri = 'https://graph.microsoft.com/v1.0/users?$select=id,displayName,mail,userPrincipalName&$orderby=displayName&$top=999'
                $users = @(Get-GraphPages -Uri $usersUri | Sort-Object displayName, userPrincipalName)
                Send-JsonResponse -Context $context -Value @{ users = @($users | ForEach-Object {
                    @{ id = $_.id; displayName = $_.displayName; email = $_.mail; userPrincipalName = $_.userPrincipalName }
                }) }
                continue
            }

            if ($path -eq '/api/users' -and $method -eq 'GET') {
                $query = ConvertTo-SearchText ([string]$request.QueryString['q'])
                if ($query.Length -lt 2) {
                    Send-JsonResponse -Context $context -Value @{ users = @() }
                    continue
                }
                # Load all pages so substring and accent-insensitive matching is complete.
                $usersUri = 'https://graph.microsoft.com/v1.0/users?$select=id,displayName,mail,userPrincipalName&$top=999'
                $users = @(Get-GraphPages -Uri $usersUri | Where-Object {
                    (ConvertTo-SearchText $_.displayName).Contains($query) -or
                    (ConvertTo-SearchText $_.userPrincipalName).Contains($query) -or
                    (ConvertTo-SearchText $_.mail).Contains($query)
                } | Sort-Object displayName, userPrincipalName)

                Send-JsonResponse -Context $context -Value @{ users = @($users | ForEach-Object {
                    @{ id = $_.id; displayName = $_.displayName; email = $_.mail; userPrincipalName = $_.userPrincipalName }
                }) }
                continue
            }

            if ($path -eq '/api/members' -and $method -eq 'POST') {
                $membershipTrace = [System.Collections.Generic.List[object]]::new()
                $membershipEvents = [System.Collections.Generic.List[object]]::new()
                $body = Read-JsonBody -Request $request
                $operation = [string]$body.operation
                if (-not $operation) { $operation = 'add' }
                if ($operation -notin @('add', 'remove', 'update')) { throw 'Unsupported membership operation.' }
                if ($operation -ne 'add' -and -not [bool]$body.validateOnly -and ($body.confirmed -isnot [bool] -or -not $body.confirmed)) {
                    throw 'Confirm the membership change before submitting it.'
                }
                $teamId = [string]$body.teamId
                $users = @($body.users)
                $assignments = @($body.assignments)
                $teamAssignments = @($body.teamAssignments)
                $restoreChannels = [bool]$body.restoreChannels
                # Reuse reads only within this explicitly identified add run.
                $useRunCache = $operation -eq 'add' -and -not $restoreChannels -and [string]$body.operationId -match '^[0-9a-f-]{36}$'
                if ($useRunCache -and ($script:membershipRunId -ne [string]$body.operationId -or [DateTime]::UtcNow -gt $script:membershipRunExpires)) {
                    $script:membershipRunId = [string]$body.operationId
                    $script:membershipRunExpires = [DateTime]::UtcNow.AddMinutes(10)
                    $script:membershipRunReads = @{}
                    $script:membershipRunParents = @{}
                }
                $channelIds = @($assignments | ForEach-Object { [string]$_.channelId } | Where-Object { $_ } | Select-Object -Unique)
                $isPrivateChannelFlow = $channelIds.Count -gt 0
                $parsedTeamId = [guid]::Empty
                if (-not [guid]::TryParse($teamId, [ref]$parsedTeamId)) { throw 'A valid team ID is required.' }
                if ($users.Count -eq 0) { throw 'Select at least one user.' }
                if ($restoreChannels -and ($operation -ne 'add' -or $teamAssignments.Count -gt 0 -or -not $isPrivateChannelFlow)) { throw 'Channel recovery requires add mode and selected private channels only.' }
                if ($channelIds.Count -gt 50 -or $users.Count -gt 100) { throw 'This action is limited to 50 channels and 100 users per run.' }
                $selectedUserIds = @($users | ForEach-Object { [string]$_.id })
                if ($isPrivateChannelFlow) {
                    if ($teamAssignments.Count -gt 0) { throw 'Team assignments cannot be combined with private-channel assignments.' }
                    foreach ($assignment in $assignments) {
                        if ([string]$assignment.role -notin @('member', 'owner')) { throw 'Each channel assignment role must be member or owner.' }
                        if ([string]$assignment.userId -notin $selectedUserIds) { throw 'A channel assignment references a user that was not selected.' }
                    }
                }
                else {
                    if ($assignments.Count -gt 0) { throw 'Channel assignments require at least one private channel.' }
                    if ($teamAssignments.Count -ne $users.Count) { throw 'Each selected user must have exactly one team role.' }
                    if (@($teamAssignments | ForEach-Object { [string]$_.userId } | Select-Object -Unique).Count -ne $users.Count) { throw 'Team assignments must contain each selected user exactly once.' }
                    foreach ($assignment in $teamAssignments) {
                        if ([string]$assignment.role -notin @('member', 'owner')) { throw 'Each team role must be member or owner.' }
                        if ([string]$assignment.userId -notin $selectedUserIds) { throw 'A team assignment references a user that was not selected.' }
                    }
                }

                $channelsById = @{}
                if ($channelIds.Count -gt 0) {
                    $channelsUri = "https://graph.microsoft.com/v1.0/teams/$teamId/channels?`$select=id,displayName,membershipType"
                    if ($useRunCache -and $script:membershipRunReads.ContainsKey($channelsUri)) {
                        $availableChannels = $script:membershipRunReads[$channelsUri]
                    } else {
                        $availableChannels = @(Get-GraphPages -Uri $channelsUri -Trace $membershipTrace | Where-Object { $_.membershipType -eq 'private' })
                        if ($useRunCache) { $script:membershipRunReads[$channelsUri] = $availableChannels }
                    }
                    foreach ($channel in $availableChannels) { $channelsById[$channel.id] = $channel }
                    foreach ($channelId in $channelIds) {
                        if (-not $channelsById.ContainsKey($channelId)) { throw 'One selected channel is not a private channel in this team.' }
                    }
                }

                $teamMembersUri = "https://graph.microsoft.com/v1.0/teams/$teamId/members"
                $teamMemberIds = @{}
                if ($useRunCache -and $script:membershipRunReads.ContainsKey($teamMembersUri)) {
                    $teamMemberIds = $script:membershipRunReads[$teamMembersUri]
                } else {
                    foreach ($member in Get-GraphPages -Uri $teamMembersUri -Trace $membershipTrace) {
                        if ($member.userId) { $teamMemberIds[$member.userId] = $member }
                    }
                    if ($useRunCache) { $script:membershipRunReads[$teamMembersUri] = $teamMemberIds }
                }

                if ($restoreChannels) {
                    if ([bool]$body.validateOnly) {
                        $missing = @($users | Where-Object { -not $teamMemberIds.ContainsKey([string]$_.id) })
                        Send-JsonResponse -Context $context -Value @{ validated = $true; missingUsers = @($missing | ForEach-Object { @{ id = [string]$_.id; displayName = [string]$_.displayName; userPrincipalName = [string]$_.userPrincipalName } }); trace = $membershipTrace.ToArray() }
                        continue
                    }
                    if ($body.confirmed -isnot [bool] -or -not $body.confirmed) { throw 'Confirm channel recovery before submitting it.' }
                    $results = [System.Collections.Generic.List[object]]::new()
                    $teamErrors = @{}
                    foreach ($user in $users) {
                        $userId = [string]$user.id
                        $teamRole = 'member'
                        if ($teamMemberIds.ContainsKey($userId) -and @($teamMemberIds[$userId].roles) -contains 'owner') { $teamRole = 'owner' }
                        if ($null -ne $body.restoreTeamRole) {
                            if ([string]$body.restoreTeamRole -notin @('member', 'owner')) { throw 'Invalid recovery role override.' }
                            $teamRole = [string]$body.restoreTeamRole
                        }
                        try {
                            if ($teamMemberIds.ContainsKey($userId)) {
                                $teamResults = @(Invoke-ExistingMembershipChange -Operation update -Assignments @(@{ userId = $userId; role = $teamRole }) -MembersById $teamMemberIds -MembersUri $teamMembersUri -Users $users -Trace $membershipTrace -ScopeName 'Team cha')
                                foreach ($result in $teamResults) { $membershipEvents.Add($result) }
                                if (@($teamResults | Where-Object { $_.status -in @('Error', 'NotMember') }).Count) { throw 'Không cập nhật được quyền Team cha; xem nhật ký Team cha.' }
                            }
                            else {
                                $teamRoles = [string[]]@()
                                if ($teamRole -eq 'owner') { $teamRoles = [string[]]@('owner') }
                                $teamBody = @{ '@odata.type' = '#microsoft.graph.aadUserConversationMember'; roles = $teamRoles; 'user@odata.bind' = "https://graph.microsoft.com/v1.0/users('$userId')" }
                                Invoke-MembershipGraphRequest -Method POST -Uri $teamMembersUri -Body $teamBody -Trace $membershipTrace | Out-Null
                                $teamMemberIds[$userId] = @{ userId = $userId; roles = $teamRoles }
                                $membershipEvents.Add(@{ channel = 'Team cha'; user = [string]$user.userPrincipalName; status = 'Added'; role = $teamRole; detail = "Đã thêm vào Team cha với quyền $teamRole." })
                                Start-Sleep -Seconds 2
                            }
                        } catch { $teamErrors[$userId] = Get-GraphErrorText -ErrorRecord $_ }
                    }
                    foreach ($assignment in $assignments) {
                        $userId = [string]$assignment.userId
                        $user = $users | Where-Object { [string]$_.id -eq $userId } | Select-Object -First 1
                        $channel = $channelsById[[string]$assignment.channelId]
                        $membersUri = "https://graph.microsoft.com/v1.0/teams/$teamId/channels/$(Get-GraphPathValue ([string]$assignment.channelId))/members"
                        if ($teamErrors.ContainsKey($userId)) {
                            $results.Add(@{ channel = $channel.displayName; user = [string]$user.userPrincipalName; status = 'Error'; detail = $teamErrors[$userId] })
                            continue
                        }
                        try {
                            $channelMembers = @(Get-GraphPages -Uri $membersUri -Trace $membershipTrace)
                            $membersById = @{}
                            foreach ($member in $channelMembers) { if ($member.userId) { $membersById[[string]$member.userId] = $member } }
                            if ($membersById.ContainsKey($userId)) {
                                if ($null -eq $body.restoreTeamRole) {
                                    $assignment.role = if (@($membersById[$userId].roles) -contains 'owner') { 'owner' } else { 'member' }
                                }
                                foreach ($result in @(Invoke-ExistingMembershipChange -Operation update -Assignments @($assignment) -MembersById $membersById -MembersUri $membersUri -Users $users -Trace $membershipTrace -ScopeName ([string]$channel.displayName))) { $results.Add($result) }
                                continue
                            }
                            $channelRoles = [string[]]@()
                            if ([string]$assignment.role -eq 'owner') { $channelRoles = [string[]]@('owner') }
                            $memberBody = @{ '@odata.type' = '#microsoft.graph.aadUserConversationMember'; roles = $channelRoles; 'user@odata.bind' = "https://graph.microsoft.com/v1.0/users('$userId')" }
                            Invoke-MembershipGraphRequest -Method POST -Uri $membersUri -Body $memberBody -Trace $membershipTrace | Out-Null
                            $results.Add(@{ channel = $channel.displayName; user = [string]$user.userPrincipalName; status = 'Added'; detail = "Đã khôi phục quyền $($assignment.role) vào channel." })
                        } catch { $results.Add(@{ channel = $channel.displayName; user = [string]$user.userPrincipalName; status = 'Error'; detail = Get-GraphErrorText -ErrorRecord $_ }) }
                    }
                    Send-JsonResponse -Context $context -Value @{ flow = 'restoreChannels'; results = $results.ToArray(); events = $membershipEvents.ToArray(); trace = $membershipTrace.ToArray() }
                    continue
                }

                # Removal and role changes only target existing memberships.
                # Never enter the parent-Team auto-add flow for these actions.
                if ($operation -ne 'add') {
                    if ([bool]$body.validateOnly) {
                        Send-JsonResponse -Context $context -Value @{ validated = $true; results = @(); trace = $membershipTrace.ToArray() }
                        continue
                    }
                    $results = [System.Collections.Generic.List[object]]::new()
                    if (-not $isPrivateChannelFlow) {
                        foreach ($result in @(Invoke-ExistingMembershipChange -Operation $operation -Assignments $teamAssignments -MembersById $teamMemberIds -MembersUri $teamMembersUri -Users $users -Trace $membershipTrace -ScopeName 'Team (standard channels)')) { $results.Add($result) }
                    }
                    else {
                        foreach ($channelId in $channelIds) {
                            $channelMembersUri = "https://graph.microsoft.com/v1.0/teams/$teamId/channels/$(Get-GraphPathValue $channelId)/members"
                            $channelAssignments = @($assignments | Where-Object { [string]$_.channelId -eq $channelId })
                            try {
                                $membersById = @{}
                                foreach ($member in Get-GraphPages -Uri $channelMembersUri -Trace $membershipTrace) {
                                    if ($member.userId) { $membersById[$member.userId] = $member }
                                }
                                foreach ($result in @(Invoke-ExistingMembershipChange -Operation $operation -Assignments $channelAssignments -MembersById $membersById -MembersUri $channelMembersUri -Users $users -Trace $membershipTrace -ScopeName ([string]$channelsById[$channelId].displayName))) { $results.Add($result) }
                            }
                            catch {
                                foreach ($assignment in $channelAssignments) {
                                    $user = $users | Where-Object { [string]$_.id -eq [string]$assignment.userId } | Select-Object -First 1
                                    $results.Add(@{ channel = [string]$channelsById[$channelId].displayName; user = [string]$user.userPrincipalName; status = 'Error'; detail = Get-GraphErrorText -ErrorRecord $_ })
                                }
                            }
                        }
                    }
                    Send-JsonResponse -Context $context -Value @{ operation = $operation; results = $results.ToArray(); trace = $membershipTrace.ToArray() }
                    continue
                }

                if ([bool]$body.validateOnly) {
                    Send-JsonResponse -Context $context -Value @{ validated = $true; results = @() }
                    continue
                }
                $results = [System.Collections.Generic.List[object]]::new()
                $teamErrors = @{}
                foreach ($user in $users) {
                    $userId = [string]$user.id
                    $role = 'member'
                    if ($isPrivateChannelFlow) {
                        $role = [string](@($assignments | Where-Object { [string]$_.userId -eq $userId })[0].role)
                    } else {
                        $role = [string](@($teamAssignments | Where-Object { [string]$_.userId -eq $userId })[0].role)
                    }
                    $teamResult = @{ channel = 'Team cha'; user = [string]$user.userPrincipalName; role = $role; status = 'Added'; detail = '' }
                    try {
                        $parentKey = "$teamId|$userId"
                        if ($useRunCache -and $isPrivateChannelFlow -and $script:membershipRunParents.ContainsKey($parentKey)) {
                            $teamResult.status = 'Unchanged'
                            $teamResult.detail = 'Team cha đã được xử lý trong lượt này.'
                        } else {
                            $teamResult.detail = Invoke-ReaddMembership -UserId $userId -Role $role -MembersById $teamMemberIds -MembersUri $teamMembersUri -Trace $membershipTrace
                            if ($isPrivateChannelFlow) { Start-Sleep -Seconds 2 }
                            if ($useRunCache -and $isPrivateChannelFlow) { $script:membershipRunParents[$parentKey] = $true }
                        }
                    } catch {
                        $teamResult.status = 'Error'
                        $teamResult.detail = Get-GraphErrorText -ErrorRecord $_
                        $teamErrors[$userId] = $teamResult.detail
                    }
                    if ($isPrivateChannelFlow) { $membershipEvents.Add($teamResult) } else { $results.Add($teamResult) }
                }
                foreach ($channelId in $channelIds) {
                    $membersUri = "https://graph.microsoft.com/v1.0/teams/$teamId/channels/$(Get-GraphPathValue $channelId)/members"
                    $membersById = @{}
                    try {
                        if ($useRunCache -and $script:membershipRunReads.ContainsKey($membersUri)) {
                            $membersById = $script:membershipRunReads[$membersUri]
                        } else {
                            foreach ($member in Get-GraphPages -Uri $membersUri -Trace $membershipTrace) {
                                if ($member.userId) { $membersById[[string]$member.userId] = $member }
                            }
                            if ($useRunCache) { $script:membershipRunReads[$membersUri] = $membersById }
                        }
                        $readError = $null
                    } catch { $readError = Get-GraphErrorText -ErrorRecord $_ }
                    foreach ($assignment in @($assignments | Where-Object { [string]$_.channelId -eq $channelId })) {
                        $userId = [string]$assignment.userId
                        $user = $users | Where-Object { [string]$_.id -eq $userId } | Select-Object -First 1
                        $result = @{ channel = $channelsById[$channelId].displayName; user = [string]$user.userPrincipalName; role = [string]$assignment.role; status = 'Added'; detail = '' }
                        try {
                            if ($teamErrors.ContainsKey($userId)) { throw "Không xử lý kênh con do bước Team cha thất bại: $($teamErrors[$userId])" }
                            if ($readError) { throw $readError }
                            $result.detail = Invoke-ReaddMembership -UserId $userId -Role ([string]$assignment.role) -MembersById $membersById -MembersUri $membersUri -Trace $membershipTrace
                        } catch {
                            $result.status = 'Error'
                            $result.detail = Get-GraphErrorText -ErrorRecord $_
                        }
                        $results.Add($result)
                    }
                }
                Send-JsonResponse -Context $context -Value @{ results = $results.ToArray(); trace = $membershipTrace.ToArray(); events = $membershipEvents.ToArray() }
                continue
            }

            Send-JsonResponse -Context $context -StatusCode 404 -Value @{ error = 'Unknown API route.' }
        }
        catch {
            if (-not $context.Response.OutputStream.CanWrite) { continue }
            try {
                $errorResponse = @{ error = Get-GraphErrorText -ErrorRecord $_ }
                if ($path -eq '/api/members' -and $null -ne $membershipTrace) {
                    $errorResponse.trace = $membershipTrace.ToArray()
                    $errorResponse.events = $membershipEvents.ToArray()
                }
                Send-JsonResponse -Context $context -StatusCode 500 -Value $errorResponse
            }
            catch {
                try { $context.Response.Close() } catch {}
            }
        }
    }
}
finally {
    if ($listener.IsListening) { $listener.Stop() }
    $listener.Close()
}
