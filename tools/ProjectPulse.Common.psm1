# ProjectPulse.Common.psm1
# Shared helpers used by both the scanner (Update-ProjectPulse.ps1) and the
# local dashboard server (Start-ProjectPulseServer.ps1). Everything here is
# side-effect free except the two JSON file functions, which only touch paths
# inside the Project Pulse workspace.

Set-StrictMode -Version Latest

function Resolve-WorkspacePath {
    <#
    .SYNOPSIS
        Resolve a config path against the workspace root.
    .DESCRIPTION
        Config values such as "data\project-pulse.json" are relative to the
        directory that contains project-pulse.config.json. The resolved path
        must stay inside the workspace so writable outputs cannot be redirected
        elsewhere by config.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$WorkspaceRoot,
        [Parameter(Mandatory = $true)][string]$PathValue
    )

    $root = [System.IO.Path]::GetFullPath($WorkspaceRoot).TrimEnd("\")
    if ([System.IO.Path]::IsPathRooted($PathValue)) {
        $resolved = [System.IO.Path]::GetFullPath($PathValue)
    }
    else {
        $resolved = [System.IO.Path]::GetFullPath((Join-Path $root $PathValue))
    }

    $rootPrefix = $root + "\"
    if ($resolved -ne $root -and -not $resolved.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Configured workspace path escapes the Project Pulse workspace: $PathValue"
    }
    return $resolved
}

function Get-Prop {
    <#
    .SYNOPSIS
        Strict-mode-safe property access on PSCustomObjects.
    .DESCRIPTION
        Under Set-StrictMode -Version Latest, reading a property that does not
        exist on a deserialized JSON object throws. Get-Prop returns $Default
        instead, so optional fields (e.g. package.json "scripts") degrade
        gracefully rather than aborting the surrounding logic.
    #>
    param(
        [object]$InputObject,
        [Parameter(Mandatory = $true)][string]$Name,
        [object]$Default = $null
    )

    if ($null -eq $InputObject) {
        return $Default
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) {
        return $Default
    }
    return $property.Value
}

function Get-ItemCount {
    <#
    .SYNOPSIS
        Count items in a value that may be $null, a scalar, or an array.
    #>
    param([object]$Value)

    if ($null -eq $Value) {
        return 0
    }
    return @($Value).Length
}

function Read-JsonFile {
    <#
    .SYNOPSIS
        Read and parse a JSON file, returning a default on any failure.
    .DESCRIPTION
        Opens the file with FileShare.ReadWrite so reads do not conflict with
        a concurrent scanner/server write. Malformed JSON or a missing file
        returns $DefaultValue rather than throwing, because every caller has
        a sane empty shape to fall back to.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [object]$DefaultValue
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $DefaultValue
    }

    try {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
            try {
                return $reader.ReadToEnd() | ConvertFrom-Json
            }
            finally {
                $reader.Close()
            }
        }
        finally {
            $stream.Close()
        }
    }
    catch {
        return $DefaultValue
    }
}

function Write-JsonFile {
    <#
    .SYNOPSIS
        Serialize a value to UTF-8 (no BOM) JSON, retrying on file locks.
    .DESCRIPTION
        Retries briefly with backoff because the dashboard server and the
        scanner can both touch state files; transient sharing violations on
        Windows are expected and harmless to wait out.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [object]$Value,
        [int]$Depth = 16
    )

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    $json = $Value | ConvertTo-Json -Depth $Depth
    for ($attempt = 1; $attempt -le 8; $attempt++) {
        try {
            [System.IO.File]::WriteAllText($Path, $json, [System.Text.UTF8Encoding]::new($false))
            return
        }
        catch [System.IO.IOException] {
            if ($attempt -eq 8) {
                throw
            }
            Start-Sleep -Milliseconds (125 * $attempt)
        }
    }
}

function ConvertFrom-IsoDate {
    <#
    .SYNOPSIS
        Parse an ISO-8601 timestamp culture-independently; $null on failure.
    .DESCRIPTION
        Git emits strict ISO (%cI) and the scanner writes round-trip "o"
        format. Parsing with the current culture can misread these on systems
        with non-US date settings, so always use InvariantCulture.
    #>
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $null
    }
    try {
        return [datetime]::Parse($Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
    }
    catch {
        return $null
    }
}

function ConvertTo-RelativeAge {
    <#
    .SYNOPSIS
        Format a date as a compact relative age string ("3d ago").
    #>
    param([Nullable[datetime]]$Date)

    if ($null -eq $Date) {
        return "Unknown"
    }

    $span = (Get-Date) - $Date
    if ($span.TotalMinutes -lt 0) {
        # Future timestamps (clock skew, bad commit dates) read as "just now"
        # rather than producing negative ages.
        return "just now"
    }
    if ($span.TotalDays -lt 1) {
        if ($span.TotalHours -lt 1) {
            return "{0}m ago" -f [Math]::Max(1, [int]$span.TotalMinutes)
        }
        return "{0}h ago" -f [int]$span.TotalHours
    }
    if ($span.TotalDays -lt 45) {
        return "{0}d ago" -f [int]$span.TotalDays
    }
    if ($span.TotalDays -lt 730) {
        return "{0}mo ago" -f [int]($span.TotalDays / 30)
    }
    return "{0}y ago" -f [int]($span.TotalDays / 365)
}

