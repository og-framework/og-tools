# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester
# New-OgCommit (oggitcommit) with private repos, the tree root and uninitialised submodules
# (og-tools 1.9.0). The tree is OgPrivateTreeFixture.ps1's: top (private) > pub (public) > net (private)
# and core (public); top > ext (private). Trial 51b's scenarios: A (a private and a public change
# together), B (a private-only change), C (a private child inside a public parent, as og-net), D (a
# commit run from a child).

BeforeAll {
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    Import-Module "$moduleRoot\og-framework.psd1" -Force
    . "$PSScriptRoot\OgGitTestHelpers.ps1"
    . "$PSScriptRoot\OgPrivateTreeFixture.ps1"
    Enter-OgGitSandbox -Root (Join-Path $TestDrive 'sandbox')

    function Get-Fixture { Copy-TestFixture -Key 'private-tree' -Builder { New-TestPrivateTree } }

    # top, ext and net private; pub and core public.
    function Set-FixturePrivate { param($Fx) Set-TestPrivateList -Entry $Fx.Url.top, $Fx.Url.ext, $Fx.Url.net | Out-Null }

    function Get-FixtureHeads {
        param($Fx)
        $h = [ordered]@{}
        foreach ($k in 'Project', 'Pub', 'Net', 'Core', 'Ext') { $h[$k] = Get-TestHead $Fx[$k] }
        $h
    }
}

AfterAll {
    Clear-TestPrivateList
    Exit-OgGitSandbox
}

