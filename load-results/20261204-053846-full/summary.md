# Load test, full, 2026-12-04T05:40:39.5361005Z

Commit 6efeda4, australiaeast. Load generator Standard_D8s_v5 with k6 2.4.0, HTTP/1.1.
Cluster: Kubernetes 1.36.5, asm-1-30, nodes 2 x Standard_D4s_v5.
Latency is of successful requests, in milliseconds, including the wait for a connection and its setup.
Medians of 3 runs of 15 s per rate. A step is sustained with at most 1.00% errors, at least 95.00% of the rate and p99 up to 1000 ms.

## Pattern 1: edge -> Application Gateway for Containers -> pod

Status: done

Capacity: applicationGatewayForContainers: scales itself; it has no capacity setting. Replicas: container-service/container-service x 1. Container resources are in summary.json.

### Smoke

| Payload | Connections | Rate/s | Succeeded | Error rate | p50 | p99 | Passed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 10 | 101 | 0% | 3.77 | 15.42 | yes |
| 1kb | new | 10 | 101 | 0% | 9.48 | 17.12 | yes |
| 100kb | reused | 10 | 100 | 0% | 6.95 | 20.82 | yes |
| 100kb | new | 10 | 100 | 0% | 13.03 | 18.07 | yes |

### Latency at fixed rates

| Payload | Connections | Rate/s | Achieved/s | Error rate | p50 | p95 | p99 | TLS handshake p50 | Sustained in |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 50 | 50.1 | 0% | 3.02 | 4.09 | 10.15 | - | 3 of 3 runs |
| 1kb | reused | 200 | 200.1 | 0% | 2.12 | 3.91 | 9.49 | - | 3 of 3 runs |
| 1kb | reused | 500 | 500.1 | 0% | 1.98 | 3.39 | 10.27 | - | 3 of 3 runs |
| 1kb | new | 50 | 50.1 | 0% | 8.89 | 13.6 | 18.14 | 4.38 | 3 of 3 runs |
| 1kb | new | 200 | 200.1 | 0% | 8.38 | 13.71 | 18.84 | 4.09 | 3 of 3 runs |
| 1kb | new | 500 | 500 | 0% | 9.06 | 17.62 | 22.93 | 4.62 | 3 of 3 runs |
| 100kb | reused | 50 | 50.1 | 0% | 4.44 | 6.29 | 12.82 | - | 3 of 3 runs |
| 100kb | reused | 200 | 200.1 | 0% | 3.6 | 5.67 | 12.85 | - | 3 of 3 runs |
| 100kb | reused | 500 | 500.1 | 0% | 3.46 | 5.62 | 13.58 | - | 3 of 3 runs |
| 100kb | new | 50 | 50.1 | 0% | 11.34 | 15.66 | 20.82 | 4.29 | 3 of 3 runs |
| 100kb | new | 200 | 200 | 0% | 11.25 | 17.26 | 23.78 | 4.08 | 3 of 3 runs |
| 100kb | new | 500 | 500 | 0% | 11.9 | 18.95 | 24.77 | 4.52 | 3 of 3 runs |

### Saturation

| Payload | Connections | Max sustained/s | Mbit/s of payload | Limiting component (inferred) | Runs agreeing |
| --- | --- | --- | --- | --- | --- |
| 1kb | reused | 8000 | 65.5 | not determined: no cluster sample during the failing step | 2 of 3 |
| 1kb | new | 2000 | 16.4 | load generator CPU (the pattern may sustain more) | 2 of 3 |
| 100kb | reused | 5000 | 4096 | origin gateway or network, by elimination | 2 of 3 |
| 100kb | new | 2000 | 1638.4 | load generator CPU (the pattern may sustain more) | 2 of 3 |

