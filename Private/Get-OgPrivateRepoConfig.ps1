# SPDX-License-Identifier: MPL-2.0
function Get-OgPrivateRepoConfigPath {
    <#
    .SYNOPSIS
        Where the private-repo list is read from: $env:OG_TOOLS_PRIVATE_REPOS when set, else
        $env:USERPROFILE\.og-tools\private-repos.psd1.

    .DESCRIPTION
        The list lives outside every repo on purpose: a public repo must never name a private one.
        The environment variable exists for tests and for a second list; the README documents both.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($env:OG_TOOLS_PRIVATE_REPOS) { return $env:OG_TOOLS_PRIVATE_REPOS }
    $userHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { [Environment]::GetFolderPath('UserProfile') }
    Join-Path $userHome '.og-tools\private-repos.psd1'
}

function ConvertTo-OgRepoKey {
    <#
    .SYNOPSIS
        One comparable form of a remote URL or a local folder, so that the https, ssh and scp forms of
        one GitHub repo, with or without '.git', and a local path in any case or slash style, compare
        equal.

    .DESCRIPTION
        Lower case; '\' becomes '/'; a 'scheme://' prefix and a 'user@' (or 'user:password@') prefix are
        dropped; in a URL with a scheme, a ':port' after the host is dropped (ssh://git@host:22/o/r);
        the scp form 'host:owner/repo' becomes 'host/owner/repo' (a drive letter 'c:/' is kept; scp has
        no port, so 'host:22/o/r' keeps '22' as a path segment); a trailing '/' and '.git' are dropped.
        So https://github.com/og-framework/og-net.git,
        git@github.com:og-framework/og-net and ssh://git@github.com/og-framework/og-net.git all give
        'github.com/og-framework/og-net', and ssh://git@example.com:22/owner/repo gives
        'example.com/owner/repo'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()] [string] $Value)
    if (-not $Value) { return '' }
    $k = $Value.Trim().ToLowerInvariant().Replace('\', '/')
    $hasScheme = $k -match '^[a-z][a-z0-9+.-]*://'
    $k = $k -replace '^[a-z][a-z0-9+.-]*://', ''
    $k = $k -replace '^[^/@]+@', ''
    if ($hasScheme) { $k = $k -replace '^([^/:]+):\d+(?=/|$)', '$1' }
    if ($k -notmatch '^[a-z]:/') { $k = $k -replace '^([^/:]+):(?!/)', '$1/' }
    $k = $k.TrimEnd('/')
    if ($k.EndsWith('.git')) { $k = $k.Substring(0, $k.Length - 4) }
    $k.TrimEnd('/')
}

function Get-OgPrivateRepoConfig {
    <#
    .SYNOPSIS
        Reads the private-repo list (Get-OgPrivateRepoConfigPath). Throws when the file exists but is
        not a valid list, so that a typo never makes a private repo public.

    .DESCRIPTION
        The file is a PowerShell data file:

            @{
                PrivateRepos = @(
                    'https://github.com/og-framework/og-net.git'
                )
            }

        PrivateRepos holds remote URLs (any of the forms ConvertTo-OgRepoKey equates) or, for a repo
        with no remote yet, its local folder. No other key is allowed.

    .OUTPUTS
        [pscustomobject] @{ Path; Exists; Keys } where Keys is a string[] of ConvertTo-OgRepoKey
        values (empty when the file does not exist).
    #>
    [CmdletBinding()]
    param()

    $path = Get-OgPrivateRepoConfigPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [pscustomobject]@{ Path = $path; Exists = $false; Keys = [string[]]@() }
    }

    try {
        $data = Import-PowerShellDataFile -LiteralPath $path -ErrorAction Stop
    } catch {
        throw "og-tools: the private-repo list '$path' could not be read: $($_.Exception.Message)"
    }
    $unknown = @($data.Keys | Where-Object { $_ -ne 'PrivateRepos' })
    if ($unknown.Count -gt 0) {
        throw "og-tools: the private-repo list '$path' has unknown key(s) $($unknown -join ', '); the only key is PrivateRepos."
    }
    if (-not $data.ContainsKey('PrivateRepos')) {
        throw "og-tools: the private-repo list '$path' has no PrivateRepos key."
    }
    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in @($data.PrivateRepos)) {
        if ($entry -isnot [string] -or -not $entry.Trim()) {
            throw "og-tools: the private-repo list '$path' has an entry that is not a non-empty string: '$entry'."
        }
        $keys.Add((ConvertTo-OgRepoKey $entry))
    }
    [pscustomobject]@{ Path = $path; Exists = $true; Keys = [string[]]$keys.ToArray() }
}

function Test-OgRepoPrivate {
    <#
    .SYNOPSIS
        True when a tree node (Resolve-OgRepoTree) is on the private-repo list, by its remote URL or by
        its folder.

    .PARAMETER Node
        A Resolve-OgRepoTree node (RemoteUrl, AbsolutePath).

    .PARAMETER Config
        Get-OgPrivateRepoConfig's result.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] $Node,
        [Parameter(Mandatory)] $Config
    )
    if ($Config.Keys.Count -eq 0) { return $false }
    $byUrl  = if ($Node.RemoteUrl) { ConvertTo-OgRepoKey $Node.RemoteUrl } else { '' }
    $byPath = ConvertTo-OgRepoKey $Node.AbsolutePath
    ($byUrl -and $Config.Keys -contains $byUrl) -or ($Config.Keys -contains $byPath)
}
