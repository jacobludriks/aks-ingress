# 04: AGC publishes container-service with mTLS

**What to build:** From the operator's machine, a request to the AGC public frontend with the client certificate returns the container-service page, carried to the pod over Istio mTLS. Requests with no certificate or a rogue-CA certificate are rejected. Deploy, verify and teardown scripts are extended to cover this.

The frontend is reachable from any IP until ticket 05 adds the source restriction; mTLS is the only control in this ticket.

**Blocked by:** 03 (container-service running in the private mesh)

**Status:** ready-for-agent

- [x] A script generates the private CA, server certificate for the made-up hostname, client certificate, and a rogue CA with its own client certificate, without writing anything sensitive into source control
- [x] Bicep creates the AGC resource, public frontend, delegated subnet association and ALB Controller identity
- [x] ALB Controller and the Service Mesh Extension are installed with Helm at pinned versions confirmed to match each other and the Istio add-on revision
- [x] Gateway, HTTPRoute and FrontendTLSPolicy are installed with Helm; the server certificate and CA are Kubernetes Secrets created by the deploy script
- [x] The returned page shows `X-Forwarded-Client-Cert` with AGC's mesh identity
- [x] The verify script reports pass or fail for: valid certificate succeeds, no certificate rejected, rogue-CA certificate rejected
- [x] The way AGC signals a rejection (TLS failure or HTTP status) is recorded under Comments, and the fake AGC and test modes' expectations are adjusted if they differ
- [x] Teardown covers everything added

## Comments

### Deployed environment (left running, billable)

- Added to `rg-aks-ingress-poc`: `agc-aks-ingress-poc` (frontend `frontend`, association `association` on the new subnet `agc`, `10.0.4.0/24`) and `id-aks-ingress-poc-alb` with its federated credential and three role assignments (configuration manager on the resource group, Network Contributor on the subnet, Reader on the node resource group).
- AGC frontend `f8eehbadaufda6c8.fz26.alb.azure.com`, port 443, TLS name `container-service.aks-ingress-poc.internal`. **Reachable from any address; mTLS is the only control until 05.**
- In the cluster: ALB Controller 1.13.1 (release `alb-controller` in namespace `alb-helm`, pods in `azure-alb-system`), Service Mesh Extension 1.13.1 (release in `azure-alb-system`), and `Gateway`/`HTTPRoute`/`FrontendTLSPolicy` in the `container-service` chart. Both chart tags were still the newest on 2026-12-03, and the pair works with `asm-1-30` on Kubernetes 1.36.
- Subscription-wide change: providers `Microsoft.ServiceNetworking` and `Microsoft.NetworkFunction` registered (approved). Teardown leaves them registered.

### Certificates

`scripts/new-certificates.ps1` (run by `deploy.ps1`) writes `ca.crt`, `server.crt`, `server.key`, `client.pem`, `rogue-ca.crt` and `rogue-client.pem` to `certs/` of the checkout it runs from (ignored by git). `client.pem` and `rogue-client.pem` hold certificate and key. CA keys are discarded. The set for the running environment was written in ticket 04's temporary worktree; if that is gone, `deploy.ps1` from another checkout generates a new set and replaces the cluster Secrets. `verify.ps1` needs the set the last deployment used.

### Run for real

- `deploy.ps1` over the ticket 03 environment, then `deploy.ps1` again over the result: both clean. On the second run the extension was left alone ("Left as it is"), its pods were not restarted, and `verify.ps1` then gave 11 passed, 0 failed.
- **Teardown with the AGC additions has not been run**: it was blocked by the permission system in this session, so the last box is open. New in `teardown.ps1`: after the cluster, delete the AGC association, frontend and resource; sweep role assignments as before; delete the generated files in `certs/`. Only the `az rest` calls that list the association and frontend were tried (read-only). 06 has to prove the rest.
- Not exercised: the branch of `deploy.ps1` that uninstalls and reinstalls a non-matching extension release.

### How real AGC rejects client certificates (observed 2026-12-03)

Always during TLS, never with an HTTP status.

| Offered | TLS 1.3 alert (openssl) | TLS 1.2 alert (openssl) | external-service on Windows: `data-outcome`, end of `#agc-failure` |
| --- | --- | --- | --- |
| nothing | 116 `certificate required` | 40 `handshake failure` | `tls-failure`, "The message received was unexpected or badly formatted." |
| rogue CA | 48 `unknown ca` | 48 `unknown ca` | `tls-failure`, "The certificate chain was issued by an authority that is not trusted." |

- AGC lists `CN=aks-ingress-poc CA` as the only acceptable issuer. The rogue certificate is still sent by external-service on Windows (the two failures differ). `verify.ps1` fails the rogue check if its failure text equals the no-certificate one.
- Without SNI, or with another name, AGC resets the connection before presenting any certificate. Nothing listens on port 80 (connection times out).
- Fake AGC: refusal during TLS already matched. Changed to append to `X-Forwarded-For` after a bare comma and to add `x-azure-ja4-fingerprint`. Its HTTP 400 mode is kept only so tests can read which certificate was offered. It still lists no acceptable issuers.

### Headers as they reach the pod

- `X-Forwarded-For`: AGC appends its caller's address after the existing entries (`a, b,c`). The hop labels come out right.
- AGC replaces a caller's `X-Forwarded-Proto` and `X-Request-Id`; a caller's `X-Forwarded-Client-Cert` does not reach the pod. `True-Client-IP` passes through. AGC adds `x-azure-ja4-fingerprint`.
- `X-Forwarded-Client-Cert`: `By=spiffe://cluster.local/ns/container-service/sa/container-service;Hash=...;Subject="";URI=spiffe://cluster.local/ns/azure-alb-system/sa/alb-controller-istio-extension-sa`.
- TCP peer is `[::ffff:127.0.0.6]` (the sidecar).

### For 05

- `verify.ps1` runs external-service on the operator's machine against AGC (`Invoke-WithLocalExternalService`). Point `Invoke-TestMode` at the App Service URL instead. The local runner can serve the "direct request is blocked" check: with the valid certificate it should then report `unreachable`.
- On Linux the `#agc-failure` text will differ. Confirm that the rogue certificate is really offered there (`unknown ca`, not `certificate required`).
- NSG: attach it to the inline `agc` subnet in `infra/modules/network.bicep`. The association already exists (created 2026-12-03, so ports 80/443 are enforced); whether adding an NSG to it takes effect without recreating it is untried.
- Key Vault: `client.pem`, `rogue-client.pem` and `ca.crt` are what the three `Agc__*Pem` settings take. `Agc__Hostname` is `$script:PocHostname`; the address is deployment output `agcFrontendFqdn`.
- Stopping the local external-service process in `verify.ps1` skips certificate disposal, so Windows may keep the temporary key files in the operator's profile.

### For 06

- Never `helm upgrade` the Service Mesh Extension (its post-upgrade hook removes the namespace label and client certificate Secret).
- `Wait-AgcConfiguration` reports the `Gateway`, `HTTPRoute` and `FrontendTLSPolicy` conditions; the policy has `Accepted` and `ResolvedRefs`, no `Programmed`.
- `verify.ps1` builds external-service, so it needs the .NET SDK and NuGet access.
- A redeploy over a running environment replaces the container-service pod (new image tag).

### Teardown proven (ticket 06, 2026-12-03)

`teardown.ps1` removed the AGC association, frontend and resource, the ALB identity and its role assignments, and the generated certificates; the following deployment from nothing passed `verify.ps1`. Details in ticket 06.
