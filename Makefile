.PHONY: help install traces jaeger zipkin kiali app build status clean lint validate

NAMESPACE ?= observability
SERVICE ?= demo-app
IMAGE ?= service-mesh-observability:latest
KUBECTL ?= kubectl
REQUESTS ?= 50
CONCURRENCY ?= 5

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-15s\033[0m %s\n", $$1, $$2}'

install: ## Install full observability stack
	@chmod +x scripts/install-observability.sh
	@NAMESPACE=$(NAMESPACE) ./scripts/install-observability.sh

traces: ## Generate sample distributed traces
	@chmod +x scripts/generate-traces.sh
	@NAMESPACE=$(NAMESPACE) SERVICE=$(SERVICE) REQUESTS=$(REQUESTS) CONCURRENCY=$(CONCURRENCY) ./scripts/generate-traces.sh

jaeger: ## Port-forward Jaeger UI (http://localhost:16686)
	@echo "Jaeger UI: http://localhost:16686"
	@$(KUBECTL) port-forward -n $(NAMESPACE) svc/jaeger-query 16686:16686

zipkin: ## Port-forward Zipkin UI (http://localhost:9411)
	@echo "Zipkin UI: http://localhost:9411"
	@$(KUBECTL) port-forward -n $(NAMESPACE) svc/zipkin 9411:9411

kiali: ## Port-forward Kiali dashboard (http://localhost:20001/kiali)
	@echo "Kiali UI: http://localhost:20001/kiali"
	@$(KUBECTL) port-forward -n $(NAMESPACE) svc/kiali 20001:20001

app: ## Port-forward demo application (http://localhost:8080)
	@echo "Demo App: http://localhost:8080"
	@$(KUBECTL) port-forward -n $(NAMESPACE) svc/$(SERVICE) 8080:8080

otel: ## Port-forward OTel Collector OTLP HTTP (localhost:4318)
	@echo "OTel Collector OTLP HTTP: http://localhost:4318"
	@$(KUBECTL) port-forward -n $(NAMESPACE) svc/otel-collector 4318:4318

build: ## Build Docker image for demo app
	docker build -t $(IMAGE) app/

status: ## Show deployment status in observability namespace
	@$(KUBECTL) get all -n $(NAMESPACE)
	@echo ""
	@$(KUBECTL) get instrumentation -n $(NAMESPACE) 2>/dev/null || true

clean: ## Remove all observability resources
	@echo "Removing observability stack..."
	-$(KUBECTL) delete -f otel/instrumentation.yml --ignore-not-found
	-$(KUBECTL) delete -f kubernetes/kiali.yml --ignore-not-found
	-$(KUBECTL) delete -f kubernetes/otel-collector.yml --ignore-not-found
	-$(KUBECTL) delete -f kubernetes/zipkin.yml --ignore-not-found
	-$(KUBECTL) delete -f kubernetes/jaeger.yml --ignore-not-found
	-$(KUBECTL) delete clusterrolebinding kiali-observability --ignore-not-found
	-$(KUBECTL) delete clusterrole kiali-observability --ignore-not-found
	-$(KUBECTL) delete clusterrolebinding otel-collector-observability --ignore-not-found
	-$(KUBECTL) delete clusterrole otel-collector-observability --ignore-not-found
	-$(KUBECTL) delete -f kubernetes/namespace.yml --ignore-not-found
	@echo "Cleanup complete."

lint: ## Run local lint checks
	@command -v ruff >/dev/null 2>&1 && ruff check app/main.py || echo "ruff not installed, skipping"
	@python -m py_compile app/main.py
	@python -m json.tool dashboards/traces-dashboard.json > /dev/null
	@python -m json.tool dashboards/service-map.json > /dev/null
	@echo "Lint checks passed."

validate: ## Validate Kubernetes manifests (requires kubeconform)
	@for f in kubernetes/*.yml otel/instrumentation.yml; do \
		echo "Validating $$f..."; \
		kubeconform -strict -ignore-missing-schemas $$f; \
	done

deploy-app: build ## Build and apply demo app deployment
	@$(KUBECTL) apply -f otel/instrumentation.yml
	@$(KUBECTL) rollout status deployment/demo-app -n $(NAMESPACE) --timeout=120s
