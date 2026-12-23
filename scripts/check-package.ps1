#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Fails when released-package.zip does not match src/ and scripts/modules.psd1.

.DESCRIPTION
    The template deploys the zip, not src/. If someone changes src/ and forgets to rebuild
    the zip, the change would never reach Azure. This check catches that. GitHub runs it on
    every pull request.

    To rebuild the zip: ./scripts/build-package.ps1

.EXAMPLE
    ./scripts/check-package.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$zipPath = Join-Path $repoRoot 'released-package.zip'
$srcRoot = Join-Path $repoRoot 'src'
$modules = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'modules.psd1')
$problems = [System.Collections.Generic.List[string]]::new()

if (-not (Test-Path $zipPath)) { throw 'released-package.zip is missing. Run ./scripts/build-package.ps1' }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$sha = [System.Security.Cryptography.SHA256]::Create()
$zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $entries = @{}
    foreach ($entry in $zip.Entries) {
        if ($entry.FullName.EndsWith('/')) { continue }
        $entries[$entry.FullName.Replace('\', '/')] = $entry
    }

    # 1. Every file in src/ is in the zip, byte for byte.
    $sourceFiles = @{}
    foreach ($file in Get-ChildItem -Path $srcRoot -Recurse -File) {
        $relative = [IO.Path]::GetRelativePath($srcRoot, $file.FullName).Replace('\', '/')
        $sourceFiles[$relative] = $true
        if (-not $entries.ContainsKey($relative)) { $problems.Add("In src/ but not in the zip: $relative"); continue }
        $stream = $entries[$relative].Open()
        try { $zipHash = [Convert]::ToHexString($sha.ComputeHash($stream)) } finally { $stream.Dispose() }
        $srcHash = [Convert]::ToHexString($sha.ComputeHash([IO.File]::ReadAllBytes($file.FullName)))
        if ($zipHash -ne $srcHash) { $problems.Add("Differs between src/ and the zip: $relative") }
    }

    # 2. Nothing extra in the zip, apart from the Azure modules.
    $moduleRoots = @($modules.Keys | ForEach-Object { "Modules/$_/" })
    foreach ($name in $entries.Keys) {
        if ($sourceFiles.ContainsKey($name)) { continue }
        if ($moduleRoots | Where-Object { $name.StartsWith($_) }) { continue }
        $problems.Add("In the zip but not in src/: $name")
    }

    # 3. The Azure modules in the zip are the versions scripts/modules.psd1 names.
    foreach ($name in $modules.Keys) {
        $versions = @($entries.Keys | Where-Object { $_.StartsWith("Modules/$name/") } |
            ForEach-Object { ($_ -split '/')[2] } | Sort-Object -Unique)
        if ($versions.Count -ne 1 -or $versions[0] -ne $modules[$name]) {
            $problems.Add("Module $name should be version $($modules[$name]); the zip has: $($versions -join ', ')")
        }
        elseif (-not $entries.ContainsKey("Modules/$name/$($modules[$name])/$name.psd1")) {
            $problems.Add("Module $name is in the zip without its manifest ($name.psd1), so PowerShell cannot load it.")
        }
    }

    # 4. The zip is laid out the way Azure Functions needs it.
    if (-not $entries.ContainsKey('host.json')) { $problems.Add('host.json is not at the top of the zip.') }
}
finally {
    $zip.Dispose()
    $sha.Dispose()
}

if ($problems.Count -gt 0) {
    $problems | ForEach-Object { Write-Host "FAIL  $_" }
    Write-Host 'released-package.zip is out of date. Run ./scripts/build-package.ps1 and commit the zip.'
    exit 1
}
Write-Host "PASS  released-package.zip matches src/ and scripts/modules.psd1 ($([math]::Round((Get-Item $zipPath).Length / 1MB, 1)) MB)"
