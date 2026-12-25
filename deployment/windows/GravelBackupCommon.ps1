# GRAVEL Network Edition backup, restore, retention, and path safety helpers.
# This file is dot-sourced by the backup scripts. It writes no secrets and makes
# no network connections.

$script:GravelManifestVersion = '2'
$script:GravelRequiredManifestKeys = @(
    'Product', 'Edition', 'ManifestVersion', 'Status', 'BackupId', 'Created',
    'Version', 'PostgreSQLVersion', 'DatabaseHost', 'DatabasePort', 'DatabaseName',
    'Database', 'DatabaseDump', 'DumpSizeBytes', 'DumpSha256', 'EnvSha256',
    'NetworkConfigSha256', 'SecretSha256', 'StorageFiles', 'Contents'
)

function Write-GravelBackupLog {
    param(
        [string]$DataRoot,
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )
    try {
        if ([string]::IsNullOrWhiteSpace($DataRoot)) { return }
        $logDir = Join-Path $DataRoot 'Logs'
        if (-not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Force -Path $logDir | Out-Null
        }
        $line = ("{0} [{1}] {2}" -f [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'), $Level, $Message)
        Add-Content -LiteralPath (Join-Path $logDir 'backup.log') -Value $line -Encoding UTF8
    } catch {
        Write-Warning "Could not write GRAVEL backup log: $($_.Exception.Message)"
    }
}

function ConvertTo-GravelTrimmedPath {
    param([string]$Path)
    return ([System.IO.Path]::GetFullPath($Path)).TrimEnd([char[]]@('\', '/'))
}

function Test-GravelPathWithin {
    param(
        [Parameter(Mandatory = $true)][string]$Candidate,
        [Parameter(Mandatory = $true)][string]$Root
    )
    $candidateFull = ConvertTo-GravelTrimmedPath $Candidate
    $rootFull = ConvertTo-GravelTrimmedPath $Root
    if ($candidateFull.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    $prefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
    return $candidateFull.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
}

function Assert-GravelSafeBackupRoot {
    param(
        [string]$Path,
        [string]$Label = 'Backup destination',
        [string]$ForbiddenRoot,
        [string]$AlsoForbiddenRoot
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw "$Label is empty."
    }
    if ($Path -match '(^|[\\/])\.\.([\\/]|$)') {
        throw "$Label must not contain '..': $Path"
    }
    if (-not [System.IO.Path]::IsPathRooted($Path)) {
        throw "$Label must be an absolute path: $Path"
    }
    $fullWithRoot = [System.IO.Path]::GetFullPath($Path)
    $pathRoot = [System.IO.Path]::GetPathRoot($fullWithRoot)
    $full = $fullWithRoot.TrimEnd([char[]]@('\', '/'))
    $rootTrimmed = $pathRoot.TrimEnd([char[]]@('\', '/'))
    if ([string]::IsNullOrWhiteSpace($full) -or $full -ieq $rootTrimmed) {
        throw "$Label cannot be a drive or filesystem root: $fullWithRoot"
    }
    foreach ($forbidden in @($ForbiddenRoot, $AlsoForbiddenRoot)) {
        if ([string]::IsNullOrWhiteSpace($forbidden)) { continue }
        if (Test-GravelPathWithin $full $forbidden) {
            throw "$Label cannot be inside the protected folder '$forbidden': $full"
        }
    }
    if (Test-Path -LiteralPath $full) {
        $existingItem = Get-Item -LiteralPath $full -Force
        if (($existingItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "$Label cannot be a reparse point or junction: $full"
        }
    }
    return $full
}

function Assert-GravelNoReparsePoints {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Label = 'Folder'
    )
    $full = ConvertTo-GravelTrimmedPath $Path
    if (-not (Test-Path -LiteralPath $full)) { return }
    $rootItem = Get-Item -LiteralPath $full -Force
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "$Label cannot be a reparse point or junction: $full"
    }
    if (-not $rootItem.PSIsContainer) { return }
    foreach ($item in @(Get-ChildItem -LiteralPath $full -Recurse -Force -ErrorAction Stop)) {
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "$Label contains a reparse point or junction: $($item.FullName)"
        }
    }
}

function Get-GravelCurrentIdentity {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    return [pscustomobject]@{ Name = $identity.Name; Sid = $identity.User.Value }
}

function Protect-GravelBackupAcl {
    param([Parameter(Mandatory = $true)][string]$Path)
    $identity = Get-GravelCurrentIdentity
    $rootFull = ConvertTo-GravelTrimmedPath $Path
    if (-not (Test-Path -LiteralPath $rootFull -PathType Container)) {
        throw "Backup folder not found for ACL protection: $rootFull"
    }
    $allowedSids = @($identity.Sid, 'S-1-5-18')
    $items = New-Object System.Collections.Generic.List[object]
    $rootItem = Get-Item -LiteralPath $rootFull -Force
    $items.Add($rootItem)
    foreach ($item in @(Get-ChildItem -LiteralPath $rootFull -Recurse -Force -ErrorAction Stop)) {
        $items.Add($item)
    }
    foreach ($item in $items) {
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Refusing to protect a backup folder that contains a reparse point or junction: $($item.FullName)"
        }
        if ($item.PSIsContainer) {
            $acl = New-Object System.Security.AccessControl.DirectorySecurity
            $inherit = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
        } else {
            $acl = New-Object System.Security.AccessControl.FileSecurity
            $inherit = [System.Security.AccessControl.InheritanceFlags]::None
        }
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($sidText in $allowedSids) {
            $sid = [System.Security.Principal.SecurityIdentifier]::new($sidText)
            $rule = [System.Security.AccessControl.FileSystemAccessRule]::new($sid, [System.Security.AccessControl.FileSystemRights]::FullControl, $inherit, [System.Security.AccessControl.PropagationFlags]::None, [System.Security.AccessControl.AccessControlType]::Allow)
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $item.FullName -AclObject $acl
    }
    return $identity.Name
}

function Assert-GravelBackupAcl {
    param([Parameter(Mandatory = $true)][string]$Path)
    $identity = Get-GravelCurrentIdentity
    $allowedSids = @($identity.Sid, 'S-1-5-18')
    $rootFull = ConvertTo-GravelTrimmedPath $Path
    if (-not (Test-Path -LiteralPath $rootFull -PathType Container)) {
        throw "Backup folder not found for ACL check: $rootFull"
    }
    $items = New-Object System.Collections.Generic.List[object]
    $rootItem = Get-Item -LiteralPath $rootFull -Force
    $items.Add($rootItem)
    foreach ($item in @(Get-ChildItem -LiteralPath $rootFull -Recurse -Force -ErrorAction Stop)) {
        $items.Add($item)
    }
    foreach ($item in $items) {
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Backup folder contains a reparse point or junction: $($item.FullName)"
        }
        $acl = Get-Acl -LiteralPath $item.FullName
        if (-not $acl.AreAccessRulesProtected) {
            throw "Backup ACL inheritance is enabled: $($item.FullName)"
        }
        $seen = @{}
        foreach ($rule in @($acl.Access)) {
            if ($rule.IsInherited) {
                throw "Backup ACL contains an inherited rule on $($item.FullName)."
            }
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) {
                throw "Backup ACL contains a non-allow rule on $($item.FullName)."
            }
            if ($rule.FileSystemRights -ne [System.Security.AccessControl.FileSystemRights]::FullControl) {
                throw "Backup ACL does not grant full control on $($item.FullName)."
            }
            $ruleSid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            if ($allowedSids -notcontains $ruleSid) {
                throw "Backup ACL grants access to an unexpected account '$($rule.IdentityReference)' on $($item.FullName)."
            }
            $seen[$ruleSid] = $true
        }
        foreach ($sidText in $allowedSids) {
            if (-not $seen.ContainsKey($sidText)) {
                throw "Backup ACL is missing an access rule for $sidText on $($item.FullName)."
            }
        }
    }
    return $true
}

function ConvertTo-GravelPolicyInt {
    param($Value, [string]$Label, [int]$Minimum, [int]$Maximum)
    $parsed = 0
    if (-not [int]::TryParse([string]$Value, [ref]$parsed) -or $parsed -lt $Minimum -or $parsed -gt $Maximum) {
        throw "Backup policy $Label must be an integer from $Minimum to $Maximum. Found: '$Value'"
    }
    return $parsed
}

function Get-GravelBackupPolicy {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$PolicyPath
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    if ([string]::IsNullOrWhiteSpace($PolicyPath)) {
        $PolicyPath = Join-Path $DataRoot 'backup-policy.json'
    }
    $policy = [pscustomobject]@{
        ScheduleTime          = '02:00'
        LocalBackupRoot       = (Join-Path $DataRoot 'Backups')
        ExternalBackupRoot    = ''
        OffsiteBackupRoot     = ''
        MinimumFreeSpaceMB    = 2048
        EstimatedBackupSizeMB = 512
        RetentionKeepCount    = 14
        RetentionKeepDays     = 30
        RetentionKeepWeekly   = 8
        MaximumBackupAgeHours = 36
    }
    if (Test-Path -LiteralPath $PolicyPath) {
        if (-not (Test-Path -LiteralPath $PolicyPath -PathType Leaf)) {
            throw "Backup policy path is not a file: $PolicyPath"
        }
        try {
            $raw = [System.IO.File]::ReadAllText($PolicyPath) | ConvertFrom-Json
        } catch {
            throw "Backup policy is not valid JSON: $PolicyPath"
        }
        if ($null -eq $raw -or $raw -isnot [System.Management.Automation.PSCustomObject]) {
            throw "Backup policy must be a JSON object: $PolicyPath"
        }
        $names = @($raw.PSObject.Properties | ForEach-Object { $_.Name })
        if ($names -contains 'schedule_time') { $policy.ScheduleTime = [string]$raw.schedule_time }
        if ($names -contains 'local_backup_root' -and -not [string]::IsNullOrWhiteSpace([string]$raw.local_backup_root)) { $policy.LocalBackupRoot = [string]$raw.local_backup_root }
        if ($names -contains 'external_backup_root') { $policy.ExternalBackupRoot = [string]$raw.external_backup_root }
        if ($names -contains 'offsite_backup_root') { $policy.OffsiteBackupRoot = [string]$raw.offsite_backup_root }
        if ($names -contains 'minimum_free_space_mb') { $policy.MinimumFreeSpaceMB = ConvertTo-GravelPolicyInt $raw.minimum_free_space_mb 'minimum_free_space_mb' 0 1048576 }
        if ($names -contains 'estimated_backup_size_mb') { $policy.EstimatedBackupSizeMB = ConvertTo-GravelPolicyInt $raw.estimated_backup_size_mb 'estimated_backup_size_mb' 0 1048576 }
        if ($names -contains 'retention_keep_count') { $policy.RetentionKeepCount = ConvertTo-GravelPolicyInt $raw.retention_keep_count 'retention_keep_count' 1 10000 }
        if ($names -contains 'retention_keep_days') { $policy.RetentionKeepDays = ConvertTo-GravelPolicyInt $raw.retention_keep_days 'retention_keep_days' 0 36500 }
        if ($names -contains 'retention_keep_weekly') { $policy.RetentionKeepWeekly = ConvertTo-GravelPolicyInt $raw.retention_keep_weekly 'retention_keep_weekly' 0 5200 }
        if ($names -contains 'maximum_backup_age_hours') { $policy.MaximumBackupAgeHours = ConvertTo-GravelPolicyInt $raw.maximum_backup_age_hours 'maximum_backup_age_hours' 1 8760 }
    }
    if ($policy.ScheduleTime -notmatch '^([01][0-9]|2[0-3]):[0-5][0-9]$') {
        throw "Backup policy schedule_time must use HH:mm (24-hour) format. Found: '$($policy.ScheduleTime)'"
    }
    $policy.LocalBackupRoot = Assert-GravelSafeBackupRoot $policy.LocalBackupRoot 'Local backup root'
    if (-not [string]::IsNullOrWhiteSpace($policy.ExternalBackupRoot)) {
        $policy.ExternalBackupRoot = Assert-GravelSafeBackupRoot $policy.ExternalBackupRoot 'External backup root'
    }
    if (-not [string]::IsNullOrWhiteSpace($policy.OffsiteBackupRoot)) {
        $policy.OffsiteBackupRoot = Assert-GravelSafeBackupRoot $policy.OffsiteBackupRoot 'Offsite backup root'
    }
    $policy | Add-Member -NotePropertyName 'PolicyPath' -NotePropertyValue $PolicyPath
    return $policy
}

function Save-GravelBackupPolicy {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [Parameter(Mandatory = $true)]$Policy,
        [string]$PolicyPath
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    if ([string]::IsNullOrWhiteSpace($PolicyPath)) {
        $PolicyPath = Join-Path $DataRoot 'backup-policy.json'
    }
    $root = Assert-GravelSafeBackupRoot $Policy.LocalBackupRoot 'Local backup root'
    if ($Policy.ScheduleTime -notmatch '^([01][0-9]|2[0-3]):[0-5][0-9]$') {
        throw "Backup policy schedule_time must use HH:mm (24-hour) format."
    }
    $external = ''
    if (-not [string]::IsNullOrWhiteSpace([string]$Policy.ExternalBackupRoot)) {
        $external = Assert-GravelSafeBackupRoot $Policy.ExternalBackupRoot 'External backup root'
    }
    $offsite = ''
    if (-not [string]::IsNullOrWhiteSpace([string]$Policy.OffsiteBackupRoot)) {
        $offsite = Assert-GravelSafeBackupRoot $Policy.OffsiteBackupRoot 'Offsite backup root'
    }
    $clean = [ordered]@{
        schedule_time             = [string]$Policy.ScheduleTime
        local_backup_root         = $root
        external_backup_root      = $external
        offsite_backup_root       = $offsite
        minimum_free_space_mb     = ConvertTo-GravelPolicyInt $Policy.MinimumFreeSpaceMB 'minimum_free_space_mb' 0 1048576
        estimated_backup_size_mb  = ConvertTo-GravelPolicyInt $Policy.EstimatedBackupSizeMB 'estimated_backup_size_mb' 0 1048576
        retention_keep_count      = ConvertTo-GravelPolicyInt $Policy.RetentionKeepCount 'retention_keep_count' 1 10000
        retention_keep_days       = ConvertTo-GravelPolicyInt $Policy.RetentionKeepDays 'retention_keep_days' 0 36500
        retention_keep_weekly     = ConvertTo-GravelPolicyInt $Policy.RetentionKeepWeekly 'retention_keep_weekly' 0 5200
        maximum_backup_age_hours  = ConvertTo-GravelPolicyInt $Policy.MaximumBackupAgeHours 'maximum_backup_age_hours' 1 8760
    }
    $parent = Split-Path -Parent $PolicyPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $tempPath = "$PolicyPath.tmp-" + [guid]::NewGuid().ToString('N')
    try {
        $json = ($clean | ConvertTo-Json -Depth 4) + [Environment]::NewLine
        [System.IO.File]::WriteAllText($tempPath, $json, ([System.Text.UTF8Encoding]::new($false)))
        if (Test-Path -LiteralPath $PolicyPath) {
            [System.IO.File]::Replace($tempPath, $PolicyPath, $null)
        } else {
            Move-Item -LiteralPath $tempPath -Destination $PolicyPath -Force
        }
    } finally {
        if (Test-Path -LiteralPath $tempPath) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
    }
    return $PolicyPath
}

function Read-GravelKeyValueFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "File not found: $Path"
    }
    $values = [ordered]@{}
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)) {
        $lineNumber++
        if ($line.Length -eq 0) { continue }
        if ($line -notmatch '^([A-Za-z][A-Za-z0-9]*)=(.*)$') {
            throw "Malformed line $lineNumber in $(Split-Path -Leaf $Path)."
        }
        $key = $Matches[1]
        $value = $Matches[2]
        if ($value -match '[\r\n]') {
            throw "Invalid newline in value for key $key."
        }
        if ($values.Contains($key)) {
            throw "Duplicate key '$key' in $(Split-Path -Leaf $Path)."
        }
        $values[$key] = $value
    }
    return $values
}

function Write-GravelBackupManifest {
    param(
        [Parameter(Mandatory = $true)][string]$BackupDirectory,
        [Parameter(Mandatory = $true)]$Values
    )
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($key in $script:GravelRequiredManifestKeys) {
        if (-not $Values.Contains($key)) {
            throw "Backup manifest is missing required key '$key'."
        }
        $value = [string]$Values[$key]
        if ($value -match '[\r\n]') {
            throw "Backup manifest value for '$key' must be a single line."
        }
        $lines.Add("$key=$value")
    }
    $manifestPath = Join-Path $BackupDirectory 'BACKUP-MANIFEST.txt'
    $tempPath = "$manifestPath.tmp-" + [guid]::NewGuid().ToString('N')
    try {
        [System.IO.File]::WriteAllLines($tempPath, $lines, ([System.Text.UTF8Encoding]::new($false)))
        if (Test-Path -LiteralPath $manifestPath) {
            [System.IO.File]::Replace($tempPath, $manifestPath, $null)
        } else {
            Move-Item -LiteralPath $tempPath -Destination $manifestPath -Force
        }
    } finally {
        if (Test-Path -LiteralPath $tempPath) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
    }
    return $manifestPath
}

function Get-GravelFileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-GravelBackupSet {
    param(
        [Parameter(Mandatory = $true)][string]$BackupDirectory,
        [string]$PgRestorePath,
        [switch]$RequirePgRestore
    )
    $errors = New-Object System.Collections.Generic.List[string]
    $manifest = $null
    $fullPath = $null
    $createdUtc = $null
    try {
        if ([string]::IsNullOrWhiteSpace($BackupDirectory)) { throw 'Backup directory is empty.' }
        if ($BackupDirectory -match '(^|[\\/])\.\.([\\/]|$)') { throw 'Backup directory must not contain ..' }
        $fullPath = ConvertTo-GravelTrimmedPath $BackupDirectory
        if (-not (Test-Path -LiteralPath $fullPath -PathType Container)) { throw "Backup directory not found: $fullPath" }
        $backupDirItem = Get-Item -LiteralPath $fullPath -Force
        if (($backupDirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Backup directory must not be a reparse point or junction: $fullPath" }
        $leaf = Split-Path -Leaf $fullPath
        if ([string]::IsNullOrWhiteSpace($leaf) -or $leaf -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            throw "Backup directory name is not safe: '$leaf'"
        }
        $manifestPath = Join-Path $fullPath 'BACKUP-MANIFEST.txt'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            throw 'Backup manifest BACKUP-MANIFEST.txt is missing.'
        }
        try {
            $manifest = Read-GravelKeyValueFile $manifestPath
        } catch {
            throw "Backup manifest is invalid: $($_.Exception.Message)"
        }
        foreach ($key in $script:GravelRequiredManifestKeys) {
            if (-not $manifest.Contains($key)) { $errors.Add("Manifest is missing required key '$key'.") }
        }
        if ($errors.Count -eq 0) {
            if ($manifest['Product'] -ne 'GRAVEL') { $errors.Add("Manifest Product must be GRAVEL.") }
            if ($manifest['Edition'] -ne 'network-postgresql') { $errors.Add("Manifest Edition must be network-postgresql.") }
            if ($manifest['ManifestVersion'] -ne $script:GravelManifestVersion) { $errors.Add("Manifest version must be $($script:GravelManifestVersion).") }
            if ($manifest['Status'] -ne 'complete') { $errors.Add("Manifest Status must be complete.") }
            if ($manifest['BackupId'] -ne $leaf) { $errors.Add("Manifest BackupId '$($manifest['BackupId'])' does not match folder name '$leaf'.") }
            if ($manifest['BackupId'] -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { $errors.Add("Manifest BackupId is not safe.") }
            $parsedCreated = [DateTimeOffset]::MinValue
            if (-not [DateTimeOffset]::TryParse($manifest['Created'], [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsedCreated)) {
                $errors.Add("Manifest Created is not a valid ISO-8601 timestamp.")
            } else {
                $createdUtc = $parsedCreated.ToUniversalTime()
            }
            if ([string]::IsNullOrWhiteSpace($manifest['Version'])) { $errors.Add("Manifest Version is empty.") }
            if ($manifest['PostgreSQLVersion'] -notmatch '^[0-9]+(\.[0-9]+)+$') { $errors.Add("Manifest PostgreSQLVersion is not a version number: '$($manifest['PostgreSQLVersion'])'.") }
            if ($manifest['DatabaseHost'] -notmatch '^(127\.0\.0\.1|localhost)$') { $errors.Add("Manifest DatabaseHost must be loopback (127.0.0.1 or localhost).") }
            $port = 0
            if (-not [int]::TryParse($manifest['DatabasePort'], [ref]$port) -or $port -lt 1 -or $port -gt 65535) { $errors.Add("Manifest DatabasePort is invalid.") }
            if ($manifest['DatabaseName'] -notmatch '^[A-Za-z0-9_]+$') { $errors.Add("Manifest DatabaseName is invalid.") }
            if ($manifest['Database'] -ne ("{0}:{1}/{2}" -f $manifest['DatabaseHost'], $manifest['DatabasePort'], $manifest['DatabaseName'])) {
                $errors.Add("Manifest Database identity does not match DatabaseHost, DatabasePort, and DatabaseName.")
            }
            if ($manifest['DatabaseDump'] -ne 'gravel-postgres.dump') { $errors.Add("Manifest DatabaseDump must be gravel-postgres.dump.") }
            foreach ($hashKey in @('DumpSha256', 'EnvSha256', 'NetworkConfigSha256', 'SecretSha256')) {
                if ($manifest[$hashKey] -notmatch '^[a-fA-F0-9]{64}$') { $errors.Add("Manifest $hashKey is not a valid SHA-256 value.") }
            }
            $expectedSize = [long]0
            if (-not [long]::TryParse($manifest['DumpSizeBytes'], [ref]$expectedSize) -or $expectedSize -le 0) { $errors.Add("Manifest DumpSizeBytes must be a positive integer.") }
            $expectedStorage = 0
            if (-not [int]::TryParse($manifest['StorageFiles'], [ref]$expectedStorage) -or $expectedStorage -lt 0) { $errors.Add("Manifest StorageFiles must be a non-negative integer.") }
            if ([string]::IsNullOrWhiteSpace($manifest['Contents'])) { $errors.Add("Manifest Contents is empty.") }
        }
        $dumpFile = Join-Path $fullPath 'gravel-postgres.dump'
        $files = @(
            @{ Path = $dumpFile; Key = 'DumpSha256'; Label = 'PostgreSQL dump' },
            @{ Path = (Join-Path $fullPath '.env'); Key = 'EnvSha256'; Label = 'Environment file' },
            @{ Path = (Join-Path $fullPath 'network.json'); Key = 'NetworkConfigSha256'; Label = 'Network configuration' },
            @{ Path = (Join-Path $fullPath 'postgres-password.xml'); Key = 'SecretSha256'; Label = 'Encrypted application credential' }
        )
        foreach ($item in $files) {
            if (-not (Test-Path -LiteralPath $item.Path -PathType Leaf)) {
                $errors.Add("$($item.Label) is missing.")
                continue
            }
            if ($null -ne $manifest -and $manifest.Contains($item.Key) -and $manifest[$item.Key] -match '^[a-fA-F0-9]{64}$') {
                try {
                    $actual = Get-GravelFileSha256 $item.Path
                    if ($actual -ne $manifest[$item.Key].ToLowerInvariant()) {
                        $errors.Add("$($item.Label) checksum mismatch.")
                    }
                } catch {
                    $errors.Add("$($item.Label) could not be read for checksum validation.")
                }
            }
        }
        if (Test-Path -LiteralPath $dumpFile -PathType Leaf) {
            $actualSize = (Get-Item -LiteralPath $dumpFile).Length
            if ($actualSize -le 0) {
                $errors.Add("PostgreSQL dump is empty.")
            } elseif ($null -ne $manifest -and $manifest.Contains('DumpSizeBytes')) {
                $expectedSize = [long]0
                if ([long]::TryParse($manifest['DumpSizeBytes'], [ref]$expectedSize) -and $actualSize -ne $expectedSize) {
                    $errors.Add("PostgreSQL dump size $actualSize does not match manifest size $expectedSize.")
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($PgRestorePath)) {
                if (-not (Test-Path -LiteralPath $PgRestorePath -PathType Leaf)) {
                    if ($RequirePgRestore) { $errors.Add("pg_restore.exe not found: $PgRestorePath") }
                } else {
                    try {
                        & $PgRestorePath --list $dumpFile 2>&1 | Out-Null
                        if ($LASTEXITCODE -ne 0) {
                            $errors.Add("pg_restore --list could not read the PostgreSQL dump.")
                        }
                    } catch {
                        $errors.Add("pg_restore --list failed to run.")
                    }
                }
            } elseif ($RequirePgRestore) {
                $errors.Add("pg_restore.exe path is required to verify the dump.")
            }
        }
        $storageDir = Join-Path $fullPath 'Storage'
        if (-not (Test-Path -LiteralPath $storageDir -PathType Container)) {
            $errors.Add("Storage folder is missing.")
        } elseif (((Get-Item -LiteralPath $storageDir -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $errors.Add("Storage folder must not be a reparse point or junction.")
        } else {
            foreach ($storageItem in @(Get-ChildItem -LiteralPath $storageDir -Recurse -Force -ErrorAction SilentlyContinue)) {
                if (($storageItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $errors.Add("Storage contains a reparse point or junction: $($storageItem.Name)")
                    break
                }
            }
        }
        if ((Test-Path -LiteralPath $storageDir -PathType Container) -and $null -ne $manifest -and $manifest.Contains('StorageFiles')) {
            $actualStorage = @(Get-ChildItem -LiteralPath $storageDir -Recurse -File -Force -ErrorAction SilentlyContinue).Count
            $expectedStorage = 0
            if ([int]::TryParse($manifest['StorageFiles'], [ref]$expectedStorage) -and $actualStorage -ne $expectedStorage) {
                $errors.Add("Storage file count $actualStorage does not match manifest count $expectedStorage.")
            }
        }
    } catch {
        $errors.Add($_.Exception.Message)
    }
    return [pscustomobject]@{
        IsValid          = ($errors.Count -eq 0)
        Errors           = @($errors)
        Manifest         = $manifest
        BackupDirectory  = $fullPath
        CreatedUtc       = $createdUtc
        VerifiedAtUtc    = [DateTimeOffset]::UtcNow
    }
}

function Assert-GravelBackupSet {
    param(
        [Parameter(Mandatory = $true)][string]$BackupDirectory,
        [string]$PgRestorePath,
        [switch]$RequirePgRestore
    )
    $result = Test-GravelBackupSet -BackupDirectory $BackupDirectory -PgRestorePath $PgRestorePath -RequirePgRestore:$RequirePgRestore
    if (-not $result.IsValid) {
        throw ("Backup validation failed for '{0}': {1}" -f $BackupDirectory, ($result.Errors -join '; '))
    }
    return $result
}

function Get-GravelBackupLockPath {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    return (Join-Path (Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Backups') '.backup.lock')
}

function Enter-GravelBackupLock {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $lockDir = Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Backups'
    if (-not (Test-Path -LiteralPath $lockDir)) {
        New-Item -ItemType Directory -Force -Path $lockDir | Out-Null
    }
    $lockPath = Join-Path $lockDir '.backup.lock'
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            $stream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $content = "PID=$PID`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`n"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($content)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
            return [pscustomobject]@{ Path = $lockPath; Stream = $stream; Owned = $true }
        } catch [System.IO.IOException] {
            $stale = $false
            try {
                $text = [System.IO.File]::ReadAllText($lockPath)
                $match = [regex]::Match($text, 'PID=(\d+)')
                if ($match.Success) {
                    $lockPid = [int]$match.Groups[1].Value
                    if (-not (Get-Process -Id $lockPid -ErrorAction SilentlyContinue)) { $stale = $true }
                } else {
                    $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
                    if ($age.TotalHours -gt 24) { $stale = $true }
                }
            } catch {
                $stale = $false
            }
            if ($stale -and $attempt -eq 0) {
                Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
                continue
            }
            throw "Another GRAVEL backup or restore is already running. Lock file: $lockPath"
        }
    }
    throw "Could not create GRAVEL backup lock: $lockPath"
}

function Exit-GravelBackupLock {
    param($Lock)
    if ($null -eq $Lock -or -not $Lock.Owned) { return }
    try { if ($Lock.Stream) { $Lock.Stream.Dispose() } } catch {}
    try {
        if (Test-Path -LiteralPath $Lock.Path) {
            Remove-Item -LiteralPath $Lock.Path -Force -ErrorAction SilentlyContinue
        }
    } catch {}
}

function Get-GravelRestoreLockPath {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    return (Join-Path (Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Backups') '.restore.lock')
}

function Get-GravelUpdateLockPath {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    return (Join-Path (Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Updates') '.update.lock')
}

function Enter-GravelUpdateLock {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $lockDir = Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Updates'
    if (-not (Test-Path -LiteralPath $lockDir)) {
        New-Item -ItemType Directory -Force -Path $lockDir | Out-Null
    }
    $lockPath = Join-Path $lockDir '.update.lock'
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            $stream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $content = "PID=$PID`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`n"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($content)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
            return [pscustomobject]@{ Path = $lockPath; Stream = $stream; Owned = $true }
        } catch [System.IO.IOException] {
            $stale = $false
            try {
                $text = [System.IO.File]::ReadAllText($lockPath)
                $match = [regex]::Match($text, 'PID=(\d+)')
                if ($match.Success) {
                    $lockPid = [int]$match.Groups[1].Value
                    if (-not (Get-Process -Id $lockPid -ErrorAction SilentlyContinue)) { $stale = $true }
                } else {
                    $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
                    if ($age.TotalHours -gt 24) { $stale = $true }
                }
            } catch {
                $stale = $false
            }
            if ($stale -and $attempt -eq 0) {
                Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
                continue
            }
            throw "Another GRAVEL update is already running. Lock file: $lockPath"
        }
    }
    throw "Could not create GRAVEL update lock: $lockPath"
}

function Exit-GravelUpdateLock {
    param($Lock)
    if ($null -eq $Lock -or -not $Lock.Owned) { return }
    try { if ($Lock.Stream) { $Lock.Stream.Dispose() } } catch {}
    try {
        if (Test-Path -LiteralPath $Lock.Path) {
            Remove-Item -LiteralPath $Lock.Path -Force -ErrorAction SilentlyContinue
        }
    } catch {}
}

function Test-GravelUpdateInProgress {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $lockPath = Get-GravelUpdateLockPath $DataRoot
    if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) { return $false }
    $text = ''
    try { $text = [System.IO.File]::ReadAllText($lockPath) } catch { return $true }
    $pidMatch = [regex]::Match($text, 'PID=(\d+)')
    if ($pidMatch.Success) {
        $lockPid = [int]$pidMatch.Groups[1].Value
        if (Get-Process -Id $lockPid -ErrorAction SilentlyContinue) { return $true }
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        return $false
    }
    $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
    return ($age.TotalHours -le 24)
}

function Test-GravelBackupLockHeld {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $lockPath = Get-GravelBackupLockPath $DataRoot
    if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) { return $false }
    $text = ''
    try { $text = [System.IO.File]::ReadAllText($lockPath) } catch { return $true }
    $pidMatch = [regex]::Match($text, 'PID=(\d+)')
    if ($pidMatch.Success) {
        $lockPid = [int]$pidMatch.Groups[1].Value
        if (Get-Process -Id $lockPid -ErrorAction SilentlyContinue) { return $true }
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        return $false
    }
    $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
    return ($age.TotalHours -le 24)
}

function Assert-GravelNoUpdateInProgress {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$Operation = 'Operation'
    )
    if (Test-GravelUpdateInProgress $DataRoot) {
        throw "A GRAVEL update is in progress. $Operation aborted before changing any files."
    }
}

function Get-GravelRestoreMarkerPath {
    param([Parameter(Mandatory = $true)][string]$BackupDirectory)
    return (Join-Path ([System.IO.Path]::GetFullPath($BackupDirectory)) '.restore-in-progress')
}

function Set-GravelRestoreLock {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [Parameter(Mandatory = $true)][string]$BackupDirectory
    )
    $lockDir = Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Backups'
    if (-not (Test-Path -LiteralPath $lockDir)) {
        New-Item -ItemType Directory -Force -Path $lockDir | Out-Null
    }
    $lockPath = Join-Path $lockDir '.restore.lock'
    $fullBackup = ConvertTo-GravelTrimmedPath $BackupDirectory
    $content = "PID=$PID`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`nBackupDirectory=$fullBackup`n"
    [System.IO.File]::WriteAllText($lockPath, $content, ([System.Text.UTF8Encoding]::new($false)))
    $markerPath = Join-Path $fullBackup '.restore-in-progress'
    try {
        [System.IO.File]::WriteAllText($markerPath, $content, ([System.Text.UTF8Encoding]::new($false)))
    } catch {
        Write-Warning "Could not write restore marker inside backup folder. The restore lock in DataRoot still protects this backup: $fullBackup"
        $markerPath = $null
    }
    return [pscustomobject]@{ LockPath = $lockPath; MarkerPath = $markerPath; BackupDirectory = $fullBackup }
}

function Clear-GravelRestoreLock {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$BackupDirectory
    )
    try {
        $lockPath = Get-GravelRestoreLockPath $DataRoot
        if (Test-Path -LiteralPath $lockPath) { Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue }
    } catch {}
    if (-not [string]::IsNullOrWhiteSpace($BackupDirectory)) {
        try {
            $marker = Join-Path ([System.IO.Path]::GetFullPath($BackupDirectory)) '.restore-in-progress'
            if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue }
        } catch {}
    }
}

function Get-GravelActiveRestorePaths {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $paths = @()
    $lockPath = Get-GravelRestoreLockPath $DataRoot
    if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) { return @() }
    try {
        $text = [System.IO.File]::ReadAllText($lockPath)
        $pidMatch = [regex]::Match($text, 'PID=(\d+)')
        $alive = $false
        if ($pidMatch.Success) {
            $lockPid = [int]$pidMatch.Groups[1].Value
            if (Get-Process -Id $lockPid -ErrorAction SilentlyContinue) { $alive = $true }
        } else {
            $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
            if ($age.TotalHours -le 24) { $alive = $true }
        }
        if ($alive) {
            foreach ($line in ($text -split "`r?`n")) {
                if ($line -match '^BackupDirectory=(.+)$') {
                    $paths += (ConvertTo-GravelTrimmedPath $Matches[1])
                }
            }
        } else {
            Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        }
    } catch {}
    return @($paths)
}

function Test-GravelRestoreInProgress {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $lockPath = Get-GravelRestoreLockPath $DataRoot
    if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) { return $false }
    $text = ''
    try { $text = [System.IO.File]::ReadAllText($lockPath) } catch { return $true }
    $pidMatch = [regex]::Match($text, 'PID=(\d+)')
    if ($pidMatch.Success) {
        $lockPid = [int]$pidMatch.Groups[1].Value
        if (Get-Process -Id $lockPid -ErrorAction SilentlyContinue) { return $true }
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        return $false
    }
    $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
    return ($age.TotalHours -le 24)
}

function Remove-GravelBackupDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$BackupDirectory,
        [Parameter(Mandatory = $true)][string]$BackupRoot,
        [string]$DataRoot
    )
    $rootFull = ConvertTo-GravelTrimmedPath $BackupRoot
    $dirFull = ConvertTo-GravelTrimmedPath $BackupDirectory
    if (-not (Test-GravelPathWithin $dirFull $rootFull)) {
        throw "Refusing to delete backup outside the designated backup root: $dirFull"
    }
    if ($dirFull -ieq $rootFull) {
        throw "Refusing to delete the backup root itself: $dirFull"
    }
    $parent = Split-Path -Parent $dirFull
    if ([string]::IsNullOrWhiteSpace($parent) -or -not $parent.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to delete a folder that is not a direct child of the backup root: $dirFull"
    }
    $leaf = Split-Path -Leaf $dirFull
    if ($leaf -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        throw "Refusing to delete a backup folder with an unsafe name: $leaf"
    }
    if (Test-Path -LiteralPath (Join-Path $dirFull '.restore-in-progress')) {
        throw "Refusing to delete a backup that is currently being restored: $dirFull"
    }
    if (-not [string]::IsNullOrWhiteSpace($DataRoot)) {
        foreach ($active in @(Get-GravelActiveRestorePaths $DataRoot)) {
            if ($active -ieq $dirFull) {
                throw "Refusing to delete a backup that is currently being restored: $dirFull"
            }
        }
    }
    if (-not (Test-Path -LiteralPath $dirFull)) { return $false }
    $item = Get-Item -LiteralPath $dirFull -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Refusing to delete a backup folder that is a reparse point: $dirFull"
    }
    Remove-Item -LiteralPath $dirFull -Recurse -Force
    return $true
}

