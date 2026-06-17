<#
.SYNOPSIS
    Repeatable preview-mode tests for Initialize-ProjectPulseRepoMetadata.ps1.

.DESCRIPTION
    Builds temporary Git repos, runs the metadata initializer in preview mode,
    asserts the JSON contract, and proves preview mode does not create, update,
    or delete files in the target repos.
#>
param(
    [string]$WorkRoot = (Join-Path ([System.IO.Path]::GetTempPath()) "project-pulse-metadata-preview-tests"),
    [switch]$KeepFixtures
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$script:InitializerPath = Join-Path $script:RepoRoot "tools\Initialize-ProjectPulseRepoMetadata.ps1"

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )
    if (-not $Condition) {
        throw $Message
    }
}

function Reset-Directory {
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    $tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd("\")
    $tempPrefix = $tempRoot + "\"
    if ($full -ne $tempRoot -and -not $full.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to reset non-temp test workspace: $full"
    }
    if (Test-Path -LiteralPath $full) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $full | Out-Null
    return $full
}

function New-FixtureRepo {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Name,
        [switch]$NoReadme
    )

    $path = Join-Path $Root $Name
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    & git init $path | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "git init failed for fixture repo: $Name"
    if (-not $NoReadme) {
        Set-Content -LiteralPath (Join-Path $path "README.md") -Encoding utf8 -Value @"
# $Name

Preview fixture for Project Pulse metadata scaffolding.
"@
    }
    return $path
}

function Get-GitStatusText {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $status = & git -c safe.directory=* -C $RepoPath status --porcelain=v1 --untracked-files=all --ignore-submodules=dirty 2>$null
    Assert-True ($LASTEXITCODE -eq 0) "git status failed for fixture repo: $RepoPath"
    return ($status -join "`n")
}

function Get-FileSnapshot {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $items = @{}
    foreach ($item in Get-ChildItem -LiteralPath $RepoPath -Recurse -Force -File) {
        if ($item.FullName -like "*\.git\*") {
            continue
        }
        $relative = $item.FullName.Substring($RepoPath.Length).TrimStart("\")
        $items[$relative] = $item.Length
    }
    return $items
}

function Assert-SnapshotEqual {
    param(
        [hashtable]$Before,
        [hashtable]$After,
        [string]$Name
    )

    $beforeKeys = @($Before.Keys | Sort-Object)
    $afterKeys = @($After.Keys | Sort-Object)
    Assert-True (($beforeKeys -join "|") -eq ($afterKeys -join "|")) "$Name file list changed after preview."
    foreach ($key in $beforeKeys) {
        Assert-True ($Before[$key] -eq $After[$key]) "$Name file size changed after preview: $key"
    }
}

function Write-ProjectPulseJson {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $metadata = [ordered]@{
        schema_version = 1
        type = "cli/tool"
        usable_state = "This repo is done when the declared CLI workflow is preserved."
        status = "active"
        priority = "next"
        done_criteria = @(
            [ordered]@{ id = "declared"; label = "Declared metadata is preserved"; status = "done" }
        )
        next_steps = @("Keep the declared next step.")
        blockers = @("Keep the declared blocker.")
    }
    [System.IO.File]::WriteAllText((Join-Path $RepoPath ".project-pulse.json"), ($metadata | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
}

function Write-ProjectStatus {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $text = @"
# Project Status

Type: docs/knowledge-base
Status: paused
Priority: watch
Completion: 50%

## Intended Usable State

This repo is done when the status note can seed metadata preview.

## Done Criteria

- [x] Status note exists.
- [ ] Machine metadata is created.

## Current Status

Status metadata is present.

## Next Steps

- Convert the status note into machine metadata.

## Blockers

- None currently.
"@
    [System.IO.File]::WriteAllText((Join-Path $RepoPath "PROJECT_STATUS.md"), $text, [System.Text.UTF8Encoding]::new($false))
}

function Invoke-Preview {
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [switch]$ExpectFailure
    )

    $oldErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $script:InitializerPath -RepoPath $RepoPath -Preview 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $oldErrorActionPreference
    }
    if ($ExpectFailure) {
        Assert-True ($exitCode -ne 0) "Preview was expected to fail for: $RepoPath"
        return [ordered]@{ exitCode = $exitCode; output = ($output | Out-String) }
    }
    Assert-True ($exitCode -eq 0) "Preview failed for ${RepoPath}: $($output | Out-String)"
    try {
        return (($output | Out-String) | ConvertFrom-Json)
    }
    catch {
        throw "Preview output was not parseable JSON for ${RepoPath}: $($_.Exception.Message)`n$output"
    }
}

function Assert-NoWritePreview {
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][scriptblock]$Assertions,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $beforeStatus = Get-GitStatusText -RepoPath $RepoPath
    $beforeSnapshot = Get-FileSnapshot -RepoPath $RepoPath
    $preview = Invoke-Preview -RepoPath $RepoPath
    & $Assertions $preview
    $afterStatus = Get-GitStatusText -RepoPath $RepoPath
    $afterSnapshot = Get-FileSnapshot -RepoPath $RepoPath
    Assert-True ($afterStatus -eq $beforeStatus) "$Name Git status changed after preview."
    Assert-SnapshotEqual -Before $beforeSnapshot -After $afterSnapshot -Name $Name
}

