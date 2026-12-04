# 03: Pattern 2 works in Azure (Application Gateway to AKS)

**What to build:** The deploy script publishes container-service a second way, beside pattern 1: Application Gateway `Standard_v2` (no WAF), then the Istio internal ingress gateway, then the pod. I choose pattern 2 in the browser, the verify script proves it, and teardown removes it. See the spec beside this ticket and ADR 0001.

**Blocked by:** 01 (Choose an ingress pattern on the local path)

**Status:** resolved

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [x] Current documentation checked on whether Application Gateway can present a client certificate to a backend; used if supported, otherwise recorded here as a gap. Go back to the user before any other change of design
- [x] Application Gateway has a public frontend, requires a client certificate from the private CA, and autoscales from 2 capacity units
- [x] Its NSG admits HTTPS only from the edge stand-in, plus the platform traffic Application Gateway requires
- [x] The connection into the cluster is TLS with the server certificate verified against the private CA; ingress gateway to pod is mesh mTLS under `STRICT`
- [x] The ingress gateway has only a private address and accepts this pattern only from Application Gateway's subnet
- [x] The certificate script produces the new certificates, including when an older set already exists
- [x] The real forwarding chain is observed and recorded here, and hop labels and the local imitation match it
- [x] The verify script passes for patterns 1 and 2: full client chain, rejected certificates, unlisted source blocked, ingress gateway unreachable from the internet, no public IP in the cluster
- [x] The deploy script names the new billable resources before confirmation, and teardown removes them

## Comments

### Gap: no client certificate from Application Gateway into the cluster

Not supported by the product. Application Gateway FAQ (page dated 2026-12-02, read 2026-12-04):
"Is mutual authentication available between Application Gateway and its backend pools? No, mutual
authentication is currently only between the frontend client and the application gateway. Back-end
mutual authentication is currently not supported."
<https://learn.microsoft.com/en-us/azure/application-gateway/application-gateway-faq>

