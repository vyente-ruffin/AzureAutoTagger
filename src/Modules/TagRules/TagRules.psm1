# The tagging rules for AzureAutoTagger. Both functions call into this file.
#
#   AutoTagger     runs on every "resource changed" event  -> LastModifiedBy, LastModifiedOn
#   CreatedTagger  runs every five minutes                  -> CreatedBy, CreatedOn
#
# Why two: an event says who changed a resource, but not whether that change made it.
# Microsoft's change records do say "Create", so the creator comes from them.
# https://learn.microsoft.com/azure/governance/resource-graph/changes/get-resource-changes

# Operations that never get tags (machine noise, and the tagger's own tag writes).
$script:SkippedOperations = @(
    'Microsoft.Resources/tags/write'
    'Microsoft.EventGrid/eventSubscriptions/write'
    'Microsoft.EventGrid/systemTopics/write'
    'Microsoft.HybridCompute/machines/write'
    'Microsoft.HybridCompute/machines/extensions/write'
    'Microsoft.Maintenance/configurationAssignments/write'
    'Microsoft.Maintenance/updates/write'
    'Microsoft.GuestConfiguration/guestConfigurationAssignments/write'
    'Microsoft.GuestConfiguration/configurationassignments/write'
    'Microsoft.PolicyInsights/policyStates/write'
    'Microsoft.PolicyInsights/attestations/write'
    'Microsoft.Compute/virtualMachines/extensions/write'
    'Microsoft.Compute/virtualMachines/installPatches/action'
    'Microsoft.Compute/virtualMachines/assessPatches/action'
    'Microsoft.Compute/virtualMachines/updateState/write'
    'Microsoft.Compute/restorePointCollections/restorePoints/write'
    'Microsoft.RecoveryServices/backup/write'
)
$script:SkippedOperationPatterns = @(
    'Microsoft.RecoveryServices/backup/*'
)

# Only these resource types get tags.
$script:IncludedTypes = @(
    'Microsoft.Compute/virtualMachines'
    'Microsoft.Compute/virtualMachineScaleSets'
    'Microsoft.Storage/storageAccounts'
    'Microsoft.Sql/servers'
    'Microsoft.Sql/servers/databases'
    'Microsoft.KeyVault/vaults'
    'Microsoft.Network/virtualNetworks'
    'Microsoft.Network/networkSecurityGroups'
    'Microsoft.Network/publicIPAddresses'
    'Microsoft.Network/loadBalancers'
    'Microsoft.Network/applicationGateways'
    'Microsoft.Network/trafficManagerProfiles'
    'Microsoft.Web/sites'
    'Microsoft.Web/serverfarms'
    'Microsoft.ContainerService/managedClusters'
    'Microsoft.OperationalInsights/workspaces'
    'Microsoft.DocumentDB/databaseAccounts'
    'Microsoft.AppConfiguration/configurationStores'
    'Microsoft.EventHub/namespaces'
    'Microsoft.ServiceBus/namespaces'
    'Microsoft.Relay/namespaces'
    'Microsoft.Cache/Redis'
    'Microsoft.Search/searchServices'
    'Microsoft.SignalRService/SignalR'
    'Microsoft.DataFactory/factories'
    'Microsoft.Logic/workflows'
    'Microsoft.MachineLearningServices/workspaces'
    'Microsoft.Insights/components'
    'Microsoft.Automation/automationAccounts'
    'Microsoft.RecoveryServices/vaults'
)

# Resources of a listed type that Azure will not let anyone tag.
# "The Master database doesn't support tags":
# https://learn.microsoft.com/azure/azure-resource-manager/management/tag-support#microsoftsql
$script:CannotHoldTagsPatterns = @(
    '/providers/Microsoft\.Sql/servers/[^/]+/databases/master$'
)

$script:EmailClaim = 'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress'

