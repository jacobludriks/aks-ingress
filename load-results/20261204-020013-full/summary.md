# Load test, full, 2026-12-04T02:02:05.0280168Z

Commit dfae44d, australiaeast. Load generator Standard_D4s_v5 with k6 2.4.0, HTTP/1.1.
Cluster: Kubernetes 1.36.5, asm-1-30, nodes 2 x Standard_D4s_v5.
Latency is of successful requests, in milliseconds, including the wait for a connection and its setup.
Medians of 3 runs of 15 s per rate. A step is sustained with at most 1.00% errors, at least 95.00% of the rate and p99 up to 1000 ms.

## Pattern 1: edge -> Application Gateway for Containers -> pod

Status: done

Capacity: applicationGatewayForContainers: scales itself; it has no capacity setting. Replicas: container-service/container-service x 1. Container resources are in summary.json.

### Smoke

| Payload | Connections | Rate/s | Succeeded | Error rate | p50 | p99 | Passed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 10 | 101 | 0% | 2.91 | 12.05 | yes |
| 1kb | new | 10 | 100 | 0% | 10.85 | 17.17 | yes |
| 100kb | reused | 10 | 100 | 0% | 6.35 | 16.65 | yes |
| 100kb | new | 10 | 101 | 0% | 13.47 | 19.67 | yes |

### Latency at fixed rates

| Payload | Connections | Rate/s | Achieved/s | Error rate | p50 | p95 | p99 | TLS handshake p50 | Sustained in |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1kb | reused | 50 | 50.1 | 0% | 2.61 | 3.65 | 9.53 | - | 3 of 3 runs |
| 1kb | reused | 200 | 200.1 | 0% | 2.36 | 3.25 | 10.05 | - | 3 of 3 runs |
| 1kb | reused | 500 | 500.1 | 0% | 2.34 | 3.05 | 11.66 | - | 3 of 3 runs |
| 1kb | new | 50 | 50 | 0% | 9.55 | 13.58 | 17.96 | 4.54 | 3 of 3 runs |
| 1kb | new | 200 | 200.1 | 0% | 9.33 | 13.8 | 18.41 | 4.46 | 3 of 3 runs |
| 1kb | new | 500 | 500.1 | 0% | 10.86 | 17.85 | 22.34 | 5.41 | 3 of 3 runs |
| 100kb | reused | 50 | 50.1 | 0% | 4.77 | 6.66 | 13.27 | - | 3 of 3 runs |
| 100kb | reused | 200 | 200.1 | 0% | 4.48 | 5.93 | 13.78 | - | 3 of 3 runs |
| 100kb | reused | 500 | 500.1 | 0% | 4.52 | 6.01 | 15.28 | - | 3 of 3 runs |
| 100kb | new | 50 | 50 | 0% | 12.59 | 17.15 | 20.75 | 4.48 | 3 of 3 runs |
| 100kb | new | 200 | 200.1 | 0% | 12.92 | 17.3 | 22.08 | 4.54 | 3 of 3 runs |
| 100kb | new | 500 | 500 | 0% | 14.56 | 22.62 | 28.81 | 5.58 | 3 of 3 runs |

### Saturation

| Payload | Connections | Max sustained/s | Mbit/s of payload | Limiting component (inferred) | Runs agreeing |
| --- | --- | --- | --- | --- | --- |
| 1kb | reused | 8000 | 65.5 | origin gateway or network, by elimination | 2 of 3 |
| 1kb | new | 1000 | 8.2 | load generator CPU (the pattern may sustain more) | 3 of 3 |
| 100kb | reused | 4000 | 3276.8 | origin gateway or network, by elimination | 3 of 3 |
| 100kb | new | 1000 | 819.2 | load generator CPU (the pattern may sustain more) | 3 of 3 |

- 1kb, reused, run 1: 10000/s not sustained (achieved 8890.9/s, errors 0%, p99 275.83 ms); load generator CPU 63%
- 1kb, reused, run 2: 10000/s not sustained (achieved 8822.1/s, errors 0%, p99 351.85 ms); load generator CPU 62%; busiest node 43%; busiest container container-service/container-service-6d59bf578-nspsq/container-service 674m
- 1kb, reused, run 3: 10000/s not sustained (achieved 8627.1/s, errors 0%, p99 355.48 ms); load generator CPU 65%; busiest node 61%; busiest container container-service/container-service-6d59bf578-nspsq/istio-proxy 1123m
- 1kb, new, run 1: 1500/s not sustained (achieved 1257/s, errors 0%, p99 848.54 ms); load generator CPU 100%
- 1kb, new, run 2: 1500/s not sustained (achieved 1252.5/s, errors 0%, p99 843.2 ms); load generator CPU 99%
- 1kb, new, run 3: 1500/s not sustained (achieved 1252.3/s, errors 0%, p99 797.81 ms); load generator CPU 99%
- 100kb, reused, run 1: 5000/s not sustained (achieved 4561.2/s, errors 0%, p99 571.27 ms); load generator CPU 77%; busiest node 58%; busiest container container-service/container-service-6d59bf578-nspsq/istio-proxy 983m
- 100kb, reused, run 2: 5000/s not sustained (achieved 4602.2/s, errors 0%, p99 816.33 ms); load generator CPU 76%; busiest node 61%; busiest container container-service/container-service-6d59bf578-nspsq/istio-proxy 1111m
- 100kb, reused, run 3: 5000/s not sustained (achieved 4590.1/s, errors 0%, p99 824.88 ms); load generator CPU 75%; busiest node 62%; busiest container container-service/container-service-6d59bf578-nspsq/istio-proxy 852m
- 100kb, new, run 1: 1500/s not sustained (achieved 1089.5/s, errors 0%, p99 1051.24 ms); load generator CPU 99%
- 100kb, new, run 2: 1500/s not sustained (achieved 1098.1/s, errors 0%, p99 1043.85 ms); load generator CPU 100%
- 100kb, new, run 3: 1500/s not sustained (achieved 1098.8/s, errors 0%, p99 1049.3 ms); load generator CPU 99%
