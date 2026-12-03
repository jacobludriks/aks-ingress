# 03: container-service running in the private mesh

**What to build:** From the operator's machine, one script creates the network, NAT gateway egress, public container registry and private AKS cluster with the Istio add-on, builds the container-service image, and installs it into the mesh with strict mTLS. A verify script shows that a plaintext call from outside the mesh is refused, and a teardown script removes what was created.

Needs the user to run `az login` and confirm the subscription before anything billable is created.

**Blocked by:** 01 (Local path shows the client connection)

**Status:** ready-for-agent

- [x] Azure resources are defined in Bicep, matching the platform and network decisions in the spec
- [x] The deploy script shows the target subscription and asks for confirmation before creating anything
- [x] The image is built with `az acr build`
- [x] container-service is installed with Helm into a namespace enrolled with the add-on's revision label, with `PeerAuthentication` in `STRICT` mode
- [x] All cluster operations run through `az aks command invoke`
- [x] The cluster API server is private and nothing in the cluster has a public IP of its own
- [x] The verify script reports pass or fail for: pod running with its sidecar, and a plaintext call from a temporary pod outside the mesh refused
- [x] The teardown script removes everything created, including role assignments
- [x] Bicep builds and the Helm chart lints cleanly; any tool this needs beyond `az`, `git` and the .NET SDK is listed as a prerequisite

## Comments

### Deployed environment (left running, billable)

- Subscription "Visual Studio Professional" (`543b900f-764d-4da6-82dd-00c4cfc77f7d`), Australia East.
- Resource group `rg-aks-ingress-poc` (tag `poc=aks-ingress-poc`) and node resource group `rg-aks-ingress-poc-nodes`.
- `aks-aks-ingress-poc` (private, Kubernetes 1.36.5, `asm-1-30`, 2 x `Standard_D4s_v5`), `acriyp2e2nzsmu5c` (Basic), `vnet-aks-ingress-poc`, `ng-aks-ingress-poc`, `pip-aks-ingress-poc-nat`, `id-aks-ingress-poc-aks`.

### Running

Prerequisites are in `README.md` (beyond `az`, `git`, .NET SDK: Bicep via `az bicep install`; Helm only for linting, tried with portable v3.22.1 checked against its `.sha256`).

```powershell
.\scripts\lint.ps1 -HelmPath <helm.exe>
.\scripts\deploy.ps1     # prompts; unattended: -ConfirmSubscriptionId <current subscription id>
.\scripts\verify.ps1     # exit 1 on any FAIL
.\scripts\teardown.ps1   # prompts; same bypass
```

### Observed

- Lint: Bicep builds; `helm lint --strict` passes (only the "icon is recommended" note).
- Confirmation: answering `no`, a wrong `-ConfirmSubscriptionId`, and a non-interactive host without the parameter all stopped before anything was created. Typing `yes` at the prompt was not exercised.
- Sequence run for real: deploy, redeploy over the same environment, verify, teardown, deploy from nothing, verify (5 passed, 0 failed). The first two deploy runs ended in a temporary-directory cleanup error after the Helm install (az's telemetry process held the directory; fixed). Both later runs of the fixed code were clean.
- Teardown removed both resource groups and the three role assignments (Network Contributor on the node subnet, AcrPull on the registry, AKS's own Contributor on the node resource group). Other resource groups were left alone.
- Plaintext call from an unlabelled namespace to the pod IP: TCP connects, then `curl: (56) Recv failure: Connection reset by peer`. With `PeerAuthentication` patched to `PERMISSIVE` the same check got HTTP 200 and verify reported FAIL, so it does detect a missing control.
- A caller inside the mesh gets HTTP 200 through the Service name, and `X-Forwarded-Client-Cert` carries `spiffe://cluster.local/ns/container-service/sa/default` (the probe pod's identity). The same caller using the pod IP directly got HTTP 503.
- `az aks command invoke` reports a failing remote command as success to the shell; `Invoke-AksScript` checks `exitCode` (seen to throw on a failing command).
- `az acr build` ignored `bin/` and `obj/` in `.dockerignore`; without the trailing slashes the context is 2.7 KiB again (built successfully).

### For 04 and 05

- **Providers:** `Microsoft.ServiceNetworking` and `Microsoft.NetworkFunction` were `NotRegistered` and nothing here registered them. Add them to the provider list in `deploy.ps1`. The user's approval named `Microsoft.ServiceNetworking`; `Microsoft.NetworkFunction` comes from the ALB Controller quickstart and was not mentioned to them.
- **Network:** add the AGC subnet inline in `infra/modules/network.bicep`; `10.0.4.0/24` is free (exactly /24 with CNI Overlay). 05's NSG must stay referenced on that inline subnet. OIDC issuer and workload identity are enabled; `main.bicep` already outputs `oidcIssuerUrl`, `nodeResourceGroup` and `vnetName`. Scripts read outputs from deployment `aks-ingress-poc` (`Get-PocOutputs`).
- **Cluster commands:** `Invoke-AksScript <rg> <cluster> <bash> -Attach @{ name = path }`. Attach only what is needed, never the whole certificate folder, and never print keys (output is returned). az waits about five minutes per command. PowerShell's `-replace` ignores case; use `-creplace` with `__TOKEN__` placeholders.
- **Helm:** release `container-service` lives in namespace `default`; the chart creates and owns namespace `container-service` (label `istio.io/rev`), so Secrets for the Gateway can only be created after the first install (or move namespace creation). Gateway resources can join this chart. Service `container-service`, port 8080, ClusterIP.
- **Verify:** add checks with `Test-Criterion 'name' { ... }` (return a detail string, throw to fail).
- **Teardown:** role assignments anywhere in the two resource groups are already swept, including an ALB identity's. 05 must add the Key Vault purge after the resource group delete, and make it run even when the group is already gone.
- `az` on Windows is `az.cmd`: arguments containing parentheses (some `--query` expressions) get mangled; filter in PowerShell instead.
