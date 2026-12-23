#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Deploys AzureAutoTagger into the subscription you are signed in to, proves it tags, and removes it again.
    Prints PASS or FAIL for each check. Takes 40 to 60 minutes.

.DESCRIPTION
    What it does:
      0. makes a test resource group and a storage account called "before"
      1. deploys the tagger
      2. waits 10 minutes (new role assignments can take that long to work)
         https://learn.microsoft.com/azure/role-based-access-control/troubleshooting#azure-role-assignments
      3. makes a storage account called "after" and checks the tags on both
      4. deploys a second time and checks nothing doubled
      5. removes everything it made (unless a check failed, or you pass -Keep)

    Needs the Azure CLI, signed in (az login), with rights to make resources and assign roles.

.EXAMPLE
    ./scripts/prove.ps1 -ResourceGroupName rg-autotagger-20261222 -Location centralus

.EXAMPLE
    # Also prove the "Deploy to Azure" button's route: Azure loads the template from a link.
    ./scripts/prove.ps1 -TemplateUri https://raw.githubusercontent.com/vyente-ruffin/AzureAutoTagger/main/azuredeploy.json
#>
[CmdletBinding()]
param(
    [string]$ResourceGroupName = "rg-autotagger-$(Get-Date -Format yyyyMMdd)",
    [string]$Location = 'centralus',
    # Link to azuredeploy.json. When given, the first deploy uses the link (the button's route)
    # and the second uses the local file (the command-line route).
    [string]$TemplateUri = '',
    # Link to released-package.zip, for the deploy from the local file. Empty = the zip on main.
    [string]$PackageUri = '',
    [int]$SettleMinutes = 10,
    [int]$TagWaitMinutes = 15,
    [switch]$Keep
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$templateFile = Join-Path $repoRoot 'azuredeploy.json'
$testGroup = "$ResourceGroupName-test"
$results = [System.Collections.Generic.List[object]]::new()

function Say([string]$text) { Write-Host ("{0:HH:mm:ss}Z  {1}" -f [datetime]::UtcNow, $text) }

function Invoke-AzText {
    # Runs an az command and returns its output as text. On failure, throws with az's own error text.
    $errorFile = [IO.Path]::GetTempFileName()
    try {
        $output = az @args 2>$errorFile
        if ($LASTEXITCODE -ne 0) {
            throw "az $($args[0..2] -join ' ') failed: $((Get-Content $errorFile -Raw) -replace '\s+', ' ')"
        }
    }
    finally { Remove-Item $errorFile -ErrorAction SilentlyContinue }
    ($output -join "`n")
}

function Invoke-Az {
    # Same, with the JSON output turned into objects.
    $text = Invoke-AzText @args
    if ($text) { $text | ConvertFrom-Json } else { $null }
}

function Add-Result([string]$check, [bool]$passed, [string]$detail) {
    $results.Add([pscustomobject]@{ Check = $check; Passed = $passed; Detail = $detail })
    Say ("{0}  {1}  {2}" -f $(if ($passed) { 'PASS' } else { 'FAIL' }), $check, $detail)
}

function Get-Tags([string]$resourceId) {
    # Reads tags as plain text. ConvertFrom-Json would turn "2026-12-22T18:04:00Z" into a date
    # object, and the proof must see the exact text the tagger wrote.
    $text = Invoke-AzText resource show --ids $resourceId --query tags -o json
    $table = @{}
    if ($text -and $text.Trim() -ne 'null') {
        $document = [System.Text.Json.JsonDocument]::Parse($text)
        try { foreach ($tag in $document.RootElement.EnumerateObject()) { $table[$tag.Name] = $tag.Value.GetString() } }
        finally { $document.Dispose() }
    }
    $table
}

function Wait-ForTags([string]$resourceId, [scriptblock]$until, [int]$minutes) {
    $deadline = [datetime]::UtcNow.AddMinutes($minutes)
    do {
        $tags = Get-Tags $resourceId
        if (& $until $tags) { return $tags }
        Start-Sleep -Seconds 30
    } while ([datetime]::UtcNow -lt $deadline)
    $tags
}

function ConvertTo-Utc($value) {
    if ($value -is [datetime]) { return $value.ToUniversalTime() }
    [datetimeoffset]::Parse([string]$value, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal).UtcDateTime
}

function Test-UtcStamp([string]$text) { $text -cmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$' }

function Get-DeployArguments([string]$name, [bool]$fromLink) {
    # The az arguments for one deploy. Every "key=value" must sit right after --parameters.
    $settings = @("resourceGroupName=$ResourceGroupName")
    if (-not $fromLink -and $PackageUri) { $settings += "packageUri=$PackageUri" }
    $source = if ($fromLink) { @('--template-uri', $TemplateUri) } else { @('--template-file', $templateFile) }
    @('--name', $name, '--location', $Location) + $source + @('--parameters') + $settings + @('-o', 'json')
}

function Deploy([string]$name, [bool]$fromLink) {
    $arguments = Get-DeployArguments $name $fromLink
    $started = [datetime]::UtcNow
    $deployment = Invoke-Az deployment sub create @arguments
    Say "deploy '$name' $($deployment.properties.provisioningState) in $([int]([datetime]::UtcNow - $started).TotalSeconds)s"
    $deployment
}

# ---------- who is signed in: that is who the tags should name ----------
$account = Invoke-Az account show -o json
if ($account.user.type -eq 'servicePrincipal') {
    $expectedCreator = "App ID $($account.user.name.ToLowerInvariant())"
    $expectedModifier = $expectedCreator
}
else {
    $expectedCreator = $account.user.name
    $expectedModifier = (Invoke-Az ad signed-in-user show -o json).displayName
}
Say "subscription: $($account.name)"
Say "tagger group: $ResourceGroupName   test group: $testGroup   region: $Location"

# The proof makes its own two groups and removes them at the end. It never touches a group that is already there.
foreach ($group in $ResourceGroupName, $testGroup) {
    if ((Invoke-AzText group exists --name $group) -eq 'true') {
        throw "Resource group '$group' already exists. The proof removes the groups it uses, so give it a name that is not in use: -ResourceGroupName <new name>."
    }
}
$existingTopics = @(Invoke-Az eventgrid system-topic list --query "[?topicType=='Microsoft.Resources.Subscriptions'].id" -o json)
if ($existingTopics.Count -gt 0) {
    throw "This subscription already has an Event Grid system topic for itself: $($existingTopics -join ', '). Azure allows one, so the tagger cannot be deployed here. See 'What the subscription needs first' in README.md."
}

$graphState = Invoke-AzText provider show --namespace Microsoft.ResourceGraph --query registrationState -o tsv
if ($graphState -ne 'Registered') {
    throw "Resource provider Microsoft.ResourceGraph is '$graphState'. Run: az provider register --namespace Microsoft.ResourceGraph"
}

$suffix = -join ((48..57) + (97..102) | Get-Random -Count 6 | ForEach-Object { [char]$_ })
$beforeName = "stbefore$suffix"
$afterName = "stafter$suffix"
$failedEarly = $null

try {
    # ---------- check 0: "before" exists ahead of the tagger ----------
    Invoke-Az group create --name $testGroup --location $Location --tags purpose=autotagger-proof -o json | Out-Null
    $before = Invoke-Az storage account create --name $beforeName --resource-group $testGroup --location $Location `
        --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 --allow-blob-public-access false -o json
    $beforeMade = ConvertTo-Utc $before.creationTime
    Add-Result '0  "before" made ahead of the deploy' $true "$beforeName at $($beforeMade.ToString('u'))"

    # ---------- deploy ----------
    $first = Deploy 'autotagger-proof-1' ([bool]$TemplateUri)
    $outputs = $first.properties.outputs
    $functionApp = $outputs.functionAppName.value
    $identityClientId = $outputs.identityClientId.value
    Say "function app: $functionApp   package: $($outputs.packageUri.value)"
    Say "waiting $SettleMinutes minutes for the new role assignments to work"
    Start-Sleep -Seconds ($SettleMinutes * 60)

    $functions = @()
    foreach ($try in 1..5) {
        $functions = @(Invoke-Az functionapp function list --resource-group $ResourceGroupName --name $functionApp --query '[].name' -o json | ForEach-Object { ($_ -split '/')[-1] })
        if (($functions -contains 'AutoTagger') -and ($functions -contains 'CreatedTagger')) { break }
        Start-Sleep -Seconds 30
    }
    Add-Result '   both functions are in the app' (($functions -contains 'AutoTagger') -and ($functions -contains 'CreatedTagger')) "found: $($functions -join ', ')"

    # ---------- check 1: a new resource gets all four tags ----------
    $after = Invoke-Az storage account create --name $afterName --resource-group $testGroup --location $Location `
        --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 --allow-blob-public-access false --tags keep=me -o json
    $afterMade = ConvertTo-Utc $after.creationTime
    Say "made 'after' ($afterName), waiting up to $TagWaitMinutes minutes for its tags"
    $four = 'CreatedBy', 'CreatedOn', 'LastModifiedBy', 'LastModifiedOn'
    $tags = Wait-ForTags $after.id { param($t) -not ($four | Where-Object { -not $t.ContainsKey($_) }) } $TagWaitMinutes
    $missing = @($four | Where-Object { -not $tags.ContainsKey($_) })
    if ($missing.Count -gt 0) {
        Add-Result '1  new resource gets four tags' $false "missing: $($missing -join ', ')"
    }
    elseif (-not (Test-UtcStamp $tags.CreatedOn)) {
        Add-Result '1  new resource gets four tags' $false "CreatedOn is not a UTC time like 2026-12-22T18:04:00Z: $($tags.CreatedOn)"
    }
    else {
        $createdOff = [math]::Abs(((ConvertTo-Utc $tags.CreatedOn) - $afterMade).TotalMinutes)
        $ok = ($tags.CreatedBy -eq $expectedCreator) -and ($tags.LastModifiedBy -eq $expectedModifier) -and ($createdOff -le 2) -and ($tags.keep -eq 'me') -and
            (Test-UtcStamp $tags.CreatedOn) -and (Test-UtcStamp $tags.LastModifiedOn)
        Add-Result '1  new resource gets four tags' $ok "CreatedBy=$($tags.CreatedBy) CreatedOn=$($tags.CreatedOn) LastModifiedBy=$($tags.LastModifiedBy) LastModifiedOn=$($tags.LastModifiedOn) keep=$($tags.keep) (expected CreatedBy=$expectedCreator, LastModifiedBy=$expectedModifier)"
    }

    # ---------- check 2: a change moves LastModified, not Created ----------
    $was = $tags
    Start-Sleep -Seconds 5
    Invoke-Az storage account update --ids $after.id --https-only true -o json | Out-Null
    $tags = Wait-ForTags $after.id { param($t) $t.LastModifiedOn -and $was.LastModifiedOn -and ($t.LastModifiedOn -gt $was.LastModifiedOn) } 6
    $moved = $tags.LastModifiedOn -and $was.LastModifiedOn -and ($tags.LastModifiedOn -gt $was.LastModifiedOn)
    $createdSame = ($tags.CreatedBy -eq $was.CreatedBy) -and ($tags.CreatedOn -eq $was.CreatedOn)
    Add-Result '2  a change moves LastModified only' ([bool]($moved -and $createdSame)) "LastModifiedOn $($was.LastModifiedOn) -> $($tags.LastModifiedOn); CreatedOn $($was.CreatedOn) -> $($tags.CreatedOn)"

    # ---------- check 3: "before" gets the time it was really made ----------
    $beforeTags = Wait-ForTags $before.id { param($t) $t.ContainsKey('CreatedOn') } 6
    if (-not $beforeTags.ContainsKey('CreatedOn')) {
        Add-Result '3  "before" keeps its real creation time' $false 'no CreatedOn tag on "before"'
    }
    else {
        Invoke-Az storage account update --ids $before.id --https-only true -o json | Out-Null
        $beforeTags = Wait-ForTags $before.id { param($t) $t.ContainsKey('LastModifiedOn') } 6
        $off = [math]::Abs(((ConvertTo-Utc $beforeTags.CreatedOn) - $beforeMade).TotalMinutes)
        $ok = ($off -le 2) -and ($beforeTags.CreatedBy -eq $expectedCreator) -and $beforeTags.ContainsKey('LastModifiedOn') -and ($beforeTags.LastModifiedOn -gt $beforeTags.CreatedOn)
        Add-Result '3  "before" keeps its real creation time' ([bool]$ok) "made $($beforeMade.ToString('u')); CreatedOn=$($beforeTags.CreatedOn) CreatedBy=$($beforeTags.CreatedBy) LastModifiedOn=$($beforeTags.LastModifiedOn)"
    }

    # ---------- check 4: the tagger's own tag writes do not wake it up ----------
    $quietFrom = [datetime]::UtcNow
    $atStart = Get-Tags $after.id
    Say 'watching 6 quiet minutes for a loop'
    Start-Sleep -Seconds 360
    $atEnd = Get-Tags $after.id
    $unchanged = ($atStart.LastModifiedOn -eq $atEnd.LastModifiedOn) -and ($atEnd.LastModifiedBy -eq $expectedModifier)
    $taggerId = "$identityClientId".ToLowerInvariant()
    Add-Result "4  the tagger's own writes do not restart it" ([bool]$unchanged) "6 quiet minutes from $($quietFrom.ToString('u')): LastModifiedOn stayed $($atEnd.LastModifiedOn), LastModifiedBy stayed $($atEnd.LastModifiedBy) (tagger is App ID $taggerId)"

    # ---------- check 13: a second deploy changes nothing ----------
    $second = Deploy 'autotagger-proof-2' $false
    $principalId = (Invoke-Az identity list --resource-group $ResourceGroupName --query '[0].principalId' -o json)
    $assignments = @(Invoke-Az role assignment list --all --assignee $principalId --query '[].id' -o json)
    $topics = @(Invoke-Az eventgrid system-topic list --query "[?topicType=='Microsoft.Resources.Subscriptions'].name" -o json)
    $hookups = @(Invoke-Az eventgrid system-topic event-subscription list --resource-group $ResourceGroupName --system-topic-name $topics[0] --query '[].name' -o json)
    $apps = @(Invoke-Az functionapp list --resource-group $ResourceGroupName --query '[].name' -o json)
    $ok = ($second.properties.provisioningState -eq 'Succeeded') -and ($assignments.Count -eq 5) -and ($topics.Count -eq 1) -and ($hookups.Count -eq 1) -and ($apps.Count -eq 1)
    Add-Result '13 a second deploy doubles nothing' ([bool]$ok) "state=$($second.properties.provisioningState) role assignments=$($assignments.Count) (want 5) event topics=$($topics.Count) hookups=$($hookups.Count) apps=$($apps.Count)"

    # ---------- check 14: both deploy routes ----------
    if ($TemplateUri) {
        Add-Result '14 both deploy routes work' ($first.properties.provisioningState -eq 'Succeeded' -and $second.properties.provisioningState -eq 'Succeeded') "from the link: $($first.properties.provisioningState); from the local file: $($second.properties.provisioningState)"
    }
    else {
        Say 'SKIP  14 both deploy routes work: pass -TemplateUri to also prove the link route'
    }
}
catch {
    $failedEarly = $_
    Add-Result 'the proof ran to the end' $false $_.Exception.Message
}

# ---------- summary and clean-up ----------
Write-Host ''
Write-Host '================ RESULT ================'
$results | ForEach-Object { Write-Host ("{0}  {1}" -f $(if ($_.Passed) { 'PASS' } else { 'FAIL' }), $_.Check) }
$failed = @($results | Where-Object { -not $_.Passed })

if ($Keep -or $failed.Count -gt 0) {
    Write-Host ''
    Write-Host "Nothing removed$(if ($failed.Count -gt 0) { ' (a check failed, so everything is left for you to look at)' })."
    Write-Host "Remove it with:  ./scripts/uninstall.ps1 -ResourceGroupName $ResourceGroupName -Yes ; az group delete --name $testGroup --yes"
}
else {
    Say 'removing everything the proof made'
    & (Join-Path $PSScriptRoot 'uninstall.ps1') -ResourceGroupName $ResourceGroupName -Yes
    Invoke-Az group delete --name $testGroup --yes | Out-Null
    Say "removed test group '$testGroup'"
}

if ($failed.Count -gt 0) { Write-Host "RESULT: FAIL ($($failed.Count) of $($results.Count))"; exit 1 }
Write-Host "RESULT: PASS ($($results.Count) of $($results.Count))"
