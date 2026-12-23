param($eventGridEvent, $TriggerMetadata)

# FIRST SLICE ONLY: proves the package, the modules, the sign-in and the event hookup. Replaced by the real rules.
$watch = [Diagnostics.Stopwatch]::StartNew()
$data = $eventGridEvent.data
Write-Host ("SLICE event op={0} time={1} whoType={2} hasHttpRequest={3} uri={4}" -f `
        $data.operationName, $eventGridEvent.eventTime, $data.authorization.evidence.principalType,
    ($null -ne $data.httpRequest), $data.resourceUri)

Import-Module Az.Accounts, Az.Resources -ErrorAction Stop
Write-Host "SLICE import ms=$($watch.ElapsedMilliseconds) ps=$($PSVersionTable.PSVersion)"

if (-not (Get-AzContext)) {
    Connect-AzAccount -Identity -AccountId $env:AZURE_CLIENT_ID -Subscription $env:TAGGER_SUBSCRIPTION_ID -ErrorAction Stop | Out-Null
}
Write-Host "SLICE signin ms=$($watch.ElapsedMilliseconds)"

try {
    $tags = Get-AzTag -ResourceId $data.resourceUri -ErrorAction Stop
    Write-Host "SLICE tags ms=$($watch.ElapsedMilliseconds) count=$(@($tags.Properties.TagsProperty.Keys).Count)"
}
catch {
    Write-Host "SLICE tags-error ms=$($watch.ElapsedMilliseconds) type=$($_.Exception.GetType().FullName) msg=$($_.Exception.Message)"
}
