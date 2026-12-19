# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester

BeforeAll {
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    Import-Module "$moduleRoot\og-framework.psd1" -Force

    $script:cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'

    # A repository root (a .git folder bounds the og-project.psd1 search) holding an og-project.psd1 and a fake executable.
    function New-FakeOgProject {
        param([string] $Root, [string] $Body)
        New-Item -ItemType Directory -Path (Join-Path $Root '.git') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $Root 'bin') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $Root 'src\deep') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $Root 'bin\game.exe') -Value 'fake'
        $path = Join-Path $Root 'og-project.psd1'
        Set-Content -LiteralPath $path -Value $Body
        $path
    }

    $script:validBody = @'
@{
    SchemaVersion = 1
    Build = @{
        LogDirectory = 'logs'
        Steps = @(
            @{ Name = 'game'; Command = 'CMDEXE'; Arguments = @('/c', 'echo', '{ProjectDir}'); Environment = @{ OG_A = '{ProjectDir}\a'; OG_B = $null } }
            @{ Name = 'tools'; WorkingDirectory = 'src'; Command = 'CMDEXE'; Arguments = @('/c', 'exit', '0') }
        )
    }
    Playtest = @{
        SessionRoot       = 'sessions'
        Port              = 7777
        ServerLeadSeconds = 2
        DefaultProfile    = 'duo'
        Profiles = @{
            duo = @{
                Clients   = 2
                Processes = @(
                    @{ Role = 'Server'; Executable = 'bin\game.exe'; Arguments = @('--server', '--port', '{Port}', '--log', '{LogPath}') }
                    @{ Role = 'Client'; Executable = 'bin\game.exe'; Arguments = @('--connect', '{Address}:{Port}', '--name', '{Name}', '--x', '{WinX}')
                       Environment = @{ OG_C = 'c'; OG_SLOT = '{Name}@{Port}' }; Log = 'Program'; PlaceWindow = $true }
                )
            }
            solo = @{ Extends = 'duo'; Clients = 1 }
            far  = @{ Extends = 'duo'; ExtraArguments = @('--far', '{Tag}') }
        }
    }
}
'@.Replace('CMDEXE', $cmdExe)
}

