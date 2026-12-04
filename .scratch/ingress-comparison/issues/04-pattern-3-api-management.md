# 04: Pattern 3 works in Azure (Application Gateway to APIM to AKS)

**What to build:** A third route, beside the other two: Application Gateway, then API Management Standard v2, then the Istio internal ingress gateway, then the pod. I choose pattern 3 in the browser, the verify script proves it, and teardown removes it. See the spec beside this ticket and ADRs 0001 and 0003.

**Blocked by:** 03 (Pattern 2 works in Azure)

**Status:** resolved

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [x] Early check that a Standard v2 backend can both validate against the private CA and present a client certificate. If not, go back to the user; never switch certificate validation off
- [x] API Management is Standard v2 at one unit, with an inbound private endpoint, public network access disabled and outbound VNet integration
- [x] The origin gateway requires the edge client certificate, admits only listed sources, and reaches API Management privately
- [x] The ingress gateway requires API Management's client certificate for this pattern and admits no other caller to it
- [x] API Management only routes, forwards headers and authenticates to the backend: no subscription key, token validation, rate limiting or caching
- [x] The real forwarding chain is observed and recorded here, and hop labels and the local imitation match it
- [x] The verify script passes for all three patterns, including that API Management is unreachable from the internet and that the ingress gateway refuses this pattern without API Management's certificate
- [x] Teardown removes everything, including soft-deleted API Management that would block redeployment

## Comments

### Built, not yet run in Azure

Nothing was created, changed or deleted in Azure. Offline only: local path tests, `az bicep build`,
`helm lint --strict` and render, Windows PowerShell 5.1 parsing, `deploy.ps1` (twice) and
`teardown.ps1` run against a fake `az`, `verify-pattern-2.ps1` and `verify-pattern-3.ps1` against
canned answers, and the new in-cluster probe scripts against a fake `kubectl`. No box is ticked: each
needs Azure.

- The same Application Gateway as pattern 2: listener `pattern-3.aks-ingress-poc.internal`, backend
  `<apim>.azure-api.net` (public certificate, resolved to the private endpoint by
  `privatelink.azure-api.net`).
- API Management `apim-aks-ingress-poc-<suffix>`: `StandardV2`, 1 unit, `virtualNetworkType: External`
  through subnet `apim-integration` (`10.0.7.0/24`, delegated to `Microsoft.Web/serverFarms`, with an
  NSG), private endpoint in `apim-endpoint` (`10.0.8.0/27`). It calls
  `ingress-3.aks-ingress-poc.internal`, a private DNS zone pointing at `10.0.6.4`.
- `deploy.ps1` order: Bicep (public access still enabled, no API on the service), PATCH to disable
  public network access, then `infra/api-management-api.bicep` (client certificate, backends, routes).
  A later run passes `Disabled` to Bicep, so it never reopens.
- The ingress gateway's entry for pattern 3 is `MUTUAL` with `subjectAltNames`
  `apim-client.aks-ingress-poc.internal`; the `AuthorizationPolicy` admits it from `10.0.7.0/24` with
  that SNI. The CA issues both external-service's and API Management's client certificates; the name
  tells them apart.
- Pattern 3 is entry 3 of `scripts/load-patterns.ps1`.
- `verify-pattern-3.ps1` copies `client.pem`, `rogue-client.pem` and `apim-client.pem` into a
  short-lived probe pod. API Management's key otherwise never goes to the cluster.

### The early check (first box)

It is part of `deploy.ps1`, right after the ingress gateway gets its address, rather than a separate
proof: it needs the real service, subnets and gateway, so a separate one would cost nearly the same.
From a probe pod it calls the private endpoint:

1. `/control-untrusted-ca/`, whose backend differs only in naming the rogue CA as issuer. It must
   answer 5xx: validation is applied, not merely stored.
2. `/`. It must return the pod's page: API Management accepted the private CA's certificate and
   presented its client certificate, which the ingress gateway requires.

The script stops if either fails, leaving the environment up and billed. Then look, and decide within
minutes whether to tear down; do not switch validation off, go back to the user.

```powershell
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl logs -n aks-istio-ingress deployment/aks-istio-ingressgateway-internal-asm-1-30 --tail=50"
az aks command invoke -g rg-aks-ingress-poc -n aks-aks-ingress-poc --command "kubectl exec -n aks-istio-ingress deployment/aks-istio-ingressgateway-internal-asm-1-30 -- pilot-agent request GET stats | grep -i ssl"
az rest --method get --url "https://management.azure.com/subscriptions/<id>/resourceGroups/rg-aks-ingress-poc/providers/Microsoft.ApiManagement/service/<apim>/backends/ingress?api-version=2025-03-01-preview"
```

### To run in Azure (after the user's go-ahead)

Estimates, none measured: deploy 25 to 40 minutes, verify 10 to 15, smoke load a few minutes,
teardown 30 minutes (65 once, when Azure was upgrading the nodes). Idle, all three patterns, list
prices of 2026-12-04: about A$3.5 per hour, A$3.8 with the load generator; API Management is A$1.44
of it. A session with deploy, verify, smoke and teardown is about 2 to 2.5 hours, roughly A$8;
the second deploy and verify add about 40 minutes, roughly A$2.5. A full load run of pattern 3 adds
about 37 minutes plus traffic charges.

