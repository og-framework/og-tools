# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester

BeforeAll {
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    Import-Module "$moduleRoot\og-framework.psd1" -Force
    . "$PSScriptRoot\OgGitTestHelpers.ps1"
    . "$PSScriptRoot\OgSharedPinFixture.ps1"
    Enter-OgGitSandbox -Root (Join-Path $TestDrive 'sandbox')

    function Get-Fixture { Copy-TestFixture -Key 'shared' -Builder { New-TestSharedPinProjects } }
}

AfterAll {
    Exit-OgGitSandbox
}

Describe 'Canonical owners: Get-OgRepoStatus RemoteOk and check 3' {

    BeforeAll {
        # One lone repo; each case points its origin somewhere else (no remote is ever contacted).
        $script:lone = New-TestDir 'owners'
        Invoke-TestGit $script:lone init -q | Out-Null
        Add-TestCommit -Dir $script:lone -File 'README.md' -Message 'initial'
        Invoke-TestGit $script:lone remote add origin 'https://github.com/example-owner/example-repo.git' | Out-Null

        function Get-TestRemoteOk {
            param([Parameter(Mandatory)] [string] $Url)
            Invoke-TestGit $script:lone remote set-url origin $Url | Out-Null
            (Get-OgRepoStatus -ProjectRoot $script:lone).RemoteOk
        }
    }

    BeforeEach {
        $script:savedOwners = $env:OG_TOOLS_CANONICAL_OWNERS
        Remove-Item env:OG_TOOLS_CANONICAL_OWNERS -ErrorAction SilentlyContinue
    }

    AfterEach {
        if ($null -eq $script:savedOwners) { Remove-Item env:OG_TOOLS_CANONICAL_OWNERS -ErrorAction SilentlyContinue }
        else { $env:OG_TOOLS_CANONICAL_OWNERS = $script:savedOwners }
    }

    It 'an og-brawler origin is RemoteOk true, and check 3 reports nothing' {
        Get-TestRemoteOk 'https://github.com/og-brawler/example-repo.git' | Should -BeTrue
        @(Test-OgPinConsistency -ProjectRoot $script:lone).Count | Should -Be 0
        $global:LASTEXITCODE | Should -Be 0
    }

    It 'an og-framework origin is still RemoteOk true' {
        Get-TestRemoteOk 'https://github.com/og-framework/example-repo.git' | Should -BeTrue
    }

    It 'another owner is RemoteOk false, and check 3 warns with a reason listing the canonical owners' {
        Get-TestRemoteOk 'https://github.com/example-owner/example-repo.git' | Should -BeFalse
        $v = @(Test-OgPinConsistency -ProjectRoot $script:lone)
        $v.Count       | Should -Be 1
        $v[0].Severity | Should -Be 'warning'
        $v[0].Reason   | Should -BeLike 'RemoteOk=False:*canonical owner (og-framework, og-brawler)*'
        $global:LASTEXITCODE | Should -Be 1
    }

    It 'the owner compares case-insensitively' {
        Get-TestRemoteOk 'https://github.com/OG-Brawler/example-repo.git' | Should -BeTrue
    }

    It 'the URL form stays strict: <Url> is RemoteOk false' -ForEach @(
        @{ Url = 'git@github.com:og-brawler/example-repo.git' }
        @{ Url = 'ssh://git@github.com/og-brawler/example-repo.git' }
        @{ Url = 'http://github.com/og-brawler/example-repo.git' }
        @{ Url = 'https://github.com/og-brawler/example-repo' }
        @{ Url = 'https://github.com/og-brawler/nested/example-repo.git' }
        @{ Url = 'https://example.com/og-brawler/example-repo.git' }
        @{ Url = 'https://github.com/og-brawler-other/example-repo.git' }
    ) {
        Get-TestRemoteOk $Url | Should -BeFalse
    }

    It 'with OG_TOOLS_CANONICAL_OWNERS=example-owner, only example-owner is canonical' {
        $env:OG_TOOLS_CANONICAL_OWNERS = 'example-owner'
        Get-TestRemoteOk 'https://github.com/example-owner/example-repo.git' | Should -BeTrue
        Get-TestRemoteOk 'https://github.com/og-framework/example-repo.git'  | Should -BeFalse
        Get-TestRemoteOk 'https://github.com/og-brawler/example-repo.git'    | Should -BeFalse
        @(Test-OgPinConsistency -ProjectRoot $script:lone)[0].Reason | Should -BeLike '*canonical owner (example-owner)*'
    }

    It 'OG_TOOLS_CANONICAL_OWNERS is a comma-separated list with whitespace trimmed' {
        $env:OG_TOOLS_CANONICAL_OWNERS = ' example-owner , other-owner '
        Get-TestRemoteOk 'https://github.com/example-owner/example-repo.git' | Should -BeTrue
        Get-TestRemoteOk 'https://github.com/other-owner/example-repo.git'   | Should -BeTrue
        Get-TestRemoteOk 'https://github.com/og-brawler/example-repo.git'    | Should -BeFalse
    }

    It 'a malformed OG_TOOLS_CANONICAL_OWNERS (<Value>) is an error naming the variable' -ForEach @(
        @{ Value = 'example-owner,,other-owner' }
        @{ Value = 'example-owner,' }
        @{ Value = ' ' }
        @{ Value = 'example-owner/example-repo' }
        @{ Value = 'https://github.com/example-owner' }
        @{ Value = '-example-owner' }
        @{ Value = 'example--owner' }
        @{ Value = 'e' * 40 }
    ) {
        $env:OG_TOOLS_CANONICAL_OWNERS = $Value
        { Get-OgRepoStatus -ProjectRoot $script:lone } | Should -Throw '*OG_TOOLS_CANONICAL_OWNERS*'
        { Test-OgPinConsistency -ProjectRoot $script:lone } | Should -Throw '*OG_TOOLS_CANONICAL_OWNERS*'
    }
}