Describe 'Import-OgProjectConfig' {

    It 'reads a valid file, resolves folders against it and resolves Extends' {
        $root = Join-Path $TestDrive 'valid'
        $path = New-FakeOgProject $root $validBody
        $c = & (Get-Module og-framework) { param($p) Import-OgProjectConfig -Path $p } $path
        $c.Build.LogDirectory | Should -Be (Join-Path $root 'logs')
        ($c.Build.Steps.Name -join ',') | Should -Be 'game,tools'
        $c.Build.Steps[1].WorkingDirectory | Should -Be (Join-Path $root 'src')
        $c.Build.Steps[0].Environment.Contains('OG_B') | Should -BeTrue
        $c.Build.Steps[0].Environment['OG_B'] | Should -BeNullOrEmpty
        $c.Build.Steps[0].Environment['OG_A'] | Should -Be '{ProjectDir}\a'
        $c.Playtest.Profiles['duo'].Processes[1].Environment['OG_SLOT'] | Should -Be '{Name}@{Port}'
        $c.Playtest.SessionRoot | Should -Be (Join-Path $root 'sessions')
        $c.Playtest.Address | Should -Be '127.0.0.1'
        $c.Playtest.DefaultProfile | Should -Be 'duo'
        $c.Playtest.Profiles['SOLO'].Clients | Should -Be 1
        @($c.Playtest.Profiles['solo'].Processes).Count | Should -Be 2
        $c.Playtest.Profiles['far'].Clients | Should -Be 2
        $c.Playtest.Profiles['far'].ExtraArguments | Should -Be @('--far', '{Tag}')
    }

    It 'rejects <Case> with a clear error' -TestCases @(
        @{ Case = 'an unknown top-level key'; From = 'SchemaVersion = 1'; To = "SchemaVersion = 1`n    Bulid = @{}"; Expected = "*unknown key 'Bulid'*" }
        @{ Case = 'an unknown step key'; From = "Name = 'tools';"; To = "Name = 'tools'; Cwd = '.';"; Expected = "*unknown key 'Build.Steps``[1``].Cwd'*" }
        @{ Case = 'an unknown process key'; From = "Log = 'Program'"; To = "Log = 'Program'; Exe = 'x'"; Expected = "*unknown key 'Playtest.Profiles.duo.Processes``[1``].Exe'*" }
        @{ Case = 'an unknown profile key'; From = "Extends = 'duo'; Clients = 1"; To = "Extends = 'duo'; Players = 1"; Expected = "*unknown key 'Playtest.Profiles.solo.Players'*" }
        @{ Case = 'a missing Executable'; From = "@{ Role = 'Server'; Executable = 'bin\game.exe';"; To = "@{ Role = 'Server';"; Expected = "*missing required key 'Playtest.Profiles.duo.Processes``[0``].Executable'*" }
        @{ Case = 'an unknown placeholder'; From = "'{LogPath}'"; To = "'{Logpath2}'"; Expected = "*'Playtest.Profiles.duo.Processes``[0``].Arguments``[4``]' uses the unknown placeholder '{Logpath2}'*" }
        @{ Case = 'a playtest placeholder in a build step'; From = "'echo', '{ProjectDir}'"; To = "'echo', '{Tag}'"; Expected = "*unknown placeholder '{Tag}'*" }
        @{ Case = 'a bad role'; From = "Role = 'Server'"; To = "Role = 'Host'"; Expected = "*'Playtest.Profiles.duo.Processes``[0``].Role' must be Server or Client*" }
        @{ Case = 'a bad Log'; From = "Log = 'Program'"; To = "Log = 'File'"; Expected = "*must be Capture or Program*" }
        @{ Case = 'two servers'; From = "@{ Role = 'Client'"; To = "@{ Role = 'Server'"; Expected = "*more than one Server process*" }
        @{ Case = 'a missing Extends target'; From = "Extends = 'duo'; Clients = 1"; To = "Extends = 'trio'; Clients = 1"; Expected = "*names the profile 'trio', which does not exist*" }
        @{ Case = 'an Extends chain'; From = "far  = @{ Extends = 'duo'"; To = "far  = @{ Extends = 'solo'"; Expected = "*extends another profile itself*" }
        @{ Case = 'a missing default profile'; From = "DefaultProfile    = 'duo'"; To = "DefaultProfile    = 'trio'"; Expected = "*'Playtest.DefaultProfile' names the profile 'trio'*" }
        @{ Case = 'a duplicate step name'; From = "Name = 'tools'"; To = "Name = 'game'"; Expected = "*step names must be unique*" }
        @{ Case = 'a bad port'; From = 'Port              = 7777'; To = 'Port              = 70000'; Expected = "*'Playtest.Port' must be between 1 and 65535*" }
        @{ Case = 'an environment value that is not a string'; From = "OG_C = 'c'"; To = 'OG_C = 3'; Expected = "*'Playtest.Profiles.duo.Processes``[1``].Environment.OG_C' must be a string*" }
        @{ Case = 'code'; From = 'SchemaVersion = 1'; To = 'SchemaVersion = (Get-Date).Year'; Expected = '*could not be parsed*' }
        @{ Case = 'an unknown placeholder in a process''s Environment'; From = "OG_SLOT = '{Name}@{Port}'"; To = "OG_SLOT = '{Slot}'"; Expected = "*'Playtest.Profiles.duo.Processes``[1``].Environment.OG_SLOT' uses the unknown placeholder '{Slot}'*" }
        @{ Case = 'a playtest placeholder in a build step''s Environment'; From = "OG_A = '{ProjectDir}\a'"; To = "OG_A = '{Tag}'"; Expected = "*'Build.Steps``[0``].Environment.OG_A' uses the unknown placeholder '{Tag}'*" }
        @{ Case = 'Processes together with Extends'; From = "solo = @{ Extends = 'duo'; Clients = 1 }"; To = "solo = @{ Extends = 'duo'; Clients = 1; Processes = @( @{ Role = 'Client'; Executable = 'bin\game.exe' } ) }"; Expected = "*'Playtest.Profiles.solo' has both 'Processes' and 'Extends'*" }
        @{ Case = 'a Clients that is a string'; From = 'Clients   = 2'; To = "Clients   = '2'"; Expected = "*'Playtest.Profiles.duo.Clients' must be an integer, got '2'*" }
        @{ Case = 'a Port that is a string'; From = 'Port              = 7777'; To = "Port              = '7777'"; Expected = "*'Playtest.Port' must be an integer, got '7777'*" }
        @{ Case = 'a ServerLeadSeconds that is a number in a string'; From = 'ServerLeadSeconds = 2'; To = "ServerLeadSeconds = '2'"; Expected = "*'Playtest.ServerLeadSeconds' must be an integer*" }
    ) {
        param($Case, $From, $To, $Expected)
        $root = Join-Path $TestDrive ('bad-' + [guid]::NewGuid().ToString('N'))
        $validBody.Contains($From) | Should -BeTrue -Because 'the case edits the valid file'
        $path = New-FakeOgProject $root ($validBody.Replace($From, $To))
        { & (Get-Module og-framework) { param($p) Import-OgProjectConfig -Path $p } $path } | Should -Throw $Expected
    }
}

