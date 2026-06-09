# Service Mesh Observability

Production-ready observability stack for Kubernetes service meshes. Deploys distributed tracing (Jaeger, Zipkin), service mesh visualization (Kiali), OpenTelemetry collection, and an instrumented demo application with Grafana dashboards.

## Architecture

```
┌─────────────┐     OTLP/Zipkin      ┌──────────────────┐
│  demo-app   │ ───────────────────► │ OTel Collector   │
│  (Flask)    │                      │  (tail sampling) │
└─────────────┘                      └────────┬─────────┘
                                              │
                         ┌────────────────────┼────────────────────┐
                         ▼                    ▼                    ▼
                   ┌──────────┐        ┌──────────┐        ┌──────────────┐
                   │  Jaeger  │        │  Zipkin  │        │  Prometheus  │
                   └────┬─────┘        └──────────┘        └──────────────┘
                        │
                        ▼
                   ┌──────────┐
                   │  Kiali   │  ◄── service mesh topology + trace overlay
                   └──────────┘
```

## Observability Pillars

| Pillar | Tool | Purpose |
|--------|------|---------|
| **Traces** | Jaeger, Zipkin | Distributed request tracing across services |
| **Metrics** | OTel Collector → Prometheus | RED metrics (Rate, Errors, Duration) |
| **Logs** | OTel log correlation | Trace ID injection in structured logs |
| **Service Map** | Kiali, Grafana | Dependency topology and health matrix |

## Prerequisites

- Kubernetes 1.26+ cluster
- `kubectl` configured with cluster access
- Istio service mesh (recommended for Kiali; optional for tracing stack)
- OpenTelemetry Operator (for auto-instrumentation CRs)
- NGINX Ingress Controller (optional, for Zipkin ingress)

## Quick Start

```bash
# Install the full observability stack
make install

# Generate sample traces
make traces

# Port-forward to UIs
make jaeger    # http://localhost:16686
make kiali     # http://localhost:20001/kiali
make zipkin    # http://localhost:9411
```

## Project Structure

```
service-mesh-observability/
├── kubernetes/           # K8s manifests (namespace, Jaeger, Zipkin, Kiali, OTel)
├── otel/                 # OTel collector config and instrumentation CRs
├── app/                  # Instrumented Flask demo application
├── dashboards/           # Grafana dashboard JSON exports
├── scripts/              # Install and trace generation scripts
├── .github/workflows/    # CI pipeline
├── Makefile              # Common operations
└── README.md
```

## Installation

### Full Stack

```bash
./scripts/install-observability.sh
```

Or via Make:

```bash
make install
```

### Individual Components

```bash
kubectl apply -f kubernetes/namespace.yml
kubectl apply -f kubernetes/jaeger.yml
kubectl apply -f kubernetes/zipkin.yml
kubectl apply -f kubernetes/otel-collector.yml
kubectl apply -f kubernetes/kiali.yml
kubectl apply -f otel/instrumentation.yml
```

### Build and Deploy Demo App

```bash
cd app
docker build -t service-mesh-observability:latest .
docker tag service-mesh-observability:latest ghcr.io/rajultwistedorc/service-mesh-observability:latest

# Update image in otel/instrumentation.yml, then:
kubectl apply -f otel/instrumentation.yml
```

## Demo Application

The Flask app (`app/main.py`) is fully instrumented with OpenTelemetry:

| Endpoint | Description |
|----------|-------------|
| `GET /` | Service info |
| `GET /health` | Liveness probe |
| `GET /ready` | Readiness probe |
| `GET /api/work` | Simulated work with random latency |
| `GET /api/chain` | Multi-hop downstream calls (distributed traces) |
| `GET /api/slow` | Slow endpoint for tail-sampling validation |
| `GET /metrics` | Prometheus metrics exposition |

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `OTEL_SERVICE_NAME` | `demo-app` | Service name in traces |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `http://otel-collector...:4318` | OTLP HTTP endpoint |
| `DEPLOYMENT_ENVIRONMENT` | `development` | Resource attribute |
| `DOWNSTREAM_URL` | `http://demo-app...:8080` | Target for chain requests |

## Tracing Setup

### Trace Flow

1. App emits OTLP spans to the OTel Collector
2. Collector applies tail sampling (errors, slow traces, 25% probabilistic)
3. Spans are exported to Jaeger (OTLP) and Zipkin (HTTP)
4. Kiali reads Jaeger for trace overlay on the service graph

### Generate Sample Traces

```bash
./scripts/generate-traces.sh

# Customize:
REQUESTS=100 CONCURRENCY=10 ./scripts/generate-traces.sh
```

### View Traces

```bash
# Jaeger
kubectl port-forward -n observability svc/jaeger-query 16686:16686
# Open http://localhost:16686 — search for service "demo-app"

# Zipkin
kubectl port-forward -n observability svc/zipkin 9411:9411
# Open http://localhost:9411
```

## Dashboard Guide

Import Grafana dashboards from `dashboards/`:

### Traces Dashboard (`traces-dashboard.json`)

- Trace ingestion rate
- P95 request latency by route
- Error rate percentage
- OTel Collector span pipeline health
- Jaeger trace search panel

### Service Map (`service-map.json`)

- Node graph service topology
- Service health matrix (rate, errors, latency)
- Downstream dependency error tracking
- Chain trace samples from Jaeger

### Import Steps

1. Grafana → Dashboards → Import
2. Upload `dashboards/traces-dashboard.json` or `service-map.json`
3. Configure datasources: Prometheus (`prometheus`), Jaeger (`jaeger`)

## Kiali

Kiali provides service mesh topology when Istio is installed:

```bash
kubectl port-forward -n observability svc/kiali 20001:20001
# Open http://localhost:20001/kiali
```

Kiali is pre-configured to use Jaeger for tracing and Prometheus for metrics.

## Makefile Targets

| Target | Description |
|--------|-------------|
| `make install` | Deploy full observability stack |
| `make traces` | Generate sample distributed traces |
| `make jaeger` | Port-forward Jaeger UI |
| `make zipkin` | Port-forward Zipkin UI |
| `make kiali` | Port-forward Kiali dashboard |
| `make app` | Port-forward demo application |
| `make build` | Build Docker image for demo app |
| `make status` | Show deployment status |
| `make clean` | Remove all observability resources |
| `make lint` | Run local lint checks |

## CI Pipeline

GitHub Actions (`.github/workflows/ci.yml`) validates:

- Python linting (ruff) and syntax
- Kubernetes manifest schema validation (kubeconform)
- kubectl dry-run apply
- OTel config structure
- Grafana dashboard JSON validity
- Docker image build
- Shell script linting (ShellCheck)

## Cleanup

```bash
make clean
```

This removes all resources in the `observability` namespace and associated cluster roles.

## License

MIT