$work = Reset-Directory -Path $WorkRoot
try {
    $fixturesRoot = Join-Path $work "fixtures"
    New-Item -ItemType Directory -Force -Path $fixturesRoot | Out-Null

    $missing = New-FixtureRepo -Root $fixturesRoot -Name "missing"
    $withJson = New-FixtureRepo -Root $fixturesRoot -Name "with-json"
    $withStatus = New-FixtureRepo -Root $fixturesRoot -Name "with-status"
    $sparse = New-FixtureRepo -Root $fixturesRoot -Name "sparse" -NoReadme
    $nonGit = Join-Path $fixturesRoot "not-git"
    New-Item -ItemType Directory -Force -Path $nonGit | Out-Null

    Write-ProjectPulseJson -RepoPath $withJson
    Write-ProjectStatus -RepoPath $withStatus

    Assert-NoWritePreview -RepoPath $missing -Name "missing" -Assertions {
        param($preview)
        Assert-True ($preview.ok -eq $true) "missing preview should be ok."
        Assert-True ($preview.mode -eq "preview") "missing preview should be preview mode."
        Assert-True ($preview.writes.Count -eq 0) "missing preview should report no writes."
        Assert-True ($preview.metadata.readiness -eq "missing") "missing preview should report missing readiness."
        Assert-True (-not [string]::IsNullOrWhiteSpace($preview.drafts.projectPulseJson.content)) "missing preview should include .project-pulse.json content."
        Assert-True (-not [string]::IsNullOrWhiteSpace($preview.drafts.projectStatusMd.content)) "missing preview should include PROJECT_STATUS.md content."
        Assert-True ($preview.drafts.projectPulseJson.exists -eq $false) "missing preview should report .project-pulse.json absent."
        Assert-True ($preview.drafts.projectStatusMd.exists -eq $false) "missing preview should report PROJECT_STATUS.md absent."
    }

    Assert-NoWritePreview -RepoPath $withJson -Name "with-json" -Assertions {
        param($preview)
        Assert-True ($preview.existing.projectPulseJson -eq $true) "with-json should report existing .project-pulse.json."
        Assert-True ($preview.drafts.projectPulseJson.parsed.type -eq "cli/tool") "with-json should preserve declared type."
        Assert-True ($preview.drafts.projectPulseJson.parsed.status -eq "active") "with-json should preserve declared status."
        Assert-True ($preview.drafts.projectPulseJson.parsed.priority -eq "next") "with-json should preserve declared priority."
        Assert-True ($preview.drafts.projectPulseJson.parsed.usable_state -eq "This repo is done when the declared CLI workflow is preserved.") "with-json should preserve usable state."
        Assert-True (@($preview.drafts.projectPulseJson.parsed.next_steps) -contains "Keep the declared next step.") "with-json should preserve next steps."
        Assert-True (@($preview.drafts.projectPulseJson.parsed.blockers) -contains "Keep the declared blocker.") "with-json should preserve blockers."
    }

    Assert-NoWritePreview -RepoPath $withStatus -Name "with-status" -Assertions {
        param($preview)
        Assert-True ($preview.metadata.readiness -eq "human-only") "with-status should report human-only readiness."
        Assert-True ($preview.drafts.projectPulseJson.parsed.type -eq "docs/knowledge-base") "with-status should preserve status-file type."
        Assert-True ($preview.drafts.projectPulseJson.parsed.status -eq "paused") "with-status should preserve status-file status."
        Assert-True ($preview.drafts.projectPulseJson.parsed.priority -eq "watch") "with-status should preserve status-file priority."
        Assert-True (@($preview.drafts.projectPulseJson.parsed.next_steps) -contains "Convert the status note into machine metadata.") "with-status should preserve status-file next step."
    }

    Assert-NoWritePreview -RepoPath $sparse -Name "sparse" -Assertions {
        param($preview)
        Assert-True (-not [string]::IsNullOrWhiteSpace($preview.drafts.projectPulseJson.parsed.type)) "sparse should emit a type."
        Assert-True ($preview.drafts.projectPulseJson.parsed.status -eq "unknown") "sparse should default status to unknown."
        Assert-True ($preview.drafts.projectPulseJson.parsed.priority -eq "watch") "sparse should default priority to watch."
        Assert-True (@($preview.drafts.projectPulseJson.parsed.next_steps).Count -gt 0) "sparse should emit non-empty next steps."
        Assert-True (@($preview.inferredFields).Count -gt 0) "sparse should report inferred/default fields."
    }

    $failure = Invoke-Preview -RepoPath $nonGit -ExpectFailure
    Assert-True ($failure.output -match "not a Git work tree") "non-Git failure should mention non-Git work tree."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $nonGit ".project-pulse.json") -PathType Leaf)) "non-Git preview should not create .project-pulse.json."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $nonGit "PROJECT_STATUS.md") -PathType Leaf)) "non-Git preview should not create PROJECT_STATUS.md."

    Write-Host "Metadata initializer preview test passed."
    Write-Host "  Fixture root: $fixturesRoot"
    Write-Host "  Cases: missing, with-json, with-status, sparse, non-git"
}
finally {
    if (-not $KeepFixtures) {
        if (Test-Path -LiteralPath $work) {
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    }
}
