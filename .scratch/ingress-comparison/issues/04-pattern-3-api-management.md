# 04: Pattern 3 works in Azure (Application Gateway to APIM to AKS)

**What to build:** A third route, beside the other two: Application Gateway, then API Management Standard v2, then the Istio internal ingress gateway, then the pod. I choose pattern 3 in the browser, the verify script proves it, and teardown removes it. See the spec beside this ticket and ADRs 0001 and 0003.

**Blocked by:** 03 (Pattern 2 works in Azure)

**Status:** ready-for-agent

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [ ] Early check that a Standard v2 backend can both validate against the private CA and present a client certificate. If not, go back to the user; never switch certificate validation off
- [ ] API Management is Standard v2 at one unit, with an inbound private endpoint, public network access disabled and outbound VNet integration
- [ ] The origin gateway requires the edge client certificate, admits only listed sources, and reaches API Management privately
- [ ] The ingress gateway requires API Management's client certificate for this pattern and admits no other caller to it
- [ ] API Management only routes, forwards headers and authenticates to the backend: no subscription key, token validation, rate limiting or caching
- [ ] The real forwarding chain is observed and recorded here, and hop labels and the local imitation match it
- [ ] The verify script passes for all three patterns, including that API Management is unreachable from the internet and that the ingress gateway refuses this pattern without API Management's certificate
- [ ] Teardown removes everything, including soft-deleted API Management that would block redeployment
