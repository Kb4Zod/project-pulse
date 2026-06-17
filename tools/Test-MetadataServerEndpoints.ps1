<#
.SYNOPSIS
    Repeatable tests for Project Pulse metadata scaffold server endpoints.

.DESCRIPTION
    Builds a temporary Project Pulse workspace and fixture repos, starts the
    localhost server on a test port, and verifies metadata preview/create
    endpoints resolve repos by repo id, reject unsafe paths, enforce same-origin
    writes, and never accept arbitrary browser-provided paths.
#>
param(
    [string]$WorkRoot = (Join-Path ([System.IO.Path]::GetTempPath()) "project-pulse-metadata-server-tests"),
    [int]$Port = 43999,
    [switch]$KeepFixtures
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$script:ServerPath = Join-Path $script:RepoRoot "tools\Start-ProjectPulseServer.ps1"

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
        [switch]$NoGit
    )

    $path = Join-Path $Root $Name
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    if (-not $NoGit) {
        & git init $path | Out-Null
        Assert-True ($LASTEXITCODE -eq 0) "git init failed for fixture repo: $Name"
    }
    Set-Content -LiteralPath (Join-Path $path "README.md") -Encoding utf8 -Value @"
# $Name

Server endpoint fixture for Project Pulse metadata scaffolding.
"@
    return [System.IO.Path]::GetFullPath($path)
}

function Write-ProjectPulseJson {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $metadata = [ordered]@{
        schema_version = 1
        type = "cli/tool"
        usable_state = "This repo is done when server endpoint tests preserve metadata."
        status = "active"
        priority = "watch"
        done_criteria = @([ordered]@{ id = "server"; label = "Server endpoints work"; status = "done" })
        next_steps = @("Keep endpoint fixtures stable.")
        blockers = @()
    }
    [System.IO.File]::WriteAllText((Join-Path $RepoPath ".project-pulse.json"), ($metadata | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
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

This repo is done when server endpoint tests preserve metadata.

## Done Criteria

- [x] Server endpoints work.

## Current Status

Fixture is complete.

## Next Steps

- Keep endpoint fixtures stable.

## Blockers

- None currently.
"@
    [System.IO.File]::WriteAllText((Join-Path $RepoPath "PROJECT_STATUS.md"), $text, [System.Text.UTF8Encoding]::new($false))
}

function Invoke-JsonRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [string]$Method = "GET",
        [hashtable]$Headers = @{},
        [int]$ExpectedStatus = 200
    )

    try {
        $response = Invoke-WebRequest -Uri $Uri -Method $Method -Headers $Headers -UseBasicParsing -ErrorAction Stop
        Assert-True ($response.StatusCode -eq $ExpectedStatus) "Expected HTTP $ExpectedStatus from $Uri but got $($response.StatusCode)."
        return $response.Content | ConvertFrom-Json
    }
    catch {
        if ($null -eq $_.Exception.Response) {
            throw
        }
        $status = [int]$_.Exception.Response.StatusCode
        Assert-True ($status -eq $ExpectedStatus) "Expected HTTP $ExpectedStatus from $Uri but got $status."
        $body = [string]$_.ErrorDetails.Message
        if ([string]::IsNullOrWhiteSpace($body)) {
            $stream = $null
            if ($_.Exception.Response.PSObject.Methods["GetResponseStream"]) {
                $stream = $_.Exception.Response.GetResponseStream()
            }
            else {
                $stream = $_.Exception.Response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            }
            $reader = [System.IO.StreamReader]::new($stream)
            try {
                $body = $reader.ReadToEnd()
            }
            finally {
                $reader.Close()
            }
        }
        if ([string]::IsNullOrWhiteSpace($body)) {
            return [pscustomobject]@{ ok = $false; error = "HTTP $status" }
        }
        try {
            return ($body | ConvertFrom-Json)
        }
        catch {
            return [pscustomobject]@{ ok = $false; error = $body }
        }
    }
}

function Wait-ForServer {
    param([Parameter(Mandatory = $true)][string]$BaseUrl)

    for ($i = 0; $i -lt 40; $i++) {
        try {
            $health = Invoke-WebRequest -Uri "$BaseUrl/api/health" -UseBasicParsing -TimeoutSec 1 -ErrorAction Stop
            if ($health.StatusCode -eq 200) {
                return
            }
        }
        catch {
            Start-Sleep -Milliseconds 250
        }
    }
    throw "Server did not become healthy at $BaseUrl"
}

