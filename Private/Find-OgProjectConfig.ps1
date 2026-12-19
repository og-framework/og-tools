# SPDX-License-Identifier: MPL-2.0
function Find-OgProjectConfig {
    <#
    .SYNOPSIS
        Decides whether ogbuild and ogplaytest run an og-project.psd1 instead of their Unreal path, and returns its path.

    .DESCRIPTION
        Returns $null, meaning the Unreal path, when:
          - -ProjectFile is given (it names a .uproject);
          - the current directory holds any .uproject (one or several; the Unreal path reports several as today);
          - no og-project.psd1 is found.

        Otherwise it returns the first og-project.psd1 found in the current directory or a parent. The search stops after the
        first folder that holds a .git entry (the repository root, or a submodule's root), or at the filesystem root.

        A .uproject always wins over an og-project.psd1, so an Unreal project keeps its behaviour even if a project file is
        added beside it.

    .PARAMETER ProjectFile
        The caller's -ProjectFile value.

    .PARAMETER StartDirectory
        Where the search starts. Default: the current directory.

    .OUTPUTS
        [string] the absolute path of an og-project.psd1, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string] $ProjectFile,

        [string] $StartDirectory = (Get-Location).ProviderPath
    )

    if ($ProjectFile) { return $null }
    $uprojects = @(Get-ChildItem -LiteralPath $StartDirectory -Filter '*.uproject' -File -ErrorAction SilentlyContinue)
    if ($uprojects.Count -gt 0) { return $null }

    $dir = $StartDirectory
    while ($dir) {
        $candidate = Join-Path $dir 'og-project.psd1'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        if (Test-Path -LiteralPath (Join-Path $dir '.git')) { return $null }
        $dir = Split-Path -Parent $dir
    }
    $null
}
