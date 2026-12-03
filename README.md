# mTLS ingress to a private AKS cluster: proof of concept

See `.scratch/aks-ingress-poc/spec.md` for what is being proved.

## Prerequisites

| Tool | Needed for | How to get it |
| --- | --- | --- |
| Windows PowerShell 5.1 | all scripts | part of Windows |
| .NET 10 SDK | local tests | |
| git | source | |
| Azure CLI, logged in (`az login`) | deploy, verify, teardown | |
| Bicep CLI | `az` builds the templates with it | `az bicep install` |
| Helm 3 (only for `lint.ps1`) | linting the chart | portable zip from `https://get.helm.sh`; check it against the matching `.sha256` file |

Docker, kubectl and a local Helm are not needed to deploy: images are built with `az acr build`
and cluster operations run through `az aks command invoke`.

The account needs to create resources and role assignments in the subscription (Owner, or
Contributor plus Role Based Access Control Administrator), and 8 vCPUs of DSv5 quota in the region.

## Commands

```powershell
dotnet test aks-ingress.slnx                 # local path, no Azure
.\scripts\lint.ps1 -HelmPath <helm.exe>      # Bicep build, chart lint
az account set --subscription <id>
.\scripts\deploy.ps1                         # shows the subscription and asks for confirmation
.\scripts\verify.ps1                         # PASS or FAIL per criterion
.\scripts\teardown.ps1                       # removes everything deploy.ps1 created
```

The three Azure scripts take `-ResourceGroup` (default `rg-aks-ingress-poc`). `deploy.ps1` and
`teardown.ps1` also take `-ConfirmSubscriptionId <current subscription id>` for unattended runs.
