# Load test, smoke, 2026-12-04T01:14:01.6910703Z

Commit 9781aea-dirty, australiaeast. Load generator Standard_D4s_v5 with k6 2.4.0, HTTP/1.1.
Cluster: Kubernetes 1.36.5, asm-1-30, nodes 2 x Standard_D4s_v5.
Latency is of successful requests, in milliseconds, including the wait for a connection and its setup.

## Pattern 1: edge -> Application Gateway for Containers -> pod

Status: done

Capacity: applicationGatewayForContainers: scales itself; it has no capacity setting. Replicas: container-service/container-service x 1. Container resources are in summary.json.

### Smoke

| Payload | Connections | Rate/s | Succeeded | Error rate | p50 | p99 | Passed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 10 | 101 | 0% | 2.96 | 16.31 | yes |
| 1kb | new | 10 | 101 | 0% | 9.7 | 17.69 | yes |
| 100kb | reused | 10 | 101 | 0% | 5.59 | 16.93 | yes |
| 100kb | new | 10 | 100 | 0% | 12.32 | 25.4 | yes |

## Pattern 2: edge -> Application Gateway -> Istio ingress gateway -> pod

Status: done

Capacity: applicationGatewaySku: Standard_v2; autoscaleMinInstances: 2; autoscaleMaxInstances: 10. Replicas: container-service/container-service x 1, aks-istio-ingress/aks-istio-ingressgateway-internal-asm-1-30 x 2. Container resources are in summary.json.

### Smoke

| Payload | Connections | Rate/s | Succeeded | Error rate | p50 | p99 | Passed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 10 | 100 | 0% | 3.05 | 15.82 | yes |
| 1kb | new | 10 | 101 | 0% | 9.26 | 20.42 | yes |
| 100kb | reused | 10 | 101 | 0% | 5.37 | 19.58 | yes |
| 100kb | new | 10 | 101 | 0% | 11.43 | 18.96 | yes |
