#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Fails when azuredeploy.json and the code under src/ disagree.

.DESCRIPTION
    Two things live in both places and must match:
      1. The list of operations that never get tags. The template uses it so Event Grid
         does not send those events; the code uses it as a second guard.
      2. The function the event hookup points at. It must exist under src/.

    GitHub runs this on every pull request.

.EXAMPLE
    ./scripts/check-template.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$templatePath = Join-Path $repoRoot 'azuredeploy.json'
$problems = [System.Collections.Generic.List[string]]::new()

try { $template = Get-Content $templatePath -Raw | ConvertFrom-Json -AsHashtable -Depth 100 }
catch { throw "azuredeploy.json is not valid JSON: $($_.Exception.Message)" }

function Find-Nodes($node, [scriptblock]$match) {
    # Walks the whole template and returns every object the match block says yes to.
    if ($node -is [System.Collections.IDictionary]) {
        if (& $match $node) { $node }
        foreach ($value in $node.Values) { Find-Nodes $value $match }
    }
    elseif ($node -is [System.Collections.IEnumerable] -and $node -isnot [string]) {
        foreach ($item in $node) { Find-Nodes $item $match }
    }
}

# 1. The skip list.
Import-Module (Join-Path $repoRoot 'src' 'Modules' 'TagRules' 'TagRules.psd1') -Force
$codeList = @((Get-TagRules).SkippedOperations | Sort-Object)
$holders = @(Find-Nodes $template { param($n) $n.ContainsKey('skippedOperations') })
if ($holders.Count -ne 1) {
    $problems.Add("Expected one 'skippedOperations' list in azuredeploy.json, found $($holders.Count).")
}
else {
    $templateList = @($holders[0]['skippedOperations'] | Sort-Object)
    $onlyInCode = @($codeList | Where-Object { $_ -cnotin $templateList })
    $onlyInTemplate = @($templateList | Where-Object { $_ -cnotin $codeList })
    foreach ($name in $onlyInCode) { $problems.Add("Skipped in src/Modules/TagRules/TagRules.psm1 but not in azuredeploy.json: $name") }
    foreach ($name in $onlyInTemplate) { $problems.Add("Skipped in azuredeploy.json but not in src/Modules/TagRules/TagRules.psm1: $name") }
    # Event Grid allows 25 values across all advanced filters of one event hookup.
    # https://learn.microsoft.com/azure/event-grid/event-filtering#limitations
    if ($templateList.Count + 1 -gt 25) { $problems.Add("The event filters hold $($templateList.Count + 1) values. Event Grid allows 25.") }
}

# 2. The event hookup filters on the skip list and points at a function that exists.
$hookups = @(Find-Nodes $template { param($n) "$($n['type'])" -eq 'Microsoft.EventGrid/systemTopics/eventSubscriptions' })
if ($hookups.Count -ne 1) {
    $problems.Add("Expected one event hookup in azuredeploy.json, found $($hookups.Count).")
}
else {
    $target = "$($hookups[0]['properties']['destination']['properties']['resourceId'])"
    if ($target -notmatch "/functions/(\w+)'\)\]$") {
        $problems.Add("Could not read the function name from the event hookup: $target")
    }
    elseif (-not (Test-Path (Join-Path $repoRoot 'src' $Matches[1] 'function.json'))) {
        $problems.Add("The event hookup points at function '$($Matches[1])', but src/$($Matches[1])/function.json does not exist.")
    }
    $filters = @($hookups[0]['properties']['filter']['advancedFilters'])
    $operationFilter = @($filters | Where-Object { $_['key'] -eq 'data.operationName' })
    if ($operationFilter.Count -ne 1 -or "$($operationFilter[0]['values'])" -ne "[variables('skippedOperations')]") {
        $problems.Add("The event hookup must filter data.operationName with [variables('skippedOperations')].")
    }
    if (-not ($filters | Where-Object { $_['key'] -eq 'data.claims.appid' })) {
        $problems.Add("The event hookup must leave out the tagger's own writes (filter on data.claims.appid).")
    }
}

if ($problems.Count -gt 0) {
    $problems | ForEach-Object { Write-Host "FAIL  $_" }
    exit 1
}
Write-Host "PASS  azuredeploy.json and src/ agree ($($codeList.Count) skipped operations, event hookup -> $($Matches[1]))"