function Invoke-GitReadOnly {
    <#
    .SYNOPSIS
        Run a read-only git command in a repo; $null on any failure.
    .DESCRIPTION
        Shared read-only git wrapper for the scanner, server, and metadata
        initializer. GIT_OPTIONAL_LOCKS=0 prevents git from taking optional
        index locks, so the call stays strictly observer-only even for status.
        safe.directory=* avoids "dubious ownership" refusals when a scanned repo
        is owned by a different user.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $oldOptionalLocks = $env:GIT_OPTIONAL_LOCKS
    $oldErrorActionPreference = $ErrorActionPreference
    try {
        $env:GIT_OPTIONAL_LOCKS = "0"
        $ErrorActionPreference = "Continue"
        $output = & git -c safe.directory=* -C $RepoPath @Arguments 2>$null
        if ($LASTEXITCODE -ne 0) {
            return $null
        }
        return (($output | Out-String).Trim())
    }
    catch {
        return $null
    }
    finally {
        $ErrorActionPreference = $oldErrorActionPreference
        if ($null -eq $oldOptionalLocks) {
            Remove-Item Env:\GIT_OPTIONAL_LOCKS -ErrorAction SilentlyContinue
        }
        else {
            $env:GIT_OPTIONAL_LOCKS = $oldOptionalLocks
        }
    }
}

# ---------------------------------------------------------------------------
# Markdown / metadata-readiness helpers
#
# Shared by the scanner (Update-ProjectPulse.ps1) and the metadata initializer
# (Initialize-ProjectPulseRepoMetadata.ps1) so both classify repo metadata
# readiness with identical rules. This is the single source of truth: do not
# fork these into the scripts again.
# ---------------------------------------------------------------------------

function Get-MarkdownSection {
    <#
    .SYNOPSIS
        Extract the body of the first markdown heading matching one of Names.
    #>
    param(
        [string]$Text,
        [string[]]$Names
    )

    $lines = $Text -split "`r?`n"
    $capture = $false
    $captured = New-Object System.Collections.Generic.List[string]

    foreach ($line in $lines) {
        if ($line -match "^\s{0,3}#{1,4}\s+(.+?)\s*$") {
            $heading = $Matches[1].Trim().ToLowerInvariant()
            if ($capture) {
                break
            }
            if ($Names | Where-Object { $heading -eq $_.ToLowerInvariant() }) {
                $capture = $true
                continue
            }
        }
        if ($capture) {
            $captured.Add($line)
        }
    }

    return (($captured.ToArray()) -join "`n").Trim()
}

function Get-MarkdownBullets {
    <#
    .SYNOPSIS
        Extract bullet texts (including task-list bullets) from markdown.
    #>
    param([string]$Text)

    $items = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match "^\s*[-*]\s+(?:\[[ xX]\]\s*)?(.+?)\s*$") {
            $items.Add($Matches[1].Trim())
        }
    }
    return $items.ToArray()
}

function Get-MarkdownDoneCriteria {
    <#
    .SYNOPSIS
        Parse markdown task-list items into done-criteria records.
    #>
    param([string]$Text)

    $items = New-Object System.Collections.Generic.List[object]
    $index = 0
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match "^\s*[-*]\s+\[([ xX])\]\s+(.+?)\s*$") {
            $index++
            $mark = $Matches[1]
            $label = $Matches[2].Trim()
            $status = if ($mark -match "[xX]") { "done" } else { "todo" }
            $items.Add([ordered]@{
                id = "criterion-$index"
                label = $label
                status = $status
                source = "PROJECT_STATUS.md"
            })
        }
    }
    return $items.ToArray()
}

function Test-ProjectPulseJsonMetadata {
    <#
    .SYNOPSIS
        Inspect .project-pulse.json for existence, parse health, and contract completeness.
    .DESCRIPTION
        Read-only. A required scalar field that is present but null/empty counts
        as missing; the three array fields (done_criteria, next_steps, blockers)
        are valid even when empty, because an empty list is a legitimate value.
    #>
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $path = Join-Path $RepoPath ".project-pulse.json"
    $requiredFields = @("schema_version", "type", "usable_state", "status", "priority", "done_criteria", "next_steps", "blockers")
    $result = [ordered]@{
        exists = $false
        valid = $false
        path = $path
        missingRequiredFields = @()
        parseError = $null
    }

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $result.missingRequiredFields = $requiredFields
        return $result
    }

    $result.exists = $true
    try {
        $json = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
    }
    catch {
        $result.parseError = $_.Exception.Message
        $result.missingRequiredFields = $requiredFields
        return $result
    }

    $missing = New-Object System.Collections.Generic.List[string]
    $arrayFields = @("done_criteria", "next_steps", "blockers")
    foreach ($field in $requiredFields) {
        $property = $json.PSObject.Properties[$field]
        if ($null -eq $property) {
            $missing.Add($field)
            continue
        }
        if ($arrayFields -contains $field) {
            continue
        }
        if ($null -eq $property.Value -or [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            $missing.Add($field)
        }
    }

    $result.missingRequiredFields = $missing.ToArray()
    $result.valid = $missing.Count -eq 0
    return $result
}

