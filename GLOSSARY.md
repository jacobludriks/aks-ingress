# AKS ingress proofs of concept

Ways of publishing a service in a private AKS cluster to an edge provider, and how they compare.

## Language

**Ingress pattern**:
One complete route from the edge to the service in the cluster. Patterns are numbered and compared with each other.
_Avoid_: Ingress method, option, scenario

**Edge**:
The internet-facing provider in front of Azure, such as Akamai, that receives the user's request and connects to the origin.
_Avoid_: CDN

**Edge stand-in**:
The component of the proof of concept that behaves as the edge, since no real edge provider is available.
_Avoid_: Mock Akamai, fake edge

**Origin gateway**:
The first Azure component of an ingress pattern, the one the edge connects to. It is publicly addressable but admits only known callers.
_Avoid_: Front door (collides with Azure Front Door)

**Private path**:
Everything in an ingress pattern from the origin gateway inwards, none of which is reachable from the internet.
_Avoid_: Private networking

**Load generator**:
The component that plays the edge during performance tests, calling an origin gateway directly.
_Avoid_: Test client
