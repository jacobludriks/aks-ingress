<#
.SYNOPSIS
Removes everything deploy.ps1 created: the PoC resource group, the AKS node resource group, the
role assignments scoped inside them, the soft-deleted Key Vault and the soft-deleted API Management
service left behind, which are purged, and the generated certificates. A load generator that
load-test.ps1 left in the resource group goes with it. Safe to run again after a partial failure. A
node resource group that outlived its cluster is deleted only if it is demonstrably this PoC's;
otherwise it and its role assignments are left alone and reported.

.PARAMETER ConfirmSubscriptionId
Skips the prompt. Must be exactly the id of the subscription az is currently set to.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc',
    [string]$ConfirmSubscriptionId
)

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'api-management.ps1')

# Vaults deleted from the PoC resource group but not yet purged. Their names stay taken until then.
function Get-PocDeletedKeyVaults {
    $prefix = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/"
    foreach ($vault in @(Invoke-AzJson @('keyvault', 'list-deleted', '--resource-type', 'vault') | ForEach-Object { $_ })) {
        if ($vault.properties.vaultId.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and
            (Test-PocTag $vault.properties)) {
            $vault
        }
    }
}

# Same name infra/main.bicep gives the AKS node resource group.
$nodeResourceGroup = "$ResourceGroup-nodes"

# Only assignments scoped at or below the PoC's two resource groups; inherited ones are not ours,
# nor are those in a group that has the node resource group's name but is not the PoC's.
function Get-PocRoleAssignments {
    $names = @($ResourceGroup)
    if (-not $foreignNodeGroup) { $names += $nodeResourceGroup }
    $prefixes = foreach ($name in $names) {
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
    -Action "This DELETES resource group '$ResourceGroup', the AKS node resource group '$nodeResourceGroup' and the role assignments inside them, and PURGES the Key Vault and the API Management service deleted with the group."

$groupExists = Test-ResourceGroup $ResourceGroup
if ($groupExists) { Assert-PocResourceGroup $ResourceGroup }

# Judged before anything is deleted, while the PoC resource group can still vouch for it.
$foreignNodeGroup = $false
if (Test-ResourceGroup $nodeResourceGroup) {
    $nodes = Invoke-AzJson @('group', 'show', '-n', $nodeResourceGroup)
    $foreignNodeGroup = -not (Test-PocNodeResourceGroup $nodes $ResourceGroup -ResourceGroupIsPoc:$groupExists)
    if ($foreignNodeGroup) {
        Write-Warning "Resource group '$nodeResourceGroup' is not demonstrably the node resource group of this PoC. It and its role assignments will not be touched."
    }
}

# Listed before anything is deleted, so that none is lost track of.
$assignments = @(Get-PocRoleAssignments)
Write-Host "Role assignments in scope: $($assignments.Count)"
foreach ($assignment in $assignments) {
    Write-Host "  $($assignment.roleDefinitionName) for $($assignment.principalId) on $($assignment.scope)"
}

if ($groupExists) {
    # API Management goes first: it is billed the most by the hour, and deleting the cluster can take
    # long. If it cannot be deleted here, deleting the resource group takes it along.
    foreach ($apim in @(Get-PocApiManagements $ResourceGroup)) {
        Write-Step "Deleting API Management $($apim.name)"
        try { Invoke-Az @('apim', 'delete', '-g', $ResourceGroup, '-n', $apim.name, '--yes') | Out-Null }
        catch { Write-Warning "$($_.Exception.Message). Going on; it is to go with the resource group." }
    }

    # The cluster goes before the rest, while its identity still has the role it needs on the subnet.
    foreach ($cluster in @(Invoke-AzJson @('aks', 'list', '-g', $ResourceGroup) | ForEach-Object { $_ })) {
        Write-Step "Deleting cluster $($cluster.name)"
        Remove-PocCluster $ResourceGroup $cluster.name
    }

    # Application Gateway for Containers goes before the VNet its association sits in: first the
    # association and the frontend, then the resource itself. The controller that configured it
    # went with the cluster.
    $apiVersion = $script:AgcApiVersion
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

# AKS removes the node resource group with the cluster. One that outlived it would otherwise stay,
# and fail the check below on every run.
if (-not $foreignNodeGroup -and (Test-ResourceGroup $nodeResourceGroup)) {
    Write-Step "Deleting node resource group $nodeResourceGroup, left behind by its cluster"
    Invoke-Az @('group', 'delete', '-n', $nodeResourceGroup, '--yes') | Out-Null
}

# Also when the group was already gone: an earlier run may have stopped between the two.
foreach ($vault in @(Get-PocDeletedKeyVaults)) {
    Write-Step "Purging deleted Key Vault $($vault.name)"
    Invoke-Az @('keyvault', 'purge', '-n', $vault.name, '--location', $vault.properties.location) | Out-Null
}

# Likewise whether or not the group was still there. Until it is purged, a deleted service holds its
# name for 48 hours and a new deployment cannot be made.
foreach ($apim in @(Get-PocDeletedApiManagements $ResourceGroup)) {
    Write-Step "Purging deleted API Management $($apim.Name)"
    Invoke-Az @('apim', 'deletedservice', 'purge', '--service-name', $apim.Name, '--location', $apim.Location) | Out-Null
}

Write-Step 'Checking nothing is left'
# A purge can be listed for some minutes after it was accepted.
for ($attempt = 1; $attempt -lt 20 -and @(Get-PocDeletedApiManagements $ResourceGroup).Count -gt 0; $attempt++) {
    Write-Host 'The purged API Management service is still listed as deleted. Waiting.'
    Start-Sleep -Seconds 30
}
$leftovers = @()
if (Test-ResourceGroup $ResourceGroup) { $leftovers += "resource group $ResourceGroup" }
if (Test-ResourceGroup $nodeResourceGroup) {
    $leftovers += if ($foreignNodeGroup) {
        "resource group $($nodeResourceGroup), not touched: nothing shows it is this PoC's (it must be managed by a cluster of '$ResourceGroup' and, once that group is gone, carry the tag $($script:PocTagName)=$($script:PocTagValue)). If it is yours to remove, delete it by hand."
    }
    else { "resource group $nodeResourceGroup" }
}
foreach ($assignment in @(Get-PocRoleAssignments)) { $leftovers += "role assignment $($assignment.id)" }
foreach ($vault in @(Get-PocDeletedKeyVaults)) { $leftovers += "soft-deleted Key Vault $($vault.name)" }
foreach ($apim in @(Get-PocDeletedApiManagements $ResourceGroup)) { $leftovers += "soft-deleted API Management $($apim.Name)" }
if ($leftovers.Count -gt 0) { throw "Teardown is incomplete:`n$($leftovers -join "`n")" }
Write-Host "Removed: $ResourceGroup, $nodeResourceGroup, the role assignments inside them and any soft-deleted Key Vault or API Management service."

# A load generator went with the resource group; what reached it stays behind here.
if (Test-Path -LiteralPath $script:LoadGeneratorDirectory) {
    Remove-Item -Recurse -Force -LiteralPath $script:LoadGeneratorDirectory
    Write-Host "Removed the load generator's SSH key from $($script:LoadGeneratorDirectory)."
}

# The certificates belonged to that environment; the next deployment generates new ones.
$generated = $script:CertificateFiles |
    ForEach-Object { Join-Path $script:CertificateDirectory $_ } | Where-Object { Test-Path -LiteralPath $_ }
if ($generated) {
    Remove-Item -LiteralPath $generated -Force
    Write-Host "Removed the generated certificates and keys from $($script:CertificateDirectory)."
}
