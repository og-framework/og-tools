# SPDX-License-Identifier: MPL-2.0
function Get-OgCanonicalOwner {
    <#
    .SYNOPSIS
        The GitHub owners whose repos count as canonical origins: $env:OG_TOOLS_CANONICAL_OWNERS when
        set, else the built-in list og-framework, og-brawler.

    .DESCRIPTION
        The one source of the canonical owners for Get-OgRepoStatus (RemoteOk) and
        Test-OgPinConsistency. Both built-in owners are public organizations, so naming them here
        leaks nothing.

        $env:OG_TOOLS_CANONICAL_OWNERS is a comma-separated list of owners that replaces the built-in
        list (tests use it). Whitespace around each entry is trimmed. An empty entry, or one that is
        not a GitHub owner name (letters, digits and single hyphens, not starting or ending with a
        hyphen, at most 39 characters), throws an error naming the variable, so a typo never makes
        every origin fail or pass silently.

    .OUTPUTS
        [string[]] the owners, in the order given.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    if (-not $env:OG_TOOLS_CANONICAL_OWNERS) { return [string[]]@('og-framework', 'og-brawler') }
    $owners = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in ($env:OG_TOOLS_CANONICAL_OWNERS -split ',')) {
        $owner = $entry.Trim()
        if ($owner -notmatch '^[A-Za-z0-9](?:-?[A-Za-z0-9])*$' -or $owner.Length -gt 39) {
            throw "og-tools: `$env:OG_TOOLS_CANONICAL_OWNERS ('$env:OG_TOOLS_CANONICAL_OWNERS') has an entry that is not a GitHub owner name: '$owner'. Give a comma-separated list of owners, for example 'og-framework,og-brawler', or remove the variable to use that built-in list."
        }
        $owners.Add($owner)
    }
    [string[]]$owners.ToArray()
}

function Test-OgCanonicalRemoteUrl {
    <#
    .SYNOPSIS
        True when a remote URL is a canonical origin: exactly https://github.com/<owner>/<repo>.git,
        with <owner> one of the canonical owners (Get-OgCanonicalOwner), compared case-insensitively.

    .DESCRIPTION
        The form is strict: https, the host github.com, one owner segment, one repo segment ending in
        '.git'. An ssh or scp URL, a URL without '.git', a deeper path or a local path is not canonical
        (a local path is what a temp local remote leaves behind).

    .PARAMETER Url
        The remote URL (for example 'git remote get-url origin').

    .PARAMETER Owner
        The canonical owners; defaults to Get-OgCanonicalOwner. Pass it to read the list once for many
        URLs.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()] [string] $Url,
        [string[]] $Owner = (Get-OgCanonicalOwner)
    )
    if ($Url -notmatch '^https://github\.com/(?<owner>[^/]+)/[^/]+\.git$') { return $false }
    if ($Owner -notcontains $Matches['owner']) { return $false }
    $true
}
