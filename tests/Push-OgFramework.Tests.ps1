# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester

BeforeAll {
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    Import-Module "$moduleRoot\og-framework.psd1" -Force
    . "$PSScriptRoot\OgGitTestHelpers.ps1"
    Enter-OgGitSandbox -Root (Join-Path $TestDrive 'sandbox')
}

AfterAll {
    Exit-OgGitSandbox
}

Describe 'Push-OgFramework (oggitpush)' {

    It 'pushes a branch that origin does not have yet with -u (upstream set)' {
        $p     = New-TestProject
        $child = Join-Path $p.Project 'libs/child'
        Invoke-TestGit $child checkout -q -b feat/x | Out-Null
        Add-TestCommit -Dir $child -File 'f.txt' -Message 'feature'

        $results = @(Push-OgFramework -ProjectRoot $p.Project)

        $r = $results | Where-Object Path -eq 'libs/child'
        $r.Action | Should -Be 'pushed'
        $r.Branch | Should -Be 'feat/x'
        Invoke-TestGit $child rev-parse --abbrev-ref 'feat/x@{upstream}' | Should -Be 'origin/feat/x'
        Invoke-TestGit $p.ChildUrl rev-parse refs/heads/feat/x | Should -Be (Invoke-TestGit $child rev-parse HEAD)
    }

    It 'pushes an existing upstream branch without needing -u' {
        $p     = New-TestProject
        $child = Join-Path $p.Project 'libs/child'
        Add-TestCommit -Dir $child -File 'g.txt' -Message 'on main'

        $r = @(Push-OgFramework -ProjectRoot $p.Project) | Where-Object Path -eq 'libs/child'

        $r.Action        | Should -Be 'pushed'
        $r.CommitsPushed | Should -Be 1
        Invoke-TestGit $p.ChildUrl rev-parse refs/heads/main | Should -Be (Invoke-TestGit $child rev-parse HEAD)
    }

    It '-WhatIf names the -u push for a new branch and pushes nothing' {
        $p     = New-TestProject
        $child = Join-Path $p.Project 'libs/child'
        Invoke-TestGit $child checkout -q -b feat/y | Out-Null

        $r = @(Push-OgFramework -ProjectRoot $p.Project -WhatIf) | Where-Object Path -eq 'libs/child'

        $r.Action | Should -Be 'would-push'
        (& git -C $p.ChildUrl rev-parse --verify --quiet refs/heads/feat/y) | Should -BeNullOrEmpty
    }

    It 'pushes deepest-first: every repo before each repo that pins it (a three-level tree with private repos)' {
        # A public pin must never reach origin before the private (or public) commit it names.
        . "$PSScriptRoot\OgPrivateTreeFixture.ps1"
        $fx = New-TestPrivateTree
        Set-TestNoPrivateList
        try {
            foreach ($dir in $fx.Net, $fx.Core, $fx.Ext) { Add-TestStagedChange -Dir $dir }
            New-OgCommit -Message 'cascade' -ProjectRoot $fx.Project 6>$null | Out-Null
        } finally { Clear-TestPrivateList }

        $results = @(Push-OgFramework -ProjectRoot $fx.Project)

        @($results | Where-Object Action -eq 'pushed').Count | Should -Be 5
        $order = @($results.Path)
        for ($i = 0; $i -lt $order.Count; $i++) {
            for ($j = $i + 1; $j -lt $order.Count; $j++) {
                $ancestorFirst = ($order[$i] -eq '') -or $order[$j].StartsWith($order[$i] + '/')
                $ancestorFirst | Should -BeFalse -Because "'$($order[$i])' pins '$($order[$j])' and was pushed before it (order: $($order -join ' > '))"
            }
        }
        foreach ($pair in @(@($fx.Net, $fx.Url.net), @($fx.Pub, $fx.Url.pub), @($fx.Project, $fx.Url.top))) {
            Invoke-TestGit $pair[1] rev-parse refs/heads/main | Should -Be (Invoke-TestGit $pair[0] rev-parse HEAD)
        }
    }
}