function Get-GravelIsoWeekKey {
    param([DateTime]$UtcTime)
    $week = [System.Globalization.CultureInfo]::InvariantCulture.Calendar.GetWeekOfYear($UtcTime, [System.Globalization.CalendarWeekRule]::FirstFourDayWeek, [System.DayOfWeek]::Monday)
    return ("{0}-{1:D2}" -f $UtcTime.Year, $week)
}

function Invoke-GravelRetention {
    param(
        [Parameter(Mandatory = $true)][string]$BackupRoot,
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [int]$KeepCount = 14,
        [int]$KeepDays = 30,
        [int]$KeepWeekly = 8,
        [string]$PgRestorePath,
        [switch]$DryRun,
        [switch]$LockAlreadyHeld
    )
    $root = Assert-GravelSafeBackupRoot $BackupRoot 'Retention backup root'
    $retentionLock = $null
    if (-not $LockAlreadyHeld) {
        if (Test-GravelRestoreInProgress $DataRoot) {
            Write-GravelBackupLog -DataRoot $DataRoot -Level WARN -Message 'Retention aborted: a GRAVEL restore is in progress.'
            throw 'A GRAVEL restore is in progress. Retention aborted before deleting any backups.'
        }
        $retentionLock = Enter-GravelBackupLock $DataRoot
    }
    try {
    $removed = @()
    $kept = @()
    $failed = @()
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        Write-GravelBackupLog -DataRoot $DataRoot -Message "Retention skipped: backup root does not exist: $root"
        return [pscustomobject]@{ Removed = @(); Kept = @(); Failed = @(); BackupRoot = $root }
    }
    if ($KeepCount -lt 1) { $KeepCount = 1 }
    if ($KeepDays -lt 0) { $KeepDays = 0 }
    if ($KeepWeekly -lt 0) { $KeepWeekly = 0 }
    $entries = @()
    foreach ($directory in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)) {
        if (($directory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            Write-GravelBackupLog -DataRoot $DataRoot -Level WARN -Message "Retention skipped reparse point: $($directory.FullName)"
            continue
        }
        $test = Test-GravelBackupSet -BackupDirectory $directory.FullName -PgRestorePath $PgRestorePath
        if (-not $test.IsValid) {
            Write-GravelBackupLog -DataRoot $DataRoot -Level WARN -Message "Retention kept invalid backup for manual review: $($directory.Name) ($($test.Errors -join '; '))"
            continue
        }
        $entries += [pscustomobject]@{
            Directory  = ConvertTo-GravelTrimmedPath $directory.FullName
            Name       = $directory.Name
            CreatedUtc = $test.CreatedUtc
        }
    }
    $sorted = @($entries | Sort-Object -Property CreatedUtc -Descending)
    $activeRestore = @(Get-GravelActiveRestorePaths $DataRoot)
    $now = [DateTimeOffset]::UtcNow
    $seenWeeks = @{}
    for ($index = 0; $index -lt $sorted.Count; $index++) {
        $entry = $sorted[$index]
        $ageDays = ($now - $entry.CreatedUtc).TotalDays
        $locked = (Test-Path -LiteralPath (Join-Path $entry.Directory '.restore-in-progress'))
        if (-not $locked) {
            foreach ($active in $activeRestore) {
                if ($active -ieq $entry.Directory) { $locked = $true; break }
            }
        }
        $weeklyKeep = $false
        if ($KeepWeekly -gt 0 -and $ageDays -le ($KeepWeekly * 7)) {
            $weekKey = Get-GravelIsoWeekKey $entry.CreatedUtc.UtcDateTime
            if (-not $seenWeeks.ContainsKey($weekKey)) {
                $weeklyKeep = $true
                $seenWeeks[$weekKey] = $true
            }
        }
        $reason = $null
        if ($index -eq 0) { $reason = 'newest verified backup' }
        elseif ($locked) { $reason = 'restore in progress' }
        elseif ($index -lt $KeepCount) { $reason = 'within keep count' }
        elseif ($ageDays -le $KeepDays) { $reason = 'within keep days' }
        elseif ($weeklyKeep) { $reason = 'weekly retention' }
        if ($reason) {
            $kept += [pscustomobject]@{ Directory = $entry.Directory; Reason = $reason }
            continue
        }
        if ($DryRun) {
            $removed += [pscustomobject]@{ Directory = $entry.Directory; DryRun = $true; Reason = 'retention policy' }
            continue
        }
        try {
            [void](Remove-GravelBackupDirectory -BackupDirectory $entry.Directory -BackupRoot $root -DataRoot $DataRoot)
            $removed += [pscustomobject]@{ Directory = $entry.Directory; DryRun = $false; Reason = 'retention policy' }
            Write-GravelBackupLog -DataRoot $DataRoot -Message "Retention deleted old verified backup: $($entry.Name)"
        } catch {
            $failed += [pscustomobject]@{ Directory = $entry.Directory; Error = $_.Exception.Message }
            Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Retention failed to delete backup $($entry.Name): $($_.Exception.Message)"
        }
    }
    Write-GravelBackupLog -DataRoot $DataRoot -Message "Retention finished for $root. Verified=$($sorted.Count), Removed=$($removed.Count), Kept=$($kept.Count), Failed=$($failed.Count)."
    return [pscustomobject]@{ Removed = @($removed); Kept = @($kept); Failed = @($failed); BackupRoot = $root }
    } finally {
        if ($retentionLock) { Exit-GravelBackupLock $retentionLock }
    }
}

