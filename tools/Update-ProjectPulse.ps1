<#
.SYNOPSIS
    Read-only repo scanner that generates Project Pulse dashboard data.

.DESCRIPTION
    Walks the configured roots for Git repos, reads metadata with read-only
    Git commands and file reads, scores completion, computes a triage
    recommendation per repo, and writes JSON output inside the Project Pulse
    workspace only.

    Safety model: scanned repos are never modified. No pull/fetch/checkout/
    add/commit, no writes outside this workspace, and GIT_OPTIONAL_LOCKS=0 so
    even optional index locks are avoided.

    Pipeline per repo:
      1. Git facts        - branch, remote, last 25 commits, dirty status
      2. File inventory   - one pruned walk collecting planning + text files
      3. Declared status  - .project-pulse.json or PROJECT_STATUS.md/STATUS.md
      4. Signals          - planning bullets, TODO markers, package metadata
      5. Scoring          - completion (declared > done-criteria > estimated)
      6. Recommendation   - work next / blocked / clarify / watch / archive
      7. Identity + trend - stable repo id, deltas vs. prior snapshots

.PARAMETER ConfigPath
    Path to project-pulse.config.json. Defaults to the workspace root copy.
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
    )
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "ProjectPulse.Common.psm1") -Force

# ---------------------------------------------------------------------------
# Git access (read-only)
# ---------------------------------------------------------------------------
# Invoke-GitReadOnly is shared from ProjectPulse.Common.psm1 so the scanner,
# server, and metadata initializer use one read-only git wrapper (with
# safe.directory handling). See that module for the implementation.

function Get-GitLogSummary {
    <#
    .SYNOPSIS
        Latest-commit facts and recent-activity counts from one git call.
    .DESCRIPTION
        A single `git log -25` provides the latest commit (hash/date/subject)
        plus 7/30/90-day commit counts. Spawning git on Windows costs tens of
        milliseconds per call, so collapsing what used to be four log calls
        into one is the main per-repo speedup.
    #>
    param([Parameter(Mandatory = $true)][string]$RepoPath)

    $summary = [ordered]@{
        lastCommitIso = $null
        lastCommitHash = $null
        lastCommitSubject = $null
        commits7 = 0
        commits30 = 0
        commits90 = 0
        recentCommits = @()
    }

    $log = Invoke-GitReadOnly -RepoPath $RepoPath -Arguments @("log", "-25", "--format=%H%x1f%cI%x1f%s")
    if ([string]::IsNullOrWhiteSpace($log)) {
        return $summary
    }

    $now = Get-Date
    $recent = New-Object System.Collections.Generic.List[object]
    foreach ($line in ($log -split "`r?`n")) {
        $parts = $line -split ([char]0x1f), 3
        if ($parts.Count -lt 3) { continue }
        $date = ConvertFrom-IsoDate -Value $parts[1]
        if ($null -eq $date) { continue }

        if ($null -eq $summary.lastCommitIso) {
            $summary.lastCommitIso = $parts[1]
            $summary.lastCommitHash = $parts[0]
            $summary.lastCommitSubject = $parts[2]
        }

        $days = ($now - $date).TotalDays
        if ($days -le 7) { $summary.commits7++ }
        if ($days -le 30) { $summary.commits30++ }
        if ($days -le 90) { $summary.commits90++ }
        if ($recent.Count -lt 5) {
            $recent.Add([ordered]@{
                hash = $parts[0].Substring(0, [Math]::Min(10, $parts[0].Length))
                date = $parts[1]
                subject = $parts[2]
            })
        }
    }
    $summary.recentCommits = $recent.ToArray()
    return $summary
}

function Get-DirtySummary {
    <#
    .SYNOPSIS
        Summarize `git status --porcelain` output into counts and a sample.
    #>
    param([string]$StatusText)

    $summary = [ordered]@{
        state = "clean"
        modified = 0
        added = 0
        deleted = 0
        untracked = 0
        renamed = 0
        sample = @()
        total = 0
    }

    if ($null -eq $StatusText) {
        # Git itself failed (not a repo head, permissions): unknown, not clean.
        $summary.state = "unknown"
        return $summary
    }

    if ([string]::IsNullOrWhiteSpace($StatusText)) {
        return $summary
    }

    $samples = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($StatusText -split "`r?`n")) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $summary.total++
        $code = $line.Substring(0, [Math]::Min(2, $line.Length))
        $path = if ($line.Length -gt 3) { $line.Substring(3) } else { $line }
        if ($samples.Count -lt 10) { $samples.Add($path) }
        if ($code -eq "??") { $summary.untracked++; continue }
        if ($code -match "A") { $summary.added++ }
        if ($code -match "M") { $summary.modified++ }
        if ($code -match "D") { $summary.deleted++ }
        if ($code -match "R") { $summary.renamed++ }
    }
    $summary.state = "dirty"
    $summary.sample = $samples.ToArray()
    return $summary
}

# ---------------------------------------------------------------------------
# Filesystem discovery
# ---------------------------------------------------------------------------