function Test-ProjectStatusMarkdownMetadata {
    <#
    .SYNOPSIS
        Inspect PROJECT_STATUS.md for the parser-friendly shape Project Pulse expects.
    #>
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $path = Join-Path $RepoPath "PROJECT_STATUS.md"
    $requiredLines = @("Type:", "Status:", "Priority:", "Completion:")
    $requiredSections = @("## Intended Usable State", "## Done Criteria", "## Current Status", "## Next Steps", "## Blockers")
    $result = [ordered]@{
        exists = $false
        valid = $false
        path = $path
        missingRequiredLines = @()
        missingRequiredSections = @()
    }

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $result.missingRequiredLines = $requiredLines
        $result.missingRequiredSections = $requiredSections
        return $result
    }

    $result.exists = $true
    $text = ""
    try {
        $text = [System.IO.File]::ReadAllText($path)
        if ($text.Length -gt 16000) {
            $text = $text.Substring(0, 16000)
        }
    }
    catch {
        $text = ""
    }

    $missingLines = New-Object System.Collections.Generic.List[string]
    $linePatterns = [ordered]@{
        "Type:" = "(?im)^\s*type\s*[:=-]\s*\S+"
        "Status:" = "(?im)^\s*status\s*[:=-]\s*\S+"
        "Priority:" = "(?im)^\s*priority\s*[:=-]\s*\S+"
        "Completion:" = "(?im)^\s*completion\s*[:=-]\s*\d{1,3}\s*%?"
    }
    foreach ($line in $requiredLines) {
        if (-not [regex]::IsMatch($text, $linePatterns[$line])) {
            $missingLines.Add($line)
        }
    }

    $missingSections = New-Object System.Collections.Generic.List[string]
    foreach ($section in $requiredSections) {
        $name = $section -replace "^\s*#+\s*", ""
        if ([string]::IsNullOrWhiteSpace((Get-MarkdownSection -Text $text -Names @($name)))) {
            $missingSections.Add($section)
        }
    }

    $result.missingRequiredLines = $missingLines.ToArray()
    $result.missingRequiredSections = $missingSections.ToArray()
    $result.valid = $missingLines.Count -eq 0 -and $missingSections.Count -eq 0
    return $result
}

function Get-RepoMetadataReadiness {
    <#
    .SYNOPSIS
        Report whether a repo has complete, partial, missing, or invalid Project Pulse metadata.
    #>
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $projectPulseJson = Test-ProjectPulseJsonMetadata -RepoPath $RepoPath
    $projectStatusMd = Test-ProjectStatusMarkdownMetadata -RepoPath $RepoPath
    $readiness = "missing"
    $recommendedAction = "create-metadata"

    if ($projectPulseJson.exists -and -not [string]::IsNullOrWhiteSpace($projectPulseJson.parseError)) {
        $readiness = "invalid"
        $recommendedAction = "repair-project-pulse-json"
    }
    elseif ($projectPulseJson.valid -and $projectStatusMd.valid) {
        $readiness = "complete"
        $recommendedAction = "none"
    }
    elseif ($projectPulseJson.valid) {
        $readiness = "machine-only"
        $recommendedAction = "create-project-status"
    }
    elseif ($projectStatusMd.valid) {
        $readiness = "human-only"
        $recommendedAction = "create-project-pulse-json"
    }
    elseif ($projectPulseJson.exists -or $projectStatusMd.exists) {
        $readiness = "partial"
        $recommendedAction = "repair-metadata"
    }

    return [ordered]@{
        projectPulseJson = $projectPulseJson
        projectStatusMd = $projectStatusMd
        readiness = $readiness
        recommendedAction = $recommendedAction
    }
}

Export-ModuleMember -Function Resolve-WorkspacePath, Get-Prop, Get-ItemCount, Read-JsonFile, Write-JsonFile, ConvertFrom-IsoDate, ConvertTo-RelativeAge, Invoke-GitReadOnly, Get-MarkdownSection, Get-MarkdownBullets, Get-MarkdownDoneCriteria, Test-ProjectPulseJsonMetadata, Test-ProjectStatusMarkdownMetadata, Get-RepoMetadataReadiness