Describe 'New-OgCommit: private repos and public messages' {

    AfterEach { Clear-TestPrivateList }

    It 'scenario C: a change in the private og-net gives its public parent the neutral pin message, with the real og-net entry' {
        $fx = Get-Fixture
        # net's origin is og-net's, in the scp form; the list holds the entry written to the user's file.
        Invoke-TestGit $fx.Net remote set-url origin 'git@github.com:og-framework/og-net' | Out-Null
        Set-TestPrivateList -Entry 'https://github.com/og-framework/og-net.git', $fx.Url.top | Out-Null
        Add-TestStagedChange -Dir $fx.Net
        $before = Get-FixtureHeads $fx

        $r = @(New-OgCommit -Message 'NET SECRET transport tweak' -ProjectRoot $fx.Project)

        Get-TestLastMessage $fx.Net     | Should -Be 'NET SECRET transport tweak'
        Get-TestLastMessage $fx.Pub     | Should -Be 'Update submodule pins'
        Get-TestLastMessage $fx.Project | Should -Be 'NET SECRET transport tweak'
        (Get-TestAllMessages $fx.Pub)   | Should -Not -Match 'SECRET'
        Get-TestHead $fx.Core | Should -Be $before.Core
        Get-TestHead $fx.Ext  | Should -Be $before.Ext
        ($r | Where-Object Path -eq 'pub').Visibility        | Should -Be 'public'
        ($r | Where-Object Path -eq 'pub/extern/net').Visibility | Should -Be 'private'
        # The pin really moved: pub pins net's new HEAD.
        (Invoke-TestGit $fx.Pub ls-tree HEAD -- extern/net) | Should -Match (Get-TestHead $fx.Net)
    }

    It 'scenario C needs no -PublicMessage, and -WhatIf previews the neutral message without committing' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestStagedChange -Dir $fx.Net
        $before = Get-FixtureHeads $fx

        $r = @(New-OgCommit -Message 'NET SECRET' -ProjectRoot $fx.Project -WhatIf)

        ($r | Where-Object Path -eq 'pub/extern/net').Action  | Should -Be 'would-commit'
        ($r | Where-Object Path -eq 'pub/extern/net').Message | Should -Be 'NET SECRET'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
    }

    It 'scenario A: a private and a public change together are refused without -PublicMessage, and nothing is committed' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestStagedChange -Dir $fx.Ext
        Add-TestStagedChange -Dir $fx.Core
        $before = Get-FixtureHeads $fx

        $r = @(New-OgCommit -Message 'EXT SECRET styled swing' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue)

        $r.Count | Should -Be 0
        ($err | Out-String) | Should -Match '-PublicMessage'
        ($err | Out-String) | Should -Match 'core'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
    }

    It 'scenario A with -PublicMessage: every public commit carries only the public text' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestStagedChange -Dir $fx.Ext
        Add-TestStagedChange -Dir $fx.Core

        New-OgCommit -Message 'EXT SECRET styled swing' -PublicMessage 'core: expose the swing phase' -ProjectRoot $fx.Project | Out-Null

        Get-TestLastMessage $fx.Core    | Should -Be 'core: expose the swing phase'
        Get-TestLastMessage $fx.Pub     | Should -Be 'core: expose the swing phase'
        Get-TestLastMessage $fx.Ext     | Should -Be 'EXT SECRET styled swing'
        Get-TestLastMessage $fx.Project | Should -Be 'EXT SECRET styled swing'
        (Get-TestAllMessages $fx.Core)  | Should -Not -Match 'SECRET'
        (Get-TestAllMessages $fx.Pub)   | Should -Not -Match 'SECRET'
    }

    It 'a public repo pinning both a private and a public change takes -PublicMessage, never -PinMessage' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestStagedChange -Dir $fx.Net
        Add-TestStagedChange -Dir $fx.Core

        New-OgCommit -Message 'NET SECRET' -PinMessage 'NET SECRET pins' -PublicMessage 'core work' -ProjectRoot $fx.Project | Out-Null

        Get-TestLastMessage $fx.Net     | Should -Be 'NET SECRET'
        Get-TestLastMessage $fx.Core    | Should -Be 'core work'
        Get-TestLastMessage $fx.Pub     | Should -Be 'core work'
        Get-TestLastMessage $fx.Project | Should -Be 'NET SECRET pins'
    }

    It 'with -PublicMessage, a public repo whose only change is a private pin still gets the neutral message' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestStagedChange -Dir $fx.Net
        Add-TestStagedChange -Dir $fx.Ext

        New-OgCommit -Message 'NET SECRET' -PublicMessage 'public words' -ProjectRoot $fx.Project | Out-Null

        Get-TestLastMessage $fx.Pub     | Should -Be 'Update submodule pins'
        Get-TestLastMessage $fx.Net     | Should -Be 'NET SECRET'
        Get-TestLastMessage $fx.Project | Should -Be 'NET SECRET'
    }

    It 'a public repo with its own change beside a private pin is refused without -PublicMessage' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestStagedChange -Dir $fx.Net
        Add-TestStagedChange -Dir $fx.Pub
        $before = Get-FixtureHeads $fx

        New-OgCommit -Message 'NET SECRET' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue | Out-Null

        ($err | Out-String) | Should -Match '-PublicMessage'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
    }

    It 'scenario B: a change in private repos whose parents are private writes no public commit' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestStagedChange -Dir $fx.Ext
        $before = Get-FixtureHeads $fx

        $r = @(New-OgCommit -Message 'EXT SECRET only' -ProjectRoot $fx.Project)

        @($r | Where-Object Action -eq 'committed').Path -join ',' | Should -Be 'Extensions/ext,'
        Get-TestLastMessage $fx.Ext     | Should -Be 'EXT SECRET only'
        Get-TestLastMessage $fx.Project | Should -Be 'EXT SECRET only'
        Get-TestHead $fx.Pub  | Should -Be $before.Pub
        Get-TestHead $fx.Core | Should -Be $before.Core
        Get-TestHead $fx.Net  | Should -Be $before.Net
    }

    It 'a private pin picked up by the pre-pass (a commit made outside og-tools) gets the neutral message' {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
        Add-TestCommit -Dir $fx.Net -Message 'manual NET SECRET'

        New-OgCommit -Message 'NET SECRET follow-up' -ProjectRoot $fx.Project | Out-Null

        Get-TestLastMessage $fx.Pub | Should -Be 'Update submodule pins'
        (Get-TestAllMessages $fx.Pub) | Should -Not -Match 'SECRET'
    }

    It 'without a private-repo list every repo is public: one line says so and the messages are as before' {
        $fx = Get-Fixture
        Set-TestNoPrivateList
        Add-TestStagedChange -Dir $fx.Net

        $all = @(New-OgCommit -Message 'net tweak' -ProjectRoot $fx.Project 6>&1)

        $lines = @($all | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { "$($_.MessageData)" })
        @($lines | Where-Object { $_ -match 'no private repos configured' }).Count | Should -Be 1
        Get-TestLastMessage $fx.Net     | Should -Be 'net tweak'
        Get-TestLastMessage $fx.Pub     | Should -Be 'net tweak'
        Get-TestLastMessage $fx.Project | Should -Be 'net tweak'
        @($all | Where-Object { $_.PSObject.TypeNames -contains 'Og.CommitResult' } | Where-Object Visibility -eq 'private').Count | Should -Be 0
    }

    It 'a private-repo list that cannot be read refuses the commit: <Case>' -TestCases @(
        @{ Case = 'not a data file'; Text = 'this is not { a psd1' }
        @{ Case = 'an unknown key';  Text = "@{ PrivateRepo = @('x') }" }
        @{ Case = 'an empty entry';  Text = "@{ PrivateRepos = @('') }" }
    ) {
        param($Case, $Text)
        $fx = Get-Fixture
        Set-TestPrivateList -Text $Text | Out-Null
        Add-TestStagedChange -Dir $fx.Net
        $before = Get-FixtureHeads $fx

        New-OgCommit -Message 'x' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue | Out-Null

        ($err | Out-String) | Should -Match 'private-repo list'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
    }
}

