<#
.SYNOPSIS
Removes everything deploy.ps1 created: the PoC resource group, the AKS node resource group, the
role assignments scoped inside them, the soft-deleted Key Vault left behind and the generated
certificates. Safe to run again after a partial failure.

.PARAMETER ConfirmSubscriptionId
Skips the prompt. Must be exactly the id of the subscription az is currently set to.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc',
    [string]$ConfirmSubscriptionId
)

. (Join-Path $PSScriptRoot 'common.ps1')

# Vaults deleted from the PoC resource group but not yet purged. Their names stay taken until then.
function Get-PocDeletedKeyVaults {
    $prefix = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/"
    foreach ($vault in @(Invoke-AzJson @('keyvault', 'list-deleted', '--resource-type', 'vault') | ForEach-Object { $_ })) {
        $tags = $vault.properties.PSObject.Properties['tags']
        if ($vault.properties.vaultId.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and
            $tags -and $tags.Value -and $tags.Value.PSObject.Properties[$script:PocTagName] -and
            $tags.Value.($script:PocTagName) -eq $script:PocTagValue) {
            $vault
        }
    }
}

# Same name infra/main.bicep gives the AKS node resource group.
$nodeResourceGroup = "$ResourceGroup-nodes"

# Only assignments scoped at or below the PoC's two resource groups; inherited ones are not ours.
function Get-PocRoleAssignments {
    $prefixes = foreach ($name in $ResourceGroup, $nodeResourceGroup) {
        "/subscriptions/$($script:SubscriptionId)/resourceGroups/$name"
    }
    foreach ($assignment in @(Invoke-AzJson @('role', 'assignment', 'list', '--all') | ForEach-Object { $_ })) {
        foreach ($prefix in $prefixes) {
            if ($assignment.scope -ieq $prefix -or
                $assignment.scope.StartsWith("$prefix/", [StringComparison]::OrdinalIgnoreCase)) {
                $assignment
                break
            }
        }
    }
}

Write-Step 'Target'
Select-PocSubscription -RequireConfirmation -ConfirmSubscriptionId $ConfirmSubscriptionId `
    -Action "This DELETES resource group '$ResourceGroup', the AKS node resource group '$nodeResourceGroup' and the role assignments inside them, and PURGES the Key Vault deleted with the group."

$groupExists = Test-ResourceGroup $ResourceGroup
if ($groupExists) { Assert-PocResourceGroup $ResourceGroup }

# Listed before anything is deleted, so that none is lost track of.
$assignments = @(Get-PocRoleAssignments)
Write-Host "Role assignments in scope: $($assignments.Count)"
foreach ($assignment in $assignments) {
    Write-Host "  $($assignment.roleDefinitionName) for $($assignment.principalId) on $($assignment.scope)"
}

if ($groupExists) {
    # The cluster goes first, while its identity still has the role it needs on the subnet.
    foreach ($cluster in @(Invoke-AzJson @('aks', 'list', '-g', $ResourceGroup) | ForEach-Object { $_ })) {
        Write-Step "Deleting cluster $($cluster.name)"
        Invoke-Az @('aks', 'delete', '-g', $ResourceGroup, '-n', $cluster.name, '--yes') | Out-Null
    }

    # Application Gateway for Containers goes before the VNet its association sits in: first the
    # association and the frontend, then the resource itself. The controller that configured it
    # went with the cluster.
    $apiVersion = '2025-01-01'
    foreach ($agc in @(Invoke-AzJson @('resource', 'list', '-g', $ResourceGroup, '--resource-type', 'Microsoft.ServiceNetworking/trafficControllers') | ForEach-Object { $_ })) {
        Write-Step "Deleting Application Gateway for Containers $($agc.name)"
        foreach ($kind in 'associations', 'frontends') {
            $children = Invoke-AzJson @('rest', '--method', 'get', '--url', "https://management.azure.com$($agc.id)/$($kind)?api-version=$apiVersion")
            foreach ($child in @($children.value | ForEach-Object { $_ })) {
                Write-Host "  $kind/$($child.name)"
                Invoke-Az @('resource', 'delete', '--ids', $child.id, '--api-version', $apiVersion) | Out-Null
            }
        }
        Invoke-Az @('resource', 'delete', '--ids', $agc.id, '--api-version', $apiVersion) | Out-Null
    }
}

Write-Step 'Deleting role assignments'
# Listed again: deleting the cluster has already removed those in its node resource group.
foreach ($assignment in @(Get-PocRoleAssignments)) {
    Write-Host "  $($assignment.roleDefinitionName) on $($assignment.scope)"
    Invoke-Az @('role', 'assignment', 'delete', '--ids', $assignment.id) | Out-Null
}

if ($groupExists) {
    Write-Step "Deleting resource group $ResourceGroup"
    Invoke-Az @('group', 'delete', '-n', $ResourceGroup, '--yes') | Out-Null
}

# Also when the group was already gone: an earlier run may have stopped between the two.
foreach ($vault in @(Get-PocDeletedKeyVaults)) {
    Write-Step "Purging deleted Key Vault $($vault.name)"
    Invoke-Az @('keyvault', 'purge', '-n', $vault.name, '--location', $vault.properties.location) | Out-Null
}

Write-Step 'Checking nothing is left'
$leftovers = @()
foreach ($name in $ResourceGroup, $nodeResourceGroup) {
    if (Test-ResourceGroup $name) { $leftovers += "resource group $name" }
}
foreach ($assignment in @(Get-PocRoleAssignments)) { $leftovers += "role assignment $($assignment.id)" }
foreach ($vault in @(Get-PocDeletedKeyVaults)) { $leftovers += "soft-deleted Key Vault $($vault.name)" }
if ($leftovers.Count -gt 0) { throw "Teardown is incomplete:`n$($leftovers -join "`n")" }
Write-Host "Removed: $ResourceGroup, $nodeResourceGroup, the role assignments inside them and any soft-deleted Key Vault."

# The certificates belonged to that environment; the next deployment generates new ones.
$generated = 'ca.crt', 'server.crt', 'server.key', 'client.pem', 'rogue-ca.crt', 'rogue-client.pem' |
    ForEach-Object { Join-Path $script:CertificateDirectory $_ } | Where-Object { Test-Path -LiteralPath $_ }
if ($generated) {
    Remove-Item -LiteralPath $generated -Force
    Write-Host "Removed the generated certificates and keys from $($script:CertificateDirectory)."
}
