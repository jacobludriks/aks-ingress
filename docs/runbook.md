# Runbook: mTLS ingress to a private AKS cluster

How to deploy, prove, use, load test and remove the proofs of concept described in
`.scratch/aks-ingress-poc/spec.md` and `.scratch/ingress-comparison/spec.md`. One deployment creates
all three ingress patterns; there is no way to deploy one alone. The README compares them.

external-service (Linux App Service) stands in for the edge provider. container-service runs in a
private AKS cluster and renders a page describing the connection it received.

All commands are run in Windows PowerShell from the root of the repository.

## A whole session

The environment bills while it exists: about A$3.4 an hour for all three patterns without the load
generator, at list prices of 2026-12-04 (an estimate). Plan the session and finish with teardown.

| Step | Command | Time seen on 2026-12-04 |
| --- | --- | --- |
| Check tools, sign-in, quota and credit | see Before deploying | |
| Deploy | `.\scripts\deploy.ps1` | 49 minutes from nothing; 14 minutes over a running environment |
| Verify | `.\scripts\verify.ps1` | a few minutes |
| Smoke load test | `.\scripts\load-test.ps1 -Pattern 1,2,3` | not recorded |
| Full load test | `.\scripts\load-test.ps1 -Mode full -Pattern 1,2,3 -VmSize Standard_D8s_v5` | about 1 hour 50 minutes |
| Tear down | `.\scripts\teardown.ps1` | 37 minutes; once 65 |
| Confirm nothing is left | see Tear down | |

## Ingress pattern 1

```
browser -> external-service -> NSG -> AGC (frontend mTLS) -> Istio mTLS -> container-service sidecar -> container-service
```

AGC is Application Gateway for Containers.

## Ingress pattern 2

```
browser -> external-service -> NSG -> Application Gateway Standard_v2 (frontend mTLS)
  -> TLS -> Istio internal ingress gateway (private) -> Istio mTLS -> container-service
```

- Application Gateway answers a missing or untrusted client certificate with HTTP 400, not with a TLS
  alert, so the page shows outcome `http` and status 400.
- It cannot present a client certificate to a backend. The ingress gateway verifies nothing about it
  and admits it by source address: its subnet, together with the SNI name of the pattern.
- `deploy.ps1` pins the ingress gateway's internal load balancer (subnet, address,
  `externalTrafficPolicy: Local`) and its replicas with `kubectl`; `verify.ps1` checks them.

## Ingress pattern 3

```
browser -> external-service -> NSG -> the same Application Gateway (frontend mTLS, its own listener)
  -> TLS -> API Management Standard v2 (private endpoint) -> mTLS (outbound VNet integration)
  -> Istio internal ingress gateway -> Istio mTLS -> container-service
```

- API Management only routes `GET` and authenticates to the ingress gateway: it validates that
  gateway's certificate against the private CA and presents a client certificate. The ingress gateway
  requires that certificate and admits it from API Management's integration subnet only.
- Public network access can only be disabled once a service and its private endpoint exist.
  `deploy.ps1` disables it after the Bicep deployment and only then gives the service its routes; a
  later run leaves it disabled.
- As early as the ingress gateway is up, `deploy.ps1` checks from a probe pod that API Management
  reaches the pod, and fails through a second API (`/control-untrusted-ca/`) whose backend accepts only
  another CA. If it cannot do both, do not switch certificate validation off.
- API Management's private endpoint accepts any caller that can reach it inside the VNet, and
  Application Gateway presents it no client certificate.

## Prerequisites

### Tools

| Tool | Needed for | How to get it |
| --- | --- | --- |
| Windows PowerShell 5.1 | all scripts | part of Windows |
| .NET 10 SDK, with access to NuGet | local tests, deploy (publishes external-service), verify (runs it locally for the blocked-direct-access check) | |
| git | source | |
| Azure CLI | deploy, verify, teardown | |
| Bicep CLI | `az` builds the templates with it | `az bicep install` |
| Helm 3 (only for `lint.ps1`) | linting the chart | portable zip from `https://get.helm.sh`; check it against the matching `.sha256` file |

Docker, kubectl, `openssl` and (for deployment) Helm are not needed: images are built with
`az acr build`, cluster operations run through `az aks command invoke`, and certificates are generated
by PowerShell alone.

