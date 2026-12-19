# SPDX-License-Identifier: MPL-2.0
function Invoke-OgProjectBuild {
    <#
    .SYNOPSIS
        ogbuild for a project described by an og-project.psd1: runs its build steps in order.

    .DESCRIPTION
        Invoke-OgUnrealBuild calls this when no .uproject is in the current directory and Find-OgProjectConfig finds an
        og-project.psd1. It checks the working folder and the command of every selected step, then runs the steps in the
        file's order, each once: the command in its working folder with its environment changes, through Invoke-OgProcess.
        {ProjectDir} is replaced in the arguments and the environment values. The output is streamed to the console and teed
        to <LogDirectory>\og_build_<Step>_<yyyyMMdd-HHmmss>.log. It stops at the first step that fails.

        Under -WhatIf it prints each step's command line, working folder and environment changes, and runs nothing.

        Invoke-OgUnrealBuild's Unreal-only parameters (-Configuration, -Platform, -EngineRoot, -Force) are refused.

    .PARAMETER ConfigPath
        The og-project.psd1.

    .PARAMETER BoundParameters
        Invoke-OgUnrealBuild's $PSBoundParameters: -Target selects steps by name (default: every step; the order and
        repeats of the names do not matter), -LogDirectory overrides the file's Build.LogDirectory.

    .OUTPUTS
        One [pscustomobject] per step that ran: Target (the step's name), Command, ExitCode, LogPath and Duration.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [string] $ConfigPath,

        [System.Collections.IDictionary] $BoundParameters = @{}
    )

    $caller = 'Invoke-OgUnrealBuild'
    foreach ($unrealOnly in @('Configuration', 'Platform', 'EngineRoot', 'Force')) {
        if ($BoundParameters.ContainsKey($unrealOnly)) {
            throw "${caller}: -$unrealOnly applies to Unreal projects; this folder builds from '$ConfigPath'."
        }
    }

    $config = Import-OgProjectConfig -Path $ConfigPath
    if (-not $config.Build) {
        throw "${caller}: '$ConfigPath' declares no 'Build'; add Build.Steps to build with ogbuild."
    }

    $steps = @($config.Build.Steps)
    if ($BoundParameters.ContainsKey('Target')) {
        $wanted = @($BoundParameters['Target'])
        foreach ($name in $wanted) {
            if (-not ($config.Build.Steps | Where-Object { $_.Name -eq $name })) {
                throw "${caller}: '$ConfigPath' has no build step '$name'. Steps: $(($config.Build.Steps.Name) -join ', ')."
            }
        }
        $steps = @($config.Build.Steps | Where-Object { $wanted -contains $_.Name })
    }

    $logDir = if ($BoundParameters.ContainsKey('LogDirectory')) {
        $PSCmdlet.GetUnresolvedProviderPathFromPSPath($BoundParameters['LogDirectory'])
    }
    else {
        $config.Build.LogDirectory
    }

    $planned = foreach ($step in $steps) {
        $filePath = Resolve-OgProjectCommand -Command $step.Command -WorkingDirectory $step.WorkingDirectory -Where $step.Where `
            -Key 'Command' -ConfigPath $config.ConfigPath
        $arguments = @($step.Arguments | ForEach-Object { $_.Replace('{ProjectDir}', $config.ConfigDirectory) })
        $environment = [ordered]@{}
        foreach ($name in $step.Environment.Keys) {
            $value = $step.Environment[$name]
            $environment[$name] = if ($null -eq $value) { $null } else { $value.Replace('{ProjectDir}', $config.ConfigDirectory) }
        }
        [pscustomobject]@{ Step = $step; FilePath = $filePath; Arguments = $arguments; Environment = $environment }
    }

    foreach ($plan in $planned) {
        $step = $plan.Step
        $logPath = Join-Path $logDir ("og_build_{0}_{1}.log" -f $step.Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $line = Format-OgProjectCommandLine -FilePath $plan.FilePath -ArgumentList $plan.Arguments `
            -WorkingDirectory $step.WorkingDirectory -Environment $plan.Environment -LogPath $logPath
        if (-not $PSCmdlet.ShouldProcess($line, "Run build step '$($step.Name)'")) { continue }

        Write-Host "Build step '$($step.Name)': $line"
        $result = Invoke-OgProcess -FilePath $plan.FilePath -ArgumentList $plan.Arguments -WorkingDirectory $step.WorkingDirectory `
            -LogPath $logPath -Environment $plan.Environment
        [pscustomobject]@{
            Target   = $step.Name
            Command  = $line
            ExitCode = $result.ExitCode
            LogPath  = $logPath
            Duration = $result.Duration
        }
        if ($result.ExitCode -ne 0) {
            throw "${caller}: build step '$($step.Name)' failed with exit code $($result.ExitCode). Log: $logPath"
        }
    }
}
