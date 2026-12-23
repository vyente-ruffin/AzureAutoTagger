#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Runs every test in tests/. The same command runs on your machine and in GitHub.

.EXAMPLE
    ./scripts/run-tests.ps1
#>
[CmdletBinding()]
param(
    [string]$PesterVersion = '6.3.0'
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version -eq $PesterVersion })) {
    Write-Host "Getting Pester $PesterVersion"
    Install-PSResource -Name Pester -Version $PesterVersion -Repository PSGallery -TrustRepository -Scope CurrentUser
}
Import-Module Pester -RequiredVersion $PesterVersion

$config = New-PesterConfiguration
$config.Run.Path = Join-Path $PSScriptRoot '..' 'tests'
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
Invoke-Pester -Configuration $config