function Find-GitRepos {
    <#
    .SYNOPSIS
        Find Git repo roots under the configured roots.
    .DESCRIPTION
        Iterative walk that stops descending at the first .git found (nested
        repos under a repo root are not scanned separately), prunes excluded
        directory names, and skips reparse points (junctions/symlinks) so a
        loop on disk cannot hang the scan.
    #>
    param(
        [Parameter(Mandatory = $true)][string[]]$Roots,
        [Parameter(Mandatory = $true)][string[]]$ExcludeDirectoryNames
    )

    $repos = New-Object System.Collections.Generic.List[string]
    $visited = New-Object "System.Collections.Generic.HashSet[string]"
    $stack = New-Object "System.Collections.Generic.Stack[string]"

    foreach ($root in $Roots) {
        if (Test-Path -LiteralPath $root -PathType Container) {
            $stack.Push($root)
        }
    }

    while ($stack.Count -gt 0) {
        $directory = $stack.Pop()
        try {
            $full = [System.IO.Path]::GetFullPath($directory)
        }
        catch {
            continue
        }
        if (-not $visited.Add($full.ToLowerInvariant())) {
            continue
        }

        if (Test-Path -LiteralPath (Join-Path $full ".git")) {
            $repos.Add($full)
            continue
        }

        try {
            $children = [System.IO.DirectoryInfo]::new($full).EnumerateDirectories()
            foreach ($child in $children) {
                if ($ExcludeDirectoryNames -contains $child.Name) { continue }
                if ($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
                $stack.Push($child.FullName)
            }
        }
        catch {
            continue
        }
    }

    return $repos | Sort-Object -Unique
}

function Get-RepoFileInventory {
    <#
    .SYNOPSIS
        One pruned, breadth-first walk of a repo collecting files of interest.
    .DESCRIPTION
        Replaces the previous design of two independent recursive
        Get-ChildItem walks (which enumerated everything under node_modules
        and friends before filtering). Excluded directories are pruned at
        descent, reparse points are skipped, and the walk is breadth-first so
        shallow files (README, root TODO.md) win the scan-budget over deeply
        nested ones.

        Returns:
          planningFiles - TODO/ROADMAP/PROJECT_STATUS/STATUS files anywhere,
                          plus root README.md (planning bullets often live
                          there in small repos)
          textFiles     - up to MaxFiles source/text files for low-confidence
                          TODO marker scanning (includes planning files)
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string[]]$ExcludeDirectoryNames,
        [int]$MaxFiles = 80
    )

    $planningNameRegex = "^(TODO|ROADMAP|PROJECT_STATUS|STATUS)(\..*)?$"
    $textExtensionRegex = "^\.(md|txt|ps1|psm1|py|js|mjs|ts|tsx|jsx|rs|go|cs|java|rb|php|yaml|yml|json)$"

    $planning = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $textFiles = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $queue = New-Object "System.Collections.Generic.Queue[string]"
    $queue.Enqueue($RepoPath)

    while ($queue.Count -gt 0 -and $textFiles.Count -lt $MaxFiles) {
        $directory = $queue.Dequeue()
        try {
            $info = [System.IO.DirectoryInfo]::new($directory)
            foreach ($file in $info.EnumerateFiles()) {
                $isPlanning = $file.Name -match $planningNameRegex
                $isRootReadme = ($directory -eq $RepoPath) -and ($file.Name -ieq "README.md")
                if ($isPlanning -or $isRootReadme) {
                    $planning.Add($file)
                }
                if ($textFiles.Count -lt $MaxFiles -and $file.Extension -match $textExtensionRegex) {
                    $textFiles.Add($file)
                }
            }
            foreach ($sub in $info.EnumerateDirectories()) {
                if ($ExcludeDirectoryNames -contains $sub.Name) { continue }
                if ($sub.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
                $queue.Enqueue($sub.FullName)
            }
        }
        catch {
            continue
        }
    }

    return [ordered]@{
        planningFiles = $planning.ToArray()
        textFiles = $textFiles.ToArray()
    }
}

function Get-FirstExistingFile {
    <#
    .SYNOPSIS
        Return the first of several candidate file names that exists in a repo.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string[]]$Names
    )

    foreach ($name in $Names) {
        $path = Join-Path $RepoPath $name
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            return $path
        }
    }
    return $null
}

function Read-TextSnippet {
    <#
    .SYNOPSIS
        Read up to MaxCharacters of a text file; "" on any failure.
    #>
    param(
        [string]$Path,
        [int]$MaxCharacters = 5000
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

# ---------------------------------------------------------------------------
# Markdown / declared-status extraction
# ---------------------------------------------------------------------------

function Get-DescriptionFromReadme {
    <#
    .SYNOPSIS
        Derive a one-line repo description from README prose.
    .DESCRIPTION
        Takes the first paragraph of non-heading, non-badge, non-HTML lines
        and compresses it to <= 260 characters.
    #>
    param([string]$ReadmeText)

    if ([string]::IsNullOrWhiteSpace($ReadmeText)) {
        return "No README summary found."
    }

    $lines = $ReadmeText -split "`r?`n"
    $useful = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            if ($useful.Count -gt 0) { break }
            continue
        }
        if ($trimmed -match "^(#|!\[|\[!\[|---|``````|<img|<p|</p>)") {
            continue
        }
        $clean = $trimmed -replace "\[(.*?)\]\((.*?)\)", '$1'
        $clean = $clean -replace "<[^>]+>", ""
        if (-not [string]::IsNullOrWhiteSpace($clean)) {
            $useful.Add($clean)
        }
        if ($useful.Count -ge 3) { break }
    }

    if ($useful.Count -eq 0) {
        return "README exists, but no short summary was detected."
    }

    $summary = ($useful -join " ")
    if ($summary.Length -gt 260) {
        return $summary.Substring(0, 257) + "..."
    }
    return $summary
}

# Get-MarkdownSection, Get-MarkdownBullets, and Get-MarkdownDoneCriteria are
# shared from ProjectPulse.Common.psm1 (also used by the metadata initializer).

function Remove-EmptyPlaceholderItems {
    <#
    .SYNOPSIS
        Drop "none"/"n/a"-style placeholder entries from a list.
    .DESCRIPTION
        Status files often contain "Blockers: none". Those placeholders must
        not count as real blockers or the repo would be triaged as blocked.
    #>
    param([object[]]$Items)

    $emptyPatterns = @(
        "^(none|none currently|no blockers|no blocker|nothing currently|n/a|na|not applicable)\.?$"
    )

    return @($Items | Where-Object {
        $text = ([string]$_).Trim()
        if ([string]::IsNullOrWhiteSpace($text)) {
            return $false
        }
        foreach ($pattern in $emptyPatterns) {
            if ($text -match "(?i)$pattern") {
                return $false
            }
        }
        return $true
    })
}

# Get-MarkdownDoneCriteria and the metadata readiness validators
# (Test-ProjectPulseJsonMetadata, Test-ProjectStatusMarkdownMetadata,
# Get-RepoMetadataReadiness) are shared from ProjectPulse.Common.psm1 so the
# scanner and the metadata initializer classify readiness identically.