### Azure

- A subscription in which you can create resource groups, resources and role assignments (Owner, or
  Contributor plus Role Based Access Control Administrator), register resource providers, and purge a
  deleted Key Vault and a deleted API Management service (Owner can).
- 8 vCPUs of DSv5 quota in the region (default `australiaeast`) for the cluster, and 4 or 8 more for
  the load generator.
- `deploy.ps1` registers any of these resource providers that are not registered yet:
  `Microsoft.ContainerService`, `Microsoft.ContainerRegistry`, `Microsoft.Network`,
  `Microsoft.ManagedIdentity`, `Microsoft.ServiceNetworking`, `Microsoft.NetworkFunction`,
  `Microsoft.Web`, `Microsoft.KeyVault`, `Microsoft.ApiManagement`.

### Operator machine

`verify.ps1` needs to reach `*.azurewebsites.net`. It must run from a machine whose public address
is not one of external-service's outbound addresses, because it proves that this machine cannot reach
AGC.

To learn which address to expect as the end user, `verify.ps1` makes one request to
`https://api.ipify.org`, a third-party service outside Azure, which answers with this machine's public
address. The request carries nothing about the PoC, but the service sees that address. To make no such
call, give the address yourself: `.\scripts\verify.ps1 -OperatorIpAddress <address>`.

## Run the local tests

No Azure is involved.

```powershell
dotnet test aks-ingress.slnx
.\scripts\lint.ps1 -HelmPath <helm.exe>      # Bicep build, chart lint and render
```

The tests run both .NET services on local ports with a fake origin gateway per ingress pattern between
them. They say nothing about how real AGC, Application Gateway, API Management or Istio behave; that
is what `verify.ps1` is for.

## Before deploying

```powershell
az account show --query "{name:name, id:id}"
az vm list-usage -l australiaeast -o table          # DSv5 vCPUs: 8 for the cluster, up to 8 more for the load generator
az apim deletedservice list -o table                # nothing of this PoC
```

- On a subscription with a spending limit, check the remaining credit in the portal (`az` could not
  read it on the subscription used). Usage stops when the credit is used up.
- Check that the Istio add-on revision is still supported and offered. The pinned `asm-1-30` has its
  end of life listed as "~Jan 2027 (expected)" in the
  [AKS Istio support policy](https://learn.microsoft.com/en-us/azure/aks/istio-support-policy) (read
  2026-12-04). `deploy.ps1` stops if the region does not offer it; `-IstioRevision` chooses another,
  which has not been tried with the pinned ALB Controller or the chart.

## Deploy

The resources are billed for as long as they exist: a private AKS cluster with two
`Standard_D4s_v5` nodes, Application Gateway for Containers, an Application Gateway `Standard_v2`
with its public IP, API Management `StandardV2` with one unit (the largest item, about A$1.44 an hour
at list price in December 2026) with a private endpoint and two private DNS zones, an internal load
balancer, a NAT gateway and its public IP, a container registry, an App Service B1 plan and a Key
Vault. Tear down when you are done.

```powershell
az login
az account set --subscription <subscription id>
.\scripts\deploy.ps1
```

The script shows the subscription and waits for you to type `yes`. Nothing else is asked. It ends by
printing the external-service URL.

| Parameter | Default | Purpose |
| --- | --- | --- |
| `-ResourceGroup` | `rg-aks-ingress-poc` | created and tagged `poc=aks-ingress-poc`; an existing group without the tag is refused. AKS creates `<name>-nodes` beside it |
| `-Location` | `australiaeast` | region |
| `-IstioRevision` | `asm-1-30` | revision of the AKS Istio add-on; the script checks the region offers it |
| `-OperatorIpAddress` | none | limits browsing to external-service to this public IPv4 address; a later run without it opens it again |
| `-ConfirmSubscriptionId` | none | skips the prompt; must be the id of the current subscription |

`-ConfirmSubscriptionId` is for running without a console to type at. Naming the subscription is the
confirmation: the script stops, having changed nothing, if `az` is set to any other one. `deploy.ps1`
and `teardown.ps1` both take it, and for `teardown.ps1` it confirms deletion without a further
question.

```powershell
.\scripts\deploy.ps1 -ConfirmSubscriptionId <subscription id>     # az account show --query id -o tsv
```

