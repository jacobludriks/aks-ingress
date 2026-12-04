# mTLS ingress to a private AKS cluster: proof of concept

Publishes a container in a private AKS cluster to an edge provider (such as Akamai) with mutual TLS
on both hops the PoC controls: edge to Azure Application Gateway for Containers (AGC), and AGC to the
pod through the AKS Istio add-on. No Akamai is involved: a reverse proxy on Azure App Service stands
in for it.

| Component | What it is |
| --- | --- |
| **external-service** | .NET 10 reverse proxy on Linux App Service (`B1`), public. Stands in for the edge provider: sets the edge headers, presents a client certificate to AGC, shows what it sent beside what came back, and offers certificate test modes |
| **AGC** | Application Gateway for Containers with a public frontend. Terminates TLS, requires a client certificate from a private CA, and connects to the pod over Istio mTLS |
| **container-service** | .NET 10 HTTP service in a private AKS cluster. Renders an HTML page describing the connection it received |

Further reading:

- [Runbook](docs/runbook.md): deployment, verification, teardown and troubleshooting in full.
- [Spec](.scratch/aks-ingress-poc/spec.md): what is being proved. The tickets beside it record what
  was observed.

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

## Data flow

### Request and response path

```mermaid
flowchart LR
    browser(["Browser"])

    subgraph appsvc["Azure App Service (public, no VNet integration)"]
        frontend["App Service front end"]
        edge["external-service<br/>(edge stand-in)"]
    end

    kv[("Key Vault<br/>client cert, rogue cert, CA")]

    subgraph vnet["VNet 10.0.0.0/16"]
        subgraph agcsubnet["Subnet agc 10.0.4.0/24"]
            nsg{{"NSG: TCP 443 only from<br/>external-service outbound IPs"}}
            agc["Application Gateway<br/>for Containers<br/>public frontend"]
        end
        subgraph aks["Subnet aks-nodes 10.0.0.0/22: private AKS"]
            subgraph pod["Pod, namespace container-service"]
                sidecar["Istio sidecar"]
                app["container-service<br/>:8080"]
            end
        end
    end

    browser -- "1. HTTPS, public certificate,<br/>no sign-in" --> frontend
    frontend -- "2. HTTP, browser IP appended<br/>to X-Forwarded-For" --> edge
    kv -. "app settings, read with<br/>managed identity" .-> edge
    edge -- "3. mTLS with private CA<br/>SNI and Host = made-up name" --> nsg
    nsg --> agc
    agc -- "4. Istio mTLS,<br/>AGC's mesh identity" --> sidecar
    sidecar -- "5. plain HTTP<br/>inside the pod" --> app
```

The response returns along the same connections. external-service puts the page from
container-service in a sandboxed frame beside a table of what it sent.

### One request, step by step

```mermaid
sequenceDiagram
    autonumber
    actor B as Browser
    participant E as external-service
    participant A as AGC
    participant S as Istio sidecar
    participant C as container-service

    B->>E: GET /path?client-certificate=valid (HTTPS)
    Note over E: Drop connection and platform headers.<br/>Append browser IP to X-Forwarded-For.<br/>Overwrite True-Client-IP.
    E->>A: TCP 443 (the NSG admits only external-service)
    E->>A: TLS handshake, SNI = container-service.aks-ingress-poc.internal
    A-->>E: Server certificate, checked against the private CA and hostname
    E->>A: Client certificate
    Note over A: Must be signed by the private CA
    E->>A: GET /path with the edge headers
    Note over A: Append external-service IP to X-Forwarded-For.<br/>Set X-Forwarded-Proto and X-Request-Id.
    A->>S: HTTP over Istio mTLS (PeerAuthentication STRICT)
    Note over S: Adds X-Forwarded-Client-Cert<br/>naming AGC's mesh identity
    S->>C: Plain HTTP on loopback
    C-->>S: HTML page describing the connection
    S-->>A: Over mTLS
    A-->>E: Over TLS
    E-->>B: What was sent, beside the returned page
```

### What happens to the headers

| Header | external-service | AGC | At the pod |
| --- | --- | --- | --- |
| `X-Forwarded-For` | appends the browser's address (the front end's `address:port` entry is replaced, not duplicated) | appends external-service's outbound address | read from the right: rightmost = external-service, next = end user, anything further left = untrusted client input |
| `True-Client-IP` | overwritten with the browser's address | passed through | the end user's address |
| `X-Forwarded-Proto` | platform's value dropped | set, replacing any caller's | as set by AGC |
| `X-Request-Id` | forwarded | set, replacing any caller's | for correlation with logs |
| `X-Forwarded-Client-Cert` | forwarded | a caller's value does not reach the pod | set by Istio: `.../ns/azure-alb-system/sa/alb-controller-istio-extension-sa` |
| `x-azure-ja4-fingerprint` | not set | added | TLS fingerprint of AGC's caller |
| `Host` | the made-up hostname | | |
| `X-Ingress-Pattern` | not set | set to `1` by the `HTTPRoute`, replacing any caller's | selects the hop labels; absent means pattern 1 |

