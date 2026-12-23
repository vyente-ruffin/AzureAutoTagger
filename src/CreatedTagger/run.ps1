# Runs every five minutes.
# Writes CreatedBy and CreatedOn from Microsoft's "Create" change records. The rules live in Modules/TagRules.
param($Timer)

$ErrorActionPreference = 'Stop'
Import-Module TagRules
Invoke-CreatedTagger
