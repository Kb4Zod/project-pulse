<#
.SYNOPSIS
    Preview or create missing Project Pulse metadata scaffolding for one Git repo.

.DESCRIPTION
    Inspects one local Git repo and renders metadata files Project Pulse
    understands: `.project-pulse.json` and `PROJECT_STATUS.md`.

    Preview mode writes nothing. Create-missing mode writes only absent metadata
    files, never overwrites existing files, and never stages, commits, fetches,
    pulls, or otherwise mutates Git state.

.PARAMETER RepoPath
    Path to the target Git repo.

.PARAMETER Preview
    Emit the metadata scaffolding preview as JSON without writing files.

.PARAMETER CreateMissing
    Create only missing `.project-pulse.json` and `PROJECT_STATUS.md` files.
#>
param(
    [Parameter(Mandatory = $true)][string]$RepoPath,
    [switch]$Preview,
    [switch]$CreateMissing
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "ProjectPulse.Common.psm1") -Force

if (($Preview -and $CreateMissing) -or (-not $Preview -and -not $CreateMissing)) {
    throw "Choose exactly one mode: -Preview or -CreateMissing."
}

$script:AllowedTypes = @("app/site", "cli/tool", "library/package", "docs/knowledge-base", "learning/curriculum", "experiment/prototype")
$script:AllowedStatuses = @("active", "paused", "blocked", "complete", "archive", "unknown")
$script:AllowedPriorities = @("active", "next", "watch", "paused", "archive")

# Invoke-GitReadOnly, Get-MarkdownSection, Get-MarkdownBullets,
# Get-MarkdownDoneCriteria, and the metadata readiness validators
# (Test-ProjectPulseJsonMetadata, Test-ProjectStatusMarkdownMetadata,
# Get-RepoMetadataReadiness) are shared from ProjectPulse.Common.psm1 so the
# scanner and this initializer classify readiness identically.

function Read-TextFile {
    param(
        [string]$Path,
        [int]$MaxCharacters = 12000
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return ""
    }
    try {
        $text = [System.IO.File]::ReadAllText($Path)
        if ($text.Length -gt $MaxCharacters) {
            return $text.Substring(0, $MaxCharacters)
        }
        return $text
    }
    catch {
        return ""
    }
}

function Get-FirstExistingFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$Names
    )

    foreach ($name in $Names) {
        $candidate = Join-Path $Path $name
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    return $null
}

function Get-DescriptionFromReadme {
    param([string]$ReadmeText)

    if ([string]::IsNullOrWhiteSpace($ReadmeText)) {
        return ""
    }

    foreach ($line in ($ReadmeText -split "`r?`n")) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            continue
        }
        if ($trimmed -match "^(#|!\[|\[!\[|---|``````|<img|<p|</p>)") {
            continue
        }
        $clean = ($trimmed -replace "\[(.*?)\]\((.*?)\)", '$1') -replace "<[^>]+>", ""
        if (-not [string]::IsNullOrWhiteSpace($clean)) {
            if ($clean.Length -gt 220) {
                return $clean.Substring(0, 217) + "..."
            }
            return $clean
        }
    }
    return ""
}

function ConvertTo-Slug {
    param([string]$Value)

    $slug = $Value.ToLowerInvariant() -replace "[^a-z0-9]+", "-"
    $slug = $slug.Trim("-")
    if ([string]::IsNullOrWhiteSpace($slug)) {
        return "criterion"
    }
    return $slug
}

