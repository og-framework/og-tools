# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester

BeforeAll {
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    Import-Module "$moduleRoot\og-framework.psd1" -Force

    function New-FakeEngine {
        param([string] $Root)
        $batchDir = Join-Path $Root 'Engine\Build\BatchFiles'
        New-Item -ItemType Directory -Path $batchDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $batchDir 'RunUAT.bat') -Value '@exit /b 99'
        Set-Content -LiteralPath (Join-Path $batchDir 'Build.bat') -Value '@exit /b 99'
        $Root
    }

    function New-FakeProject {
        param([string] $Root)
        New-Item -ItemType Directory -Path $Root -Force | Out-Null
        $path = Join-Path $Root 'Arena.uproject'
        Set-Content -LiteralPath $path -Value (@{ FileVersion = 3; EngineAssociation = '{11111111-2222-3333-4444-555555555555}' } | ConvertTo-Json)
        $path
    }
}

Describe 'Invoke-OgUnrealBuild' {

    BeforeAll {
        $script:engine  = New-FakeEngine (Join-Path $TestDrive 'Engine Root')
        $script:project = New-FakeProject (Join-Path $TestDrive 'proj dir')
        $script:buildBat = Join-Path $engine 'Engine\Build\BatchFiles\Build.bat'
    }

    BeforeEach {
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { }
        Mock -ModuleName og-framework -CommandName Invoke-OgProcess -MockWith {
            [pscustomobject]@{ ExitCode = 0; LogPath = $LogPath; Duration = [timespan]::FromSeconds(2) }
        }
    }

    It 'builds <Project>Editor Win64 Development with -NoHotReload by default' {
        $r = Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine
        $expected = @('ArenaEditor', 'Win64', 'Development', "-Project=$project", '-WaitMutex', '-FromMsBuild', '-NoHotReload')
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq $buildBat -and (($ArgumentList -join "`n") -ceq ($expected -join "`n")) -and $WorkingDirectory -eq $engine
        }
        $r.Target | Should -Be 'ArenaEditor'
        $r.ExitCode | Should -Be 0
    }

    It 'expands the shorthands <Short> to <Full>' -TestCases @(
        @{ Short = 'Game';   Full = 'Arena' }
        @{ Short = 'Client'; Full = 'ArenaClient' }
        @{ Short = 'Server'; Full = 'ArenaServer' }
    ) {
        param($Short, $Full)
        Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine -Target $Short -Configuration Shipping | Out-Null
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly -ParameterFilter {
            $ArgumentList[0] -ceq $Full -and $ArgumentList[2] -eq 'Shipping' -and -not ($ArgumentList -contains '-NoHotReload')
        }
    }

    It 'passes other target names verbatim and builds them in order' {
        $r = Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine -Target Editor, OGSimulationTests, OGBrawlerTests
        ($r.Target -join ',') | Should -Be 'ArenaEditor,OGSimulationTests,OGBrawlerTests'
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 3 -Exactly
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly -ParameterFilter {
            $ArgumentList[0] -eq 'OGSimulationTests' -and -not ($ArgumentList -contains '-NoHotReload')
        }
    }

    It 'tees each target to Saved\Logs\og_build_<Target>_<Configuration>_yyyyMMdd-HHmmss.log by default' {
        $r = Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine
        $logDir = Join-Path (Split-Path -Parent $project) 'Saved\Logs'
        $r.LogPath | Should -Match ('^' + [regex]::Escape($logDir) + '\\og_build_ArenaEditor_Development_\d{8}-\d{6}\.log$')
    }

    It 'stops at the first failing target and throws with the log path' {
        Mock -ModuleName og-framework -CommandName Invoke-OgProcess -MockWith {
            [pscustomobject]@{ ExitCode = 6; LogPath = $LogPath; Duration = [timespan]::Zero }
        }
        { Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine -Target Editor, OGSimulationTests } |
            Should -Throw '*building ArenaEditor failed with exit code 6*'
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly
    }

    It 'refuses an Editor target while UnrealEditor runs' {
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { [pscustomobject]@{ Id = 4242 } }
        { Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine } | Should -Throw '*UnrealEditor is running (PID 4242)*'
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 0 -Exactly
    }

    It 'builds a non-Editor target while UnrealEditor runs' {
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { [pscustomobject]@{ Id = 4242 } }
        Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine -Target OGSimulationTests | Out-Null
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly
    }

    It 'builds an Editor target while UnrealEditor runs with -Force' {
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { [pscustomobject]@{ Id = 4242 } }
        Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine -Force | Out-Null
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly
    }

    It 'runs nothing under -WhatIf' {
        Invoke-OgUnrealBuild -ProjectFile $project -EngineRoot $engine -WhatIf | Should -BeNullOrEmpty
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 0 -Exactly
    }

    It 'finds the single .uproject in the current directory' {
        Push-Location (Split-Path -Parent $project)
        try { Invoke-OgUnrealBuild -EngineRoot $engine | Out-Null } finally { Pop-Location }
        Should -Invoke -ModuleName og-framework -CommandName Invoke-OgProcess -Times 1 -Exactly -ParameterFilter {
            $ArgumentList[3] -eq "-Project=$project"
        }
    }

    It 'fails clearly when the current directory has no .uproject' {
        Push-Location $TestDrive
        try { { Invoke-OgUnrealBuild -EngineRoot $engine } | Should -Throw '*found 0 .uproject files*' } finally { Pop-Location }
    }
}

