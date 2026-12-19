# SPDX-License-Identifier: MPL-2.0
function Update-OgSharedPin {
    <#
    .SYNOPSIS
        Moves this superproject's pins of every repo it shares with another superproject to
        the other one's committed pins, and stages them. Commits nothing.

    .DESCRIPTION
        Two superprojects can pin the same repos (for example og-simulation and og-net, once
        inside an Unreal plugin and once under extern/). This cmdlet makes the project at
        -ProjectRoot (the target) pin each shared repo to the commit -FromRoot (the source)
        pins it to.

        Shared repos and their pins come from the same read-only comparison as
        'Test-OgPinConsistency -CompareRoot': a repo is shared when both trees hold a
        submodule with the same remote repo name (the owner in the URL is ignored, so a fork
        pairs with its upstream), and a pin is read from COMMITTED state only (the root's
        HEAD, then each pinned commit down the chain), never from a checkout or an
        uncommitted pin bump.

        For each target path whose pin differs from the source's, the cmdlet first runs
        every read-only check and refuses (Action='failed', nothing moved for that path) when:
          - the source mounts the repo more than once at DIFFERENT pins (it names the
            source paths; the same repo mounted twice in the target is fine: each target
            path moves on its own);
          - the repo that would get the pin (the immediate parent of the target path) is on
            a detached HEAD, where the commit that follows would belong to no branch;
          - the target's checkout of the repo has uncommitted tracked changes;
          - the target's checkout lacks the commit and the source's checkout cannot supply
            it (not initialised, or it does not hold the commit either).
        Only then does it act:
          1. when the checkout lacks the commit, fetches it from the SOURCE'S CHECKOUT BY ITS
             LOCAL PATH ('git fetch <path> +refs/heads/*:refs/remotes/<SourceName>/*', then
             the commit itself if no branch holds it). Nothing contacts a network remote, so
             a commit that is not on GitHub yet still moves;
          2. checks the commit out, detached, when the checkout is not on it;
          3. stages the pin in the immediate parent through Update-OgLibPin;
          4. reports 'moved' only after checking that the checkout's HEAD is the commit and
             that the parent's index (or its HEAD) pins it; otherwise 'failed'.
        Repos pinned to the same commit in both are left alone (listed with -Verbose).

        It does NOT commit. Review the staged pins (oggitstatus, git diff --cached), then
        run 'oggitcommit' (New-OgCommit), which commits each parent and cascades the pins up
        to the root. Then check with 'Test-OgPinConsistency -CompareRoot <FromRoot>'.

        DRY RUN: -WhatIf lists exactly the moves (Action='would-move', with From and To) and
        the refusals above (Action='failed'), and only reads: it fetches nothing, checks
        nothing out and stages nothing. One failure only the real run can meet: git itself
        refusing the checkout, for example over an untracked file the new commit would
        overwrite (then Action='failed' and nothing is staged).

    .PARAMETER FromRoot
        The source superproject, whose committed pins are copied. A local path.

    .PARAMETER ProjectRoot
        The target superproject, whose pins move. Defaults to the current working directory.

    .PARAMETER SourceName
        The remote-tracking namespace the fetch writes the source checkout's branches to
        (refs/remotes/<SourceName>/*). Defaults to the leaf folder name of -FromRoot. Only
        alphanumerics, dots, underscores and hyphens are allowed.

    .EXAMPLE
        Update-OgSharedPin -FromRoot C:\dev\project-a -ProjectRoot C:\dev\project-b -WhatIf
        # Lists every shared repo whose pin in project-b would move to project-a's (Repo,
        # Path, From, To), and every one it would refuse, with the reason. Changes nothing.

    .EXAMPLE
        Set-Location C:\dev\project-b
        Update-OgSharedPin -FromRoot C:\dev\project-a
        oggitcommit -Message 'Pin the shared repos to project-a''s commits'
        Test-OgPinConsistency -CompareRoot C:\dev\project-a
        # Moves and stages the pins, commits them, then confirms both trees agree.

    .OUTPUTS
        PSCustomObject (Og.SharedPinMove) — one per target path whose pin differs:
          Repo, Path (in the target), SourcePath (in the source; several, joined with ', ',
          for a double-mount refusal), From, To (full SHAs),
          Action ('moved'|'would-move'|'skipped'|'failed'), Error
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $FromRoot,

        [Parameter()]
        [string] $ProjectRoot = (Get-Location).Path,

        [Parameter()]
        [ValidatePattern('^[A-Za-z0-9._-]+$')]
        [string] $SourceName
    )

    $ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).ProviderPath
    $FromRoot    = (Resolve-Path -LiteralPath $FromRoot).ProviderPath
    if ($ProjectRoot -eq $FromRoot) {
        Write-Error "-FromRoot and -ProjectRoot are the same folder ('$ProjectRoot'). Nothing was changed."
        return
    }
    if (-not $SourceName) { $SourceName = (Split-Path $FromRoot -Leaf) -replace '[^A-Za-z0-9._-]', '-' }

    $pairs = @(Get-OgSharedPin -ProjectRoot $ProjectRoot -CompareRoot $FromRoot)
    if ($pairs.Count -eq 0) {
        Write-Warning "No shared repo found between '$ProjectRoot' and '$FromRoot'. Nothing was changed."
        return
    }
    $targetTree = @(Resolve-OgRepoTree -ProjectRoot $ProjectRoot)

    # One decision per TARGET path: a repo the source mounts twice gives that path two pairs.
    $byPath = [ordered]@{}
    foreach ($p in $pairs) {
        if (-not $byPath.Contains($p.PathA)) { $byPath[$p.PathA] = [System.Collections.Generic.List[object]]::new() }
        $byPath[$p.PathA].Add($p)
    }

    foreach ($group in $byPath.Values) {
        $first = $group[0]
        $sourceShas = @($group | Where-Object { $_.ShaB } | ForEach-Object { $_.ShaB } | Sort-Object -Unique)

        $result = [ordered]@{ PSTypeName = 'Og.SharedPinMove'
            Repo = $first.Repo; Path = $first.PathA; SourcePath = $first.PathB
            From = $first.ShaA; To = $first.ShaB; Action = $null; Error = $null }
        $refuse = {
            param([string] $Message)
            Write-Error "$($first.Repo): $Message"
            $result.Action = 'failed'
            $result.Error  = $Message
            [PSCustomObject] $result
        }

        # --- read-only checks: they run under -WhatIf too, so the dry run lists the refusals ---
        if ($sourceShas.Count -gt 1) {
            $result.SourcePath = ($group | ForEach-Object { $_.PathB }) -join ', '
            $result.To = $null
            $mounts = ($group | ForEach-Object { "'$($_.PathB)' at $("$($_.ShaB)".Substring(0, [Math]::Min(7, "$($_.ShaB)".Length)))" }) -join ' and '
            & $refuse "'$FromRoot' mounts this repo more than once at different pins ($mounts); nothing was moved for '$($first.PathA)'."
            continue
        }
        $p = @($group | Where-Object { $_.ShaB })[0]
        if (-not $p) {
            $result.Action = 'skipped'
            $result.Error  = "'$FromRoot' has no committed pin for '$($first.PathB)'"
            Write-Warning "$($first.Repo): $($result.Error); skipped."
            [PSCustomObject] $result
            continue
        }
        $result.SourcePath = $p.PathB
        $result.To = $p.ShaB
        if ($p.ShaA -eq $p.ShaB) {
            Write-Verbose "$($p.Repo): already pinned to $($p.ShaB) in both."
            continue
        }
        if (-not (Test-OgRepoInitialised -AbsolutePath $p.AbsolutePathA)) {
            $result.Action = 'skipped'
            $result.Error  = "'$($p.PathA)' is not initialised in '$ProjectRoot'"
            Write-Warning "$($p.Repo): $($result.Error); skipped."
            [PSCustomObject] $result
            continue
        }

        $owner = Find-OgOwnerRepo -Tree $targetTree -RelPath $p.PathA
        if (-not $owner) { & $refuse "no initialised repo in '$ProjectRoot' holds '$($p.PathA)'; nothing was moved."; continue }
        $ownerLabel = if ($owner.Node.IsParent) { "the root ($(Split-Path $ProjectRoot -Leaf))" } else { "'$($owner.Node.Path)'" }
        if ((Invoke-Git -WorkingDirectory $owner.Node.AbsolutePath -Arguments 'symbolic-ref', '-q', 'HEAD').ExitCode -ne 0) {
            & $refuse "$ownerLabel, which would get the pin, is on a detached HEAD; nothing was moved. Put it on a branch first."
            continue
        }

        $st = Invoke-Git -WorkingDirectory $p.AbsolutePathA -Arguments 'status', '--porcelain', '--untracked-files=no'
        if ($st.ExitCode -ne 0) { & $refuse "git status failed in '$($p.PathA)': $($st.StdErr)"; continue }
        if (-not [string]::IsNullOrWhiteSpace($st.StdOut)) {
            & $refuse "'$($p.PathA)' has uncommitted tracked changes; nothing was moved for it."
            continue
        }

        $hasHere = { (Invoke-Git -WorkingDirectory $p.AbsolutePathA -Arguments 'rev-parse', '--verify', '--quiet', "$($p.ShaB)^{commit}").ExitCode -eq 0 }
        $needFetch = -not (& $hasHere)
        if ($needFetch) {
            if (-not (Test-OgRepoInitialised -AbsolutePath $p.AbsolutePathB)) {
                & $refuse "the commit is missing here and the source checkout '$($p.AbsolutePathB)' is not initialised to fetch it from; nothing was moved."
                continue
            }
            if ((Invoke-Git -WorkingDirectory $p.AbsolutePathB -Arguments 'rev-parse', '--verify', '--quiet', "$($p.ShaB)^{commit}").ExitCode -ne 0) {
                & $refuse "commit $($p.ShaB) is not in the source checkout '$($p.AbsolutePathB)' either; nothing was moved."
                continue
            }
        }

        $fromLabel = if ($p.ShaA) { $p.ShaA.Substring(0, 7) } else { '(none)' }
        $opDesc = "pin $fromLabel -> $($p.ShaB.Substring(0, 7)): fetch from '$($p.AbsolutePathB)' if needed, check out, stage (no commit)"
        if (-not $PSCmdlet.ShouldProcess("$($p.Repo) ($($p.PathA))", $opDesc)) {
            $result.Action = 'would-move'
            [PSCustomObject] $result
            continue
        }

        # --- acting ---
        if ($needFetch) {
            Write-Verbose "$($p.Repo): fetching from the local path '$($p.AbsolutePathB)'."
            $fetchHeads = Invoke-Git -WorkingDirectory $p.AbsolutePathA -Arguments '-c', 'protocol.file.allow=always',
                'fetch', '--no-tags', '--no-recurse-submodules', $p.AbsolutePathB, "+refs/heads/*:refs/remotes/$SourceName/*"
            if ($fetchHeads.ExitCode -ne 0) { & $refuse "fetch from '$($p.AbsolutePathB)' failed: $($fetchHeads.StdErr)"; continue }
            if (-not (& $hasHere)) {
                # No branch of the source checkout holds it (for example a detached HEAD): ask for the commit itself.
                $fetchSha = Invoke-Git -WorkingDirectory $p.AbsolutePathA -Arguments '-c', 'protocol.file.allow=always',
                    'fetch', '--no-tags', '--no-recurse-submodules', $p.AbsolutePathB, $p.ShaB
                if ($fetchSha.ExitCode -ne 0 -or -not (& $hasHere)) {
                    & $refuse "fetching commit $($p.ShaB) from '$($p.AbsolutePathB)' failed: $($fetchSha.StdErr)"
                    continue
                }
            }
        }

        $head = (Invoke-Git -WorkingDirectory $p.AbsolutePathA -Arguments 'rev-parse', 'HEAD').StdOut
        if ($head -ne $p.ShaB) {
            $co = Invoke-Git -WorkingDirectory $p.AbsolutePathA -Arguments 'checkout', '--quiet', '--detach', $p.ShaB
            if ($co.ExitCode -ne 0) { & $refuse "checking out $($p.ShaB) in '$($p.PathA)' failed: $($co.StdErr)"; continue }
        }

        $pin = @(Update-OgLibPin -Submodule $p.PathA -Sha $p.ShaB -ProjectRoot $ProjectRoot -WhatIf:$false -Confirm:$false)
        $action = if ($pin.Count) { "$($pin[0].Action)" } else { '' }
        if ($action -notin @('staged', 'no-change')) {
            & $refuse "Update-OgLibPin did not stage the pin (Action='$action')."
            continue
        }

        # 'moved' only when the commit is checked out and the parent pins it (staged, or already in its HEAD).
        $nowHead  = (Invoke-Git -WorkingDirectory $p.AbsolutePathA -Arguments 'rev-parse', 'HEAD').StdOut
        $inIndex  = (Invoke-Git -WorkingDirectory $owner.Node.AbsolutePath -Arguments 'rev-parse', '--verify', '--quiet', ":$($owner.RelToOwner)").StdOut
        $inParent = (Invoke-Git -WorkingDirectory $owner.Node.AbsolutePath -Arguments 'rev-parse', '--verify', '--quiet', "HEAD:$($owner.RelToOwner)").StdOut
        if ($nowHead -ne $p.ShaB -or ($inIndex -ne $p.ShaB -and $inParent -ne $p.ShaB)) {
            & $refuse ("the pin did not land: checkout HEAD $nowHead, $ownerLabel index $inIndex, HEAD $inParent " +
                "(expected $($p.ShaB)).")
            continue
        }
        $result.Action = 'moved'
        [PSCustomObject] $result
    }
}
