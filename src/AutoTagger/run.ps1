# Runs on every "resource changed" event from Event Grid.
# Writes LastModifiedBy and LastModifiedOn. The rules live in Modules/TagRules.
param($eventGridEvent, $TriggerMetadata)

$ErrorActionPreference = 'Stop'
Import-Module TagRules
Invoke-AutoTagger -EventGridEvent $eventGridEvent
