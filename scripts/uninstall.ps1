#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Removes AzureAutoTagger from the subscription you are signed in to.

.DESCRIPTION
    Removes, in this order:
      1. the tagger's role assignments (a template cannot remove these, so this script does)
         https://learn.microsoft.com/azure/role-based-access-control/role-assignments-remove
      2. the tagger's resource group and everything in it (app, storage, logs, event hookup)

    Tags already written on your resources stay. Needs the Azure CLI, signed in (az login).

.EXAMPLE
    ./scripts/uninstall.ps1 -ResourceGroupName rg-autotagger
#>
[CmdletBinding()]
param(
    [string]$ResourceGroupName = 'rg-autotagger',
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'

function Invoke-Az {
    # Runs an az command and returns its text output. On failure, throws with az's own error text.
    $errorFile = [IO.Path]::GetTempFileName()
    try {
        $output = az @args 2>$errorFile
        if ($LASTEXITCODE -ne 0) {
            throw "az $($args[0..2] -join ' ') failed: $((Get-Content $errorFile -Raw) -replace '\s+', ' ')"
        }
    }
    finally { Remove-Item $errorFile -ErrorAction SilentlyContinue }
    $output
}

$subscription = Invoke-Az account show --query name -o tsv
if ((Invoke-Az group exists --name $ResourceGroupName) -ne 'true') {
    Write-Host "Nothing to remove: resource group '$ResourceGroupName' does not exist in '$subscription'."
    return
}
$tag = Invoke-Az group show --name $ResourceGroupName --query 'tags.Application' -o tsv
if ($tag -ne 'AzureAutoTagger') {
    throw "Resource group '$ResourceGroupName' is not tagged Application=AzureAutoTagger. Stopping so nothing else gets deleted."
}

$principalIds = @(Invoke-Az identity list --resource-group $ResourceGroupName --query '[].principalId' -o tsv)
$assignmentIds = @()
foreach ($principalId in $principalIds) {
    $assignmentIds += @(Invoke-Az role assignment list --all --assignee $principalId --query '[].id' -o tsv)
}

Write-Host "Subscription:      $subscription"
Write-Host "Resource group:    $ResourceGroupName (and everything in it)"
Write-Host "Role assignments:  $($assignmentIds.Count)"
if (-not $Yes) {
    $answer = Read-Host 'Remove these? Type yes'
    if ($answer -ne 'yes') { Write-Host 'Nothing removed.'; return }
}

if ($assignmentIds.Count -gt 0) {
    Invoke-Az role assignment delete --ids @assignmentIds | Out-Null
    Write-Host "Removed $($assignmentIds.Count) role assignment(s)."
}
Invoke-Az group delete --name $ResourceGroupName --yes | Out-Null
Write-Host "Removed resource group '$ResourceGroupName'."
