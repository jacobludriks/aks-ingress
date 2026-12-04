# 02: Load generator measures pattern 1

**What to build:** One script creates the load generator, gets it admitted to pattern 1's origin gateway, runs a smoke or full test against a new lightweight endpoint, and saves the raw results with a summary. Teardown removes it. See the spec beside this ticket and ADR 0002.

**Blocked by:** None (can start immediately)

**Status:** resolved

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [x] container-service serves 1 KB and 100 KB responses from a dedicated endpoint, covered by local path tests
- [x] k6 runs on a temporary Linux VM with a static public IP, in its own VNet in Australia East, presenting the edge client certificate and verifying the server certificate against the private CA
- [x] The origin gateway admits the edge stand-in and the load generator's single address, and nothing else; a redeploy does not leave a stale allowance
- [x] The full profile covers a warm-up, 50, 200 and 500 requests per second, a ramp to saturation, reused connections and a new handshake per request, both payload sizes, and three runs with the median reported
- [x] The summary reports p50, p95, p99, maximum sustained rate, limiting component and error rate, and records the capacity settings of the run
- [x] Smoke mode fails on any error response or failure to connect
- [x] The verify script still passes for pattern 1, and teardown removes everything the load generator created

## Comments

### 2026-12-04: built and checked offline; nothing created in Azure

Added: `/payload/1kb` and `/payload/100kb` in container-service; `scripts/load-test.ps1` with
`load-common.ps1`, `load-patterns.ps1` and `summarise-load.ps1`; `load/ingress.js` and
`load/run-plan.sh`; `infra/load-generator.bicep`. Tickets 03 and 04 add a pattern as one entry in
`scripts/load-patterns.ps1`.

Checked without Azure:

- local path tests, including the payload endpoint;
- Windows PowerShell 5.1 parses every script; `az bicep build` of both templates (`lint.ps1` then
  stops at Helm, which is not installed; the chart is unchanged);
- `load/run-plan.sh` with k6 2.4.0 for Windows against a throwaway local TLS server requiring the
  client certificate (shortened plan; `curl` and `getent` stubbed, and certificate verification off
  except in the control step, because k6 on Windows ignores `SSL_CERT_FILE`): HTTP/1.1 only; 29593
  handshakes, none resumed; a ramp stops at its first failed step; the smoke steps fail the run when
  the server returns errors;
- `load-test.ps1` walked through in PowerShell 5.1 with `az`, `ssh`, `scp`, `ssh-keygen` and `git`
  mocked, and the summary of the local results compared with the raw k6 files for one median.

Not checked anywhere yet: the VM template, SSH and the host key through run-command, installing k6
on Linux, `SSL_CERT_FILE` as the only trust (the smoke control step fails the run if it is not),
the NSG rule, the in-cluster capacity and CPU readings, and the limiting-component inference
against a real ceiling.

To run in Azure, after quota and remaining credit are checked and the user has agreed (the load
generator adds about US$0.26 an hour to the environment, at list price; the environment's own cost
is not estimated here):

```powershell
az vm list-usage -l australiaeast -o table                  # 12 vCPUs needed: 8 for the cluster, 4 for the VM
.\scripts\deploy.ps1                                        # also puts the image with /payload in place
.\scripts\verify.ps1
.\scripts\load-test.ps1                                     # smoke, pattern 1
.\scripts\verify.ps1                                        # still passes; the NSG is back to three rules
.\scripts\load-test.ps1 -Mode full -KeepLoadGenerator       # about 2 hours, at most 4
.\scripts\load-test.ps1 -Remove
.\scripts\teardown.ps1
az group exists -n rg-aks-ingress-poc                       # false
```

For the allowance: while a run is loading, list the rules (expected: the three of before plus
`allow-https-from-load-generator` with the VM's address as `/32`), then run `.\scripts\deploy.ps1`
(which spoils that run) and list them again (expected: three).

```powershell
az network nsg rule list -g rg-aks-ingress-poc --nsg-name nsg-aks-ingress-poc-agc -o table
```

During the full run, compare a few figures in `summary.md` with the files under `pattern-1\k6\`.

Open for ticket 05: container-service still runs one replica, which the ramp may well show to be
the limit. Raising it also needs `verify.ps1` to accept a page from any of the pods.

### 2026-12-04: shorter load profile (user's decision)

The first full run was stopped part-way: the user did not want load tests to take about two hours per
pattern and chose about 30 to 35 minutes. The defaults are now 15 s per fixed rate and ramp step, a
30 s warm-up (15 s for its second and third parts) and 3 s between steps (10 s after one that was not
sustained). Rates, payload sizes, connection modes and the median of three runs are unchanged. The
cost: p99 rests on fewer samples, and the limiting component is inferred from fewer CPU samples.

### 2026-12-04: run in Azure

- Deploy, then verify: 24 passed. Smoke for patterns 1 and 2 passed; verify afterwards: 24 passed.
- Full run on pattern 1 with the shorter profile, about 37 minutes, status `done`:
  `load-results/20261204-020013-full/`. Smoke run: `load-results/20261204-011212-smoke/`.
- Medians checked by hand against the raw k6 files for `1kb reused 200/s` and `100kb new 500/s`.
- Allowance: rules for a documentation address (`203.0.113.10`) were planted on both origin gateway
  NSGs with `Grant-LoadGenerator`; after `deploy.ps1` both were gone. Verify then: 24 passed.
- The load generator was removed by `load-test.ps1`; teardown left no resource group.
- Not seen in Azure: smoke failing on an error response (shown only against a local server).

Findings for ticket 05:

- With a new handshake per request the `Standard_D4s_v5` load generator ran out of CPU (99 to 100%)
  at 1500/s, so those maxima (1000/s) are the generator's, not the pattern's. Use an 8 vCPU size
  (`-VmSize Standard_D8s_v5`; quota allows it).
- The full run received about 96.5 GB of 100 KB payloads. Whether Azure bills that as internet
  egress is unverified: check the bill.
- container-service ran one replica.
