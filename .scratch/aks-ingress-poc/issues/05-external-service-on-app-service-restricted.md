# 05: external-service on App Service reaches AGC, and only it can

**What to build:** The evaluator browses to external-service on App Service and sees their real client chain through AGC to the pod, and can run all three test modes against real AGC. AGC's frontend accepts traffic only from external-service's outbound addresses, so a direct request from the operator's machine is blocked even with a valid certificate.

Test the source restriction as soon as external-service reaches AGC: the documentation doesn't confirm which source IP the NSG sees for same-region App Service traffic. If the allowlist doesn't behave as expected, go back to the user before changing the design.

**Blocked by:** 02 (Certificate test modes), 04 (AGC publishes container-service with mTLS)

**Status:** ready-for-agent

- [x] external-service is deployed as published code to Linux App Service `B1`, HTTPS only, with no VNet integration and no sign-in
- [x] Its certificates are read from a public-network Key Vault using its managed identity and RBAC
- [x] The page shows the evaluator's public IP and the external-service outbound IP correctly labelled, and `True-Client-IP` reaching the pod
- [x] All three test modes behave as expected against real AGC
- [x] The association-subnet NSG allows HTTPS from the app's full possible outbound IP list, allows `AzureLoadBalancer`, denies other inbound, and adds no outbound deny rules
- [x] The allowlist is derived from the app's current list on every deploy
- [x] An optional deploy parameter limits access to external-service to the operator's IP
- [x] The verify script reports pass or fail for: proxied request shows the full chain, the test modes, and a direct request from the operator's machine with a valid certificate blocked (certificate rejection checks now go through external-service)
- [x] Teardown covers everything added

## Comments

### Deployed environment (left running, billable)

- **external-service: https://app-aks-ingress-poc-iyp2e2nzsmu5c.azurewebsites.net** (open to anyone, as last deployed).
- Added to `rg-aks-ingress-poc`: `plan-aks-ingress-poc` (Linux B1), the web app `app-aks-ingress-poc-iyp2e2nzsmu5c` with a system-assigned identity, Key Vault `kv-iyp2e2nzsmu5c` (RBAC, public network, soft delete 7 days, no purge protection, tag `poc`) with three secrets and one role assignment (Key Vault Secrets User for the app), and `nsg-aks-ingress-poc-agc` on subnet `agc`.
- AGC frontend is unchanged (`f8eehbadaufda6c8.fz26.alb.azure.com`) and now admits only external-service.
- Certificates are the ticket 04 set; this worktree's `certs/` (copied from ticket 04's) matches the cluster Secrets and the vault. Deploying from a checkout without it generates a new set and replaces both.

### Source restriction (observed 2026-12-03): behaves as the spec expects

- Adding the NSG to the subnet of the existing association took effect without recreating the association.
- Same-region App Service to the public AGC frontend: the NSG matched the app's public outbound addresses. AGC appended `20.28.254.6`, which is in `possibleOutboundIpAddresses` (31 addresses; 13 of them in `outboundIpAddresses`).
- From the operator's machine (`<operator-ip>`) TCP 443 to the frontend gets no answer (curl and `TcpClient` time out after about 21 s), with the valid client certificate. Before this ticket the same machine reached it.
- Not observed: the allowlist following a changed outbound list (it did not change across three deployments).

### Run for real

- `deploy.ps1` three times over the ticket 04 environment. The first failed at the code deployment (below); after the fix, one with `-OperatorIpAddress` and one without, both clean.
- Operator restriction: with the parameter, this machine got HTTP 200 and a request from inside the cluster (NAT address `20.58.129.180`) got 403; after redeploying without it, the same request got 200.
- Final `verify.ps1`: 14 passed, 0 failed.
- First deployment: the site crashed with exit code 155 while its startup command named a DLL not yet uploaded, and `az webapp deploy` then reported "site failed to start within 10 mins" although the zip deployment had succeeded and the site was serving. Now the startup command is empty (the platform finds the app) and the code is deployed with `--track-status false`; `Wait-ExternalService` judges the result. **The fixed path has only run over an existing app, not at first creation.**
- The Key Vault references were resolved as soon as the Bicep deployment and the cluster steps had finished; the refresh-and-retry loop in `deploy.ps1` has not been needed. Multi-line PEM values work through Key Vault references on Linux.
- Local: `lint.ps1` and `dotnet test` (57 tests) pass.
- **Not run: `teardown.ps1`**, including the new Key Vault purge. Only its filter for deleted vaults was exercised (real `az keyvault list-deleted`, empty, and a mocked list), so the last box is open.

### Observed through App Service

- The front end's `X-Forwarded-For` entry reaches the app (`ASPNETCORE_FORWARDEDHEADERS_ENABLED=false` is set explicitly; whether the platform would otherwise enable it was not tested). What arrived was the bare address, without a port. A browser-supplied entry stays to its left and is labelled untrusted; a browser's `True-Client-IP` is replaced.
- The front end adds headers that external-service passes on to the pod: `X-ARR-LOG-ID`, `X-ARR-SSL`, `CLIENT-IP`, `X-Client-IP`, `X-Client-Port`, `DISGUISED-HOST`, `WAS-DEFAULT-HOSTNAME`, `X-SITE-DEPLOYMENT-ID`, `X-Original-URL`, `X-WAWS-Unencoded-URL`, `X-AppService-Proto`, `X-Forwarded-TlsVersion`, `Max-Forwards`.
- Rejections on Linux: `data-outcome="tls-failure"` for both. The text ends in `tlsv13 alert certificate required` (none) or `tlsv1 alert unknown ca` (rogue), so the rogue certificate is offered. In 4 of 15 calls of each mode it instead ended in `Broken pipe`: sending the request lost the race with AGC closing the connection. `verify.ps1` therefore retries (up to 8 times) until it reads the expected alert.
- `valid`, `none`, `rogue`, `none`, `valid` in that order behaved correctly: no mode rode on another's connection.

### For 06

- Teardown must be run and proven, including `az keyvault purge` (needs subscription-level purge permission) and a redeploy reusing the vault name.
- A deployment from nothing is the first real test of the code deployment on a new app, and of role assignment propagation before the Key Vault references resolve.
- A redeploy rewrites the app, its settings and a new version of each secret. Whether external-service stays available during it was not measured.
- `verify.ps1` now also calls `https://api.ipify.org` (or takes `-OperatorIpAddress`) and must run from a machine outside the app's outbound addresses.
- App Service's start-up probe (`/robots933456.txt`) is proxied to AGC like any GET.
- The runbook (troubleshooting, accepted limitations) is still to write; `README.md` has a short external-service section.

### Teardown and first creation proven (ticket 06, 2026-12-03)

`teardown.ps1` removed the App Service plan and app, the NSG, the Key Vault (deleted and purged) and its role assignment. The following deployment from nothing reused the vault and app names, deployed the code to the new app without intervention and passed `verify.ps1`. Details in ticket 06.
