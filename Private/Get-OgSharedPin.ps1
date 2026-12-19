# SPDX-License-Identifier: MPL-2.0
function Get-OgRepoKey {
    <#
    .SYNOPSIS
        The name that identifies a repo across superprojects: the last segment of its remote
        URL without '.git', lower-cased; the node's path basename when it has no URL.
    .DESCRIPTION
        Two superprojects may mount the same repo at different paths (for example
        Plugins/OGSimulation/Source/OGNet/og-net and extern/og-net), so the path cannot
        identify it. The remote URL can: both clone the same origin.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object] $Node
    )
    $url = "$($Node.RemoteUrl)".Trim().TrimEnd('/', '\')
    $leaf = if ($url) { ($url -split '[/\\:]')[-1] } else { '' }
    if ($leaf.EndsWith('.git', [System.StringComparison]::OrdinalIgnoreCase)) { $leaf = $leaf.Substring(0, $leaf.Length - 4) }
    if (-not $leaf) { $leaf = $Node.Name }
    $leaf.ToLowerInvariant()
}

function Get-OgCommittedPin {
    <#
    .SYNOPSIS
        The commit a project's COMMITTED state pins a submodule to (full SHA), or $null.
    .DESCRIPTION
        Follows the chain of commits from the project root's HEAD: the root's HEAD pins its
        direct submodules, the commit pinned for a submodule pins that submodule's own
        submodules, and so on. Checkouts, the index and uncommitted pin bumps are never read,
        so a parent whose checkout sits on another commit than its pin does not change the
        answer. Each step is 'git rev-parse <commit>:<path>' in the parent's checkout, which
        must hold the parent's pinned commit ($null otherwise).
    .PARAMETER Tree
        The Resolve-OgRepoTree result the node belongs to.
    .PARAMETER Node
        The submodule node.
    .PARAMETER Cache
        A hashtable shared across calls for one tree: project-relative path -> pin.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [object[]] $Tree,
        [Parameter(Mandatory)] [object] $Node,
        [Parameter(Mandatory)] [hashtable] $Cache
    )
    if ($Node.IsParent) { return $null }
    $path = $Node.Path.Replace('\', '/')
    if ($Cache.ContainsKey($path)) { return $Cache[$path] }

    # The immediate parent: the deepest other node whose path contains this one.
    $parent = $null
    $parentDepth = -1
    foreach ($candidate in $Tree) {
        $cp = $candidate.Path.Replace('\', '/')
        if ($cp -eq $path) { continue }
        $depth = if ($cp -eq '') { 0 } else { ($cp -split '/').Count }
        $contains = ($cp -eq '') -or $path.StartsWith($cp + '/', [System.StringComparison]::OrdinalIgnoreCase)
        if ($contains -and $depth -gt $parentDepth) { $parent = $candidate; $parentDepth = $depth }
    }

    $pin = $null
    if ($parent -and (Test-OgRepoInitialised -AbsolutePath $parent.AbsolutePath)) {
        $parentCommit = if ($parent.IsParent) { 'HEAD' } else { Get-OgCommittedPin -Tree $Tree -Node $parent -Cache $Cache }
        if ($parentCommit) {
            $parentPath = $parent.Path.Replace('\', '/')
            $relInParent = if ($parentPath -eq '') { $path } else { $path.Substring($parentPath.Length + 1) }
            $r = Invoke-Git -WorkingDirectory $parent.AbsolutePath -Arguments 'rev-parse', '--verify', '--quiet', "${parentCommit}:$relInParent"
            if ($r.ExitCode -eq 0 -and $r.StdOut -match '^[0-9a-f]{40}$') { $pin = $r.StdOut }
        }
    }
    $Cache[$path] = $pin
    $pin
}

function Get-OgSharedPin {
    <#
    .SYNOPSIS
        Pairs the repos two superprojects share and reports each one's committed pin in both.
    .DESCRIPTION
        A repo is shared when both trees hold a submodule with the same Get-OgRepoKey (its
        remote URL's repo name). The superprojects' own root repos are never compared. A repo
        mounted at two paths in one tree is paired with each of its paths in the other.
        Read-only: 'git remote get-url' (through Resolve-OgRepoTree) and 'git rev-parse'.
    .PARAMETER ProjectRoot
        The first superproject (side A).
    .PARAMETER CompareRoot
        The second superproject (side B).
    .OUTPUTS
        PSCustomObject, one per shared pair, sorted by Repo then PathA:
          Repo, PathA, ShaA, AbsolutePathA, PathB, ShaB, AbsolutePathB,
          State ('equal'|'differ'|'no-pin')
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ProjectRoot,
        [Parameter(Mandatory)] [string] $CompareRoot
    )
    $treeA = @(Resolve-OgRepoTree -ProjectRoot $ProjectRoot)
    $treeB = @(Resolve-OgRepoTree -ProjectRoot $CompareRoot)
    $cacheA = @{}
    $cacheB = @{}

    $byKeyB = @{}
    foreach ($nb in $treeB) {
        if ($nb.IsParent) { continue }
        $k = Get-OgRepoKey -Node $nb
        if (-not $byKeyB.ContainsKey($k)) { $byKeyB[$k] = [System.Collections.Generic.List[object]]::new() }
        $byKeyB[$k].Add($nb)
    }

    $rows = foreach ($na in $treeA) {
        if ($na.IsParent) { continue }
        $k = Get-OgRepoKey -Node $na
        if (-not $byKeyB.ContainsKey($k)) { continue }
        $shaA = Get-OgCommittedPin -Tree $treeA -Node $na -Cache $cacheA
        foreach ($nb in $byKeyB[$k]) {
            $shaB = Get-OgCommittedPin -Tree $treeB -Node $nb -Cache $cacheB
            $state = if (-not $shaA -or -not $shaB) { 'no-pin' } elseif ($shaA -eq $shaB) { 'equal' } else { 'differ' }
            [PSCustomObject]@{
                Repo          = $k
                PathA         = $na.Path
                ShaA          = $shaA
                AbsolutePathA = $na.AbsolutePath
                PathB         = $nb.Path
                ShaB          = $shaB
                AbsolutePathB = $nb.AbsolutePath
                State         = $state
            }
        }
    }
    @($rows | Sort-Object Repo, PathA)
}
