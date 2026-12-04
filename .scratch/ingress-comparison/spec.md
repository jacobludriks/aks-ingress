# Spec: comparing three ingress patterns into a private AKS cluster

Status: ready-for-agent

## Problem Statement

I have proved one ingress pattern from an edge such as Akamai to a service in a private AKS cluster, through Application Gateway for Containers. Before choosing a pattern for a real workload I need to see it against two alternatives, one through Application Gateway and one through Application Gateway and API Management, and know how they differ in performance, security, cost and operational effort. I have no figures and no side-by-side description to decide with.

## Solution

A second proof of concept in the same repository, deployed side by side with the first:

| # | Ingress pattern |
|---|---|
| 1 | edge -> Application Gateway for Containers (AGC) -> pod. The existing pattern, unchanged |
| 2 | edge -> Application Gateway `Standard_v2` (no WAF) -> Istio internal ingress gateway -> pod |
| 3 | edge -> Application Gateway `Standard_v2` -> API Management Standard v2 -> Istio internal ingress gateway -> pod |

Each origin gateway is public but admits only the edge stand-in and the load generator, and requires a client certificate. The private path behind it is not reachable from the internet. The edge stand-in lets me choose a pattern from the browser, a verify script proves each pattern, a load generator measures each one, and the README records pros, cons, results, costs and when to choose which.

## User Stories

### Choosing and seeing a pattern

1. As a PoC evaluator, I want to choose an ingress pattern on the edge stand-in's page, so that I can exercise each one with only a browser.
2. As a PoC evaluator, I want the page to say which ingress pattern served the response, so that I never mistake one result for another.
3. As a PoC evaluator, I want pattern 1 to remain the default, so that existing links and habits keep working.
4. As a PoC evaluator, I want an unknown pattern choice refused with usage text, so that I don't read results for a pattern I didn't ask for.
5. As a PoC evaluator, I want the certificate test modes available for every pattern, so that I can see each origin gateway reject a missing or rogue certificate.
6. As a PoC evaluator, I want the `X-Forwarded-For` hops labelled correctly for the pattern used, so that I can follow the longer routes of patterns 2 and 3.
7. As a PoC evaluator, I want entries supplied by the client still marked untrusted in every pattern, so that spoofed values aren't mistaken for verified hops.
8. As a PoC evaluator, I want `True-Client-IP` to reach the pod in every pattern, so that the edge's client address survives each route.
9. As a PoC evaluator, I want the page to name the mesh identity that connected to the pod and explain what it means for that pattern, so that I know where the edge's client certificate ended.
10. As a PoC evaluator, I want to see sent headers beside received headers for every pattern, so that I can tell what each route changed.

### Pattern 2

11. As a PoC evaluator, I want Application Gateway to require a client certificate signed by the private CA, so that only the edge reaches the backend.
12. As a security reviewer, I want the connection from Application Gateway into the cluster encrypted with the server certificate verified, so that no hop is plaintext.
13. As a security reviewer, I want Application Gateway to present a client certificate to the cluster if the product supports it, and the gap recorded if it doesn't, so that the patterns' security is compared honestly.
14. As a security reviewer, I want the Istio internal ingress gateway reachable only on a private address, so that nothing in the cluster has a public IP.
15. As a security reviewer, I want the ingress gateway to accept pattern 2 traffic only from Application Gateway's subnet, so that other things in the network can't use that route.
16. As a security reviewer, I want the ingress gateway to connect to the pod over mesh mTLS, so that strict mTLS stays in force.

### Pattern 3

17. As a PoC evaluator, I want Application Gateway to send pattern 3 requests to API Management over its private endpoint, so that the route runs through APIM privately.
18. As a security reviewer, I want API Management's public network access disabled, so that it can't be called around Application Gateway.
19. As a security reviewer, I want API Management to reach the cluster through VNet integration, so that the backend call stays private.
20. As a security reviewer, I want API Management to present a client certificate to the ingress gateway, which requires it, so that only APIM can use that route.
21. As a security reviewer, I want API Management to verify the ingress gateway's certificate against the private CA, so that certificate validation is never switched off.
22. As a PoC evaluator, I want API Management to do only routing, header forwarding and backend authentication, so that the measurements show the cost of the hop itself.