- 1kb, reused, run 1: 10000/s not sustained (achieved 8985.6/s, errors 0%, p99 408.39 ms); load generator CPU 43%
- 1kb, reused, run 2: 10000/s not sustained (achieved 9016.2/s, errors 0%, p99 345.59 ms); load generator CPU 41%
- 1kb, reused, run 3: 10000/s not sustained (achieved 9134/s, errors 0%, p99 290.86 ms); load generator CPU 41%; busiest node 50%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 739m
- 1kb, new, run 1: 3000/s not sustained (achieved 2086.1/s, errors 0%, p99 1988.23 ms); load generator CPU 88%
- 1kb, new, run 2: 1500/s not sustained (achieved 1346.4/s, errors 6.165%, p99 36.8 ms); load generator CPU 58%; busiest node 16%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 201m
- 1kb, new, run 3: 3000/s not sustained (achieved 2419.2/s, errors 0%, p99 631.81 ms); load generator CPU 99%
- 100kb, reused, run 1: 6000/s not sustained (achieved 4726.9/s, errors 0%, p99 688.46 ms); load generator CPU 58%
- 100kb, reused, run 2: 6000/s not sustained (achieved 4895.1/s, errors 0.041%, p99 583.41 ms); load generator CPU 60%; busiest node 65%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 1106m
- 100kb, reused, run 3: 6000/s not sustained (achieved 4861.7/s, errors 0.041%, p99 559.24 ms); load generator CPU 59%; busiest node 66%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 1296m
- 100kb, new, run 1: 1500/s not sustained (achieved 1500.1/s, errors 0%, p99 1381.55 ms); load generator CPU 71%; busiest node 11%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 157m
- 100kb, new, run 2: 3000/s not sustained (achieved 2062.6/s, errors 0%, p99 767.57 ms); load generator CPU 99%
- 100kb, new, run 3: 3000/s not sustained (achieved 2051.5/s, errors 0%, p99 961.84 ms); load generator CPU 99%

## Pattern 2: edge -> Application Gateway -> Istio ingress gateway -> pod

Status: done

Capacity: applicationGatewaySku: Standard_v2; autoscaleMinInstances: 2; autoscaleMaxInstances: 10. Replicas: container-service/container-service x 1, aks-istio-ingress/aks-istio-ingressgateway-internal-asm-1-30 x 2. Container resources are in summary.json.

### Smoke

| Payload | Connections | Rate/s | Succeeded | Error rate | p50 | p99 | Passed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 10 | 101 | 0% | 3.37 | 14.19 | yes |
| 1kb | new | 10 | 101 | 0% | 9.72 | 16.78 | yes |
| 100kb | reused | 10 | 101 | 0% | 5.87 | 17.77 | yes |
| 100kb | new | 10 | 100 | 0% | 12 | 16.4 | yes |

### Latency at fixed rates

| Payload | Connections | Rate/s | Achieved/s | Error rate | p50 | p95 | p99 | TLS handshake p50 | Sustained in |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 50 | 50 | 0% | 2.8 | 3.72 | 9.72 | - | 3 of 3 runs |
| 1kb | reused | 200 | 200.1 | 0% | 1.9 | 3.13 | 8.94 | - | 3 of 3 runs |
| 1kb | reused | 500 | 500.1 | 0% | 2.19 | 3.26 | 10.45 | - | 3 of 3 runs |
| 1kb | new | 50 | 50.1 | 0% | 8.83 | 13.93 | 18.12 | 3.86 | 3 of 3 runs |
| 1kb | new | 200 | 200.1 | 0% | 8.14 | 14.62 | 17.71 | 3.41 | 3 of 3 runs |
| 1kb | new | 500 | 500.1 | 0% | 8.31 | 16.12 | 21.83 | 3.54 | 3 of 3 runs |
| 100kb | reused | 50 | 50 | 0% | 4.24 | 5.47 | 11.59 | - | 3 of 3 runs |
| 100kb | reused | 200 | 200.1 | 0% | 3.08 | 4.7 | 11.27 | - | 3 of 3 runs |
| 100kb | reused | 500 | 500.1 | 0% | 2.86 | 4.64 | 11.33 | - | 3 of 3 runs |
| 100kb | new | 50 | 50.1 | 0% | 10.94 | 15.36 | 20.07 | 3.74 | 3 of 3 runs |
| 100kb | new | 200 | 200.1 | 0% | 10.35 | 16.07 | 19.9 | 3.42 | 3 of 3 runs |
| 100kb | new | 500 | 500.1 | 0% | 10.41 | 18.8 | 23.96 | 3.58 | 3 of 3 runs |

### Saturation

