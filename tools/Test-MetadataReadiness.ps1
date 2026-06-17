<#
.SYNOPSIS
    Repeatable fixture test for Project Pulse metadata readiness scanning.

.DESCRIPTION
    Builds temporary Git repos covering every metadata readiness bucket, runs
    the read-only Project Pulse scanner against only those fixtures, and asserts
    the scanner output plus fixture Git status stability.

    The fixtures are generated at runtime so this repo does not need to commit
    nested Git repositories. No network access or dependency installation is
    required.

.PARAMETER WorkRoot
    Temporary workspace for generated fixture repos and scan output. Defaults
    to a Project Pulse-specific folder under the current user's temp directory.

.PARAMETER KeepFixtures
    Leave the temporary workspace in place after the test finishes.
#>
param(
    [string]$WorkRoot = (Join-Path ([System.IO.Path]::GetTempPath()) "project-pulse-metadata-readiness-tests"),
    [switch]$KeepFixtures
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$script:ScannerPath = Join-Path $script:RepoRoot "tools\Update-ProjectPulse.ps1"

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
        [Parameter(Mandatory = $true)][string]$Name
    )

    $path = Join-Path $Root $Name
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    & git init $path | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "git init failed for fixture repo: $Name"

    Set-Content -LiteralPath (Join-Path $path "README.md") -Encoding utf8 -Value @"
# $Name

Fixture repo for Project Pulse metadata readiness tests.
"@

    return $path
}

function Get-GitStatusText {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $status = & git -c safe.directory=* -C $RepoPath status --porcelain=v1 --untracked-files=all --ignore-submodules=dirty 2>$null
    Assert-True ($LASTEXITCODE -eq 0) "git status failed for fixture repo: $RepoPath"
    return ($status -join "`n")
}

function Write-ProjectPulseJson {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $metadata = [ordered]@{
        schema_version = 1
        type = "cli/tool"
        usable_state = "This repo is done when metadata readiness can be tested."
        status = "active"
        priority = "watch"
        done_criteria = @(
            [ordered]@{
                id = "metadata-readiness"
                label = "Metadata readiness is testable"
                status = "done"
            }
        )
        next_steps = @("Keep fixture stable.")
        blockers = @()
    }
    $json = $metadata | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText((Join-Path $RepoPath ".project-pulse.json"), $json, [System.Text.UTF8Encoding]::new($false))
}

function Write-ProjectStatus {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $text = @"
# Project Status

Type: cli/tool
Status: active
Priority: watch
Completion: 100%

## Intended Usable State

This repo is done when metadata readiness can be tested.

## Done Criteria

- [x] Metadata readiness is testable.

## Current Status

Fixture is complete.

## Next Steps

- Keep fixture stable.

## Blockers

- None currently.
"@
    [System.IO.File]::WriteAllText((Join-Path $RepoPath "PROJECT_STATUS.md"), $text, [System.Text.UTF8Encoding]::new($false))
}

function New-TestConfig {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $config = [ordered]@{
        roots = @($Root)
        outputJson = "out\project-pulse.json"
        outputHtml = "out\project-pulse.html"
        repoIndexJson = "out\repo-index.json"
        historyDirectory = "out\history"
        historyRetentionDays = 7
        maxTodoFiles = 20
        maxTodosPerRepo = 10
        maxReadmeCharacters = 2000
        excludeDirectoryNames = @(".git", "node_modules", "vendor", "target", "bin", "obj", "dist", "build")
    }
    $json = $config | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, [System.Text.UTF8Encoding]::new($false))
}

function Invoke-Scanner {
    param([Parameter(Mandatory = $true)][string]$ConfigPath)

    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:ScannerPath -ConfigPath $ConfigPath | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "Project Pulse scanner failed."
}

