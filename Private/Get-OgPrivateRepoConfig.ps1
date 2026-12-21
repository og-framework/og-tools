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

function Read-OgPrivateRootFile {
    <#
    .SYNOPSIS
        Reads a private root's declaration, og-private.psd1 at the top of the tree root. Throws, naming
        the file, when it is not a valid declaration.

    .DESCRIPTION
        The file is a PowerShell data file with exactly these keys:

            @{
                SchemaVersion = 1
                PrivateRepos  = @(
                    'https://github.com/example-org/example-private-root.git'
                    'https://github.com/example-org/example-private-plugin.git'
                )
                DenyNames     = @('ExamplePrivatePlugin')
            }

        PrivateRepos takes the forms of the user list (ConvertTo-OgRepoKey), a local folder included;
        every entry is a non-empty string. DenyNames entries are non-empty strings without spaces around
        them and without duplicates (letter case ignored); they are only stored here.

    .PARAMETER Path
        The file.

    .OUTPUTS
        [pscustomobject] @{ Path; Keys; DenyNames } where Keys is a string[] of ConvertTo-OgRepoKey values.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path)

    try {
        $data = Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop
    } catch {
        throw "the declaration '$Path' could not be read: $($_.Exception.Message)"
    }
    $schema  = 'SchemaVersion', 'PrivateRepos', 'DenyNames'
    $unknown = @($data.Keys | Where-Object { $_ -notin $schema })
    if ($unknown.Count -gt 0) {
        throw "the declaration '$Path' has unknown key(s) $($unknown -join ', '); the keys are $($schema -join ', ')."
    }
    $missing = @($schema | Where-Object { -not $data.ContainsKey($_) })
    if ($missing.Count -gt 0) {
        throw "the declaration '$Path' has no $($missing -join ', ') key; the keys are $($schema -join ', ')."
    }
    if (-not ($data.SchemaVersion -is [int] -and $data.SchemaVersion -eq 1)) {
        throw "the declaration '$Path' has SchemaVersion '$($data.SchemaVersion)'; the only version is 1."
    }
    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in @($data.PrivateRepos)) {
        if ($entry -isnot [string] -or -not $entry.Trim()) {
            throw "the declaration '$Path' has a PrivateRepos entry that is not a non-empty string: '$entry'."
        }
        $keys.Add((ConvertTo-OgRepoKey $entry))
    }
    $deny = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in @($data.DenyNames)) {
        if ($entry -isnot [string] -or -not $entry.Trim()) {
            throw "the declaration '$Path' has a DenyNames entry that is not a non-empty string: '$entry'."
        }
        if ($entry -cne $entry.Trim()) {
            throw "the declaration '$Path' has a DenyNames entry with spaces around it: '$entry'."
        }
        if (-not $seen.Add($entry)) {
            throw "the declaration '$Path' names '$entry' twice in DenyNames."
        }
        $deny.Add($entry)
    }
    [pscustomobject]@{ Path = $Path; Keys = [string[]]$keys.ToArray(); DenyNames = [string[]]$deny.ToArray() }
}