function Get-ProjectStatus {
    <#
    .SYNOPSIS
        Read repo-declared status from .project-pulse.json or status markdown.
    .DESCRIPTION
        .project-pulse.json wins when present. All property access is via
        Get-Prop: under strict mode a missing optional field on the
        deserialized JSON would otherwise throw and silently abandon the
        whole file (the pre-refactor behavior).
    #>
    param([string]$RepoPath)

    $status = [ordered]@{
        type = ""
        typeSource = "none"
        usableState = ""
        completion = $null
        status = ""
        priority = ""
        nextSteps = @()
        blockers = @()
        doneCriteria = @()
        source = ""
    }

    $jsonPath = Join-Path $RepoPath ".project-pulse.json"
    $json = Read-JsonFile -Path $jsonPath -DefaultValue $null
    if ($null -ne $json) {
        $declaredType = Get-Prop $json "type"
        if ($null -ne $declaredType) { $status.type = [string]$declaredType; $status.typeSource = ".project-pulse.json" }

        $declaredUsable = Get-Prop $json "usable_state"
        if ($null -ne $declaredUsable) { $status.usableState = [string]$declaredUsable }

        $declaredCompletion = Get-Prop $json "completion"
        if ($null -ne $declaredCompletion) {
            try { $status.completion = [Math]::Min(100, [Math]::Max(0, [int]$declaredCompletion)) } catch {}
        }

        $declaredStatus = Get-Prop $json "status"
        if ($null -ne $declaredStatus) { $status.status = [string]$declaredStatus }

        $declaredPriority = Get-Prop $json "priority"
        if ($null -ne $declaredPriority) { $status.priority = [string]$declaredPriority }

        $declaredNext = Get-Prop $json "next_steps"
        if ($null -ne $declaredNext) { $status.nextSteps = @(@($declaredNext) | ForEach-Object { [string]$_ }) }

        $declaredBlockers = Get-Prop $json "blockers"
        if ($null -ne $declaredBlockers) {
            $status.blockers = @(Remove-EmptyPlaceholderItems -Items @(@($declaredBlockers) | ForEach-Object { [string]$_ }))
        }

        $declaredCriteria = Get-Prop $json "done_criteria"
        if ($null -ne $declaredCriteria) {
            $index = 0
            $status.doneCriteria = @(@($declaredCriteria) | ForEach-Object {
                $index++
                [ordered]@{
                    id = [string](Get-Prop $_ "id" -Default "criterion-$index")
                    label = [string](Get-Prop $_ "label" -Default ([string]$_))
                    status = [string](Get-Prop $_ "status" -Default "todo")
                    source = ".project-pulse.json"
                }
            })
        }
        $status.source = ".project-pulse.json"
        return $status
    }

    $statusPath = Get-FirstExistingFile -RepoPath $RepoPath -Names @("PROJECT_STATUS.md", "STATUS.md")
    if ($null -ne $statusPath) {
        $text = Read-TextSnippet -Path $statusPath -MaxCharacters 16000
        $typeMatch = [regex]::Match($text, "(?im)^\s*type\s*[:=-]\s*(.+)$")
        if ($typeMatch.Success) {
            $status.type = $typeMatch.Groups[1].Value.Trim()
            $status.typeSource = Split-Path -Leaf $statusPath
        }
        $completionMatch = [regex]::Match($text, "(?im)^\s*(completion|percent complete|progress)\s*[:=-]\s*(\d{1,3})\s*%?")
        if ($completionMatch.Success) {
            $status.completion = [Math]::Min(100, [Math]::Max(0, [int]$completionMatch.Groups[2].Value))
        }
        $statusMatch = [regex]::Match($text, "(?im)^\s*status\s*[:=-]\s*(.+)$")
        if ($statusMatch.Success) {
            $status.status = $statusMatch.Groups[1].Value.Trim()
        }
        $priorityMatch = [regex]::Match($text, "(?im)^\s*priority\s*[:=-]\s*(.+)$")
        if ($priorityMatch.Success) {
            $status.priority = $priorityMatch.Groups[1].Value.Trim()
        }

        $usableSection = Get-MarkdownSection -Text $text -Names @("Intended Usable State", "Usable State")
        if (-not [string]::IsNullOrWhiteSpace($usableSection)) {
            $status.usableState = $usableSection
        }

        $criteriaSection = Get-MarkdownSection -Text $text -Names @("Done Criteria", "Completion Criteria")
        if (-not [string]::IsNullOrWhiteSpace($criteriaSection)) {
            $status.doneCriteria = @(Get-MarkdownDoneCriteria -Text $criteriaSection)
        }

        $nextSection = Get-MarkdownSection -Text $text -Names @("Next Steps", "Todo", "To Do", "Up Next")
        if (-not [string]::IsNullOrWhiteSpace($nextSection)) {
            $status.nextSteps = @(Get-MarkdownBullets -Text $nextSection)
        }

        $blockerSection = Get-MarkdownSection -Text $text -Names @("Blockers", "Blocking Issues")
        if (-not [string]::IsNullOrWhiteSpace($blockerSection)) {
            $status.blockers = @(Remove-EmptyPlaceholderItems -Items @(Get-MarkdownBullets -Text $blockerSection))
        }

        $status.source = Split-Path -Leaf $statusPath
    }

    return $status
}

# ---------------------------------------------------------------------------
# Signal extraction
# ---------------------------------------------------------------------------

function Get-PlanningItems {
    <#
    .SYNOPSIS
        Extract actionable bullets from planning files (TODO/ROADMAP/STATUS).
    .DESCRIPTION
        Matches unchecked task-list items and TODO/NEXT/ACTION-prefixed lines.
        These are higher confidence than raw code TODO markers because they
        live in files whose purpose is planning.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.IO.FileInfo[]]$PlanningFiles,
        [int]$MaxTodosPerRepo = 20
    )

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($file in $PlanningFiles) {
        try {
            $lineNumber = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                $lineNumber++
                if ($line -match "^\s*[-*]\s+\[\s\]\s+(.+)$" -or $line -match "(?i)^\s*(?:[-*]\s*)?(?:TODO|NEXT|ACTION|FOLLOW[- ]?UP)\s*[:=-]\s+(.+)$") {
                    $text = $Matches[1].Trim()
                    if ($text.Length -gt 180) {
                        $text = $text.Substring(0, 177) + "..."
                    }
                    $results.Add([ordered]@{
                        file = $file.FullName.Substring($RepoPath.Length).TrimStart("\")
                        line = $lineNumber
                        text = $text
                        confidence = "planning"
                    })
                }
                if ($results.Count -ge $MaxTodosPerRepo) {
                    return $results.ToArray()
                }
            }
        }
        catch {
        }
    }

    return $results.ToArray()
}