function Copy-GravelBackupToRoot {
    param(
        [Parameter(Mandatory = $true)][string]$BackupDirectory,
        [Parameter(Mandatory = $true)][string]$DestinationRoot,
        [Parameter(Mandatory = $true)][string]$Label,
        [string]$PgRestorePath
    )
    $root = Assert-GravelSafeBackupRoot $DestinationRoot $Label
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $root | Out-Null
    }
    $sourceFull = ConvertTo-GravelTrimmedPath $BackupDirectory
    $leaf = Split-Path -Leaf $sourceFull
    $target = ConvertTo-GravelTrimmedPath (Join-Path $root $leaf)
    if (-not (Test-GravelPathWithin $target $root) -or (Split-Path -Parent $target) -ine $root) {
        throw "$Label target path is not safe: $target"
    }
    if (Test-Path -LiteralPath $target) {
        throw "$Label already contains backup '$leaf'. Existing copy was not overwritten."
    }
    try {
        Copy-Item -LiteralPath $sourceFull -Destination $target -Recurse -Force
        [void](Protect-GravelBackupAcl $target)
        [void](Assert-GravelBackupAcl $target)
        $test = Test-GravelBackupSet -BackupDirectory $target -PgRestorePath $PgRestorePath
        if (-not $test.IsValid) {
            throw "$Label copy failed verification: $($test.Errors -join '; ')"
        }
    } catch {
        if (Test-Path -LiteralPath $target) {
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw
    }
    return $target
}