Describe 'Import-OgProjectConfig: Extends' {

    It 'takes the base''s Processes, its Clients unless given, and its ExtraArguments before the profile''s own' {
        $root = Join-Path $TestDrive 'extends'
        $body = $validBody.Replace('Clients   = 2', "Clients   = 2`n                ExtraArguments = @('--base', '{Port}')")
        $body | Should -Not -Be $validBody
        $path = New-FakeOgProject $root $body
        $c = & (Get-Module og-framework) { param($p) Import-OgProjectConfig -Path $p } $path
        $c.Playtest.Profiles['duo'].ExtraArguments | Should -Be @('--base', '{Port}')
        $c.Playtest.Profiles['solo'].ExtraArguments | Should -Be @('--base', '{Port}')
        $c.Playtest.Profiles['far'].ExtraArguments | Should -Be @('--base', '{Port}', '--far', '{Tag}')
        $c.Playtest.Profiles['solo'].Clients | Should -Be 1
        $c.Playtest.Profiles['far'].Clients | Should -Be 2
    }
}

Describe 'Find-OgProjectConfig and the routing' {

    BeforeAll {
        $script:root = Join-Path $TestDrive 'route'
        $script:configPath = New-FakeOgProject $root $validBody
    }

    It 'finds the file from a subfolder, up to the repository root' {
        $found = & (Get-Module og-framework) { param($d) Find-OgProjectConfig -StartDirectory $d } (Join-Path $root 'src\deep')
        $found | Should -Be $configPath
    }

    It 'stops at a .git folder below the file' {
        $nested = Join-Path $root 'src\nested-repo'
        New-Item -ItemType Directory -Path (Join-Path $nested '.git') -Force | Out-Null
        $found = & (Get-Module og-framework) { param($d) Find-OgProjectConfig -StartDirectory $d } $nested
        $found | Should -BeNullOrEmpty
    }

    It 'lets a .uproject in the current directory win over the file' {
        $both = Join-Path $TestDrive 'both'
        New-FakeOgProject $both $validBody | Out-Null
        Set-Content -LiteralPath (Join-Path $both 'Arena.uproject') -Value '{}'
        $found = & (Get-Module og-framework) { param($d) Find-OgProjectConfig -StartDirectory $d } $both
        $found | Should -BeNullOrEmpty
    }

    It 'takes the Unreal path when -ProjectFile is given' {
        $found = & (Get-Module og-framework) { param($d) Find-OgProjectConfig -ProjectFile 'x.uproject' -StartDirectory $d } $root
        $found | Should -BeNullOrEmpty
    }

    It 'ogbuild in a folder with a .uproject and an og-project.psd1 builds with UBT, as before' {
        $both = Join-Path $TestDrive 'both-build'
        New-FakeOgProject $both $validBody | Out-Null
        $uproject = Join-Path $both 'Arena.uproject'
        Set-Content -LiteralPath $uproject -Value (@{ FileVersion = 3; EngineAssociation = '{11111111-2222-3333-4444-555555555555}' } | ConvertTo-Json)
        $engine = Join-Path $TestDrive 'Engine'
        New-Item -ItemType Directory -Path (Join-Path $engine 'Engine\Build\BatchFiles') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $engine 'Engine\Build\BatchFiles\Build.bat') -Value '@exit /b 99'
        Set-Content -LiteralPath (Join-Path $engine 'Engine\Build\BatchFiles\RunUAT.bat') -Value '@exit /b 99'
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { }
        Mock -ModuleName og-framework -CommandName Invoke-OgProcess -MockWith {
            [pscustomobject]@{ ExitCode = 0; LogPath = $LogPath; Duration = [timespan]::Zero }
        }
        Push-Location $both
        try { $r = Invoke-OgUnrealBuild -EngineRoot $engine } finally { Pop-Location }
        $r.Target | Should -Be 'ArenaEditor'
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly -ParameterFilter {
            $FilePath -like '*\Build.bat' -and $ArgumentList[3] -eq "-Project=$uproject"
        }
    }

    It 'ogplaytest -Profile is refused for an Unreal project' {
        $p = Join-Path $TestDrive 'unreal-profile'
        New-Item -ItemType Directory -Path $p -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $p 'Arena.uproject') -Value '{}'
        Push-Location $p
        try { { Start-OgPlaytest -Profile solo -WhatIf } | Should -Throw '*-Profile selects a profile of an og-project.psd1*' } finally { Pop-Location }
    }
}

