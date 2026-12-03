# mTLS ingress to a private AKS cluster: proof of concept

A browser reaches a container in a private AKS cluster through external-service (App Service,
standing in for an edge provider), Application Gateway for Containers with client certificate
verification, and the AKS Istio mesh.

- [Runbook](docs/runbook.md): prerequisites, deployment, verification, teardown, troubleshooting,
  accepted limitations.
- [Spec](.scratch/aks-ingress-poc/spec.md): what is being proved.

## Commands

```powershell
dotnet test aks-ingress.slnx                 # local path, no Azure
.\scripts\lint.ps1 -HelmPath <helm.exe>      # Bicep build, chart lint
az login
az account set --subscription <id>
.\scripts\deploy.ps1                         # billable; shows the subscription and asks for confirmation
.\scripts\verify.ps1                         # PASS or FAIL per check; done criterion 5 is not checked
.\scripts\teardown.ps1                       # removes everything deploy.ps1 created
```