function Get-LowConfidenceTodoSignals {
    <#
    .SYNOPSIS
        Find TODO/FIXME/HACK/XXX markers in source/text files.
    .DESCRIPTION
        Low-confidence supporting evidence only; capped by the inventory's
        file budget and MaxTodosPerRepo so a large repo cannot stall a scan.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.IO.FileInfo[]]$TextFiles,
        [int]$MaxTodosPerRepo = 20
    )

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($file in $TextFiles) {
        try {
            $lineNumber = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                $lineNumber++
                if ($line -match "(?i)\b(TODO|FIXME|HACK|XXX)\b[:\s-]*(.+)?$") {
                    $text = $line.Trim()
                    if ($text.Length -gt 180) {
                        $text = $text.Substring(0, 177) + "..."
                    }
                    $results.Add([ordered]@{
                        file = $file.FullName.Substring($RepoPath.Length).TrimStart("\")
                        line = $lineNumber
                        text = $text
                        confidence = "low"
                    })
                }
                if ($results.Count -ge $MaxTodosPerRepo) {
                    return $results.ToArray()
                }
            }
        }
        catch {
        }
    }

    return $results.ToArray()
}

function Get-PackageSignals {
    <#
    .SYNOPSIS
        Detect project-metadata signals (package.json scripts, manifests).
    #>
    param([string]$RepoPath)

    $signals = New-Object System.Collections.Generic.List[string]
    $pkg = Read-JsonFile -Path (Join-Path $RepoPath "package.json") -DefaultValue $null
    if ($null -ne $pkg) {
        $scripts = Get-Prop $pkg "scripts"
        if (Get-Prop $scripts "test") { $signals.Add("npm test script") }
        if (Get-Prop $scripts "build") { $signals.Add("npm build script") }
        if (Get-Prop $scripts "dev") { $signals.Add("npm dev script") }
        if (Get-Prop $pkg "bin") { $signals.Add("package bin") }
        if (Get-Prop $pkg "description") { $signals.Add("package description") }
    }

    foreach ($name in @("Cargo.toml", "pyproject.toml", "requirements.txt", "go.mod", "*.sln", "*.csproj", "mkdocs.yml", "docs")) {
        if (Get-ChildItem -LiteralPath $RepoPath -Filter $name -ErrorAction SilentlyContinue | Select-Object -First 1) {
            $signals.Add($name)
        }
    }

    return $signals.ToArray()
}

function Get-RepoType {
    <#
    .SYNOPSIS
        Resolve repo type: declared metadata first, then inference.
    #>
    param(
        [string]$RepoPath,
        [object]$StatusInfo
    )

    if (-not [string]::IsNullOrWhiteSpace($StatusInfo.type)) {
        return [ordered]@{
            value = $StatusInfo.type
            source = $StatusInfo.typeSource
        }
    }

    $pkg = Read-JsonFile -Path (Join-Path $RepoPath "package.json") -DefaultValue $null
    if ($null -ne $pkg) {
        if (Get-Prop $pkg "bin") { return [ordered]@{ value = "cli/tool"; source = "inferred" } }
        $deps = Get-Prop $pkg "dependencies"
        $devDeps = Get-Prop $pkg "devDependencies"
        $scripts = Get-Prop $pkg "scripts"
        if ((Get-Prop $deps "next") -or (Get-Prop $devDeps "next") -or (Get-Prop $deps "vite") -or (Get-Prop $devDeps "vite") -or (Get-Prop $scripts "dev")) {
            return [ordered]@{ value = "app/site"; source = "inferred" }
        }
    }

    if (Test-Path -LiteralPath (Join-Path $RepoPath "Cargo.toml") -PathType Leaf) {
        return [ordered]@{ value = "cli/tool"; source = "inferred" }
    }
    if ((Test-Path -LiteralPath (Join-Path $RepoPath "docs") -PathType Container) -or (Test-Path -LiteralPath (Join-Path $RepoPath "mkdocs.yml") -PathType Leaf)) {
        return [ordered]@{ value = "docs/knowledge-base"; source = "inferred" }
    }
    if (Test-Path -LiteralPath (Join-Path $RepoPath "README.md") -PathType Leaf) {
        return [ordered]@{ value = "experiment/prototype"; source = "inferred" }
    }
    return [ordered]@{ value = "experiment/prototype"; source = "fallback" }
}

# ---------------------------------------------------------------------------
# Scoring
# ---------------------------------------------------------------------------

function Get-DoneCriteriaCompletion {
    <#
    .SYNOPSIS
        Completion percentage from declared done criteria; $null when none.
    .DESCRIPTION
        Per the data contract: "skipped" items leave the denominator; only
        "done" items count as complete.
    #>
    param([object[]]$Criteria)

    $criteriaArray = @($Criteria)
    $countable = @($criteriaArray | Where-Object { $_.status -ne "skipped" })
    if ((Get-ItemCount -Value $countable) -eq 0) {
        return $null
    }

    $done = Get-ItemCount -Value @($countable | Where-Object { $_.status -eq "done" })
    return [int][Math]::Round(($done / (Get-ItemCount -Value $countable)) * 100)
}

