<#
.SYNOPSIS
    End-to-end release validation for Project Pulse metadata scaffolding.

.DESCRIPTION
    Builds a temporary Project Pulse workspace and fixture repos, runs the real
    scanner, starts the local server, previews metadata scaffolding through the
    repo-id endpoint, creates only missing metadata files, refreshes the scan,
    and verifies the repo moves to complete metadata readiness.

    The test also verifies normal scans are read-only, existing metadata files
    are not overwritten, and wrong-origin metadata writes are rejected.
#>
param(
    [string]$WorkRoot = (Join-Path ([System.IO.Path]::GetTempPath()) "project-pulse-metadata-e2e-tests"),
    [int]$Port = 44008,
    [switch]$KeepFixtures
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$script:ScannerPath = Join-Path $script:RepoRoot "tools\Update-ProjectPulse.ps1"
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
        [Parameter(Mandatory = $true)][string]$Name
    )

    $path = Join-Path $Root $Name
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    & git init $path | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "git init failed for fixture repo: $Name"
    Set-Content -LiteralPath (Join-Path $path "README.md") -Encoding utf8 -Value @"
# $Name

End-to-end fixture for Project Pulse metadata scaffolding.
"@
    return [System.IO.Path]::GetFullPath($path)
}

function Write-ProjectPulseJson {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $metadata = [ordered]@{
        schema_version = 1
        type = "cli/tool"
        usable_state = "This repo is done when end-to-end metadata validation preserves existing files."
        status = "active"
        priority = "watch"
        done_criteria = @([ordered]@{ id = "e2e"; label = "End-to-end validation works"; status = "done" })
        next_steps = @("Keep end-to-end validation green.")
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

This repo is done when end-to-end metadata validation preserves existing files.

## Done Criteria

- [x] End-to-end validation works.

## Current Status

Fixture is complete.

## Next Steps

- Keep end-to-end validation green.

## Blockers

- None currently.
"@
    [System.IO.File]::WriteAllText((Join-Path $RepoPath "PROJECT_STATUS.md"), $text, [System.Text.UTF8Encoding]::new($false))
}

function Get-GitStatusText {
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $oldLocks = $env:GIT_OPTIONAL_LOCKS
    try {
        $env:GIT_OPTIONAL_LOCKS = "0"
        $output = & git -c safe.directory=* -C $RepoPath status --short 2>$null
        Assert-True ($LASTEXITCODE -eq 0) "git status failed for $RepoPath"
        return (($output | Out-String).Trim())
    }
    finally {
        if ($null -eq $oldLocks) {
            Remove-Item Env:\GIT_OPTIONAL_LOCKS -ErrorAction SilentlyContinue
        }
        else {
            $env:GIT_OPTIONAL_LOCKS = $oldLocks
        }
    }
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
    New-Item -ItemType Directory -Force -Path $workspace, $fixturesRoot | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $workspace "data") | Out-Null
    Copy-Item -LiteralPath (Join-Path $script:RepoRoot "site") -Destination (Join-Path $workspace "site") -Recurse -Force

    $missing = New-FixtureRepo -Root $fixturesRoot -Name "missing"
    $complete = New-FixtureRepo -Root $fixturesRoot -Name "complete"
    Write-ProjectPulseJson -RepoPath $complete
    Write-ProjectStatus -RepoPath $complete

    $missingStatusBeforeScan = Get-GitStatusText -RepoPath $missing
    $completeJsonBefore = Get-Content -LiteralPath (Join-Path $complete ".project-pulse.json") -Raw
    $completeStatusBefore = Get-Content -LiteralPath (Join-Path $complete "PROJECT_STATUS.md") -Raw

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
    [System.IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))

    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:ScannerPath -ConfigPath $configPath | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "Initial scanner run failed."
    Assert-True ((Get-GitStatusText -RepoPath $missing) -eq $missingStatusBeforeScan) "Normal scan should not modify missing fixture repo."
    Assert-True ((Get-Content -LiteralPath (Join-Path $complete ".project-pulse.json") -Raw) -eq $completeJsonBefore) "Normal scan should not modify existing .project-pulse.json."
    Assert-True ((Get-Content -LiteralPath (Join-Path $complete "PROJECT_STATUS.md") -Raw) -eq $completeStatusBefore) "Normal scan should not modify existing PROJECT_STATUS.md."

    $scan = Get-Content -LiteralPath (Join-Path $workspace "data\project-pulse.json") -Raw | ConvertFrom-Json
    $missingRepo = @($scan.repos | Where-Object { $_.name -eq "missing" })[0]
    $completeRepo = @($scan.repos | Where-Object { $_.name -eq "complete" })[0]
    Assert-True ($null -ne $missingRepo) "Missing fixture should appear in scan output."
    Assert-True ($null -ne $completeRepo) "Complete fixture should appear in scan output."
    Assert-True ($missingRepo.metadata.readiness -eq "missing") "Initial missing fixture readiness should be missing."
    Assert-True ($completeRepo.metadata.readiness -eq "complete") "Complete fixture readiness should be complete."

    $server = Start-Process -FilePath powershell -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $script:ServerPath, "-ConfigPath", $configPath, "-Port", "$Port") -WindowStyle Hidden -PassThru
    $baseUrl = "http://localhost:$Port"
    Wait-ForServer -BaseUrl $baseUrl

    $dataBefore = Invoke-JsonRequest -Uri "$baseUrl/api/data"
    Assert-True (@($dataBefore.repos).Count -ge 2) "Server data endpoint should expose scanned repos."

    $plan = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-plan/$($missingRepo.repoId)"
    Assert-True ($plan.ok -eq $true) "Metadata preview should succeed through the server."
    Assert-True ($plan.plan.mode -eq "preview") "Metadata preview should return preview mode."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $missing ".project-pulse.json") -PathType Leaf)) "Preview should not create .project-pulse.json."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $missing "PROJECT_STATUS.md") -PathType Leaf)) "Preview should not create PROJECT_STATUS.md."

    $csrf = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-init/$($missingRepo.repoId)" -Method "POST" -Headers @{ Origin = "http://evil.test" } -ExpectedStatus 403
    Assert-True ($csrf.ok -eq $false) "Wrong-origin create should be rejected."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $missing ".project-pulse.json") -PathType Leaf)) "Rejected create should not write .project-pulse.json."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $missing "PROJECT_STATUS.md") -PathType Leaf)) "Rejected create should not write PROJECT_STATUS.md."

    $init = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-init/$($missingRepo.repoId)" -Method "POST"
    Assert-True ($init.ok -eq $true) "Metadata create should succeed through the server."
    Assert-True (@($init.result.created).Count -eq 2) "Missing fixture should create both metadata files."
    Assert-True ($init.result.metadataAfter.readiness -eq "complete") "Create result should report complete readiness after scaffolding."
    Assert-True (Test-Path -LiteralPath (Join-Path $missing ".project-pulse.json") -PathType Leaf) "Create should write .project-pulse.json."
    Assert-True (Test-Path -LiteralPath (Join-Path $missing "PROJECT_STATUS.md") -PathType Leaf) "Create should write PROJECT_STATUS.md."

    $completeInit = Invoke-JsonRequest -Uri "$baseUrl/api/metadata-init/$($completeRepo.repoId)" -Method "POST"
    Assert-True ($completeInit.ok -eq $true) "Create on complete fixture should succeed as a no-op."
    Assert-True (@($completeInit.result.created).Count -eq 0) "Complete fixture should not create additional files."
    Assert-True ((Get-Content -LiteralPath (Join-Path $complete ".project-pulse.json") -Raw) -eq $completeJsonBefore) "Create-missing should preserve existing .project-pulse.json byte-for-byte."
    Assert-True ((Get-Content -LiteralPath (Join-Path $complete "PROJECT_STATUS.md") -Raw) -eq $completeStatusBefore) "Create-missing should preserve existing PROJECT_STATUS.md byte-for-byte."

    # D6: refresh is non-blocking — start the scan, poll status, then read data.
    $refresh = Invoke-JsonRequest -Uri "$baseUrl/api/refresh" -Method "POST"
    Assert-True ($refresh.ok -eq $true) "Refresh after create should be accepted."
    Assert-True ($refresh.started -eq $true -or $refresh.running -eq $true) "Refresh should start (or report) a background scan."
    $scanStatus = Wait-ForScan -BaseUrl $baseUrl
    Assert-True ($scanStatus.running -eq $false) "scan-status should report idle after the post-create rescan."
    $refreshedData = Invoke-JsonRequest -Uri "$baseUrl/api/data"
    $missingAfter = @($refreshedData.repos | Where-Object { $_.repoId -eq $missingRepo.repoId })[0]
    Assert-True ($missingAfter.metadata.readiness -eq "complete") "After create and rescan, missing fixture should become complete."

    Write-Host "Metadata end-to-end release validation passed."
    Write-Host "  Base URL: $baseUrl"
    Write-Host "  Cases: initial scan read-only, server data, preview no-write, csrf rejection, create missing, preserve existing, non-blocking rescan readiness"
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
