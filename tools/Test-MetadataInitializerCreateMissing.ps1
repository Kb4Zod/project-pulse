<#
.SYNOPSIS
    Repeatable create-missing tests for Initialize-ProjectPulseRepoMetadata.ps1.

.DESCRIPTION
    Builds temporary Git repos, runs the metadata initializer in create-missing
    mode, asserts created files and skipped existing files, and proves existing
    metadata files are unchanged byte-for-byte.
#>
param(
    [string]$WorkRoot = (Join-Path ([System.IO.Path]::GetTempPath()) "project-pulse-metadata-create-tests"),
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
        [Parameter(Mandatory = $true)][string]$Name
    )

    $path = Join-Path $Root $Name
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    & git init $path | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "git init failed for fixture repo: $Name"
    Set-Content -LiteralPath (Join-Path $path "README.md") -Encoding utf8 -Value @"
# $Name

Create-missing fixture for Project Pulse metadata scaffolding.
"@
    return $path
}

function Get-GitStatusLines {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $status = & git -c safe.directory=* -C $RepoPath status --porcelain=v1 --untracked-files=all --ignore-submodules=dirty 2>$null
    Assert-True ($LASTEXITCODE -eq 0) "git status failed for fixture repo: $RepoPath"
    return @($status)
}

function Get-FileHashMap {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $hashes = @{}
    foreach ($item in Get-ChildItem -LiteralPath $RepoPath -Recurse -Force -File) {
        if ($item.FullName -like "*\.git\*") {
            continue
        }
        $relative = $item.FullName.Substring($RepoPath.Length).TrimStart("\")
        $hashes[$relative] = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
    }
    return $hashes
}

function Assert-HashUnchanged {
    param(
        [hashtable]$Before,
        [hashtable]$After,
        [string]$RelativePath,
        [string]$Name
    )

    Assert-True ($Before.ContainsKey($RelativePath)) "$Name expected pre-existing file in before snapshot: $RelativePath"
    Assert-True ($After.ContainsKey($RelativePath)) "$Name expected pre-existing file in after snapshot: $RelativePath"
    Assert-True ($Before[$RelativePath] -eq $After[$RelativePath]) "$Name existing file changed byte-for-byte: $RelativePath"
}

function Write-ProjectPulseJson {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $metadata = [ordered]@{
        schema_version = 1
        type = "cli/tool"
        usable_state = "This repo is done when existing JSON metadata is preserved."
        status = "active"
        priority = "next"
        done_criteria = @(
            [ordered]@{ id = "preserve-json"; label = "Existing JSON metadata is preserved"; status = "done" }
        )
        next_steps = @("Keep existing JSON untouched.")
        blockers = @()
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

This repo is done when existing status metadata is preserved.

## Done Criteria

- [x] Existing status metadata is preserved.
- [ ] Machine metadata is created.

## Current Status

Status metadata is present.

## Next Steps

- Keep existing status untouched.

## Blockers

- None currently.
"@
    [System.IO.File]::WriteAllText((Join-Path $RepoPath "PROJECT_STATUS.md"), $text, [System.Text.UTF8Encoding]::new($false))
}

function Invoke-CreateMissing {
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [switch]$ExpectFailure
    )

    $oldErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $script:InitializerPath -RepoPath $RepoPath -CreateMissing 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $oldErrorActionPreference
    }

    if ($ExpectFailure) {
        Assert-True ($exitCode -ne 0) "CreateMissing was expected to fail for: $RepoPath"
        return [ordered]@{ exitCode = $exitCode; output = ($output | Out-String) }
    }

    Assert-True ($exitCode -eq 0) "CreateMissing failed for ${RepoPath}: $($output | Out-String)"
    try {
        return (($output | Out-String) | ConvertFrom-Json)
    }
    catch {
        throw "CreateMissing output was not parseable JSON for ${RepoPath}: $($_.Exception.Message)`n$output"
    }
}

