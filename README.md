# mTLS ingress to a private AKS cluster: proof of concept

A browser reaches a container in a private AKS cluster through external-service (App Service,
standing in for an edge provider), Application Gateway for Containers with client certificate
verification, and the AKS Istio mesh.

- [Runbook](docs/runbook.md): prerequisites, deployment, verification, teardown, troubleshooting,
  accepted limitations.
- [Spec](.scratch/aks-ingress-poc/spec.md): what is being proved.

## What it looks like

A request with the valid client certificate, as external-service shows it:

![external-service result page for the valid certificate mode. On the left, the request headers sent by external-service. On the right, HTTP status 200 and the page returned through AGC by container-service. Client IP addresses are redacted.](docs/images/external-service-valid-certificate.png)

- **Sent by external-service** (left): the request to the AGC frontend. The links above it switch
  between a valid, missing and rogue-CA client certificate.
- **Returned through AGC** (right): container-service's description of the connection it received.
  `X-Forwarded-Client-Cert` names AGC's mesh identity, because external-service's client certificate
  is verified by AGC and terminates there. The `X-Forwarded-For` route lists the end user, then
  external-service's outbound address.

Client IP addresses are redacted. The screenshot predates the removal of the headers that App
Service's front end adds (`CLIENT-IP`, `X-ARR-SSL` and others), so a current deployment sends
[fewer headers](docs/runbook.md#use-it) than shown.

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
