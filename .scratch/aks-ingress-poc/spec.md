# Spec: mTLS ingress to a private AKS cluster through Application Gateway for Containers

Status: ready-for-agent

## Problem Statement

I need to prove that a container in a private AKS cluster can be published to an edge provider such as Akamai with mutual TLS at every network hop I control: from the edge to Azure Application Gateway for Containers (AGC), and from AGC to the container through the AKS Istio service mesh add-on. I don't have Akamai available for the proof of concept, and I don't yet know whether these components work together in this arrangement, whether the origin can be restricted to the edge only, or what the container actually learns about the original client.

## Solution

A proof of concept that deploys and tears down by script:

- **container-service**: a .NET 10 HTTP service in a private AKS Standard cluster that renders an HTML page describing the client connection, including the route taken according to `X-Forwarded-For`.
- **AGC** with a public frontend, which verifies a client certificate, accepts traffic only from external-service's outbound IP addresses, and connects to container-service over Istio mTLS.
- **external-service**: a .NET 10 reverse proxy on Azure App Service with public networking that stands in for Akamai. I browse to it, it calls AGC with its client certificate, and it shows me what it sent next to what container-service saw. It also has test modes that demonstrate rejected certificates.

Request path:

```
browser -> external-service -> NSG -> AGC (frontend mTLS) -> Istio mTLS -> container-service sidecar -> container-service
```

## User Stories

### Seeing the connection

1. As a PoC evaluator, I want to browse to external-service over HTTPS without signing in, so that I can exercise the whole ingress path with only a browser.
2. As a PoC evaluator, I want the response from container-service shown as an HTML page, so that I can read the result without extra tooling.
3. As a PoC evaluator, I want to see the TCP peer address container-service observed, so that I understand what the pod sees at the network layer behind the sidecar.
4. As a PoC evaluator, I want the `X-Forwarded-For` chain broken into labelled hops, so that I can follow the route the connection took.
5. As a PoC evaluator, I want my own public IP identified in the chain, so that I can confirm the original client address survives the whole path.
6. As a PoC evaluator, I want the external-service outbound IP identified in the chain, so that I can confirm which address AGC saw.
7. As a PoC evaluator, I want entries that arrived from the browser itself marked as untrusted, so that I don't mistake spoofable values for verified hops.
8. As a PoC evaluator, I want to see `True-Client-IP`, so that I can confirm the Akamai-style client address header reaches the pod.
9. As a PoC evaluator, I want to see `X-Forwarded-Proto` and `X-Request-Id`, so that I can confirm what AGC adds and correlate a request with logs.
10. As a PoC evaluator, I want to see Istio's `X-Forwarded-Client-Cert`, so that I can confirm which mesh identity connected to the pod.
11. As a PoC evaluator, I want the page to state that the pod sees AGC's mesh identity and not external-service's client certificate, so that nobody misreads where the edge certificate terminates.
12. As a PoC evaluator, I want to see all raw request headers, so that I can diagnose anything the summary doesn't cover.
13. As a PoC evaluator, I want to see which pod served the request, so that I can tie the response to a workload in the cluster.
14. As a PoC evaluator, I want to see the headers external-service sent beside what container-service received, so that I can tell which hop changed what.

### Simulating the edge

15. As a PoC evaluator, I want external-service to append my browser's IP to `X-Forwarded-For`, so that it behaves like an edge proxy.
16. As a PoC evaluator, I want external-service to set `True-Client-IP` to my browser's IP, replacing any value I sent, so that the header can be trusted the way an Akamai one would be.
17. As a PoC evaluator, I want external-service to present its client certificate to AGC, so that the connection matches an edge provider connecting to an origin with mTLS.
18. As a PoC evaluator, I want external-service to validate AGC's server certificate against the private CA and the expected hostname, so that mTLS is verified in both directions.
19. As a PoC evaluator, I want a test mode that connects with the valid client certificate, so that I have a known-good baseline.
20. As a PoC evaluator, I want a test mode that connects with no client certificate, so that I can see AGC reject it.
21. As a PoC evaluator, I want a test mode that connects with a certificate from a rogue CA, so that I can see AGC reject an untrusted issuer.
22. As a PoC evaluator, I want each test mode to report the outcome (HTTP status or TLS failure) clearly, so that a rejection is distinguishable from an outage.
23. As a security reviewer, I want external-service to call only its configured AGC target, so that it can't be used as an open proxy.

### Security controls

