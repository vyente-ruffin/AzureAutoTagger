# The Azure PowerShell modules that ship inside released-package.zip, and their exact versions.
# Flex Consumption does not download modules for you, so they travel with the code:
# https://learn.microsoft.com/azure/azure-functions/functions-reference-powershell#dependency-management
@{
    'Az.Accounts'      = '5.5.5'
    'Az.Resources'     = '10.2.3'
    'Az.ResourceGraph' = '1.3.0'
}