function Assert-ProjectPulseJsonValid {
    param([Parameter(Mandatory = $true)][string]$Path)

    Assert-True (Test-Path -LiteralPath $Path -PathType Leaf) "Missing .project-pulse.json: $Path"
    $json = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    foreach ($field in @("schema_version", "type", "usable_state", "status", "priority", "done_criteria", "next_steps", "blockers")) {
        Assert-True ($null -ne $json.PSObject.Properties[$field]) ".project-pulse.json missing required field: $field"
    }
}

function Assert-ProjectStatusValid {
    param([Parameter(Mandatory = $true)][string]$Path)

    Assert-True (Test-Path -LiteralPath $Path -PathType Leaf) "Missing PROJECT_STATUS.md: $Path"
    $text = Get-Content -LiteralPath $Path -Raw
    foreach ($line in @("Type:", "Status:", "Priority:", "Completion:")) {
        Assert-True ($text -match "(?im)^\s*$([regex]::Escape($line))") "PROJECT_STATUS.md missing required line: $line"
    }
    foreach ($section in @("## Intended Usable State", "## Done Criteria", "## Current Status", "## Next Steps", "## Blockers")) {
        Assert-True ($text -match [regex]::Escape($section)) "PROJECT_STATUS.md missing required section: $section"
    }
}

function Assert-ExpectedStatus {
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string[]]$ExpectedPaths,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $status = @(Get-GitStatusLines -RepoPath $RepoPath)
    $actual = @($status | Where-Object { $_ -match "^\?\? " } | ForEach-Object { $_.Substring(3) } | Sort-Object)
    $expected = @($ExpectedPaths | Sort-Object)
    Assert-True (($actual -join "|") -eq ($expected -join "|")) "$Name expected untracked paths '$($expected -join ', ')' but got '$($actual -join ', ')'. Full status: $($status -join '; ')"
}

function Get-MarkdownCompletion {
    param([Parameter(Mandatory = $true)][string]$Path)

    $text = Get-Content -LiteralPath $Path -Raw
    $match = [regex]::Match($text, "(?im)^\s*completion\s*[:=-]\s*(\d{1,3})\s*%?")
    Assert-True ($match.Success) "PROJECT_STATUS.md has no Completion line: $Path"
    return [int]$match.Groups[1].Value
}

function Assert-CompletionConsistent {
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $json = Get-Content -LiteralPath (Join-Path $RepoPath ".project-pulse.json") -Raw | ConvertFrom-Json
    Assert-True ($null -ne $json.PSObject.Properties["completion"]) "$Name generated .project-pulse.json should include a completion field."
    $mdCompletion = Get-MarkdownCompletion -Path (Join-Path $RepoPath "PROJECT_STATUS.md")
    Assert-True ([int]$json.completion -eq $mdCompletion) "$Name completion disagrees between files: .project-pulse.json $($json.completion) vs PROJECT_STATUS.md $mdCompletion%."
}