$work = Reset-Directory -Path $WorkRoot
try {
    $fixturesRoot = Join-Path $work "fixtures"
    New-Item -ItemType Directory -Force -Path $fixturesRoot | Out-Null

    $expectedReadiness = [ordered]@{
        "complete" = "complete"
        "empty-arrays" = "machine-only"
        "machine-only" = "machine-only"
        "human-only" = "human-only"
        "missing" = "missing"
        "invalid" = "invalid"
        "invalid-with-status" = "invalid"
        "partial" = "partial"
    }
    $expectedActions = [ordered]@{
        "complete" = "none"
        "empty-arrays" = "create-project-status"
        "machine-only" = "create-project-status"
        "human-only" = "create-project-pulse-json"
        "missing" = "create-metadata"
        "invalid" = "repair-project-pulse-json"
        "invalid-with-status" = "repair-project-pulse-json"
        "partial" = "repair-metadata"
    }

    $repoPaths = @{}
    foreach ($name in $expectedReadiness.Keys) {
        $repoPaths[$name] = New-FixtureRepo -Root $fixturesRoot -Name $name
    }

    Write-ProjectPulseJson -RepoPath $repoPaths["complete"]
    Write-ProjectStatus -RepoPath $repoPaths["complete"]
    Write-ProjectPulseJson -RepoPath $repoPaths["empty-arrays"]
    Write-ProjectPulseJson -RepoPath $repoPaths["machine-only"]
    Write-ProjectStatus -RepoPath $repoPaths["human-only"]
    [System.IO.File]::WriteAllText((Join-Path $repoPaths["invalid"] ".project-pulse.json"), "{ invalid json", [System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText((Join-Path $repoPaths["invalid-with-status"] ".project-pulse.json"), "{ invalid json", [System.Text.UTF8Encoding]::new($false))
    Write-ProjectStatus -RepoPath $repoPaths["invalid-with-status"]
    [System.IO.File]::WriteAllText((Join-Path $repoPaths["partial"] ".project-pulse.json"), "{`"schema_version`":1,`"type`":`"cli/tool`"}", [System.Text.UTF8Encoding]::new($false))

    $configPath = Join-Path $work "project-pulse.config.json"
    New-TestConfig -Root $fixturesRoot -Path $configPath

    $beforeStatus = @{}
    foreach ($name in $expectedReadiness.Keys) {
        $beforeStatus[$name] = Get-GitStatusText -RepoPath $repoPaths[$name]
    }

    Invoke-Scanner -ConfigPath $configPath

    $outputPath = Join-Path $work "out\project-pulse.json"
    Assert-True (Test-Path -LiteralPath $outputPath -PathType Leaf) "Scanner did not create output JSON: $outputPath"

    $data = $null
    try {
        $data = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json
    }
    catch {
        throw "Scanner output is not valid JSON: $($_.Exception.Message)"
    }

    Assert-True ([int]$data.repoCount -eq $expectedReadiness.Count) "Expected $($expectedReadiness.Count) repos, found $($data.repoCount)."

    foreach ($name in $expectedReadiness.Keys) {
        $repo = @($data.repos | Where-Object { $_.name -eq $name }) | Select-Object -First 1
        Assert-True ($null -ne $repo) "Missing fixture repo in scanner output: $name"
        Assert-True ($null -ne $repo.metadata) "Missing metadata object for fixture repo: $name"
        Assert-True ($repo.metadata.readiness -eq $expectedReadiness[$name]) "$name readiness expected '$($expectedReadiness[$name])' but got '$($repo.metadata.readiness)'."
        Assert-True ($repo.metadata.recommendedAction -eq $expectedActions[$name]) "$name recommendedAction expected '$($expectedActions[$name])' but got '$($repo.metadata.recommendedAction)'."
        Assert-True ($null -ne $repo.metadata.projectPulseJson) "$name is missing metadata.projectPulseJson."
        Assert-True ($null -ne $repo.metadata.projectStatusMd) "$name is missing metadata.projectStatusMd."

        if ($name -eq "complete") {
            Assert-True ($repo.metadata.projectPulseJson.valid -eq $true) "complete fixture should have valid .project-pulse.json."
            Assert-True ($repo.metadata.projectStatusMd.valid -eq $true) "complete fixture should have valid PROJECT_STATUS.md."
        }
        elseif ($name -eq "empty-arrays") {
            Assert-True ($repo.metadata.projectPulseJson.valid -eq $true) "empty-arrays fixture should treat present empty JSON arrays as valid."
            Assert-True (@($repo.metadata.projectPulseJson.missingRequiredFields).Count -eq 0) "empty-arrays fixture should not report missing JSON fields."
        }
        elseif ($name -eq "partial") {
            Assert-True (@($repo.metadata.projectPulseJson.missingRequiredFields) -contains "usable_state") "partial fixture should report missing usable_state."
            Assert-True (@($repo.metadata.projectPulseJson.missingRequiredFields) -contains "blockers") "partial fixture should report missing blockers."
        }
        elseif ($name -eq "invalid") {
            Assert-True (-not [string]::IsNullOrWhiteSpace($repo.metadata.projectPulseJson.parseError)) "invalid fixture should report a JSON parseError."
        }
        elseif ($name -eq "invalid-with-status") {
            Assert-True (-not [string]::IsNullOrWhiteSpace($repo.metadata.projectPulseJson.parseError)) "invalid-with-status fixture should report a JSON parseError."
            Assert-True ($repo.metadata.projectStatusMd.valid -eq $true) "invalid-with-status fixture should have a valid PROJECT_STATUS.md fallback."
            Assert-True ($repo.metadata.readiness -eq "invalid") "invalid-with-status fixture should keep invalid JSON as the readiness state."
        }
        elseif ($name -eq "missing") {
            Assert-True ($repo.metadata.projectPulseJson.exists -eq $false) "missing fixture should not report .project-pulse.json as existing."
            Assert-True ($repo.metadata.projectStatusMd.exists -eq $false) "missing fixture should not report PROJECT_STATUS.md as existing."
        }
    }

    foreach ($name in $expectedReadiness.Keys) {
        $after = Get-GitStatusText -RepoPath $repoPaths[$name]
        Assert-True ($after -eq $beforeStatus[$name]) "Fixture repo Git status changed after scan: $name"
    }

    Write-Host "Metadata readiness fixture test passed."
    Write-Host "  Fixture root: $fixturesRoot"
    Write-Host "  Output: $outputPath"
    foreach ($repo in @($data.repos | Sort-Object name)) {
        Write-Host ("  {0}: {1} ({2})" -f $repo.name, $repo.metadata.readiness, $repo.metadata.recommendedAction)
    }
}
finally {
    if (-not $KeepFixtures) {
        if (Test-Path -LiteralPath $work) {
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    }
}