function Get-GravelFreeBytes {
    param([Parameter(Mandatory = $true)][string]$Path)
    $probe = [System.IO.Path]::GetFullPath($Path)
    while ($probe -and -not (Test-Path -LiteralPath $probe)) {
        $parent = Split-Path -Parent $probe
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $probe) { break }
        $probe = $parent
    }
    if (-not (Test-Path -LiteralPath $probe)) {
        throw "Cannot find an existing parent folder to check free disk space for: $Path"
    }
    try {
        $root = [System.IO.Path]::GetPathRoot($probe)
        $drive = [System.IO.DriveInfo]::new($root)
        return [long]$drive.AvailableFreeSpace
    } catch {
        throw "Cannot read free disk space for '$Path': $($_.Exception.Message)"
    }
}

function Test-GravelDiskSpace {
    param(
        [long]$FreeBytes,
        [long]$RequiredBytes,
        [long]$ReserveBytes
    )
    return ($FreeBytes -ge ($RequiredBytes + $ReserveBytes))
}

function Assert-GravelDiskSpace {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [long]$RequiredBytes,
        [long]$ReserveBytes,
        [string]$Label = 'Backup destination'
    )
    $free = Get-GravelFreeBytes $Path
    if (-not (Test-GravelDiskSpace $free $RequiredBytes $ReserveBytes)) {
        $freeMb = [Math]::Floor($free / 1MB)
        $requiredMb = [Math]::Floor($RequiredBytes / 1MB)
        $reserveMb = [Math]::Floor($ReserveBytes / 1MB)
        throw "$Label does not have enough free disk space. Free: $freeMb MB. Required: $requiredMb MB plus $reserveMb MB reserve."
    }
    return $free
}