function Get-EstimatedCompletion {
    <#
    .SYNOPSIS
        Heuristic completion estimate when nothing is declared.
    .DESCRIPTION
        Starts at 20 and adds/subtracts based on observable signals (README,
        usable-state declaration, metadata, recency, open planning items,
        dirty tree). Clamped to 5..95: an estimate is never allowed to claim
        "done" or "untouched" - only declared data can do that.
    #>
    param(
        [string]$RepoType,
        [string]$ReadmeText,
        [object[]]$PlanningItems,
        [object[]]$TodoSignals,
        [string]$LastCommitIso,
        [string]$DirtyStatus,
        [object[]]$PackageSignals,
        [string]$UsableState
    )

    $score = 20
    $basis = New-Object System.Collections.Generic.List[string]

    if (-not [string]::IsNullOrWhiteSpace($ReadmeText)) {
        $score += 12
        $basis.Add("README present")
    }
    if (-not [string]::IsNullOrWhiteSpace($UsableState)) {
        $score += 12
        $basis.Add("usable state declared")
    }

    $signalCount = Get-ItemCount -Value $PackageSignals
    if ($signalCount -gt 0) {
        $score += [Math]::Min(18, $signalCount * 4)
        $basis.Add("project metadata present")
    }

    if ($RepoType -eq "docs/knowledge-base" -or $RepoType -eq "learning/curriculum") {
        $score += 8
        $basis.Add("content-oriented repo")
    }
    elseif ($RepoType -eq "app/site" -or $RepoType -eq "cli/tool") {
        if ($PackageSignals -contains "npm build script" -or $PackageSignals -contains "Cargo.toml") {
            $score += 8
            $basis.Add("build metadata present")
        }
    }

    $last = ConvertFrom-IsoDate -Value $LastCommitIso
    if ($null -ne $last) {
        $days = ((Get-Date) - $last).TotalDays
        if ($days -lt 14) {
            $score += 12
            $basis.Add("recent activity")
        }
        elseif ($days -lt 90) {
            $score += 6
            $basis.Add("activity this quarter")
        }
    }

    $planningCount = Get-ItemCount -Value $PlanningItems
    $todoCount = Get-ItemCount -Value $TodoSignals
    if ($planningCount -eq 0 -and $todoCount -eq 0) {
        $score += 8
        $basis.Add("no open planning/TODO signals detected")
    }
    elseif ($planningCount -le 5) {
        $score += 3
        $basis.Add("small planning list")
    }
    else {
        $score -= [Math]::Min(18, $planningCount)
        $basis.Add("planning items detected")
    }

    if ($DirtyStatus -eq "dirty") {
        $score -= 8
        $basis.Add("uncommitted changes")
    }

    $score = [Math]::Min(95, [Math]::Max(5, $score))
    return [ordered]@{
        value = [int]$score
        source = "estimated"
        confidence = "estimated"
        basis = ($basis -join ", ")
    }
}

function Get-Completion {
    <#
    .SYNOPSIS
        Resolve completion: done criteria > declared number > estimate.
    #>
    param(
        [object]$StatusInfo,
        [string]$RepoType,
        [string]$ReadmeText,
        [object[]]$PlanningItems,
        [object[]]$TodoSignals,
        [string]$LastCommitIso,
        [string]$DirtyStatus,
        [object[]]$PackageSignals
    )

    $criteriaCompletion = Get-DoneCriteriaCompletion -Criteria @($StatusInfo.doneCriteria)
    if ($null -ne $criteriaCompletion) {
        return [ordered]@{
            value = $criteriaCompletion
            source = "done criteria"
            confidence = "declared"
            basis = "Computed from declared done criteria in $($StatusInfo.source)"
        }
    }

    if ($null -ne $StatusInfo.completion) {
        return [ordered]@{
            value = [int]$StatusInfo.completion
            source = "declared"
            confidence = "declared"
            basis = "Declared in $($StatusInfo.source)"
        }
    }

    return Get-EstimatedCompletion -RepoType $RepoType -ReadmeText $ReadmeText -PlanningItems $PlanningItems -TodoSignals $TodoSignals -LastCommitIso $LastCommitIso -DirtyStatus $DirtyStatus -PackageSignals $PackageSignals -UsableState $StatusInfo.usableState
}

function Get-Recommendation {
    <#
    .SYNOPSIS
        Compute the triage recommendation for a repo, with reasons.
    .DESCRIPTION
        Precedence: blocked > clarify > archive (declared) > work next >
        archive (near done) > watch.

        NOTE: site/js/recommend.js reimplements this rule set so the
        dashboard can re-evaluate instantly when overrides change. If you
        change the rules here, change them there too (see docs/ARCHITECTURE.md
        "Recommendation engine").
    #>
    param(
        [int]$Completion,
        [string]$Priority,
        [string]$Status,
        [string]$LastCommitIso,
        [string]$DirtyStatus,
        [string[]]$NextSteps,
        [string[]]$Blockers,
        [string]$UsableState
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    $state = "watch"

    if ((Get-ItemCount -Value $Blockers) -gt 0 -or $Status -eq "blocked") {
        $state = "blocked"
        $reasons.Add("Blockers are listed or status is blocked.")
    }
    elseif ([string]::IsNullOrWhiteSpace($UsableState) -or (Get-ItemCount -Value $NextSteps) -eq 0) {
        $state = "clarify"
        $reasons.Add("Usable state or next steps need clarification.")
    }
    elseif ($Priority -eq "archive" -or $Status -eq "archive") {
        $state = "archive candidate"
        $reasons.Add("Priority or status is archive.")
    }
    elseif (($Priority -eq "next" -or $Priority -eq "active") -and $Completion -lt 100) {
        $state = "work next"
        $reasons.Add("Priority is active/next and the repo is not complete.")
    }
    elseif ($Completion -ge 95) {
        $state = "archive candidate"
        $reasons.Add("Completion is near the intended usable state.")
    }
    else {
        $reasons.Add("No urgent work or blocker signal was detected.")
    }

    if ($DirtyStatus -eq "dirty") {
        $reasons.Add("Working tree has uncommitted changes.")
    }
    $last = ConvertFrom-IsoDate -Value $LastCommitIso
    if ($null -ne $last -and ((Get-Date) - $last).TotalDays -gt 90) {
        $reasons.Add("No commits in the last 90 days.")
    }

    return [ordered]@{
        state = $state
        reasons = $reasons.ToArray()
    }
}

# ---------------------------------------------------------------------------
# Repo identity and history
# ---------------------------------------------------------------------------

function Get-RepoId {
    <#
    .SYNOPSIS
        Resolve a stable Project Pulse repo id (existing match or new hash).
    .DESCRIPTION
        Matches the repo-index first by path, then by remote URL, so a moved
        repo with the same remote keeps its id (and therefore its overrides).
        New ids hash the remote (preferred) or full path.
    #>
    param(
        [object]$RepoIndex,
        [string]$Path,
        [string]$Remote
    )

    foreach ($property in @($RepoIndex.repos.PSObject.Properties)) {
        $entry = $property.Value
        if ((Get-Prop $entry "path") -eq $Path) { return $property.Name }
        if (-not [string]::IsNullOrWhiteSpace($Remote) -and (Get-Prop $entry "remote") -eq $Remote) { return $property.Name }
    }

    $seed = if (-not [string]::IsNullOrWhiteSpace($Remote)) { $Remote.ToLowerInvariant() } else { [System.IO.Path]::GetFullPath($Path).ToLowerInvariant() }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($seed)
    $hash = ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString("x2") }) -join ""
    $id = "repo_$($hash.Substring(0, 16))"
    $suffix = 1
    while (@($RepoIndex.repos.PSObject.Properties | ForEach-Object { $_.Name }) -contains $id) {
        $suffix++
        $id = "repo_$($hash.Substring(0, 12))_$suffix"
    }
    return $id
}