What it does, in order: checks and provider registration, certificates, Bicep, closing API Management
to the internet and giving it its routes, image build, ALB Controller and Service Mesh Extension,
container-service chart and the TLS Secrets, the ingress gateway's load balancer, the early check of
pattern 3, waits for AGC to accept the configuration and for Application Gateway to find its backends
healthy, waits for App Service to read the certificates from Key Vault, deploys the external-service
code, and waits until a request returns the page through each pattern.

A deployment of all three patterns from nothing took 49 minutes on 2026-12-04; over a running
environment, 14 minutes. While the code of a new app is starting, the last step
prints App Service's whole welcome page a few times after `Not yet:`; that is expected and ends by
itself.

It is safe to run again, both after a failure and over a working environment. A run over a working
environment replaces the container-service pod, rewrites external-service and its settings, and adds
a new version of each Key Vault secret. Over a working environment the previous external-service code
can still be answering for a short while after the script ends, because its last step only waits for
a page that came back through AGC.

Resource names carry a suffix derived from the resource group's id, so a redeployment into a group of
the same name in the same subscription reuses them. The AGC frontend name (FQDN) also came back
unchanged after a teardown and redeployment, but nothing relies on that: scripts read it from the
deployment outputs.

## Use it

Browse to the URL `deploy.ps1` printed
(`https://app-aks-ingress-poc-<suffix>.azurewebsites.net`, also deployment output
`externalServiceUrl`):

```powershell
az deployment group show -g rg-aks-ingress-poc -n aks-ingress-poc --query properties.outputs.externalServiceUrl.value -o tsv
```

The page shows what external-service sent beside the page container-service returned, including the
`X-Forwarded-For` hops (your address, then external-service's outbound address). Its links select the
certificate test mode, which can also be given as `?client-certificate=valid|none|rogue`, and the
ingress pattern (`?ingress-pattern=1|2|3`, default 1; a pattern without a configured target is refused
with HTTP 400).

external-service is a GET-only proxy. Any path and query is forwarded; every other method (`HEAD`,
`POST` and so on) is answered with 405 by external-service itself and nothing is sent to AGC. It is
enough to show the connection and not to stand in for an edge provider in front of a real application.

Browser headers are forwarded, except those that belong to the browser's connection and, on App
Service, those the platform's front end adds (`CLIENT-IP`, `X-Client-IP`, `X-Client-Port`,
`DISGUISED-HOST`, `WAS-DEFAULT-HOSTNAME`, `X-SITE-DEPLOYMENT-ID`, `X-Original-URL`,
`X-WAWS-Unencoded-URL`, `X-AppService-Proto`, `X-Forwarded-Proto`, `X-Forwarded-TlsVersion`,
`X-ARR-LOG-ID`, `X-ARR-SSL`, `X-ARR-ClientCert`, `Max-Forwards`). A browser's own header of one of
these names is dropped with them. AGC sets `X-Forwarded-Proto` itself.

| Outcome shown (`data-outcome`) | Meaning |
| --- | --- |
| `http` | the origin gateway answered; the status is shown. Expected for `valid` (200), and with 400 for `none` and `rogue` in patterns 2 and 3 |
| `tls-failure` | TCP connected, then TLS reported an error, such as an alert from AGC. Expected for `none` and `rogue` in pattern 1; the text names the error |
| `connection-closed` | TCP connected, then the connection ended with neither a response nor a TLS error. This does not show why. A refusal can end this way, and so can anything else that closes early |
| `unreachable` | no TCP connection: DNS, refused or timed out (the NSG drops packets, so a blocked source times out) |
| `server-certificate-refused` | external-service did not accept AGC's certificate |
| `no-response` | connected, but no complete response arrived in time |

On App Service the text of a rejection ends in `tlsv13 alert certificate required` (`none`) or
`tlsv1 alert unknown ca` (`rogue`). Often (in one sample, 6 of 20 calls for `none` and 15 of 25 for
`rogue`) the outcome is instead `connection-closed` with `Broken pipe`, when sending the request loses
the race with AGC closing the connection. Reload.

## Verify

```powershell
.\scripts\verify.ps1
```