function Assert-GravelBackupAppKey {
    param([Parameter(Mandatory = $true)][string]$BackupDirectory)
    $envPath = Join-Path (ConvertTo-GravelTrimmedPath $BackupDirectory) '.env'
    if (-not (Test-Path -LiteralPath $envPath -PathType Leaf)) {
        throw 'Backup .env file is missing.'
    }
    $appKeyLine = $null
    try {
        foreach ($line in [System.IO.File]::ReadAllLines($envPath, [System.Text.Encoding]::UTF8)) {
            if ($line -match '^APP_KEY=(.*)$') {
                if ($null -ne $appKeyLine) { throw 'Duplicate APP_KEY in .env.' }
                $appKeyLine = [string]$Matches[1]
            }
        }
    } catch {
        throw "Backup .env cannot be read: $($_.Exception.Message)"
    }
    if ($null -eq $appKeyLine) {
        throw 'Backup .env is missing APP_KEY. A replacement computer cannot recover encrypted application data without the original APP_KEY.'
    }
    $value = $appKeyLine
    if ($value.Length -ge 2 -and (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'")))) {
        $value = $value.Substring(1, $value.Length - 2)
    }
    if ($value -notmatch '^base64:[A-Za-z0-9+/]+={0,2}$') {
        throw 'Backup .env APP_KEY must use the base64: format.'
    }
    try {
        $keyBytes = [Convert]::FromBase64String($value.Substring(7))
    } catch {
        throw 'Backup .env APP_KEY is not valid base64.'
    }
    if ($keyBytes.Length -ne 32) {
        throw "Backup .env APP_KEY must decode to 32 bytes. Found $($keyBytes.Length) bytes."
    }
    return $true
}

function New-GravelRandomSecureString {
    param([ValidateRange(16, 128)][int]$Length = 32)
    $alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
    $limit = 256 - (256 % $alphabet.Length)
    $secure = New-Object System.Security.SecureString
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $buffer = New-Object byte[] 1
        while ($secure.Length -lt $Length) {
            $rng.GetBytes($buffer)
            if ([int]$buffer[0] -ge $limit) { continue }
            $secure.AppendChar($alphabet[([int]$buffer[0] % $alphabet.Length)])
        }
    } finally {
        $rng.Dispose()
    }
    return $secure
}

