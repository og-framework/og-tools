# SPDX-License-Identifier: MPL-2.0
@{
    RootModule        = 'og-framework.psm1'
    ModuleVersion     = '1.10.0'
    GUID              = '70abd67b-8e61-465d-a290-641a2265916e'
    Author            = 'Grahnen92'
    Description       = 'Cross-repo PowerShell toolkit for the og-framework submodule workflow'
    PowerShellVersion = '7.4'

    FunctionsToExport = @(
        'Add-OgChange'
        'Add-OgSubmodule'
        'Get-OgRepoStatus'
        'Install-OgSteamCmd'
        'Invoke-OgLowLevelTest'
        'Invoke-OgUnrealBuild'
        'Invoke-OgUnrealPackage'
        'Merge-OgToMain'
        'New-OgCloneScenario'
        'New-OgCommit'
        'New-OgDedicatedServerLauncher'
        'New-OgFeatureBranch'
        'Publish-OgSteamBuild'
        'Push-OgFramework'
        'Remove-OgSubmodule'
        'Show-OgDiff'
        'Start-OgPlaytest'
        'Sync-OgFramework'
        'Test-OgPinConsistency'
        'Update-LicenseChangeDate'
        'Update-OgLibPin'
        'Update-OgSharedPin'
    )

    AliasesToExport   = @(
        'oggitstatus'
        'oggitsync'
        'oggitadd'
        'oggitsubadd'
        'oggitsubrm'
        'oggitcommit'
        'oggitpush'
        'oggitmerge'
        'oggitdiff'
        'oglltest'
        'oglicstamp'
        'ogsteampublish'
        'ogbuild'
        'ogplaytest'
    )

    CmdletsToExport   = @()
    VariablesToExport = @()

    FormatsToProcess  = @('og-framework.format.ps1xml')
}
