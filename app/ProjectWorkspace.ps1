# Project workflows live only in the current authenticated local server session.
$script:ProjectJobs = @{}

function New-ProjectMemberBody {
    param($User)
    $roles = [string[]]@()
    if ($User.role -eq 'owner') { $roles = [string[]]@('owner') }
    elseif ($User.guest) { $roles = [string[]]@('guest') }
    return @{ '@odata.type' = '#microsoft.graph.aadUserConversationMember'; 'user@odata.bind' = "https://graph.microsoft.com/v1.0/users('$($User.id)')"; roles = $roles }
}

function Get-ProjectJob {
    param([string]$RequestId, $Context)
    if (-not $script:ProjectJobs.ContainsKey($RequestId)) { throw 'Không tìm thấy quy trình trong phiên server này. Kiểm tra Teams trước khi tạo lại để tránh trùng.' }
    $job = $script:ProjectJobs[$RequestId]
    if ($job.account -cne ([string]$Context.Account + '|' + [string]$Context.TenantId)) { throw 'Quy trình thuộc tài khoản khác.' }
    return $job
}

function Get-ProjectView {
    param($Job)
    $selected = @($Job.structure | Where-Object { $_.sourceId })
    $wait = if ($Job.pending) { [Math]::Max(0, [Math]::Ceiling(($Job.pending.nextPollAt - [DateTimeOffset]::UtcNow).TotalMilliseconds)) } elseif ($Job.folderRetryAt) { [Math]::Max(0, [Math]::Ceiling(($Job.folderRetryAt - [DateTimeOffset]::UtcNow).TotalMilliseconds)) } else { 0 }
    return @{
        requestId = $Job.requestId; cursor = $Job.cursor; name = $Job.name; teamId = $Job.teamId; status = $Job.status; phase = $Job.phase; done = $Job.done; waitMs = $wait
        results = $Job.results.ToArray(); trace = $Job.trace.ToArray()
        users = @($Job.users | ForEach-Object { @{ id = $_.id; displayName = $_.displayName; role = $_.role } })
        structure = @{ name = $Job.name; teamId = $Job.teamId; channels = @($Job.structure) }
        progress = @{ channelsTotal = $Job.channels.Count; channelsCreated = @($selected | Where-Object status -eq Created).Count; channelsFailed = @($selected | Where-Object status -eq Error).Count; membersTotal = $Job.users.Count; membersAdded = $Job.members.Count }
    }
}