function Read-DeclaredMetadata {
    param([Parameter(Mandatory = $true)][string]$Path)

    $declared = [ordered]@{
        source = ""
        type = $null
        usable_state = $null
        status = $null
        priority = $null
        done_criteria = $null
        next_steps = $null
        blockers = $null
        completion = $null
        parse_error = $null
    }

    $jsonPath = Join-Path $Path ".project-pulse.json"
    if (Test-Path -LiteralPath $jsonPath -PathType Leaf) {
        try {
            $json = [System.IO.File]::ReadAllText($jsonPath) | ConvertFrom-Json
            $declared.source = ".project-pulse.json"
            foreach ($field in @("type", "usable_state", "status", "priority", "done_criteria", "next_steps", "blockers", "completion")) {
                $value = Get-Prop $json $field
                if ($null -ne $value) {
                    $declared[$field] = $value
                }
            }
            return $declared
        }
        catch {
            $declared.source = ".project-pulse.json"
            $declared.parse_error = $_.Exception.Message
            return $declared
        }
    }

    $statusPath = Join-Path $Path "PROJECT_STATUS.md"
    if (Test-Path -LiteralPath $statusPath -PathType Leaf) {
        $text = Read-TextFile -Path $statusPath
        $declared.source = "PROJECT_STATUS.md"
        $typeMatch = [regex]::Match($text, "(?im)^\s*type\s*[:=-]\s*(.+)$")
        if ($typeMatch.Success) { $declared.type = $typeMatch.Groups[1].Value.Trim() }
        $statusMatch = [regex]::Match($text, "(?im)^\s*status\s*[:=-]\s*(.+)$")
        if ($statusMatch.Success) { $declared.status = $statusMatch.Groups[1].Value.Trim() }
        $priorityMatch = [regex]::Match($text, "(?im)^\s*priority\s*[:=-]\s*(.+)$")
        if ($priorityMatch.Success) { $declared.priority = $priorityMatch.Groups[1].Value.Trim() }
        $completionMatch = [regex]::Match($text, "(?im)^\s*completion\s*[:=-]\s*(\d{1,3})\s*%?")
        if ($completionMatch.Success) { $declared.completion = [Math]::Min(100, [Math]::Max(0, [int]$completionMatch.Groups[1].Value)) }

        $usable = Get-MarkdownSection -Text $text -Names @("Intended Usable State", "Usable State")
        if (-not [string]::IsNullOrWhiteSpace($usable)) { $declared.usable_state = $usable }
        $criteria = Get-MarkdownDoneCriteria -Text (Get-MarkdownSection -Text $text -Names @("Done Criteria", "Completion Criteria"))
        if (@($criteria).Count -gt 0) { $declared.done_criteria = @($criteria) }
        $next = Get-MarkdownBullets -Text (Get-MarkdownSection -Text $text -Names @("Next Steps", "Todo", "To Do", "Up Next"))
        if (@($next).Count -gt 0) { $declared.next_steps = @($next) }
        $blockers = Get-MarkdownBullets -Text (Get-MarkdownSection -Text $text -Names @("Blockers", "Blocking Issues"))
        if (@($blockers).Count -gt 0) { $declared.blockers = @($blockers) }
    }

    return $declared
}

function Get-RepoSignals {
    param([Parameter(Mandatory = $true)][string]$Path)

    $names = New-Object System.Collections.Generic.HashSet[string]
    try {
        foreach ($item in [System.IO.Directory]::EnumerateFileSystemEntries($Path)) {
            [void]$names.Add(([System.IO.Path]::GetFileName($item)).ToLowerInvariant())
        }
    }
    catch {
    }

    return [ordered]@{
        hasPackageJson = $names.Contains("package.json")
        hasPythonPackage = $names.Contains("pyproject.toml") -or $names.Contains("setup.py")
        hasCargoToml = $names.Contains("cargo.toml")
        hasDocs = $names.Contains("docs")
        hasSite = $names.Contains("index.html") -or $names.Contains("vite.config.js") -or $names.Contains("next.config.js")
        hasScripts = $names.Contains("scripts") -or $names.Contains("tools")
    }
}

function Get-PackageFacts {
    param([Parameter(Mandatory = $true)][string]$Path)

    $facts = [ordered]@{
        scripts = @()
        hasBin = $false
        private = $null
    }
    $packagePath = Join-Path $Path "package.json"
    if (-not (Test-Path -LiteralPath $packagePath -PathType Leaf)) {
        return $facts
    }
    try {
        $package = [System.IO.File]::ReadAllText($packagePath) | ConvertFrom-Json
        $scripts = Get-Prop $package "scripts"
        if ($null -ne $scripts) {
            $facts.scripts = @($scripts.PSObject.Properties | ForEach-Object { $_.Name })
        }
        $facts.hasBin = $null -ne (Get-Prop $package "bin")
        $facts.private = Get-Prop $package "private"
    }
    catch {
    }
    return $facts
}