Describe 'ogbuild with an og-project.psd1' {

    BeforeAll {
        $script:root = Join-Path $TestDrive 'build'
        $script:configPath = New-FakeOgProject $root $validBody
    }

    BeforeEach {
        Mock -ModuleName og-framework -CommandName Write-Host -MockWith { }
        Mock -ModuleName og-framework -CommandName Invoke-OgProcess -MockWith {
            [pscustomobject]@{ ExitCode = 0; LogPath = $LogPath; Duration = [timespan]::FromSeconds(1) }
        }
    }

    It 'runs every step in order, in its folder, with its environment and log, from a subfolder' {
        Push-Location (Join-Path $root 'src\deep')
        try { $r = Invoke-OgUnrealBuild } finally { Pop-Location }
        ($r.Target -join ',') | Should -Be 'game,tools'
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq $cmdExe -and (($ArgumentList -join '|') -eq "/c|echo|$root") -and $WorkingDirectory -eq $root -and
            $Environment['OG_A'] -eq "$root\a" -and $Environment.Contains('OG_B') -and $null -eq $Environment['OG_B'] -and
            $LogPath -match ('^' + [regex]::Escape((Join-Path $root 'logs')) + '\\og_build_game_\d{8}-\d{6}\.log$')
        }
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly -ParameterFilter {
            $WorkingDirectory -eq (Join-Path $root 'src') -and (($ArgumentList -join '|') -eq '/c|exit|0')
        }
    }

    It '-Target selects steps by name; an unknown name is an error' {
        Push-Location $root
        try {
            $r = Invoke-OgUnrealBuild -Target tools
            $r.Target | Should -Be 'tools'
            $r = Invoke-OgUnrealBuild -Target tools, game, tools
            ($r.Target -join ',') | Should -Be 'game,tools'
            { Invoke-OgUnrealBuild -Target nope } | Should -Throw "*has no build step 'nope'. Steps: game, tools*"
        }
        finally { Pop-Location }
    }

    It 'refuses the Unreal-only <Name>' -TestCases @(
        @{ Name = 'Configuration'; Splat = @{ Configuration = 'Shipping' } }
        @{ Name = 'Platform'; Splat = @{ Platform = 'Linux' } }
        @{ Name = 'EngineRoot'; Splat = @{ EngineRoot = 'C:\UE' } }
        @{ Name = 'Force'; Splat = @{ Force = $true } }
    ) {
        param($Name, $Splat)
        Push-Location $root
        try { { Invoke-OgUnrealBuild @Splat } | Should -Throw "*-$Name applies to Unreal projects*" } finally { Pop-Location }
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 0 -Exactly
    }

    It 'runs nothing under -WhatIf' {
        Push-Location $root
        try { Invoke-OgUnrealBuild -WhatIf | Should -BeNullOrEmpty } finally { Pop-Location }
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 0 -Exactly
    }

    It 'stops at the first failing step and names its log' {
        Mock -ModuleName og-framework -CommandName Invoke-OgProcess -MockWith {
            [pscustomobject]@{ ExitCode = 101; LogPath = $LogPath; Duration = [timespan]::Zero }
        }
        Push-Location $root
        try { { Invoke-OgUnrealBuild } | Should -Throw "*build step 'game' failed with exit code 101*" } finally { Pop-Location }
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly
    }

    It 'fails clearly on a missing command or working folder' {
        $r2 = Join-Path $TestDrive 'build-missing'
        New-FakeOgProject $r2 ($validBody.Replace("Command = '$cmdExe'; Arguments = @('/c', 'echo'", "Command = 'no-such-tool-84a'; Arguments = @('/c', 'echo'")) | Out-Null
        Push-Location $r2
        try { { Invoke-OgUnrealBuild -WhatIf } | Should -Throw "*'Build.Steps``[0``].Command' 'no-such-tool-84a' is neither in*nor on PATH*" } finally { Pop-Location }
        $r3 = Join-Path $TestDrive 'build-nofolder'
        New-FakeOgProject $r3 ($validBody.Replace("WorkingDirectory = 'src'", "WorkingDirectory = 'gone'")) | Out-Null
        Push-Location $r3
        try { { Invoke-OgUnrealBuild -WhatIf } | Should -Throw "*'Build.Steps``[1``].WorkingDirectory'*gone' does not exist*" } finally { Pop-Location }
    }
}

