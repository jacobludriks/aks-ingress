# 06: Clean-room proof and runbook

**What to build:** A colleague can follow the runbook to deploy the PoC from an empty resource group with one script, prove every done criterion in one verify run, tear it all down, and deploy it again.

**Blocked by:** 05 (external-service on App Service reaches AGC, and only it can)

**Status:** resolved

- [x] One deploy run from an empty resource group produces a working path with no manual steps beyond login and confirmation
- [x] One verify run reports pass for every done criterion in the spec
- [x] Teardown removes everything, including role assignments and soft-deleted leftovers that would block redeployment
- [x] A redeploy after teardown succeeds and passes verify
- [x] The runbook covers prerequisites, deployment, verification, teardown, troubleshooting, running the local tests, and the accepted limitations

## Comments

### Deployed environment (left running, billable)

- Subscription "Visual Studio Professional" (`543b900f-764d-4da6-82dd-00c4cfc77f7d`), Australia East, resource groups `rg-aks-ingress-poc` and `rg-aks-ingress-poc-nodes`.
- external-service: https://app-aks-ingress-poc-iyp2e2nzsmu5c.azurewebsites.net (open to anyone). Same URL, registry name, vault name and AGC FQDN (`f8eehbadaufda6c8.fz26.alb.azure.com`) as before the teardown.
- Certificates are new, in this ticket's worktree `certs/` (ignored by git). If that checkout goes away, the next `deploy.ps1` from another one generates another set and replaces the cluster and vault Secrets.

### Teardown (08:04 to 08:55 UTC)

- First run failed at `az aks delete` with `ResourceGroupDeletionBlocked`: Azure had started a "VM Agent Rolling Upgrade" on the node scale set at 07:50. It left the cluster in state `Failed` and the node resource group still holding the scale set and its NSG.
- Fix: `Remove-PocCluster` in `common.ps1` tries up to six times, five minutes apart. Checked red then green with a throwaway harness that mocks `az` (not committed).
- Second run, with the fix, over that partial state: Azure refused twice, the third attempt succeeded, everything after it completed, exit 0. The final script has therefore not had an uninterrupted run against an intact environment.
- Checked independently afterwards: both resource groups gone; the 7 role assignments in them gone, none left in the subscription for the 4 principals of the PoC's identities, none added; no soft-deleted vault; the list of resources outside the two groups unchanged; generated certificates deleted.
- Left behind: provider registrations, and Azure's deleted-web-app entry (`az webapp deleted list`), which did not hinder the redeployment.

### Deploy and verify from empty (08:57 to 09:24 UTC)

- One `deploy.ps1` run with no resource group present: exit 0 after 24 minutes, no manual step. Confirmation was given with `-ConfirmSubscriptionId`; typing `yes` at the prompt has still not been exercised.
- The first-creation code deployment noted in ticket 05 worked. App Service served its welcome page for several probes before the code was up, and `Wait-ExternalService` prints that whole page each time (cosmetic, not changed, described in the runbook). The Key Vault references were resolved without the retry loop.
- One `verify.ps1` run: 14 passed, 0 failed. Spec done criteria 1 to 4 are checks in it; criterion 5 cannot be one, and rests on this teardown followed by this deployment.
- Local: `lint.ps1` and `dotnet test` (57 tests) pass.

### Runbook

`docs/runbook.md`; `README.md` now points to it. The commands for the output URL, cluster inspection and logs were run against the new environment. Not tried: recovery from a `helm upgrade` of the Service Mesh Extension, replacing certificates with `-Force`, a Key Vault purge by an account other than the one used here. `-OperatorIpAddress` was not repeated in this ticket (observed in 05).

### Review fixes (2026-12-03)

- Redeployed over this environment from the review worktree (its `certs/` is the set above). The cluster now carries the tag `poc=aks-ingress-poc`, and Azure passed it on to `rg-aks-ingress-poc-nodes`.
- On Linux, refusals read as `tls-failure` with the OpenSSL alert; `Broken pipe` now reads as `connection-closed` (6 of 20 calls for `none`, 15 of 25 for `rogue`), so `verify.ps1` tries up to 20 times.
- The App Service front-end headers no longer reach the pod. The front end itself percent-encodes header values beyond ASCII before external-service sees them.
- Not run: `teardown.ps1`, so done criterion 5 has not been shown for the changed scripts and templates. Its handling of a left-behind node resource group was tried against a mocked `az` only.