Describe 'New-OgCommit: the tree root (scenario D)' {

    BeforeEach { Set-TestNoPrivateList }
    AfterEach  { Clear-TestPrivateList }

    It 'run in a child without -ProjectRoot, it commits up to the outermost superproject and warns' {
        $fx = Get-Fixture
        Add-TestStagedChange -Dir $fx.Net
        $before = Get-FixtureHeads $fx

        Push-Location -LiteralPath $fx.Net
        try { $r = @(New-OgCommit -Message 'from the child' -WarningVariable warn 6>$null) } finally { Pop-Location }

        Get-TestHead $fx.Project | Should -Not -Be $before.Project
        Get-TestLastMessage $fx.Project | Should -Be 'from the child'
        (Invoke-TestGit $fx.Project ls-tree HEAD -- pub) | Should -Match (Get-TestHead $fx.Pub)
        ($warn | Out-String) | Should -Match 'below the tree root'
        ($r | Where-Object Path -eq '').Repo | Should -Be (Split-Path $fx.Project -Leaf)
    }

    It 'with -ProjectRoot set to a child it stops there and warns that the pins above are left behind' {
        $fx = Get-Fixture
        Add-TestStagedChange -Dir $fx.Net
        $before = Get-FixtureHeads $fx

        New-OgCommit -Message 'child only' -ProjectRoot $fx.Pub -WarningVariable warn 6>$null | Out-Null

        Get-TestHead $fx.Pub     | Should -Not -Be $before.Pub
        Get-TestHead $fx.Project | Should -Be $before.Project
        ($warn | Out-String) | Should -Match 'left behind'
    }
}

Describe 'Resolve-OgTreeRoot' {

    It 'returns the current directory unchanged at the top of a repo with no superproject, and warns nothing' {
        $fx = Get-Fixture
        Push-Location -LiteralPath $fx.Project
        try { $out = @(InModuleScope og-framework { Resolve-OgTreeRoot 3>&1 }) } finally { Pop-Location }
        $out.Count | Should -Be 1
        $out[0] | Should -BeExactly $fx.Project
    }

    It 'returns the repo top from a plain subfolder of it, and the current directory outside any repo' {
        $fx = Get-Fixture
        $sub = Join-Path $fx.Project 'docs'
        New-Item -ItemType Directory -Path $sub | Out-Null
        Push-Location -LiteralPath $sub
        try { $root = InModuleScope og-framework { Resolve-OgTreeRoot } } finally { Pop-Location }
        $root | Should -Be $fx.Project

        $outside = New-TestDir 'norepo'
        Push-Location -LiteralPath $outside
        try { $root = InModuleScope og-framework { Resolve-OgTreeRoot } } finally { Pop-Location }
        $root | Should -BeExactly $outside
    }

    It '-KeepCurrentDirectory (Add-OgSubmodule, Remove-OgSubmodule) keeps a child folder and warns' {
        $fx = Get-Fixture
        Push-Location -LiteralPath $fx.Pub
        try {
            $root = InModuleScope og-framework { Resolve-OgTreeRoot -KeepCurrentDirectory -CallerName 'Add-OgSubmodule' 3>&1 }
        } finally { Pop-Location }
        @($root | Where-Object { $_ -is [string] }) | Should -Be $fx.Pub
        (@($root | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }) | Out-String) | Should -Match 'Add-OgSubmodule.*below the tree root'
    }
}