external-service also drops connection headers (`Host`, `Connection`, `Keep-Alive`, `TE`, `Trailer`,
`Transfer-Encoding`, `Upgrade`, `Expect`, `Accept-Encoding`, the `Proxy-*` headers) and, on App
Service, the headers the platform front end adds (listed in the runbook).

The pod **cannot** see external-service's client certificate: it ends at AGC. The pod's TCP peer is
its own sidecar (`127.0.0.6`).

### Rejected paths

| Attempt | Stopped by | What the caller sees |
| --- | --- | --- |
| Any source other than external-service, even with a valid certificate | NSG on the AGC subnet | TCP connect times out |
| No client certificate | AGC, during TLS | alert `certificate required` (TLS 1.2: `handshake failure`) |
| Certificate from a rogue CA | AGC, during TLS | alert `unknown ca` |
| Missing or wrong SNI | AGC | connection reset |
| Plaintext call to the pod from outside the mesh | sidecar (STRICT mTLS) | connection reset |

### Test modes

Choose with the links on the page, or `?client-certificate=valid|none|rogue`.

The ingress pattern is chosen the same way, or with `?ingress-pattern=1|2|3`; without it, pattern 1.
Only patterns with a configured target can be chosen. So far only pattern 1 is deployed to Azure;
patterns 2 and 3 exist on the local path alone.

| Outcome shown | Meaning |
| --- | --- |
| `http` | AGC answered, with the status shown. Expected for `valid` |
| `tls-failure` | TLS reported an error, such as an alert. Expected for `none` and `rogue` |
| `connection-closed` | the connection ended with no response and no TLS error. Common on App Service for `none` and `rogue`, when the close overtakes the alert. Reload |
| `unreachable` | no TCP connection |
| `server-certificate-refused` | external-service did not accept AGC's certificate |
| `no-response` | connected, but no complete response in time |

## Azure architecture

Deployed into one resource group (default `rg-aks-ingress-poc`, region `australiaeast`). AKS adds
`<name>-nodes`.

| Resource | Notes |
| --- | --- |
| VNet | subnets `aks-nodes` (`10.0.0.0/22`) and `agc` (`10.0.4.0/24`, delegated, must be exactly /24) |
| NAT gateway and public IP | cluster egress. No outbound deny rules |
| AKS | free tier, private API server, 2 x `Standard_D4s_v5`, Azure CNI Overlay, Istio add-on `asm-1-30` in sidecar mode, OIDC issuer and workload identity |
| Container registry | public with authentication. The kubelet identity has AcrPull |
| AGC | resource, public frontend, subnet association ("bring your own") |
| ALB Controller identity | federated with the controller's service account, which configures AGC |
| NSG on `agc` | allow TCP 443 from all of external-service's possible outbound addresses, allow `AzureLoadBalancer`, deny other inbound |
| App Service | Linux `B1`, HTTPS only, system-assigned identity, no VNet integration |
| Key Vault | public endpoint, RBAC. Holds external-service's three PEM secrets |

In the cluster:

| Item | Notes |
| --- | --- |
| ALB Controller and Service Mesh Extension | Helm charts, both pinned at `1.13.1` in `scripts/common.ps1`. Never `helm upgrade` the extension (see the runbook) |
| `Gateway`, `HTTPRoute`, `FrontendTLSPolicy` | HTTPS listener, route to container-service, client certificate verification |
| `PeerAuthentication` | `STRICT` in namespace `container-service` |
| `Deployment`, `Service`, `ServiceAccount` | one replica, `ClusterIP`, non-root |
| Secrets `agc-listener-tls`, `agc-client-ca` | AGC's server certificate and the CA, created by `deploy.ps1` |

There is no Istio ingress gateway, and nothing in the cluster has a public IP of its own.

## Certificates

`scripts/new-certificates.ps1`, run by `deploy.ps1`, writes into `certs/` (ignored by git):

| File | Content | Goes to |
| --- | --- | --- |
| `ca.crt` | private CA certificate | cluster Secret, Key Vault |
| `server.crt`, `server.key` | AGC's server certificate for `container-service.aks-ingress-poc.internal` | cluster Secret |
| `client.pem` | external-service's client certificate and key | Key Vault |
| `rogue-ca.crt` | a CA nothing trusts | stays local |
| `rogue-client.pem` | client certificate and key from the rogue CA | Key Vault |

CA private keys are discarded. Certificates are valid for a year, and an existing complete set is
reused. `teardown.ps1` deletes them.

## Getting started

### Prerequisites

| Tool | Needed for |
| --- | --- |
| Windows PowerShell 5.1 | all scripts |
| .NET 10 SDK with NuGet access | tests, deploy, verify |
| git | source |
| Azure CLI, with Bicep (`az bicep install`) | deploy, verify, teardown |
| Helm 3 | `lint.ps1` only |

Docker, kubectl and `openssl` are not needed. In Azure you need Owner (or Contributor plus Role Based
Access Control Administrator), the right to purge a deleted Key Vault, and 8 vCPUs of DSv5 quota.

### Run locally, without Azure

