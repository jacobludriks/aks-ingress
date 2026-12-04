# 03: Pattern 2 works in Azure (Application Gateway to AKS)

**What to build:** The deploy script publishes container-service a second way, beside pattern 1: Application Gateway `Standard_v2` (no WAF), then the Istio internal ingress gateway, then the pod. I choose pattern 2 in the browser, the verify script proves it, and teardown removes it. See the spec beside this ticket and ADR 0001.

**Blocked by:** 01 (Choose an ingress pattern on the local path)

**Status:** ready-for-agent

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [ ] Current documentation checked on whether Application Gateway can present a client certificate to a backend; used if supported, otherwise recorded here as a gap. Go back to the user before any other change of design
- [ ] Application Gateway has a public frontend, requires a client certificate from the private CA, and autoscales from 2 capacity units
- [ ] Its NSG admits HTTPS only from the edge stand-in, plus the platform traffic Application Gateway requires
- [ ] The connection into the cluster is TLS with the server certificate verified against the private CA; ingress gateway to pod is mesh mTLS under `STRICT`
- [ ] The ingress gateway has only a private address and accepts this pattern only from Application Gateway's subnet
- [ ] The certificate script produces the new certificates, including when an older set already exists
- [ ] The real forwarding chain is observed and recorded here, and hop labels and the local imitation match it
- [ ] The verify script passes for patterns 1 and 2: full client chain, rejected certificates, unlisted source blocked, ingress gateway unreachable from the internet, no public IP in the cluster
- [ ] The deploy script names the new billable resources before confirmation, and teardown removes them
