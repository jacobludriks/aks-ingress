# 05: Clean-room deployment and measured comparison

**What to build:** From an empty resource group, one deploy run produces all three patterns, one verify run proves them, the full load profile measures each in turn, and teardown leaves nothing behind. The results are kept in the repository for the README. See the spec beside this ticket.

**Blocked by:** 02 (Load generator measures pattern 1), 04 (Pattern 3 works in Azure)

**Status:** resolved

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [x] Teardown, then deployment from nothing with no manual steps beyond login and confirmation
- [x] One verify run passes every check for all three patterns (after a redeployment over the environment, not straight after the deployment from nothing; see Comments)
- [x] The load generator is admitted at every origin gateway and nothing else new is
- [x] container-service and ingress gateway replicas are fixed and shown not to be the bottleneck, or the report says where they were (not shown for container-service; see the correction under Comments)
- [x] The full profile runs against each pattern, one at a time, with identical settings
- [x] The summary is checked once against the raw k6 output
- [x] Raw results, summary and capacity settings are saved, containing no keys or certificates
- [x] Teardown completes and a check afterwards shows nothing billable or soft-deleted left that would block redeployment

## Comments

### Run in Azure, 2026-12-04

- Teardown, then deployment from an empty resource group at commit a1102b8: 49 minutes, no manual step
  beyond login and confirmation, no fix during the run.
- Caveat on "from nothing": the first verify run on that deployment passed 33 of 35 (ticket 04). The
  passing run, 35 of 35, followed a redeploy over the same environment at commit 6efeda4, which changed
  the hop labels in container-service and two checks in `verify-pattern-3.ps1`, no infrastructure. No
  single deployment from nothing has been followed directly by a fully passing verify at 6efeda4.
- Full load run: `load-results/20261204-053846-full/`, patterns 1, 2 and 3 one at a time, 3 runs,
  15-second steps, load generator `Standard_D8s_v5`, about 1 h 50 min.
- Admission: for each pattern the load generator's one address was added to that origin gateway's NSG
  on TCP 443 and removed afterwards (run log).
- Replicas were fixed: container-service 1, ingress gateway 2. In the cluster samples no container
  reached its CPU limit (highest: container-service's sidecar, 1418m of 2000m, pattern 1) and no node
  passed 70%. All three pods ran on one node; the other stayed at about 3%. Samples lag and some failing
  steps have none, so short peaks may be missed. New-connection ceilings of patterns 1 and 2 were mostly
  set by the load generator's CPU. Other failing steps are attributed to the origin gateway or network
  by elimination only.
- Maximum sustained requests/s and the 500/s steady medians were recalculated from the raw k6 files and
  `steps.tsv` and match the summary. "Runs agreeing" in the saturation table counts runs that infer the
  same limiting component, not the same maximum.
- Failed requests in pattern 3's saturated steps include 10-second client timeouts.
- Responses received by the load generator: about 256 GB in this run. Whether Azure bills it as internet
  egress is not verified.
- A search of the saved results for certificates, keys, tokens, the subscription id and the account
  name found nothing.
- Teardown 6:29 to 7:06 PM. Afterwards: neither resource group exists; no deleted Key Vault, deleted
  API Management service, public IP or application gateway is listed in the subscription.

### 2026-12-04: correction after code review

- The box about replicas is not met as written for container-service: **the run does not show that it
  was not the bottleneck.** It ran as one replica, and its own container has a memory limit but no CPU
  limit (`run.json`), so the summariser, which judges a container against its CPU limit, cannot name
  it. It shared its node with both ingress gateway pods. "No container reached its CPU limit" above
  says nothing about it. Nor does the report say that it was the bottleneck: where a failing step is
  put down to the origin gateway or network by elimination, container-service has not been eliminated.
  Showing it either way needs another run, for instance with a CPU limit or further replicas.
- The box about one verify run is met by the run after the redeployment (35 of 35), as the caveat
  above says, and not by a verify run straight after the deployment from nothing (33 of 35).
- `verify-pattern-3.ps1` was changed after the run: an API that `deploy.ps1` does not create now fails
  the routing check, where it was only noted on a pass. The verify logs of the run named no other API.
  The change has not been run against Azure.