So the ingress gateway's entry for pattern 2 is server TLS only (`SIMPLE`). It admits by source
address (Application Gateway's subnet, `10.0.5.0/24`) together with the SNI name. The hop is
encrypted and Application Gateway verifies the ingress gateway's certificate against the private CA,
but the ingress gateway does not authenticate its caller cryptographically. The pod's note says so.

### Built, not yet run in Azure

Nothing was created, changed or deleted in Azure. Offline only: local path tests, `az bicep build`,
`helm lint --strict` and render (portable Helm 3.22.1), Windows PowerShell 5.1 parsing,
`verify-pattern-2.ps1` run against mocked answers, and its jq filters against a fake `kubectl`. The
unticked boxes all need Azure. `deploy.ps1` was not run, not even as far as its confirmation.

- One Application Gateway (`agw-aks-ingress-poc`), with a listener, certificate, backend, settings,
  probe and rule named `pattern-2`. Pattern 3 adds its own beside them: same capacity settings, and
  patterns are loaded one at a time. Ticket 04 also needs a second `AuthorizationPolicy` rule, a
  `MUTUAL` server on the Istio `Gateway`, its own subnets and its certificates.
- `autoscaleConfiguration.minCapacity: 2` (maximum 10). The API's number counts instances, each of at
  least 10 capacity units; the spec's "2 capacity units" is read as this setting. Say so if something
  else was meant.
- Subnets: Application Gateway `10.0.5.0/24`, ingress load balancer `10.0.6.0/27`, pinned address
  `10.0.6.4`.
- Ingress gateway replicas fixed at 2. container-service's replica count was not touched.
- Strict mode answers a missing or rogue certificate with HTTP 400, so verify expects 400 and a page
  that is not container-service's, where pattern 1 expects a TLS alert.
- `X-Forwarded-For` is not rewritten, so Application Gateway's port stays in the third hop.

**Merged with ticket 02:** pattern 2 is entry 2 of `scripts/load-patterns.ps1`
(`https://<appGatewayPublicIp>`, SNI and Host `pattern-2.aks-ingress-poc.internal`). The load
generator is admitted as for pattern 1: `load-test.ps1` adds `allow-https-from-load-generator`
(priority 101) to the Application Gateway subnet's NSG while the pattern is loaded. Its address is
deliberately not in `allowedSourceAddresses` of the `appGatewayNsg` module, so a redeployment
replaces the rules and keeps no allowance. The NSG check in `scripts/verify-pattern-2.ps1` accepts
that rule only with the address of the load generator's public IP. The smoke control step concerns
the server certificate only, so Application Gateway's HTTP 400 for bad client certificates does not
affect it. Not run in Azure: `.\scripts\load-test.ps1 -Pattern 2`.

### To run in Azure (after the user's go-ahead)

Rough idle estimate for patterns 1 and 2, from list prices on 2026-12-04: about A$2 per hour, without
the load generator.

```powershell
dotnet test aks-ingress.slnx
.\scripts\lint.ps1 -HelmPath <helm.exe>
az account show --query "{name:name, id:id}"
az vm list-usage -l australiaeast -o table          # 8 DSv5 vCPUs needed
# Remaining credit (at least about US$30): portal only; az could not read it.

.\scripts\deploy.ps1 -ConfirmSubscriptionId <subscription id>     # billable from here
.\scripts\verify.ps1                                              # expect 24 passes; keep the whole output

az network application-gateway show-backend-health -g rg-aks-ingress-poc -n agw-aks-ingress-poc
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl get service,hpa,pods -n aks-istio-ingress -o wide"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl get gateways.networking.istio.io,virtualservices.networking.istio.io,authorizationpolicies.security.istio.io -A"
az deployment group show -g rg-aks-ingress-poc -n aks-ingress-poc --query properties.outputs.externalServiceUrl.value -o tsv
# In a browser: <url>/?ingress-pattern=2 and <url>/?ingress-pattern=2&client-certificate=none (then rogue)

.\scripts\deploy.ps1 -ConfirmSubscriptionId <subscription id>     # again, over the working environment
.\scripts\verify.ps1                                              # the kubectl pins must have survived

.\scripts\teardown.ps1 -ConfirmSubscriptionId <subscription id>
az group exists -n rg-aks-ingress-poc
az group exists -n rg-aks-ingress-poc-nodes
az network application-gateway list -o table
az network public-ip list -o table
```

To observe and record here:

- The printout of `Pattern 2: a request through external-service succeeds and shows the full client
  chain`: every hop and header the pod received. Assumed, rightmost first: an Application Gateway
  instance address (appended by the ingress gateway), external-service's outbound address with a port
  (appended by Application Gateway), the end user. Then match `ForwardingChain.cs`,
  `FakeOriginGateway.cs` (including headers such as `Host` and `X-Original-Host`, which it does not
  imitate) and `Labels.cs`, and remove "have yet to be observed" from their comments.
- The body of the HTTP 400 for each rejected mode, and the whole `X-Forwarded-Client-Cert`.
- That `deploy.ps1` names the new resources before `yes`, and that teardown leaves none of them.

### Assumptions most at risk

1. The add-on keeps what `deploy.ps1` sets with `kubectl`: the internal-subnet and address
   annotations, `externalTrafficPolicy: Local` and the HPA at 2 to 2, also across reconciliation and a
   Bicep redeployment. Moving the existing load balancer to the `istio-ingress` subnet has not been
   tried. Application Gateway's backend is fixed to `10.0.6.4`.
2. The load balancer reports the gateway pods healthy under `Local`, and the gateway sees an
   Application Gateway instance address as the source. If not, the `AuthorizationPolicy`
   (`ipBlocks` with `connection.sni`) refuses everything with 403 and the backend shows unhealthy.
3. The forwarding chain has four entries as above.
4. Application Gateway accepts the CA as base64 of the PEM file (both trusted client and trusted root
   certificate), the PFX that Windows PowerShell 5.1 exports, the NSG rules, and API `2025-03-01`.
5. Strict mode answers 400 both for no certificate and for the rogue one.
6. A pod calling the load balancer address reaches the ingress gateway from a source outside
   `10.0.5.0/24` and gets `403 RBAC: access denied`.
7. Helm can create the `AuthorizationPolicy` in the add-on's namespace `aks-istio-ingress`, and the
   gateway picks up the Secret `ingress-pattern-2-tls` there.
8. The property names `verify-pattern-2.ps1` reads from `az` (ARM gateway, backend health, node load
   balancers) are as mocked.

### 2026-12-04: run in Azure

Deployed from nothing, verified (24 passed), redeployed over the running environment, verified again
(24 passed) and torn down; afterwards no resource group, Application Gateway, public IP or
soft-deleted Key Vault was listed. `deploy.ps1` printed the new resources in its confirmation text
(confirmed with `-ConfirmSubscriptionId`).

Observed forwarding chain at the pod, left to right, with a client-supplied entry first:
`192.0.2.1, <end user>, <external-service outbound address>:<port>,10.0.5.5`
(Application Gateway instance, appended by the ingress gateway). It matches the assumed labels.

Headers also added on the way: `x-original-host` (the name Application Gateway was called by),
`x-original-url`, `x-forwarded-port`, `x-appgw-trace-id`, `x-azure-ja4-fingerprint`,
`x-envoy-external-address`, `x-envoy-attempt-count`; `Host` at the pod is
`ingress-2.aks-ingress-poc.internal`. `X-Forwarded-Client-Cert` names
`.../ns/aks-istio-ingress/sa/aks-istio-ingressgateway-internal`.

A missing certificate got HTTP 400 `No required SSL certificate was sent`, a rogue one HTTP 400
`The SSL certificate error`. None of the assumptions listed above as at risk failed.

Teardown took about 65 minutes: an Azure-initiated VM Agent rolling upgrade of the node scale set
blocked three attempts to delete the cluster before the script's retries got through.