function Update-RepoIndexEntry {
    <#
    .SYNOPSIS
        Create or refresh a repo-index entry for this scan.
    #>
    param(
        [object]$RepoIndex,
        [string]$RepoId,
        [string]$Name,
        [string]$Path,
        [string]$Remote,
        [string]$Branch,
        [string]$NowIso
    )

    $existing = $RepoIndex.repos.PSObject.Properties[$RepoId]
    if ($null -eq $existing) {
        $RepoIndex.repos | Add-Member -NotePropertyName $RepoId -NotePropertyValue ([pscustomobject]@{
            name = $Name
            path = $Path
            remote = $Remote
            branch = $Branch
            first_seen = $NowIso
            last_seen = $NowIso
        })
    }
    else {
        $entry = $existing.Value
        $entry.name = $Name
        $entry.path = $Path
        $entry.remote = $Remote
        $entry.branch = $Branch
        $entry.last_seen = $NowIso
    }
}

function Find-SnapshotBefore {
    <#
    .SYNOPSIS
        Load the newest history snapshot generated before a cutoff date.
    .DESCRIPTION
        Snapshot files are named YYYY-MM-DD.json, so candidates are selected
        by filename (newest first) and only the one needed file is parsed -
        the previous design loaded every snapshot in the retention window on
        each scan.
    #>
    param(
        [string]$HistoryDirectory,
        [datetime]$Cutoff
    )

    if (-not (Test-Path -LiteralPath $HistoryDirectory -PathType Container)) {
        return $null
    }

    $files = @(Get-ChildItem -LiteralPath $HistoryDirectory -Filter "*.json" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -match "^\d{4}-\d{2}-\d{2}$" } |
        Sort-Object Name -Descending)

    foreach ($file in $files) {
        $snapshot = Read-JsonFile -Path $file.FullName -DefaultValue $null
        if ($null -eq $snapshot) { continue }
        $generated = ConvertFrom-IsoDate -Value ([string](Get-Prop $snapshot "generatedAt"))
        if ($null -ne $generated -and $generated -lt $Cutoff) {
            return $snapshot
        }
    }
    return $null
}

function Get-SnapshotRepo {
    <#
    .SYNOPSIS
        Find one repo's entry inside a history snapshot, if present.
    #>
    param(
        [object]$Snapshot,
        [string]$RepoId
    )

    if ($null -eq $Snapshot) {
        return $null
    }
    $repos = Get-Prop $Snapshot "repos"
    if ($null -eq $repos) {
        return $null
    }

    foreach ($repo in @($repos)) {
        if ((Get-Prop $repo "repo_id") -eq $RepoId) {
            return $repo
        }
    }
    return $null
}

function Get-Trend {
    <#
    .SYNOPSIS
        Compute deltas vs. the previous scan and vs. ~30 days ago.
    #>
    param(
        [object]$Current,
        [object]$Previous,
        [object]$ThirtyDay
    )

    function Delta {
        param($Now, $Then)
        if ($null -eq $Then) { return $null }
        return [int]$Now - [int]$Then
    }

    function SnapshotDirtyTotal {
        param($Snapshot)
        if ($null -eq $Snapshot) { return $null }
        $dirty = Get-Prop $Snapshot "dirty"
        return Get-Prop $dirty "total"
    }

    $previousCommitHash = $null
    if ($null -ne $Previous) {
        $latest = Get-Prop $Previous "latest_commit"
        $previousCommitHash = Get-Prop $latest "hash"
    }

    return [ordered]@{
        sinceLastScan = [ordered]@{
            completionDelta = Delta -Now $Current.completion -Then $(if ($Previous) { Get-Prop $Previous "completion" } else { $null })
            blockerDelta = Delta -Now (Get-ItemCount -Value $Current.blockers) -Then $(if ($Previous) { Get-Prop $Previous "blocker_count" } else { $null })
            nextStepDelta = Delta -Now (Get-ItemCount -Value $Current.nextSteps) -Then $(if ($Previous) { Get-Prop $Previous "next_step_count" } else { $null })
            dirtyDelta = Delta -Now $Current.dirty.total -Then (SnapshotDirtyTotal -Snapshot $Previous)
            recommendationFrom = if ($Previous) { Get-Prop $Previous "recommendation" } else { $null }
            recommendationTo = $Current.recommendation.state
            latestCommitChanged = if ($Previous) { $previousCommitHash -ne $Current.lastCommitHash } else { $null }
        }
        last30Days = [ordered]@{
            completionDelta = Delta -Now $Current.completion -Then $(if ($ThirtyDay) { Get-Prop $ThirtyDay "completion" } else { $null })
            blockerDelta = Delta -Now (Get-ItemCount -Value $Current.blockers) -Then $(if ($ThirtyDay) { Get-Prop $ThirtyDay "blocker_count" } else { $null })
            nextStepDelta = Delta -Now (Get-ItemCount -Value $Current.nextSteps) -Then $(if ($ThirtyDay) { Get-Prop $ThirtyDay "next_step_count" } else { $null })
            dirtyDelta = Delta -Now $Current.dirty.total -Then (SnapshotDirtyTotal -Snapshot $ThirtyDay)
        }
    }
}

# ---------------------------------------------------------------------------
# Per-repo assembly
# ---------------------------------------------------------------------------