function Start-ProjectCreation {
    param($Body, $Context)
    $key = [guid]::Empty
    if (-not [guid]::TryParse([string]$Body.requestId, [ref]$key)) { throw 'Invalid request ID.' }
    $key = $key.ToString()
    if ($script:ProjectJobs.ContainsKey($key)) { return (Get-ProjectView (Get-ProjectJob $key $Context)) }
    if ($Body.confirmed -isnot [bool] -or -not $Body.confirmed) { throw 'Xác nhận trước khi tạo dự án.' }
    foreach ($scope in @('Team.Create','Channel.Create','User.Read.All','TeamMember.ReadWrite.All','ChannelMember.ReadWrite.All')) {
        if ($scope -notin $Context.Scopes) { throw "Kết nối lại để chấp thuận quyền $scope." }
    }
    $source = [guid]::Empty
    if (-not [guid]::TryParse([string]$Body.sourceTeamId, [ref]$source)) { throw 'Chọn Team mẫu hợp lệ.' }
    if ($Body.displayName -isnot [string] -or -not $Body.displayName.Trim() -or $Body.displayName.Length -gt 256 -or $Body.displayName -match '[\x00-\x1f]') { throw 'Tên Team phải có 1–256 ký tự hợp lệ.' }
    if ($null -ne $Body.description -and ($Body.description -isnot [string] -or $Body.description.Length -gt 1024)) { throw 'Mô tả tối đa 1024 ký tự.' }
    $ids = @($Body.channelIds); $users = @($Body.users)
    if ($ids.Count -lt 1 -or $ids.Count -gt 100 -or @($ids | Select-Object -Unique).Count -ne $ids.Count) { throw 'Chọn 1–100 kênh, không trùng.' }
    if ($users.Count -lt 1 -or $users.Count -gt 100 -or @($users.id | Select-Object -Unique).Count -ne $users.Count) { throw 'Chọn 1–100 người dùng, không trùng.' }
    $trace = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $Body.copyTopFolders -and $Body.copyTopFolders -isnot [bool]) { throw 'Lựa chọn sao chép thư mục không hợp lệ.' }
    $copyFolders = $Body.copyTopFolders -eq $true
    if ($copyFolders -and 'Files.ReadWrite.All' -notin $Context.Scopes) { throw 'Kết nối lại để chấp thuận quyền Files.ReadWrite.All trước khi sao chép thư mục.' }
    $base = "https://graph.microsoft.com/v1.0/teams/$source"
    $available = @(Get-GraphPages -Uri "$base/channels?`$select=id,displayName,description,membershipType" -Trace $trace)
    $channels = @(foreach ($id in $ids) {
        $channel = $available | Where-Object { [string]$_.id -ceq [string]$id } | Select-Object -First 1
        if (-not $channel -or $channel.membershipType -notin @('standard','private','shared') -or -not $channel.displayName -or ([string]$channel.displayName).Length -gt 50) { throw 'Kênh không thuộc Team mẫu hoặc không thể sao chép.' }
        @{ id = [string]$channel.id; displayName = [string]$channel.displayName; description = [string]$channel.description; membershipType = [string]$channel.membershipType }
    })
    if ($copyFolders) {
        foreach ($channel in $channels) {
            $root = Invoke-MembershipGraphRequest -Method GET -Uri "$base/channels/$(Get-GraphPathValue $channel.id)/filesFolder" -Trace $trace
            if (-not $root.id -or -not $root.parentReference.driveId) { throw "Không xác định được thư mục của kênh $($channel.displayName)." }
            $uri = "https://graph.microsoft.com/v1.0/drives/$(Get-GraphPathValue $root.parentReference.driveId)/items/$(Get-GraphPathValue $root.id)/children?`$select=id,name,folder,remoteItem"
            $channel.folders = @(Get-GraphPages -Uri $uri -Trace $trace | Where-Object { $null -ne $_.folder -and -not $_.remoteItem } | ForEach-Object { [string]$_.name })
        }
    }
    $verified = @(foreach ($user in $users) {
        $uid = [guid]::Empty
        if (-not [guid]::TryParse([string]$user.id, [ref]$uid) -or $user.role -isnot [string] -or $user.role -notin @('owner','member')) { throw 'ID hoặc quyền người dùng không hợp lệ.' }
        $profile = Invoke-MembershipGraphRequest -Method GET -Uri "https://graph.microsoft.com/v1.0/users/$uid`?`$select=id,displayName,userType" -Trace $trace
        if ([string]$profile.id -ne [string]$uid -or $profile.userType -notin @('Member','Guest')) { throw 'Không xác minh được người dùng.' }
        if ($profile.userType -eq 'Guest' -and ($user.role -eq 'owner' -or @($channels | Where-Object membershipType -eq shared).Count)) { throw 'Guest không được làm Owner hoặc tham gia shared channel.' }
        @{ id = [string]$uid; displayName = [string]$profile.displayName; role = $user.role; guest = $profile.userType -eq 'Guest' }
    })
    $owners = @($verified | Where-Object role -eq owner)
    if (-not $owners.Count) { throw 'Chọn ít nhất một Owner.' }
    $primary = Invoke-MembershipGraphRequest -Method GET -Uri "$base/primaryChannel" -Trace $trace
    if (-not $primary.id) { throw 'Không xác minh được kênh mặc định của Team mẫu.' }
    $first = @($channels | Where-Object id -eq $primary.id)
    $firstName = if ($first.Count) { $first[0].displayName } else { 'General' }
    if (-not $first.Count -and @($channels | Where-Object displayName -eq General).Count) { throw 'Kênh mẫu trùng tên General mặc định. Chọn thêm kênh mặc định mẫu trước khi tạo.' }
    if ($script:ProjectJobs.Count -ge 100) { throw 'Phiên đã có 100 quy trình. Lưu báo cáo và khởi động lại server.' }
    $job = @{
        requestId = $key; account = ([string]$Context.Account + '|' + [string]$Context.TenantId); name = $Body.displayName.Trim(); description = ([string]$Body.description).Trim()
        channels = $channels; users = $verified; owner = $owners[0]; primaryId = [string]$primary.id; firstName = $firstName; copyTopFolders = $copyFolders
        teamId = ''; phase = 1; status = 'Sẵn sàng tạo Team'; cursor = 0; done = $false; pending = $null; polls = 0; members = @{}
        trace = $trace; results = [System.Collections.Generic.List[object]]::new(); queue = [System.Collections.Generic.List[object]]::new()
        structure = @($channels | ForEach-Object { @{ sourceId = $_.id; id = ''; displayName = $_.displayName; membershipType = $_.membershipType; isDefault = $_.id -eq [string]$primary.id; status = 'Pending'; memberErrors = 0 } })
    }
    if (-not $first.Count) { $job.structure += @{ sourceId = ''; id = ''; displayName = $firstName; membershipType = 'standard'; isDefault = $true; status = 'Pending'; memberErrors = 0 } }
    $job.queue.Add(@{ kind = 'team' }); $script:ProjectJobs[$key] = $job
    return (Get-ProjectView $job)
}