# Most resources hold 50 tags. A few hold fewer.
# https://learn.microsoft.com/azure/azure-resource-manager/management/tag-resources#limitations
$script:DefaultTagLimit = 50
$script:LowerTagLimits = @{ 'Microsoft.Automation/automationAccounts' = 15 }
$script:MaxTagValueLength = 256

# How far back CreatedTagger looks for "Create" records.
$script:LookBackHours = 24

function Get-TagRules {
    <# The lists above, for the tests and for anyone who wants to read them. #>
    [CmdletBinding()]
    param()
    @{
        SkippedOperations        = $script:SkippedOperations
        SkippedOperationPatterns = $script:SkippedOperationPatterns
        IncludedTypes            = $script:IncludedTypes
        LookBackHours            = $script:LookBackHours
    }
}

function Get-Value {
    <# Reads $From.a.b.c safely. Works on hashtables and objects, and never fails on a missing step. #>
    param($From, [string[]]$Path)
    $current = $From
    foreach ($key in $Path) {
        if ($null -eq $current) { return $null }
        if ($current -is [System.Collections.IDictionary]) {
            $match = @($current.Keys | Where-Object { $_ -eq $key })
            $current = if ($match.Count -gt 0) { $current[$match[0]] } else { $null }
        }
        else {
            $property = $current.PSObject.Properties[$key]
            $current = if ($property) { $property.Value } else { $null }
        }
    }
    $current
}

function ConvertTo-UtcStamp {
    <# Any time value -> '2026-12-22T18:04:07Z' (UTC, whole seconds). $null when it is not a time. #>
    param($Time)
    if ($null -eq $Time -or [string]::IsNullOrWhiteSpace("$Time")) { return $null }
    if ($Time -is [datetimeoffset]) {
        $utc = $Time.UtcDateTime
    }
    elseif ($Time -is [datetime]) {
        $utc = if ($Time.Kind -eq [DateTimeKind]::Unspecified) {
            [datetime]::SpecifyKind($Time, [DateTimeKind]::Utc)
        }
        else { $Time.ToUniversalTime() }
    }
    else {
        $parsed = [datetimeoffset]::MinValue
        $ok = [datetimeoffset]::TryParse([string]$Time, [cultureinfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)
        if (-not $ok) { return $null }
        $utc = $parsed.UtcDateTime
    }
    $utc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture)
}