function Get-OgPrivateRootConfig {
    <#
    .SYNOPSIS
        Decides whether the tree root is private, reads its declaration, refuses a private list below
        the root, and merges the declaration with the user list. Throws on every refusal, naming the
        file and the rule.

    .DESCRIPTION
        The root is private when any of these holds:
          (a) og-private.psd1 is at its top;
          (b) its origin URL, or its folder when it has none, is on the user list;
          (c) its HEAD tracks og-private.psd1.
        A private root needs a readable declaration (Read-OgPrivateRootFile) whose PrivateRepos lists
        the root itself, so a stray file cannot quietly make a public tree private. An og-private.psd1
        in any submodule's working tree (at its top, or tracked or untracked and not ignored below it)
        is refused whatever the root is: a private list must never sit in a public repo.

        A repo is private when its key is on the user list or in the declaration. A public root (no
        rule holds) gets the user list alone, as in 1.10.0.

    .PARAMETER TreeRoot
        The outermost superproject's folder.

    .PARAMETER Tree
        Resolve-OgRepoTree's nodes for TreeRoot (the submodules searched for a stray file).

    .PARAMETER UserConfig
        Get-OgPrivateRepoConfig's result.

    .OUTPUTS
        [pscustomobject] @{ Path; Exists; Keys; RootPrivate; RootFile; RootRules; DenyNames }. Path and
        Exists describe the user list, Keys is the merged list.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $TreeRoot,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Tree,
        [Parameter(Mandatory)] $UserConfig
    )

    $fileName = 'og-private.psd1'

    $stray = [System.Collections.Generic.List[string]]::new()
    foreach ($node in $Tree) {
        if ($node.IsParent -or -not (Test-OgRepoInitialised -AbsolutePath $node.AbsolutePath)) { continue }
        $found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $atTop = Join-Path $node.AbsolutePath $fileName
        if (Test-Path -LiteralPath $atTop) { [void]$found.Add([System.IO.Path]::GetFullPath($atTop)) }
        $listed = Invoke-Git -WorkingDirectory $node.AbsolutePath -Arguments 'ls-files', '--cached', '--others',
            '--exclude-standard', '--', ":(glob)**/$fileName"
        if ($listed.ExitCode -eq 0 -and $listed.StdOut) {
            foreach ($rel in ($listed.StdOut -split "`n")) {
                $rel = $rel.Trim().Trim('"')
                if ($rel) { [void]$found.Add([System.IO.Path]::GetFullPath((Join-Path $node.AbsolutePath $rel))) }
            }
        }
        foreach ($f in $found) { $stray.Add($f) }
    }
    if ($stray.Count -gt 0) {
        throw "a private-repo declaration ($fileName) sits below the tree root '$TreeRoot', in a submodule: " +
            "$($stray -join ', '). A private list must never be in a public repo; only the root's top may hold it. " +
            "Remove it (and unstage it) there."
    }

    $file   = Join-Path $TreeRoot $fileName
    $origin = Invoke-Git -WorkingDirectory $TreeRoot -Arguments 'remote', 'get-url', 'origin'
    $rootNode = [pscustomobject]@{
        RemoteUrl    = if ($origin.ExitCode -eq 0) { $origin.StdOut } else { '' }
        AbsolutePath = $TreeRoot
    }
    $rules = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $file -PathType Leaf) { $rules.Add("rule (a): $fileName is at the root's top") }
    if (Test-OgRepoPrivate -Node $rootNode -Config $UserConfig) {
        $rules.Add("rule (b): the root is on the private-repo list '$($UserConfig.Path)'")
    }
    $top = Invoke-Git -WorkingDirectory $TreeRoot -Arguments 'ls-tree', '--name-only', 'HEAD'
    $trackedName = if ($top.ExitCode -eq 0 -and $top.StdOut) {
        @($top.StdOut -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ieq $fileName })[0]
    }
    if ($trackedName) { $rules.Add("rule (c): the root's HEAD tracks $trackedName") }

    if ($rules.Count -eq 0) {
        return [pscustomobject]@{
            Path = $UserConfig.Path; Exists = $UserConfig.Exists; Keys = [string[]]@($UserConfig.Keys)
            RootPrivate = $false; RootFile = $file; RootRules = [string[]]@(); DenyNames = [string[]]@()
        }
    }

    $why = "the tree root '$TreeRoot' is private ($($rules -join '; '))"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        $hint = if ($trackedName) { "Restore it (git checkout -- $trackedName)." }
            else { "Write it: see README.md, 'Private repos and a private parent', 'The private root declares itself'." }
        throw "$why, but its declaration '$file' is missing. $hint"
    }
    try {
        $declaration = Read-OgPrivateRootFile -Path $file
    } catch {
        throw "$why, and $($_.Exception.Message)"
    }
    if (-not (Test-OgRepoPrivate -Node $rootNode -Config ([pscustomobject]@{ Keys = $declaration.Keys }))) {
        $self = if ($rootNode.RemoteUrl) { "its origin '$($rootNode.RemoteUrl)'" } else { "its folder '$TreeRoot'" }
        throw "$why, but its declaration '$file' does not list the root itself ($self) in PrivateRepos. A " +
            "private root declares itself; a public tree must not hold $fileName."
    }

    $merged = [System.Collections.Generic.List[string]]::new()
    foreach ($k in @($UserConfig.Keys) + @($declaration.Keys)) { if ($k -and -not $merged.Contains($k)) { $merged.Add($k) } }
    [pscustomobject]@{
        Path = $UserConfig.Path; Exists = $UserConfig.Exists; Keys = [string[]]$merged.ToArray()
        RootPrivate = $true; RootFile = $file; RootRules = [string[]]$rules.ToArray(); DenyNames = $declaration.DenyNames
    }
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