### Deploying, proving and removing

23. As an operator, I want one deploy script to create all three patterns over a shared network, cluster, backend and certificate set, so that comparisons are like with like.
24. As an operator, I want one verify run to report pass or fail for each criterion in each pattern, so that I can prove all three at once.
25. As a security reviewer, I want verify to show that a request from an unlisted address is blocked at every origin gateway even with a valid certificate, so that source restriction is proved per pattern.
26. As a security reviewer, I want verify to show that API Management and the ingress gateway are unreachable from the internet, so that the private path is proved.
27. As an operator, I want teardown to remove everything added, including anything soft-deleted that would block redeployment, so that costs stop and I can start again.
28. As an operator, I want the deploy script to name the new billable resources before asking for confirmation, so that I know what I am agreeing to.
29. As an operator, I want to check vCPU quota and remaining credit before deploying, so that the subscription isn't exhausted or disabled part-way.
30. As an operator, I want the runbook to cover the new patterns and load testing, so that a colleague can repeat the work.
31. As a developer, I want the local path to imitate each pattern's forwarding behaviour, so that I can develop and regression-test without Azure.

### Measuring performance

32. As a PoC evaluator, I want a load generator that plays the edge and calls an origin gateway directly with the client certificate, so that the edge stand-in doesn't limit the figures.
33. As a security reviewer, I want the load generator admitted by a single fixed source address, so that the origin gateways stay closed to everyone else.
34. As a PoC evaluator, I want latency at 50, 200 and 500 requests per second as p50, p95 and p99, so that I can compare patterns at the same load.
35. As a PoC evaluator, I want a ramp to saturation reporting the maximum sustained rate and the limiting component, so that I know each pattern's ceiling.
36. As a PoC evaluator, I want reused connections compared with a new mTLS handshake per request, so that I see the cost of connection setup.
37. As a PoC evaluator, I want 1 KB and 100 KB responses from a dedicated endpoint, so that results don't depend on the HTML page.
38. As a PoC evaluator, I want a warm-up followed by three runs with the median reported, so that one unlucky run doesn't decide.
39. As a PoC evaluator, I want patterns loaded one at a time, so that they don't compete for the shared cluster.
40. As a PoC evaluator, I want error rates reported beside latency, so that fast failures don't look like good performance.
41. As a PoC evaluator, I want a short smoke mode, so that I can confirm the load path works before paying for a full run.
42. As a PoC evaluator, I want the raw load results and the capacity settings of the run kept, so that the README's figures can be checked.
43. As an operator, I want the load generator created on demand and removed by teardown, so that it doesn't bill when idle.

### Documenting

44. As a decision maker, I want the README to describe each pattern with its data flow, so that I can understand it without reading the code.
45. As a decision maker, I want pros and cons of each pattern, including every hop that lacks mutual TLS, so that I can weigh them.
46. As a decision maker, I want the measured results in one comparison table, so that I can see the differences at a glance.
47. As a decision maker, I want dated monthly list-price estimates in AUD for PoC and production-grade sizing, so that cost is part of the choice.
48. As a decision maker, I want a "when to choose which" recommendation, so that the PoC ends in a decision.
49. As a decision maker, I want the limits of the figures stated, so that I don't generalise them wrongly.

## Implementation Decisions

Respect ADRs 0001 (public origin gateway, private from there inwards), 0002 (the load generator bypasses the edge stand-in) and 0003 (APIM Standard v2). Use the terms in `GLOSSARY.md`.

### Shared environment

- One resource group, VNet, private AKS cluster, container-service and certificate set serve all three patterns. Existing deploy, verify and teardown scripts are extended, not duplicated.
- Pattern 1 keeps its behaviour and its existing checks.
- Region stays Australia East.

### Cluster

- The AKS Istio add-on's internal ingress gateway is enabled, with a private load balancer address. Pattern 1 does not use it.
- The ingress gateway serves pattern 2 and pattern 3 as separate TLS entries: pattern 3's requires a client certificate, pattern 2's does so only if Application Gateway can present one. Each admits only its intended caller.
- Ingress gateway to pod is mesh mTLS; `PeerAuthentication` stays `STRICT`.
- container-service and the ingress gateway run fixed replicas, enough not to be the bottleneck.