function Get-ResourceTypeFromId {
    <# '/subscriptions/x/resourceGroups/rg/providers/Microsoft.Sql/servers/s/databases/d' -> 'Microsoft.Sql/servers/databases' #>
    param([string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return $null }
    $marker = '/providers/'
    $start = $ResourceId.LastIndexOf($marker, [StringComparison]::OrdinalIgnoreCase)
    if ($start -lt 0) { return $null }
    $parts = @($ResourceId.Substring($start + $marker.Length).Trim('/') -split '/')
    # namespace, then pairs of type and name
    if ($parts.Count -lt 3 -or $parts.Count % 2 -eq 0) { return $null }
    $types = for ($i = 1; $i -lt $parts.Count; $i += 2) { $parts[$i] }
    "$($parts[0])/$($types -join '/')"
}

function Test-CannotHoldTags {
    <# True for the few resources of a listed type that Azure will not let anyone tag. #>
    param([string]$ResourceId)
    foreach ($pattern in $script:CannotHoldTagsPatterns) {
        if ($ResourceId -match $pattern) { return $true }
    }
    $false
}

function Test-SkippedOperation {
    param([string]$OperationName)
    if ($OperationName -in $script:SkippedOperations) { return $true }
    foreach ($pattern in $script:SkippedOperationPatterns) {
        if ($OperationName -like $pattern) { return $true }
    }
    $false
}

function Format-AppId {
    param([string]$AppId)
    $guid = [guid]::Empty
    if ([guid]::TryParse($AppId, [ref]$guid)) { return "App ID $($guid.ToString())" }
    "App ID $($AppId.Trim())"
}

function Limit-TagValue {
    param([string]$Value)
    $text = $Value.Trim()
    if ($text.Length -gt $script:MaxTagValueLength) { $text = $text.Substring(0, $script:MaxTagValueLength) }
    $text
}

function Get-EventCaller {
    <# Who made the change, from the event: name, then email, then app ID. $null when the event has none. #>
    param($Claims)
    foreach ($claim in @('name', $script:EmailClaim)) {
        $value = Get-Value $Claims @($claim)
        if (-not [string]::IsNullOrWhiteSpace("$value")) { return Limit-TagValue "$value" }
    }
    $appId = Get-Value $Claims @('appid')
    if (-not [string]::IsNullOrWhiteSpace("$appId")) { return Format-AppId "$appId" }
    $null
}

function Get-RecordCreator {
    <# Who made the resource, from a change record: an email for a person, an app ID for an app. $null when Azure does not say. #>
    param([string]$ChangedBy)
    $value = "$ChangedBy".Trim()
    if ($value -eq '' -or $value -in @('System', 'Unspecified')) { return $null }
    $guid = [guid]::Empty
    if ([guid]::TryParse($value, [ref]$guid)) { return Format-AppId $value }
    Limit-TagValue $value
}

function Connect-Tagger {
    <# Signs in as the tagger's managed identity, once per process. A failure here fails the run. #>
    if (Get-AzContext) { return }
    Disable-AzContextAutosave -Scope Process | Out-Null
    Connect-AzAccount -Identity -AccountId $env:AZURE_CLIENT_ID -Subscription $env:TAGGER_SUBSCRIPTION_ID -ErrorAction Stop | Out-Null
}

function Get-CurrentTags {
    <# The resource's tags as a hashtable. Tag names match without regard to case, as in Azure. #>
    param([string]$ResourceId)
    $found = Get-AzTag -ResourceId $ResourceId -ErrorAction Stop
    $tags = @{}
    $dictionary = Get-Value $found @('Properties', 'TagsProperty')
    if ($dictionary) {
        # GetEnumerator, not .Keys: a tag named "Keys" would answer .Keys with its own value.
        foreach ($pair in $dictionary.GetEnumerator()) { $tags[$pair.Key] = $pair.Value }
    }
    , $tags
}

function Test-ResourceGone {
    <# True when Azure answered "not found": the resource was deleted before we got to it. #>
    param([System.Management.Automation.ErrorRecord]$ErrorRecord)
    $exception = $ErrorRecord.Exception
    while ($exception) {
        $status = Get-Value $exception @('Response', 'StatusCode')
        if ($null -ne $status -and "$status" -in @('NotFound', '404')) { return $true }
        if ($exception.Message -match '\b(ResourceNotFound|ResourceGroupNotFound|ParentResourceNotFound)\b') { return $true }
        $exception = $exception.InnerException
    }
    $false
}

function Test-TagRoom {
    <# True when the resource can hold the new tags without passing its tag limit. #>
    param([hashtable]$Current, [hashtable]$New, [string]$ResourceType)
    $limit = $script:DefaultTagLimit
    foreach ($type in $script:LowerTagLimits.Keys) {
        if ($type -eq $ResourceType) { $limit = $script:LowerTagLimits[$type] }
    }
    $added = @($New.Keys | Where-Object { -not $Current.ContainsKey($_) }).Count
    # .psbase.Count, not .Count: a tag named "Count" would answer .Count with its own value.
    ($Current.psbase.Count + $added) -le $limit
}

function Write-ResourceTags {
    <# Adds or updates only the tags given. Every other tag on the resource stays as it is. #>
    param([string]$ResourceId, [hashtable]$Tags)
    Update-AzTag -ResourceId $ResourceId -Tag $Tags -Operation Merge -ErrorAction Stop | Out-Null
}

function Invoke-AutoTagger {
    <#
    .SYNOPSIS
        Handles one "resource changed" event: writes LastModifiedBy and LastModifiedOn.
    .DESCRIPTION
        Values come from the event itself, never from the clock, so the same event always
        gives the same tags. An older event never replaces a newer one.
        A failed tag write throws, so the run shows as failed and Event Grid sends the event again.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] $EventGridEvent)

    $ErrorActionPreference = 'Stop'
    $data = Get-Value $EventGridEvent @('data')
    $resourceId = [string](Get-Value $data @('resourceUri'))
    $operation = [string](Get-Value $data @('operationName'))
    $where = "operation=$operation resource=$resourceId"

    if (Test-SkippedOperation $operation) {
        Write-Host "AutoTagger: skipped, the operation is on the skip list. $where"
        return
    }
    $resourceType = Get-ResourceTypeFromId $resourceId
    if (-not $resourceType -or $resourceType -notin $script:IncludedTypes) {
        Write-Host "AutoTagger: skipped, the resource type is not on the list. $where"
        return
    }
    if (Test-CannotHoldTags $resourceId) {
        Write-Host "AutoTagger: skipped, Azure does not allow tags on this resource. $where"
        return
    }
    $who = Get-EventCaller (Get-Value $data @('claims'))
    if (-not $who) {
        Write-Warning "AutoTagger: no tags written, the event has no name, email or app ID. $where"
        return
    }
    $when = ConvertTo-UtcStamp (Get-Value $EventGridEvent @('eventTime'))
    if (-not $when) {
        Write-Warning "AutoTagger: no tags written, the event has no usable time. $where"
        return
    }

    Connect-Tagger
    try {
        $current = Get-CurrentTags $resourceId
        $recorded = ConvertTo-UtcStamp $current['LastModifiedOn']
        if ($recorded -and [string]::CompareOrdinal($recorded, $when) -gt 0) {
            Write-Host "AutoTagger: skipped, a newer change is already recorded ($recorded). $where"
            return
        }
        if ($current['LastModifiedOn'] -ceq $when -and $current['LastModifiedBy'] -ceq $who) {
            Write-Host "AutoTagger: skipped, these tags are already there. $where"
            return
        }
        $new = @{ LastModifiedBy = $who; LastModifiedOn = $when }
        if (-not (Test-TagRoom -Current $current -New $new -ResourceType $resourceType)) {
            Write-Warning "AutoTagger: no tags written, the resource is at its tag limit. $where"
            return
        }
        Write-ResourceTags -ResourceId $resourceId -Tags $new
    }
    catch {
        if (Test-ResourceGone $_) {
            Write-Host "AutoTagger: skipped, the resource no longer exists. $where"
            return
        }
        throw
    }
    Write-Host "AutoTagger: tagged. LastModifiedBy=$who LastModifiedOn=$when $where"
}

