<#
.SYNOPSIS
    Contract test: the scanner and the metadata initializer must classify repo
    metadata readiness identically.

.DESCRIPTION
    Both Update-ProjectPulse.ps1 (the read-only scanner, which drives the
    dashboard's displayed/filtered readiness) and
    Initialize-ProjectPulseRepoMetadata.ps1 (preview + the post-create
    `metadataAfter`) report a `metadata` readiness object per repo. They used to
    contain independent copies of the validation logic that disagreed on
    present-but-empty required fields; both now call the shared functions in
    ProjectPulse.Common.psm1.

    This harness builds temporary Git fixtures (including the empty-field
    regression case), computes readiness through BOTH entry points, and asserts
    they agree on readiness, json validity, missing required fields, and
    PROJECT_STATUS.md validity. It fails if the two ever fork again.

.PARAMETER WorkRoot
    Temporary workspace for generated fixture repos and scan output.

.PARAMETER KeepFixtures
    Leave the temporary workspace in place after the test finishes.
#>
param(
    [string]$WorkRoot = (Join-Path ([System.IO.Path]::GetTempPath()) "project-pulse-metadata-parity-tests"),
    [switch]$KeepFixtures
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$script:ScannerPath = Join-Path $script:RepoRoot "tools\Update-ProjectPulse.ps1"
$script:InitializerPath = Join-Path $script:RepoRoot "tools\Initialize-ProjectPulseRepoMetadata.ps1"

function Assert-True {
    param([bool]$Condition, [string]$Message)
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

Fixture repo for Project Pulse metadata readiness parity tests.
"@
    return $path
}

function Write-TextNoBom {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

function Write-ValidJson {
    param([string]$RepoPath)
    $metadata = [ordered]@{
        schema_version = 1
        type = "cli/tool"
        usable_state = "This repo is done when readiness parity can be tested."
        status = "active"
        priority = "watch"
        done_criteria = @([ordered]@{ id = "parity"; label = "Parity is testable"; status = "done" })
        next_steps = @("Keep fixture stable.")
        blockers = @()
    }
    Write-TextNoBom -Path (Join-Path $RepoPath ".project-pulse.json") -Content ($metadata | ConvertTo-Json -Depth 8)
}

function Write-ValidStatus {
    param([string]$RepoPath)
    $text = @"
# Project Status

Type: cli/tool
Status: active
Priority: watch
Completion: 100%

## Intended Usable State

This repo is done when readiness parity can be tested.

## Done Criteria

- [x] Parity is testable.

## Current Status

Fixture is complete.

## Next Steps

- Keep fixture stable.

## Blockers

- None currently.
"@
    Write-TextNoBom -Path (Join-Path $RepoPath "PROJECT_STATUS.md") -Content $text
}

function New-TestConfig {
    param([string]$Root, [string]$Path)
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
    Write-TextNoBom -Path $Path -Content ($config | ConvertTo-Json -Depth 8)
}

function Invoke-Scanner {
    param([string]$ConfigPath)
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:ScannerPath -ConfigPath $ConfigPath | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "Project Pulse scanner failed."
}

function Invoke-Preview {
    param([string]$RepoPath)
    $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $script:InitializerPath -RepoPath $RepoPath -Preview 2>&1
    Assert-True ($LASTEXITCODE -eq 0) "Initializer preview failed for ${RepoPath}: $($output | Out-String)"
    try {
        return (($output | Out-String) | ConvertFrom-Json)
    }
    catch {
        throw "Initializer preview output was not parseable JSON for ${RepoPath}: $($_.Exception.Message)"
    }
}

function Sorted-Join {
    param($Value)
    return ((@($Value) | ForEach-Object { [string]$_ } | Sort-Object) -join "|")
}

$work = Reset-Directory -Path $WorkRoot
try {
    $fixturesRoot = Join-Path $work "fixtures"
    New-Item -ItemType Directory -Force -Path $fixturesRoot | Out-Null

    # One fixture per readiness bucket, plus the empty-field regression case
    # that originally exposed the scanner/initializer fork.
    $names = @("complete", "machine-only", "human-only", "missing", "invalid", "partial", "empty-fields")
    $repoPaths = @{}
    foreach ($name in $names) {
        $repoPaths[$name] = New-FixtureRepo -Root $fixturesRoot -Name $name
    }

    Write-ValidJson -RepoPath $repoPaths["complete"]
    Write-ValidStatus -RepoPath $repoPaths["complete"]
    Write-ValidJson -RepoPath $repoPaths["machine-only"]
    Write-ValidStatus -RepoPath $repoPaths["human-only"]
    Write-TextNoBom -Path (Join-Path $repoPaths["invalid"] ".project-pulse.json") -Content "{ invalid json"
    Write-TextNoBom -Path (Join-Path $repoPaths["partial"] ".project-pulse.json") -Content "{`"schema_version`":1,`"type`":`"cli/tool`"}"
    # Parses cleanly, but required scalar fields are present-and-empty: the exact
    # case where the two validators used to disagree (machine-only vs partial).
    $emptyFields = [ordered]@{
        schema_version = 1
        type = ""
        usable_state = ""
        status = "active"
        priority = "watch"
        done_criteria = @()
        next_steps = @()
        blockers = @()
    }
    Write-TextNoBom -Path (Join-Path $repoPaths["empty-fields"] ".project-pulse.json") -Content ($emptyFields | ConvertTo-Json -Depth 8)

    $configPath = Join-Path $work "project-pulse.config.json"
    New-TestConfig -Root $fixturesRoot -Path $configPath
    Invoke-Scanner -ConfigPath $configPath

    $data = Get-Content -LiteralPath (Join-Path $work "out\project-pulse.json") -Raw | ConvertFrom-Json

    $expectedReadiness = @{
        "complete" = "complete"
        "machine-only" = "machine-only"
        "human-only" = "human-only"
        "missing" = "missing"
        "invalid" = "invalid"
        "partial" = "partial"
        "empty-fields" = "partial"
    }

    foreach ($name in $names) {
        $scannerRepo = @($data.repos | Where-Object { $_.name -eq $name }) | Select-Object -First 1
        Assert-True ($null -ne $scannerRepo) "Scanner output is missing fixture repo: $name"
        $scanner = $scannerRepo.metadata
        $initializer = (Invoke-Preview -RepoPath $repoPaths[$name]).metadata

        Assert-True ($scanner.readiness -eq $initializer.readiness) `
            "$name readiness disagrees: scanner '$($scanner.readiness)' vs initializer '$($initializer.readiness)'."
        Assert-True ($scanner.readiness -eq $expectedReadiness[$name]) `
            "$name readiness expected '$($expectedReadiness[$name])' but both entry points reported '$($scanner.readiness)'."
        Assert-True ($scanner.projectPulseJson.valid -eq $initializer.projectPulseJson.valid) `
            "$name .project-pulse.json validity disagrees: scanner '$($scanner.projectPulseJson.valid)' vs initializer '$($initializer.projectPulseJson.valid)'."
        Assert-True ($scanner.projectStatusMd.valid -eq $initializer.projectStatusMd.valid) `
            "$name PROJECT_STATUS.md validity disagrees: scanner '$($scanner.projectStatusMd.valid)' vs initializer '$($initializer.projectStatusMd.valid)'."
        Assert-True ((Sorted-Join $scanner.projectPulseJson.missingRequiredFields) -eq (Sorted-Join $initializer.projectPulseJson.missingRequiredFields)) `
            "$name missing JSON fields disagree: scanner '$(Sorted-Join $scanner.projectPulseJson.missingRequiredFields)' vs initializer '$(Sorted-Join $initializer.projectPulseJson.missingRequiredFields)'."
    }

    # Explicit lock on the regression: the empty-field repo is partial (not
    # machine-only) from both entry points, and both flag the empty scalars.
    $emptyScanner = (@($data.repos | Where-Object { $_.name -eq "empty-fields" }) | Select-Object -First 1).metadata
    Assert-True ($emptyScanner.projectPulseJson.valid -eq $false) "empty-fields .project-pulse.json should be invalid (empty required scalars)."
    Assert-True ((@($emptyScanner.projectPulseJson.missingRequiredFields) -contains "type") -and (@($emptyScanner.projectPulseJson.missingRequiredFields) -contains "usable_state")) `
        "empty-fields should report empty type and usable_state as missing."

    Write-Host "Metadata readiness parity test passed."
    Write-Host "  Fixture root: $fixturesRoot"
    Write-Host "  Buckets verified across scanner + initializer: $($names -join ', ')"
}
finally {
    if (-not $KeepFixtures) {
        if (Test-Path -LiteralPath $work) {
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    }
}