```powershell
dotnet test aks-ingress.slnx
.\scripts\lint.ps1 -HelmPath <helm.exe>
az account show --query "{name:name, id:id}"
az vm list-usage -l australiaeast -o table          # 8 DSv5 vCPUs, 4 more for the load generator
az apim deletedservice list -o table                # nothing of this PoC
# Remaining credit (at least about US$30): portal only; az could not read it.

.\scripts\deploy.ps1 -ConfirmSubscriptionId <subscription id>     # billable from here
.\scripts\verify.ps1                                              # expect 35 passes; keep the whole output
.\scripts\load-test.ps1 -Pattern 3 -ConfirmSubscriptionId <subscription id>      # smoke
az deployment group show -g rg-aks-ingress-poc -n aks-ingress-poc --query properties.outputs.externalServiceUrl.value -o tsv
# In a browser: <url>/?ingress-pattern=3 and <url>/?ingress-pattern=3&client-certificate=none (then rogue)

.\scripts\deploy.ps1 -ConfirmSubscriptionId <subscription id>     # again: public access must stay Disabled
.\scripts\verify.ps1

.\scripts\teardown.ps1 -ConfirmSubscriptionId <subscription id>   # deletes API Management first
az group exists -n rg-aks-ingress-poc
az group exists -n rg-aks-ingress-poc-nodes
az apim deletedservice list -o table
```

To observe and record here:

- The printout of `Pattern 3: a request through external-service succeeds and shows the full client
  chain`. Assumed, rightmost first: an address in `10.0.7.0/24` (appended by the ingress gateway), an
  address in `10.0.5.0/24` (appended by API Management), external-service's outbound address with a
  port, the end user. Then match `ForwardingChain.cs`, `FakeOriginGateway.cs` and `Labels.cs`; the
  fake gives pattern 3 the headers observed for pattern 2 and none of API Management's own.
- The TLS alerts for no certificate, external-service's and the rogue one; the body of API
  Management's 403 from the internet; the control's status and body.
- Durations of deploy and teardown, and whether the purge was needed.

### Assumptions most at risk

1. Standard v2 validates against a CA named only by thumbprint in the backend's `serverX509Names`
   (API `2025-03-01-preview`) while presenting a client certificate. No documentation confirms the
   combination.
2. API Management finds that issuer in the chain the ingress gateway serves (leaf followed by the CA).
3. The control backend is judged on its own, not over a connection of the other backend. If not, the
   check fails rather than passes.
4. Istio's `MUTUAL` with `subjectAltNames` accepts API Management's certificate and refuses
   external-service's.
5. The ingress gateway sees a source in `10.0.7.0/24`. If not, everything is refused with 403.
6. API Management appends one `X-Forwarded-For` entry, Application Gateway's address, when reached by
   private endpoint, and passes `Host`-related and other headers through as assumed.
7. Application Gateway resolves `<apim>.azure-api.net` to the private endpoint, and `GET /` is a
   usable probe.
8. API Management accepts the PFX that Windows PowerShell 5.1 exports.
9. The `az rest` PATCH disables public access once the private endpoint exists; a disabled service
   answers the internet with 403.
10. `az apim deletedservice list` reports `serviceId` and `location` as mocked, the purge works, and
    the delegated subnet is released so that the resource group deletes.
11. A new service has no default policy or API that `verify-pattern-3.ps1` objects to.

### Gaps

- API Management's private endpoint admits any caller inside the VNet; Application Gateway can present
  it no client certificate, and no NSG narrows the endpoint.
- During the first deployment the service is open to the internet until the PATCH, with no API on it.
- The control API stays deployed: it routes to a backend that must always fail.

### Run in Azure, 2026-12-04

The notes above were written before the run. What happened:

- Deploy of all three patterns from an empty resource group (commit a1102b8): 3:21 to 4:10 PM,
  49 minutes, with no fix during the run. The early check passed: API Management returned the pod's
  page, and HTTP 500 through the backend that accepts only the rogue CA.
- First verify: 33 of 35. Two expectations were wrong:
  - The chain had one entry more than assumed. API Management appends the address it was called from
    (Application Gateway, `10.0.5.4`) twice.
  - Under TLS 1.3 the three refused certificates showed only as `curl: (55) Send failure: Broken
    pipe`. The check now connects with TLS 1.2, where the alert is reported.
- After redeploying over the running environment (commit 6efeda4, 14 minutes), verify passed 35 of 35.
  API Management stayed closed to public network access.
- Observed chain, left to right: untrusted `192.0.2.1`; end user; external-service outbound address
  with port; `10.0.5.4`; `10.0.5.4`; an address in `10.0.7.0/24`.
- Refusals at the ingress gateway: no certificate, `alert handshake failure`; external-service's,
  `alert certificate unknown`; rogue CA, `alert unknown ca`; API Management's from outside its subnet,
  HTTP 403 `RBAC: access denied`.
- API Management from the internet: HTTP 403, "public network access on this
  `Microsoft.ApiManagement/service/...` is disabled".
- The pod also receives API Management's front-end headers (among them `Max-Forwards`, `client-ip`,
  `disguised-host`, `x-arr-ssl`, `x-ms-privatelink-id`), and `X-Forwarded-Client-Cert` carries API
  Management's client certificate in front of the ingress gateway's mesh identity.
- Teardown: 37 minutes, including deleting and purging API Management; nothing left (see ticket 05).
