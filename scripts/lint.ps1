<#
.SYNOPSIS
Builds the Bicep and lints and renders the Helm chart. Needs no Azure login.

.PARAMETER HelmPath
helm.exe to use; defaults to the one on PATH.
#>
[CmdletBinding()]
param(
    [string]$HelmPath = 'helm'
)

. (Join-Path $PSScriptRoot 'common.ps1')

Write-Step 'Bicep build'
foreach ($template in 'main.bicep', 'api-management-api.bicep', 'load-generator.bicep') {
    Invoke-Native 'az' @('bicep', 'build', '--file', (Join-Path $script:RepoRoot "infra\$template"), '--stdout') | Out-Null
    Write-Host "infra/$template builds."
}

Write-Step 'Helm lint and render'
$chart = Join-Path $script:RepoRoot 'charts\container-service'
$values = Join-Path $chart 'ci\lint-values.yaml'
Write-Host (Invoke-Native $HelmPath @('lint', $chart, '--strict', '--values', $values))
Invoke-Native $HelmPath @('template', 'container-service', $chart, '--values', $values) | Out-Null
Write-Host 'charts/container-service lints and renders.'
