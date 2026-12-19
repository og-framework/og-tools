# SPDX-License-Identifier: MPL-2.0
function Resolve-OgProjectCommand {
    <#
    .SYNOPSIS
        Checks an og-project.psd1 entry's working folder and resolves its command or executable to an absolute path.

    .DESCRIPTION
        - The working folder must exist.
        - A command with a folder in it ('target\debug\app.exe', 'C:\tools\x.exe') resolves against the working folder and
          must exist.
        - A bare name ('cargo', 'app.exe') is taken from the working folder when a file of that name is there, and otherwise
          from PATH (an application, not a function or an alias).

        Every error names the file and the entry's key, so a malformed project file is easy to fix.

    .PARAMETER Command
        The command or executable, as written in the file.

    .PARAMETER WorkingDirectory
        The entry's absolute working folder.

    .PARAMETER Where
        The entry's key path, for example 'Build.Steps[0]'.

    .PARAMETER Key
        The command's key name: 'Command' or 'Executable'.

    .PARAMETER ConfigPath
        The og-project.psd1, for errors.

    .PARAMETER Hint
        A sentence appended to the error for a missing command, for example 'Build it first (ogbuild).'

    .OUTPUTS
        [string] the absolute path of the command.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Command,
        [Parameter(Mandatory)] [string] $WorkingDirectory,
        [Parameter(Mandatory)] [string] $Where,
        [Parameter(Mandatory)] [string] $Key,
        [Parameter(Mandatory)] [string] $ConfigPath,
        [string] $Hint = ''
    )

    $prefix = "og-project '$ConfigPath'"
    if (-not (Test-Path -LiteralPath $WorkingDirectory -PathType Container)) {
        throw "${prefix}: '$Where.WorkingDirectory' '$WorkingDirectory' does not exist."
    }
    $suffix = if ($Hint) { " $Hint" } else { '' }

    $hasFolder = [System.IO.Path]::IsPathRooted($Command) -or $Command.IndexOfAny([char[]]'\/') -ge 0
    $local = [System.IO.Path]::GetFullPath($Command, $WorkingDirectory)
    if ($hasFolder) {
        if (-not (Test-Path -LiteralPath $local -PathType Leaf)) {
            throw "${prefix}: '$Where.$Key' '$Command' does not exist ('$local').$suffix"
        }
        return $local
    }
    if (Test-Path -LiteralPath $local -PathType Leaf) { return $local }
    $found = Get-Command -Name $Command -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $found) {
        throw "${prefix}: '$Where.$Key' '$Command' is neither in '$WorkingDirectory' nor on PATH.$suffix"
    }
    $found.Source
}
