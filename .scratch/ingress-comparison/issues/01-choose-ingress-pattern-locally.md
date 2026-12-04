# 01: Choose an ingress pattern on the local path

**What to build:** On the edge stand-in's page I can choose ingress pattern 1, 2 or 3. The response says which pattern served it, the certificate test modes work for each, and the `X-Forwarded-For` hops are labelled correctly for that pattern. It all runs locally against a fake origin gateway that imitates each pattern's forwarding chain. See the spec beside this ticket.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] The edge stand-in takes a target per ingress pattern and calls only configured targets
- [x] The page offers a pattern choice beside the certificate test modes; pattern 1 is the default and existing links behave as before
- [x] An unknown pattern, or one with no configured target, is refused with a clear message
- [x] The returned page names the pattern that served it
- [x] Hop labels follow each pattern's chain; client-supplied entries stay untrusted; short chains get no invented labels
- [x] A caller cannot override which pattern's labels are applied
- [x] The note about the mesh identity at the pod reads correctly for each pattern
- [x] Local path tests cover the above, and the deployed pattern 1 configuration still works without new required settings

## Comments

Done on the local path only; nothing was run in Azure.

- Settings of external-service: `Pattern2__Address` and `Pattern2__Hostname`, `Pattern3__Address` and
  `Pattern3__Hostname`. Each pair is optional, but half a pair or a non-https address stops startup.
  All patterns use the `Agc__` certificates and timeout. Query parameter: `ingress-pattern=1|2|3`.
- container-service learns the pattern from the request header `X-Ingress-Pattern` (`1`, `2`, `3`).
  The private path must **set** it, replacing any caller's value: for patterns 2 and 3 that belongs on
  the Istio ingress gateway's route of each TLS entry (for example `VirtualService`
  `headers.request.set`). An absent header means pattern 1; any other value gets no hop labels.
- Pattern 1: the chart's `HTTPRoute` now sets the header with a `RequestHeaderModifier` filter, and
  `verify.ps1` claims pattern 3 from the browser and expects pattern 1. Neither has run against Azure,
  and `lint.ps1` was not run (no Helm on this machine). Until the chart is redeployed, a caller can
  choose pattern 1's labels with that header.
- Assumed chains, rightmost first, to be checked against Azure (`ForwardingChain.cs`,
  `FakeOriginGateway.cs`, `Labels.cs`): pattern 2 is Application Gateway's address (appended by the
  ingress gateway), the edge stand-in with a port (appended by Application Gateway), the end user.
  Pattern 3 has API Management's address (appended by the ingress gateway), then Application
  Gateway's (appended by API Management), then the same two.
- The identity notes (`IngressPattern.cs` in container-service) claim no client certificate from
  Application Gateway to the cluster in either pattern. Revisit pattern 2's if it presents one.
