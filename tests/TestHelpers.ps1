# Shared test setup. Dot-source it in BeforeAll.
#
# The tests run the two functions the way Azure does (through their run.ps1 files).
# Only Azure itself is faked: sign-in, tag reads, tag writes and the Resource Graph query.
# The fake keeps tags in memory, so a test can say
# "when this event arrives, I should see these tags on the resource".

$script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$script:Subscription = '00000000-0000-0000-0000-000000000001'
$script:StorageId = "/subscriptions/$script:Subscription/resourcegroups/rg-demo/providers/Microsoft.Storage/storageAccounts/stdemo001"

# Stand-ins so the Azure commands exist without the Az modules installed. Each test run replaces them with fakes.
function global:Get-AzContext { [CmdletBinding()] param() }
function global:Disable-AzContextAutosave { [CmdletBinding()] param($Scope) }
function global:Connect-AzAccount { [CmdletBinding()] param([switch]$Identity, $AccountId, $Subscription) }
function global:Get-AzTag { [CmdletBinding()] param($ResourceId) }
function global:Update-AzTag { [CmdletBinding()] param($ResourceId, $Tag, $Operation) }
function global:Search-AzGraph { [CmdletBinding()] param($Query, $Subscription, $First, $SkipToken) }

# Same shape as the error the real Get-AzTag gives for a deleted resource (seen against Azure, December 2026).
class FakeCloudException : System.Exception {
    [object]$Response
    FakeCloudException([string]$message, [object]$response) : base($message) { $this.Response = $response }
}

function Reset-FakeAzure {
    $global:FakeAzure = @{
        Tags          = @{}                                              # resource id -> tags
        Writes        = [System.Collections.Generic.List[object]]::new() # every tag write, in order
        Reads         = [System.Collections.Generic.List[string]]::new() # every tag read
        Missing       = @()                                              # resource ids that no longer exist
        FailWritesFor = @()                                              # resource ids where a tag write is refused
        SignedIn      = $false
        SignInFails   = $false
        SignIns       = [System.Collections.Generic.List[object]]::new()
        GraphPages    = @()                                              # pages of change records
        GraphCalls    = [System.Collections.Generic.List[object]]::new()
    }
    $env:AZURE_CLIENT_ID = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    $env:TAGGER_SUBSCRIPTION_ID = $script:Subscription
}

function Set-FakeTags {
    param([string]$ResourceId, [hashtable]$Tags)
    $global:FakeAzure.Tags[$ResourceId.ToLowerInvariant()] = $Tags.Clone()
}

function Get-FakeTags {
    param([string]$ResourceId)
    $tags = $global:FakeAzure.Tags[$ResourceId.ToLowerInvariant()]
    if ($null -eq $tags) { $tags = @{} }
    , $tags
}

function Install-FakeAzure {
    Mock -ModuleName TagRules Get-AzContext {
        if ($global:FakeAzure.SignedIn) { [pscustomobject]@{ Account = 'tagger identity' } }
    }
    Mock -ModuleName TagRules Disable-AzContextAutosave { }
    Mock -ModuleName TagRules Connect-AzAccount {
        $global:FakeAzure.SignIns.Add(@{ Identity = [bool]$Identity; AccountId = $AccountId; Subscription = $Subscription })
        if ($global:FakeAzure.SignInFails) { throw 'ManagedIdentityCredential authentication unavailable.' }
        $global:FakeAzure.SignedIn = $true
    }
    Mock -ModuleName TagRules Get-AzTag {
        $key = $ResourceId.ToLowerInvariant()
        $global:FakeAzure.Reads.Add($key)
        if ($key -in $global:FakeAzure.Missing) {
            throw [FakeCloudException]::new("The Resource 'stdemo' under resource group 'rg-demo' was not found.",
                [pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]::NotFound })
        }
        $dictionary = [System.Collections.Generic.Dictionary[string, string]]::new()
        $stored = $global:FakeAzure.Tags[$key]
        if ($stored) { foreach ($pair in $stored.GetEnumerator()) { $dictionary[$pair.Key] = [string]$pair.Value } }
        [pscustomobject]@{ Properties = [pscustomobject]@{ TagsProperty = $dictionary } }
    }
    Mock -ModuleName TagRules Update-AzTag {
        $key = $ResourceId.ToLowerInvariant()
        if ($key -in $global:FakeAzure.Missing) {
            throw [FakeCloudException]::new("The Resource 'stdemo' under resource group 'rg-demo' was not found.",
                [pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]::NotFound })
        }
        if ($key -in $global:FakeAzure.FailWritesFor) {
            throw [FakeCloudException]::new('The client does not have authorization to perform action Microsoft.Resources/tags/write.',
                [pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]::Forbidden })
        }
        if ($Operation -ne 'Merge') { throw "The tagger must merge tags, not '$Operation' them." }
        if (-not $global:FakeAzure.Tags.ContainsKey($key)) { $global:FakeAzure.Tags[$key] = @{} }
        foreach ($name in $Tag.Keys) { $global:FakeAzure.Tags[$key][$name] = $Tag[$name] }
        $global:FakeAzure.Writes.Add(@{ ResourceId = $key; Tags = $Tag.Clone() })
    }
    Mock -ModuleName TagRules Search-AzGraph {
        $global:FakeAzure.GraphCalls.Add(@{ Query = $Query; Subscription = $Subscription; First = $First; SkipToken = $SkipToken })
        $index = if ($SkipToken) { [int]$SkipToken } else { 0 }
        $pages = @($global:FakeAzure.GraphPages)
        $rows = if ($index -lt $pages.Count) { @($pages[$index]) } else { @() }
        $next = if ($index + 1 -lt $pages.Count) { [string]($index + 1) } else { $null }
        [pscustomobject]@{ Data = $rows; SkipToken = $next }
    }
}

