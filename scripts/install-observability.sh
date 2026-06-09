#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
NAMESPACE="${NAMESPACE:-observability}"
KUBECTL="${KUBECTL:-kubectl}"
TIMEOUT="${TIMEOUT:-300s}"

log() {
  printf '[%s] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    log "ERROR: required command not found: $1"
    exit 1
  fi
}

wait_for_deployment() {
  local name="$1"
  log "Waiting for deployment/${name} in namespace ${NAMESPACE}..."
  "${KUBECTL}" rollout status "deployment/${name}" -n "${NAMESPACE}" --timeout="${TIMEOUT}"
}

apply_manifest() {
  local file="$1"
  log "Applying ${file}..."
  "${KUBECTL}" apply -f "${file}"
}

main() {
  require_command "${KUBECTL}"

  log "Installing service mesh observability stack"
  log "Project root: ${PROJECT_ROOT}"
  log "Target namespace: ${NAMESPACE}"

  apply_manifest "${PROJECT_ROOT}/kubernetes/namespace.yml"
  apply_manifest "${PROJECT_ROOT}/kubernetes/jaeger.yml"
  apply_manifest "${PROJECT_ROOT}/kubernetes/zipkin.yml"
  apply_manifest "${PROJECT_ROOT}/kubernetes/otel-collector.yml"
  apply_manifest "${PROJECT_ROOT}/kubernetes/kiali.yml"
  apply_manifest "${PROJECT_ROOT}/otel/instrumentation.yml"

  for deployment in jaeger zipkin otel-collector kiali demo-app; do
    if "${KUBECTL}" get deployment "${deployment}" -n "${NAMESPACE}" >/dev/null 2>&1; then
      wait_for_deployment "${deployment}"
    fi
  done

  log "Observability stack installed successfully."
  log ""
  log "Access endpoints (port-forward examples):"
  log "  Jaeger UI:  kubectl port-forward -n ${NAMESPACE} svc/jaeger-query 16686:16686"
  log "  Zipkin UI:  kubectl port-forward -n ${NAMESPACE} svc/zipkin 9411:9411"
  log "  Kiali UI:   kubectl port-forward -n ${NAMESPACE} svc/kiali 20001:20001"
  log "  Demo App:   kubectl port-forward -n ${NAMESPACE} svc/demo-app 8080:8080"
  log "  OTel Coll:  kubectl port-forward -n ${NAMESPACE} svc/otel-collector 4318:4318"
  log ""
  log "Generate sample traces:"
  log "  ${PROJECT_ROOT}/scripts/generate-traces.sh"
}

main "$@"
