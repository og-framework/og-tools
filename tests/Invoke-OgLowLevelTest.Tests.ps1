# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester

BeforeAll {
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    Import-Module "$moduleRoot\og-framework.psd1" -Force
}

Describe 'Invoke-OgLowLevelTest (oglltest) suites' {

    It 'maps suite <Suite> to <Exe>.exe under Binaries\Win64\<Exe>' -ForEach @(
        @{ Suite = 'simulation'; Exe = 'OGSimulationTests' }
        @{ Suite = 'brawler';    Exe = 'OGBrawlerTests' }
        @{ Suite = 'brawlerstd'; Exe = 'OGBrawlerStdTests' }
        @{ Suite = 'net';        Exe = 'OGNetTests' }
    ) {
        # No exe in an empty project: the error names the exact path the suite resolves to.
        $project = Join-Path $TestDrive "proj-$Suite"
        New-Item -ItemType Directory -Path $project -Force | Out-Null
        $errs = @()
        Invoke-OgLowLevelTest -Suite $Suite -ProjectRoot $project -ErrorVariable errs -ErrorAction SilentlyContinue
        $errs.Count | Should -Be 1
        "$($errs[0])" | Should -Match ([regex]::Escape("Binaries\Win64\$Exe\$Exe.exe"))
    }

    It 'rejects an unknown suite' {
        { Invoke-OgLowLevelTest -Suite 'nope' -ProjectRoot $TestDrive } | Should -Throw '*does not belong to the set*'
    }
}