Describe 'ogplaytest with an og-project.psd1' {

    BeforeAll {
        $script:root = Join-Path $TestDrive 'play'
        $script:configPath = New-FakeOgProject $root $validBody
        $script:exe = Join-Path $root 'bin\game.exe'
        $script:sessions = Join-Path $root 'sessions'
    }

    BeforeEach {
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { }
        Mock -ModuleName og-framework -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName og-framework -CommandName Write-Host -MockWith { }
        Mock -ModuleName og-framework -CommandName Move-OgProcessWindow -MockWith { $true }
        Mock -ModuleName og-framework -CommandName Start-Process -MockWith { [System.Diagnostics.Process]::GetCurrentProcess() }
        Push-Location $root
    }

    AfterEach { Pop-Location }

    It 'starts the default profile: the server, waits, then two clients' {
        $r = Start-OgPlaytest -Tag t1
        ($r.Role -join ',') | Should -Be 'Server,Client,Client'
        ($r.Index -join ',') | Should -Be '0,1,2'
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 3 -Exactly -ParameterFilter { $FilePath -eq $exe -and $WorkingDirectory -eq $root }
        Should -Invoke -ModuleName og-framework -CommandName Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 2 }
    }

    It 'expands the placeholders, captures a Capture process''s output and leaves a Program process''s console alone' {
        $r = Start-OgPlaytest -Tag t2
        $dir = Join-Path $sessions 't2'
        ($r[0].ArgumentList -join '|') | Should -Be ('--server|--port|7777|--log|' + (Join-Path $dir 'server.log'))
        ($r[2].ArgumentList -join '|') | Should -Be '--connect|127.0.0.1:7777|--name|client2|--x|1290'
        $r[2].LogPath | Should -Be (Join-Path $dir 'client2.log')
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 1 -Exactly -ParameterFilter {
            $RedirectStandardOutput -eq (Join-Path $dir 'server.log') -and $RedirectStandardError -eq (Join-Path $dir 'server.stderr.log') -and -not $Environment
        }
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 2 -Exactly -ParameterFilter {
            -not $RedirectStandardOutput -and $Environment['OG_C'] -eq 'c'
        }
    }

    It 'expands the placeholders in each client''s Environment values' {
        Start-OgPlaytest -Tag t6 -Port 9100 | Out-Null
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 1 -Exactly -ParameterFilter { $Environment -and $Environment['OG_SLOT'] -eq 'client1@9100' }
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 1 -Exactly -ParameterFilter { $Environment -and $Environment['OG_SLOT'] -eq 'client2@9100' }
    }

    It 'runs the Nth Client entry for client N, and the last entry for a larger N' {
        $r2 = Join-Path $TestDrive 'play-mixed'
        $mixed = @'
            mixed = @{
                Clients   = 3
                Processes = @(
                    @{ Role = 'Client'; Executable = 'bin\game.exe'; Arguments = @('--kind', 'a', '{Index}') }
                    @{ Role = 'Client'; Executable = 'bin\game.exe'; Arguments = @('--kind', 'b', '{Index}') }
                )
            }
'@
        $body = $validBody.Replace("            solo = @{", $mixed + "`n            solo = @{")
        $body | Should -Not -Be $validBody
        New-FakeOgProject $r2 $body | Out-Null
        Push-Location $r2
        try { $r = Start-OgPlaytest -Profile mixed -Tag k } finally { Pop-Location }
        (@($r | ForEach-Object { $_.ArgumentList -join '|' }) -join ',') | Should -Be '--kind|a|1,--kind|b|2,--kind|b|3'
    }

    It 'places each client''s window side by side when PlaceWindow is set' {
        Start-OgPlaytest -Tag t3 -ResX 800 | Out-Null
        Should -Invoke -ModuleName og-framework -CommandName Move-OgProcessWindow -Times 1 -Exactly -ParameterFilter { $Slot -eq 0 -and $Y -eq 40 }
        Should -Invoke -ModuleName og-framework -CommandName Move-OgProcessWindow -Times 1 -Exactly -ParameterFilter { $Slot -eq 1 -and $Y -eq 40 }
        Should -Invoke -ModuleName og-framework -CommandName Move-OgProcessWindow -Times 2 -Exactly
    }

    It '-Profile <ProfileName> starts <Clients> client(s)' -TestCases @(
        @{ ProfileName = 'solo'; Clients = 1 }
        @{ ProfileName = 'duo'; Clients = 2 }
        @{ ProfileName = 'far'; Clients = 2 }
    ) {
        param($ProfileName, $Clients)
        $r = Start-OgPlaytest -Profile $ProfileName -Tag "p-$ProfileName"
        @($r | Where-Object Role -eq 'Client').Count | Should -Be $Clients
        @($r | Where-Object Role -eq 'Server').Count | Should -Be 1
    }

    It 'appends the profile''s ExtraArguments and the command line''s extra arguments' {
        $r = Start-OgPlaytest -Profile far -Tag t4 -Clients 1 -ExtraArgs '-a' -ServerArgs '-s' -ClientArgs '-c' -Port 9000 -ServerLeadSeconds 0
        ($r[0].ArgumentList[-4..-1] -join '|') | Should -Be '--far|t4|-a|-s'
        ($r[1].ArgumentList[-4..-1] -join '|') | Should -Be '--far|t4|-a|-c'
        $r[1].ArgumentList[1] | Should -Be '127.0.0.1:9000'
        Should -Invoke -ModuleName og-framework -CommandName Start-Sleep -Times 0 -Exactly
    }

    It '-Clients overrides the profile' {
        $r = Start-OgPlaytest -Profile solo -Tag t5 -Clients 3
        @($r | Where-Object Role -eq 'Client').Count | Should -Be 3
    }

    It '-Join starts one client, numbered after the existing client logs' {
        $dir = Join-Path $sessions 'live'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        'x' | Set-Content (Join-Path $dir 'client1.log'); 'x' | Set-Content (Join-Path $dir 'client2.log')
        $r = Start-OgPlaytest -Tag live -Join
        @($r).Count | Should -Be 1
        $r.Index | Should -Be 3
        ($r.ArgumentList -join '|') | Should -Be '--connect|127.0.0.1:7777|--name|client3|--x|2580'
    }

    It 'starts nothing and creates no session folder under -WhatIf' {
        Start-OgPlaytest -Tag wi -WhatIf | Should -BeNullOrEmpty
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 0 -Exactly
        Join-Path $sessions 'wi' | Should -Not -Exist
    }

    It 'refuses while the executable runs, unless -Force or -Join' {
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { [pscustomobject]@{ Id = 55; Path = $exe } }
        { Start-OgPlaytest -Tag busy } | Should -Throw "*game.exe (PID 55) is running*"
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 0 -Exactly
        Start-OgPlaytest -Tag busy -Force | Out-Null
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 3 -Exactly
    }

    It 'refuses the Unreal-only <Name>' -TestCases @(
        @{ Name = 'Map'; Splat = @{ Map = '/Game/X' } }
        @{ Name = 'NoEmulation'; Splat = @{ NoEmulation = $true } }
        @{ Name = 'Trace'; Splat = @{ Trace = $true } }
        @{ Name = 'LogLevels'; Splat = @{ LogLevels = @{ A = 'Log' } } }
        @{ Name = 'NoConsole'; Splat = @{ NoConsole = $true } }
        @{ Name = 'EngineRoot'; Splat = @{ EngineRoot = 'C:\UE' } }
    ) {
        param($Name, $Splat)
        { Start-OgPlaytest @Splat } | Should -Throw "*-$Name applies to Unreal projects*"
    }

    It 'fails clearly on an unknown profile' {
        { Start-OgPlaytest -Profile trio } | Should -Throw "*has no playtest profile 'trio'. Profiles: duo, far, solo*"
    }

    It 'fails clearly, before starting anything, on a missing executable' {
        $r2 = Join-Path $TestDrive 'play-missing'
        New-FakeOgProject $r2 ($validBody.Replace("@{ Role = 'Client'; Executable = 'bin\game.exe'", "@{ Role = 'Client'; Executable = 'bin\gone.exe'")) | Out-Null
        Push-Location $r2
        try {
            { Start-OgPlaytest -Tag m } | Should -Throw "*'Playtest.Profiles.duo.Processes``[1``].Executable' 'bin\gone.exe' does not exist*Build it first (ogbuild).*"
            { Start-OgPlaytest -Tag m -WhatIf } | Should -Throw "*'bin\gone.exe' does not exist*"
        }
        finally { Pop-Location }
        Should -Invoke -ModuleName og-framework -CommandName Start-Process -Times 0 -Exactly
    }
}