function Get-CreationQuery {
    <#
    Resource Graph query: resources made in the look-back window that still miss a Created tag.
    Shape follows Microsoft's own samples:
    https://learn.microsoft.com/azure/governance/resource-graph/changes/get-resource-changes#run-a-query
    #>
    $types = ($script:IncludedTypes | ForEach-Object { "'$($_.ToLowerInvariant())'" }) -join ', '
    @"
resourcechanges
| extend changeTime = todatetime(properties.changeAttributes.timestamp), changeType = tostring(properties.changeType), targetResourceId = tostring(properties.targetResourceId), targetResourceType = tolower(tostring(properties.targetResourceType)), changedBy = tostring(properties.changeAttributes.changedBy)
| where changeType == 'Create' and changeTime > ago($($script:LookBackHours)h)
| where targetResourceType in ($types)
| where not(targetResourceType == 'microsoft.sql/servers/databases' and targetResourceId endswith '/databases/master')
| extend resourceKey = tolower(targetResourceId)
| summarize arg_max(changeTime, id, targetResourceId, targetResourceType, changedBy) by resourceKey
| join kind=inner (resources | project resourceKey = tolower(id), tags) on resourceKey
| extend hasCreatedBy = isnotempty(tostring(tags['CreatedBy'])), hasCreatedOn = isnotempty(tostring(tags['CreatedOn'])), creatorKnown = isnotempty(changedBy) and changedBy !in~ ('System', 'Unspecified')
| where not(hasCreatedOn) or (creatorKnown and not(hasCreatedBy))
| project id, targetResourceId, targetResourceType, changeTime, changedBy
| order by changeTime asc
"@
}