function New-TestEvent {
    <# An event shaped like Microsoft's documented example, with the fields a test cares about swapped in. #>
    param(
        [string]$ResourceId = $script:StorageId,
        [string]$Operation = 'Microsoft.Storage/storageAccounts/write',
        $EventTime = '2026-12-22T18:04:07.6117357Z',
        [string]$Name = 'Pat Example',
        [string]$Email = '',
        [string]$AppId = '0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9',
        [string]$CallerType = ''
    )
    $json = Get-Content (Join-Path $PSScriptRoot 'fixtures' 'resource-write-success.json') -Raw
    $testEvent = $json | ConvertFrom-Json -AsHashtable
    $testEvent.eventTime = $EventTime
    $testEvent.subject = $ResourceId
    $testEvent.data.resourceUri = $ResourceId
    $testEvent.data.operationName = $Operation
    $testEvent.data.authorization.action = $Operation
    $emailClaim = 'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress'
    foreach ($claim in @{ name = $Name; appid = $AppId; $emailClaim = $Email }.GetEnumerator()) {
        if ($claim.Value) { $testEvent.data.claims[$claim.Key] = $claim.Value }
        else { $testEvent.data.claims.Remove($claim.Key) }
    }
    if ($CallerType) { $testEvent.data.authorization.evidence.principalType = $CallerType }
    $testEvent
}

function New-ChangeRecord {
    <# One row as the Resource Graph query returns it. #>
    param(
        [string]$ResourceId = $script:StorageId,
        $ChangeTime = '2026-12-22T17:30:15.123Z',
        [string]$ChangedBy = 'pat@example.com'
    )
    [pscustomobject]@{
        id                 = "$ResourceId/providers/Microsoft.Resources/changes/$([guid]::NewGuid())"
        targetResourceId   = $ResourceId
        targetResourceType = 'microsoft.storage/storageaccounts'
        changeTime         = $ChangeTime
        changedBy          = $ChangedBy
    }
}

function Send-TestEvent {
    <# Runs the event function the way Azure does. Returns everything it logged, as text. #>
    param($TestEvent)
    $logged = & (Join-Path $script:RepoRoot 'src' 'AutoTagger' 'run.ps1') -eventGridEvent $TestEvent -TriggerMetadata @{} 6>&1 3>&1
    ($logged | ForEach-Object { "$_" }) -join "`n"
}

function Start-TestTimer {
    <# Runs the timer function the way Azure does. Returns everything it logged, as text. #>
    $logged = & (Join-Path $script:RepoRoot 'src' 'CreatedTagger' 'run.ps1') -Timer @{ IsPastDue = $false } 6>&1 3>&1
    ($logged | ForEach-Object { "$_" }) -join "`n"
}

function Import-TagRules {
    $modules = Join-Path $script:RepoRoot 'src' 'Modules'
    if (($env:PSModulePath -split [IO.Path]::PathSeparator) -notcontains $modules) {
        $env:PSModulePath = $modules + [IO.Path]::PathSeparator + $env:PSModulePath
    }
    Import-Module TagRules -Force
}
