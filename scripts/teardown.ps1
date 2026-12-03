<#
.SYNOPSIS
Removes everything deploy.ps1 created: the PoC resource group, the AKS node resource group and
the role assignments scoped inside them. Safe to run again after a partial failure.

.PARAMETER ConfirmSubscriptionId
Skips the prompt. Must be exactly the id of the subscription az is currently set to.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc',
    [string]$ConfirmSubscriptionId
)

. (Join-Path $PSScriptRoot 'common.ps1')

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
    -Action "This DELETES resource group '$ResourceGroup', the AKS node resource group '$nodeResourceGroup' and the role assignments inside them."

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

Write-Step 'Checking nothing is left'
$leftovers = @()
foreach ($name in $ResourceGroup, $nodeResourceGroup) {
    if (Test-ResourceGroup $name) { $leftovers += "resource group $name" }
}
foreach ($assignment in @(Get-PocRoleAssignments)) { $leftovers += "role assignment $($assignment.id)" }
if ($leftovers.Count -gt 0) { throw "Teardown is incomplete:`n$($leftovers -join "`n")" }
Write-Host "Removed: $ResourceGroup, $nodeResourceGroup and the role assignments inside them."
