#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Removes AzureAutoTagger from the subscription you are signed in to.

.DESCRIPTION
    Removes, in this order:
      1. the role assignments of the tagger's identity (a template cannot remove these, so this script does)
         https://learn.microsoft.com/azure/role-based-access-control/role-assignments-remove
      2. the tagger's resource group and everything in it (app, storage, logs, event hookup)

    Tags already written on your resources stay. Needs the Azure CLI, signed in (az login).

    Safety: the script stops if the group is not marked as the tagger's, and it will not
    delete a group that holds anything else unless you say yes at the prompt.

.EXAMPLE
    ./scripts/uninstall.ps1 -ResourceGroupName rg-autotagger
#>
[CmdletBinding()]
param(
    [string]$ResourceGroupName = 'rg-autotagger',
    # Skip the question. With -Yes the script refuses a group that holds anything that is not the tagger's.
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

# What the template names its resources, plus the two things Azure adds next to Application Insights by itself.
$taggerNames = '^(id-autotagger-|sttag|log-autotagger-|appi-autotagger-|plan-autotagger-|func-autotagger-|evgt-autotagger-|Failure Anomalies - appi-autotagger-|Application Insights Smart Detection$)'

$subscription = Invoke-Az account show --query name -o tsv
if ((Invoke-Az group exists --name $ResourceGroupName) -ne 'true') {
    Write-Host "Nothing to remove: resource group '$ResourceGroupName' does not exist in '$subscription'."
    Write-Host "If the group was deleted by hand, the tagger's two role assignments on the subscription may be left."
    Write-Host "They show as 'Identity not found' under Access control (IAM) on the subscription. Remove them there."
    return
}
$tag = Invoke-Az group show --name $ResourceGroupName --query 'tags.Application' -o tsv
if ($tag -ne 'AzureAutoTagger') {
    throw "Resource group '$ResourceGroupName' is not tagged Application=AzureAutoTagger. Stopping so nothing else gets deleted."
}

$resources = @(Invoke-Az resource list --resource-group $ResourceGroupName --query '[].name' -o tsv)
$others = @($resources | Where-Object { $_ -notmatch $taggerNames })

$principalIds = @(Invoke-Az identity list --resource-group $ResourceGroupName --query "[?starts_with(name, 'id-autotagger-')].principalId" -o tsv)
$assignmentIds = @()
foreach ($principalId in $principalIds) {
    $assignmentIds += @(Invoke-Az role assignment list --all --assignee $principalId --query '[].id' -o tsv)
}

Write-Host "Subscription:      $subscription"
Write-Host "Resource group:    $ResourceGroupName ($($resources.Count) resources, all will be deleted)"
Write-Host "Role assignments:  $($assignmentIds.Count) (the tagger identity's)"
if ($others.Count -gt 0) {
    Write-Host "NOT the tagger's:  $($others -join ', ')"
    if ($Yes) {
        throw "Resource group '$ResourceGroupName' holds things that are not the tagger's. Nothing removed. Run without -Yes to decide yourself."
    }
}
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
