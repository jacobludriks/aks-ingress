# 03: container-service running in the private mesh

**What to build:** From the operator's machine, one script creates the network, NAT gateway egress, public container registry and private AKS cluster with the Istio add-on, builds the container-service image, and installs it into the mesh with strict mTLS. A verify script shows that a plaintext call from outside the mesh is refused, and a teardown script removes what was created.

Needs the user to run `az login` and confirm the subscription before anything billable is created.

**Blocked by:** 01 (Local path shows the client connection)

**Status:** ready-for-agent

- [ ] Azure resources are defined in Bicep, matching the platform and network decisions in the spec
- [ ] The deploy script shows the target subscription and asks for confirmation before creating anything
- [ ] The image is built with `az acr build`
- [ ] container-service is installed with Helm into a namespace enrolled with the add-on's revision label, with `PeerAuthentication` in `STRICT` mode
- [ ] All cluster operations run through `az aks command invoke`
- [ ] The cluster API server is private and nothing in the cluster has a public IP of its own
- [ ] The verify script reports pass or fail for: pod running with its sidecar, and a plaintext call from a temporary pod outside the mesh refused
- [ ] The teardown script removes everything created, including role assignments
- [ ] Bicep builds and the Helm chart lints cleanly; any tool this needs beyond `az`, `git` and the .NET SDK is listed as a prerequisite