$work = Reset-Directory -Path $WorkRoot
try {
    $fixturesRoot = Join-Path $work "fixtures"
    New-Item -ItemType Directory -Force -Path $fixturesRoot | Out-Null

    $missing = New-FixtureRepo -Root $fixturesRoot -Name "missing"
    $withJson = New-FixtureRepo -Root $fixturesRoot -Name "with-json"
    $withStatus = New-FixtureRepo -Root $fixturesRoot -Name "with-status"
    $complete = New-FixtureRepo -Root $fixturesRoot -Name "complete"
    $nonGit = Join-Path $fixturesRoot "not-git"
    New-Item -ItemType Directory -Force -Path $nonGit | Out-Null

    Write-ProjectPulseJson -RepoPath $withJson
    Write-ProjectStatus -RepoPath $withStatus
    Write-ProjectPulseJson -RepoPath $complete
    Write-ProjectStatus -RepoPath $complete

    $beforeWithJson = Get-FileHashMap -RepoPath $withJson
    $beforeWithStatus = Get-FileHashMap -RepoPath $withStatus
    $beforeComplete = Get-FileHashMap -RepoPath $complete

    $missingResult = Invoke-CreateMissing -RepoPath $missing
    Assert-True ($missingResult.mode -eq "create-missing") "missing should report create-missing mode."
    Assert-True (@($missingResult.created).Count -eq 2) "missing should create two files."
    Assert-ProjectPulseJsonValid -Path (Join-Path $missing ".project-pulse.json")
    Assert-ProjectStatusValid -Path (Join-Path $missing "PROJECT_STATUS.md")
    # D4: the two generated files must report the same completion percentage.
    Assert-CompletionConsistent -RepoPath $missing -Name "missing"
    Assert-ExpectedStatus -RepoPath $missing -ExpectedPaths @(".project-pulse.json", "PROJECT_STATUS.md", "README.md") -Name "missing"

    $withJsonResult = Invoke-CreateMissing -RepoPath $withJson
    Assert-True (@($withJsonResult.created).Count -eq 1) "with-json should create one file."
    Assert-True (@($withJsonResult.skipped | Where-Object { $_.path -like "*.project-pulse.json" }).Count -eq 1) "with-json should skip existing .project-pulse.json."
    Assert-ProjectStatusValid -Path (Join-Path $withJson "PROJECT_STATUS.md")
    $afterWithJson = Get-FileHashMap -RepoPath $withJson
    Assert-HashUnchanged -Before $beforeWithJson -After $afterWithJson -RelativePath ".project-pulse.json" -Name "with-json"
    Assert-ExpectedStatus -RepoPath $withJson -ExpectedPaths @(".project-pulse.json", "PROJECT_STATUS.md", "README.md") -Name "with-json"

    $withStatusResult = Invoke-CreateMissing -RepoPath $withStatus
    Assert-True (@($withStatusResult.created).Count -eq 1) "with-status should create one file."
    Assert-True (@($withStatusResult.skipped | Where-Object { $_.path -like "*PROJECT_STATUS.md" }).Count -eq 1) "with-status should skip existing PROJECT_STATUS.md."
    Assert-ProjectPulseJsonValid -Path (Join-Path $withStatus ".project-pulse.json")
    $afterWithStatus = Get-FileHashMap -RepoPath $withStatus
    Assert-HashUnchanged -Before $beforeWithStatus -After $afterWithStatus -RelativePath "PROJECT_STATUS.md" -Name "with-status"
    Assert-ExpectedStatus -RepoPath $withStatus -ExpectedPaths @(".project-pulse.json", "PROJECT_STATUS.md", "README.md") -Name "with-status"

    $completeResult = Invoke-CreateMissing -RepoPath $complete
    Assert-True (@($completeResult.created).Count -eq 0) "complete should create no files."
    Assert-True (@($completeResult.skipped).Count -eq 2) "complete should skip two files."
    $afterComplete = Get-FileHashMap -RepoPath $complete
    Assert-HashUnchanged -Before $beforeComplete -After $afterComplete -RelativePath ".project-pulse.json" -Name "complete"
    Assert-HashUnchanged -Before $beforeComplete -After $afterComplete -RelativePath "PROJECT_STATUS.md" -Name "complete"
    Assert-ExpectedStatus -RepoPath $complete -ExpectedPaths @(".project-pulse.json", "PROJECT_STATUS.md", "README.md") -Name "complete"

    $failure = Invoke-CreateMissing -RepoPath $nonGit -ExpectFailure
    Assert-True ($failure.output -match "not a Git work tree") "non-Git failure should mention non-Git work tree."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $nonGit ".project-pulse.json") -PathType Leaf)) "non-Git should not create .project-pulse.json."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $nonGit "PROJECT_STATUS.md") -PathType Leaf)) "non-Git should not create PROJECT_STATUS.md."

    Write-Host "Metadata initializer create-missing test passed."
    Write-Host "  Fixture root: $fixturesRoot"
    Write-Host "  Cases: missing, with-json, with-status, complete, non-git"
}
finally {
    if (-not $KeepFixtures) {
        if (Test-Path -LiteralPath $work) {
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    }
}
