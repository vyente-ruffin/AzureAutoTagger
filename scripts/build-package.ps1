#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Builds released-package.zip: everything in src/ plus the Azure PowerShell modules.

.DESCRIPTION
    The template pulls this zip into the function app during a deploy.
    Run this after any change under src/ or to scripts/modules.psd1, then commit the zip.
    A GitHub check fails when the zip and src/ do not match.

    Zip rules (name, host.json at the top):
    https://learn.microsoft.com/azure/azure-functions/deployment-zip-push

.EXAMPLE
    ./scripts/build-package.ps1
#>
[CmdletBinding()]
param(
    [string]$OutFile
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $OutFile) { $OutFile = Join-Path $repoRoot 'released-package.zip' }
$modules = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'modules.psd1')

$stage = Join-Path ([IO.Path]::GetTempPath()) ("autotagger-package-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    Copy-Item -Path (Join-Path $repoRoot 'src' '*') -Destination $stage -Recurse

    $moduleDir = Join-Path $stage 'Modules'
    New-Item -ItemType Directory -Path $moduleDir -Force | Out-Null
    foreach ($name in ($modules.Keys | Sort-Object)) {
        Write-Host "Saving $name $($modules[$name])"
        Save-PSResource -Name $name -Version $modules[$name] -Repository PSGallery `
            -Path $moduleDir -TrustRepository -SkipDependencyCheck
        if (-not (Test-Path (Join-Path $moduleDir $name $modules[$name]))) {
            throw "Module $name $($modules[$name]) was not saved."
        }
    }

    if (-not (Test-Path (Join-Path $stage 'host.json'))) { throw 'host.json must be at the top of the zip.' }
    if (Test-Path $OutFile) { Remove-Item $OutFile }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory(
        $stage, $OutFile, [IO.Compression.CompressionLevel]::SmallestSize, $false)

    $sizeMb = [math]::Round((Get-Item $OutFile).Length / 1MB, 1)
    Write-Host "Built $OutFile ($sizeMb MB)"
    # GitHub refuses files over 100 MB and warns over 50 MB.
    if ($sizeMb -ge 95) { throw "The zip is $sizeMb MB. GitHub refuses files over 100 MB." }
}
finally {
    Remove-Item -Path $stage -Recurse -Force -ErrorAction SilentlyContinue
}