```powershell
dotnet test aks-ingress.slnx                 # both services with a fake origin gateway between them
.\scripts\lint.ps1 -HelmPath <helm.exe>      # Bicep build, chart lint
```

The tests say nothing about how real AGC or Istio behave.

### Deploy, verify, tear down

```powershell
az login
az account set --subscription <id>
.\scripts\deploy.ps1                         # billable; shows the subscription and asks for confirmation
.\scripts\verify.ps1                         # PASS or FAIL per check
.\scripts\teardown.ps1                       # removes everything deploy.ps1 created
```

- `deploy.ps1` takes about 25 minutes from nothing, prints the external-service URL, and is safe to
  run again. Teardown can take half an hour or more.
- **The resources are billed for as long as they exist.** Tear down when you are done.
- Operator commands reach the private cluster through `az aks command invoke`, and images are built
  with `az acr build`.
- `deploy.ps1` registers any missing resource providers in the subscription. Teardown leaves them
  registered.

| Parameter | Scripts | Purpose |
| --- | --- | --- |
| `-ResourceGroup` | all three | default `rg-aks-ingress-poc` |
| `-Location` | deploy | default `australiaeast` |
| `-IstioRevision` | deploy | default `asm-1-30` |
| `-OperatorIpAddress` | deploy | limits browsing to external-service to this address |
| `-OperatorIpAddress` | verify | your public address. Without it, `verify.ps1` asks the third-party service `api.ipify.org` |
| `-ConfirmSubscriptionId` | deploy, teardown | skips the prompt. Must match the current subscription |

### Done criteria

| Criterion | Proved by |
| --- | --- |
| 1. A request through external-service shows the full client chain | `verify.ps1` |
| 2. Missing and rogue certificates are rejected, the valid one succeeds | `verify.ps1` |
| 3. A direct request to AGC from the operator's machine is blocked | `verify.ps1` |
| 4. A plaintext call to the pod from outside the mesh is refused | `verify.ps1` |
| 5. The environment deploys and tears down by script | running teardown, deploy and verify in turn. `verify.ps1` prints `NOT CHECKED` |

On 2026-12-03 a teardown, a deployment from nothing and a verify run (14 of 14 checks) succeeded.
Scripts and templates changed afterwards in response to code review. With those changes, a redeploy
over the running environment passed verify (14 of 14) and a later teardown completed in one run, but
a deployment from nothing has not been run.

## Application settings

external-service (set by Bicep on App Service):

| Setting | Meaning |
| --- | --- |
| `Agc__Address` | `https://` URL to connect to: the AGC-generated FQDN |
| `Agc__Hostname` | name sent as SNI and `Host`, and expected in AGC's certificate |
| `Agc__ClientCertificatePem` | client certificate and key (Key Vault reference) |
| `Agc__RogueClientCertificatePem` | rogue certificate and key (Key Vault reference) |
| `Agc__CaCertificatePem` | the only CA trusted for AGC's certificate (Key Vault reference) |
| `Agc__TimeoutSeconds` | optional, default 20 |
| `Pattern2__Address`, `Pattern2__Hostname` | optional, both or neither: the target of ingress pattern 2. It uses the `Agc__` certificates and timeout. Not yet set by Bicep |
| `Pattern3__Address`, `Pattern3__Hostname` | the same for ingress pattern 3 |
| `Edge__FrontEndSuppliesClientAddress` | `true` behind the App Service front end |
| `ASPNETCORE_FORWARDEDHEADERS_ENABLED` | `false`, so ASP.NET does not consume the front end's `X-Forwarded-For` entry |

container-service takes `POD_NAME` (set by the chart; the machine name otherwise).

## Repository layout

| Path | Content |
| --- | --- |
| `src/external-service/` | the edge stand-in |
| `src/container-service/` | the service in the cluster, and its Dockerfile |
| `tests/LocalPath.Tests/` | end-to-end tests on local ports with a fake origin gateway per ingress pattern |
| `infra/` | Bicep: `main.bicep` and modules |
| `charts/container-service/` | Helm chart for everything the PoC puts in the cluster, apart from the ALB charts and the TLS Secrets |
| `scripts/` | `deploy`, `verify`, `teardown`, `new-certificates`, `lint`, shared `common.ps1` |
| `docs/runbook.md` | operating instructions |
| `.scratch/aks-ingress-poc/` | spec and tickets |

## Limitations

This is a proof of concept, not a production design.

- App Service outbound addresses are shared with other Azure tenants, so the NSG only narrows
  exposure. **mTLS is the authentication.**
- external-service is open unless deployed with `-OperatorIpAddress`, so anyone who finds it can send
  requests through it. It proxies `GET` only, and only to the configured AGC target.
- The NSG allowlist is read from the app only at deployment: redeploy if the addresses change.
- The pod cannot see the edge's client certificate. No documentation was found that AGC forwards it.
- One replica, free-tier cluster, `B1` plan: no autoscaling or high availability.
- Private CA and made-up hostname, with no rotation or revocation.
- Public Key Vault and registry endpoints. No private endpoints, firewall, WAF, DDoS protection,
  monitoring, CI/CD, custom domain or user authentication.