| Payload | Connections | Max sustained/s | Mbit/s of payload | Limiting component (inferred) | Runs agreeing |
| --- | --- | --- | --- | --- | --- |
| 1kb | reused | 4000 | 32.8 | origin gateway or network, by elimination | 3 of 3 |
| 1kb | new | 2000 | 16.4 | load generator CPU (the pattern may sustain more) | 2 of 3 |
| 100kb | reused | 2000 | 1638.4 | origin gateway or network, by elimination | 3 of 3 |
| 100kb | new | 2000 | 1638.4 | load generator CPU (the pattern may sustain more) | 2 of 3 |

- 1kb, reused, run 1: 4000/s not sustained (achieved 3702.7/s, errors 0%, p99 2672.44 ms); load generator CPU 29%; busiest node 57%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 536m
- 1kb, reused, run 2: 5000/s not sustained (achieved 4228.5/s, errors 0%, p99 1093.56 ms); load generator CPU 30%; busiest node 37%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 412m
- 1kb, reused, run 3: 5000/s not sustained (achieved 4277.1/s, errors 0%, p99 1144.1 ms); load generator CPU 30%; busiest node 48%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 470m
- 1kb, new, run 1: 1500/s not sustained (achieved 1351.9/s, errors 0%, p99 3343.07 ms); load generator CPU 54%; busiest node 27%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 223m
- 1kb, new, run 2: 3000/s not sustained (achieved 2341.9/s, errors 0%, p99 698.1 ms); load generator CPU 99%
- 1kb, new, run 3: 3000/s not sustained (achieved 2278.3/s, errors 0%, p99 1323.71 ms); load generator CPU 99%
- 100kb, reused, run 1: 3000/s not sustained (achieved 2386/s, errors 1.029%, p99 1325.99 ms); load generator CPU 41%; busiest node 41%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 324m
- 100kb, reused, run 2: 3000/s not sustained (achieved 2563.7/s, errors 0%, p99 1215.6 ms); load generator CPU 41%; busiest node 28%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 296m
- 100kb, reused, run 3: 3000/s not sustained (achieved 2533.5/s, errors 0%, p99 1261.45 ms); load generator CPU 41%; busiest node 38%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 391m
- 100kb, new, run 1: 1500/s not sustained (achieved 1075.2/s, errors 0%, p99 3537.76 ms); load generator CPU 55%; busiest node 17%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 194m
- 100kb, new, run 2: 3000/s not sustained (achieved 2031.4/s, errors 0%, p99 1132.06 ms); load generator CPU 99%
- 100kb, new, run 3: 3000/s not sustained (achieved 2020.7/s, errors 0%, p99 860.76 ms); load generator CPU 99%

## Pattern 3: edge -> Application Gateway -> API Management -> Istio ingress gateway -> pod

Status: done

Capacity: applicationGatewaySku: Standard_v2; autoscaleMinInstances: 2; autoscaleMaxInstances: 10; apiManagementSku: StandardV2; apiManagementUnits: 1. Replicas: container-service/container-service x 1, aks-istio-ingress/aks-istio-ingressgateway-internal-asm-1-30 x 2. Container resources are in summary.json.

### Smoke

| Payload | Connections | Rate/s | Succeeded | Error rate | p50 | p99 | Passed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 10 | 101 | 0% | 9.77 | 75.64 | yes |
| 1kb | new | 10 | 101 | 0% | 16.74 | 91.47 | yes |
| 100kb | reused | 10 | 101 | 0% | 12.8 | 123.22 | yes |
| 100kb | new | 10 | 100 | 0% | 19.76 | 124.84 | yes |

### Latency at fixed rates

