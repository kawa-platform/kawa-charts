# kawa

Installs **kawa-gateway** and **kawa-studio** together.

```bash
helm install kawa ./charts/kawa -f my-values.yaml
```

`gateway.config` in `my-values.yaml` is the gateway's `config.yaml`, unchanged. The chart mounts it at `/etc/kawa/config.yaml`
through a ConfigMap, so the gateway docs apply as written. Pods restart when it changes.

## What the chart adds

- **Secrets**: `KAWA_ADMIN_PASSWORD` and `KAWA_SIGNING_KEY` come from a Secret, generated on first install and
  kept across upgrades. Use them in the config as `${KAWA_ADMIN_PASSWORD}` and `${KAWA_SIGNING_KEY}`. Bring your
  own with `gateway.secrets.existingSecret` (keys `admin-password` and `signing-key`). Other secrets go in
  `gateway.extraEnv` and are referenced from the config the same way.
- **advertised.host**: when the config leaves it out, the gateway advertises its Service's cluster DNS name. With a
  `listeners` list, this is the first listener's `advertised.host`; the top-level `advertised` is used only without a list.
- **Ports**: the Service and container ports follow the config, from `listeners[0].port` and `admin.port`
  (defaults 9092 and 8080). Only the first listener is exposed by the Service. Metrics add a `metrics` port, see
  [Metrics](#metrics).
- **Probes**: with `admin.enabled: true`, the readiness probe calls `GET /health/ready` on the admin port, so a
  pod whose view of the Kafka cluster is stale leaves the Service until it recovers. Otherwise it is a TCP check
  on the Kafka port. Liveness is always a TCP check on the Kafka port.
- **Studio**: `KAWA_API_UPSTREAM` points the image's nginx `/api/` at the gateway's admin Service (prefix stripped).

## Metrics

The gateway serves Prometheus metrics on `/metrics`, without auth, on a port of its own: `9404`, exposed by the pod
and the Service as `metrics`. The admin port answers `/metrics` with 404, so `gateway.adminIngress` and Studio's
`/api/` proxy can't reach it, and no ingress routes to the `metrics` port.

| Value                                   | Default | Effect                                                   |
|-----------------------------------------|---------|----------------------------------------------------------|
| `gateway.metrics.enabled`               | `true`  | Sets `metrics.enabled` in the gateway config.            |
| `gateway.metrics.port`                  | `9404`  | Sets `metrics.port` in the gateway config.               |
| `gateway.metrics.podAnnotations`        | `false` | Adds `prometheus.io/*` scrape annotations to the pods.   |
| `gateway.metrics.serviceMonitor.enabled`| `false` | Creates a ServiceMonitor for the Prometheus Operator.    |
| `gateway.metrics.serviceMonitor.interval` | `""`  | Scrape interval; empty uses Prometheus' own.             |
| `gateway.metrics.serviceMonitor.labels` | `{}`    | Extra labels on the ServiceMonitor.                      |

`metrics.enabled` and `metrics.port` in `gateway.config` win over these, and the ports, annotations and
ServiceMonitor follow them. With `metrics.port` equal to `admin.port`, `/metrics` stays on the admin port: it is
scraped there, and **anyone who reaches the admin API, including through `gateway.adminIngress` or Studio's `/api/`
proxy, can read it without auth**. With metrics disabled there is no `metrics` port, annotation or ServiceMonitor.

For a Prometheus that discovers pods by annotation:

```yaml
gateway:
  metrics:
    podAnnotations: true
```

For the Prometheus Operator:

```yaml
gateway:
  metrics:
    serviceMonitor:
      enabled: true
      interval: 30s
      labels:
        release: prometheus
```

The ServiceMonitor is rendered only when the cluster has its CRD (`monitoring.coreos.com/v1`); without it the install
succeeds and creates none, so upgrade the release after installing the operator. `helm template` has no cluster to
ask: pass `--api-versions monitoring.coreos.com/v1/ServiceMonitor` to render it there.

## Keeping the config in its own file

`gateway.config` is the only config source: the chart reads it to set ports and probes. To keep the gateway config
apart from the rest of your values, nest it under `gateway.config` in a file of its own and pass both:

```bash
helm install kawa ./charts/kawa -f my-values.yaml -f gateway-config.yaml
```

`gateway.existingConfigMap` and `gateway.service.kafkaPort`/`adminPort` were removed in 0.2.0; the install fails
if they are still set.

## Reaching the admin API from Studio

Studio's API base is fixed at build time (`VITE_API_BASE`, `VITE_ADMIN_API_BASE`, default `http://localhost:8080`).
Pick the setup that matches your image:

| Studio image built with                       | Setup                                                                                        |
|-----------------------------------------------|----------------------------------------------------------------------------------------------|
| defaults (local use)                          | No ingress. Port-forward Studio to `5173` and the gateway to `8080` (see the install notes). |
| `VITE_API_BASE=/api VITE_ADMIN_API_BASE=/api` | `ingress.enabled=true`; Studio's nginx forwards `/api` to the gateway, same origin.          |
| `https://kawa-api.example.com`                | `ingress.enabled=true` plus `gateway.adminIngress.enabled=true` with that host.              |

The config's `admin.auth.settings.loginUrl`, `redirectUris` and `admin.cors.allowedOrigins` must use the URL
browsers open Studio on: `ingress.host` when the ingress is enabled, `http://localhost:5173` otherwise.

## Kafka clients

Clients connect to the gateway Service on the listener port. Each listener advertises its own `advertised.host` and
`advertised.port`; the first listener's host defaults to the Service's cluster DNS name. For clients outside the
cluster, add a listener with the address they use and expose it through `gateway.service.type` (e.g. `LoadBalancer`):

```yaml
gateway:
  config:
    listeners:
      - name: internal
        host: 0.0.0.0
        port: 9092
        securityProtocol: SASL_PLAINTEXT
      - name: external
        host: 0.0.0.0
        port: 9093
        securityProtocol: SASL_PLAINTEXT
        advertised:
          host: kafka.example.com
          port: 9093
```

The top-level `advertised` in the config still works for a single listener without a `listeners` list.

Note: the Service exposes only the first listener's port, so a listener on another port is not reachable through
the chart's Service yet. Reach it with your own Service or port-forward.

## Images

`gateway.image` / `studio.image` default to `ghcr.io/kawa-platform/kawa-gateway` and `kawa-studio`, tagged with the
versions pinned in `values.yaml`, so a chart version pins its images. If the packages are private, set `imagePullSecrets`.

To use local builds (`docker build -t kawa-gateway .` in each repo), override them:

```
--set gateway.image.repository=kawa-gateway,gateway.image.tag=latest \
--set studio.image.repository=kawa-studio,studio.image.tag=latest
```

See [values.yaml](values.yaml) for every option.