It takes a few minutes, prints PASS or FAIL for each of its 35 checks (10 of them in
`verify-pattern-2.ps1`, 11 in `verify-pattern-3.ps1`) and exits 1 if any fails. It changes nothing
except for short-lived probe pods in the cluster, which it removes. The one for pattern 3's ingress
gateway entry is given the client certificates and keys it tries.
Parameters: `-ResourceGroup`, and `-OperatorIpAddress` (your public address, instead of asking
api.ipify.org). It needs the `certs\` folder that the last deployment used.

The spec's done criteria and the checks that prove them:

| Done criterion | Check |
| --- | --- |
| 1. A request through external-service shows the full client chain | `A request through external-service succeeds and shows the full client chain` |
| 2. Missing and rogue certificates rejected, valid succeeds | the check above, `No client certificate is rejected by AGC`, `A client certificate from a rogue CA is rejected by AGC` |
| 3. A direct request from the operator's machine with a valid certificate is blocked | `A request from this machine straight to AGC with a valid client certificate is blocked` |
| 4. A plaintext call to the pod from outside the mesh is refused | `A plaintext call from a temporary pod outside the mesh is refused` |
| 5. The environment deploys and tears down by script | **none.** `verify.ps1` prints it as `NOT CHECKED`, and its closing line says so |

A run with no failures therefore shows criteria 1 to 4 only. Criterion 5 is shown by this sequence,
which destroys the environment and takes over an hour:

1. `.\scripts\teardown.ps1` ends with `Removed: ...`, which it prints only after finding nothing left.
2. `.\scripts\deploy.ps1`, with no resource group present, ends without a manual step.
3. `.\scripts\verify.ps1` reports no failures.

It was done for pattern 1 on 2026-12-03 (ticket 06 of `aks-ingress-poc`, under Comments). For all
three patterns, on 2026-12-04, a deployment from nothing at commit `a1102b8` was followed by a verify
run that passed 33 of 35, because two expectations in the checks were wrong; verify passed 35 of 35
after a redeploy over that environment at commit `6efeda4`. No single deployment from nothing has been
followed directly by a fully passing verify (ticket 05 of `ingress-comparison`).

The other checks cover the private API server, the absence of public IPs in the cluster, the sidecar
and strict mTLS, mTLS inside the mesh, the pinned ALB Controller versions, the Gateway API resources,
AGC's mesh identity at the pod, Key Vault access and the NSG rules.

`verify-pattern-2.ps1` checks pattern 2: the gateway's configuration and NSG, the ingress gateway's
private address and replicas, backend health, refusal of a caller outside Application Gateway's
subnet, the full chain (it prints every header the pod received), the ingress gateway's mesh identity,
both rejections and the blocked direct request.

`verify-pattern-3.ps1` checks pattern 3: API Management's SKU, private endpoint, disabled public
network access and VNet integration; that it only routes, and holds no API besides the route and the
control; that it refuses this machine over the
internet; the private call with its control; backend health; that the ingress gateway refuses any
certificate but API Management's, and that one from outside its subnet; the full chain; the mesh
identity; both rejections and the blocked direct request.

## Load test

The load generator plays the edge and calls an origin gateway directly with external-service's client
certificate (`docs/adr/0002-load-generator-bypasses-edge-stand-in.md`). It needs a deployed
environment, its `certs\` folder, the Windows OpenSSH client (`ssh`, `scp`, `ssh-keygen`), 4 more
vCPUs of DSv5 quota, and a public address of this machine from which TCP 22 can go out.

```powershell
.\scripts\load-test.ps1                   # smoke: seconds per step; fails on any error or failure to connect
.\scripts\load-test.ps1 -Mode full        # the measured profile; about 35 to 45 minutes per pattern
.\scripts\load-test.ps1 -Pattern 1,2      # patterns 1 and 2, one after the other (default: 1)
.\scripts\load-test.ps1 -Remove           # removes a load generator that was kept or left behind
```

It asks for confirmation (or takes `-ConfirmSubscriptionId`), creates a billable VM with a static
public IP in its own VNet in the PoC resource group (`infra\load-generator.bicep`), adds the rule
`allow-https-from-load-generator` for that one address to the origin gateway's NSG while the pattern
is loaded, and removes the rule and the VM at the end, also after a failure. `-KeepLoadGenerator`
leaves the VM (billed) for another run. A run of `deploy.ps1` replaces the NSG's rules, so it never
keeps an allowance; do not run it, or `verify.ps1`, during a load test. (The NSG check of pattern 2
accepts the rule while it names the load generator's address; that of pattern 1 does not.) Pattern 2
is called at Application Gateway's public address as `pattern-2.aks-ingress-poc.internal`, pattern 3
at the same address as `pattern-3.aks-ingress-poc.internal`. Other
parameters: `-Runs`, `-SteadySeconds`, `-RampStepSeconds`, `-WarmUpSeconds`, `-VmSize`,
`-OperatorIpAddress` (SSH is admitted from it alone; left out, it is asked of api.ipify.org),
`-OutputDirectory`.

Results go to `load-results\<time>-<mode>\`: `summary.md` and `summary.json`, `run.json` (profile and
capacity settings) and per pattern the raw k6 summaries and logs, the steps and the CPU samples of
the cluster. They hold no keys or certificates (`run.json` does record the origin gateways' addresses
and the load generator's). `.\scripts\summarise-load.ps1 -Directory <folder>`
writes the summary again from the raw files. The limiting component it names is inferred from CPU
use during the first step that was not sustained; check it before relying on it.

### A full run

```powershell
.\scripts\load-test.ps1 -Pattern 1,2,3                                           # smoke first
.\scripts\load-test.ps1 -Mode full -Pattern 1,2,3 -VmSize Standard_D8s_v5
```

- Use `Standard_D8s_v5`. The default `Standard_D4s_v5` ran out of CPU at 1500 new handshakes a second,
  and even eight vCPUs set most of the new-handshake maxima of patterns 1 and 2.
- The defaults are 15-second steps, a 30-second warm-up and 3 runs. Longer steps
  (`-SteadySeconds`, `-RampStepSeconds`) give p99 and the limiting component more samples, and would
  give Application Gateway time to scale (3 to 5 minutes).
- One full run of three patterns brought about 256 GB of responses to the load generator. **Whether
  Azure bills that as internet egress or bandwidth is unverified.** Check the cost analysis before
  repeating large runs; the list price of internet egress was A$0.18 per GB after 100 GB a month.
- Before relying on a summary, compare a few figures with the raw files under `pattern-<n>\k6\` and
  `steps.tsv`. In the saturation tables, "Runs agreeing" counts runs that infer the same limiting
  component, not the same maximum; the list under each table gives each run.
- Afterwards, `az network nsg rule list -g rg-aks-ingress-poc --nsg-name <nsg> -o table` should show
  no `allow-https-from-load-generator` on `nsg-aks-ingress-poc-agc` or on the Application Gateway
  subnet's NSG.

The run the README cites is `load-results\20261204-053846-full\`.

## Tear down

```powershell
.\scripts\teardown.ps1
```

It shows the subscription and what it is about to delete, and waits for `yes` (or takes
`-ConfirmSubscriptionId`; `-ResourceGroup` as for deploy). It deletes API Management, the cluster, the
AGC association, frontend and resource, the role assignments scoped in the two resource groups, and
the resource group; purges the Key Vault and the API Management service deleted with it (the latter
would otherwise hold its name for 48 hours); checks that none of these is left; and deletes the
generated files in `certs\`. It refuses a resource group without the PoC tag. After a partial
failure, run it again.

AKS removes the node resource group `<name>-nodes` with the cluster. Should it be left behind, the
script deletes it only if Azure records a cluster of the PoC resource group as its manager and, when
the PoC resource group is already gone, the node group also carries the tag `poc=aks-ingress-poc`
(passed on from the cluster). Otherwise it leaves the group and its role assignments alone and says so.
This path has been tried against a mocked `az` only.

It leaves, on purpose:

- resource provider registrations in the subscription. `deploy.ps1` registers those of the list under
  Prerequisites that are missing and records nothing about which; in the subscription used so far,
  `Microsoft.ServiceNetworking` and `Microsoft.NetworkFunction` were registered for this PoC and
  remain. Registrations cost nothing. To remove one that nothing else in the subscription uses:
  `az provider unregister -n <namespace>`;
- `NetworkWatcherRG`, which Azure itself creates in a subscription that has virtual networks;
- records Azure keeps by itself: the activity log, and an entry for the deleted web app
  (`az webapp deleted list`), which does not stop an app of the same name being created again.

Allow 40 minutes (37 seen with all three patterns), and more if Azure happens to be upgrading the
nodes (65 seen once; see Troubleshooting).

Afterwards, confirm that nothing billable or soft-deleted is left:

```powershell
az group exists -n rg-aks-ingress-poc                 # false
az group exists -n rg-aks-ingress-poc-nodes           # false
az keyvault list-deleted -o table                     # nothing of this PoC
az apim deletedservice list -o table                  # nothing of this PoC
az network public-ip list -o table
az network application-gateway list -o table
```

## Certificates

`new-certificates.ps1` (run by `deploy.ps1`) writes into `certs\`, which git ignores:

| File | Content | Goes to |
| --- | --- | --- |
| `ca.crt` | private CA certificate | cluster Secret, Key Vault |
| `server.crt`, `server.key` | AGC's server certificate for `container-service.aks-ingress-poc.internal` | cluster Secret |
| `client.pem` | external-service's client certificate and key | Key Vault |
| `rogue-ca.crt` | a CA nothing trusts | API Management as a thumbprint (the control API), the load generator (the smoke control) |
| `rogue-client.pem` | client certificate and key from the rogue CA | Key Vault |
| `pattern-2-origin.pfx`, `.pfx.password`, `.crt` | Application Gateway's listener certificate for `pattern-2.aks-ingress-poc.internal` | Application Gateway |
| `pattern-2-ingress.crt`, `pattern-2-ingress.key` | the ingress gateway's certificate for `ingress-2.aks-ingress-poc.internal` | cluster Secret |
| `pattern-3-origin.pfx`, `.pfx.password`, `.crt` | Application Gateway's listener certificate for `pattern-3.aks-ingress-poc.internal` | Application Gateway |
| `pattern-3-ingress.crt`, `pattern-3-ingress.key` | the ingress gateway's certificate for `ingress-3.aks-ingress-poc.internal`, with the CA's after it | cluster Secret |
| `apim-client.pfx`, `.pfx.password` | API Management's client certificate and key (`apim-client.aks-ingress-poc.internal`) | API Management |
| `apim-client.pem` | the same as PEM | the probe pod of `verify.ps1` |

Application Gateway also gets `ca.crt`, to verify its caller and pattern 2's backend; the cluster
Secret of pattern 3 holds it to verify API Management, which in turn is given the thumbprints of both
CAs.

The private keys of both CAs are discarded. A complete set is reused, whatever its age; an incomplete
one, such as one from before pattern 2, is replaced as a whole. The certificates are valid for a year.
To replace them:

```powershell
.\scripts\new-certificates.ps1 -Force
.\scripts\deploy.ps1
```

The set exists only in the checkout that deployed. Deploying from another checkout without it creates
a new set and replaces both the cluster Secrets and the vault secrets.

## Troubleshooting

### Looking inside the cluster

The API server is private. Run commands through Azure; check `exitCode` in the output, because `az`
itself succeeds even when the command fails.

```powershell
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl get pods -A"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl describe gateway,httproute,frontendtlspolicy -n container-service"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl logs -n azure-alb-system deployment/alb-controller --tail=100"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl logs -n container-service deployment/container-service --tail=100"
```

external-service logs: `az webapp log tail -g rg-aks-ingress-poc -n <app name>`.

### Deployment

| Symptom | Cause and action |
| --- | --- |
| `Not confirmed` or `-ConfirmSubscriptionId ... is not the current subscription` | nothing was changed; check `az account show` |
| `exists without the tag poc=aks-ingress-poc` | the group is not this PoC's; use another `-ResourceGroup` |
| `Istio add-on revision ... is not offered` | pass `-IstioRevision` with one the message lists. The ALB Controller versions are pinned in `scripts\common.ps1` |
| quota error while creating the cluster | request DSv5 quota, or tear down and deploy in another `-Location` |
| authorisation error on a role assignment or provider registration | see the permissions under Prerequisites |
| a vault name is reported as taken | a soft-deleted vault from an earlier environment: run `teardown.ps1`, or `az keyvault list-deleted` and `az keyvault purge` |
| `Image build ... ended with status` | `az acr task logs -r <registry> --run-id <id>` |
| `AGC has not taken up the configuration` | the report names the condition and reason; then see the ALB Controller log. New role assignments can take some minutes: run `deploy.ps1` again |
| `App Service has not read the certificates from Key Vault` | usually the app's new role on the vault has not taken effect; the script retries for about ten minutes. Run it again |
| `external-service did not return the page through AGC` | the message carries external-service's outcome; see the table under Use it. For `unreachable`, compare the NSG with the app's outbound addresses |
| `Command in the cluster failed` | the message carries the command's output. `az` waits about five minutes for a command; run `deploy.ps1` again |

Never run `helm upgrade` on the release `alb-controller-servicemesh-extension`: its post-upgrade hook
removes the namespace's mesh label and the client certificate Secret that AGC uses towards the
sidecar. `deploy.ps1` leaves an installation of the pinned version alone, so if someone has upgraded
it, uninstall it first and then deploy again (a recovery that has not been tried):

```powershell
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "helm uninstall alb-controller-servicemesh-extension -n azure-alb-system --wait"
.\scripts\deploy.ps1
```

### Patterns 2 and 3

```powershell
az network application-gateway show-backend-health -g rg-aks-ingress-poc -n agw-aks-ingress-poc
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl get service,hpa,pods -n aks-istio-ingress -o wide"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl get gateways.networking.istio.io,virtualservices.networking.istio.io,authorizationpolicies.security.istio.io -A"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl logs -n aks-istio-ingress deployment/aks-istio-ingressgateway-internal-asm-1-30 --tail=50"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl exec -n aks-istio-ingress deployment/aks-istio-ingressgateway-internal-asm-1-30 -- pilot-agent request GET stats | grep -i ssl"
az rest --method get --url "https://management.azure.com/subscriptions/<id>/resourceGroups/rg-aks-ingress-poc/providers/Microsoft.ApiManagement/service/<apim>/backends/ingress?api-version=2025-03-01-preview"
```

The causes below follow from the configuration; most of these symptoms have not been seen in Azure.

| Symptom | Cause and action |
| --- | --- |
| `A soft-deleted API Management service holds the name` | run `teardown.ps1`, which purges it, or `az apim deletedservice purge` |
| `The load balancer has address ..., not 10.0.6.4` | the ingress gateway's load balancer did not move to its subnet and address; the output describes the Service. Check the cluster identity's role on subnet `istio-ingress`, then deploy again |
| `Application Gateway does not find backend 'pattern-2' healthy` | the message carries the probe's account. Check the load balancer address, the Secret `ingress-pattern-2-tls` and that `certs\` is the set of this deployment |
| `The early check of pattern 3 failed` | **the environment is up and billed.** Look at the ingress gateway's log and statistics and the backend (commands above), then fix or tear down. Do not switch certificate validation off |
| `API Management ... is not closed to the internet` | the change was refused or is still being applied: run `deploy.ps1` again, and check `publicNetworkAccess` |
| the ingress gateway answers 403 `RBAC: access denied` | the caller's source address or SNI matches no rule. Check `externalTrafficPolicy: Local` on the gateway's Service; without it the source is not the caller's |
| pattern 2 or 3 answers HTTP 400 to the valid certificate | Application Gateway did not accept the client certificate: `certs\`, Key Vault and the gateway are from different sets |
| `verify.ps1` finds the ingress gateway's settings or replicas changed | they are set with `kubectl`, not Bicep: run `deploy.ps1` again |

### Load testing

| Symptom | Cause and action |
| --- | --- |
| `Not enough quota in ... for ...` | choose a smaller `-VmSize` or request quota |
| `SSH to the load generator ... does not work` | pass `-OperatorIpAddress` with the address this machine uses for TCP 22 |
| `failed: no successful request to ...` | the load generator was not admitted, or the pattern does not work: run `verify.ps1`, and see `admission.log` in the results |
| `failed: smoke steps: ...` | a smoke step had errors, or the control step did not see the server certificate refused; see the step's log under `pattern-<n>\k6\` |
| limiting component `not determined: no cluster sample during the failing step` | the samples through `az aks command invoke` lag and can miss a 15-second step: run again, with longer steps if it matters |
| limiting component `load generator CPU` | the maximum is the generator's; use a larger `-VmSize` |
| `Still present in ...` after removal | run `.\scripts\load-test.ps1 -Remove` again; the load generator bills until it is gone |
| the NSG check of pattern 1 fails in `verify.ps1` | do not verify during a load test; if none is running, `.\scripts\load-test.ps1 -Remove` |

### Verification

| Symptom | Cause and action |
| --- | --- |
| the full-chain check expects another address as the end user | this machine reaches the internet from more than one address: pass `-OperatorIpAddress` |
| HTTP 403 from external-service | it was deployed with `-OperatorIpAddress` for another address: deploy again |
| the NSG allowlist differs from the app's outbound addresses | the app's addresses changed since the last deployment: deploy again |
| `The connection closed every time before ... was read` | every attempt ended in `Broken pipe`; run verify again |
| the direct-access check gives `connected` | this machine's address is admitted: check it against the app's `possibleOutboundIpAddresses`, and the NSG on subnet `agc` |
| many checks are "Not judged" | they depend on the valid call succeeding; fix the first failure |
| TLS failures for the valid mode, or a server certificate refused | `certs\`, the cluster Secrets and the vault are from different sets: deploy again from this checkout |

### Teardown

| Symptom | Cause and action |
| --- | --- |
| deleting the cluster fails with `ResourceGroupDeletionBlocked` or `OperationNotAllowed ... Rolling Upgrade in progress` | Azure is upgrading the nodes itself. The script tries up to six times, five minutes apart. If it still fails, wait for the upgrade (`az vmss rolling-upgrade get-latest -g rg-aks-ingress-poc-nodes -n <scale set>`) and run it again |
| `Teardown is incomplete` | the message lists what is left; run `teardown.ps1` again |
| `resource group <name>-nodes, not touched` | nothing shows the group is this PoC's. Check it (`az group show -n <name>-nodes`); delete it by hand only if it is yours to remove |
| `soft-deleted API Management` listed as left | the purge had not finished, or was refused: run `teardown.ps1` again, or `az apim deletedservice list` and `az apim deletedservice purge --service-name <name> --location <region>` |
| the Key Vault purge is refused | the account lacks the purge permission: have a subscription Owner run `teardown.ps1` |

## Accepted limitations

This is a proof of concept, not a production design.

- App Service's default outbound addresses are shared with other Azure tenants, so the NSG only
  narrows exposure. mTLS is the authentication.
- external-service is open unless deployed with `-OperatorIpAddress`: anyone who finds it can send
  requests through it to container-service.
- The pod cannot see external-service's client certificate: it ends at AGC. `X-Forwarded-Client-Cert`
  names AGC's mesh identity. No documentation was found that AGC forwards client certificate details.
- The NSG allowlist is read from the app only at deployment.
- external-service strips the App Service front-end headers that were seen (listed under Use it). One
  the platform adds later would reach the pod.
- external-service proxies GET requests only.
- One container-service replica, a free-tier cluster and a B1 plan: no autoscaling or high
  availability. Availability during a redeployment has not been measured.
- A private CA and a made-up hostname, no rotation or revocation. Certificates and keys sit in
  `certs\` on the operator's machine.
- Public container registry and Key Vault endpoints (with authentication); the only private endpoint
  is API Management's. No firewall, forced tunnelling or hub peering; no outbound deny rules.
- No WAF, DDoS protection, dashboards, alerting, CI/CD, custom domain or user authentication. No real
  Akamai integration.
- Pattern 2 has no mutual TLS from Application Gateway into the cluster: the ingress gateway admits
  it by source address and SNI only, so anything placed in Application Gateway's subnet would be
  admitted (only Application Gateways can be).
- API Management's private endpoint admits any caller in the VNet, and Application Gateway presents
  it no client certificate. During a first deployment the service is open to the internet until
  `deploy.ps1` closes it, with no API on it. The control API (`/control-untrusted-ca/`) stays
  deployed, and every call to it must fail.
- The origin gateways accept any client certificate the private CA signed, and check no revocation.
- Any mesh identity may call the pod: strict mTLS, but no authorisation policy on it.
- The Istio add-on revision `asm-1-30` is near its end of life (see Before deploying).
- Cluster operations use `az aks command invoke`, which is a convenience for an operator rather than
  a delivery pipeline.