| Payload | Connections | Rate/s | Achieved/s | Error rate | p50 | p95 | p99 | TLS handshake p50 | Sustained in |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 50 | 50 | 0% | 7.82 | 58.55 | 116.84 | - | 3 of 3 runs |
| 1kb | reused | 200 | 200.1 | 0% | 6.69 | 45.8 | 88.05 | - | 3 of 3 runs |
| 1kb | reused | 500 | 500.1 | 0% | 6.32 | 48.42 | 92.46 | - | 3 of 3 runs |
| 1kb | new | 50 | 50.1 | 0% | 16.6 | 76.84 | 128.8 | 3.77 | 3 of 3 runs |
| 1kb | new | 200 | 200.1 | 0% | 14.6 | 65.2 | 116.86 | 3.36 | 3 of 3 runs |
| 1kb | new | 500 | 500.1 | 0% | 14.93 | 62.2 | 106.48 | 3.61 | 2 of 3 runs |
| 100kb | reused | 50 | 50 | 0% | 11.47 | 79.09 | 138.76 | - | 3 of 3 runs |
| 100kb | reused | 200 | 200.1 | 0% | 10.09 | 62.96 | 111.87 | - | 3 of 3 runs |
| 100kb | reused | 500 | 500 | 0% | 10.06 | 74.74 | 127.39 | - | 3 of 3 runs |
| 100kb | new | 50 | 50.1 | 0% | 19.21 | 67.91 | 144.27 | 3.71 | 3 of 3 runs |
| 100kb | new | 200 | 200 | 0% | 18.72 | 78.82 | 140.76 | 3.39 | 3 of 3 runs |
| 100kb | new | 500 | 500.1 | 0% | 18.66 | 74.62 | 127.78 | 3.68 | 3 of 3 runs |

### Saturation

| Payload | Connections | Max sustained/s | Mbit/s of payload | Limiting component (inferred) | Runs agreeing |
| --- | --- | --- | --- | --- | --- |
| 1kb | reused | 2000 | 16.4 | origin gateway or network, by elimination | 3 of 3 |
| 1kb | new | 1500 | 12.3 | origin gateway or network, by elimination | 3 of 3 |
| 100kb | reused | 1000 | 819.2 | origin gateway or network, by elimination | 3 of 3 |
| 100kb | new | 1000 | 819.2 | origin gateway or network, by elimination | 3 of 3 |

- 1kb, reused, run 1: 2000/s not sustained (achieved 1732.9/s, errors 0%, p99 4744.27 ms); load generator CPU 23%; busiest node 31%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 268m
- 1kb, reused, run 2: 3000/s not sustained (achieved 2540.1/s, errors 0%, p99 1818.38 ms); load generator CPU 26%; busiest node 38%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 329m
- 1kb, reused, run 3: 3000/s not sustained (achieved 2520.9/s, errors 0%, p99 1851.47 ms); load generator CPU 27%; busiest node 30%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 281m
- 1kb, new, run 1: 2000/s not sustained (achieved 2000.1/s, errors 0%, p99 2182.08 ms); load generator CPU 84%; busiest node 25%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 207m
- 1kb, new, run 2: 2000/s not sustained (achieved 1169.3/s, errors 8.177%, p99 9755.28 ms); load generator CPU 78%; busiest node 25%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 290m
- 1kb, new, run 3: 2000/s not sustained (achieved 1032.8/s, errors 0%, p99 5027.08 ms); load generator CPU 53%; busiest node 29%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 288m
- 100kb, reused, run 1: 1500/s not sustained (achieved 1497/s, errors 0%, p99 1236.71 ms); load generator CPU 20%; busiest node 26%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 244m
- 100kb, reused, run 2: 2000/s not sustained (achieved 1465.5/s, errors 0%, p99 3499.36 ms); load generator CPU 33%; busiest node 49%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 461m
- 100kb, reused, run 3: 1500/s not sustained (achieved 785.7/s, errors 20.322%, p99 9813.42 ms); load generator CPU 26%; busiest node 32%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 302m
- 100kb, new, run 1: 2000/s not sustained (achieved 926.5/s, errors 0%, p99 6809.75 ms); load generator CPU 65%; busiest node 28%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 233m
- 100kb, new, run 2: 1500/s not sustained (achieved 1500.1/s, errors 0%, p99 2718.2 ms); load generator CPU 71%; busiest node 40%; busiest container container-service/container-service-6894768c5f-dnflc/istio-proxy 366m
- 100kb, new, run 3: 1500/s not sustained (achieved 1403.1/s, errors 0%, p99 8219.53 ms); load generator CPU 70%; busiest node 38%; busiest container container-service/container-service-6894768c5f-dnflc/container-service 382m
