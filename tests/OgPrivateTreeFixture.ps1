# SPDX-License-Identifier: MPL-2.0
# A tree with private and public repos for the private-repo rules (og-tools 1.9.0). Dot-source after
# OgGitTestHelpers.ps1, inside a BeforeAll block. Every repo and remote lives under $TestDrive.
#
#   top                      PRIVATE  (the private parent)
#   +- pub                   public   (like og-brawler-bevy)
#   |  +- extern/net         PRIVATE  (like og-net inside a public repo)
#   |  \- libs/core          public   (like og-brawler)
#   \- Extensions/ext        PRIVATE  (like the private presenter plugin)
#
# Which repos are private is not in any repo: Set-TestPrivateList writes a private-repo list file
# and points $env:OG_TOOLS_PRIVATE_REPOS at it.

<#
.SYNOPSIS
    Builds the tree above on local bare remotes and returns a recursive working clone of top, every
    submodule on 'main'.
.OUTPUTS
    @{ Root; Remotes; Project; Pub; Net; Core; Ext; Url = @{ top; pub; net; core; ext } }
#>
function New-TestPrivateTree {
    $root    = New-TestDir 'ptree'
    $remotes = Join-Path $root 'remotes'
    New-Item -ItemType Directory -Path $remotes | Out-Null
    $url = @{}
    foreach ($name in 'net', 'core', 'ext', 'pub', 'top') { $url[$name] = New-TestRemote -Root $remotes -Name $name }

    $seed = Join-Path $root 'seed-pub'
    Invoke-TestGit $root clone -q $url.pub $seed | Out-Null
    Invoke-TestGit $seed submodule add -q -- $url.net extern/net | Out-Null
    Invoke-TestGit $seed submodule add -q -- $url.core libs/core | Out-Null
    Invoke-TestGit $seed commit -q -m 'add net and core' | Out-Null
    Invoke-TestGit $seed push -q origin main | Out-Null
    Remove-Item -LiteralPath $seed -Recurse -Force

    $seed = Join-Path $root 'seed-top'
    Invoke-TestGit $root clone -q $url.top $seed | Out-Null
    Invoke-TestGit $seed submodule add -q -- $url.pub pub | Out-Null
    Invoke-TestGit $seed submodule add -q -- $url.ext Extensions/ext | Out-Null
    Invoke-TestGit $seed commit -q -m 'add pub and ext' | Out-Null
    Invoke-TestGit $seed push -q origin main | Out-Null
    Remove-Item -LiteralPath $seed -Recurse -Force

    $project = Join-Path $root 'project'
    Invoke-TestGit $root clone -q --recurse-submodules $url.top $project | Out-Null
    Invoke-TestGit $project submodule foreach -q --recursive 'git checkout -q main' | Out-Null

    @{
        Root    = $root
        Remotes = $remotes
        Project = $project
        Pub     = Join-Path $project 'pub'
        Net     = Join-Path $project 'pub\extern\net'
        Core    = Join-Path $project 'pub\libs\core'
        Ext     = Join-Path $project 'Extensions\ext'
        Url     = $url
    }
}

<#
.SYNOPSIS
    Writes a private-repo list naming the given entries and points $env:OG_TOOLS_PRIVATE_REPOS at it.
    Restore with Clear-TestPrivateList.
.PARAMETER Entry
    The PrivateRepos entries, written as given.
.PARAMETER Text
    The whole file instead (for a malformed list).
#>
function Set-TestPrivateList {
    param([string[]] $Entry = @(), [string] $Text)
    $path = Join-Path $TestDrive ('private-repos-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8) + '.psd1')
    if (-not $PSBoundParameters.ContainsKey('Text')) {
        $quoted = @($Entry | ForEach-Object { "        '" + $_.Replace("'", "''") + "'" })
        $Text = (@('@{', '    PrivateRepos = @(') + $quoted + @('    )', '}')) -join "`n"
    }
    Set-Content -LiteralPath $path -Value $Text
    if (-not (Test-Path variable:global:OgTestPrivateListSaved)) { $global:OgTestPrivateListSaved = $env:OG_TOOLS_PRIVATE_REPOS }
    $env:OG_TOOLS_PRIVATE_REPOS = $path
    $path
}

# Points $env:OG_TOOLS_PRIVATE_REPOS at a file that does not exist: no private repos configured.
function Set-TestNoPrivateList {
    if (-not (Test-Path variable:global:OgTestPrivateListSaved)) { $global:OgTestPrivateListSaved = $env:OG_TOOLS_PRIVATE_REPOS }
    $env:OG_TOOLS_PRIVATE_REPOS = Join-Path $TestDrive 'no-such-private-repos.psd1'
}

function Clear-TestPrivateList {
    if (-not (Test-Path variable:global:OgTestPrivateListSaved)) { return }
    if ($null -eq $global:OgTestPrivateListSaved) { Remove-Item env:OG_TOOLS_PRIVATE_REPOS -ErrorAction SilentlyContinue }
    else { $env:OG_TOOLS_PRIVATE_REPOS = $global:OgTestPrivateListSaved }
    Remove-Variable -Name OgTestPrivateListSaved -Scope Global
}

# HEAD of a repo, full sha.
function Get-TestHead { param([string] $Dir) Invoke-TestGit $Dir rev-parse HEAD }

# The last commit's message.
function Get-TestLastMessage { param([string] $Dir) Invoke-TestGit $Dir log -1 --format=%B }

# Every commit message of a repo's HEAD history, one string.
function Get-TestAllMessages { param([string] $Dir) Invoke-TestGit $Dir log --format=%B }

# Writes a new file in a repo and stages it there.
function Add-TestStagedChange {
    param([string] $Dir, [string] $File = ('f-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 6) + '.txt'))
    Set-Content -LiteralPath (Join-Path $Dir $File) -Value ([System.Guid]::NewGuid().ToString('N'))
    Invoke-TestGit $Dir add -- $File | Out-Null
}
