# SPDX-License-Identifier: MPL-2.0
#Requires -Modules Pester

BeforeAll {
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    Import-Module "$moduleRoot\og-framework.psd1" -Force
    . "$PSScriptRoot\OgGitTestHelpers.ps1"
    . "$PSScriptRoot\OgSharedPinFixture.ps1"
    Enter-OgGitSandbox -Root (Join-Path $TestDrive 'sandbox')

    function Get-Fixture { Copy-TestFixture -Key 'shared' -Builder { New-TestSharedPinProjects } }

    # True when the repo at $Dir holds the commit.
    function Test-HasCommit {
        param([string] $Dir, [string] $Sha)
        & git -C $Dir cat-file -e "$Sha^{commit}" 2>$null
        $LASTEXITCODE -eq 0
    }
}

AfterAll {
    Exit-OgGitSandbox
}

Describe 'Update-OgSharedPin' {

    Context '-WhatIf (the dry run)' {
        It 'lists exactly the pins it would move, with from and to, and fetches, checks out and stages nothing' {
            $fx = Get-Fixture
            $c2 = Add-TestLibAdvance -Fx $fx -OnBranch
            $headB = Invoke-TestGit $fx.B rev-parse HEAD

            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -WhatIf)

            $r.Count         | Should -Be 1
            $r[0].Repo       | Should -Be 'lib'
            $r[0].Path       | Should -Be 'extern/lib'
            $r[0].SourcePath | Should -Be 'Plugins/Shell/Source/lib'
            $r[0].From       | Should -Be $fx.LibPin
            $r[0].To         | Should -Be $c2
            $r[0].Action     | Should -Be 'would-move'

            Test-HasCommit -Dir $fx.LibB -Sha $c2 | Should -BeFalse                 # nothing fetched
            Invoke-TestGit $fx.LibB for-each-ref 'refs/remotes/superA' | Should -BeNullOrEmpty
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $fx.LibPin          # nothing checked out
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0                        # nothing staged
            Invoke-TestGit $fx.B rev-parse HEAD | Should -Be $headB
        }

        It 'lists nothing when every shared repo already has the same pin' {
            $fx = Get-Fixture
            @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -WhatIf).Count | Should -Be 0
        }
    }

    Context 'Moving' {
        It 'fetches a commit that exists only in the source checkout (on a branch) by its local path, checks it out and stages the pin, without committing' {
            $fx = Get-Fixture
            $c2 = Add-TestLibAdvance -Fx $fx -OnBranch
            Test-HasCommit -Dir (Join-Path $fx.Remotes 'lib.git') -Sha $c2 | Should -BeFalse   # not on any remote
            $headB = Invoke-TestGit $fx.B rev-parse HEAD

            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B)

            $r.Count     | Should -Be 1
            $r[0].Action | Should -Be 'moved'
            $r[0].To     | Should -Be $c2
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $c2
            Invoke-TestGit $fx.LibB rev-parse 'refs/remotes/superA/work' | Should -Be $c2
            Get-TestStaged -Dir $fx.B | Should -Be @("M`textern/lib")
            Invoke-TestGit $fx.B rev-parse HEAD | Should -Be $headB                  # no commit

            # Once committed (the user's oggitcommit), the trees agree.
            Invoke-TestGit $fx.B commit -q -m 'pin lib' | Out-Null
            @(Test-OgPinConsistency -ProjectRoot $fx.B -CompareRoot $fx.A).Count | Should -Be 0
        }

        It 'fetches a commit that no branch of the source checkout holds (a detached HEAD) by its SHA' {
            $fx = Get-Fixture
            $c2 = Add-TestLibAdvance -Fx $fx                                         # detached, as after a recursive clone
            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B)
            $r[0].Action | Should -Be 'moved'
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $c2
            Get-TestStaged -Dir $fx.B | Should -Be @("M`textern/lib")
        }

        It 'moves nothing and stages nothing when every shared repo already has the same pin' {
            $fx = Get-Fixture
            @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B).Count | Should -Be 0
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0
        }
    }

    Context 'Refusals' {
        It 'refuses a target checkout with uncommitted tracked changes, and moves and stages nothing for it' {
            $fx = Get-Fixture
            $null = Add-TestLibAdvance -Fx $fx -OnBranch
            Set-Content -LiteralPath (Join-Path $fx.LibB 'README.md') -Value 'local edit'

            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -ErrorAction SilentlyContinue)

            $r.Count     | Should -Be 1
            $r[0].Action | Should -Be 'failed'
            $r[0].Error  | Should -Match 'uncommitted'
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $fx.LibPin
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0
        }

        It 'refuses the same folder as source and target' {
            $fx = Get-Fixture
            $errs = @()
            $r = @(Update-OgSharedPin -FromRoot $fx.B -ProjectRoot $fx.B -ErrorVariable errs -ErrorAction SilentlyContinue)
            $r.Count | Should -Be 0
            "$errs" | Should -Match 'same folder'
        }

        It 'refuses, in -WhatIf too, when the repo that would get the pin is on a detached HEAD' {
            $fx = Get-Fixture
            $null = Add-TestLibAdvance -Fx $fx -OnBranch
            Invoke-TestGit $fx.B checkout -q --detach | Out-Null
            $headB = Invoke-TestGit $fx.B rev-parse HEAD

            $w = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -WhatIf -ErrorAction SilentlyContinue)
            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -ErrorAction SilentlyContinue)

            foreach ($x in @($w, $r)) {
                $x.Count     | Should -Be 1
                $x[0].Path   | Should -Be 'extern/lib'
                $x[0].Action | Should -Be 'failed'
                $x[0].Error  | Should -Match 'detached HEAD'
            }
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $fx.LibPin
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0
            Invoke-TestGit $fx.B rev-parse HEAD | Should -Be $headB
        }

        It 'refuses, in -WhatIf too, a repo the source mounts twice at different pins, naming both source paths' {
            $fx = Get-Fixture
            $c2 = Add-TestLibAdvance -Fx $fx -OnBranch
            $libUrl = Join-Path $fx.Remotes 'lib.git'
            Invoke-TestGit $fx.A submodule add -q -- $libUrl extern-a/lib2 | Out-Null
            $lib2 = Join-Path $fx.A 'extern-a/lib2'
            Add-TestCommit -Dir $lib2 -File 'third.txt' -Message 'third'
            $c3 = Invoke-TestGit $lib2 rev-parse HEAD
            Invoke-TestGit $fx.A add -- extern-a/lib2 | Out-Null
            Invoke-TestGit $fx.A commit -q -m 'mount lib twice' | Out-Null

            $w = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -WhatIf -ErrorAction SilentlyContinue)
            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -ErrorAction SilentlyContinue)

            foreach ($x in @($w, $r)) {
                $x.Count         | Should -Be 1
                $x[0].Path       | Should -Be 'extern/lib'
                $x[0].Action     | Should -Be 'failed'
                $x[0].SourcePath | Should -Match ([regex]::Escape('Plugins/Shell/Source/lib'))
                $x[0].SourcePath | Should -Match ([regex]::Escape('extern-a/lib2'))
                $x[0].Error      | Should -Match 'more than once'
                $x[0].Error      | Should -Match $c2.Substring(0, 7)
                $x[0].Error      | Should -Match $c3.Substring(0, 7)
            }
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $fx.LibPin
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0
        }

        It 'refuses a commit the source checkout does not hold, in -WhatIf too, and fetches and stages nothing' {
            $fx = Get-Fixture
            $missing = '1234567890abcdef1234567890abcdef12345678'
            Invoke-TestGit $fx.ShellA update-index --cacheinfo "160000,$missing,Source/lib" | Out-Null
            Invoke-TestGit $fx.ShellA commit -q -m 'pin lib to a missing commit' | Out-Null
            Invoke-TestGit $fx.A add -- Plugins/Shell | Out-Null
            Invoke-TestGit $fx.A commit -q -m 'pin shell' | Out-Null

            $w = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -WhatIf -ErrorAction SilentlyContinue)
            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -ErrorAction SilentlyContinue)

            foreach ($x in @($w, $r)) {
                $x.Count     | Should -Be 1
                $x[0].To     | Should -Be $missing
                $x[0].Action | Should -Be 'failed'
                $x[0].Error  | Should -Match 'not in the source checkout'
            }
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $fx.LibPin
            Invoke-TestGit $fx.LibB for-each-ref 'refs/remotes/superA' | Should -BeNullOrEmpty
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0
        }

        It 'refuses, in -WhatIf too, when the commit is missing and the source checkout is not initialised' {
            $fx = Get-Fixture
            $c2 = Add-TestLibAdvance -Fx $fx -OnBranch
            Invoke-TestGit $fx.ShellA submodule deinit -q -f -- Source/lib | Out-Null      # an empty folder now

            $w = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -WhatIf -ErrorAction SilentlyContinue)
            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -ErrorAction SilentlyContinue)

            foreach ($x in @($w, $r)) {
                $x.Count     | Should -Be 1
                $x[0].To     | Should -Be $c2
                $x[0].Action | Should -Be 'failed'
                $x[0].Error  | Should -Match 'not initialised'
            }
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $fx.LibPin
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0
        }

        It '-WhatIf lists a dirty target checkout as failed, as the real run does' {
            $fx = Get-Fixture
            $null = Add-TestLibAdvance -Fx $fx -OnBranch
            Set-Content -LiteralPath (Join-Path $fx.LibB 'README.md') -Value 'local edit'

            $w = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -WhatIf -ErrorAction SilentlyContinue)

            $w.Count     | Should -Be 1
            $w[0].Action | Should -Be 'failed'
            $w[0].Error  | Should -Match 'uncommitted'
        }
    }

    Context 'Never reports moved when nothing moved' {
        It 'checks the commit out even when the parent''s HEAD already pins it (committed chain behind), then reports moved' {
            # The review's R6: target = superA (lib nested in the shell). The shell, on a branch, has committed c2,
            # but superA's root has not committed the shell's new pin, and the lib checkout sits on the old commit.
            $fx = Get-Fixture
            Invoke-TestGit $fx.ShellA checkout -q -b work | Out-Null
            $c2 = Add-TestLibAdvance -Fx $fx -OnBranch -CommitUpTo shell
            Invoke-TestGit $fx.LibB -c protocol.file.allow=always fetch -q $fx.LibA work | Out-Null
            Invoke-TestGit $fx.LibB checkout -q --detach $c2 | Out-Null
            Invoke-TestGit $fx.B add -- extern/lib | Out-Null
            Invoke-TestGit $fx.B commit -q -m 'B pins c2' | Out-Null
            Invoke-TestGit $fx.LibA checkout -q --detach $fx.LibPin | Out-Null

            $r = @(Update-OgSharedPin -FromRoot $fx.B -ProjectRoot $fx.A -ErrorAction SilentlyContinue)

            $r.Count     | Should -Be 1
            $r[0].Path   | Should -Be 'Plugins/Shell/Source/lib'
            $r[0].Action | Should -Be 'moved'
            Invoke-TestGit $fx.LibA rev-parse HEAD | Should -Be $c2
            Invoke-TestGit $fx.ShellA rev-parse 'HEAD:Source/lib' | Should -Be $c2
        }

        It 'reports failed, not moved, when the pin did not land in the parent' {
            $fx = Get-Fixture
            $null = Add-TestLibAdvance -Fx $fx -OnBranch
            # A stand-in that claims success but stages nothing.
            Mock -ModuleName og-framework Update-OgLibPin { [PSCustomObject]@{ Action = 'staged' } }

            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B -ErrorAction SilentlyContinue)

            $r.Count     | Should -Be 1
            $r[0].Action | Should -Be 'failed'
            $r[0].Error  | Should -Match 'did not land'
            @(Get-TestStaged -Dir $fx.B).Count | Should -Be 0
        }
    }

    Context 'The same repo mounted twice in the target' {
        It 'moves each target path on its own' {
            $fx = Get-Fixture
            $c2 = Add-TestLibAdvance -Fx $fx -OnBranch
            Invoke-TestGit $fx.B submodule add -q -- (Join-Path $fx.Remotes 'lib.git') extern/lib-again | Out-Null
            Invoke-TestGit $fx.B commit -q -m 'mount lib twice' | Out-Null

            $r = @(Update-OgSharedPin -FromRoot $fx.A -ProjectRoot $fx.B)

            $r.Count | Should -Be 2
            @($r | Where-Object Action -eq 'moved').Count | Should -Be 2
            Invoke-TestGit $fx.LibB rev-parse HEAD | Should -Be $c2
            Invoke-TestGit (Join-Path $fx.B 'extern/lib-again') rev-parse HEAD | Should -Be $c2
            Get-TestStaged -Dir $fx.B | Should -Be @("M`textern/lib", "M`textern/lib-again")
        }
    }
}