24. As a security reviewer, I want AGC to require a client certificate signed by the private CA, so that only holders of such a certificate reach container-service.
25. As a security reviewer, I want AGC's public frontend reachable only from external-service's outbound IP addresses, so that the origin allowlisting an edge provider offers is mirrored.
26. As a security reviewer, I want a direct request from any other source IP to be blocked even with a valid client certificate, so that the two controls are shown to be independent.
27. As a security reviewer, I want the traffic from AGC to the pod encrypted and authenticated by Istio mTLS, so that no plaintext hop exists inside the VNet.
28. As a security reviewer, I want plaintext calls to the pod from outside the mesh refused, so that strict mTLS is demonstrated.
29. As a security reviewer, I want the cluster's API server to be private and nothing in the cluster to have a public IP of its own, so that AGC is the only way in.
30. As a security reviewer, I want external-service to read its certificates from Key Vault using its managed identity, so that private keys aren't stored in code or deployment packages.
31. As a security reviewer, I want certificates and private keys excluded from source control, so that nothing sensitive is committed.
32. As an operator, I want an optional deploy parameter that limits access to external-service to my IP, so that I can close it down when I'm not demonstrating.

### Deploying and operating

33. As an operator, I want all Azure resources defined in Bicep, so that the environment is reproducible without a state backend.
34. As an operator, I want all cluster resources for the PoC packaged with Helm, so that they install and uninstall as a unit.
35. As an operator, I want a script that generates the private CA, the AGC server certificate, the external-service client certificate and a rogue client certificate, so that I need no domain or public CA.
36. As an operator, I want one scripted deployment from an empty resource group to a working path, so that I can recreate the PoC on demand.
37. As an operator, I want to run the deployment from my machine against the private cluster with `az aks command invoke`, so that I need no jumpbox, Bastion or VPN.
38. As an operator, I want container-service images built with `az acr build`, so that I don't need Docker.
39. As an operator, I want the deploy script to show which subscription it targets and ask me to confirm, so that billable resources aren't created in the wrong place.
40. As an operator, I want the NSG allowlist derived from external-service's current outbound IP list on every deployment, so that a tier or platform change is picked up by redeploying.
41. As an operator, I want a verify script that checks every "done" criterion and reports pass or fail for each, so that I can prove the PoC in one run.
42. As an operator, I want a teardown script that removes everything, including role assignments and soft-deleted leftovers that would block redeployment, so that costs stop and I can start again.
43. As an operator, I want a runbook covering prerequisites, deployment, verification, teardown and troubleshooting, so that a colleague can run the PoC without me.
44. As a developer, I want to run the path from external-service to container-service locally against a stand-in for AGC, so that I can develop and regression-test without Azure.
45. As a team member, I want the accepted limitations written down, so that nobody treats the PoC as a production design.

## Implementation Decisions

### Platform and network

- Azure region is Australia East, in an existing subscription, with a new VNet. No hub peering, firewall or private endpoints.
- AKS Standard with a private API server, the AKS Istio service mesh add-on (revision based on Istio 1.24 or later, sidecar mode), Azure CNI Overlay, and one system node pool of two `Standard_D4s_v5` nodes.
- Cluster egress goes through a NAT gateway. No outbound deny rules are added.
- The container registry is public with authentication.
- AGC needs its own delegated subnet of at least /24.

### AGC

