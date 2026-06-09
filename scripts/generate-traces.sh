#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${NAMESPACE:-observability}"
SERVICE="${SERVICE:-demo-app}"
PORT="${PORT:-8080}"
REQUESTS="${REQUESTS:-50}"
CONCURRENCY="${CONCURRENCY:-5}"
KUBECTL="${KUBECTL:-kubectl}"
CURL="${CURL:-curl}"

log() {
  printf '[%s] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    log "ERROR: required command not found: $1"
    exit 1
  fi
}

start_port_forward() {
  log "Starting port-forward to ${SERVICE}..."
  "${KUBECTL}" port-forward -n "${NAMESPACE}" "svc/${SERVICE}" "${PORT}:8080" >/tmp/port-forward.log 2>&1 &
  PF_PID=$!
  sleep 3

  if ! kill -0 "${PF_PID}" 2>/dev/null; then
    log "ERROR: port-forward failed"
    cat /tmp/port-forward.log
    exit 1
  fi
}

stop_port_forward() {
  if [[ -n "${PF_PID:-}" ]] && kill -0 "${PF_PID}" 2>/dev/null; then
    kill "${PF_PID}" 2>/dev/null || true
    wait "${PF_PID}" 2>/dev/null || true
  fi
}

hit_endpoint() {
  local path="$1"
  local status
  status=$("${CURL}" -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${PORT}${path}" || echo "000")
  printf '%s %s\n' "${status}" "${path}"
}

generate_load() {
  local endpoints=("/" "/api/work" "/api/chain" "/api/slow")
  local i=0

  log "Generating ${REQUESTS} requests with concurrency ${CONCURRENCY}..."

  while [[ "${i}" -lt "${REQUESTS}" ]]; do
    for _ in $(seq 1 "${CONCURRENCY}"); do
      if [[ "${i}" -ge "${REQUESTS}" ]]; then
        break
      fi
      path="${endpoints[$((i % ${#endpoints[@]}))]}"
      hit_endpoint "${path}" &
      i=$((i + 1))
    done
    wait
  done
}

verify_traces() {
  log "Verifying Jaeger has traces for service ${SERVICE}..."
  "${KUBECTL}" port-forward -n "${NAMESPACE}" svc/jaeger-query 16686:16686 >/tmp/jaeger-pf.log 2>&1 &
  local jaeger_pid=$!
  sleep 3

  local services
  services=$("${CURL}" -s "http://127.0.0.1:16686/api/services" | grep -o "${SERVICE}" || true)
  kill "${jaeger_pid}" 2>/dev/null || true

  if [[ -n "${services}" ]]; then
    log "Traces detected for service: ${SERVICE}"
  else
    log "WARNING: No traces found yet. Wait a few seconds and check Jaeger UI."
  fi
}

main() {
  require_command "${KUBECTL}"
  require_command "${CURL}"

  trap stop_port_forward EXIT

  start_port_forward
  generate_load
  verify_traces

  log "Trace generation complete."
  log "View traces:"
  log "  Jaeger: kubectl port-forward -n ${NAMESPACE} svc/jaeger-query 16686:16686"
  log "  Zipkin: kubectl port-forward -n ${NAMESPACE} svc/zipkin 9411:9411"
}

main "$@"
