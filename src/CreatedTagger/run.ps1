param($Timer)

# FIRST SLICE ONLY: proves the timer and the change-record read. Replaced by the real rules.
$watch = [Diagnostics.Stopwatch]::StartNew()
Import-Module Az.Accounts, Az.ResourceGraph -ErrorAction Stop
if (-not (Get-AzContext)) {
    Connect-AzAccount -Identity -AccountId $env:AZURE_CLIENT_ID -Subscription $env:TAGGER_SUBSCRIPTION_ID -ErrorAction Stop | Out-Null
}
$query = @'
resourcechanges
| extend changeTime = todatetime(properties.changeAttributes.timestamp), changeType = tostring(properties.changeType)
| where changeType == 'Create' and changeTime > ago(24h)
| summarize creates = count()
'@
$rows = Search-AzGraph -Query $query -Subscription $env:TAGGER_SUBSCRIPTION_ID -ErrorAction Stop
Write-Host "SLICE timer ms=$($watch.ElapsedMilliseconds) creates24h=$($rows[0].creates) pastDue=$($Timer.IsPastDue)"