function Get-RepoInfo {
    <#
    .SYNOPSIS
        Build the full dashboard record for a single repo.
    #>
    param(
        [string]$RepoPath,
        [object]$Config,
        [object]$RepoIndex,
        [string]$NowIso
    )

    $name = Split-Path -Leaf $RepoPath

    # --- Git facts (4 process spawns: branch, log, remote, status) ---
    $branch = Invoke-GitReadOnly -RepoPath $RepoPath -Arguments @("branch", "--show-current")
    if ([string]::IsNullOrWhiteSpace($branch)) {
        # Detached HEAD or unborn branch: fall back to a short hash.
        $branch = Invoke-GitReadOnly -RepoPath $RepoPath -Arguments @("rev-parse", "--short", "HEAD")
    }
    $gitLog = Get-GitLogSummary -RepoPath $RepoPath
    $remoteUrl = Invoke-GitReadOnly -RepoPath $RepoPath -Arguments @("config", "--get", "remote.origin.url")
    $statusText = Invoke-GitReadOnly -RepoPath $RepoPath -Arguments @("status", "--porcelain=v1", "--untracked-files=all", "--ignore-submodules=dirty")
    $dirty = Get-DirtySummary -StatusText $statusText

    $repoId = Get-RepoId -RepoIndex $RepoIndex -Path $RepoPath -Remote $remoteUrl
    Update-RepoIndexEntry -RepoIndex $RepoIndex -RepoId $repoId -Name $name -Path $RepoPath -Remote $remoteUrl -Branch $branch -NowIso $NowIso

    # --- File-derived facts (one pruned walk feeds both extractors) ---
    $readmePath = Get-FirstExistingFile -RepoPath $RepoPath -Names @("README.md", "readme.md", "README.txt", "README")
    $readmeText = Read-TextSnippet -Path $readmePath -MaxCharacters ([int](Get-Prop $Config "maxReadmeCharacters" -Default 5000))
    $description = Get-DescriptionFromReadme -ReadmeText $readmeText
    $statusInfo = Get-ProjectStatus -RepoPath $RepoPath
    $metadata = Get-RepoMetadataReadiness -RepoPath $RepoPath

    $excludeNames = @(Get-Prop $Config "excludeDirectoryNames" -Default @(".git", "node_modules"))
    $maxTodoFiles = [int](Get-Prop $Config "maxTodoFiles" -Default 80)
    $maxTodosPerRepo = [int](Get-Prop $Config "maxTodosPerRepo" -Default 20)
    $inventory = Get-RepoFileInventory -RepoPath $RepoPath -ExcludeDirectoryNames $excludeNames -MaxFiles $maxTodoFiles
    $planningItems = Get-PlanningItems -RepoPath $RepoPath -PlanningFiles $inventory.planningFiles -MaxTodosPerRepo $maxTodosPerRepo
    $todoSignals = Get-LowConfidenceTodoSignals -RepoPath $RepoPath -TextFiles $inventory.textFiles -MaxTodosPerRepo $maxTodosPerRepo
    $packageSignals = Get-PackageSignals -RepoPath $RepoPath
    $repoType = Get-RepoType -RepoPath $RepoPath -StatusInfo $statusInfo

    # --- Scoring and recommendation ---
    $completion = Get-Completion -StatusInfo $statusInfo -RepoType $repoType.value -ReadmeText $readmeText -PlanningItems $planningItems -TodoSignals $todoSignals -LastCommitIso $gitLog.lastCommitIso -DirtyStatus $dirty.state -PackageSignals $packageSignals

    $nextSteps = @($statusInfo.nextSteps)
    if ($nextSteps.Count -eq 0 -and (Get-ItemCount -Value $planningItems) -gt 0) {
        $nextSteps = @($planningItems | Select-Object -First 8 | ForEach-Object { $_.text })
    }

    $blockers = @($statusInfo.blockers)
    $priority = if (-not [string]::IsNullOrWhiteSpace($statusInfo.priority)) { $statusInfo.priority } else { "watch" }
    $projectStatus = if (-not [string]::IsNullOrWhiteSpace($statusInfo.status)) { $statusInfo.status } else { "unknown" }

    $recommendation = Get-Recommendation -Completion $completion.value -Priority $priority -Status $projectStatus -LastCommitIso $gitLog.lastCommitIso -DirtyStatus $dirty.state -NextSteps $nextSteps -Blockers $blockers -UsableState $statusInfo.usableState

    return [ordered]@{
        id = $repoId
        repoId = $repoId
        name = $name
        path = $RepoPath
        branch = $branch
        remote = $remoteUrl
        type = $repoType.value
        typeSource = $repoType.source
        usableState = $statusInfo.usableState
        lastCommit = $gitLog.lastCommitIso
        lastCommitHash = $gitLog.lastCommitHash
        lastCommitAge = ConvertTo-RelativeAge -Date (ConvertFrom-IsoDate -Value $gitLog.lastCommitIso)
        lastCommitSubject = $gitLog.lastCommitSubject
        workingTree = $dirty.state
        dirty = $dirty
        about = $description
        completion = $completion.value
        completionSource = $completion.source
        completionConfidence = $completion.confidence
        completionBasis = $completion.basis
        status = $projectStatus
        priority = $priority
        doneCriteria = @($statusInfo.doneCriteria)
        nextSteps = $nextSteps
        blockers = $blockers
        planningItems = $planningItems
        todoSignals = $todoSignals
        signals = $packageSignals
        recommendation = $recommendation
        metadata = $metadata
        recentActivity = [ordered]@{
            commits7 = $gitLog.commits7
            commits30 = $gitLog.commits30
            commits90 = $gitLog.commits90
            recentCommits = $gitLog.recentCommits
        }
        metadataSource = $statusInfo.source
    }
}

# ---------------------------------------------------------------------------
# History output
# ---------------------------------------------------------------------------

function New-HistorySnapshot {
    <#
    .SYNOPSIS
        Write the compact daily snapshot used for trend deltas.
    #>
    param(
        [object]$Data,
        [string]$OutputPath
    )

    $repos = @($Data.repos | ForEach-Object {
        [ordered]@{
            repo_id = $_.repoId
            name = $_.name
            path = $_.path
            remote = $_.remote
            completion = $_.completion
            priority = $_.priority
            status = $_.status
            recommendation = $_.recommendation.state
            blocker_count = @($_.blockers).Count
            next_step_count = @($_.nextSteps).Count
            dirty = [ordered]@{
                modified = $_.dirty.modified
                added = $_.dirty.added
                deleted = $_.dirty.deleted
                untracked = $_.dirty.untracked
                renamed = $_.dirty.renamed
                total = $_.dirty.total
            }
            latest_commit = [ordered]@{
                hash = $_.lastCommitHash
                date = $_.lastCommit
                subject = $_.lastCommitSubject
            }
        }
    })

    $snapshot = [ordered]@{
        schema_version = 1
        generatedAt = $Data.generatedAt
        repoCount = Get-ItemCount -Value $repos
        repos = $repos
    }

    Write-JsonFile -Path $OutputPath -Value $snapshot -Depth 12
}