Describe 'the -WhatIf text of an og-project.psd1' {

    It 'shows each environment change, with placeholders replaced and unset for a $null value' {
        $root = Join-Path $TestDrive 'whatif'
        New-FakeOgProject $root $validBody | Out-Null
        $command = "Import-Module '$moduleRoot\og-framework.psd1'; Set-Location -LiteralPath '$root'; " +
            'Invoke-OgUnrealBuild -Target game -WhatIf; Start-OgPlaytest -Tag w -Clients 1 -WhatIf'
        $text = (& pwsh -NoProfile -NonInteractive -Command $command 2>&1 | Out-String) -replace '\s+', ' '
        $text | Should -BeLike "*Run build step 'game'*set OG_A=$root\a; unset OG_B;*"
        $text | Should -BeLike '*Start client1 of profile*set OG_C=c; set OG_SLOT=client1@7777;*'
    }
}

Describe 'Invoke-OgProcess -Environment' {

    It 'sets and unsets variables for the program only' {
        $env:OG_84A_KEEP = 'outer'
        $env:OG_84A_DROP = 'outer'
        try {
            $log = Join-Path $TestDrive 'env.log'
            $r = & (Get-Module og-framework) {
                param($exe, $log)
                Invoke-OgProcess -FilePath $exe -ArgumentList '/c', 'echo', 'keep=%OG_84A_KEEP%', 'drop=%OG_84A_DROP%' -LogPath $log `
                    -Environment ([ordered]@{ OG_84A_KEEP = 'inner'; OG_84A_DROP = $null })
            } $cmdExe $log
            $r.ExitCode | Should -Be 0
            (Get-Content -LiteralPath $log -Raw) | Should -Match 'keep=inner drop=%OG_84A_DROP%'
            $env:OG_84A_KEEP | Should -Be 'outer'
            $env:OG_84A_DROP | Should -Be 'outer'
        }
        finally {
            Remove-Item Env:OG_84A_KEEP, Env:OG_84A_DROP -ErrorAction SilentlyContinue
        }
    }
}