function Wait-ForScan {
    param([Parameter(Mandatory = $true)][string]$BaseUrl)

    for ($i = 0; $i -lt 160; $i++) {
        $status = Invoke-JsonRequest -Uri "$BaseUrl/api/scan-status"
        Assert-True ($status.ok -eq $true) "scan-status should return ok=true."
        if ($status.error) {
            throw "Background scan reported an error: $($status.error)"
        }
        if ($status.running -eq $false) {
            return $status
        }
        Start-Sleep -Milliseconds 250
    }
    throw "Background scan did not finish in time at $BaseUrl"
}

$work = Reset-Directory -Path $WorkRoot
$server = $null
try {
    $workspace = Join-Path $work "workspace"
    $fixturesRoot = Join-Path $work "repos"
    $outsideRoot = Join-Path $work "outside"
    New-Item -ItemType Directory -Force -Path $workspace, $fixturesRoot, $outsideRoot | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $workspace "site") | Out-Null
    Set-Content -LiteralPath (Join-Path $workspace "site\index.html") -Encoding utf8 -Value "<!doctype html><title>Project Pulse Test</title>"

    $missing = New-FixtureRepo -Root $fixturesRoot -Name "missing"
    $csrf = New-FixtureRepo -Root $fixturesRoot -Name "csrf"
    $complete = New-FixtureRepo -Root $fixturesRoot -Name "complete"
    $nonGit = New-FixtureRepo -Root $fixturesRoot -Name "not-git" -NoGit
    $outside = New-FixtureRepo -Root $outsideRoot -Name "outside"
    $missingPath = Join-Path $fixturesRoot "deleted-repo"
    Write-ProjectPulseJson -RepoPath $complete
    Write-ProjectStatus -RepoPath $complete

    $config = [ordered]@{
        roots = @($fixturesRoot)
        outputJson = "data\project-pulse.json"
        outputHtml = "site\project-pulse.html"
        repoIndexJson = "data\repo-index.json"
        overridesJson = "data\project-overrides.json"
        historyDirectory = "data\history"
        historyRetentionDays = 7
        excludeDirectoryNames = @(".git", "node_modules")
    }
    $configPath = Join-Path $workspace "project-pulse.config.json"
    New-Item -ItemType Directory -Force -Path (Join-Path $workspace "data") | Out-Null
    [System.IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))

    $repoIndex = [ordered]@{
        schema_version = 1
        repos = [ordered]@{
            repo_missing = [ordered]@{ name = "missing"; path = $missing; remote = $null; branch = "main"; first_seen = "2026-06-16T00:00:00-07:00"; last_seen = "2026-06-16T00:00:00-07:00" }
            repo_csrf = [ordered]@{ name = "csrf"; path = $csrf; remote = $null; branch = "main"; first_seen = "2026-06-16T00:00:00-07:00"; last_seen = "2026-06-16T00:00:00-07:00" }
            repo_complete = [ordered]@{ name = "complete"; path = $complete; remote = $null; branch = "main"; first_seen = "2026-06-16T00:00:00-07:00"; last_seen = "2026-06-16T00:00:00-07:00" }
            repo_nongit = [ordered]@{ name = "not-git"; path = $nonGit; remote = $null; branch = "main"; first_seen = "2026-06-16T00:00:00-07:00"; last_seen = "2026-06-16T00:00:00-07:00" }
            repo_outside = [ordered]@{ name = "outside"; path = $outside; remote = $null; branch = "main"; first_seen = "2026-06-16T00:00:00-07:00"; last_seen = "2026-06-16T00:00:00-07:00" }
            repo_missing_path = [ordered]@{ name = "deleted-repo"; path = $missingPath; remote = $null; branch = "main"; first_seen = "2026-06-16T00:00:00-07:00"; last_seen = "2026-06-16T00:00:00-07:00" }
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $workspace "data\repo-index.json"), ($repoIndex | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))

    $server = Start-Process -FilePath powershell -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $script:ServerPath, "-ConfigPath", $configPath, "-Port", "$Port") -WindowStyle Hidden -PassThru
    $baseUrl = "http://localhost:$Port"
    Wait-ForServer -BaseUrl $baseUrl

    $plan = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-plan/repo_missing"
    Assert-True ($plan.ok -eq $true) "metadata-plan should return ok=true."
    Assert-True ($plan.repoId -eq "repo_missing") "metadata-plan should echo repo id."
    Assert-True ($plan.plan.mode -eq "preview") "metadata-plan should use preview mode."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $missing ".project-pulse.json") -PathType Leaf)) "metadata-plan should not create .project-pulse.json."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $missing "PROJECT_STATUS.md") -PathType Leaf)) "metadata-plan should not create PROJECT_STATUS.md."

    $init = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-init/repo_missing" -Method "POST"
    Assert-True ($init.ok -eq $true) "metadata-init should return ok=true."
    Assert-True ($init.result.mode -eq "create-missing") "metadata-init should use create-missing mode."
    Assert-True (@($init.result.created).Count -eq 2) "metadata-init should create two files for missing repo."
    Assert-True (Test-Path -LiteralPath (Join-Path $missing ".project-pulse.json") -PathType Leaf) "metadata-init should create .project-pulse.json."
    Assert-True (Test-Path -LiteralPath (Join-Path $missing "PROJECT_STATUS.md") -PathType Leaf) "metadata-init should create PROJECT_STATUS.md."

    $csrfResult = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-init/repo_csrf" -Method "POST" -Headers @{ Origin = "http://evil.test" } -ExpectedStatus 403
    Assert-True ($csrfResult.ok -eq $false) "bad-origin create should return ok=false."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $csrf ".project-pulse.json") -PathType Leaf)) "bad-origin create should not write .project-pulse.json."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $csrf "PROJECT_STATUS.md") -PathType Leaf)) "bad-origin create should not write PROJECT_STATUS.md."

    $badPreviewOrigin = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-plan/repo_csrf" -Headers @{ Origin = "http://evil.test" } -ExpectedStatus 403
    Assert-True ($badPreviewOrigin.ok -eq $false) "bad-origin preview should return ok=false."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $csrf ".project-pulse.json") -PathType Leaf)) "bad-origin preview should not write .project-pulse.json."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $csrf "PROJECT_STATUS.md") -PathType Leaf)) "bad-origin preview should not write PROJECT_STATUS.md."

    $unknown = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-plan/repo_unknown" -ExpectedStatus 404
    Assert-True ($unknown.ok -eq $false) "unknown repo should return ok=false."

    $missingPathResult = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-plan/repo_missing_path" -ExpectedStatus 404
    Assert-True ($missingPathResult.ok -eq $false) "missing indexed path should return ok=false."

    $outsideResult = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-plan/repo_outside" -ExpectedStatus 403
    Assert-True ($outsideResult.ok -eq $false) "outside repo should return ok=false."

    $nonGitResult = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-plan/repo_nongit" -ExpectedStatus 400
    Assert-True ($nonGitResult.ok -eq $false) "non-Git repo should return ok=false."

    $health = Invoke-JsonRequest -Uri "$baseUrl/api/health"
    Assert-True ($health.ok -eq $true) "health endpoint should still work."
    $data = Invoke-JsonRequest -Uri "$baseUrl/api/data"
    Assert-True ($null -ne $data.repos) "data endpoint should still return a data shape."
    $overrides = Invoke-JsonRequest -Uri "$baseUrl/api/overrides"
    Assert-True ($null -ne $overrides.repos) "overrides endpoint should still return overrides shape."
    # D6: refresh starts a background scan and returns immediately; the server
    # stays responsive (scan-status answers) while the scan runs.
    $idleBefore = Invoke-JsonRequest -Uri "$baseUrl/api/scan-status"
    Assert-True ($idleBefore.running -eq $false) "scan-status should report idle before any refresh."
    $refresh = Invoke-JsonRequest -Uri "$baseUrl/api/refresh" -Method "POST"
    Assert-True ($refresh.ok -eq $true) "refresh endpoint should accept the scan request."
    Assert-True ($refresh.started -eq $true -or $refresh.running -eq $true) "refresh should start (or report) a background scan."
    $scanStatus = Wait-ForScan -BaseUrl $baseUrl
    Assert-True ($scanStatus.running -eq $false) "scan-status should report not-running after the scan completes."
    $refreshedData = Invoke-JsonRequest -Uri "$baseUrl/api/data"
    Assert-True ($refreshedData.repoCount -ge 1) "data after refresh should include scanned repos."

    Write-Host "Metadata server endpoint test passed."
    Write-Host "  Base URL: $baseUrl"
    Write-Host "  Cases: plan, init, csrf, bad-preview-origin, unknown, missing-path, outside-root, non-git, existing endpoints, refresh+scan-status"
}
finally {
    if ($null -ne $server -and -not $server.HasExited) {
        Stop-Process -Id $server.Id -Force
        $server.WaitForExit(5000) | Out-Null
    }
    if (-not $KeepFixtures) {
        if (Test-Path -LiteralPath $work) {
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    }
}
