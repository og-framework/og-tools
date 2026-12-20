# SPDX-License-Identifier: MPL-2.0
function Get-OgPluginSet {
    <#
    .SYNOPSIS
        The *.uplugin files a .uproject mounts: under its Plugins\ folder and under each of its
        AdditionalPluginDirectories, as paths relative to the project folder, sorted.

    .DESCRIPTION
        Walks each root as UnrealBuildTool does: a folder that holds a .uplugin is a plugin, and its
        subfolders are not searched; any other folder is searched further. Paths are relative to the
        project folder (an additional directory outside it gives '..\' paths), so the same tree reached
        through a junction gives the same set. A root that does not exist adds nothing.

    .PARAMETER ProjectPath
        The .uproject.

    .OUTPUTS
        [string[]]
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)] [string] $ProjectPath)

    $projectDir = Split-Path -Parent $ProjectPath
    $roots = [System.Collections.Generic.List[string]]::new()
    $roots.Add((Join-Path $projectDir 'Plugins'))
    try {
        $descriptor = Get-Content -LiteralPath $ProjectPath -Raw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "Invoke-OgUnrealBuild: '$ProjectPath' is not valid JSON: $($_.Exception.Message)"
    }
    if ($descriptor.PSObject.Properties['AdditionalPluginDirectories']) {
        foreach ($dir in @($descriptor.AdditionalPluginDirectories)) {
            if ($dir) { $roots.Add([System.IO.Path]::GetFullPath([string] $dir, $projectDir)) }
        }
    }

    $found = [System.Collections.Generic.List[string]]::new()
    $pending = [System.Collections.Generic.Stack[string]]::new()
    foreach ($root in $roots) {
        if ([System.IO.Directory]::Exists($root)) { $pending.Push($root) }
    }
    while ($pending.Count -gt 0) {
        $dir = $pending.Pop()
        $here = @([System.IO.Directory]::GetFiles($dir, '*.uplugin'))
        if ($here.Count -gt 0) {
            foreach ($f in $here) { $found.Add([System.IO.Path]::GetRelativePath($projectDir, $f)) }
            continue
        }
        foreach ($sub in [System.IO.Directory]::GetDirectories($dir)) {
            $name = [System.IO.Path]::GetFileName($sub)
            if ($name -eq '.git') { continue }
            $pending.Push($sub)
        }
    }
    $found | Sort-Object -Unique
}

function Get-OgPluginSetRecordPath {
    <#
    .SYNOPSIS
        Where the last build's plugin set is kept: <project>\Intermediate\OgTools\PluginSet.txt when git
        ignores that path (or the project is in no git repo), else a file under
        %LOCALAPPDATA%\og-tools\plugin-sets named by a hash of the .uproject's full path.

    .DESCRIPTION
        The record names every mounted plugin, private ones included, so it must never be committable
        in a public repo. 'git check-ignore' decides: exit 0 (ignored) or 128 (no repo) keep it beside
        the project; exit 1 (not ignored) moves it out of the repo.

    .PARAMETER ProjectPath
        The .uproject.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $ProjectPath)

    $projectDir = Split-Path -Parent $ProjectPath
    $relative   = 'Intermediate\OgTools\PluginSet.txt'
    $beside     = Join-Path $projectDir $relative
    try {
        $check = Invoke-Git -WorkingDirectory $projectDir -Arguments 'check-ignore', '-q', '--', $relative.Replace('\', '/')
    } catch {
        return $beside   # no git at all: no repo for the record to leak into
    }
    if ($check.ExitCode -ne 1) { return $beside }

    $key = [System.Text.Encoding]::UTF8.GetBytes([System.IO.Path]::GetFullPath($ProjectPath).ToLowerInvariant())
    $hash = [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($key)).Substring(0, 16).ToLowerInvariant()
    $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
    Join-Path $base "og-tools\plugin-sets\$([System.IO.Path]::GetFileNameWithoutExtension($ProjectPath))-$hash.txt"
}

function Update-OgPluginSetRecord {
    <#
    .SYNOPSIS
        ogbuild's plugin-set guard: touches the .uproject when the set of mounted *.uplugin files
        changed since the last build, so that UnrealBuildTool regenerates its makefile.

    .DESCRIPTION
        UnrealBuildTool reuses a target's makefile while no input it tracks is newer. A plugin that
        appears in an existing plugin folder (a submodule initialised under AdditionalPluginDirectories,
        for example) is not such an input: UBT says "Target is up to date" and the editor then fails with
        "Plugin '<Name>' failed to load because module '<Name>' could not be found" (the private-parent trial, T1).
        Touching the .uproject makes UBT regenerate the makefile ("(.uproject file is newer)").

        Compares Get-OgPluginSet with the record (Get-OgPluginSetRecordPath). When they differ, or there
        is no record yet, it sets the .uproject's last-write time to now, writes the new record and says
        so on the host. The file's content is unchanged. Under -WhatIf it only says what it would do.

    .PARAMETER ProjectPath
        The .uproject.

    .OUTPUTS
        None.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)] [string] $ProjectPath)

    $current = @(Get-OgPluginSet -ProjectPath $ProjectPath)
    $record  = Get-OgPluginSetRecordPath -ProjectPath $ProjectPath
    $hadRecord = Test-Path -LiteralPath $record -PathType Leaf
    $previous = if ($hadRecord) {
        @(Get-Content -LiteralPath $record | Where-Object { $_ -and -not $_.StartsWith('#') })
    } else { @() }

    $added   = @($current  | Where-Object { $previous -notcontains $_ })
    $removed = @($previous | Where-Object { $current  -notcontains $_ })
    if ($hadRecord -and $added.Count -eq 0 -and $removed.Count -eq 0) { return }

    $why = if (-not $hadRecord) {
        'no record of the plugin set of the last build'
    } else {
        $parts = @()
        if ($added.Count)   { $parts += "added: $($added -join ', ')" }
        if ($removed.Count) { $parts += "removed: $($removed -join ', ')" }
        "the plugin set changed since the last build ($($parts -join '; '))"
    }
    if (-not $PSCmdlet.ShouldProcess($ProjectPath, "touch ($why)")) { return }

    (Get-Item -LiteralPath $ProjectPath).LastWriteTime = Get-Date
    [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $record))
    $lines = @("# og-tools ogbuild plugin set of $ProjectPath (paths relative to its folder)") + $current
    Set-Content -LiteralPath $record -Value $lines -Encoding utf8
    Write-Host "ogbuild: $why; touched $(Split-Path -Leaf $ProjectPath) so UnrealBuildTool regenerates its makefile. Record: $record"
}
