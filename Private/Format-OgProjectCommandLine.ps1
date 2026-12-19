# SPDX-License-Identifier: MPL-2.0
function Format-OgProjectCommandLine {
    <#
    .SYNOPSIS
        Formats one og-project.psd1 command for a -WhatIf message and the console: the command line, its working folder,
        its environment changes and its log.

    .EXAMPLE
        Format-OgProjectCommandLine -FilePath cargo.exe -ArgumentList build, -p, app -WorkingDirectory C:\p -Environment @{ X = $null }
        # cargo.exe build -p app  [in: C:\p; unset X]

    .OUTPUTS
        [string]
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $FilePath,
        [string[]] $ArgumentList = @(),
        [string] $WorkingDirectory,
        [System.Collections.IDictionary] $Environment,
        [string] $LogPath
    )

    $line = (@(ConvertTo-OgQuotedArgument $FilePath) + @($ArgumentList | ForEach-Object { ConvertTo-OgQuotedArgument $_ })) -join ' '
    $notes = [System.Collections.Generic.List[string]]::new()
    if ($WorkingDirectory) { $notes.Add("in: $WorkingDirectory") }
    if ($Environment) {
        foreach ($name in $Environment.Keys) {
            if ($null -eq $Environment[$name]) { $notes.Add("unset $name") } else { $notes.Add("set $name=$($Environment[$name])") }
        }
    }
    if ($LogPath) { $notes.Add("log: $LogPath") }
    if ($notes.Count -eq 0) { return $line }
    "$line  [$($notes -join '; ')]"
}