function Get-InferredType {
    param(
        [object]$Signals,
        [object]$PackageFacts
    )

    if ($PackageFacts.hasBin -or ($Signals.hasScripts -and -not $Signals.hasSite)) {
        return "cli/tool"
    }
    if ($Signals.hasSite -or ($Signals.hasPackageJson -and (@($PackageFacts.scripts) -contains "dev" -or @($PackageFacts.scripts) -contains "start"))) {
        return "app/site"
    }
    if ($Signals.hasPythonPackage -or $Signals.hasCargoToml) {
        return "library/package"
    }
    if ($Signals.hasDocs -and -not $Signals.hasPackageJson) {
        return "docs/knowledge-base"
    }
    return "experiment/prototype"
}

function Resolve-Field {
    param(
        [object]$DeclaredValue,
        [object]$FallbackValue,
        [string]$Field,
        [string]$Source,
        [System.Collections.Generic.List[object]]$InferredFields
    )

    if ($null -ne $DeclaredValue -and -not ([string]$DeclaredValue -eq "")) {
        return [ordered]@{ value = $DeclaredValue; source = $Source }
    }
    $InferredFields.Add([ordered]@{ field = $Field; reason = "No declared value found; generated from repo evidence." })
    return [ordered]@{ value = $FallbackValue; source = "inferred" }
}

function New-FieldRecord {
    param(
        [object]$Resolved,
        [string]$Reason = ""
    )

    $record = [ordered]@{
        value = $Resolved.value
        source = $Resolved.source
    }
    if (-not [string]::IsNullOrWhiteSpace($Reason)) {
        $record.reason = $Reason
    }
    return $record
}

function Test-DraftMetadata {
    param(
        [Parameter(Mandatory = $true)][object]$ProjectPulseJson,
        [Parameter(Mandatory = $true)][string]$ProjectStatusMd
    )

    $warnings = New-Object System.Collections.Generic.List[string]
    foreach ($field in @("schema_version", "type", "usable_state", "status", "priority", "done_criteria", "next_steps", "blockers")) {
        $hasField = if ($ProjectPulseJson -is [System.Collections.IDictionary]) {
            $ProjectPulseJson.Contains($field)
        }
        else {
            $null -ne $ProjectPulseJson.PSObject.Properties[$field]
        }
        if (-not $hasField) {
            $warnings.Add(".project-pulse.json missing required field: $field")
        }
    }
    foreach ($section in @("## Intended Usable State", "## Done Criteria", "## Current Status", "## Next Steps", "## Blockers")) {
        if ($ProjectStatusMd -notmatch [regex]::Escape($section)) {
            $warnings.Add("PROJECT_STATUS.md missing required section: $section")
        }
    }
    foreach ($line in @("Type:", "Status:", "Priority:", "Completion:")) {
        if ($ProjectStatusMd -notmatch "(?im)^\s*$([regex]::Escape($line))") {
            $warnings.Add("PROJECT_STATUS.md missing required line: $line")
        }
    }
    return $warnings.ToArray()
}

function Write-TextNoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )

    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

$resolvedRepoPath = [System.IO.Path]::GetFullPath($RepoPath)
if (-not (Test-Path -LiteralPath $resolvedRepoPath -PathType Container)) {
    throw "Repo path does not exist or is not a directory: $resolvedRepoPath"
}

$insideWorkTree = Invoke-GitReadOnly -RepoPath $resolvedRepoPath -Arguments @("rev-parse", "--is-inside-work-tree")
if ($insideWorkTree -ne "true") {
    throw "Repo path is not a Git work tree: $resolvedRepoPath"
}

$repoRoot = Invoke-GitReadOnly -RepoPath $resolvedRepoPath -Arguments @("rev-parse", "--show-toplevel")
if ([string]::IsNullOrWhiteSpace($repoRoot)) {
    throw "Could not resolve Git repo root for: $resolvedRepoPath"
}
$repoRoot = [System.IO.Path]::GetFullPath($repoRoot)
$repoName = Split-Path -Leaf $repoRoot