function Get-UntaggedCreations {
    <# Runs the query and follows every page. Resource Graph returns at most 1,000 rows a page. #>
    $query = Get-CreationQuery
    $rows = [System.Collections.Generic.List[object]]::new()
    $skipToken = $null
    do {
        $search = @{ Query = $query; Subscription = $env:TAGGER_SUBSCRIPTION_ID; First = 1000; ErrorAction = 'Stop' }
        if ($skipToken) { $search.SkipToken = $skipToken }
        $page = Search-AzGraph @search
        foreach ($row in @(Get-Value $page @('Data'))) {
            if ($null -ne $row) { $rows.Add($row) }
        }
        $skipToken = Get-Value $page @('SkipToken')
    } while ($skipToken)
    , $rows.ToArray()
}

function Invoke-CreatedTagger {
    <#
    .SYNOPSIS
        Timer run: writes CreatedBy and CreatedOn from Microsoft's "Create" change records.
    .DESCRIPTION
        Never guesses. No "Create" record means no Created tags. A record that does not name
        a person or an app gives CreatedOn only. Existing Created tags are never replaced.
        One failed write does not stop the others, but the run then shows as failed.
    #>
    [CmdletBinding()]
    param()

    $ErrorActionPreference = 'Stop'
    Connect-Tagger
    $rows = Get-UntaggedCreations
    $tagged = 0
    $failed = 0
    foreach ($row in $rows) {
        $resourceId = [string](Get-Value $row @('targetResourceId'))
        $where = "resource=$resourceId"
        try {
            $resourceType = Get-ResourceTypeFromId $resourceId
            if (-not $resourceType -or $resourceType -notin $script:IncludedTypes) { continue }
            if (Test-CannotHoldTags $resourceId) { continue }
            $when = ConvertTo-UtcStamp (Get-Value $row @('changeTime'))
            if (-not $when) {
                Write-Warning "CreatedTagger: no tags written, the change record has no usable time. $where"
                continue
            }
            $who = Get-RecordCreator ([string](Get-Value $row @('changedBy')))

            $current = Get-CurrentTags $resourceId
            $new = @{}
            if (-not $current.ContainsKey('CreatedOn')) { $new.CreatedOn = $when }
            if ($who -and -not $current.ContainsKey('CreatedBy')) { $new.CreatedBy = $who }
            if ($new.Count -eq 0) { continue }
            if (-not (Test-TagRoom -Current $current -New $new -ResourceType $resourceType)) {
                Write-Warning "CreatedTagger: no tags written, the resource is at its tag limit. $where"
                continue
            }
            Write-ResourceTags -ResourceId $resourceId -Tags $new
            $tagged++
            $creator = if ($new.ContainsKey('CreatedBy')) { $new.CreatedBy } else { '(left as it is)' }
            if (-not $who) { $creator = '(Azure does not say who)' }
            Write-Host "CreatedTagger: tagged. CreatedBy=$creator CreatedOn=$when $where"
        }
        catch {
            if (Test-ResourceGone $_) {
                Write-Host "CreatedTagger: skipped, the resource no longer exists. $where"
                continue
            }
            $failed++
            Write-Warning "CreatedTagger: tag write failed. $where error=$($_.Exception.Message)"
        }
    }
    Write-Host "CreatedTagger: done. found=$($rows.Count) tagged=$tagged failed=$failed"
    if ($failed -gt 0) {
        throw "CreatedTagger: $failed tag write(s) failed. The warnings above name each resource."
    }
}

Export-ModuleMember -Function Invoke-AutoTagger, Invoke-CreatedTagger, Get-TagRules