function Add-ProjectResult {
    param($Job, [string]$Channel, [string]$User, [string]$Status, [string]$Detail)
    $Job.results.Add(@{ team = $Job.name; channel = $Channel; user = $User; status = $Status; detail = $Detail; time = [DateTimeOffset]::Now.ToString('o') })
}

function Invoke-ProjectPost {
    param($Job, [string]$Uri, $Body)
    $json = ConvertTo-Json -InputObject $Body -Depth 12 -Compress
    $command = "Invoke-MgGraphRequest -Method POST -Uri '" + $Uri.Replace("'", "''") + "' -Body '" + $json.Replace("'", "''") + "' -ContentType 'application/json' -OutputType HttpResponseMessage"
    Add-MembershipTrace -Trace $Job.trace -Command $command -Status info -Detail 'Gửi yêu cầu tạo; chưa xác nhận hoàn tất.'
    $response = Invoke-MgGraphRequest -Method POST -Uri $Uri -Body $json -ContentType 'application/json' -OutputType HttpResponseMessage
    try {
        if ([int]$response.StatusCode -eq 202) {
            $location = [string]$response.Headers.Location
            if (-not $location -and $response.Content) { $location = [string]$response.Content.Headers.ContentLocation }
            if ($location.StartsWith('/v1.0/')) { $location = 'https://graph.microsoft.com' + $location }
            elseif ($location.StartsWith('/')) { $location = 'https://graph.microsoft.com/v1.0' + $location }
            if ($location -notmatch '^https://graph\.microsoft\.com/v1\.0/teams(?:\(|/).+/operations(?:\(|/).+') { throw 'Không có địa chỉ theo dõi hợp lệ. Kiểm tra Teams trước khi tạo lại.' }
            return @{ operation = $location }
        }
        $value = if ($response.Content) { $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json } else { $null }
        if ([int]$response.StatusCode -ne 201 -or -not $value.id) { throw 'Không nhận được ID tài nguyên mới. Kiểm tra Teams trước khi tạo lại.' }
        return @{ id = [string]$value.id }
    } finally { $response.Dispose() }
}

function Complete-ProjectResource {
    param($Job, $Action, [string]$ResourceId)
    if (-not $ResourceId) { throw 'Graph chưa trả về ID tài nguyên mới.' }
    if ($Action.kind -eq 'team') {
        $guid = [guid]::Empty
        if (-not [guid]::TryParse($ResourceId, [ref]$guid)) { throw 'Team ID không hợp lệ.' }
        $Job.teamId = $ResourceId; $Job.phase = 2; $Job.members[$Job.owner.id] = $true
        foreach ($node in $Job.structure) { if ($node.isDefault) { $node.status = 'Created' } }
        Add-ProjectResult $Job 'Team' $Job.owner.displayName 'Added' 'Đã tạo Team cùng Owner được chọn.'
        foreach ($user in $Job.users) { if ($user.id -ne $Job.owner.id) { $Job.queue.Add(@{ kind = 'teamMember'; user = $user }) } }
        foreach ($channel in $Job.channels) { $Job.queue.Add(@{ kind = 'channel'; channel = $channel }) }
    } else {
        foreach ($node in $Job.structure) { if ($node.sourceId -eq $Action.channel.id) { $node.id = $ResourceId; $node.status = 'Created' } }
        Add-ProjectResult $Job $Action.channel.displayName '—' 'Added' "Đã tạo kênh $($Action.channel.membershipType), ID: $ResourceId"
        if ($Job.copyTopFolders -and $Action.channel.folders.Count) { $Job.queue.Add(@{ kind = 'folderSetup'; channel = $Action.channel; channelId = $ResourceId; attempts = 0 }) }
        if ($Action.channel.membershipType -ne 'standard') {
            foreach ($user in $Job.users) { if ($user.id -ne $Job.owner.id) { $Job.queue.Insert(0, @{ kind = 'channelMember'; user = $user; channel = $Action.channel; channelId = $ResourceId }) } }
        }
    }
}