$branch = Invoke-GitReadOnly -RepoPath $repoRoot -Arguments @("branch", "--show-current")
if ([string]::IsNullOrWhiteSpace($branch)) {
    $branch = Invoke-GitReadOnly -RepoPath $repoRoot -Arguments @("rev-parse", "--short", "HEAD")
}
$latestCommit = Invoke-GitReadOnly -RepoPath $repoRoot -Arguments @("log", "-1", "--format=%h%x1f%cI%x1f%s")
$gitStatus = Invoke-GitReadOnly -RepoPath $repoRoot -Arguments @("status", "--porcelain=v1", "--untracked-files=all", "--ignore-submodules=dirty")

$readmePath = Get-FirstExistingFile -Path $repoRoot -Names @("README.md", "readme.md", "README.txt", "README")
$readmeText = Read-TextFile -Path $readmePath
$description = Get-DescriptionFromReadme -ReadmeText $readmeText
$declared = Read-DeclaredMetadata -Path $repoRoot
$metadataReadiness = Get-RepoMetadataReadiness -RepoPath $repoRoot
$signals = Get-RepoSignals -Path $repoRoot
$packageFacts = Get-PackageFacts -Path $repoRoot
$inferredFields = New-Object System.Collections.Generic.List[object]

$fallbackType = Get-InferredType -Signals $signals -PackageFacts $packageFacts
$typeResult = Resolve-Field -DeclaredValue $declared.type -FallbackValue $fallbackType -Field "type" -Source $declared.source -InferredFields $inferredFields
$statusResult = Resolve-Field -DeclaredValue $declared.status -FallbackValue "unknown" -Field "status" -Source $declared.source -InferredFields $inferredFields
$priorityResult = Resolve-Field -DeclaredValue $declared.priority -FallbackValue "watch" -Field "priority" -Source $declared.source -InferredFields $inferredFields

$usableFallback = if (-not [string]::IsNullOrWhiteSpace($description)) {
    "This repo is done when $description"
}
else {
    "This repo is done when its purpose, main workflow, validation path, next steps, and blockers are clearly documented."
}
$usableResult = Resolve-Field -DeclaredValue $declared.usable_state -FallbackValue $usableFallback -Field "usable_state" -Source $declared.source -InferredFields $inferredFields

$criteria = @($declared.done_criteria)
if (@($criteria).Count -eq 0) {
    $inferredFields.Add([ordered]@{ field = "done_criteria"; reason = "No declared done criteria found; generated conservative starter criteria." })
    $criteria = @(
        [ordered]@{ id = "purpose-documented"; label = "Project purpose is documented"; status = if (-not [string]::IsNullOrWhiteSpace($description)) { "done" } else { "todo" } },
        [ordered]@{ id = "workflow-documented"; label = "Main run or usage workflow is documented"; status = "todo" },
        [ordered]@{ id = "next-steps-declared"; label = "Next steps and blockers are declared"; status = "todo" }
    )
}
else {
    $criteria = @($criteria | ForEach-Object {
        [ordered]@{
            id = [string](Get-Prop $_ "id" -Default (ConvertTo-Slug -Value ([string](Get-Prop $_ "label" -Default "criterion"))))
            label = [string](Get-Prop $_ "label" -Default ([string]$_))
            status = [string](Get-Prop $_ "status" -Default "todo")
        }
    })
}

$nextSteps = @($declared.next_steps)
if (@($nextSteps).Count -eq 0) {
    $inferredFields.Add([ordered]@{ field = "next_steps"; reason = "No declared next steps found; generated review action." })
    $nextSteps = @("Review and replace the generated Project Pulse metadata with repo-specific details.")
}

$blockers = @($declared.blockers)
if ($null -eq $declared.blockers) {
    $inferredFields.Add([ordered]@{ field = "blockers"; reason = "No declared blockers found; defaulted to an empty blocker list." })
    $blockers = @()
}

