<#
.SYNOPSIS
    Machine-local Project Pulse dashboard server.

.DESCRIPTION
    Serves the modular dashboard app from site/ on http://localhost:<Port>
    and exposes a small API:

      GET  /                      dashboard app (site/index.html)
      GET  /css/*, /js/*          static assets from site/ (read-only,
                                  contained to the site directory)
      GET  /api/health            liveness + whether scan data exists
      GET  /api/scan-status       whether a background scan is running
      GET  /api/data              latest scan output
      GET  /api/overrides         Project Pulse-owned override state
      POST /api/refresh           start the read-only scanner in the background
                                  (poll /api/scan-status, then GET /api/data)
      POST /api/overrides/{id}    patch one repo's overrides
      GET  /api/metadata-plan/{id}
                                  preview Project Pulse metadata scaffolding
      POST /api/metadata-init/{id}
                                  create only missing repo metadata files

    Safety model: normal scans are read-only. Dashboard overrides write only
    Project Pulse-owned state. Metadata init is the one explicit scanned-repo
    write path, resolved by repo id through Project Pulse state and limited to
    creating missing `.project-pulse.json` / `PROJECT_STATUS.md` files.
    The listener binds to localhost only.

.PARAMETER ConfigPath
    Path to project-pulse.config.json. Defaults to the workspace root copy.

.PARAMETER Port
    Local port to listen on. Defaults to 3999.
#>
param(
    [string]$ConfigPath = $(
        $localConfig = Join-Path $PSScriptRoot "..\project-pulse.config.local.json"
        if (Test-Path -LiteralPath $localConfig -PathType Leaf) {
            $localConfig
        }
        else {
            Join-Path $PSScriptRoot "..\project-pulse.config.json"
        }
    ),
    [int]$Port = 3999
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "ProjectPulse.Common.psm1") -Force

# Extensions the static handler will serve from site/. Anything else 404s,
# so the server can never be coaxed into reading arbitrary file types.
$script:MimeTypes = @{
    ".html" = "text/html; charset=utf-8"
    ".css"  = "text/css; charset=utf-8"
    ".js"   = "text/javascript; charset=utf-8"
    ".mjs"  = "text/javascript; charset=utf-8"
    ".json" = "application/json; charset=utf-8"
    ".svg"  = "image/svg+xml"
    ".png"  = "image/png"
    ".ico"  = "image/x-icon"
    ".woff2" = "font/woff2"
}

function Send-Bytes {
    <#
    .SYNOPSIS
        Write a raw response with status, content type, and no-store caching.
    .DESCRIPTION
        Everything this server returns is either live state or a tiny local
        asset, so Cache-Control: no-store keeps the browser from ever showing
        stale scan data after a refresh.
    #>
    param(
        [System.Net.HttpListenerResponse]$Response,
        [int]$StatusCode,
        [byte[]]$Bytes,
        [string]$ContentType
    )

    $Response.StatusCode = $StatusCode
    $Response.ContentType = $ContentType
    $Response.Headers.Add("Cache-Control", "no-store")
    $Response.ContentLength64 = $Bytes.Length
    $Response.OutputStream.Write($Bytes, 0, $Bytes.Length)
    $Response.OutputStream.Close()
}

function Send-Text {
    param(
        [System.Net.HttpListenerResponse]$Response,
        [int]$StatusCode,
        [string]$Body,
        [string]$ContentType = "text/plain; charset=utf-8"
    )

    Send-Bytes -Response $Response -StatusCode $StatusCode -Bytes ([System.Text.Encoding]::UTF8.GetBytes($Body)) -ContentType $ContentType
}

function Send-Json {
    param(
        [System.Net.HttpListenerResponse]$Response,
        [int]$StatusCode,
        [object]$Value
    )

    $json = $Value | ConvertTo-Json -Depth 18
    Send-Text -Response $Response -StatusCode $StatusCode -Body $json -ContentType "application/json; charset=utf-8"
}

function Send-StaticFile {
    <#
    .SYNOPSIS
        Serve one file from the site directory, refusing path escapes.
    .DESCRIPTION
        The resolved full path must stay inside site/ (checked with a
        trailing-separator prefix comparison, so "site-evil" siblings cannot
        slip past) and the extension must be on the MIME allowlist.
    #>
    param(
        [System.Net.HttpListenerResponse]$Response,
        [string]$RelativePath
    )

    $candidate = Join-Path $script:SiteRoot ($RelativePath -replace "/", "\")
    try {
        $full = [System.IO.Path]::GetFullPath($candidate)
    }
    catch {
        Send-Json -Response $Response -StatusCode 400 -Value ([ordered]@{ ok = $false; error = "Bad path" })
        return
    }

    $rootPrefix = $script:SiteRoot.TrimEnd("\") + "\"
    if (-not $full.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        Send-Json -Response $Response -StatusCode 403 -Value ([ordered]@{ ok = $false; error = "Forbidden" })
        return
    }

    $extension = [System.IO.Path]::GetExtension($full).ToLowerInvariant()
    if (-not $script:MimeTypes.ContainsKey($extension) -or -not (Test-Path -LiteralPath $full -PathType Leaf)) {
        Send-Json -Response $Response -StatusCode 404 -Value ([ordered]@{ ok = $false; error = "Not found" })
        return
    }

    $bytes = [System.IO.File]::ReadAllBytes($full)
    Send-Bytes -Response $Response -StatusCode 200 -Bytes $bytes -ContentType $script:MimeTypes[$extension]
}

function Get-RequestBody {
    param([System.Net.HttpListenerRequest]$Request)

    $reader = [System.IO.StreamReader]::new($Request.InputStream, $Request.ContentEncoding)
    try {
        return $reader.ReadToEnd()
    }
    finally {
        $reader.Close()
    }
}

function Test-SameOriginRequest {
    <#
    .SYNOPSIS
        Reject browser-triggered cross-origin writes to the localhost API.
    .DESCRIPTION
        Local command-line clients often omit Origin/Referer, so absent headers
        are allowed. Browser requests that include either header must match the
        dashboard's own localhost origin.
    #>
    param([System.Net.HttpListenerRequest]$Request)

    $expected = "http://localhost:$Port"
    $origin = $Request.Headers["Origin"]
    if (-not [string]::IsNullOrWhiteSpace($origin)) {
        return $origin.TrimEnd("/") -eq $expected
    }

    $referer = $Request.UrlReferrer
    if ($null -ne $referer) {
        return $referer.GetLeftPart([System.UriPartial]::Authority).TrimEnd("/") -eq $expected
    }

    return $true
}

function Get-Overrides {
    <#
    .SYNOPSIS
        Load override state, always returning a usable shape.
    #>
    $default = [pscustomobject]@{
        schema_version = 1
        repos = [pscustomobject]@{}
    }
    $overrides = Read-JsonFile -Path $script:OverridesPath -DefaultValue $default
    if ($null -eq (Get-Prop $overrides "repos")) {
        $overrides | Add-Member -NotePropertyName repos -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    return $overrides
}

function Set-RepoOverride {
    <#
    .SYNOPSIS
        Merge an allowed-field patch into one repo's override record.
    .DESCRIPTION
        Only whitelisted fields are accepted, completion_override is clamped
        server-side to 0..100 (the UI clamps too, but the API is the contract),
        and updated_at is stamped on every save.
    #>
    param(
        [string]$RepoId,
        [object]$Patch
    )

    $allowed = @("priority", "status", "completion_override", "next_steps", "blockers", "notes", "ignored")
    $overrides = Get-Overrides
    $existingProperty = $overrides.repos.PSObject.Properties[$RepoId]
    if ($null -eq $existingProperty) {
        $current = [pscustomobject]@{}
        $overrides.repos | Add-Member -NotePropertyName $RepoId -NotePropertyValue $current
    }
    else {
        $current = $existingProperty.Value
    }

    foreach ($property in $Patch.PSObject.Properties) {
        if ($allowed -notcontains $property.Name) {
            continue
        }
        $value = $property.Value
        if ($property.Name -eq "completion_override" -and $null -ne $value -and "$value" -ne "") {
            try { $value = [Math]::Min(100, [Math]::Max(0, [int]$value)) } catch { $value = $null }
        }
        if ($current.PSObject.Properties[$property.Name]) {
            $current.PSObject.Properties[$property.Name].Value = $value
        }
        else {
            $current | Add-Member -NotePropertyName $property.Name -NotePropertyValue $value
        }
    }

    if ($current.PSObject.Properties["updated_at"]) {
        $current.updated_at = (Get-Date).ToString("o")
    }
    else {
        $current | Add-Member -NotePropertyName updated_at -NotePropertyValue (Get-Date).ToString("o")
    }

    Write-JsonFile -Path $script:OverridesPath -Value $overrides -Depth 16
    return $current
}

function Get-RepoIndex {
    <#
    .SYNOPSIS
        Load repo identity state used to resolve API repo ids to known paths.
    #>
    $default = [pscustomobject]@{
        schema_version = 1
        repos = [pscustomobject]@{}
    }
    $repoIndex = Read-JsonFile -Path $script:RepoIndexPath -DefaultValue $default
    if ($null -eq (Get-Prop $repoIndex "repos")) {
        $repoIndex | Add-Member -NotePropertyName repos -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    return $repoIndex
}

function Test-PathUnderConfiguredRoot {
    <#
    .SYNOPSIS
        Confirm a resolved repo path still lives under one configured scan root.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd("\")
    foreach ($root in $script:ConfiguredRootFullPaths) {
        if ([string]::IsNullOrWhiteSpace($root)) { continue }
        $rootFull = [System.IO.Path]::GetFullPath($root).TrimEnd("\")
        $rootPrefix = $rootFull + "\"
        if ($full -eq $rootFull -or $full.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Resolve-MetadataRepo {
    <#
    .SYNOPSIS
        Resolve a repo id into a safe, configured, existing Git repo path.
    #>
    param([Parameter(Mandatory = $true)][string]$RepoId)

    if ($RepoId -notmatch "^repo_[A-Za-z0-9_:-]+$") {
        return [ordered]@{ ok = $false; status = 404; error = "Unknown repo id: $RepoId" }
    }

    $repoIndex = Get-RepoIndex
    $entryProperty = $repoIndex.repos.PSObject.Properties[$RepoId]
    if ($null -eq $entryProperty) {
        return [ordered]@{ ok = $false; status = 404; error = "Unknown repo id: $RepoId" }
    }

    $pathValue = [string](Get-Prop $entryProperty.Value "path")
    if ([string]::IsNullOrWhiteSpace($pathValue)) {
        return [ordered]@{ ok = $false; status = 404; error = "Repo path is missing for id: $RepoId" }
    }

    try {
        $full = [System.IO.Path]::GetFullPath($pathValue)
    }
    catch {
        return [ordered]@{ ok = $false; status = 400; error = "Repo path is invalid for id: $RepoId" }
    }

    if (-not (Test-PathUnderConfiguredRoot -Path $full)) {
        return [ordered]@{ ok = $false; status = 403; error = "Repo path is outside configured roots." }
    }

    if (-not (Test-Path -LiteralPath $full -PathType Container)) {
        return [ordered]@{ ok = $false; status = 404; error = "Repo path does not exist: $full" }
    }

    $gitPath = Join-Path $full ".git"
    if (-not (Test-Path -LiteralPath $gitPath)) {
        return [ordered]@{ ok = $false; status = 400; error = "Repo path is not a Git repo: $full" }
    }

    $topLevel = Invoke-GitReadOnly -RepoPath $full -Arguments @("rev-parse", "--show-toplevel")
    if ([string]::IsNullOrWhiteSpace($topLevel)) {
        return [ordered]@{ ok = $false; status = 400; error = "Repo path is not a Git repo: $full" }
    }
    $topLevelFull = [System.IO.Path]::GetFullPath($topLevel).TrimEnd("\")
    $fullTrimmed = [System.IO.Path]::GetFullPath($full).TrimEnd("\")
    if ($topLevelFull -ne $fullTrimmed) {
        return [ordered]@{ ok = $false; status = 400; error = "Repo path is not the Git repo root: $full" }
    }

    return [ordered]@{ ok = $true; path = $full }
}

# Invoke-GitReadOnly is shared from ProjectPulse.Common.psm1 (read-only git
# wrapper used here for server-side repo-root validation).

function Invoke-MetadataInitializer {
    <#
    .SYNOPSIS
        Run the metadata initializer and parse its JSON result.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][ValidateSet("Preview", "CreateMissing")][string]$Mode
    )

    if (-not (Test-Path -LiteralPath $script:MetadataInitializerPath -PathType Leaf)) {
        return [ordered]@{ ok = $false; status = 500; error = "Metadata initializer not found: $script:MetadataInitializerPath" }
    }

    $modeSwitch = if ($Mode -eq "Preview") { "-Preview" } else { "-CreateMissing" }
    $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $script:MetadataInitializerPath -RepoPath $RepoPath $modeSwitch 2>&1
    $text = ($output | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        return [ordered]@{ ok = $false; status = 500; error = $text }
    }

    try {
        $result = $text | ConvertFrom-Json
    }
    catch {
        return [ordered]@{ ok = $false; status = 500; error = "Metadata initializer returned invalid JSON: $($_.Exception.Message)" }
    }

    return [ordered]@{ ok = $true; result = $result }
}

function Get-ScanStatus {
    <#
    .SYNOPSIS
        Report background-scan state, harvesting a finished job exactly once.
    .DESCRIPTION
        Keeps the single-threaded request loop responsive: /api/refresh starts
        the scanner as a background job and returns immediately; this helper
        (polled via /api/scan-status) observes completion, captures any error,
        and clears the job so a later refresh can start cleanly.
    #>
    $running = $false
    if ($null -ne $script:ScanJob) {
        $jobState = $script:ScanJob.State
        if ($jobState -eq "Running" -or $jobState -eq "NotStarted") {
            $running = $true
        }
        else {
            $exit = $null
            $outText = ""
            try {
                $payload = Receive-Job -Job $script:ScanJob -ErrorAction SilentlyContinue
                $record = @($payload) | Where-Object { $null -ne $_ -and $_.PSObject.Properties["exit"] } | Select-Object -Last 1
                if ($null -ne $record) {
                    $exit = [int]$record.exit
                    $outText = [string]$record.output
                }
            }
            catch {
            }
            if ($jobState -eq "Failed" -or ($null -ne $exit -and $exit -ne 0)) {
                $script:ScanError = if (-not [string]::IsNullOrWhiteSpace($outText)) { $outText.Trim() } else { "Background scan failed." }
            }
            else {
                $script:ScanError = $null
            }
            Remove-Job -Job $script:ScanJob -Force -ErrorAction SilentlyContinue
            $script:ScanJob = $null
            $script:ScanFinishedAt = (Get-Date).ToString("o")
        }
    }

    return [ordered]@{
        ok = $true
        running = $running
        startedAt = $script:ScanStartedAt
        finishedAt = $script:ScanFinishedAt
        error = $script:ScanError
        generatedDataExists = (Test-Path -LiteralPath $script:DataPath -PathType Leaf)
    }
}

# ---------------------------------------------------------------------------
# Startup
# ---------------------------------------------------------------------------

$script:ConfigFullPath = [System.IO.Path]::GetFullPath($ConfigPath)
if (-not (Test-Path -LiteralPath $script:ConfigFullPath -PathType Leaf)) {
    throw "Config file not found: $script:ConfigFullPath"
}

$script:WorkspaceRoot = Split-Path -Parent $script:ConfigFullPath
$config = Get-Content -LiteralPath $script:ConfigFullPath -Raw | ConvertFrom-Json
$script:DataPath = Resolve-WorkspacePath -WorkspaceRoot $script:WorkspaceRoot -PathValue ([string](Get-Prop $config "outputJson" -Default "data\project-pulse.json"))
$script:OverridesPath = Resolve-WorkspacePath -WorkspaceRoot $script:WorkspaceRoot -PathValue ([string](Get-Prop $config "overridesJson" -Default "data\project-overrides.json"))
$script:RepoIndexPath = Resolve-WorkspacePath -WorkspaceRoot $script:WorkspaceRoot -PathValue ([string](Get-Prop $config "repoIndexJson" -Default "data\repo-index.json"))
$script:ScannerPath = Join-Path $PSScriptRoot "Update-ProjectPulse.ps1"
$script:MetadataInitializerPath = Join-Path $PSScriptRoot "Initialize-ProjectPulseRepoMetadata.ps1"
$script:SiteRoot = [System.IO.Path]::GetFullPath((Join-Path $script:WorkspaceRoot "site"))
$script:ConfiguredRootFullPaths = @(Get-Prop $config "roots" -Default @() | ForEach-Object {
    if (-not [string]::IsNullOrWhiteSpace([string]$_)) {
        [System.IO.Path]::GetFullPath([string]$_)
    }
})

if (-not (Test-Path -LiteralPath (Join-Path $script:SiteRoot "index.html") -PathType Leaf)) {
    throw "Dashboard app not found: $(Join-Path $script:SiteRoot 'index.html')"
}

# Background-scan state (see Get-ScanStatus / POST /api/refresh).
$script:ScanJob = $null
$script:ScanStartedAt = $null
$script:ScanFinishedAt = $null
$script:ScanError = $null

$listener = [System.Net.HttpListener]::new()
$prefix = "http://localhost:$Port/"
$listener.Prefixes.Add($prefix)
try {
    $listener.Start()
}
catch [System.Net.HttpListenerException] {
    # Port already bound: if it answers our health check it is another
    # Project Pulse instance and we can simply point the user at it.
    try {
        $health = Invoke-WebRequest -Uri ("http://localhost:{0}/api/health" -f $Port) -UseBasicParsing -TimeoutSec 2
        if ($health.StatusCode -eq 200) {
            Write-Host "Project Pulse local dashboard is already running at $prefix"
            return
        }
    }
    catch {
    }
    throw
}

Write-Host "Project Pulse local dashboard running at $prefix"
Write-Host "Press Ctrl+C to stop."

# ---------------------------------------------------------------------------
# Request loop (single-threaded: requests are tiny and single-user; the one
# slow call is /api/refresh, which intentionally blocks until the scan ends)
# ---------------------------------------------------------------------------

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        $request = $context.Request
        $response = $context.Response
        $path = $request.Url.AbsolutePath.TrimEnd("/")
        if ([string]::IsNullOrWhiteSpace($path)) { $path = "/" }

        try {
            if ($request.HttpMethod -eq "GET" -and ($path -eq "/" -or $path -eq "/index.html")) {
                Send-StaticFile -Response $response -RelativePath "index.html"
                continue
            }

            if ($request.HttpMethod -eq "GET" -and $path -notlike "/api/*") {
                Send-StaticFile -Response $response -RelativePath $path.TrimStart("/")
                continue
            }

            if ($request.HttpMethod -eq "GET" -and $path -eq "/api/health") {
                Send-Json -Response $response -StatusCode 200 -Value ([ordered]@{ ok = $true; generatedDataExists = (Test-Path -LiteralPath $script:DataPath -PathType Leaf) })
                continue
            }

            if ($request.HttpMethod -eq "GET" -and $path -eq "/api/scan-status") {
                Send-Json -Response $response -StatusCode 200 -Value (Get-ScanStatus)
                continue
            }

            if ($request.HttpMethod -eq "GET" -and $path -eq "/api/data") {
                $data = Read-JsonFile -Path $script:DataPath -DefaultValue ([pscustomobject]@{ schema_version = 2; generatedAt = $null; repoCount = 0; repos = @() })
                Send-Json -Response $response -StatusCode 200 -Value $data
                continue
            }

            if ($request.HttpMethod -eq "GET" -and $path -eq "/api/overrides") {
                Send-Json -Response $response -StatusCode 200 -Value (Get-Overrides)
                continue
            }

            if ($request.HttpMethod -eq "GET" -and $path -match "^/api/metadata-plan/([^/]+)$") {
                if (-not (Test-SameOriginRequest -Request $request)) {
                    Send-Json -Response $response -StatusCode 403 -Value ([ordered]@{ ok = $false; error = "Forbidden" })
                    continue
                }

                $repoId = [System.Uri]::UnescapeDataString($Matches[1])
                $resolved = Resolve-MetadataRepo -RepoId $repoId
                if (-not $resolved.ok) {
                    Send-Json -Response $response -StatusCode $resolved.status -Value ([ordered]@{ ok = $false; error = $resolved.error })
                    continue
                }

                $plan = Invoke-MetadataInitializer -RepoPath $resolved.path -Mode "Preview"
                if (-not $plan.ok) {
                    Send-Json -Response $response -StatusCode $plan.status -Value ([ordered]@{ ok = $false; error = $plan.error })
                    continue
                }

                Send-Json -Response $response -StatusCode 200 -Value ([ordered]@{ ok = $true; repoId = $repoId; plan = $plan.result })
                continue
            }

            if ($request.HttpMethod -eq "POST" -and $path -eq "/api/refresh") {
                if (-not (Test-SameOriginRequest -Request $request)) {
                    Send-Json -Response $response -StatusCode 403 -Value ([ordered]@{ ok = $false; error = "Forbidden" })
                    continue
                }

                if (-not (Test-Path -LiteralPath $script:ScannerPath -PathType Leaf)) {
                    Send-Json -Response $response -StatusCode 500 -Value ([ordered]@{ ok = $false; error = "Scanner not found: $script:ScannerPath" })
                    continue
                }

                # The scan is the one slow operation. Running it in a background
                # job keeps this single-threaded loop responsive (static assets,
                # /api/data, /api/scan-status all keep answering during a scan).
                # The client starts a scan here, then polls /api/scan-status.
                $status = Get-ScanStatus
                if ($status.running) {
                    Send-Json -Response $response -StatusCode 200 -Value ([ordered]@{ ok = $true; started = $false; running = $true; message = "A scan is already in progress." })
                    continue
                }

                $script:ScanError = $null
                $script:ScanStartedAt = (Get-Date).ToString("o")
                $script:ScanFinishedAt = $null
                $script:ScanJob = Start-Job -ScriptBlock {
                    param($ScannerPath, $ConfigPath)
                    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $ScannerPath -ConfigPath $ConfigPath 2>&1 | Out-String
                    [pscustomobject]@{ exit = $LASTEXITCODE; output = $out }
                } -ArgumentList $script:ScannerPath, $script:ConfigFullPath

                Send-Json -Response $response -StatusCode 200 -Value ([ordered]@{ ok = $true; started = $true; running = $true })
                continue
            }

            if ($request.HttpMethod -eq "POST" -and $path -match "^/api/metadata-init/([^/]+)$") {
                if (-not (Test-SameOriginRequest -Request $request)) {
                    Send-Json -Response $response -StatusCode 403 -Value ([ordered]@{ ok = $false; error = "Forbidden" })
                    continue
                }

                $repoId = [System.Uri]::UnescapeDataString($Matches[1])
                $resolved = Resolve-MetadataRepo -RepoId $repoId
                if (-not $resolved.ok) {
                    Send-Json -Response $response -StatusCode $resolved.status -Value ([ordered]@{ ok = $false; error = $resolved.error })
                    continue
                }

                $init = Invoke-MetadataInitializer -RepoPath $resolved.path -Mode "CreateMissing"
                if (-not $init.ok) {
                    Send-Json -Response $response -StatusCode $init.status -Value ([ordered]@{ ok = $false; error = $init.error })
                    continue
                }

                Send-Json -Response $response -StatusCode 200 -Value ([ordered]@{ ok = $true; repoId = $repoId; result = $init.result })
                continue
            }

            if (($request.HttpMethod -eq "POST" -or $request.HttpMethod -eq "PUT") -and $path -match "^/api/overrides/([^/]+)$") {
                if (-not (Test-SameOriginRequest -Request $request)) {
                    Send-Json -Response $response -StatusCode 403 -Value ([ordered]@{ ok = $false; error = "Forbidden" })
                    continue
                }

                $repoId = [System.Uri]::UnescapeDataString($Matches[1])
                $body = Get-RequestBody -Request $request
                $patch = $null
                if ([string]::IsNullOrWhiteSpace($body)) {
                    $patch = [pscustomobject]@{}
                }
                else {
                    try {
                        $patch = $body | ConvertFrom-Json
                    }
                    catch {
                        Send-Json -Response $response -StatusCode 400 -Value ([ordered]@{ ok = $false; error = "Request body is not valid JSON." })
                        continue
                    }
                }
                $updated = Set-RepoOverride -RepoId $repoId -Patch $patch
                Send-Json -Response $response -StatusCode 200 -Value ([ordered]@{ ok = $true; repoId = $repoId; override = $updated })
                continue
            }

            Send-Json -Response $response -StatusCode 404 -Value ([ordered]@{ ok = $false; error = "Not found" })
        }
        catch {
            try {
                Send-Json -Response $response -StatusCode 500 -Value ([ordered]@{ ok = $false; error = $_.Exception.Message })
            }
            catch {
                # Response stream already closed; nothing useful left to do.
            }
        }
    }
}
finally {
    if ($null -ne $script:ScanJob) {
        Remove-Job -Job $script:ScanJob -Force -ErrorAction SilentlyContinue
    }
    if ($listener.IsListening) {
        $listener.Stop()
    }
    $listener.Close()
}
