@{
    RootModule           = 'TagRules.psm1'
    ModuleVersion        = '2.0.0'
    GUID                 = '5c2d6f0e-6a0b-4b7e-9d53-2f1c8a4e7b19'
    Author               = 'AzureAutoTagger'
    Description          = 'The tagging rules for AzureAutoTagger. Both functions call into this module.'
    PowerShellVersion    = '7.4'
    CompatiblePSEditions = @('Core')
    FunctionsToExport    = @('Invoke-AutoTagger', 'Invoke-CreatedTagger', 'Get-TagRules')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
}