Describe 'New-OgCommit: a submodule folder without .git' {

    BeforeEach { Set-TestNoPrivateList }
    AfterEach  { Clear-TestPrivateList }

    It 'refuses a staged <Case> for a submodule whose folder holds no .git, and commits nothing' -TestCases @(
        @{ Case = 'gitlink change'; Stage = { param($p, $sha) Invoke-TestGit $p update-index --cacheinfo "160000,$sha,libs/child" | Out-Null } }
        @{ Case = 'deletion';       Stage = { param($p, $sha) Invoke-TestGit $p rm -q --cached -- libs/child | Out-Null } }
    ) {
        param($Case, $Stage)
        $p = Copy-TestFixture -Key 'two-level' -Builder { New-TestProject }
        Invoke-TestGit $p.Project submodule deinit -q -f -- libs/child | Out-Null
        (Get-ChildItem -LiteralPath (Join-Path $p.Project 'libs/child') -Force).Count | Should -Be 0
        $before = Get-TestHead $p.Project
        & $Stage $p.Project $before

        $r = @(New-OgCommit -Message 'oops' -ProjectRoot $p.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $r.Count | Should -Be 0
        ($err | Out-String) | Should -Match 'holds no \.git'
        ($err | Out-String) | Should -Match 'libs/child'
        Get-TestHead $p.Project | Should -Be $before
    }

    It 'never treats an empty mount as a repo: the parent commits its own change once, keeping the pin' {
        $p = Copy-TestFixture -Key 'two-level' -Builder { New-TestProject }
        Invoke-TestGit $p.Project submodule deinit -q -f -- libs/child | Out-Null
        $pin = Invoke-TestGit $p.Project ls-tree HEAD -- libs/child
        Add-TestStagedChange -Dir $p.Project -File 'root.txt'

        $r = @(New-OgCommit -Message 'root change' -ProjectRoot $p.Project 6>$null)

        @($r | Where-Object Action -eq 'committed').Count | Should -Be 1
        ($r | Where-Object Action -eq 'committed').Path | Should -Be ''
        ($r | Where-Object Path -eq 'libs/child').Action | Should -Be 'nothing-to-commit'
        Invoke-TestGit $p.Project ls-tree HEAD -- libs/child | Should -Be $pin
        Invoke-TestGit $p.Project rev-list --count HEAD | Should -Be '3'
    }
}

Describe 'ConvertTo-OgRepoKey' {

    It 'gives one key for <Url>' -TestCases @(
        @{ Url = 'https://github.com/og-framework/og-net.git' }
        @{ Url = 'https://github.com/og-framework/og-net' }
        @{ Url = 'https://github.com/OG-Framework/og-net/' }
        @{ Url = 'git@github.com:og-framework/og-net.git' }
        @{ Url = 'ssh://git@github.com/og-framework/og-net.git' }
        @{ Url = 'https://someone@github.com/og-framework/og-net.git' }
    ) {
        param($Url)
        InModuleScope og-framework -Parameters @{ Url = $Url } { param($Url) ConvertTo-OgRepoKey $Url } |
            Should -Be 'github.com/og-framework/og-net'
    }

    It 'keeps different repos and local paths apart, and a drive letter intact' {
        InModuleScope og-framework {
            ConvertTo-OgRepoKey 'https://github.com/og-framework/og-net-tools.git' | Should -Not -Be 'github.com/og-framework/og-net'
            ConvertTo-OgRepoKey 'C:\dev\og\Extensions\Presenter' | Should -Be 'c:/dev/og/extensions/presenter'
            ConvertTo-OgRepoKey 'c:/dev/og/Extensions/Presenter/' | Should -Be 'c:/dev/og/extensions/presenter'
        }
    }
}