Describe 'Invoke-OgUnrealBuild: the plugin-set guard' {
    # The private-parent trial, T1: after a plugin folder under AdditionalPluginDirectories is filled, UBT says "up to date"
    # and skips the plugin until the .uproject is touched. The guard touches it when the *.uplugin set changed.

    BeforeAll {
        $script:engine = New-FakeEngine (Join-Path $TestDrive 'guard engine')
        . "$PSScriptRoot\OgGitTestHelpers.ps1"
        Enter-OgGitSandbox -Root (Join-Path $TestDrive 'guard-sandbox')

        # A project in <Root>\Game with Plugins\Core and "AdditionalPluginDirectories": ["../Extensions"].
        function New-GuardProject {
            $root = Join-Path $TestDrive ('guard-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
            $game = Join-Path $root 'Game'
            New-Item -ItemType Directory -Path (Join-Path $game 'Plugins\Core') -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $root 'Extensions') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $game 'Plugins\Core\Core.uplugin') -Value '{}'
            $path = Join-Path $game 'Arena.uproject'
            Set-Content -LiteralPath $path -Value (@{ FileVersion = 3; EngineAssociation = '{11111111-2222-3333-4444-555555555555}'
                AdditionalPluginDirectories = @('../Extensions') } | ConvertTo-Json)
            @{ Root = $root; Game = $game; Project = $path; Extensions = Join-Path $root 'Extensions'
               Record = Join-Path $game 'Intermediate\OgTools\PluginSet.txt' }
        }

        $script:old = [datetime]::new(2020, 1, 1)
        function Set-Old { param($Path) (Get-Item -LiteralPath $Path).LastWriteTime = $script:old }
        function Get-Mtime { param($Path) (Get-Item -LiteralPath $Path).LastWriteTime }
    }

    AfterAll { Exit-OgGitSandbox }

    BeforeEach {
        Mock -ModuleName og-framework -CommandName Get-Process -MockWith { }
        # UBT's view: the .uproject's last-write time when Build.bat starts.
        $script:seenAtBuild = [System.Collections.Generic.List[datetime]]::new()
        Mock -ModuleName og-framework -CommandName Invoke-OgProcess -MockWith {
            $p = ($ArgumentList | Where-Object { $_ -like '-Project=*' }).Substring(9)
            $script:seenAtBuild.Add((Get-Item -LiteralPath $p).LastWriteTime)
            [pscustomobject]@{ ExitCode = 0; LogPath = $LogPath; Duration = [timespan]::Zero }
        }
    }

    It 'touches the .uproject before UBT runs when a plugin appears under AdditionalPluginDirectories, and says so' {
        $g = New-GuardProject
        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>$null | Out-Null    # first build: records the set
        Set-Old $g.Project
        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>$null | Out-Null    # nothing changed
        Get-Mtime $g.Project | Should -Be $old

        New-Item -ItemType Directory -Path (Join-Path $g.Extensions 'Presenter') | Out-Null    # the submodule is populated
        Set-Content -LiteralPath (Join-Path $g.Extensions 'Presenter\Presenter.uplugin') -Value '{}'
        $said = @(Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>&1 |
            Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { "$($_.MessageData)" })

        Get-Mtime $g.Project | Should -BeGreaterThan $old
        $seenAtBuild[-1] | Should -BeGreaterThan $old
        ($said -join "`n") | Should -Match 'added: \.\.\\Extensions\\Presenter\\Presenter\.uplugin'
        ($said -join "`n") | Should -Match 'touched Arena\.uproject'
        Get-Content -LiteralPath $g.Record | Should -Contain '..\Extensions\Presenter\Presenter.uplugin'
        Get-Content -LiteralPath $g.Record | Should -Contain 'Plugins\Core\Core.uplugin'
    }

    It 'touches it when a plugin disappears, and leaves the .uproject content unchanged' {
        $g = New-GuardProject
        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>$null | Out-Null
        $content = Get-Content -LiteralPath $g.Project -Raw
        Set-Old $g.Project
        Remove-Item -LiteralPath (Join-Path $g.Game 'Plugins\Core') -Recurse -Force

        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>$null | Out-Null

        Get-Mtime $g.Project | Should -BeGreaterThan $old
        Get-Content -LiteralPath $g.Project -Raw | Should -BeExactly $content
        @(Get-Content -LiteralPath $g.Record | Where-Object { -not $_.StartsWith('#') }).Count | Should -Be 0
    }

    It 'touches it on the first build, when no set was recorded yet' {
        $g = New-GuardProject
        Set-Old $g.Project
        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>$null | Out-Null
        Get-Mtime $g.Project | Should -BeGreaterThan $old
        Test-Path -LiteralPath $g.Record | Should -BeTrue
    }

    It 'does not search inside a plugin folder (as UBT), and ignores a missing additional directory' {
        $g = New-GuardProject
        Remove-Item -LiteralPath $g.Extensions -Recurse -Force
        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>$null | Out-Null
        Set-Old $g.Project
        New-Item -ItemType Directory -Path (Join-Path $g.Game 'Plugins\Core\Nested') | Out-Null
        Set-Content -LiteralPath (Join-Path $g.Game 'Plugins\Core\Nested\Nested.uplugin') -Value '{}'

        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine 6>$null | Out-Null

        Get-Mtime $g.Project | Should -Be $old
    }

    It 'under -WhatIf it neither touches nor records' {
        $g = New-GuardProject
        Set-Old $g.Project
        Invoke-OgUnrealBuild -ProjectFile $g.Project -EngineRoot $engine -WhatIf | Should -BeNullOrEmpty
        Get-Mtime $g.Project | Should -Be $old
        Test-Path -LiteralPath $g.Record | Should -BeFalse
    }

    It 'keeps the record beside the project when git ignores it, and outside the repo when git does not' {
        $saved = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'localappdata'
        try {
            $ignored = New-GuardProject
            Invoke-TestGit $ignored.Root init -q | Out-Null
            Set-Content -LiteralPath (Join-Path $ignored.Game '.gitignore') -Value 'Intermediate/*'
            Invoke-OgUnrealBuild -ProjectFile $ignored.Project -EngineRoot $engine 6>$null | Out-Null
            Test-Path -LiteralPath $ignored.Record | Should -BeTrue

            $tracked = New-GuardProject
            Invoke-TestGit $tracked.Root init -q | Out-Null
            Set-Old $tracked.Project
            Invoke-OgUnrealBuild -ProjectFile $tracked.Project -EngineRoot $engine 6>$null | Out-Null
            Test-Path -LiteralPath $tracked.Record | Should -BeFalse
            $outside = @(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'og-tools\plugin-sets') -Filter 'Arena-*.txt')
            $outside.Count | Should -Be 1
            Get-Content -LiteralPath $outside[0].FullName | Should -Contain 'Plugins\Core\Core.uplugin'
            Get-Mtime $tracked.Project | Should -BeGreaterThan $old
            (Invoke-TestGit $tracked.Root status --porcelain --untracked-files=all) | Should -Not -Match 'PluginSet'
        } finally { $env:LOCALAPPDATA = $saved }
    }
}