function Get-GravelPrivilegeGrantSql {
    param(
        [Parameter(Mandatory = $true)][string]$DatabaseName,
        [Parameter(Mandatory = $true)][string]$AppRole,
        [Parameter(Mandatory = $true)][string]$BackupRole,
        [Parameter(Mandatory = $true)][string]$MaintRole
    )
    return @"
REVOKE ALL ON DATABASE "$DatabaseName" FROM PUBLIC;
GRANT CONNECT ON DATABASE "$DatabaseName" TO "$AppRole";
GRANT CONNECT ON DATABASE "$DatabaseName" TO "$BackupRole";
GRANT CONNECT, TEMPORARY ON DATABASE "$DatabaseName" TO "$MaintRole";
REVOKE ALL ON SCHEMA public FROM PUBLIC;
ALTER SCHEMA public OWNER TO "$MaintRole";
GRANT USAGE, CREATE ON SCHEMA public TO "$MaintRole";
GRANT USAGE ON SCHEMA public TO "$AppRole";
GRANT USAGE ON SCHEMA public TO "$BackupRole";
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM "$AppRole", "$BackupRole";
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM "$AppRole", "$BackupRole";
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM "$AppRole", "$BackupRole";
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO "$AppRole";
GRANT SELECT ON ALL TABLES IN SCHEMA public TO "$BackupRole";
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO "$AppRole";
GRANT SELECT ON ALL SEQUENCES IN SCHEMA public TO "$BackupRole";
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO "$AppRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$MaintRole" IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "$AppRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$MaintRole" IN SCHEMA public GRANT SELECT ON TABLES TO "$BackupRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$MaintRole" IN SCHEMA public GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO "$AppRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$MaintRole" IN SCHEMA public GRANT SELECT ON SEQUENCES TO "$BackupRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$MaintRole" IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE "$MaintRole" IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO "$AppRole";
"@
}

function Find-GravelPgTool {
    param(
        [Parameter(Mandatory = $true)][string]$ToolName,
        [string]$ExplicitPath,
        [string]$SiblingOf
    )
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        if (-not (Test-Path -LiteralPath $ExplicitPath -PathType Leaf)) {
            throw "$ToolName was not found at the supplied path: $ExplicitPath"
        }
        return ([System.IO.Path]::GetFullPath($ExplicitPath))
    }
    $command = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return $command.Source }
    if (-not [string]::IsNullOrWhiteSpace($SiblingOf)) {
        $candidate = Join-Path (Split-Path -Parent $SiblingOf) $ToolName
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    foreach ($version in @('16', '17')) {
        $candidate = Join-Path $env:ProgramFiles "PostgreSQL\$version\bin\$ToolName"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    throw "$ToolName was not found. Pass it explicitly from the central PostgreSQL installation."
}
