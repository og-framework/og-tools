# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester
# New-OgCommit (oggitcommit) with private repos, the tree root and uninitialised submodules
# (og-tools 1.9.0; 1.10.0: a private parent over public work, the plan before any staging, ssh ports).
# The tree is OgPrivateTreeFixture.ps1's: top (private) > pub (public) > net (private)
# and core (public); top > ext (private). The private-parent trial's scenarios: A (a private and a public change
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

    # Every fixture repo's index: each staged entry with its mode and sha, and the staged diff. A repo
    # whose folder holds no .git (deinit) is skipped: git there would answer for its parent.
    function Get-FixtureIndexes {
        param($Fx)
        $lines = foreach ($k in 'Project', 'Pub', 'Net', 'Core', 'Ext') {
            if (-not (Test-Path -LiteralPath (Join-Path $Fx[$k] '.git'))) { "${k}: no .git"; continue }
            "${k}: " + (Invoke-TestGit $Fx[$k] ls-files -s) + ' | ' + (Invoke-TestGit $Fx[$k] diff --cached --name-status)
        }
        $lines -join "`n"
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

Describe 'New-OgCommit: a private parent over public work' {
    # A private repo's commit counts as private only when the repo has its own change or its staged pins
    # advance a private child. A private parent that only advances pins of public children takes the
    # public text, so a public-only change still needs one message.

    BeforeEach {
        $fx = Get-Fixture
        Set-FixturePrivate $fx
    }
    AfterEach { Clear-TestPrivateList }

    It 'a public child with its own change under a private top commits with -Message alone; the top and the child get it' {
        Add-TestStagedChange -Dir $fx.Pub
        $before = Get-FixtureHeads $fx

        $r = @(New-OgCommit -Message 'pub: public work' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $err.Count | Should -Be 0
        @($r | Where-Object Action -eq 'committed').Path -join ',' | Should -Be 'pub,'
        Get-TestLastMessage $fx.Pub     | Should -Be 'pub: public work'
        Get-TestLastMessage $fx.Project | Should -Be 'pub: public work'
        ($r | Where-Object Path -eq '').Visibility | Should -Be 'private'
        (Invoke-TestGit $fx.Project ls-tree HEAD -- pub) | Should -Match (Get-TestHead $fx.Pub)
        foreach ($k in 'Net', 'Core', 'Ext') { Get-TestHead $fx[$k] | Should -Be $before[$k] }
    }

    It 'run from the public child with -Message alone, it widens to the private top and commits' {
        Add-TestStagedChange -Dir $fx.Core

        Push-Location -LiteralPath $fx.Pub
        try { $r = @(New-OgCommit -Message 'core: public work' -ErrorVariable err -ErrorAction SilentlyContinue -WarningVariable warn 6>$null) } finally { Pop-Location }

        $err.Count | Should -Be 0
        ($warn | Out-String) | Should -Match 'below the tree root'
        @($r | Where-Object Action -eq 'committed').Path -join ',' | Should -Be 'pub/libs/core,pub,'
        foreach ($k in 'Core', 'Pub', 'Project') { Get-TestLastMessage $fx[$k] | Should -Be 'core: public work' }
    }

    It 'a change in a private child of the top beside a public change is refused without -PublicMessage, and nothing is committed or staged' {
        Add-TestStagedChange -Dir $fx.Ext
        Add-TestStagedChange -Dir $fx.Pub
        $before = Get-FixtureHeads $fx
        $index  = Get-FixtureIndexes $fx

        $r = @(New-OgCommit -Message 'EXT SECRET' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $r.Count | Should -Be 0
        ($err | Out-String) | Should -Match '-PublicMessage'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
        Get-FixtureIndexes $fx | Should -BeExactly $index
    }

    It 'a private child of the top committed by hand (a pre-pass pin) beside a public change is refused, and every index stays as it was' {
        Add-TestCommit -Dir $fx.Ext -Message 'manual EXT SECRET'
        Add-TestStagedChange -Dir $fx.Core
        $before = Get-FixtureHeads $fx
        $index  = Get-FixtureIndexes $fx

        $r = @(New-OgCommit -Message 'EXT SECRET' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $r.Count | Should -Be 0
        ($err | Out-String) | Should -Match '-PublicMessage'
        ($err | Out-String) | Should -Match 'core'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
        Get-FixtureIndexes $fx | Should -BeExactly $index
        (Invoke-TestGit $fx.Project diff --cached --name-only) | Should -Be ''
    }

    It 'a private top with its own change beside a public change is refused without -PublicMessage' {
        Add-TestStagedChange -Dir $fx.Project
        Add-TestStagedChange -Dir $fx.Pub
        $before = Get-FixtureHeads $fx
        $index  = Get-FixtureIndexes $fx

        $r = @(New-OgCommit -Message 'TOP SECRET' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $r.Count | Should -Be 0
        ($err | Out-String) | Should -Match '-PublicMessage'
        ($err | Out-String) | Should -Match 'pub'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
        Get-FixtureIndexes $fx | Should -BeExactly $index
    }

    It 'a private top advancing a private and a public child pin: refused without -PublicMessage; with it each side gets its own text' {
        Add-TestCommit -Dir $fx.Ext -Message 'manual EXT SECRET'
        Add-TestStagedChange -Dir $fx.Pub
        $before = Get-FixtureHeads $fx
        $index  = Get-FixtureIndexes $fx

        $r = @(New-OgCommit -Message 'EXT SECRET follow-up' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $r.Count | Should -Be 0
        ($err | Out-String) | Should -Match '-PublicMessage'
        (Get-FixtureHeads $fx).Values -join ',' | Should -Be ($before.Values -join ',')
        Get-FixtureIndexes $fx | Should -BeExactly $index

        $r = @(New-OgCommit -Message 'EXT SECRET follow-up' -PublicMessage 'pub: public words' -ProjectRoot $fx.Project 6>$null)

        @($r | Where-Object Action -eq 'committed').Path -join ',' | Should -Be 'pub,'
        Get-TestLastMessage $fx.Pub     | Should -Be 'pub: public words'
        Get-TestLastMessage $fx.Project | Should -Be 'EXT SECRET follow-up'
        (Get-TestAllMessages $fx.Pub)   | Should -Not -Match 'SECRET'
        (Invoke-TestGit $fx.Project ls-tree HEAD -- Extensions/ext) | Should -Match (Get-TestHead $fx.Ext)
        (Invoke-TestGit $fx.Project ls-tree HEAD -- pub) | Should -Match (Get-TestHead $fx.Pub)
    }

    It 'a private-only change (a private child inside a public parent) under the private top is as before: public parents get the neutral message' {
        Add-TestStagedChange -Dir $fx.Net
        $before = Get-FixtureHeads $fx

        $r = @(New-OgCommit -Message 'NET SECRET' -PinMessage 'NET SECRET pins' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $err.Count | Should -Be 0
        @($r | Where-Object Action -eq 'committed').Path -join ',' | Should -Be 'pub/extern/net,pub,'
        Get-TestLastMessage $fx.Net     | Should -Be 'NET SECRET'
        Get-TestLastMessage $fx.Pub     | Should -Be 'Update submodule pins'
        Get-TestLastMessage $fx.Project | Should -Be 'NET SECRET pins'
        (Get-TestAllMessages $fx.Pub)   | Should -Not -Match 'SECRET'
        foreach ($k in 'Core', 'Ext') { Get-TestHead $fx[$k] | Should -Be $before[$k] }
    }
}

Describe 'New-OgCommit: a refused cascade leaves every index as it was' {

    BeforeEach { Set-TestNoPrivateList }
    AfterEach  { Clear-TestPrivateList }

    It 'a .git refusal beside a pin the pre-pass would stage leaves every index unchanged' {
        $fx = Get-Fixture
        Add-TestCommit -Dir $fx.Core -Message 'manual core commit'
        Invoke-TestGit $fx.Project submodule deinit -q -f -- Extensions/ext | Out-Null
        Invoke-TestGit $fx.Project rm -q --cached -- Extensions/ext | Out-Null
        $before = Get-FixtureHeads $fx
        $index  = Get-FixtureIndexes $fx

        $r = @(New-OgCommit -Message 'oops' -ProjectRoot $fx.Project -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $r.Count | Should -Be 0
        ($err | Out-String) | Should -Match 'holds no \.git'
        Get-FixtureIndexes $fx | Should -BeExactly $index
        (Invoke-TestGit $fx.Pub diff --cached --name-only) | Should -Be ''
        Get-TestHead $fx.Project | Should -Be $before.Project
        Get-TestHead $fx.Pub     | Should -Be $before.Pub
    }

    It 'a cascade that is not refused still stages and commits the pre-pass pin' {
        $fx = Get-Fixture
        Add-TestCommit -Dir $fx.Core -Message 'manual core commit'

        New-OgCommit -Message 'pick up core' -ProjectRoot $fx.Project 6>$null | Out-Null

        (Invoke-TestGit $fx.Pub ls-tree HEAD -- libs/core) | Should -Match (Get-TestHead $fx.Core)
        (Invoke-TestGit $fx.Project ls-tree HEAD -- pub)   | Should -Match (Get-TestHead $fx.Pub)
        Get-TestLastMessage $fx.Pub | Should -Be 'pick up core'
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

    It 'drops a port, a user, the scheme, .git and letter case: <Url>' -TestCases @(
        foreach ($form in @(
                'https://github.com/{0}'
                'http://github.com/{0}'
                'https://someone@github.com:443/{0}'
                'ssh://git@github.com/{0}'
                'ssh://git@github.com:22/{0}'
                'ssh://github.com:2222/{0}'
                'git://github.com/{0}'
                'git@github.com:{0}'
            )) {
            foreach ($suffix in '', '.git', '/') {
                $url = ($form -f 'example-org/example-repo') + $suffix
                @{ Url = $url }
                $mixed = ($form -f 'Example-Org/Example-REPO') + $suffix.ToUpperInvariant()
                $mixed = $mixed -replace 'github\.com', 'GitHub.Com' -replace '^[a-z]+(?=://)', { $_.Value.ToUpperInvariant() }
                @{ Url = $mixed }
            }
        }
    ) {
        param($Url)
        InModuleScope og-framework -Parameters @{ Url = $Url } { param($Url) ConvertTo-OgRepoKey $Url } |
            Should -BeExactly 'github.com/example-org/example-repo'
    }

    It 'keeps the scp form''s first path segment, which is never a port, and a file URL''s drive' {
        InModuleScope og-framework {
            ConvertTo-OgRepoKey 'git@github.com:22/example-org/example-repo' | Should -BeExactly 'github.com/22/example-org/example-repo'
            ConvertTo-OgRepoKey 'file://C:/dev/Example' | Should -BeExactly 'c:/dev/example'
            ConvertTo-OgRepoKey 'ssh://git@github.com:22/example-org/other-repo' | Should -Not -Be 'github.com/example-org/example-repo'
        }
    }
}
