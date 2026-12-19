# SPDX-License-Identifier: MPL-2.0
# Two superprojects that share repos, for the cross-tree pin tests. Dot-source after OgGitTestHelpers.ps1.
# Every repo lives under $TestDrive; every remote is a local bare repo there.

# Builds, on local remotes, two superprojects that mount the same two repos at different paths:
#   superA                                superB
#     Plugins/Shell  -> shell.git           extern/lib    -> lib.git
#       Source/lib   -> lib.git             extern/other  -> other.git
#     extern-a/other -> other.git
# Both pin lib and other to the same commits (their remotes' main). Returns
# @{ Root; Remotes; A; B; ShellA; LibA; LibB; OtherA; OtherB; LibPin; OtherPin } (absolute paths, full SHAs).
function New-TestSharedPinProjects {
    $root    = New-TestDir 'shared'
    $remotes = Join-Path $root 'remotes'
    New-Item -ItemType Directory -Path $remotes | Out-Null

    $libUrl    = New-TestRemote -Root $remotes -Name 'lib'
    $otherUrl  = New-TestRemote -Root $remotes -Name 'other'
    $shellUrl  = New-TestRemote -Root $remotes -Name 'shell'
    $superAUrl = New-TestRemote -Root $remotes -Name 'superA'
    $superBUrl = New-TestRemote -Root $remotes -Name 'superB'

    $seed = Join-Path $root 'seed-shell'
    Invoke-TestGit $root clone -q $shellUrl $seed | Out-Null
    Invoke-TestGit $seed submodule add -q -- $libUrl Source/lib | Out-Null
    Invoke-TestGit $seed commit -q -m 'add lib' | Out-Null
    Invoke-TestGit $seed push -q origin main | Out-Null
    Remove-Item -LiteralPath $seed -Recurse -Force

    $seed = Join-Path $root 'seed-superA'
    Invoke-TestGit $root clone -q $superAUrl $seed | Out-Null
    Invoke-TestGit $seed submodule add -q -- $shellUrl Plugins/Shell | Out-Null
    Invoke-TestGit $seed submodule add -q -- $otherUrl extern-a/other | Out-Null
    Invoke-TestGit $seed commit -q -m 'add shell and other' | Out-Null
    Invoke-TestGit $seed push -q origin main | Out-Null
    Remove-Item -LiteralPath $seed -Recurse -Force

    $seed = Join-Path $root 'seed-superB'
    Invoke-TestGit $root clone -q $superBUrl $seed | Out-Null
    Invoke-TestGit $seed submodule add -q -- $libUrl extern/lib | Out-Null
    Invoke-TestGit $seed submodule add -q -- $otherUrl extern/other | Out-Null
    Invoke-TestGit $seed commit -q -m 'add lib and other' | Out-Null
    Invoke-TestGit $seed push -q origin main | Out-Null
    Remove-Item -LiteralPath $seed -Recurse -Force

    $a = Join-Path $root 'superA'
    $b = Join-Path $root 'superB'
    Invoke-TestGit $root clone -q --recurse-submodules $superAUrl $a | Out-Null
    Invoke-TestGit $root clone -q --recurse-submodules $superBUrl $b | Out-Null

    $libA = Join-Path $a 'Plugins/Shell/Source/lib'
    @{
        Root     = $root
        Remotes  = $remotes
        A        = $a
        B        = $b
        ShellA   = Join-Path $a 'Plugins/Shell'
        LibA     = $libA
        LibB     = Join-Path $b 'extern/lib'
        OtherA   = Join-Path $a 'extern-a/other'
        OtherB   = Join-Path $b 'extern/other'
        LibPin   = Invoke-TestGit $libA rev-parse HEAD
        OtherPin = Invoke-TestGit (Join-Path $a 'extern-a/other') rev-parse HEAD
    }
}

# Commits a new lib commit in superA's lib checkout and, unless told to stop earlier, commits the pin
# in the shell and the shell's pin in superA's root. -OnBranch commits on a branch 'work' instead of
# the detached HEAD a recursive clone leaves. Nothing is pushed: the commit exists only in superA's
# checkout. Returns the new lib commit (full SHA).
function Add-TestLibAdvance {
    param(
        [Parameter(Mandatory)] [hashtable] $Fx,
        [ValidateSet('root', 'shell', 'none')] [string] $CommitUpTo = 'root',
        [switch] $OnBranch
    )
    if ($OnBranch) { Invoke-TestGit $Fx.LibA checkout -q -b work | Out-Null }
    Add-TestCommit -Dir $Fx.LibA -File 'advance.txt' -Message 'lib advance'
    $sha = Invoke-TestGit $Fx.LibA rev-parse HEAD
    if ($CommitUpTo -in @('shell', 'root')) {
        Invoke-TestGit $Fx.ShellA add -- Source/lib | Out-Null
        Invoke-TestGit $Fx.ShellA commit -q -m 'pin lib' | Out-Null
    }
    if ($CommitUpTo -eq 'root') {
        Invoke-TestGit $Fx.A add -- Plugins/Shell | Out-Null
        Invoke-TestGit $Fx.A commit -q -m 'pin shell' | Out-Null
    }
    $sha
}
