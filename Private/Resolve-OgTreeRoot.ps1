# SPDX-License-Identifier: MPL-2.0
function Get-OgOutermostSuperproject {
    <#
    .SYNOPSIS
        The working tree of the outermost repo that holds a directory: its own repo's top level,
        then each superproject above it, as long as there is one.

    .DESCRIPTION
        Runs 'git rev-parse --show-toplevel' in the directory, then repeats
        'git rev-parse --show-superproject-working-tree' from each top level until git names no
        superproject. Returns $null when the directory is not inside a git working tree.

        Returns [pscustomobject] @{ TopLevel; Outermost }: TopLevel is the repo the directory is in,
        Outermost the last superproject found (TopLevel itself when there is none). Both are full
        Windows paths as git reports them (through a junction, the real folder).

    .PARAMETER Directory
        An existing directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Directory
    )

    $top = Invoke-Git -WorkingDirectory $Directory -Arguments 'rev-parse', '--show-toplevel'
    if ($top.ExitCode -ne 0 -or -not $top.StdOut) { return $null }
    $topLevel = [System.IO.Path]::GetFullPath($top.StdOut)

    $outermost = $topLevel
    # A tree is a handful of levels deep; the bound only stops a cycle git should never report.
    for ($i = 0; $i -lt 32; $i++) {
        $super = Invoke-Git -WorkingDirectory $outermost -Arguments 'rev-parse', '--show-superproject-working-tree'
        if ($super.ExitCode -ne 0 -or -not $super.StdOut) { break }
        $outermost = [System.IO.Path]::GetFullPath($super.StdOut)
    }

    [pscustomobject]@{ TopLevel = $topLevel; Outermost = $outermost }
}

function Test-OgSamePath {
    <#
    .SYNOPSIS
        True when two Windows paths name the same folder (full paths, case-insensitive, trailing
        separators ignored).
    #>
    param([string] $A, [string] $B)
    $na = [System.IO.Path]::GetFullPath($A).TrimEnd('\', '/')
    $nb = [System.IO.Path]::GetFullPath($B).TrimEnd('\', '/')
    [string]::Equals($na, $nb, [System.StringComparison]::OrdinalIgnoreCase)
}

function Resolve-OgTreeRoot {
    <#
    .SYNOPSIS
        The tree root a tree command works on: the given -ProjectRoot, or by default the outermost
        superproject above the current directory. Warns when the root is below a superproject.

    .DESCRIPTION
        With -ProjectRoot empty (the caller's default):
          - outside any git working tree: the current directory, as before;
          - in a repo with no superproject above it: that repo's top level. When the current
            directory IS that top level, the current directory's own path string is returned
            unchanged (today's value);
          - in a submodule: the outermost superproject, with a warning that names it. A command
            run in a child used to stop at the child and leave every parent's pin behind
            (the private-parent trial, scenario D).
        With -KeepCurrentDirectory (Add-OgSubmodule, Remove-OgSubmodule, whose -Path is relative to
        the root): the current directory, as before, with the below-the-root warning when it is in a
        submodule.

        With -ProjectRoot given: that folder, resolved. When it is a submodule of another repo, a
        warning names the outermost superproject: the command stops at this folder, so the pins
        above it are left behind.

    .PARAMETER ProjectRoot
        The caller's -ProjectRoot; empty when the user did not give one.

    .PARAMETER KeepCurrentDirectory
        Default to the current directory instead of the outermost superproject.

    .PARAMETER CallerName
        The public cmdlet's name, for the warning.

    .OUTPUTS
        [string] the root folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string] $ProjectRoot,

        [switch] $KeepCurrentDirectory,

        [string] $CallerName = 'og-tools'
    )

    if ($ProjectRoot) {
        $root  = (Resolve-Path -LiteralPath $ProjectRoot).ProviderPath
        $chain = Get-OgOutermostSuperproject -Directory $root
        if ($chain -and -not (Test-OgSamePath $chain.TopLevel $chain.Outermost)) {
            Write-Warning ("${CallerName}: '$root' is a submodule of the tree rooted at '$($chain.Outermost)'. " +
                "This command stops at '$root', so the pins above it are left behind; run it from '$($chain.Outermost)' " +
                "(or without -ProjectRoot) to cover the whole tree.")
        }
        return $root
    }

    $here  = (Get-Location -PSProvider FileSystem).ProviderPath
    $chain = Get-OgOutermostSuperproject -Directory $here
    if (-not $chain) { return $here }

    $below = -not (Test-OgSamePath $chain.TopLevel $chain.Outermost)
    if ($KeepCurrentDirectory) {
        if ($below) {
            Write-Warning ("${CallerName}: '$here' is below the tree root '$($chain.Outermost)'; working in '$here' " +
                "as asked. Paths are relative to it, and the pins above it are left behind until the next " +
                "oggitcommit from the tree root.")
        }
        return $here
    }

    if ($below) {
        Write-Warning ("${CallerName}: '$here' is below the tree root '$($chain.Outermost)'; working on the whole tree " +
            "from '$($chain.Outermost)'. Pass -ProjectRoot to work on a part of it.")
        return $chain.Outermost
    }
    if (Test-OgSamePath $here $chain.TopLevel) { return $here }
    $chain.TopLevel
}
