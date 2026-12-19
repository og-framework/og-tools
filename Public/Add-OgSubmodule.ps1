# SPDX-License-Identifier: MPL-2.0
function Add-OgSubmodule {
    <#
    .SYNOPSIS
        Adds a repo as a submodule at a project-relative path, inside whichever repo of the
        tree owns that path, and puts the new submodule on the owner's feature branch.

    .DESCRIPTION
        Resolves the OWNER: the deepest initialised repo in the tree whose directory contains
        -Path (for example og-simulation-ue for a path under Plugins/OGSimulation/). Then:

          1. Refuses if the remote has no 'main' branch ('git ls-remote --heads <url> main'
             finds nothing). Create the repo with an initial commit (a README or LICENSE)
             first. This check runs under -WhatIf too, so a preview reports it.
          2. Runs 'git submodule add -- <url> <path-relative-to-owner>' in the owner.
          3. Picks the branch for the new submodule: -Branch when given, otherwise the
             owner's current branch when that is not 'main'. If origin already has that
             branch it is checked out (tracking origin); otherwise it is created from
             origin/main (no upstream yet: the first oggitpush pushes it with -u). Without
             a branch the submodule is left on main.
          4. Re-stages the gitlink so it records the submodule's HEAD.

        It does NOT commit. '.gitmodules' and the gitlink are left staged in the owner, so
        the next 'oggitcommit' (New-OgCommit) commits the owner and cascades the pin advance
        up to the project root. Then 'oggitpush'.

        Typical feature-branch sequence (every repo already on feat/x):
          oggitsubadd -Url https://github.com/og-framework/new-repo.git -Path Plugins/Foo/Source/New/new-repo
          oggitcommit -Message "Add new-repo submodule"
          oggitpush

    .PARAMETER Url
        Clone URL of the repo to add. Its 'main' branch must exist, unless -Source is given
        (then the URL is only recorded, never contacted).

    .PARAMETER Path
        Where the submodule goes, relative to the project root (forward or back slashes).

    .PARAMETER Branch
        Branch to put the new submodule on. Defaults to the owner's current branch when that
        is not 'main'. Only alphanumerics, dots, underscores, hyphens, and forward slashes are
        allowed.

    .PARAMETER Source
        A local clone to add the submodule FROM, for a repo whose 'main' is not on its remote
        yet. The remote is never contacted: step 1 checks the source's local 'main' instead,
        step 2 clones from the source ('git -c protocol.file.allow=always submodule add'), and
        before step 4 the submodule's URL is set to -Url everywhere: '.gitmodules' (staged),
        the owner's config ('git submodule set-url') and the submodule's own 'origin', which
        is re-created so no remote-tracking ref of the source is left behind. -Url stays the
        canonical URL the other clones will use; push the repo's main there before they sync.

    .PARAMETER ProjectRoot
        Path to the project root. Defaults to the current working directory; a warning names the
        tree root when that is a submodule (its parents' pins are then left behind).

    .EXAMPLE
        oggitsubadd -Url https://github.com/og-framework/new-repo.git -Path libs/new-repo -Source C:\dev\new-repo
        # Adds new-repo from the local clone C:\dev\new-repo; .gitmodules names the GitHub URL.

    .EXAMPLE
        oggitsubadd -Url https://github.com/og-framework/og-simulation-jolt.git -Path Plugins/OGSimulation/Source/OGSimulationJolt/og-simulation-jolt
        # Adds og-simulation-jolt inside og-simulation-ue, on og-simulation-ue's branch.

    .EXAMPLE
        Add-OgSubmodule -Url https://github.com/og-framework/new-repo.git -Path libs/new-repo -WhatIf
        # Checks the remote's main, shows the owner, path and branch, and changes nothing.

    .OUTPUTS
        PSCustomObject (Og.SubmoduleResult) — one object:
          Repo, Path, Owner, Url, Branch, Action ('added'|'would-add'|'failed'), Sha, Error
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string] $Url,

        [Parameter(Mandatory, Position = 1)]
        [string] $Path,

        [Parameter()]
        [ValidatePattern('^[A-Za-z0-9._/-]+$')]
        [string] $Branch,

        [Parameter()]
        [string] $Source,

        [Parameter()]
        [string] $ProjectRoot
    )

    $ProjectRoot = Resolve-OgTreeRoot -ProjectRoot $ProjectRoot -KeepCurrentDirectory -CallerName 'Add-OgSubmodule'
    $relPath     = ConvertTo-OgRepoRelativePath -Path $Path
    $tree        = @(Resolve-OgRepoTree -ProjectRoot $ProjectRoot)

    if ($tree | Where-Object { -not $_.IsParent -and $_.Path -eq $relPath }) {
        Write-Error "'$relPath' is already declared as a submodule. Nothing was changed."
        return
    }

    $owner = Find-OgOwnerRepo -Tree $tree -RelPath $relPath
    if (-not $owner) {
        Write-Error "No initialised repo in the tree owns '$relPath'. Nothing was changed."
        return
    }
    $ownerNode  = $owner.Node
    $ownerLabel = if ($ownerNode.IsParent) { $ownerNode.Name } else { $ownerNode.Path }
    $absPath    = Join-Path $ProjectRoot ($relPath.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
    $repoName   = Split-Path $relPath -Leaf

    # Branch for the new submodule: explicit, else the owner's feature branch.
    $targetBranch = $Branch
    if (-not $targetBranch) {
        $ownerBranch = Invoke-Git -WorkingDirectory $ownerNode.AbsolutePath -Arguments 'rev-parse', '--abbrev-ref', 'HEAD'
        if ($ownerBranch.ExitCode -eq 0 -and $ownerBranch.StdOut -notin @('main', 'HEAD', '')) {
            $targetBranch = $ownerBranch.StdOut
        }
    }
    $branchLabel = if ($targetBranch) { $targetBranch } else { 'main' }

    $sourceAbs = $null
    if ($Source) {
        # Local source: the remote is never contacted. The source must be a local repo with a 'main' branch.
        $resolvedSource = Resolve-Path -LiteralPath $Source -ErrorAction SilentlyContinue
        if (-not $resolvedSource) {
            Write-Error "-Source '$Source' does not exist. Nothing was changed."
            return
        }
        $sourceAbs = $resolvedSource.ProviderPath
        $srcTop = Invoke-Git -WorkingDirectory $sourceAbs -Arguments 'rev-parse', '--show-toplevel'
        $srcIsRepo = $srcTop.ExitCode -eq 0 -and
            [System.IO.Path]::GetFullPath($srcTop.StdOut).TrimEnd('\', '/') -eq [System.IO.Path]::GetFullPath($sourceAbs).TrimEnd('\', '/')
        if (-not $srcIsRepo) {
            Write-Error "-Source '$sourceAbs' is not the top of a git repository. Nothing was changed."
            return
        }
        if ((Invoke-Git -WorkingDirectory $sourceAbs -Arguments 'rev-parse', '--verify', '--quiet', 'refs/heads/main').ExitCode -ne 0) {
            Write-Error "-Source '$sourceAbs' has no 'main' branch. Nothing was changed."
            return
        }
    } else {
        # Read-only remote check: 'main' must exist (an empty repo cannot be a submodule).
        $lsRemote = Invoke-Git -WorkingDirectory $ownerNode.AbsolutePath -Arguments 'ls-remote', '--heads', $Url, 'main'
        if ($lsRemote.ExitCode -ne 0) {
            Write-Error "Cannot read remote '$Url': $($lsRemote.StdErr). Nothing was changed."
            return
        }
        # '--heads <url> main' tail-matches (refs/heads/x/main too), so require the exact ref.
        if (-not ($lsRemote.StdOut -match '(?m)^\S+\s+refs/heads/main\s*$')) {
            Write-Error ("Remote '$Url' has no 'main' branch. Create the repository with an initial commit " +
                "(for example a README or LICENSE) so 'main' exists, then re-run (or pass -Source <local clone>). " +
                "Nothing was changed.")
            return
        }
    }

    $fromDesc = if ($sourceAbs) { "$Url, cloned from $sourceAbs," } else { $Url }
    $opDesc = "git submodule add $fromDesc $($owner.RelToOwner) (branch $branchLabel; staged, not committed)"
    if (-not $PSCmdlet.ShouldProcess($ownerLabel, $opDesc)) {
        [PSCustomObject]@{ PSTypeName = 'Og.SubmoduleResult'
            Repo = $repoName; Path = $relPath; Owner = $ownerLabel; Url = $Url
            Branch = $branchLabel; Action = 'would-add'; Sha = $null; Error = $null }
        return
    }

    $fail = {
        param([string] $Message, [string] $GitError)
        Write-Error "$Message $GitError"
        [PSCustomObject]@{ PSTypeName = 'Og.SubmoduleResult'
            Repo = $repoName; Path = $relPath; Owner = $ownerLabel; Url = $Url
            Branch = $branchLabel; Action = 'failed'; Sha = $null; Error = $GitError }
    }

    $add = if ($sourceAbs) {
        # git blocks the file transport for submodules by default (2.38.1+); allow it for this one command.
        Invoke-Git -WorkingDirectory $ownerNode.AbsolutePath -Arguments '-c', 'protocol.file.allow=always',
            'submodule', 'add', '--', $sourceAbs, $owner.RelToOwner
    } else {
        Invoke-Git -WorkingDirectory $ownerNode.AbsolutePath -Arguments 'submodule', 'add', '--', $Url, $owner.RelToOwner
    }
    if ($add.ExitCode -ne 0) {
        & $fail "git submodule add failed in '$ownerLabel':" $add.StdErr
        return
    }

    # Put the new submodule on its branch, created from origin/main (the clone's default
    # HEAD may not be main).
    if ($targetBranch) {
        $remoteHas = (Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', '--verify', '--quiet', "refs/remotes/origin/$targetBranch").ExitCode -eq 0
        $co = if ($remoteHas) {
            Write-Verbose "'$relPath': origin already has '$targetBranch'; checking it out."
            Invoke-Git -WorkingDirectory $absPath -Arguments 'checkout', $targetBranch
        } else {
            Invoke-Git -WorkingDirectory $absPath -Arguments 'checkout', '--no-track', '-b', $targetBranch, 'origin/main'
        }
    } else {
        $co = Invoke-Git -WorkingDirectory $absPath -Arguments 'checkout', 'main'
    }
    if ($co.ExitCode -ne 0) {
        & $fail "Submodule '$relPath' was added (and staged) in '$ownerLabel', but checking out '$branchLabel' failed:" $co.StdErr
        return
    }

    if ($sourceAbs) {
        # Point everything at the canonical URL: .gitmodules and the owner's config (set-url, which also
        # syncs), and the submodule's own origin, re-created so the source's remote-tracking refs go with it.
        $setUrl = Invoke-Git -WorkingDirectory $ownerNode.AbsolutePath -Arguments 'submodule', 'set-url', '--', $owner.RelToOwner, $Url
        if ($setUrl.ExitCode -ne 0) {
            & $fail "Submodule '$relPath' was added from '$sourceAbs', but setting its URL to '$Url' failed:" $setUrl.StdErr
            return
        }
        $rm = Invoke-Git -WorkingDirectory $absPath -Arguments 'remote', 'remove', 'origin'
        $re = Invoke-Git -WorkingDirectory $absPath -Arguments 'remote', 'add', 'origin', $Url
        if ($rm.ExitCode -ne 0 -or $re.ExitCode -ne 0) {
            & $fail "Submodule '$relPath' was added from '$sourceAbs', but re-creating its origin as '$Url' failed:" "$($rm.StdErr) $($re.StdErr)".Trim()
            return
        }
        $gm = Invoke-Git -WorkingDirectory $ownerNode.AbsolutePath -Arguments 'add', '--', '.gitmodules'
        if ($gm.ExitCode -ne 0) {
            & $fail "Submodule '$relPath' was added, but staging .gitmodules in '$ownerLabel' failed:" $gm.StdErr
            return
        }
    }

    # The gitlink must record the commit the submodule now sits on.
    $stage = Invoke-Git -WorkingDirectory $ownerNode.AbsolutePath -Arguments 'add', '--', $owner.RelToOwner
    if ($stage.ExitCode -ne 0) {
        & $fail "Submodule '$relPath' was added, but re-staging its gitlink in '$ownerLabel' failed:" $stage.StdErr
        return
    }

    $sha = (Invoke-Git -WorkingDirectory $absPath -Arguments 'rev-parse', '--short', 'HEAD').StdOut

    [PSCustomObject]@{ PSTypeName = 'Og.SubmoduleResult'
        Repo = $repoName; Path = $relPath; Owner = $ownerLabel; Url = $Url
        Branch = $branchLabel; Action = 'added'; Sha = $sha; Error = $null }
}
