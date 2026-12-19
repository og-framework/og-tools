# SPDX-License-Identifier: MPL-2.0
function Import-OgProjectConfig {
    <#
    .SYNOPSIS
        Loads and validates an og-project.psd1, the file that tells ogbuild and ogplaytest how to build and playtest a project
        that has no .uproject.

    .DESCRIPTION
        Reads the file with Import-PowerShellDataFile (data only, no code) and validates it against schema version 1:

            SchemaVersion = 1                                   (required)
            Build    = @{                                       (optional; ogbuild needs it)
                LogDirectory = 'Saved\Logs'                     (optional)
                Steps        = @( @{                            (required, one or more, run in order)
                    Name             = '<name>'                 (required; [A-Za-z0-9._-]+, unique)
                    WorkingDirectory = '.'                      (optional)
                    Command          = '<exe or name on PATH>'  (required)
                    Arguments        = @('...')                 (optional)
                    Environment      = @{ NAME = 'value'; OTHER = $null }   (optional; $null unsets)
                } )
            }
            Playtest = @{                                       (optional; ogplaytest needs it)
                SessionRoot       = 'Saved\Playtest'            (optional)
                Address           = '127.0.0.1'                 (optional)
                Port              = 17900                       (optional; 1-65535)
                ServerLeadSeconds = 0                           (optional; 0-600)
                DefaultProfile    = '<profile>'                 (required)
                Profiles          = @{                          (required, one or more)
                    '<profile>' = @{
                        Processes      = @( @{                  (required unless Extends)
                            Role             = 'Server' | 'Client'   (required; at most one Server)
                            Executable       = '<exe>'          (required)
                            WorkingDirectory = '.'              (optional)
                            Arguments        = @('...')         (optional)
                            Environment      = @{ ... }         (optional; $null unsets)
                            Log              = 'Capture' | 'Program'   (optional; default Capture)
                            PlaceWindow      = $false           (optional)
                        } )
                        Extends        = '<profile>'            (optional; takes that profile's Processes, Clients, ExtraArguments)
                        Clients        = 2                      (optional; 0-16; default: the number of Client entries)
                        ExtraArguments = @('...')               (optional; appended to every process)
                    }
                }
            }

        At least one of Build and Playtest is required. Unknown keys are rejected at every level, and every error names the
        key. WorkingDirectory, LogDirectory and SessionRoot resolve against the folder that holds the file. Profile names are
        [A-Za-z0-9._-]+ (quote a name with '-' or '.' in the .psd1). Extends names a profile that has Processes and no
        Extends itself, and a profile with Extends has no Processes. It takes that profile's Processes, its Clients unless
        it gives its own, and its ExtraArguments followed by its own.

        Arguments and Environment values may hold placeholders, replaced when the command runs: {ProjectDir} in build
        steps; {ProjectDir}, {Tag}, {SessionDir}, {Role}, {Index}, {Name}, {LogPath}, {Address}, {Port}, {WinX}, {WinY},
        {ResX} and {ResY} in playtest processes and ExtraArguments. Any other {Word} is an error.

        This function checks the file only. Whether a working folder, a command or an executable exists is checked by the
        command that uses it (Invoke-OgProjectBuild, Start-OgProjectPlaytest), so a playtest's executable may be missing
        until the project is built.

    .PARAMETER Path
        The og-project.psd1.

    .OUTPUTS
        [pscustomobject] with ConfigPath, ConfigDirectory, Build and Playtest:
          - Build: $null, or LogDirectory and Steps (Name, WorkingDirectory, Command, Arguments, Environment, Where).
          - Playtest: $null, or SessionRoot, Address, Port, ServerLeadSeconds, DefaultProfile and Profiles, a case-insensitive
            hashtable of profile name to Name, Clients, ExtraArguments and Processes (Role, Executable, WorkingDirectory,
            Arguments, Environment, Log, PlaceWindow, Where). Extends is resolved. Where is the entry's key path, for errors.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $Path
    )

    $configPath = [System.IO.Path]::GetFullPath($Path, (Get-Location -PSProvider FileSystem).ProviderPath)
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw "og-project '$configPath' does not exist."
    }
    $configDir = Split-Path -Parent $configPath
    $prefix = "og-project '$configPath'"

    try {
        $raw = Import-PowerShellDataFile -LiteralPath $configPath -ErrorAction Stop
    }
    catch {
        throw "${prefix} could not be parsed: $($_.Exception.Message)"
    }

    $assertKeys = {
        param([System.Collections.IDictionary] $Table, [string] $Where, [string[]] $Required, [string[]] $Optional)
        $allowed = @($Required) + @($Optional)
        foreach ($key in $Table.Keys) {
            if ($allowed -notcontains $key) {
                throw "${prefix}: unknown key '$Where$key'. Allowed keys: $($allowed -join ', ')."
            }
        }
        foreach ($key in $Required) {
            if (-not $Table.Contains($key)) {
                throw "${prefix}: missing required key '$Where$key'."
            }
        }
    }

    $asTable = {
        param($Value, [string] $Key)
        if ($Value -isnot [System.Collections.IDictionary]) {
            throw "${prefix}: '$Key' must be a hashtable (@{ ... })."
        }
        $Value
    }

    $asString = {
        param($Value, [string] $Key)
        if ($Value -isnot [string]) {
            throw "${prefix}: '$Key' must be a string."
        }
        if ([string]::IsNullOrWhiteSpace($Value)) {
            throw "${prefix}: '$Key' must not be empty."
        }
        $Value
    }

    $asInteger = {
        param($Value, [string] $Key, [long] $Min, [long] $Max)
        if (-not ($Value -is [int] -or $Value -is [long])) {
            throw "${prefix}: '$Key' must be an integer, got '$Value'."
        }
        if ($Value -lt $Min -or $Value -gt $Max) {
            throw "${prefix}: '$Key' must be between $Min and $Max, got $Value."
        }
        [int] $Value
    }

    $asName = {
        param($Value, [string] $Key)
        $text = & $asString $Value $Key
        if ($text -notmatch '^[A-Za-z0-9._-]+$') {
            throw "${prefix}: '$Key' must match ^[A-Za-z0-9._-]+$, got '$text'."
        }
        $text
    }

    $assertPlaceholders = {
        param([string] $Text, [string] $Key, [string[]] $Placeholders)
        foreach ($match in [regex]::Matches($Text, '\{([A-Za-z][A-Za-z0-9]*)\}')) {
            if ($Placeholders -notcontains $match.Groups[1].Value) {
                throw "${prefix}: '$Key' uses the unknown placeholder '$($match.Value)'. Known: $(($Placeholders | ForEach-Object { "{$_}" }) -join ', ')."
            }
        }
    }

    $asArguments = {
        param($Value, [string] $Key, [string[]] $Placeholders)
        $list = [System.Collections.Generic.List[string]]::new()
        if ($null -eq $Value) { return , $list.ToArray() }
        $i = 0
        foreach ($item in @($Value)) {
            if ($item -isnot [string] -and $item -isnot [int] -and $item -isnot [long] -and $item -isnot [double]) {
                throw "${prefix}: '$Key[$i]' must be a string or a number."
            }
            $text = [string]::Format([cultureinfo]::InvariantCulture, '{0}', $item)
            & $assertPlaceholders $text "$Key[$i]" $Placeholders
            $list.Add($text)
            $i++
        }
        , $list.ToArray()
    }

    $asEnvironment = {
        param($Value, [string] $Key, [string[]] $Placeholders)
        $result = [ordered]@{}
        if ($null -eq $Value) { return $result }
        $table = & $asTable $Value $Key
        foreach ($name in ($table.Keys | Sort-Object)) {
            if ($name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
                throw "${prefix}: '$Key' holds the variable name '$name'; use letters, digits and '_', not starting with a digit."
            }
            $v = $table[$name]
            if ($null -ne $v -and $v -isnot [string]) {
                throw "${prefix}: '$Key.$name' must be a string, or `$null to unset the variable."
            }
            if ($null -ne $v) { & $assertPlaceholders $v "$Key.$name" $Placeholders }
            $result[$name] = $v
        }
        $result
    }

    $asFolder = {
        param($Value, [string] $Key)
        $text = if ($null -eq $Value) { '.' } else { & $asString $Value $Key }
        [System.IO.Path]::GetFullPath($text, $configDir)
    }

    $raw = & $asTable $raw 'the file'
    & $assertKeys $raw '' @('SchemaVersion') @('Build', 'Playtest')
    $version = & $asInteger $raw.SchemaVersion 'SchemaVersion' 1 1
    if (-not $raw.Contains('Build') -and -not $raw.Contains('Playtest')) {
        throw "${prefix}: declares neither 'Build' nor 'Playtest'."
    }

    $build = $null
    if ($raw.Contains('Build')) {
        $b = & $asTable $raw.Build 'Build'
        & $assertKeys $b 'Build.' @('Steps') @('LogDirectory')
        $logDir = if ($b.Contains('LogDirectory')) { & $asFolder $b.LogDirectory 'Build.LogDirectory' } else { & $asFolder 'Saved\Logs' '' }
        $steps = [System.Collections.Generic.List[object]]::new()
        $names = @{}
        $i = 0
        foreach ($s in @($b.Steps)) {
            $where = "Build.Steps[$i]"
            $s = & $asTable $s $where
            & $assertKeys $s "$where." @('Name', 'Command') @('WorkingDirectory', 'Arguments', 'Environment')
            $name = & $asName $s.Name "$where.Name"
            if ($names.ContainsKey($name)) {
                throw "${prefix}: '$where.Name' '$name' is used by '$($names[$name])' too; step names must be unique."
            }
            $names[$name] = $where
            $steps.Add([pscustomobject]@{
                Name             = $name
                WorkingDirectory = & $asFolder $s.WorkingDirectory "$where.WorkingDirectory"
                Command          = & $asString $s.Command "$where.Command"
                Arguments        = & $asArguments $s.Arguments "$where.Arguments" @('ProjectDir')
                Environment      = & $asEnvironment $s.Environment "$where.Environment" @('ProjectDir')
                Where            = $where
            })
            $i++
        }
        if ($steps.Count -eq 0) {
            throw "${prefix}: 'Build.Steps' must hold at least one step."
        }
        $build = [pscustomobject]@{ LogDirectory = $logDir; Steps = $steps.ToArray() }
    }

    $playtest = $null
    if ($raw.Contains('Playtest')) {
        $processPlaceholders = @('ProjectDir', 'Tag', 'SessionDir', 'Role', 'Index', 'Name', 'LogPath', 'Address', 'Port',
            'WinX', 'WinY', 'ResX', 'ResY')
        $p = & $asTable $raw.Playtest 'Playtest'
        & $assertKeys $p 'Playtest.' @('DefaultProfile', 'Profiles') @('SessionRoot', 'Address', 'Port', 'ServerLeadSeconds')
        $sessionRoot = if ($p.Contains('SessionRoot')) { & $asFolder $p.SessionRoot 'Playtest.SessionRoot' } else { & $asFolder 'Saved\Playtest' '' }
        $address = if ($p.Contains('Address')) { & $asString $p.Address 'Playtest.Address' } else { '127.0.0.1' }
        $port = if ($p.Contains('Port')) { & $asInteger $p.Port 'Playtest.Port' 1 65535 } else { 17900 }
        $lead = if ($p.Contains('ServerLeadSeconds')) { & $asInteger $p.ServerLeadSeconds 'Playtest.ServerLeadSeconds' 0 600 } else { 0 }
        $rawProfiles = & $asTable $p.Profiles 'Playtest.Profiles'
        if ($rawProfiles.Count -eq 0) {
            throw "${prefix}: 'Playtest.Profiles' must hold at least one profile."
        }

        $readProcesses = {
            param($Value, [string] $Where)
            $list = [System.Collections.Generic.List[object]]::new()
            $j = 0
            foreach ($proc in @($Value)) {
                $pw = "$Where[$j]"
                $proc = & $asTable $proc $pw
                & $assertKeys $proc "$pw." @('Role', 'Executable') @('WorkingDirectory', 'Arguments', 'Environment', 'Log', 'PlaceWindow')
                $role = & $asString $proc.Role "$pw.Role"
                $role = @('Server', 'Client') | Where-Object { $_ -eq $role } | Select-Object -First 1
                if (-not $role) {
                    throw "${prefix}: '$pw.Role' must be Server or Client, got '$($proc.Role)'."
                }
                $log = 'Capture'
                if ($proc.Contains('Log')) {
                    $text = & $asString $proc.Log "$pw.Log"
                    $log = @('Capture', 'Program') | Where-Object { $_ -eq $text } | Select-Object -First 1
                    if (-not $log) {
                        throw "${prefix}: '$pw.Log' must be Capture or Program, got '$text'."
                    }
                }
                $place = $false
                if ($proc.Contains('PlaceWindow')) {
                    if ($proc.PlaceWindow -isnot [bool]) {
                        throw "${prefix}: '$pw.PlaceWindow' must be `$true or `$false."
                    }
                    $place = $proc.PlaceWindow
                }
                $list.Add([pscustomobject]@{
                    Role             = $role
                    Executable       = & $asString $proc.Executable "$pw.Executable"
                    WorkingDirectory = & $asFolder $proc.WorkingDirectory "$pw.WorkingDirectory"
                    Arguments        = & $asArguments $proc.Arguments "$pw.Arguments" $processPlaceholders
                    Environment      = & $asEnvironment $proc.Environment "$pw.Environment" $processPlaceholders
                    Log              = $log
                    PlaceWindow      = $place
                    Where            = $pw
                })
                $j++
            }
            if ($list.Count -eq 0) {
                throw "${prefix}: '$Where' must hold at least one process."
            }
            if (@($list | Where-Object Role -eq 'Server').Count -gt 1) {
                throw "${prefix}: '$Where' holds more than one Server process."
            }
            , $list.ToArray()
        }

        $profiles = [System.Collections.Hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
        $pending = [System.Collections.Generic.List[object]]::new()
        foreach ($profileName in ($rawProfiles.Keys | Sort-Object)) {
            $where = "Playtest.Profiles.$profileName"
            $name = & $asName $profileName "Playtest.Profiles key"
            $pr = & $asTable $rawProfiles[$profileName] $where
            & $assertKeys $pr "$where." @() @('Processes', 'Extends', 'Clients', 'ExtraArguments')
            if ($pr.Contains('Processes') -and $pr.Contains('Extends')) {
                throw "${prefix}: '$where' has both 'Processes' and 'Extends'; give one."
            }
            if (-not $pr.Contains('Processes') -and -not $pr.Contains('Extends')) {
                throw "${prefix}: '$where' needs 'Processes' or 'Extends'."
            }
            $entry = [pscustomobject]@{
                Name           = $name
                Clients        = if ($pr.Contains('Clients')) { & $asInteger $pr.Clients "$where.Clients" 0 16 } else { $null }
                ExtraArguments = & $asArguments $pr.ExtraArguments "$where.ExtraArguments" $processPlaceholders
                Processes      = if ($pr.Contains('Processes')) { & $readProcesses $pr.Processes "$where.Processes" } else { $null }
                Extends        = if ($pr.Contains('Extends')) { & $asString $pr.Extends "$where.Extends" } else { $null }
                Where          = $where
            }
            $profiles[$name] = $entry
            if ($entry.Extends) { $pending.Add($entry) }
        }
        foreach ($entry in $pending) {
            $base = $profiles[$entry.Extends]
            if (-not $base) {
                throw "${prefix}: '$($entry.Where).Extends' names the profile '$($entry.Extends)', which does not exist. Profiles: $(($profiles.Keys | Sort-Object) -join ', ')."
            }
            if ($base.Extends) {
                throw "${prefix}: '$($entry.Where).Extends' names '$($base.Name)', which extends another profile itself; extend a profile that has Processes."
            }
            $entry.Processes = $base.Processes
            if ($null -eq $entry.Clients) { $entry.Clients = $base.Clients }
            $entry.ExtraArguments = @($base.ExtraArguments) + @($entry.ExtraArguments)
        }
        foreach ($entry in $profiles.Values) {
            $clientEntries = @($entry.Processes | Where-Object Role -eq 'Client').Count
            if ($null -eq $entry.Clients) { $entry.Clients = $clientEntries }
            if ($entry.Clients -gt 0 -and $clientEntries -eq 0) {
                throw "${prefix}: '$($entry.Where)' starts $($entry.Clients) client(s) but has no Client process."
            }
        }

        $defaultName = & $asString $p.DefaultProfile 'Playtest.DefaultProfile'
        if (-not $profiles.ContainsKey($defaultName)) {
            throw "${prefix}: 'Playtest.DefaultProfile' names the profile '$defaultName', which does not exist. Profiles: $(($profiles.Keys | Sort-Object) -join ', ')."
        }

        $playtest = [pscustomobject]@{
            SessionRoot       = $sessionRoot
            Address           = $address
            Port              = $port
            ServerLeadSeconds = $lead
            DefaultProfile    = $profiles[$defaultName].Name
            Profiles          = $profiles
        }
    }

    [pscustomobject]@{
        ConfigPath      = $configPath
        ConfigDirectory = $configDir
        SchemaVersion   = $version
        Build           = $build
        Playtest        = $playtest
    }
}