$doneCount = @($criteria | Where-Object { (Get-Prop $_ "status") -eq "done" }).Count
$countedCriteria = @($criteria | Where-Object { (Get-Prop $_ "status") -ne "skipped" }).Count
$completion = if ($null -ne $declared.completion) {
    [int]$declared.completion
}
elseif ($countedCriteria -gt 0) {
    [int][Math]::Round(($doneCount / $countedCriteria) * 100)
}
else {
    0
}

# completion is written into BOTH generated files so the .project-pulse.json
# draft and the PROJECT_STATUS.md draft never disagree on percent complete.
# The scanner still derives completion from done_criteria first; this declared
# value matches that derivation (and the markdown Completion: line below).
$projectPulseJson = [ordered]@{
    schema_version = 1
    type = [string]$typeResult.value
    usable_state = [string]$usableResult.value
    status = [string]$statusResult.value
    priority = [string]$priorityResult.value
    completion = $completion
    done_criteria = @($criteria)
    next_steps = @($nextSteps | ForEach-Object { [string]$_ })
    blockers = @($blockers | ForEach-Object { [string]$_ })
}

$criteriaMarkdown = @($criteria | ForEach-Object {
    $mark = if ((Get-Prop $_ "status") -eq "done") { "x" } else { " " }
    "- [$mark] $([string](Get-Prop $_ 'label' -Default 'Criterion'))"
}) -join "`n"
$nextMarkdown = if (@($projectPulseJson.next_steps).Count) { (@($projectPulseJson.next_steps) | ForEach-Object { "- $_" }) -join "`n" } else { "- Review and replace the generated Project Pulse metadata with repo-specific details." }
$blockerMarkdown = if (@($projectPulseJson.blockers).Count) { (@($projectPulseJson.blockers) | ForEach-Object { "- $_" }) -join "`n" } else { "- None currently." }

$projectStatusMd = @"
# Project Status

Type: $($projectPulseJson.type)
Status: $($projectPulseJson.status)
Priority: $($projectPulseJson.priority)
Completion: $completion%

## Intended Usable State

$($projectPulseJson.usable_state)

## Done Criteria

$criteriaMarkdown

## Current Status

This is a generated Project Pulse preview. Review it against the repo before writing metadata files.

## Next Steps

$nextMarkdown

## Blockers

$blockerMarkdown
"@

$projectPulseJsonContent = ($projectPulseJson | ConvertTo-Json -Depth 12)
$projectPulseJsonPath = Join-Path $repoRoot ".project-pulse.json"
$projectStatusPath = Join-Path $repoRoot "PROJECT_STATUS.md"
$projectPulseJsonExists = Test-Path -LiteralPath $projectPulseJsonPath -PathType Leaf
$projectStatusExists = Test-Path -LiteralPath $projectStatusPath -PathType Leaf
$projectPulseJsonAction = if ($projectPulseJsonExists) { "preview-update" } else { "preview-create" }
$projectStatusAction = if ($projectStatusExists) { "preview-update" } else { "preview-create" }
if ($CreateMissing) {
    $projectPulseJsonAction = if ($projectPulseJsonExists) { "skipped-existing" } else { "create" }
    $projectStatusAction = if ($projectStatusExists) { "skipped-existing" } else { "create" }
}
$criteriaSource = if ($null -ne $declared.done_criteria) { $declared.source } else { "inferred" }
$nextStepsSource = if ($null -ne $declared.next_steps) { $declared.source } else { "inferred" }
$blockersSource = if ($null -ne $declared.blockers) { $declared.source } else { "default" }
$typeField = New-FieldRecord -Resolved $typeResult
$statusField = New-FieldRecord -Resolved $statusResult
$priorityField = New-FieldRecord -Resolved $priorityResult
$usableStateField = New-FieldRecord -Resolved $usableResult