### Origin gateways of patterns 2 and 3

- Application Gateway `Standard_v2`, autoscaling from 2 capacity units, public frontend, client certificate required and verified against the private CA, server certificate from the private CA for a made-up hostname.
- Its subnet's NSG admits HTTPS only from the edge stand-in's possible outbound addresses and the load generator, plus the platform traffic Application Gateway requires.
- Whether patterns 2 and 3 share one Application Gateway or have one each is open to the implementer, provided each pattern can be measured on its own and their capacity settings match.
- Whether Application Gateway can present a client certificate to a backend is unconfirmed. Check current documentation first.

### API Management

- Standard v2, one unit, inbound private endpoint, public network access disabled, outbound VNet integration.
- Backend entity carries the private CA for validation and a client certificate. Documentation indicates v2 supports both; confirm the combination early.
- No subscription key, token validation, rate limiting or caching.

### Edge stand-in

- One app, configured with a target per ingress pattern. The pattern is chosen per request alongside the certificate test mode; pattern 1 is the default. It still calls only its configured targets.

### container-service

- Hop labels depend on the ingress pattern. The pattern is identified by something set inside the private path that a caller cannot override.
- The real forwarding chain of patterns 2 and 3 (including any ports Application Gateway adds) is observed in Azure and the labels and local imitation follow it. With fewer entries than expected, no labels are invented.
- A new lightweight endpoint returns a 1 KB or 100 KB response.

### Certificates

- The generation script adds server certificates for the new TLS endpoints and a client certificate for API Management. Reuse of an existing complete set must account for the new files.

### Load generation

- k6 on a temporary Linux VM with a static public IP, in its own VNet in Australia East, created and driven by script, removed by teardown.
- Per pattern: warm-up; 50, 200 and 500 requests per second; ramp to saturation; reused connections and a new handshake per request; 1 KB and 100 KB `GET`; three runs, median reported.
- Capacity: AGC scales itself; Application Gateway autoscales from 2; APIM 1 unit.

### Documentation

- The README gains the comparison; the runbook gains the new operations. The uncommitted README change present when this spec was written is the baseline and must not be lost.

## Testing Decisions

A good test asserts on observable behaviour: what a caller gets back, or whether a connection is accepted or refused. Two existing seams, no new ones.

### Seam 1: the local HTTP path

- Test client -> edge stand-in -> fake origin gateway -> container-service, as in the existing test project.
- The fake imitates each pattern's forwarding chain.
- Covers pattern selection, certificate test modes per pattern, hop labels per pattern and the payload endpoint.
- It proves nothing about real AGC, Application Gateway, APIM or Istio.

### Seam 2: the deployed environment

The verify script. Done when all of these pass:

1. For each pattern, a request through the edge stand-in succeeds and shows the full client chain.
2. For each pattern, the missing-certificate and rogue-CA modes are rejected and the valid mode succeeds.
3. For each pattern, a direct request from an unlisted address with a valid certificate is blocked.
4. A plaintext call to the pod from outside the mesh is refused.
5. API Management and the ingress gateway are not reachable from the internet, and nothing in the cluster has a public IP.
6. The whole environment deploys and tears down by script.

### Load testing

No test seam of its own. The smoke mode fails if any pattern returns errors or the load generator can't connect. The k6 scripts and result summarising are not unit tested; during the real run the summary is checked once against the raw output.

## Out of Scope

- WAF, DDoS protection
- Private-only Application Gateway frontends and Application Gateway for Containers private frontends
- APIM Premium v2 or classic tiers; APIM policies beyond routing, headers and backend authentication
- Measuring edge or internet latency, or the edge stand-in's performance
- `POST` or other methods in load tests
- Autoscaling of cluster workloads and tuning any pattern for maximum performance
- CI/CD, dashboards, alerting, certificate rotation, a real Akamai integration

## Further Notes

- The Azure subscription is a Visual Studio Professional one: likely a small monthly credit with a spending limit and low vCPU quotas. Check quota and current prices, show the estimate, confirm at least about US$30 of credit remains, and get the user's go-ahead before creating anything billable. Tear down after each session.
- The cost estimate given during design (US$2-3 per hour) was unverified.