Describe 'Test-OgPinConsistency -CompareRoot (shared repos across two superprojects)' {

    It 'passes with an empty pipeline and exit code 0 when every shared repo has the same pin' {
        $fx = Get-Fixture
        $v = @(Test-OgPinConsistency -ProjectRoot $fx.B -CompareRoot $fx.A)
        $v.Count | Should -Be 0
        $global:LASTEXITCODE | Should -Be 0
    }

    It '-IncludeEqual lists each shared repo once, matched by its remote, with the same pin on both sides' {
        $fx = Get-Fixture
        $rows = @(Test-OgPinConsistency -ProjectRoot $fx.B -CompareRoot $fx.A -IncludeEqual)
        $rows.Count | Should -Be 2
        $lib = $rows | Where-Object Lib -eq 'lib'
        $lib.Severity | Should -Be 'info'
        $lib.PathA    | Should -Be 'extern/lib'
        $lib.PathB    | Should -Be 'Plugins/Shell/Source/lib'
        $lib.ShaA     | Should -Be $fx.LibPin
        $lib.ShaB     | Should -Be $fx.LibPin
        ($rows | Where-Object Lib -eq 'other').ShaA | Should -Be $fx.OtherPin
        $global:LASTEXITCODE | Should -Be 0
    }

    It 'reports a planted mismatch as an error naming both paths and both commits, and sets exit code 1' {
        $fx = Get-Fixture
        $c2 = Add-TestLibAdvance -Fx $fx
        $v = @(Test-OgPinConsistency -ProjectRoot $fx.B -CompareRoot $fx.A)
        $v.Count       | Should -Be 1
        $v[0].Lib      | Should -Be 'lib'
        $v[0].Severity | Should -Be 'error'
        $v[0].PathA    | Should -Be 'extern/lib'
        $v[0].ShaA     | Should -Be $fx.LibPin
        $v[0].PathB    | Should -Be 'Plugins/Shell/Source/lib'
        $v[0].ShaB     | Should -Be $c2
        $global:LASTEXITCODE | Should -Be 1
    }

    It 'reads committed pins only: a moved checkout, a pin committed only in the inner parent, and a staged root bump are not pins' {
        $fx = Get-Fixture
        # lib's checkout moves and the shell commits the pin, but superA's root still pins the old shell commit.
        $null = Add-TestLibAdvance -Fx $fx -CommitUpTo shell
        Invoke-TestGit $fx.A add -- Plugins/Shell | Out-Null     # staged, not committed
        $v = @(Test-OgPinConsistency -ProjectRoot $fx.B -CompareRoot $fx.A)
        $v.Count | Should -Be 0
        $global:LASTEXITCODE | Should -Be 0
    }

    It 'reports a shared repo that one superproject declares but has not committed a pin for' {
        $fx = Get-Fixture
        $shellUrl = Join-Path $fx.Remotes 'shell.git'
        Invoke-TestGit $fx.B submodule add -q -- $shellUrl extern/shell | Out-Null   # staged only
        $v = @(Test-OgPinConsistency -ProjectRoot $fx.B -CompareRoot $fx.A)
        # The staged shell, and the lib its .gitmodules declares inside it (no committed pin either).
        $v.Count | Should -Be 2
        $shell = $v | Where-Object Lib -eq 'shell'
        $shell.Severity | Should -Be 'error'
        $shell.PathA    | Should -Be 'extern/shell'
        $shell.ShaA     | Should -BeNullOrEmpty
        $shell.ShaB     | Should -Match '^[0-9a-f]{40}$'
        # Uninitialised (an empty folder): matched by its .gitmodules URL, not by the shell git answers for there.
        $nested = $v | Where-Object PathA -eq 'extern/shell/Source/lib'
        $nested.Lib      | Should -Be 'lib'
        $nested.PathB    | Should -Be 'Plugins/Shell/Source/lib'
        $nested.Severity | Should -Be 'error'
        $nested.ShaA     | Should -BeNullOrEmpty
        $global:LASTEXITCODE | Should -Be 1
    }

    It 'fails, rather than passing vacuously, when the two trees share no repo' {
        $fx = Get-Fixture
        $lone = New-TestDir 'lone'
        Invoke-TestGit $lone init -q | Out-Null
        Add-TestCommit -Dir $lone -File 'README.md' -Message 'initial'
        $v = @(Test-OgPinConsistency -ProjectRoot $lone -CompareRoot $fx.A)
        $v.Count       | Should -Be 1
        $v[0].Severity | Should -Be 'error'
        $v[0].Reason   | Should -Match 'No shared repo'
        $global:LASTEXITCODE | Should -Be 1
    }
}
