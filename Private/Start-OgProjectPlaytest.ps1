# SPDX-License-Identifier: MPL-2.0
function Start-OgProjectPlaytest {
    <#
    .SYNOPSIS
        ogplaytest for a project described by an og-project.psd1: starts a profile's server and N clients, or -Join clients.

    .DESCRIPTION
        Start-OgPlaytest calls this when no .uproject is in the current directory and Find-OgProjectConfig finds an
        og-project.psd1. The profile (-Profile, default Playtest.DefaultProfile) lists the processes:
          - its Server process, if it has one, starts first; then, after ServerLeadSeconds, the clients;
          - client N runs the profile's Nth Client process, or its last one when N is larger, so one Client entry serves any
            number of clients;
          - each process runs in its working folder with its environment changes, and gets its arguments, the profile's
            ExtraArguments, -ExtraArgs, and -ServerArgs or -ClientArgs; the placeholders are replaced in the arguments and in
            the environment values.

        Sessions and logs follow Start-OgPlaytest: <SessionRoot>\<Tag>\, with server.log and client<N>.log. A new session uses a
        new Tag (default: yyyyMMdd-HHmmss). -Join uses the newest session folder unless -Tag is given, and numbers its clients
        after the client logs already there. With Log = 'Capture' (the default) the process's standard output goes to that log
        and its standard error to <name>.stderr.log; with Log = 'Program' the program writes the log itself (for example from
        {LogPath} in its arguments) and its console stays visible.

        Client windows are placed side by side: a program that takes a position gets X = (N - 1) * (ResX + 10) and Y = 40 as
        {WinX} and {WinY}; with PlaceWindow = $true og-tools moves client N's window, once it opens, to slot N - 1 of a row
        at Y = 40, spaced by the window's own width plus 10 pixels (Move-OgProcessWindow).

        Before anything starts, every working folder and executable of the processes to start is checked. Without -Join it
        refuses to start while one of those executables is already running, unless -Force is given.

        Under -WhatIf it prints each process's command line, working folder, environment changes and log, and starts nothing.

        Start-OgPlaytest's Unreal-only parameters (-Map, -NoEmulation, -Trace, -LogLevels, -NoConsole, -EngineRoot) are
        refused.

    .PARAMETER ConfigPath
        The og-project.psd1.

    .PARAMETER BoundParameters
        Start-OgPlaytest's $PSBoundParameters: -Profile, -Clients, -Join, -Address, -Port, -Tag, -ExtraArgs, -ServerArgs,
        -ClientArgs, -ServerLeadSeconds, -ResX, -ResY and -Force. -Address, -Port and -ServerLeadSeconds default to the file's
        values; -Clients to the profile's (1 with -Join).

    .OUTPUTS
        One [pscustomobject] per started process: Role ('Server' or 'Client'), Index (0 for the server), ProcessId, LogPath,
        ArgumentList and FilePath.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [string] $ConfigPath,

        [System.Collections.IDictionary] $BoundParameters = @{}
    )

    $caller = 'Start-OgPlaytest'
    foreach ($unrealOnly in @('Map', 'NoEmulation', 'Trace', 'LogLevels', 'NoConsole', 'EngineRoot')) {
        if ($BoundParameters.ContainsKey($unrealOnly)) {
            throw "${caller}: -$unrealOnly applies to Unreal projects; this folder plays from '$ConfigPath'."
        }
    }
    $bound = { param([string] $Name, $Default) if ($BoundParameters.ContainsKey($Name)) { $BoundParameters[$Name] } else { $Default } }

    $config = Import-OgProjectConfig -Path $ConfigPath
    $playtest = $config.Playtest
    if (-not $playtest) {
        throw "${caller}: '$ConfigPath' declares no 'Playtest'; add Playtest.Profiles to play with ogplaytest."
    }

    $profileName = & $bound 'Profile' $playtest.DefaultProfile
    $selected = $playtest.Profiles[$profileName]
    if (-not $selected) {
        throw "${caller}: '$ConfigPath' has no playtest profile '$profileName'. Profiles: $(($playtest.Profiles.Keys | Sort-Object) -join ', ')."
    }

    $join = [bool](& $bound 'Join' $false)
    $clients = & $bound 'Clients' $(if ($join) { 1 } else { $selected.Clients })
    if ($join -and $clients -lt 1) {
        throw "${caller}: -Join needs at least one client (-Clients 1 or more)."
    }
    $address = & $bound 'Address' $playtest.Address
    $port = & $bound 'Port' $playtest.Port
    $lead = & $bound 'ServerLeadSeconds' $playtest.ServerLeadSeconds
    $resX = & $bound 'ResX' 1280
    $resY = & $bound 'ResY' 720
    $force = [bool](& $bound 'Force' $false)
    $extraArgs = @(& $bound 'ExtraArgs' @())
    $serverArgs = @(& $bound 'ServerArgs' @())
    $clientArgs = @(& $bound 'ClientArgs' @())

    $serverEntry = $selected.Processes | Where-Object Role -eq 'Server' | Select-Object -First 1
    $clientEntries = @($selected.Processes | Where-Object Role -eq 'Client')
    if ($clients -gt 0 -and $clientEntries.Count -eq 0) {
        throw "${caller}: the profile '$($selected.Name)' in '$ConfigPath' has no Client process."
    }
    $startServer = (-not $join) -and $null -ne $serverEntry

    $sessionRoot = $playtest.SessionRoot
    $tag = & $bound 'Tag' $null
    if (-not $tag) {
        if ($join) {
            $newest = Get-ChildItem -LiteralPath $sessionRoot -Directory -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            $tag = if ($newest) { $newest.Name } else { 'join-' + (Get-Date -Format 'yyyyMMdd-HHmmss') }
        }
        else {
            $tag = Get-Date -Format 'yyyyMMdd-HHmmss'
        }
    }
    $sessionDir = Join-Path $sessionRoot $tag

    $firstClient = 1
    if ($join) {
        $existing = Get-ChildItem -LiteralPath $sessionDir -Filter 'client*.log' -File -ErrorAction SilentlyContinue |
            ForEach-Object { if ($_.BaseName -match '^client(\d+)$') { [int]$Matches[1] } }
        if ($existing) { $firstClient = ([int]($existing | Measure-Object -Maximum).Maximum) + 1 }
    }

    $plan = [System.Collections.Generic.List[object]]::new()
    $addPlan = {
        param($Entry, [string] $Role, [int] $Index, [string[]] $RoleArgs)
        $name = if ($Role -eq 'Server') { 'server' } else { "client$Index" }
        $logPath = Join-Path $sessionDir "$name.log"
        $winX = if ($Role -eq 'Server') { 0 } else { ($Index - 1) * ($resX + 10) }
        $values = [ordered]@{
            ProjectDir = $config.ConfigDirectory; Tag = $tag; SessionDir = $sessionDir; Role = $Role.ToLowerInvariant()
            Index = "$Index"; Name = $name; LogPath = $logPath; Address = $address; Port = "$port"
            WinX = "$winX"; WinY = '40'; ResX = "$resX"; ResY = "$resY"
        }
        $expand = {
            param([string] $Text)
            foreach ($key in $values.Keys) { $Text = $Text.Replace("{$key}", $values[$key]) }
            $Text
        }
        $arguments = foreach ($argument in @($Entry.Arguments) + @($selected.ExtraArguments) + $extraArgs + $RoleArgs) {
            ConvertTo-OgQuotedArgument (& $expand ([string]$argument))
        }
        $environment = [ordered]@{}
        foreach ($variable in $Entry.Environment.Keys) {
            $value = $Entry.Environment[$variable]
            $environment[$variable] = if ($null -eq $value) { $null } else { & $expand $value }
        }
        $filePath = Resolve-OgProjectCommand -Command $Entry.Executable -WorkingDirectory $Entry.WorkingDirectory -Where $Entry.Where `
            -Key 'Executable' -ConfigPath $config.ConfigPath -Hint 'Build it first (ogbuild).'
        $plan.Add([pscustomobject]@{
            Entry = $Entry; Role = $Role; Index = $Index; Name = $name; LogPath = $logPath; WinX = $winX
            FilePath = $filePath; Arguments = @($arguments); Environment = $environment
        })
    }
    if ($startServer) { & $addPlan $serverEntry 'Server' 0 $serverArgs }
    for ($i = 0; $i -lt $clients; $i++) {
        $index = $firstClient + $i
        $entry = $clientEntries[[Math]::Min($index, $clientEntries.Count) - 1]
        & $addPlan $entry 'Client' $index $clientArgs
    }

    if (-not $join -and -not $force) {
        $paths = @($plan | ForEach-Object { $_.FilePath } | Select-Object -Unique)
        $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $paths -contains $_.Path })
        if ($running.Count -gt 0) {
            throw "${caller}: $(@($running | ForEach-Object { "$($_.Path) (PID $($_.Id))" }) -join ', ') is running. Close the old playtest first, use -Join to add clients to a running server, or pass -Force."
        }
    }

    $sessionReady = $false
    $serverStarted = $false
    foreach ($item in $plan) {
        $entry = $item.Entry
        $line = Format-OgProjectCommandLine -FilePath $item.FilePath -ArgumentList $item.Arguments -WorkingDirectory $entry.WorkingDirectory `
            -Environment $item.Environment -LogPath $item.LogPath
        if (-not $PSCmdlet.ShouldProcess($line, "Start $($item.Name) of profile '$($selected.Name)' (session: $sessionDir)")) { continue }

        if (-not $sessionReady) {
            New-Item -ItemType Directory -Path $sessionDir -Force | Out-Null
            $sessionReady = $true
        }
        if ($item.Role -eq 'Client' -and $serverStarted -and $lead -gt 0) {
            Write-Host "Waiting $lead s for the server before starting the clients..."
            Start-Sleep -Seconds $lead
            $serverStarted = $false
        }

        $startArgs = @{ FilePath = $item.FilePath; WorkingDirectory = $entry.WorkingDirectory; PassThru = $true }
        if ($item.Arguments.Count -gt 0) { $startArgs.ArgumentList = $item.Arguments }
        if ($item.Environment.Count -gt 0) {
            $environment = @{}
            foreach ($name in $item.Environment.Keys) { $environment[$name] = $item.Environment[$name] }
            $startArgs.Environment = $environment
        }
        if ($entry.Log -eq 'Capture') {
            $startArgs.RedirectStandardOutput = $item.LogPath
            $startArgs.RedirectStandardError = Join-Path $sessionDir "$($item.Name).stderr.log"
        }
        $process = Start-Process @startArgs
        if ($item.Role -eq 'Server') {
            Write-Host "Server started (PID $($process.Id)); logs: $sessionDir"
            $serverStarted = $true
        }
        else {
            Write-Host "Client $($item.Index) started (PID $($process.Id))."
        }
        [pscustomobject]@{
            Role         = $item.Role
            Index        = $item.Index
            ProcessId    = $process.Id
            LogPath      = $item.LogPath
            ArgumentList = $item.Arguments
            FilePath     = $item.FilePath
        }
        if ($entry.PlaceWindow -and $item.Role -eq 'Client') {
            Move-OgProcessWindow -Process $process -Slot ($item.Index - 1) -Y 40 | Out-Null
        }
    }

    if ($sessionReady -and -not $join) {
        Write-Host 'Close the client windows first, then the server. Add a client with: ogplaytest -Join'
    }
}