$latestParts = @(if (-not [string]::IsNullOrWhiteSpace($latestCommit)) { $latestCommit -split ([char]0x1f), 3 } else { @() })
$latestCommitRecord = if (@($latestParts).Count -ge 3) {
    [ordered]@{ hash = $latestParts[0]; date = $latestParts[1]; subject = $latestParts[2] }
} else {
    $null
}
$gitStatusState = if ([string]::IsNullOrWhiteSpace($gitStatus)) { "clean" } else { "dirty" }
$gitStatusPorcelain = if ($null -eq $gitStatus) { "" } else { $gitStatus }
$draftWarnings = @(Test-DraftMetadata -ProjectPulseJson $projectPulseJson -ProjectStatusMd $projectStatusMd)
$mode = if ($CreateMissing) { "create-missing" } else { "preview" }
$projectPulseJsonWouldWrite = $CreateMissing -and -not $projectPulseJsonExists
$projectStatusWouldWrite = $CreateMissing -and -not $projectStatusExists
$result = [ordered]@{
    schema_version = 1
    ok = $true
    mode = $mode
    repo = [ordered]@{
        name = $repoName
        path = $repoRoot
        branch = $branch
        latestCommit = $latestCommitRecord
        gitStatus = [ordered]@{
            state = $gitStatusState
            porcelain = $gitStatusPorcelain
        }
    }
    metadata = $metadataReadiness
    existing = [ordered]@{
        projectPulseJson = $projectPulseJsonExists
        projectStatusMd = $projectStatusExists
        metadataSource = $declared.source
        parseError = $declared.parse_error
    }
    evidence = [ordered]@{
        readmePath = $readmePath
        readmeSummary = $description
        signals = $signals
        package = $packageFacts
    }
    fields = [ordered]@{
        type = $typeField
        status = $statusField
        priority = $priorityField
        usable_state = $usableStateField
        done_criteria = [ordered]@{ value = @($criteria); source = $criteriaSource }
        next_steps = [ordered]@{ value = @($projectPulseJson.next_steps); source = $nextStepsSource }
        blockers = [ordered]@{ value = @($projectPulseJson.blockers); source = $blockersSource }
    }
    inferredFields = $inferredFields.ToArray()
    drafts = [ordered]@{
        projectPulseJson = [ordered]@{
            path = $projectPulseJsonPath
            exists = $projectPulseJsonExists
            wouldWrite = $projectPulseJsonWouldWrite
            parsed = $projectPulseJson
            content = $projectPulseJsonContent
        }
        projectStatusMd = [ordered]@{
            path = $projectStatusPath
            exists = $projectStatusExists
            wouldWrite = $projectStatusWouldWrite
            content = $projectStatusMd.TrimEnd()
        }
    }
    files = @(
        [ordered]@{ path = $projectPulseJsonPath; action = $projectPulseJsonAction },
        [ordered]@{ path = $projectStatusPath; action = $projectStatusAction }
    )
    manualDecisions = @(
        "Review inferred fields before writing metadata files.",
        "Replace fallback next steps with concrete repo-specific actions."
    )
    writes = @()
    created = @()
    skipped = @()
    validationWarnings = $draftWarnings
    metadataAfter = $null
}

if ($CreateMissing) {
    $created = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[object]
    if ($projectPulseJsonExists) {
        $skipped.Add([ordered]@{ path = $projectPulseJsonPath; reason = "already-exists" })
    }
    else {
        Write-TextNoBom -Path $projectPulseJsonPath -Content ($projectPulseJsonContent + "`n")
        $created.Add([ordered]@{ path = $projectPulseJsonPath; kind = "projectPulseJson" })
    }

    if ($projectStatusExists) {
        $skipped.Add([ordered]@{ path = $projectStatusPath; reason = "already-exists" })
    }
    else {
        Write-TextNoBom -Path $projectStatusPath -Content ($projectStatusMd.TrimEnd() + "`n")
        $created.Add([ordered]@{ path = $projectStatusPath; kind = "projectStatusMd" })
    }

    $result.created = $created.ToArray()
    $result.skipped = $skipped.ToArray()
    $result.writes = @($created.ToArray())
    $result.existing.projectPulseJson = Test-Path -LiteralPath $projectPulseJsonPath -PathType Leaf
    $result.existing.projectStatusMd = Test-Path -LiteralPath $projectStatusPath -PathType Leaf
    $result.metadataAfter = Get-RepoMetadataReadiness -RepoPath $repoRoot
}

$result | ConvertTo-Json -Depth 18
