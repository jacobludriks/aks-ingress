# mTLS ingress to a private AKS cluster: three ingress patterns compared

Publishes a container in a private AKS cluster to an edge provider (such as Akamai) in three ways,
side by side, and compares them. In each, the origin gateway is public, admits only known source
addresses and requires a client certificate from a private CA; everything behind it is private
([ADR 0001](docs/adr/0001-public-origin-gateway-private-from-there-inwards.md)). No Akamai is
involved: a reverse proxy on Azure App Service stands in for the edge.

| # | Ingress pattern |
| --- | --- |
| 1 | edge -> Application Gateway for Containers (AGC) -> pod |
| 2 | edge -> Application Gateway `Standard_v2` (no WAF) -> Istio internal ingress gateway -> pod |
| 3 | edge -> Application Gateway `Standard_v2` -> API Management Standard v2 -> Istio internal ingress gateway -> pod |

| Component | What it is | Patterns |
| --- | --- | --- |
| **external-service** | .NET 10 reverse proxy on Linux App Service (`B1`), public. The edge stand-in: sets the edge headers, presents a client certificate to the origin gateway, shows what it sent beside what came back, and offers certificate test modes and a choice of pattern | all |
| **AGC** | Application Gateway for Containers with a public frontend. Terminates TLS, requires a client certificate, and connects to the pod over Istio mTLS | 1 |
| **Application Gateway** | `Standard_v2` with a public frontend, one listener per pattern. Requires a client certificate | 2, 3 |
| **API Management** | Standard v2, one unit, private endpoint in, VNet integration out. Only routes `GET`, forwards headers and authenticates to the ingress gateway | 3 |
| **Istio ingress gateway** | the AKS Istio add-on's internal ingress gateway, on a private address | 2, 3 |
| **container-service** | .NET 10 HTTP service in a private AKS cluster. Renders an HTML page describing the connection it received, and serves fixed payloads for load tests | all |

