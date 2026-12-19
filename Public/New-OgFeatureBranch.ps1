# SPDX-License-Identifier: MPL-2.0
function New-OgFeatureBranch {
    <#
    .SYNOPSIS
        Creates a named feature branch across all repos in the og-framework tree.

    .DESCRIPTION
        For each repo in the tree the cmdlet checks out the base branch (main, or the one
        -From names), pulls --ff-only from origin/<base>, and creates the named branch. With
        -FromCurrent it neither checks out nor pulls: each repo branches from the commit it
        has checked out, after a check that every targeted repo is on the same named branch
        (for a feature that builds on another feature branch, e.g. feat/b on feat/a). If the
        branch already exists the
        repo is skipped with Action='already-exists' and an informational Write-Verbose
        message. That is not an error, so re-running the cmdlet after a new submodule
        joins the tree only creates the branch where it is missing.

        Dirty working trees are not a barrier — `git checkout -b` carries uncommitted
        changes to the new branch unchanged. The canonical workflow is edit -> branch ->
        cascade-commit, so the tree is dirty by design when this cmdlet is called.

        By default the whole tree is targeted (parent + all submodules). -Repo limits it to
        the named repos. An uninitialised submodule (an empty directory) is skipped with a
        warning.

    .PARAMETER Name
        The branch name to create. Only alphanumerics, dots, underscores, hyphens, and
        forward slashes are allowed.

    .PARAMETER Repo
        Limit the cmdlet to these repos. Each value matches a repo's name (its leaf folder
        name, or the project folder name for the parent) or its project-relative path,
        case-insensitively. A value that matches no repo is reported with a warning.

    .PARAMETER ProjectRoot
        Path to the project root. Defaults to the outermost superproject above the current
        directory (the current directory when it is in no submodule); a warning names the root
        when the current directory is below it, or when -ProjectRoot is a submodule.

    .PARAMETER From
        The base branch to check out and pull in every repo before branching. Default: main.
        Each repo must have a branch of that name (local, or one git can check out from its
        remote); a repo where the checkout fails reports Action='failed'.

    .PARAMETER FromCurrent
        Branch every repo from its current commit: no checkout, no pull. Refuses, creating
        nothing, unless every targeted repo is on one and the same named branch (not detached).
        Cannot be combined with -From.

    .EXAMPLE
        New-OgFeatureBranch -Name feat/session-runtime -FromCurrent
        # With every repo on feat/input-latency: creates feat/session-runtime from there, everywhere.

    .EXAMPLE
        New-OgFeatureBranch -Name feat/session-runtime -From feat/input-latency
        # The same from any checked-out state: checks out and pulls feat/input-latency in each repo first.

    .EXAMPLE
        New-OgFeatureBranch -Name feat/wall-hang | Format-Table -AutoSize
        # Creates feat/wall-hang in the parent + all submodule repos.

    .EXAMPLE
        New-OgFeatureBranch -Name fix/sim-physics -WhatIf
        # Shows which repos would get the branch without creating anything.

    .EXAMPLE
        New-OgFeatureBranch -Name feat/jolt-scheduler -Repo og-simulation-jolt
        # Creates the branch only in og-simulation-jolt (for example a submodule added later).

    .OUTPUTS
        PSCustomObject — one per repo targeted:
          Repo, Path, Action ('created'|'already-exists'|'failed'|'would-create'), BaseSha, Branch
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'FromBranch')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidatePattern('^[A-Za-z0-9._/-]+$')]
        [string] $Name,

        [Parameter()]
        [string[]] $Repo,

        [Parameter()]
        [string] $ProjectRoot,

        [Parameter(ParameterSetName = 'FromBranch')]
        [ValidatePattern('^[A-Za-z0-9._/-]+$')]
        [string] $From = 'main',

        [Parameter(Mandatory, ParameterSetName = 'FromCurrent')]
        [switch] $FromCurrent
    )

    $ProjectRoot = Resolve-OgTreeRoot -ProjectRoot $ProjectRoot -CallerName 'New-OgFeatureBranch'
    $tree        = @(Resolve-OgRepoTree -ProjectRoot $ProjectRoot)

    if ($Repo) {
        $matchesFilter = {
            param($node, [string] $value)
            $value = $value.Replace('\', '/').Trim('/')
            $path  = $node.Path.Replace('\', '/')
            ($value -eq $node.Name) -or ($path -and $value -eq $path)
        }
        foreach ($value in $Repo) {
            if (-not ($tree | Where-Object { & $matchesFilter $_ $value })) {
                Write-Warning "-Repo '$value' matches no repo in the tree."
            }
        }
        $tree = @($tree | Where-Object { $node = $_; $Repo | Where-Object { & $matchesFilter $node $_ } })
    }

    # -FromCurrent branches each repo from the commit it has checked out. That is only a coherent base when every targeted repo
    # sits on the same named branch (a detached submodule, or one left on another branch, would silently put the new branch
    # on a different base than its siblings), so check that before anything is created.
    $currentBranch = $null
    if ($FromCurrent) {
        $onBranch = @()
        foreach ($repoNode in $tree) {
            $absPath = $repoNode.AbsolutePath
            if (-not (Test-Path -LiteralPath $absPath)) { continue }
            if (-not $repoNode.IsParent -and -not (Test-OgRepoInitialised -AbsolutePath $absPath)) { continue }
            $refResult = Invoke-Git -WorkingDirectory $absPath -Arguments 'symbolic-ref', '--quiet', '--short', 'HEAD'
            $label = if ($repoNode.IsParent) { $repoNode.Name } else { $repoNode.Path.Replace('\', '/') }
            $onBranch += [PSCustomObject]@{ Repo = $label; Branch = if ($refResult.ExitCode -eq 0) { $refResult.StdOut } else { '(detached)' } }
        }
        $distinct = @($onBranch.Branch | Sort-Object -Unique)
        if ($distinct.Count -ne 1 -or $distinct[0] -eq '(detached)') {
            $listing = ($onBranch | ForEach-Object { "$($_.Repo)=$($_.Branch)" }) -join ', '
            Write-Error "New-OgFeatureBranch -FromCurrent: the repos are not all on one branch ($listing). Check them out on the same branch first, or use -From <branch>."
            return
        }
        $currentBranch = $distinct[0]
    }
    $baseLabel = if ($FromCurrent) { "the current branch '$currentBranch'" } else { "'$From'" }

    foreach ($repoNode in $tree) {
        $absPath   = $repoNode.AbsolutePath
        $relPath   = $repoNode.Path.Replace('\', '/')
        $repoLabel = if ($repoNode.IsParent) { $repoNode.Name } else { $relPath }

        if (-not (Test-Path -LiteralPath $absPath)) {
            Write-Warning "Repo path not found, skipping: $absPath"
            continue
        }
        if (-not $repoNode.IsParent -and -not (Test-OgRepoInitialised -AbsolutePath $absPath)) {
            # An empty submodule directory: git run there would act on the owner.
            Write-Warning "Repo not initialised on disk, skipping: $absPath"
            continue
        }

        # An existing branch is not an error: re-running picks up the repos that lack it.
        $branchCheck = Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', '--verify', '--quiet', "refs/heads/$Name"
        if ($branchCheck.ExitCode -eq 0) {
            Write-Verbose "'$repoLabel' already has branch '$Name'; skipped."
            [PSCustomObject]@{ Repo = $repoNode.Name; Path = $relPath; Action = 'already-exists'; BaseSha = $null; Branch = $Name }
            continue
        }

        $what = if ($FromCurrent) { "git checkout -b $Name from $baseLabel" } else { "git checkout $From + pull + checkout -b $Name" }
        if (-not $PSCmdlet.ShouldProcess($repoLabel, $what)) {
            $headResult = Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', '--short', 'HEAD'
            $baseSha = if ($headResult.ExitCode -eq 0) { $headResult.StdOut } else { '(unknown)' }
            [PSCustomObject]@{ Repo = $repoNode.Name; Path = $relPath; Action = 'would-create'; BaseSha = $baseSha; Branch = $Name }
            continue
        }

        if (-not $FromCurrent) {
            # Checkout the base branch
            $coBase = Invoke-Git -WorkingDirectory $absPath -Arguments 'checkout', $From
            if ($coBase.ExitCode -ne 0) {
                Write-Error "Failed to checkout $From in '$repoLabel': $($coBase.StdErr)"
                [PSCustomObject]@{ Repo = $repoNode.Name; Path = $relPath; Action = 'failed'; BaseSha = $null; Branch = $Name }
                continue
            }

            # Pull ff-only (soft failure — a submodule, or a local-only base branch, may have no remote tracking branch)
            $pull = Invoke-Git -WorkingDirectory $absPath -Arguments 'pull', '--ff-only', 'origin', $From
            if ($pull.ExitCode -ne 0) {
                Write-Warning "pull --ff-only origin $From in '$repoLabel' did not succeed: $($pull.StdErr)"
            }
        }

        $headResult = Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', '--short', 'HEAD'
        $baseSha = if ($headResult.ExitCode -eq 0) { $headResult.StdOut } else { '(unknown)' }

        # Create branch
        $branchResult = Invoke-Git -WorkingDirectory $absPath -Arguments 'checkout', '-b', $Name
        if ($branchResult.ExitCode -ne 0) {
            Write-Error "Failed to create branch '$Name' in '$repoLabel': $($branchResult.StdErr)"
            [PSCustomObject]@{ Repo = $repoNode.Name; Path = $relPath; Action = 'failed'; BaseSha = $baseSha; Branch = $Name }
            continue
        }

        [PSCustomObject]@{ Repo = $repoNode.Name; Path = $relPath; Action = 'created'; BaseSha = $baseSha; Branch = $Name }
    }
}