function Step-ProjectCreation {
    param($Job, [int]$Cursor)
    if ($Job.done -or $Cursor -ne $Job.cursor -or ($Job.pending -and [DateTimeOffset]::UtcNow -lt $Job.pending.nextPollAt) -or ($Job.folderRetryAt -and [DateTimeOffset]::UtcNow -lt $Job.folderRetryAt)) { return (Get-ProjectView $Job) }
    $Job.folderRetryAt = $null
    $Job.cursor++; $action = $null; $start = $Job.trace.Count; $resultStart = $Job.results.Count
    try {
        if ($Job.pending) {
            $action = $Job.pending.action; $Job.polls++; $Job.pending.nextPollAt = [DateTimeOffset]::UtcNow.AddSeconds(31)
            $operation = Invoke-MembershipGraphRequest -Method GET -Uri $Job.pending.uri -Trace $Job.trace
            if ($operation.status -eq 'failed') { throw 'Graph báo tạo thất bại. Kiểm tra Teams trước khi tạo lại.' }
            if ($operation.status -eq 'succeeded') { Complete-ProjectResource $Job $action ([string]$operation.targetResourceId); $Job.pending = $null; $Job.polls = 0 }
            elseif ($Job.polls -ge 20) { throw 'Quá thời gian chờ; tài nguyên có thể vẫn đang tạo. Kiểm tra Teams trước khi tạo lại.' }
        } elseif ($Job.queue.Count) {
            $action = $Job.queue[0]; $Job.queue.RemoveAt(0)
            $base = if ($Job.teamId) { "https://graph.microsoft.com/v1.0/teams/$(Get-GraphPathValue $Job.teamId)" } else { '' }
            switch ($action.kind) {
                team {
                    $Job.status = 'Đang tạo Team mới…'; $Job.phase = 1
                    $payload = @{ 'template@odata.bind' = "https://graph.microsoft.com/v1.0/teamsTemplates('standard')"; displayName = $Job.name; description = $Job.description; visibility = 'private'; firstChannelName = $Job.firstName; members = @(New-ProjectMemberBody $Job.owner) }
                    $created = Invoke-ProjectPost $Job 'https://graph.microsoft.com/v1.0/teams' $payload
                    if ($created.operation) { $Job.pending = @{ uri = $created.operation; action = $action; nextPollAt = [DateTimeOffset]::UtcNow.AddSeconds(31) } }
                    else { Complete-ProjectResource $Job $action $created.id }
                }
                teamMember {
                    $Job.phase = 2; $Job.status = "Thêm người dùng: $($action.user.displayName)"
                    Invoke-MembershipGraphRequest -Method POST -Uri "$base/members" -Body (New-ProjectMemberBody $action.user) -Trace $Job.trace | Out-Null
                    $Job.members[$action.user.id] = $true
                    Add-ProjectResult $Job 'Team' $action.user.displayName 'Added' "Đã thêm với quyền $($action.user.role)."
                }
                channel {
                    $Job.phase = 3; $Job.status = "Tạo kênh: $($action.channel.displayName)"
                    if ($action.channel.id -eq $Job.primaryId) {
                        Add-ProjectResult $Job $action.channel.displayName '—' 'Unchanged' 'Kênh mặc định đã được tạo cùng Team.'
                        if ($Job.copyTopFolders -and $action.channel.folders.Count) {
                            $primary = Invoke-MembershipGraphRequest -Method GET -Uri "$base/primaryChannel" -Trace $Job.trace
                            if (-not $primary.id) { throw 'Không xác định được kênh mặc định mới để tạo thư mục.' }
                            foreach ($node in $Job.structure) { if ($node.isDefault) { $node.id = [string]$primary.id } }
                            $Job.queue.Add(@{ kind = 'folderSetup'; channel = $action.channel; channelId = [string]$primary.id; attempts = 0 })
                        }
                    }
                    else {
                        $payload = @{ displayName = $action.channel.displayName; description = $action.channel.description; membershipType = $action.channel.membershipType }
                        if ($action.channel.membershipType -ne 'standard') { $payload.members = @(New-ProjectMemberBody $Job.owner) }
                        $created = Invoke-ProjectPost $Job "$base/channels" $payload
                        if ($created.operation) { $Job.pending = @{ uri = $created.operation; action = $action; nextPollAt = [DateTimeOffset]::UtcNow.AddSeconds(31) } }
                        else { Complete-ProjectResource $Job $action $created.id }
                    }
                }
                channelMember {
                    $Job.phase = 3; $Job.status = "Thêm $($action.user.displayName) → $($action.channel.displayName)"
                    if (-not $Job.members.ContainsKey($action.user.id)) { throw 'Không thêm vào kênh vì thêm vào Team cha chưa thành công.' }
                    Invoke-MembershipGraphRequest -Method POST -Uri "$base/channels/$(Get-GraphPathValue $action.channelId)/members" -Body (New-ProjectMemberBody $action.user) -Trace $Job.trace | Out-Null
                    Add-ProjectResult $Job $action.channel.displayName $action.user.displayName 'Added' "Đã thêm với quyền $($action.user.role)."
                }
                folderSetup {
                    $Job.phase = 3; $Job.status = "Chuẩn bị thư mục: $($action.channel.displayName)"
                    try {
                        $root = Invoke-MembershipGraphRequest -Method GET -Uri "$base/channels/$(Get-GraphPathValue $action.channelId)/filesFolder" -Trace $Job.trace
                        if (-not $root.id -or -not $root.parentReference.driveId) { throw 'Kho tệp của kênh mới chưa sẵn sàng.' }
                    } catch {
                        if (($_.Exception.Message + ' ' + $_.ErrorDetails.Message) -match 'Failed to get license information for the user') { throw }
                        $action.attempts++
                        if ($action.attempts -ge 10) { throw }
                        $Job.queue.Insert(0, $action); $Job.folderRetryAt = [DateTimeOffset]::UtcNow.AddSeconds(31)
                        $Job.status = "Chờ kho tệp của kênh $($action.channel.displayName) sẵn sàng ($($action.attempts)/10)…"
                        break
                    }
                    $uri = "https://graph.microsoft.com/v1.0/drives/$(Get-GraphPathValue $root.parentReference.driveId)/items/$(Get-GraphPathValue $root.id)/children"
                    foreach ($name in $action.channel.folders) { $Job.queue.Add(@{ kind = 'folder'; channel = $action.channel; name = $name; uri = $uri }) }
                }
                folder {
                    $Job.phase = 3; $Job.status = "Tạo thư mục: $($action.channel.displayName) / $($action.name)"
                    $created = Invoke-MembershipGraphRequest -Method POST -Uri $action.uri -Body @{ name = $action.name; folder = @{}; '@microsoft.graph.conflictBehavior' = 'fail' } -Trace $Job.trace
                    if (-not $created.id) { throw "Chưa xác nhận tạo thư mục $($action.name). Kiểm tra kênh mới trước khi thử lại." }
                    Add-ProjectResult $Job $action.channel.displayName '—' 'Added' "Đã tạo thư mục cấp đầu tiên: $($action.name) (rỗng)."
                }
            }
        }
    } catch {
        if ($action.channel) {
            foreach ($node in $Job.structure) { if ($node.sourceId -eq $action.channel.id) { if ($action.kind -eq 'channel') { $node.status = 'Error' } elseif ($action.kind -eq 'channelMember') { $node.memberErrors++ } } }
        }
        $scope = if ($action.channel) { $action.channel.displayName } else { 'Team' }
        $user = if ($action.user) { $action.user.displayName } else { '—' }
        $errorText = Get-GraphErrorText -ErrorRecord $_
        if ($action.kind -eq 'folder') { $errorText = "Thư mục $($action.name): $errorText" }
        Add-ProjectResult $Job $scope $user 'Error' $errorText
        Add-MembershipTrace -Trace $Job.trace -Status error -Detail $errorText
        $Job.pending = $null; $Job.polls = 0
        if (-not $Job.teamId) { $Job.queue.Clear() }
    }
    for ($i = $resultStart; $i -lt $Job.results.Count; $i++) { $Job.results[$i].trace = @($Job.trace.ToArray() | Select-Object -Skip $start) }
    if (-not $Job.queue.Count -and -not $Job.pending) { $Job.done = $true; $Job.status = 'Quy trình đã kết thúc. Xem báo cáo từng bước.' }
    return (Get-ProjectView $Job)
}