All three were deployed to Azure on 2026-12-04, verified, and load tested. Every check passed only
after a redeployment over the environment, not straight after the deployment from nothing
([done criteria](#done-criteria)). The environment has since been torn down.

Further reading:

- [Runbook](docs/runbook.md): deployment, verification, load testing, teardown and troubleshooting.
- [Glossary](GLOSSARY.md) and decisions: [ADR 0001](docs/adr/0001-public-origin-gateway-private-from-there-inwards.md),
  [ADR 0002](docs/adr/0002-load-generator-bypasses-edge-stand-in.md),
  [ADR 0003](docs/adr/0003-apim-standard-v2.md).
- Specs: [pattern 1](.scratch/aks-ingress-poc/spec.md) and the
  [comparison](.scratch/ingress-comparison/spec.md). The tickets beside them record what was observed.
- [Load results](load-results/20261204-053846-full/summary.md) of all three patterns.

## When to choose which

Read this with [the limits of the figures](#limits-of-the-figures): short test steps, one service
replica, no edge or internet latency, and [what set most maximums is not
known](#what-limited-each-maximum).

**Start with pattern 1.** On these measurements it had the highest ceiling with reused connections,
latency on a par with pattern 2, and the lowest estimated price, and AGC authenticates to the pod
with mutual TLS. Take another pattern when you need something pattern 1 does not give you.

| Concern | Pattern 1: AGC | Pattern 2: Application Gateway | Pattern 3: with API Management |
| --- | --- | --- | --- |
| Latency (p50 at 50 to 500 requests/s) | 2 to 4.4 ms reused, 8.4 to 11.9 ms new handshake | 1.9 to 4.2 ms, 8.1 to 11 ms. No meaningful difference from pattern 1 | 6.3 to 11.5 ms, 14.6 to 19.2 ms; p99 88 to 144 ms against 9 to 25 ms in the others |
| Throughput, reused connections (median maximum requests/s, 1 KB / 100 KB) | 8000 / 5000 | 4000 / 2000 | 2000 / 1000, measured with one APIM unit |
| Throughput, new handshake per request | 2000 / 2000, mostly the load generator's limit | 2000 / 2000, mostly the load generator's limit | 1500 / 1000 |
| Security from origin gateway to pod | mutual TLS on every network hop | one hop without mutual TLS: Application Gateway to ingress gateway | one hop without mutual TLS: Application Gateway to API Management |
| Estimated PoC price per month (A$, list) | about 890 | about 1,180 | about 2,250 |
| Estimated production-grade price per month (A$, list, [assumptions](#production-grade-sizing)) | about 1,510 | about 1,760 | about 3,580 |
| Operational effort | ALB Controller and its mesh extension to install and keep pinned | Istio ingress gateway settings applied with `kubectl`, routing and source rules in the cluster | all of pattern 2, plus API Management's two-step deployment, private DNS and purge on removal |

- **Pattern 1** suits a service that needs an authenticated, encrypted route into the cluster and no
  more.
- **Pattern 2** suits a case where the origin gateway has to be Application Gateway, for reasons
  this PoC did not test (an existing standard, or a feature AGC lacks). You accept that the cluster
  admits Application Gateway by source address and SNI, not by a certificate.
- **Pattern 3** suits a case where you need what API Management does (token validation, quotas, a
  published API). The PoC switched all of that off, so it shows the cost of the hop and nothing of the
  benefit: any policy comes on top of these figures.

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

### Pattern 1: Application Gateway for Containers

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

#### One request, step by step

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

### Pattern 2: Application Gateway and Istio ingress gateway

Hops 1 and 2, browser to external-service, are those of pattern 1.

```mermaid
flowchart LR
    edge["external-service<br/>(edge stand-in)"]

    subgraph vnet["VNet 10.0.0.0/16"]
        subgraph agwsubnet["Subnet app-gateway 10.0.5.0/24"]
            nsg{{"NSG: TCP 443 only from<br/>external-service outbound IPs<br/>(and platform traffic)"}}
            agw["Application Gateway<br/>Standard_v2<br/>public frontend"]
        end
        subgraph aks["Private AKS"]
            ilb["Internal load balancer<br/>10.0.6.4, subnet istio-ingress"]
            ig["Istio ingress gateway<br/>2 replicas"]
            subgraph pod["Pod, namespace container-service"]
                sidecar["Istio sidecar"]
                app["container-service<br/>:8080"]
            end
        end
    end

    edge -- "3. mTLS with private CA" --> nsg
    nsg --> agw
    agw -- "4. TLS, server certificate only,<br/>verified against private CA" --> ilb
    ilb --> ig
    ig -- "5. Istio mTLS" --> sidecar
    sidecar -- "6. plain HTTP<br/>inside the pod" --> app
```

### Pattern 3: Application Gateway, API Management and Istio ingress gateway

Hops 1 and 2 are again those of pattern 1. The Application Gateway is the one of pattern 2, with a
listener of its own.

```mermaid
flowchart LR
    edge["external-service<br/>(edge stand-in)"]

    subgraph vnet["VNet 10.0.0.0/16"]
        subgraph agwsubnet["Subnet app-gateway 10.0.5.0/24"]
            nsg{{"NSG: TCP 443 only from<br/>external-service outbound IPs<br/>(and platform traffic)"}}
            agw["Application Gateway<br/>Standard_v2<br/>public frontend"]
        end
        pe["Private endpoint<br/>subnet apim-endpoint"]
        apim["API Management Standard v2<br/>public network access disabled<br/>outbound via subnet apim-integration"]
        subgraph aks["Private AKS"]
            ilb["Internal load balancer<br/>10.0.6.4"]
            ig["Istio ingress gateway<br/>2 replicas"]
            subgraph pod["Pod, namespace container-service"]
                sidecar["Istio sidecar"]
                app["container-service<br/>:8080"]
            end
        end
    end

    edge -- "3. mTLS with private CA" --> nsg
    nsg --> agw
    agw -- "4. TLS, API Management's<br/>public certificate,<br/>no client certificate" --> pe
    pe --> apim
    apim -- "5. mTLS with private CA,<br/>API Management's client certificate" --> ilb
    ilb --> ig
    ig -- "6. Istio mTLS" --> sidecar
    sidecar -- "7. plain HTTP<br/>inside the pod" --> app
```

#### The control route of pattern 3

API Management keeps a second API beside the route: `GET /control-untrusted-ca/*`, **an extra route
that must always fail.** Its backend is the route's own, except that it accepts only a certificate
issued by the rogue CA, so the ingress gateway's certificate is refused. Its failure shows that API
Management really validates that certificate, which the route's success alone would not. It stays
deployed, so that `deploy.ps1` and `verify.ps1` can ask it each time. It is not closed to other
callers: whatever can send a `GET` to pattern 3 can call it. An answer from it with the pod's page
means validation is broken. These two APIs are the only ones the service should have, and
`verify.ps1` fails on any other.

### Transport security of every hop

| Hop | Patterns | Encryption | Server verified by the caller | Caller authenticated by the server |
| --- | --- | --- | --- | --- |
| browser -> App Service front end (edge stand-in) | all | HTTPS | public certificate | **no**: no sign-in, no client certificate |
| front end -> external-service | all | **plain HTTP** inside App Service | no | no |
| external-service -> AGC | 1 | TLS | private CA and hostname | client certificate signed by the private CA, plus NSG |
| AGC -> pod's sidecar | 1 | Istio mTLS | mesh identity | mesh identity (AGC's) |
| external-service -> Application Gateway | 2, 3 | TLS | private CA and hostname | client certificate signed by the private CA, plus NSG |
| Application Gateway -> ingress gateway | 2 | TLS | private CA and hostname | **no certificate**: source subnet `10.0.5.0/24` and SNI |
| Application Gateway -> API Management | 3 | TLS | public CA and hostname | **no**: the private endpoint admits any caller in the VNet |
| API Management -> ingress gateway | 3 | TLS | private CA and hostname | API Management's client certificate (checked by name), plus source subnet `10.0.7.0/24` and SNI |
| ingress gateway -> pod's sidecar | 2, 3 | Istio mTLS | mesh identity | mesh identity (the ingress gateway's) |
| sidecar -> container-service | all | **plain HTTP** on loopback | no | no |

- The origin gateways accept any client certificate the private CA signed; they are not configured to
  check its name, nor revocation.
- `PeerAuthentication` `STRICT` requires mutual TLS of whatever calls the pod, but no
  `AuthorizationPolicy` limits *which* mesh identity may.

### What happens to the headers

Pattern 1:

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

Patterns 2 and 3, as observed at the pod:

| | Pattern 2 | Pattern 3 |
| --- | --- | --- |
| `X-Forwarded-For`, left to right after any client-supplied entries | end user; external-service outbound address **with port**; Application Gateway instance (appended by the ingress gateway) | end user; external-service outbound address with port; Application Gateway **twice** (both appended by API Management); API Management's address in `10.0.7.0/24` (appended by the ingress gateway) |
| `Host` | `ingress-2.aks-ingress-poc.internal`; the name Application Gateway was called by is in `x-original-host` | not recorded |
| Added on the way | `x-original-host`, `x-original-url`, `x-forwarded-port`, `x-appgw-trace-id`, `x-azure-ja4-fingerprint`, `x-envoy-external-address`, `x-envoy-attempt-count` | also API Management's front-end headers, among them `Max-Forwards`, `client-ip`, `disguised-host`, `x-arr-ssl`, `x-ms-privatelink-id` |
| `X-Forwarded-Client-Cert` | `.../ns/aks-istio-ingress/sa/aks-istio-ingressgateway-internal` | API Management's client certificate, then the ingress gateway's mesh identity |
| `X-Ingress-Pattern` | set to `2` by the ingress gateway's route, replacing any caller's | set to `3` likewise |

external-service also drops connection headers (`Host`, `Connection`, `Keep-Alive`, `TE`, `Trailer`,
`Transfer-Encoding`, `Upgrade`, `Expect`, `Accept-Encoding`, the `Proxy-*` headers) and, on App
Service, the headers the platform front end adds (listed in the runbook).

In no pattern does external-service's client certificate reach the pod: it ends at the origin
gateway. The pod's TCP peer is its own sidecar (`127.0.0.6`, observed in pattern 1).

### Rejected paths

| Attempt | Pattern | Stopped by | What the caller sees |
| --- | --- | --- | --- |
| Any source other than external-service, even with a valid certificate | all | NSG on the origin gateway's subnet | TCP connect times out (pattern 1); blocked (2, 3) |
| No client certificate | 1 | AGC, during TLS | alert `certificate required` (TLS 1.2: `handshake failure`) |
| Certificate from a rogue CA | 1 | AGC, during TLS | alert `unknown ca` |
| Missing or wrong SNI | 1 | AGC | connection reset |
| No client certificate | 2, 3 | Application Gateway | HTTP 400 `No required SSL certificate was sent` (observed in pattern 2) |
| Certificate from a rogue CA | 2, 3 | Application Gateway | HTTP 400 `The SSL certificate error` (observed in pattern 2) |
| Caller outside Application Gateway's subnet, using pattern 2's name | 2 | ingress gateway's `AuthorizationPolicy` | HTTP 403 `RBAC: access denied` |
| API Management called from the internet | 3 | API Management | HTTP 403, public network access disabled |
| Ingress gateway without a client certificate | 3 | ingress gateway, TLS 1.2 | alert `handshake failure` |
| Ingress gateway with external-service's certificate | 3 | ingress gateway | alert `certificate unknown` |
| Ingress gateway with a rogue CA's certificate | 3 | ingress gateway | alert `unknown ca` |
| Ingress gateway with API Management's certificate from outside its subnet | 3 | `AuthorizationPolicy` | HTTP 403 `RBAC: access denied` |
| Any `GET` under API Management's [control route](#the-control-route-of-pattern-3), `/control-untrusted-ca/` | 3 | API Management, which does not accept the ingress gateway's certificate there | HTTP 500 (observed from a pod calling the private endpoint) |
| Plaintext call to the pod from outside the mesh | all | sidecar (STRICT mTLS) | connection reset |

Under TLS 1.3 the three certificate refusals at pattern 3's ingress gateway entry showed only as a
broken pipe; the alerts above were read over TLS 1.2.

### Test modes

Choose with the links on the page, or `?client-certificate=valid|none|rogue`.

The ingress pattern is chosen the same way, or with `?ingress-pattern=1|2|3`; without it, pattern 1.
Only patterns with a configured target can be chosen; `deploy.ps1` configures all three.

| Outcome shown | Meaning |
| --- | --- |
| `http` | the origin gateway answered, with the status shown. Expected for `valid`, and with status 400 for `none` and `rogue` in patterns 2 and 3 |
| `tls-failure` | TLS reported an error, such as an alert. Expected for `none` and `rogue` in pattern 1 |
| `connection-closed` | the connection ended with no response and no TLS error. Common on App Service for `none` and `rogue` in pattern 1, when the close overtakes the alert. Reload |
| `unreachable` | no TCP connection |
| `server-certificate-refused` | external-service did not accept the origin gateway's certificate |
| `no-response` | connected, but no complete response in time |

## Pros and cons

### Pattern 1: AGC

| Pros | Cons |
| --- | --- |
| Mutual TLS from the edge to the pod's sidecar, in two hops; the sidecar sees AGC's mesh identity | Needs the ALB Controller and its Service Mesh Extension in the cluster, both installed by Helm and pinned. A `helm upgrade` of the extension removes what AGC uses to reach the sidecar |
| Highest measured ceiling with reused connections | The pod cannot see the edge's client certificate, and no documentation was found that AGC forwards it |
| Fewest hops and lowest estimated price | AGC has no capacity setting: it cannot be sized or pinned for a comparison, and its scaling was not observed |
| Configured with Kubernetes Gateway API resources beside the service | Needs a delegated subnet of exactly /24, and an identity federated with the cluster |
| A missing or rogue certificate is refused during TLS | The refusal often reaches App Service as a closed connection rather than an alert |

Hops without mutual TLS: browser to the edge stand-in, inside App Service, and sidecar to container
(loopback). None between the origin gateway and the sidecar.

### Pattern 2: Application Gateway and Istio ingress gateway

| Pros | Cons |
| --- | --- |
| The origin gateway is defined entirely in Bicep, with health probes of the backend | **Application Gateway cannot present a client certificate to a backend** ([FAQ](https://learn.microsoft.com/en-us/azure/application-gateway/application-gateway-faq), read 2026-12-04). The ingress gateway admits it by source subnet and SNI only |
| Latency on a par with pattern 1 | Lower measured ceiling with reused connections: half of pattern 1's or less |
| The Istio ingress gateway gives a place for mesh routing and policy | The add-on's ingress gateway needs settings Bicep cannot give it: internal subnet and address, `externalTrafficPolicy: Local` (without which the source rule does not see the caller) and fixed replicas. `deploy.ps1` applies them with `kubectl`; they survived one redeployment |
| A missing or rogue certificate is answered clearly, with HTTP 400 | An extra component to run in the cluster, and more certificates: a listener certificate as PFX and one for the ingress gateway |
| | Fixed charge plus 20 reserved capacity units while it exists |

Hops without mutual TLS: those of the stand-in and loopback, and **Application Gateway to the ingress
gateway** (server TLS only).

### Pattern 3: Application Gateway, API Management and Istio ingress gateway

| Pros | Cons |
| --- | --- |
| A place for API policies between the edge and the cluster (none used or measured here) | Highest latency, and a p99 several times that of the others |
| API Management to the cluster is mutual TLS, with the server verified against the private CA and the client certificate checked by name | **Application Gateway to API Management has no mutual TLS**, and **API Management's private endpoint admits any caller in the VNet**: no NSG narrows it, and Application Gateway presents it no client certificate |
| API Management is closed to the internet | Lowest measured ceiling, with one Standard v2 unit. The run does not show that the unit set it |
| | The most expensive: one unit is the largest item on the bill |
| | Deployment is in two steps, because public access can be disabled only once the service and its private endpoint exist. In a first deployment the service is open to the internet until then, with no API on it |
| | The backend's CA settings need a preview API version (`2025-03-01-preview`) |
| | Private DNS zones, a delegated subnet and an NSG to maintain; deletion leaves a soft-deleted service holding the name for 48 hours unless purged |
| | One more service to deploy, delete and purge. How much time it adds was not measured: pattern 3 was never deployed alone (all three patterns together took 49 minutes from nothing) |

Hops without mutual TLS: those of the stand-in and loopback, and **Application Gateway to API
Management**.

### Common to all three

- **End of support of the Istio add-on revision.** The PoC pins `asm-1-30`, whose end of life the
  [support policy](https://learn.microsoft.com/en-us/azure/aks/istio-support-policy) lists as
  "~Jan 2027 (expected)" (read 2026-12-04): one to two months after these tests. Every pattern relies
  on the mesh. Moving to a later revision has not been tried.
- App Service outbound addresses are shared, so the NSG at each origin gateway only narrows exposure.
- Private CA, no rotation or revocation.

## Measured results

From [load-results/20261204-053846-full/](load-results/20261204-053846-full/summary.md)
(`summary.md`, `summary.json`, `run.json`), 2026-12-04, commit `6efeda4`: k6 2.4.0 on a
`Standard_D8s_v5` VM in the same region calling each origin gateway directly with the edge client
certificate, HTTP/1.1, `GET`, one pattern at a time.

Fixed-rate cells are **p50 / p95 / p99 latency in ms**, medians of 3 runs of 15 seconds. The median
error rate was 0% in every fixed-rate cell, and every run of every cell was sustained except where
noted. Maximum cells are the **median over the runs of the highest sustained rate, then each run's**
(requests/s). "New" means a new TCP connection and mTLS handshake for every request.

| Payload | Connections | Requests/s | Pattern 1 | Pattern 2 | Pattern 3 |
| --- | --- | --- | --- | --- | --- |
| 1 KB | reused | 50 | 3.02 / 4.09 / 10.15 | 2.8 / 3.72 / 9.72 | 7.82 / 58.55 / 116.84 |
| 1 KB | reused | 200 | 2.12 / 3.91 / 9.49 | 1.9 / 3.13 / 8.94 | 6.69 / 45.8 / 88.05 |
| 1 KB | reused | 500 | 1.98 / 3.39 / 10.27 | 2.19 / 3.26 / 10.45 | 6.32 / 48.42 / 92.46 |
| 1 KB | new | 50 | 8.89 / 13.6 / 18.14 | 8.83 / 13.93 / 18.12 | 16.6 / 76.84 / 128.8 |
| 1 KB | new | 200 | 8.38 / 13.71 / 18.84 | 8.14 / 14.62 / 17.71 | 14.6 / 65.2 / 116.86 |
| 1 KB | new | 500 | 9.06 / 17.62 / 22.93 | 8.31 / 16.12 / 21.83 | 14.93 / 62.2 / 106.48 (sustained in 2 of 3 runs) |
| 100 KB | reused | 50 | 4.44 / 6.29 / 12.82 | 4.24 / 5.47 / 11.59 | 11.47 / 79.09 / 138.76 |
| 100 KB | reused | 200 | 3.6 / 5.67 / 12.85 | 3.08 / 4.7 / 11.27 | 10.09 / 62.96 / 111.87 |
| 100 KB | reused | 500 | 3.46 / 5.62 / 13.58 | 2.86 / 4.64 / 11.33 | 10.06 / 74.74 / 127.39 |
| 100 KB | new | 50 | 11.34 / 15.66 / 20.82 | 10.94 / 15.36 / 20.07 | 19.21 / 67.91 / 144.27 |
| 100 KB | new | 200 | 11.25 / 17.26 / 23.78 | 10.35 / 16.07 / 19.9 | 18.72 / 78.82 / 140.76 |
| 100 KB | new | 500 | 11.9 / 18.95 / 24.77 | 10.41 / 18.8 / 23.96 | 18.66 / 74.62 / 127.78 |
| 1 KB | reused | maximum | 8000 (8000, 8000, 8000) | 4000 (3000, 4000, 4000) | 2000 (1500, 2000, 2000) |
| 1 KB | new | maximum | 2000 (2000, 1000, 2000) | 2000 (1000, 2000, 2000) | 1500 (1500, 1500, 1500) |
| 100 KB | reused | maximum | 5000 (5000, 5000, 5000) | 2000 (2000, 2000, 2000) | 1000 (1000, 1500, 1000) |
| 100 KB | new | maximum | 2000 (1000, 2000, 2000) | 2000 (1000, 2000, 2000) | 1000 (1500, 1000, 1000) |

A step is sustained with at most 1% errors, at least 95% of the offered rate and p99 up to 1000 ms.
The ramp offers 750, 1000, 1500, 2000, 3000, 4000, 5000, 6000, 8000 and 10000 requests/s and stops at
the first step not sustained, so a maximum is one of those rates (or 500) and the true ceiling lies
somewhere below the next. 5000 requests/s of 100 KB is about 4.1 Gbit/s of payload.

TLS handshake p50 with a new connection per request was 4.1 to 4.6 ms in pattern 1 and 3.4 to 3.9 ms
in patterns 2 and 3 (from [summary.md](load-results/20261204-053846-full/summary.md)).

### What limited each maximum

**For most maximums the limiting component is not known.** Apart from the load generator in the
new-connection series of patterns 1 and 2, every series reads "not determined" or "by elimination".
**No metrics of AGC, Application Gateway or API Management were recorded**, so none of them is shown
to have set any maximum.

The limiting component is **inferred** from CPU use during the first step that was not sustained. In
`summary.md`, "Runs agreeing" counts the runs that infer the same component, **not** runs that reached
the same maximum; the per-run maxima are in the table above.

| Series | Pattern 1 | Pattern 2 | Pattern 3 |
| --- | --- | --- | --- |
| 1 KB reused | not determined in 2 runs (no cluster sample), by elimination in 1. The failing step, 10000/s, fell short on rate alone (about 9000/s achieved, no errors, p99 under 410 ms, load generator CPU 41 to 43%) | by elimination, 3 runs | by elimination, 3 runs |
| 100 KB reused | by elimination in 2 runs, not determined in 1 | by elimination, 3 runs | by elimination, 3 runs |
| New connections, both sizes | **load generator CPU** in 2 runs; the third stopped lower, by elimination | **load generator CPU** in 2 runs; the third stopped lower, by elimination | by elimination, 3 runs |

- **The new-connection maxima of patterns 1 and 2 are mostly the load generator's**, even on 8 vCPUs
  (up to 99% CPU in the failing steps). They do not rank those two patterns, and either may sustain
  more.
- "By elimination" means that neither the load generator, a container with a CPU limit nor a node was
  seen at 85% or more, so what is left is called the origin gateway or network. It is not a
  measurement of the gateway. In pattern 3 what is left includes Application Gateway as well as API
  Management and the network between them and the cluster.
- Some failed requests in pattern 3's saturated steps were 10-second client timeouts.
- Replicas were fixed: container-service 1, ingress gateway 2. **All three of those pods ran on one
  node**; the other node stayed at about 3% CPU. In the samples no container that has a CPU limit
  reached it (highest: container-service's sidecar, 1418m of 2000m, in pattern 1) and no node passed
  70%. Samples lag, and some failing steps have none, so short peaks may be missed.
- **It is not shown that container-service was not the bottleneck.** It ran as one replica whose own
  container has no CPU limit, so the summary cannot name it however busy it was, and it shared its
  node with both ingress gateway pods in patterns 2 and 3.

### Limits of the figures

- **No edge or internet latency.** The load generator is in the same Azure region and bypasses the
  edge stand-in ([ADR 0002](docs/adr/0002-load-generator-bypasses-edge-stand-in.md)). The edge
  stand-in's own performance was not measured.
- `GET` only, responses of 1 KB and 100 KB, HTTP/1.1.
- **The load profile was shortened** to 15-second steps, a 30-second warm-up and 3 runs. So:
  - p99 rests on few samples (750 requests in a run at 50 requests/s);
  - the limiting component rests on few CPU samples, sometimes none;
  - a maximum is a rate held for 15 seconds, not a capacity that can be relied on for hours;
  - **autoscaling is hardly exercised.** Application Gateway's scale-out takes 3 to 5 minutes
    ([documentation](https://learn.microsoft.com/en-us/azure/application-gateway/application-gateway-autoscaling-zone-redundant)),
    far longer than a step. The figures say nothing about what Application Gateway (2 to 10 instances)
    or AGC would sustain after scaling, and no instance or capacity unit counts were recorded.
- **Pattern 3's ceiling was measured with one Standard v2 unit** of API Management
  ([ADR 0003](docs/adr/0003-apim-standard-v2.md)), and says nothing about more units. **It is not shown
  that the unit set it**: the results say only "origin gateway or network, by elimination", a path
  that includes Application Gateway.
- **Most limiting components are "not determined" or "by elimination"**, and no gateway or API
  Management metrics were recorded. container-service is not ruled out.
- **API Management policy overhead is unmeasured**: it only routed and authenticated to the backend.
- **PoC sizing**: one container-service replica, two ingress gateway replicas, a free-tier cluster of
  two nodes. Nothing was tuned for maximum performance, and cluster workloads did not autoscale.
- Where the load generator set the limit, the figure is a lower bound for the pattern.
- One session on one day. The full profile ran once per pattern, so day-to-day variation is unknown.
- The load generator received about 256 GB of responses in the run. **Whether Azure bills that as
  internet egress or bandwidth is unverified**; it is not in the estimates below.

## Estimated cost

**Estimates, not quotes.** List (pay-as-you-go) prices in AUD for Australia East, read on
**2026-12-04** from the
[Azure Retail Prices API](https://prices.azure.com/api/retail/prices)
([documentation](https://learn.microsoft.com/en-us/rest/api/cost-management/retail-prices/azure-retail-prices)),
times 730 hours a month. No tax, discount, reservation or free credit is applied, and the figures
have not been compared with a bill.

### Unit prices used

| Item | A$ | Per |
| --- | --- | --- |
| Linux VM `Standard_D4s_v5` (node) | 0.361636 | hour |
| Managed disk P10 LRS | 29.699390 | month |
| AKS Standard tier (uptime SLA); the free tier costs nothing | 0.150682 | hour |
| NAT gateway | 0.067807 | hour |
| Standard static public IPv4 address | 0.007534 | hour |
| Container registry Basic / Premium | 0.251036 / 2.511263 | day |
| AGC resource / frontend / association | 0.037670 / 0.022602 / 0.262186 | hour |
| AGC capacity unit | 0.017479 | hour |
| Application Gateway `Standard_v2` fixed / capacity unit | 0.436977 / 0.012055 | hour |
| Application Gateway `WAF_v2` fixed / capacity unit | 0.786559 / 0.021698 | hour |
| Standard load balancer, first 5 rules | 0.037670 | hour |
| API Management Standard v2 first unit / further unit | 1.444888 / 1.032065 | hour |
| API Management Standard v2 calls above the first 50 million a month | 0.037670 | 10,000 calls |
| API Management Premium v2 unit | 5.779583 | hour |
| Private endpoint | 0.015068 | hour |
| Private DNS zone | 0.753409 | month |

### What the Application Gateway minimum costs

The spec asked for autoscaling "from 2 capacity units". What was deployed starts from ten times that:
the setting used, `minCapacity: 2`, counts **instances**, and each reserves 10 capacity units that are
billed whether used or not
([how it is billed](https://learn.microsoft.com/en-us/azure/application-gateway/understanding-pricing),
read 2026-12-04). So about **20 capacity units** are billed every hour: A$0.241 on top of the fixed
A$0.437, which is about A$176 of the A$495 a month. Usage above 20 units is billed in addition.

### PoC sizing, as deployed

Each pattern is priced as if deployed alone on the shared platform. The edge stand-in (App Service
`B1`, about A$21) is left out because a real edge replaces it, and so is the load generator.

| A$ per month | Pattern 1 | Pattern 2 | Pattern 3 |
| --- | --- | --- | --- |
| Shared: 2 nodes (528), 2 P10 disks (59), NAT gateway and its address (55), registry Basic (8), AKS free tier | 650 | 650 | 650 |
| AGC: resource, frontend, association | 235 | - | - |
| Application Gateway: fixed (319) and 20 capacity units (176) | - | 495 | 495 |
| Application Gateway's public address, ingress gateway's internal load balancer | - | 33 | 33 |
| API Management: 1 unit (1,055), private endpoint (11), 2 private DNS zones (2) | - | - | 1,067 |
| **Total, about** | **890** | **1,180** | **2,250** |

All three together, as the PoC deploys them, sharing one Application Gateway: about A$2,480 a month
without the edge stand-in (about A$3.4 an hour). Not included: AGC capacity units (what AGC bills when
idle is unverified), data processing, traffic, operations on Key Vault, and logs. That the node OS
disks are P10 is an assumption.

### Production-grade sizing

**An assumed sizing for comparison. It was not designed, deployed or tested.** AKS Standard tier,
3 nodes, registry Premium, private endpoints and DNS zones for the registry and Key Vault; AGC with
an average of 10 capacity units (a placeholder, not measured); Application Gateway with a minimum of
3 instances (30 capacity units); API Management Standard v2 with 2 units.

| A$ per month | Pattern 1 | Pattern 2 | Pattern 3 |
| --- | --- | --- | --- |
| Shared: AKS tier (110), 3 nodes (792), 3 P10 disks (89), NAT gateway and address (55), registry Premium (76), 2 private endpoints and zones (24) | 1,146 | 1,146 | 1,146 |
| AGC: resource, frontend, association (235), 10 capacity units (128) | 363 | - | - |
| Application Gateway: 3 instances (583), address and internal load balancer (33) | - | 616 | 616 |
| API Management: 2 units (1,808), private endpoint and zones (13) | - | - | 1,821 |
| **Total, about** | **1,510** | **1,760** | **3,580** |

What would move these figures:

- **WAF** is out of scope. On Application Gateway, `WAF_v2` in place of `Standard_v2` at 3 instances
  adds about A$466 a month. AGC with WAF has meters of its own, not estimated here.
- **Premium v2** instead of two Standard v2 units: one unit is about A$4,220 a month, which puts
  pattern 3 near A$5,990. What availability either arrangement gives was not verified.
- **API Management calls**: 500 requests/s sustained all month is about 1.3 billion calls, about
  A$4,760 on top.
- **Traffic**: data processed by the NAT gateway, load balancer and private endpoint, traffic between
  zones, internet egress (list A$0.180818 per GB after the first 100 GB a month) and capacity units
  beyond those listed are all excluded, as are monitoring, DDoS protection and support.

## Azure architecture

Deployed into one resource group (default `rg-aks-ingress-poc`, region `australiaeast`). AKS adds
`<name>-nodes`.

| Resource | Notes |
| --- | --- |
| VNet | `10.0.0.0/16` with subnets `aks-nodes` (`10.0.0.0/22`), `agc` (`10.0.4.0/24`, delegated, must be exactly /24), `app-gateway` (`10.0.5.0/24`), `istio-ingress` (`10.0.6.0/27`), `apim-integration` (`10.0.7.0/24`, delegated) and `apim-endpoint` (`10.0.8.0/27`) |
| NAT gateway and public IP | cluster egress. No outbound deny rules |
| AKS | free tier, private API server, 2 x `Standard_D4s_v5`, Azure CNI Overlay, Istio add-on `asm-1-30` in sidecar mode with its internal ingress gateway, OIDC issuer and workload identity |
| Container registry | Basic, public with authentication. The kubelet identity has AcrPull |
| AGC | resource, public frontend, subnet association ("bring your own") |
| ALB Controller identity | federated with the controller's service account, which configures AGC |
| Application Gateway | `Standard_v2`, autoscaling 2 to 10 instances (so at least about 20 capacity units), public IP, listeners `pattern-2` and `pattern-3`, client certificate required |
| API Management | `StandardV2`, 1 unit, private endpoint, public network access disabled, outbound VNet integration. Two APIs: the route, and the [control route](#the-control-route-of-pattern-3) that must always fail |
| Private DNS zones | `privatelink.azure-api.net` and the made-up name of pattern 3's ingress gateway entry |
| NSGs | on `agc` and `app-gateway`: TCP 443 only from all of external-service's possible outbound addresses, plus platform traffic. On `apim-integration`: the outbound rule API Management requires |
| App Service | Linux `B1`, HTTPS only, system-assigned identity, no VNet integration |
| Key Vault | public endpoint, RBAC. Holds external-service's three PEM secrets |

In the cluster:

| Item | Notes |
| --- | --- |
| ALB Controller and Service Mesh Extension | Helm charts, both pinned at `1.13.1` in `scripts/common.ps1`. Never `helm upgrade` the extension (see the runbook) |
| `Gateway`, `HTTPRoute`, `FrontendTLSPolicy` | pattern 1: HTTPS listener, route to container-service, client certificate verification |
| Istio `Gateway`, two `VirtualService`s, `AuthorizationPolicy` | patterns 2 and 3: one TLS entry each on the ingress gateway, told apart by SNI; pattern 3's requires API Management's client certificate |
| Istio internal ingress gateway | internal load balancer pinned to `10.0.6.4`, `externalTrafficPolicy: Local`, 2 replicas |
| `PeerAuthentication` | `STRICT` in namespace `container-service` |
| `Deployment`, `Service`, `ServiceAccount` | one replica, `ClusterIP`, non-root |
| TLS Secrets | for AGC and the ingress gateway, created by `deploy.ps1` |

Nothing in the cluster has a public IP of its own. A load generator VM, in a VNet of its own, exists
only while load testing.

## Certificates

`scripts/new-certificates.ps1`, run by `deploy.ps1`, writes into `certs/` (ignored by git):

| File | Content | Goes to |
| --- | --- | --- |
| `ca.crt` | private CA certificate | cluster Secrets, Key Vault, Application Gateway, API Management (thumbprint) |
| `server.crt`, `server.key` | AGC's server certificate for `container-service.aks-ingress-poc.internal` | cluster Secret |
| `client.pem` | external-service's client certificate and key | Key Vault, load generator |
| `rogue-ca.crt` | a CA nothing trusts | API Management as a thumbprint, for the control; load generator |
| `rogue-client.pem` | client certificate and key from the rogue CA | Key Vault |
| `pattern-2-*`, `pattern-3-*` | listener certificates for Application Gateway (PFX) and server certificates for the ingress gateway | Application Gateway, cluster Secrets |
| `apim-client.pfx`, `apim-client.pem` | API Management's client certificate and key | API Management; the probe pod of `verify.ps1` |

CA private keys are discarded. Certificates are valid for a year, and an existing complete set is
reused. `teardown.ps1` deletes them. The runbook lists every file.

## Getting started

### Prerequisites

| Tool | Needed for |
| --- | --- |
| Windows PowerShell 5.1 | all scripts |
| .NET 10 SDK with NuGet access | tests, deploy, verify |
| git | source |
| Azure CLI, with Bicep (`az bicep install`) | deploy, verify, load test, teardown |
| Windows OpenSSH client | load test |
| Helm 3 | `lint.ps1` only |

Docker, kubectl and `openssl` are not needed. In Azure you need Owner (or Contributor plus Role Based
Access Control Administrator), the right to purge a deleted Key Vault and API Management service, and
8 vCPUs of DSv5 quota, plus 4 or 8 for the load generator.

### Run locally, without Azure

```powershell
dotnet test aks-ingress.slnx                 # both services with a fake origin gateway between them
.\scripts\lint.ps1 -HelmPath <helm.exe>      # Bicep build, chart lint
```

The tests say nothing about how real AGC, Application Gateway, API Management or Istio behave.

### Deploy, verify, load test, tear down

```powershell
az login
az account set --subscription <id>
.\scripts\deploy.ps1                         # billable; shows the subscription and asks for confirmation
.\scripts\verify.ps1                         # PASS or FAIL per check
.\scripts\load-test.ps1 -Pattern 1,2,3       # billable; smoke test of each pattern
.\scripts\teardown.ps1                       # removes everything the scripts created
```

- `deploy.ps1` deploys all three patterns (49 minutes from nothing on 2026-12-04), prints the
  external-service URL, and is safe to run again. Teardown took 37 minutes, and once 65.
- **The resources are billed for as long as they exist.** Tear down when you are done.
- Operator commands reach the private cluster through `az aks command invoke`, and images are built
  with `az acr build`.
- `deploy.ps1` registers any missing resource providers in the subscription. Teardown leaves them
  registered.

| Parameter | Scripts | Purpose |
| --- | --- | --- |
| `-ResourceGroup` | deploy, verify, load test, teardown | default `rg-aks-ingress-poc` |
| `-Location` | deploy, load test | default `australiaeast` |
| `-IstioRevision` | deploy | default `asm-1-30` |
| `-OperatorIpAddress` | deploy | limits browsing to external-service to this address |
| `-OperatorIpAddress` | verify, load test | your public address. Without it, the script asks the third-party service `api.ipify.org` |
| `-ConfirmSubscriptionId` | deploy, load test, teardown | skips the prompt. Must match the current subscription |

### Done criteria

Pattern 1 ([its spec](.scratch/aks-ingress-poc/spec.md)):

| Criterion | Proved by |
| --- | --- |
| 1. A request through external-service shows the full client chain | `verify.ps1` |
| 2. Missing and rogue certificates are rejected, the valid one succeeds | `verify.ps1` |
| 3. A direct request to AGC from the operator's machine is blocked | `verify.ps1` |
| 4. A plaintext call to the pod from outside the mesh is refused | `verify.ps1` |
| 5. The environment deploys and tears down by script | running teardown, deploy and verify in turn. `verify.ps1` prints `NOT CHECKED` |

On 2026-12-03 a teardown, a deployment from nothing and a verify run (14 of 14 checks) succeeded.
Scripts and templates changed afterwards in response to code review. With those changes, a redeploy
over the running environment passed verify (14 of 14) and a later teardown completed in one run.

The comparison ([its spec](.scratch/ingress-comparison/spec.md)) extends the same checks to patterns 2
and 3 and adds that API Management and the ingress gateway are unreachable from the internet. On
2026-12-04 all three patterns were deployed from an empty resource group (commit `a1102b8`) without a
fix during the run; the first verify run passed 33 of 35, because two expectations in the checks were
wrong. After a redeploy over that environment at commit `6efeda4`, which changed hop labels and two
checks but no infrastructure, verify passed 35 of 35. **No single deployment from nothing has been
followed directly by a fully passing verify.** Teardown then left neither resource group, and no
deleted Key Vault, deleted API Management service, public IP or application gateway was listed.

## Application settings

external-service (set by Bicep on App Service):

| Setting | Meaning |
| --- | --- |
| `Agc__Address` | `https://` URL to connect to: the AGC-generated FQDN |
| `Agc__Hostname` | name sent as SNI and `Host`, and expected in AGC's certificate |
| `Agc__ClientCertificatePem` | client certificate and key (Key Vault reference) |
| `Agc__RogueClientCertificatePem` | rogue certificate and key (Key Vault reference) |
| `Agc__CaCertificatePem` | the only CA trusted for an origin gateway's certificate (Key Vault reference) |
| `Agc__TimeoutSeconds` | optional, default 20 |
| `Pattern2__Address`, `Pattern2__Hostname` | optional, both or neither: the target of ingress pattern 2. It uses the `Agc__` certificates and timeout |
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
| `infra/` | Bicep: `main.bicep` and modules, API Management's routes, the load generator |
| `charts/container-service/` | Helm chart for everything the PoC puts in the cluster, apart from the ALB charts and the TLS Secrets |
| `scripts/` | `deploy`, `verify`, `load-test`, `summarise-load`, `teardown`, `new-certificates`, `lint` and shared files |
| `load/` | the k6 script and the plan runner of the load generator |
| `load-results/` | raw results, summaries and capacity settings of load runs |
| `docs/` | runbook, decisions |
| `.scratch/` | specs and tickets |

## Limitations

This is a proof of concept, not a production design.

- App Service outbound addresses are shared with other Azure tenants, so the NSGs only narrow
  exposure. **mTLS is the authentication.**
- external-service is open unless deployed with `-OperatorIpAddress`, so anyone who finds it can send
  requests through it. It proxies `GET` only, and only to its configured targets.
- The NSG allowlists are read from the app only at deployment: redeploy if the addresses change.
- The pod cannot see the edge's client certificate in any pattern.
- One service replica, free-tier cluster, `B1` plan: no autoscaling of cluster workloads and no high
  availability.
- Private CA and made-up hostnames, with no rotation or revocation.
- Public Key Vault and registry endpoints. The only private endpoint is API Management's. No firewall,
  WAF, DDoS protection, monitoring, CI/CD, custom domain or user authentication.