function Invoke-HistoryRetention {
    <#
    .SYNOPSIS
        Delete daily snapshots older than the retention window.
    #>
    param(
        [string]$HistoryDirectory,
        [int]$Days
    )

    if (-not (Test-Path -LiteralPath $HistoryDirectory -PathType Container)) {
        return
    }

    $cutoff = (Get-Date).Date.AddDays(-1 * $Days)
    foreach ($file in Get-ChildItem -LiteralPath $HistoryDirectory -Filter "*.json" -File -ErrorAction SilentlyContinue) {
        if ($file.BaseName -match "^\d{4}-\d{2}-\d{2}$") {
            try {
                $date = [datetime]::ParseExact($file.BaseName, "yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture)
                if ($date -lt $cutoff) {
                    Remove-Item -LiteralPath $file.FullName -Force
                }
            }
            catch {
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

$script:ConfigFullPath = [System.IO.Path]::GetFullPath($ConfigPath)
if (-not (Test-Path -LiteralPath $script:ConfigFullPath -PathType Leaf)) {
    throw "Config file not found: $script:ConfigFullPath"
}

$config = Get-Content -LiteralPath $script:ConfigFullPath -Raw | ConvertFrom-Json
$workspaceRoot = Split-Path -Parent $script:ConfigFullPath
$outputJson = Resolve-WorkspacePath -WorkspaceRoot $workspaceRoot -PathValue ([string](Get-Prop $config "outputJson" -Default "data\project-pulse.json"))
$outputHtml = Resolve-WorkspacePath -WorkspaceRoot $workspaceRoot -PathValue ([string](Get-Prop $config "outputHtml" -Default "site\project-pulse.html"))
$repoIndexPath = Resolve-WorkspacePath -WorkspaceRoot $workspaceRoot -PathValue ([string](Get-Prop $config "repoIndexJson" -Default "data\repo-index.json"))
$historyDirectory = Resolve-WorkspacePath -WorkspaceRoot $workspaceRoot -PathValue ([string](Get-Prop $config "historyDirectory" -Default "data\history"))
$historyDays = [int](Get-Prop $config "historyRetentionDays" -Default 90)

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $outputJson) | Out-Null
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $outputHtml) | Out-Null
New-Item -ItemType Directory -Force -Path $historyDirectory | Out-Null

$repoIndex = Read-JsonFile -Path $repoIndexPath -DefaultValue ([pscustomobject]@{ schema_version = 1; repos = [pscustomobject]@{} })
if ($null -eq (Get-Prop $repoIndex "repos")) {
    $repoIndex | Add-Member -NotePropertyName repos -NotePropertyValue ([pscustomobject]@{}) -Force
}

$previousSnapshot = Find-SnapshotBefore -HistoryDirectory $historyDirectory -Cutoff (Get-Date)
$thirtyDaySnapshot = Find-SnapshotBefore -HistoryDirectory $historyDirectory -Cutoff ((Get-Date).AddDays(-30))
$nowIso = (Get-Date).ToString("o")

$roots = @(Get-Prop $config "roots" -Default @())
$excludeDirectoryNames = @(Get-Prop $config "excludeDirectoryNames" -Default @(".git", "node_modules"))
$repos = @(Find-GitRepos -Roots $roots -ExcludeDirectoryNames $excludeDirectoryNames)
$repoInfos = New-Object System.Collections.Generic.List[object]
$index = 0
foreach ($repo in $repos) {
    $index++
    Write-Progress -Activity "Scanning repos read-only" -Status $repo -PercentComplete (($index / [Math]::Max(1, $repos.Count)) * 100)
    $info = Get-RepoInfo -RepoPath $repo -Config $config -RepoIndex $repoIndex -NowIso $nowIso
    $previousRepo = Get-SnapshotRepo -Snapshot $previousSnapshot -RepoId $info.repoId
    $thirtyRepo = Get-SnapshotRepo -Snapshot $thirtyDaySnapshot -RepoId $info.repoId
    $info.trend = Get-Trend -Current $info -Previous $previousRepo -ThirtyDay $thirtyRepo
    $repoInfos.Add($info)
}
Write-Progress -Activity "Scanning repos read-only" -Completed

$data = [ordered]@{
    schema_version = 2
    generatedAt = $nowIso
    roots = $roots
    repoCount = $repoInfos.Count
    repos = @($repoInfos | Sort-Object @{ Expression = {
        $date = ConvertFrom-IsoDate -Value $_.lastCommit
        if ($null -ne $date) { $date } else { [datetime]::MinValue }
    }; Descending = $true }, name)
}

Write-JsonFile -Path $outputJson -Value $data -Depth 18
Write-JsonFile -Path $repoIndexPath -Value $repoIndex -Depth 12
$todayHistory = Join-Path $historyDirectory ("{0}.json" -f (Get-Date).ToString("yyyy-MM-dd"))
New-HistorySnapshot -Data $data -OutputPath $todayHistory
Invoke-HistoryRetention -HistoryDirectory $historyDirectory -Days $historyDays

# The static HTML output is a pointer, not a dashboard: the interactive app
# needs the local server's API, so a file:// snapshot cannot host it.
$html = @"
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Project Pulse Snapshot</title>
</head>
<body>
  <p>This static snapshot has been replaced by the local Project Pulse app.</p>
  <p>Run <code>powershell -ExecutionPolicy Bypass -File .\tools\Start-ProjectPulseServer.ps1</code> and open <code>http://localhost:3999</code>.</p>
</body>
</html>
"@
[System.IO.File]::WriteAllText($outputHtml, $html, [System.Text.UTF8Encoding]::new($false))

Write-Host "Project Pulse generated:"
Write-Host "  Data: $outputJson"
Write-Host "  Repo index: $repoIndexPath"
Write-Host "  History: $todayHistory"
Write-Host "  Static note: $outputHtml"
Write-Host "  Repos: $($repoInfos.Count)"
