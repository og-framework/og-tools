# SPDX-License-Identifier: MPL-2.0
function New-OgCommit {
    <#
    .SYNOPSIS
        Commits staged changes across the og-framework repo tree, deepest-first,
        with automatic pin-advance cascade.

    .DESCRIPTION
        Walks the repo tree resolved from .gitmodules, processes repos in deepest-first
        order (children before parents), and commits every repo that has staged changes.

        After committing each child repo, New-OgCommit stages that child's new HEAD SHA
        as a submodule pin advance in the immediate parent. This means running
        'oggitadd; oggitcommit' is all you need for a full 3-level cascade — no manual
        pin staging required.

        THE ROOT: without -ProjectRoot the tree root is the outermost superproject above the
        current directory, so a commit made from inside a child also advances every parent's
        pin. A warning names the root when the current directory is below it. From a plain
        subfolder of a repo (no submodule in between), the root is that repo's top. With
        -ProjectRoot set to a submodule, a warning says that the pins above it are left behind.

        PRE-PASS: before the main commit loop, New-OgCommit detects repos where
        PinStatus='parent-behind' (the user manually ran 'git commit' in a submodule
        outside og-tools). For each such repo, the missing pin advance is staged in the
        immediate parent so the cascade can proceed normally. It is staged only once the plan
        below stands: a refused cascade leaves every repo's index as it was.

        PIN-ADVANCE MESSAGE: when all staged files in a repo are submodule pointer
        updates (detected via cross-reference against .gitmodules paths), the commit
        uses -PinMessage instead of -Message. This lets pin-only commits carry a
        consistent short message (e.g., "chore: bump pins") while real-work commits
        carry the meaningful description.

        PRIVATE REPOS: a repo is private when its origin URL (or, with no remote, its folder)
        is on the private-repo list, a file outside every repo:
        $env:USERPROFILE\.og-tools\private-repos.psd1, or the file named by
        $env:OG_TOOLS_PRIVATE_REPOS (the README has the format). A private commit message must
        never reach a public repo, so before committing or staging anything New-OgCommit plans
        the whole cascade.

        The rule in one sentence: two messages (-Message for the private repos, -PublicMessage
        for the public ones) are needed only when a private repo's own change, or its new pin of
        a private child, is in one cascade with a public repo's own change. A private repo whose
        only change is the pins of public children (a private parent above public work) carries
        their public text: it commits with -Message (or -PinMessage), and a public-only change
        under a private parent needs -Message alone, as before.

        Each PUBLIC commit gets one of these messages:
          - a public repo whose only change is the pin of private children gets the neutral
            message "Update submodule pins", and so does every public parent above it whose
            only change is that pin, up to the root (a private child inside og-simulation-ue:
            og-simulation-ue and og-brawler-unreal both get it);
          - in a cascade with a private change (the rule above), every other public commit
            gets -PublicMessage; without it the cascade is refused when a public repo has its
            own changes, and nothing is committed or staged. A public repo whose only change is
            the pin of public children gets -PublicMessage when given, else the neutral
            message. -PinMessage never reaches a public repo in such a cascade;
          - with no private change in the cascade, public repos get -Message and -PinMessage
            as before, or -PublicMessage when given.
        Private repos get -Message and -PinMessage as before. A change in private repos whose
        parents are private writes no public commit. Without the list file every repo is
        public, one line says so, and every message is as before. A list file that cannot be
        read (not a data file, an unknown key, an empty entry) blocks every oggitcommit, also
        in a tree with no private repo, with an error naming the file; nothing is committed
        until it is fixed.

        UNINITIALISED SUBMODULES: a submodule whose folder holds no '.git' (not cloned, or
        emptied by 'git submodule deinit') is never treated as a repo: git run in it would
        commit in the enclosing repo. And when a repo has a staged pin change for such a
        submodule (a deletion or a gitlink change that an empty mount produces), the whole
        cascade is refused before anything is committed or staged.

    .PARAMETER Message
        Commit message used for repos with real content changes.

    .PARAMETER PinMessage
        Commit message used when a repo's staged changes are only submodule pin advances.
        Defaults to the same value as -Message. In a cascade that commits in a private repo,
        public repos never get it.

    .PARAMETER PublicMessage
        Commit message for public repos (see PRIVATE REPOS). Required when a private repo's own
        change (or its new pin of a private child) and a public repo's own change are in one
        cascade; then public repos get only this text or the neutral pin message, and private
        repos get -Message.

    .PARAMETER AllowEmpty
        When set, passes --allow-empty to git commit. Useful for testing.

    .PARAMETER ProjectRoot
        Path to the project root. Defaults to the outermost superproject above the current
        directory (the current directory when it is in no submodule).

    .EXAMPLE
        oggitadd
        oggitcommit -Message "feat: add position prediction to simulation"
        # Stages all dirty repos, then commits the full cascade:
        # og-simulation committed, then og-simulation-ue pin bumped + committed,
        # then og-brawler-unreal pin bumped + committed — all with the same message.

    .EXAMPLE
        oggitadd
        oggitcommit -Message "feat: new brawler move" -PinMessage "chore: bump og-brawler pin"
        # Real-work commits use the first message; pin-advance-only commits use the second.

    .EXAMPLE
        oggitadd
        oggitcommit -Message "net: tune the resend window"
        # A change in the private og-net only: og-net and every private parent get the message;
        # og-brawler-bevy, og-simulation-ue and og-brawler-unreal (public) get "Update submodule pins".

    .EXAMPLE
        oggitadd
        oggitcommit -Message "brawler: fix the dodge window"
        # A public-only change under a private parent: the public repos and the private parent
        # all get -Message; no -PublicMessage is needed.

    .EXAMPLE
        oggitadd
        oggitcommit -Message "presenter: styled polearm swing" -PublicMessage "brawler: expose the swing phase"
        # A private presenter change and a public og-brawler change together: the private repos get
        # -Message, the public ones -PublicMessage. Without -PublicMessage this is refused.

    .EXAMPLE
        # Pre-pass scenario — user manually committed in og-simulation:
        #   (in og-simulation)  git commit -m "manual"
        # Then from og-brawler-unreal:
        oggitcommit -Message "bump"
        # Pre-pass detects og-simulation-ue pin is stale, stages it, cascade continues.

    .EXAMPLE
        New-OgCommit -Message "test" -WhatIf
        # Shows which repos would be committed, and with which message, without making any changes.

    .OUTPUTS
        PSCustomObject — one per repo evaluated:
          Repo, Path, Action ('committed'|'nothing-to-commit'|'would-commit'|'failed'),
          Sha, Message, ContainsPinAdvance, Visibility ('public'|'private')
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string] $Message,

        [Parameter(Position = 1)]
        [string] $PinMessage,

        [string] $PublicMessage,

        [switch] $AllowEmpty,

        [string] $ProjectRoot
    )

    if (-not $PinMessage) { $PinMessage = $Message }
    $neutralPinMessage = 'Update submodule pins'

    $ProjectRoot = Resolve-OgTreeRoot -ProjectRoot $ProjectRoot -CallerName 'New-OgCommit'

    try {
        $privateConfig = Get-OgPrivateRepoConfig
    } catch {
        Write-Error "New-OgCommit: $($_.Exception.Message) Nothing was committed."
        return
    }
    if (-not $privateConfig.Exists) {
        Write-Host "og-tools: no private repos configured ($($privateConfig.Path) not found); every repo is treated as public."
    }

    # Resolve tree: parent first, then depth-first submodules
    $tree = @(Resolve-OgRepoTree -ProjectRoot $ProjectRoot)

    # Build parent lookup: AbsolutePath -> immediate parent node
    # A repo's immediate parent is the deepest ancestor in the tree that contains it.
    $parentOf = @{}
    foreach ($node in $tree) {
        if ($node.IsParent) { continue }
        $nodePath = $node.Path.Replace('\', '/')
        $parts    = $nodePath -split '/'

        $bestParent     = $null
        $bestParentDepth = -1

        foreach ($candidate in $tree) {
            $candidatePath = $candidate.Path.Replace('\', '/')
            if ($candidatePath -eq $nodePath) { continue }

            if ($candidatePath -eq '') {
                # project root is always a candidate
                if ($bestParentDepth -lt 0) {
                    $bestParent      = $candidate
                    $bestParentDepth = 0
                }
            } elseif ($nodePath.StartsWith($candidatePath + '/')) {
                $depth = ($candidatePath -split '/').Count
                if ($depth -gt $bestParentDepth) {
                    $bestParent      = $candidate
                    $bestParentDepth = $depth
                }
            }
        }

        if ($bestParent) {
            $parentOf[$node.AbsolutePath] = $bestParent
        }
    }

    # Reverse for deepest-first order
    [array]::Reverse($tree)

    # Helper: given a repo's AbsPath, return relative path of the repo dir within its parent
    function Get-PathInParent {
        param($childAbsPath, $parentAbsPath)
        $rel = $childAbsPath.Replace('\', '/').Substring($parentAbsPath.Replace('\', '/').Length).TrimStart('/')
        $rel
    }

    # Helper: collect all submodule relative paths declared in a repo's .gitmodules
    # Returns a plain string[] so callers can use -in / -contains without HashSet pipeline issues.
    function Get-SubmodulePaths {
        param([string] $repoAbsPath)
        $gmPath = Join-Path $repoAbsPath '.gitmodules'
        $result = [System.Collections.Generic.List[string]]::new()
        if (Test-Path -LiteralPath $gmPath) {
            foreach ($line in (Get-Content -LiteralPath $gmPath -ErrorAction SilentlyContinue)) {
                if ($line.Trim() -match '^path\s*=\s*(.+)$') {
                    $result.Add($Matches[1].Trim().Replace('\', '/'))
                }
            }
        }
        , [string[]]$result.ToArray()
    }

    # Helper: a repo of the tree that git can be run in. A submodule folder without its own
    # '.git' (uninitialised, or emptied by deinit) is not one: git there acts on the enclosing repo.
    function Test-CommitCandidate {
        param($node)
        (Test-Path -LiteralPath $node.AbsolutePath) -and
            ($node.IsParent -or (Test-OgRepoInitialised -AbsolutePath $node.AbsolutePath))
    }

    # Helper: one key per folder, for matching a staged pin path to its tree node.
    function Get-FolderKey {
        param([string] $path)
        [System.IO.Path]::GetFullPath($path).TrimEnd('\', '/').ToLowerInvariant()
    }

    # PRE-PASS: detect repos where parent's pin is behind child's HEAD
    # (user manually committed outside og-tools). The missing pin advances are only recorded here;
    # they are staged after the plan, so a refused cascade leaves every index as it was.
    $prePassPins  = @{}   # parent AbsolutePath -> list of child paths in it
    $prePassStage = [System.Collections.Generic.List[object]]::new()
    foreach ($node in $tree) {
        if ($node.IsParent) { continue }
        $absPath = $node.AbsolutePath
        if (-not (Test-CommitCandidate $node)) { continue }

        $parentNode = $parentOf[$absPath]
        if (-not $parentNode) { continue }
        $parentAbsPath = $parentNode.AbsolutePath
        if (-not (Test-Path -LiteralPath $parentAbsPath)) { continue }

        # Get current HEAD in child
        $headResult = Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', 'HEAD'
        if ($headResult.ExitCode -ne 0) { continue }
        $headFull = $headResult.StdOut

        # Get pinned SHA from parent's ls-tree
        $childRelInParent = Get-PathInParent $absPath $parentAbsPath
        $lsResult = Invoke-Git -WorkingDirectory $parentAbsPath `
            -Arguments 'ls-tree', 'HEAD', '--', $childRelInParent
        if ($lsResult.ExitCode -ne 0 -or $lsResult.StdOut -notmatch '\b([0-9a-f]{40})\b') { continue }
        $pinnedFull = $Matches[1]

        if ($headFull -eq $pinnedFull) { continue }

        # Check if child HEAD is ahead of pin (parent-behind case)
        $ancestorCheck = Invoke-Git -WorkingDirectory $absPath `
            -Arguments 'merge-base', '--is-ancestor', $pinnedFull, $headFull
        if ($ancestorCheck.ExitCode -ne 0) { continue }

        if (-not $prePassPins.ContainsKey($parentAbsPath)) {
            $prePassPins[$parentAbsPath] = [System.Collections.Generic.List[string]]::new()
        }
        $prePassPins[$parentAbsPath].Add($childRelInParent)
        $prePassStage.Add([pscustomobject]@{ Node = $node; ParentNode = $parentNode; Rel = $childRelInParent })
    }

    # PLAN: which repos the cascade commits, which of them are private, and the message of each
    # public commit, decided before anything is staged or committed, so that a refusal leaves every
    # repo's index and HEAD as they were.
    $nodeByKey = @{}
    foreach ($node in $tree) { $nodeByKey[(Get-FolderKey $node.AbsolutePath)] = $node }
    $plan = @{}          # AbsolutePath -> plan row
    $uninitPins = [System.Collections.Generic.List[string]]::new()
    foreach ($node in $tree) {   # deepest-first, so every child's row exists before its parent's
        $absPath = $node.AbsolutePath
        $row = [pscustomobject]@{
            Node = $node; Private = (Test-OgRepoPrivate -Node $node -Config $privateConfig)
            Commits = $false; RealChange = $false; PinChildren = [System.Collections.Generic.List[object]]::new()
            PrivateOnly = $false; PrivateText = $false
        }
        $plan[$absPath] = $row
        if (-not (Test-CommitCandidate $node)) { continue }

        $staged = @()
        $nameOnly = Invoke-Git -WorkingDirectory $absPath -Arguments 'diff', '--cached', '--name-only'
        if ($nameOnly.ExitCode -eq 0 -and $nameOnly.StdOut) {
            $staged = @($nameOnly.StdOut -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
        }
        if ($prePassPins.ContainsKey($absPath)) { $staged = @(@($staged) + @($prePassPins[$absPath]) | Select-Object -Unique) }
        $subPaths = Get-SubmodulePaths -repoAbsPath $absPath
        foreach ($file in $staged) {
            $rel = $file.Replace('\', '/')
            if ($rel -notin $subPaths) { $row.RealChange = $true; continue }
            $childAbs = Join-Path $absPath ($rel.Replace('/', '\'))
            if (-not (Test-OgRepoInitialised -AbsolutePath $childAbs)) {
                $uninitPins.Add("'$rel' in '$($node.Name)'")
                continue
            }
            $child = $nodeByKey[(Get-FolderKey $childAbs)]
            if ($child -and -not $row.PinChildren.Contains($child)) { $row.PinChildren.Add($child) }
        }
        $row.Commits = ($staged.Count -gt 0) -or $AllowEmpty
    }

    if ($uninitPins.Count -gt 0) {
        Write-Error ("New-OgCommit: refusing to commit a pin for a submodule whose folder holds no .git " +
            "(an uninitialised or empty mount would be committed as a deletion or a gitlink change): " +
            "$($uninitPins -join ', '). Initialise it (git submodule update --init) or unstage it. Nothing was committed.")
        return
    }

    # Cascade: a committed child stages its pin in its parent, which then commits too.
    foreach ($node in $tree) {
        $row = $plan[$node.AbsolutePath]
        if (-not $row.Commits) { continue }
        $parentNode = $parentOf[$node.AbsolutePath]
        if (-not $parentNode -or -not (Test-CommitCandidate $parentNode)) { continue }
        $parentRow = $plan[$parentNode.AbsolutePath]
        $parentRow.Commits = $true
        if (-not $parentRow.PinChildren.Contains($node)) { $parentRow.PinChildren.Add($node) }
    }

    # A repo's change is private-only when the repo is private, or when it commits nothing but pins
    # of children whose changes are private-only. Deepest-first, so children are decided first.
    foreach ($node in $tree) {
        $row = $plan[$node.AbsolutePath]
        $row.PrivateOnly = $row.Private -or (
            $row.Commits -and -not $row.RealChange -and $row.PinChildren.Count -gt 0 -and
            @($row.PinChildren | Where-Object { -not $plan[$_.AbsolutePath].PrivateOnly }).Count -eq 0)
    }

    # A private repo's commit carries private text when the repo has its own change or its staged pins
    # advance a private child. One whose only change advances pins of public children carries their
    # public text, so it does not make the cascade mixed (a private parent over public work).
    foreach ($node in $tree) {
        $row = $plan[$node.AbsolutePath]
        $pinsPublicOnly = $row.Commits -and -not $row.RealChange -and $row.PinChildren.Count -gt 0 -and
            @($row.PinChildren | Where-Object { $plan[$_.AbsolutePath].Private }).Count -eq 0
        $row.PrivateText = $row.Private -and -not $pinsPublicOnly
    }

    $committing     = @($tree | Where-Object { $plan[$_.AbsolutePath].Commits })
    $privateCommits = @($committing | Where-Object { $plan[$_.AbsolutePath].PrivateText })
    $mixed          = $privateCommits.Count -gt 0

    # The message of each public commit that is not today's (-Message / -PinMessage).
    $publicMessageFor = @{}
    $needPublic = [System.Collections.Generic.List[string]]::new()
    foreach ($node in $committing) {
        $row = $plan[$node.AbsolutePath]
        if ($row.Private) { continue }
        $pinOnly = -not $row.RealChange -and $row.PinChildren.Count -gt 0
        if ($pinOnly -and $row.PrivateOnly) {
            $publicMessageFor[$node.AbsolutePath] = $neutralPinMessage
        } elseif ($PublicMessage) {
            $publicMessageFor[$node.AbsolutePath] = $PublicMessage
        } elseif ($mixed -and $pinOnly) {
            $publicMessageFor[$node.AbsolutePath] = $neutralPinMessage
        } elseif ($mixed) {
            $needPublic.Add($node.Name)
        }
    }
    if ($needPublic.Count -gt 0) {
        Write-Error ("New-OgCommit: this cascade commits in private repo(s) $(($privateCommits.Name) -join ', ') and " +
            "in public repo(s) with their own changes ($($needPublic -join ', ')). Give -PublicMessage: public repos " +
            "get it, private repos get -Message. Nothing was committed.")
        return
    }

    # The plan stands: stage the pin advances the pre-pass found. Under -WhatIf nothing is staged;
    # the plan above already counted them.
    foreach ($pin in $prePassStage) {
        Write-Verbose "Pre-pass: staging pin advance for $($pin.Node.Name) in $($pin.ParentNode.Name)"
        if ($PSCmdlet.ShouldProcess("$($pin.ParentNode.Name): stage pin advance for $($pin.Node.Name)", 'git add (pre-pass)')) {
            $addResult = Invoke-Git -WorkingDirectory $pin.ParentNode.AbsolutePath -Arguments 'add', $pin.Rel
            if ($addResult.ExitCode -ne 0) {
                Write-Warning "Pre-pass: failed to stage pin advance for $($pin.Node.Name) in $($pin.ParentNode.Name): $($addResult.StdErr)"
            }
        }
    }

    # MAIN PASS: commit repos deepest-first
    foreach ($repo in $tree) {
        $absPath  = $repo.AbsolutePath
        $repoName = $repo.Name
        $visibility = if ($plan[$absPath].Private) { 'private' } else { 'public' }

        if (-not (Test-Path -LiteralPath $absPath)) {
            Write-Warning "Repo path not on disk, skipping: $absPath"
            continue
        }

        # Check for staged changes. A submodule folder without '.git' has none of its own (git there
        # would answer for the enclosing repo), so it is reported as having nothing to commit.
        $initialised = Test-CommitCandidate $repo
        $hasStaged   = $false
        if ($initialised) {
            $diffResult = Invoke-Git -WorkingDirectory $absPath -Arguments 'diff', '--cached', '--quiet'
            $hasStaged  = ($diffResult.ExitCode -ne 0)
        }

        if (-not $initialised -or (-not $hasStaged -and -not $AllowEmpty)) {
            [PSCustomObject]@{ PSTypeName = 'Og.CommitResult';
                Repo               = $repoName
                Path               = $repo.Path
                Action             = 'nothing-to-commit'
                Sha                = $null
                Message            = $null
                ContainsPinAdvance = $false
                Visibility         = $visibility
            }
            continue
        }

        # Determine if all staged changes are pin advances
        $stagedFiles     = @()
        $nameOnlyResult  = Invoke-Git -WorkingDirectory $absPath -Arguments 'diff', '--cached', '--name-only'
        if ($nameOnlyResult.ExitCode -eq 0 -and $nameOnlyResult.StdOut) {
            $stagedFiles = $nameOnlyResult.StdOut -split "`n" | Where-Object { $_ -ne '' }
        }

        $submodulePaths      = Get-SubmodulePaths -repoAbsPath $absPath
        $containsPinAdvance  = $false
        $allStagesArePins    = $false
        if ($stagedFiles.Count -gt 0) {
            $pinFiles    = $stagedFiles | Where-Object { $_.Replace('\', '/') -in $submodulePaths }
            $nonPinFiles = $stagedFiles | Where-Object { $_.Replace('\', '/') -notin $submodulePaths }
            $containsPinAdvance = $pinFiles.Count -gt 0
            $allStagesArePins   = ($pinFiles.Count -gt 0) -and ($nonPinFiles.Count -eq 0)
        }

        $commitMsg = if ($allStagesArePins) { $PinMessage } else { $Message }
        if ($publicMessageFor.ContainsKey($absPath)) { $commitMsg = $publicMessageFor[$absPath] }

        $target = if ($repo.Path) { "$repoName ($($repo.Path))" } else { $repoName }
        if (-not $PSCmdlet.ShouldProcess($target, "git commit -m `"$commitMsg`"")) {
            [PSCustomObject]@{ PSTypeName = 'Og.CommitResult';
                Repo               = $repoName
                Path               = $repo.Path
                Action             = 'would-commit'
                Sha                = $null
                Message            = $commitMsg
                ContainsPinAdvance = $containsPinAdvance
                Visibility         = $visibility
            }
            continue
        }

        $commitArgs = @('commit', '-m', $commitMsg)
        if ($AllowEmpty) { $commitArgs += '--allow-empty' }

        $commitResult = Invoke-Git -WorkingDirectory $absPath -Arguments $commitArgs
        if ($commitResult.ExitCode -ne 0) {
            Write-Error "git commit failed in '$repoName': $($commitResult.StdErr)"
            [PSCustomObject]@{ PSTypeName = 'Og.CommitResult';
                Repo               = $repoName
                Path               = $repo.Path
                Action             = 'failed'
                Sha                = $null
                Message            = $commitMsg
                ContainsPinAdvance = $containsPinAdvance
                Visibility         = $visibility
            }
            continue
        }

        # Capture new HEAD SHA
        $shaResult = Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', 'HEAD'
        $newShaFull = if ($shaResult.ExitCode -eq 0) { $shaResult.StdOut } else { $null }
        $newShaShort = if ($newShaFull) {
            (Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', '--short', 'HEAD').StdOut
        } else { $null }

        # Cascade: stage pin advance in immediate parent
        $parentNode = $parentOf[$absPath]
        if ($parentNode -and $newShaFull) {
            $parentAbsPath    = $parentNode.AbsolutePath
            $childRelInParent = Get-PathInParent $absPath $parentAbsPath
            if (Test-Path -LiteralPath $parentAbsPath) {
                $addResult = Invoke-Git -WorkingDirectory $parentAbsPath `
                    -Arguments 'add', $childRelInParent
                if ($addResult.ExitCode -ne 0) {
                    Write-Warning "Failed to stage pin advance for '$repoName' in '$($parentNode.Name)': $($addResult.StdErr)"
                }
            }
        }

        [PSCustomObject]@{ PSTypeName = 'Og.CommitResult';
            Repo               = $repoName
            Path               = $repo.Path
            Action             = 'committed'
            Sha                = $newShaShort
            Message            = $commitMsg
            ContainsPinAdvance = $containsPinAdvance
            Visibility         = $visibility
        }
    }
}
