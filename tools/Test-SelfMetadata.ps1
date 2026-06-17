<#
.SYNOPSIS
    Project Pulse dogfoods its own repo metadata.

.DESCRIPTION
    The tool that reports stale/incomplete repo metadata must not ship with
    stale/incomplete metadata of its own (review defect D7). This test runs the
    shared readiness classifier against this repo and asserts:

      - readiness is `complete` (both metadata files valid);
      - `.project-pulse.json` and `PROJECT_STATUS.md` agree on type, status,
        priority, and completion;
      - the declared completion is not stale relative to the declared
        done_criteria (it equals the criteria-derived percentage).

    It uses the same `Get-RepoMetadataReadiness` the scanner and initializer use,
    so it also exercises the single-source-of-truth module.
#>
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
Import-Module (Join-Path $PSScriptRoot "ProjectPulse.Common.psm1") -Force

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw $Message
    }
}

$readiness = Get-RepoMetadataReadiness -RepoPath $script:RepoRoot
Assert-True ($readiness.readiness -eq "complete") `
    "Project Pulse's own metadata should be 'complete' but is '$($readiness.readiness)'. Missing JSON fields: [$($readiness.projectPulseJson.missingRequiredFields -join ', ')]; missing MD sections: [$($readiness.projectStatusMd.missingRequiredSections -join ', ')]."
Assert-True ($readiness.projectPulseJson.valid -eq $true) "Own .project-pulse.json should be valid."
Assert-True ($readiness.projectStatusMd.valid -eq $true) "Own PROJECT_STATUS.md should be valid."

# Cross-file consistency.
$json = Get-Content -LiteralPath (Join-Path $script:RepoRoot ".project-pulse.json") -Raw | ConvertFrom-Json
$mdText = Get-Content -LiteralPath (Join-Path $script:RepoRoot "PROJECT_STATUS.md") -Raw

function Get-MdLine {
    param([string]$Text, [string]$Field)
    $match = [regex]::Match($Text, "(?im)^\s*$([regex]::Escape($Field))\s*[:=-]\s*(.+?)\s*$")
    Assert-True ($match.Success) "PROJECT_STATUS.md is missing the '$Field' line."
    return $match.Groups[1].Value.Trim()
}

Assert-True ((Get-MdLine -Text $mdText -Field "Type") -eq [string]$json.type) "type disagrees between .project-pulse.json and PROJECT_STATUS.md."
Assert-True ((Get-MdLine -Text $mdText -Field "Status") -eq [string]$json.status) "status disagrees between .project-pulse.json and PROJECT_STATUS.md."
Assert-True ((Get-MdLine -Text $mdText -Field "Priority") -eq [string]$json.priority) "priority disagrees between .project-pulse.json and PROJECT_STATUS.md."

$mdCompletion = [int]((Get-MdLine -Text $mdText -Field "Completion") -replace "%", "")
Assert-True ($null -ne $json.PSObject.Properties["completion"]) "Own .project-pulse.json should declare completion."
Assert-True ([int]$json.completion -eq $mdCompletion) "completion disagrees: .project-pulse.json $($json.completion) vs PROJECT_STATUS.md $mdCompletion%."

# Staleness guard: declared completion must match the declared done_criteria.
$criteria = @($json.done_criteria)
$counted = @($criteria | Where-Object { $_.status -ne "skipped" })
Assert-True ($counted.Count -gt 0) "Own metadata should declare done_criteria."
$done = @($counted | Where-Object { $_.status -eq "done" })
$derived = [int][Math]::Round(($done.Count / $counted.Count) * 100)
Assert-True ([int]$json.completion -eq $derived) `
    "Declared completion ($($json.completion)) is stale vs done_criteria (derived $derived from $($done.Count)/$($counted.Count) done)."

Write-Host "Self metadata test passed."
Write-Host "  Repo: $script:RepoRoot"
Write-Host "  Readiness: $($readiness.readiness); completion: $($json.completion)% ($($done.Count)/$($counted.Count) criteria done)"
