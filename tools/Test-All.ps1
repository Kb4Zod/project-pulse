<#
.SYNOPSIS
    Cumulative Project Pulse regression runner.

.DESCRIPTION
    Runs every Project Pulse test harness in one pass and prints a pass/fail
    summary. This is the growing suite: each completed hardening step (see the
    LINEAGE table below) adds its own harness here, and every run re-validates
    all previously completed work so a later fix can never silently regress an
    earlier one.

    Lineage (review defect -> guarding harness):
      D1  scanner/initializer readiness parity ... Test-MetadataReadinessParity
      D2  preview labels skipped drafts .......... Test-MetadataDashboardActions
      D3  invalid-repo create guidance ........... Test-MetadataDashboardActions
      D4  generated json/md completion agree ..... Test-MetadataInitializerCreateMissing
      D5  shared read-only git wrapper ........... (covered by all PS harnesses)
      D6  non-blocking refresh + scan status ..... Test-MetadataServerEndpoints
      D7  Project Pulse dogfoods its own metadata. Test-SelfMetadata
    Plus the original sprint harnesses (readiness buckets, preview, create,
    server endpoints, roster filters, end-to-end).

.PARAMETER SkipEndToEnd
    Skip the slow end-to-end and server harnesses (faster inner-loop runs).
#>
param(
    [switch]$SkipEndToEnd
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"

$script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$script:Tools = Join-Path $script:RepoRoot "tools"
$script:Site = Join-Path $script:RepoRoot "site"

$results = New-Object System.Collections.Generic.List[object]

function Invoke-Step {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Action
    )

    Write-Host ""
    Write-Host "=== $Name ===" -ForegroundColor Cyan
    $ok = $true
    try {
        & $Action
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
            $ok = $false
        }
    }
    catch {
        $ok = $false
        Write-Host $_.Exception.Message -ForegroundColor Red
    }
    $results.Add([ordered]@{ name = $Name; ok = $ok })
    if ($ok) { Write-Host "PASS: $Name" -ForegroundColor Green }
    else { Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function Invoke-Node {
    param([string]$RelativePath)
    & node (Join-Path $script:RepoRoot $RelativePath)
    if ($LASTEXITCODE -ne 0) { throw "node exited $LASTEXITCODE for $RelativePath" }
}

function Invoke-NodeCheck {
    param([string]$RelativePath)
    & node --check (Join-Path $script:RepoRoot $RelativePath)
    if ($LASTEXITCODE -ne 0) { throw "node --check failed for $RelativePath" }
}

function Invoke-Ps {
    param([string]$RelativePath)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:RepoRoot $RelativePath)
    if ($LASTEXITCODE -ne 0) { throw "$RelativePath exited $LASTEXITCODE" }
}

# --- Static syntax checks -------------------------------------------------
Invoke-Step "JS syntax (node --check)" {
    foreach ($f in @(
        "site\js\api.js", "site\js\main.js", "site\js\state.js", "site\js\format.js",
        "site\js\recommend.js", "site\js\views\detail.js", "site\js\views\roster.js",
        "site\js\views\triage.js"
    )) { Invoke-NodeCheck $f }
}

Invoke-Step "PowerShell parse (tokenizer)" {
    foreach ($f in @(
        "tools\ProjectPulse.Common.psm1", "tools\Update-ProjectPulse.ps1",
        "tools\Start-ProjectPulseServer.ps1", "tools\Initialize-ProjectPulseRepoMetadata.ps1"
    )) {
        $tokens = $null; $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot $f), [ref]$tokens, [ref]$errors)
        if ($errors -and $errors.Count) { throw "Parse errors in ${f}: $($errors[0].Message)" }
    }
}

# --- Frontend unit harnesses (D2, D3, roster filters) ---------------------
Invoke-Step "Dashboard actions (D2/D3)" { Invoke-Node "tools\Test-MetadataDashboardActions.mjs" }
Invoke-Step "Roster filters" { Invoke-Node "tools\Test-MetadataRosterFilters.mjs" }

# --- Scanner / initializer harnesses (D1, D4) -----------------------------
Invoke-Step "Readiness buckets" { Invoke-Ps "tools\Test-MetadataReadiness.ps1" }
Invoke-Step "Readiness parity (D1)" { Invoke-Ps "tools\Test-MetadataReadinessParity.ps1" }
Invoke-Step "Initializer preview" { Invoke-Ps "tools\Test-MetadataInitializerPreview.ps1" }
Invoke-Step "Initializer create-missing (D4)" { Invoke-Ps "tools\Test-MetadataInitializerCreateMissing.ps1" }

# --- Self-dogfood (D7) ----------------------------------------------------
Invoke-Step "Self metadata (D7)" { Invoke-Ps "tools\Test-SelfMetadata.ps1" }

# --- Server + end-to-end (D6) ---------------------------------------------
if (-not $SkipEndToEnd) {
    Invoke-Step "Server endpoints (D6)" { Invoke-Ps "tools\Test-MetadataServerEndpoints.ps1" }
    Invoke-Step "End-to-end release" { Invoke-Ps "tools\Test-MetadataEndToEnd.ps1" }
}
else {
    Write-Host "`n(Skipping server + end-to-end harnesses: -SkipEndToEnd)" -ForegroundColor Yellow
}

# --- Summary --------------------------------------------------------------
Write-Host ""
Write-Host "================ SUMMARY ================"
$failed = 0
foreach ($r in $results) {
    $tag = if ($r.ok) { "PASS" } else { "FAIL"; }
    if (-not $r.ok) { $failed++ }
    $color = if ($r.ok) { "Green" } else { "Red" }
    Write-Host ("  [{0}] {1}" -f $tag, $r.name) -ForegroundColor $color
}
Write-Host "========================================"
Write-Host ("{0} of {1} steps passed." -f ($results.Count - $failed), $results.Count)

if ($failed -gt 0) {
    Write-Host "$failed step(s) FAILED." -ForegroundColor Red
    exit 1
}
Write-Host "All steps passed." -ForegroundColor Green
exit 0