- "Bring your own" model: Bicep creates the AGC resource, public frontend and subnet association, and the identity the ALB Controller needs.
- ALB Controller and the ALB Controller Service Mesh Extension are installed by Helm at pinned, matching versions. The AKS-managed ALB Controller add-on is not used.
- Routing uses the Gateway API (the mesh integration doesn't support the Ingress API): a Gateway with an HTTPS listener that terminates TLS, an HTTPRoute to container-service, and a FrontendTLSPolicy that verifies client certificates against the private CA.
- The namespace for container-service is enrolled in the mesh using the add-on's revision label, with a PeerAuthentication in `STRICT` mode. AGC reaches the sidecar directly through the mesh integration; there is no Istio ingress gateway.

### Source restriction

- An NSG on the AGC association subnet allows inbound HTTPS from external-service's default outbound IP addresses (the full possible set, not only those currently in use), allows the `AzureLoadBalancer` tag, and denies other inbound traffic.
- external-service has no VNet integration and no dedicated outbound IP.

### Certificates

- A script generates a private CA, a server certificate for a made-up hostname, a client certificate for external-service, and a rogue CA with its own client certificate.
- external-service connects to the AGC-generated FQDN while using the made-up hostname for SNI and `Host`, and trusts only the private CA for that connection.
- external-service's client certificate, the rogue client certificate and the CA certificate live in a Key Vault with public network access, protected by RBAC and the app's managed identity.
- AGC's server certificate and the CA certificate are Kubernetes Secrets created by the deploy script. The cluster has no Key Vault dependency or CSI driver.

### container-service

- .NET 10, one HTML page showing: TCP peer address; `X-Forwarded-For` as labelled hops; `True-Client-IP`; `X-Forwarded-Proto`; `X-Request-Id`; `X-Forwarded-Client-Cert`; all raw headers; pod name.
- Hops are labelled from the right: the rightmost entry was appended by AGC (the external-service outbound address), the one before it was appended by external-service (the end user), and anything further left was supplied by the client and is untrusted. With fewer entries than expected, the page must not invent labels.
- All header values are HTML-encoded.
- Plain HTTP inside the pod; TLS to the pod is the sidecar's job.
- Image built with `az acr build`.

### external-service

- .NET 10, deployed as published code to Linux App Service `B1`.
- Open to the internet without sign-in, HTTPS only, with an optional deploy parameter restricting access to the operator's IP.
- Acts as a reverse proxy to one configured AGC target. Appends the end user's IP to `X-Forwarded-For` and overwrites `True-Client-IP`. The App Service front end already supplies the browser address in `X-Forwarded-For`, possibly with a port, so the service must not add the same hop twice.
- Shows what it sent next to the page returned by container-service.
- Offers three selectable test modes: valid client certificate, no client certificate, rogue-CA client certificate. Each reports what happened.

### Tooling and delivery

- Bicep for Azure, Helm for the cluster, PowerShell for orchestration: certificate generation, deploy, verify and teardown.
- Helm and kubectl operations against the cluster run through `az aks command invoke`.
- The deploy script confirms the target subscription before creating anything.
- A runbook is part of the deliverable.

## Testing Decisions

A good test here asserts on observable behaviour: what a caller gets back from external-service, or whether a connection is accepted or refused. It doesn't assert on internal classes or on how headers are parsed.

Two seams, agreed with the user:

### Seam 1: the local HTTP path

- One test project runs both .NET services on real local ports with a fake AGC between them: test client -> external-service -> fake AGC -> container-service.
- The fake AGC serves TLS, requires a client certificate from a CA generated during the test run, appends to `X-Forwarded-For`, adds the forwarding headers AGC adds, and forwards to container-service.
- Assertions are made on the HTML returned by external-service: labelled hops, `True-Client-IP` handling including a spoofed incoming value, HTML encoding of hostile header values, short or empty forwarding chains, and the outcome of each of the three test modes.
- No unit tests of internal classes.
- The fake AGC proves nothing about real AGC or Istio behaviour.

### Seam 2: the deployed environment

A PowerShell verify script, which is the proof of the PoC. The PoC is done when all of these pass:

1. A request through external-service succeeds and shows the full client chain.
2. The missing-certificate and rogue-CA test modes are rejected by AGC, while the valid mode succeeds.
3. A request made from the operator's machine straight to AGC with a valid client certificate is blocked.
4. A plaintext call to the container-service pod from a temporary pod outside the mesh is refused.
5. The whole environment deploys and tears down by script.

Bicep and the Helm chart get build and lint checks only.

Prior art: none. The repository has no code or tests yet.

## Out of Scope

- WAF, DDoS protection
- Autoscaling and high availability beyond defaults
- Observability dashboards and alerting
- CI/CD pipelines
- Certificate rotation, revocation and a production PKI
- Custom domain and publicly trusted certificates
- Azure Firewall, forced tunnelling, hub-and-spoke networking
- Private endpoints, AGC private frontends, App Service VNet integration or a dedicated outbound IP
- Istio ingress gateway and ambient mode
- User authentication on either service
- A real Akamai integration

## Further Notes

### Accepted limitations

- App Service default outbound IP addresses are shared with other Azure tenants, so the NSG only narrows exposure. mTLS is the real authentication.
- external-service is open, so anyone who finds it can send requests through it to container-service.
- The pod can't see external-service's client certificate; it terminates at AGC. No documentation was found that AGC forwards client certificate details to the backend.

### Risk to test first

The documentation doesn't confirm which source IP the association-subnet NSG sees for App Service traffic to a public AGC frontend in the same region. Test this as soon as both ends exist. If the allowlist doesn't behave as expected, go back to the user before changing the design.

### Things to confirm during implementation

- NSG inbound rules on ports 80 and 443 are only enforced for AGC associations created on or after 23 April 2026. A new deployment qualifies.
- The current matching versions of the ALB Controller and Service Mesh Extension charts, and their compatibility with the Istio add-on revision available in the region. The documentation showed extension version 1.13.1.
- How AGC signals a missing or untrusted client certificate (TLS failure or HTTP status). The test modes and verify script should match observed behaviour.

### Operator machine

At the time of writing it had `az`, `git` and the .NET 10 SDK, but no Helm, kubectl, Docker or `openssl` on the path, and `az` was not logged in. Scripts should not assume tools beyond these without listing them as prerequisites. Linting the Helm chart locally needs Helm. Deployment to Azure waits until the user has run `az login` and confirmed the subscription.

### Documentation consulted

- https://learn.microsoft.com/en-us/azure/application-gateway/for-containers/service-mesh-integration
- https://learn.microsoft.com/en-us/azure/application-gateway/for-containers/how-to-frontend-mtls-gateway-api
- https://learn.microsoft.com/en-us/azure/application-gateway/for-containers/application-gateway-for-containers-components
- https://learn.microsoft.com/en-us/azure/app-service/overview-inbound-outbound-ips
