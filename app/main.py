"""
Instrumented Flask demo application for service mesh observability.

Exposes HTTP endpoints that generate distributed traces, metrics, and
structured logs for validation against Jaeger, Zipkin, Kiali, and Grafana.
"""

from __future__ import annotations

import logging
import os
import random
import time
from typing import Any

import requests
from flask import Flask, jsonify, request
from opentelemetry import metrics, trace
from opentelemetry.exporter.otlp.proto.http.metric_exporter import OTLPMetricExporter
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.instrumentation.flask import FlaskInstrumentor
from opentelemetry.instrumentation.logging import LoggingInstrumentor
from opentelemetry.instrumentation.requests import RequestsInstrumentor
from opentelemetry.sdk.metrics import MeterProvider
from opentelemetry.sdk.metrics.export import PeriodicExportingMetricReader
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor

SERVICE_NAME = os.getenv("OTEL_SERVICE_NAME", "demo-app")
OTEL_ENDPOINT = os.getenv(
    "OTEL_EXPORTER_OTLP_ENDPOINT",
    "http://otel-collector.observability.svc.cluster.local:4318",
)
DEPLOYMENT_ENV = os.getenv("DEPLOYMENT_ENVIRONMENT", "development")
DOWNSTREAM_URL = os.getenv(
    "DOWNSTREAM_URL",
    "http://demo-app.observability.svc.cluster.local:8080",
)

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s [%(name)s] trace_id=%(otelTraceID)s span_id=%(otelSpanID)s %(message)s",
)
logger = logging.getLogger(__name__)


def _build_resource() -> Resource:
    return Resource.create(
        {
            "service.name": SERVICE_NAME,
            "service.namespace": "observability",
            "service.version": os.getenv("APP_VERSION", "1.0.0"),
            "deployment.environment": DEPLOYMENT_ENV,
        }
    )


def configure_telemetry() -> tuple[trace.Tracer, metrics.Meter]:
    resource = _build_resource()

    tracer_provider = TracerProvider(resource=resource)
    tracer_provider.add_span_processor(
        BatchSpanProcessor(
            OTLPSpanExporter(endpoint=f"{OTEL_ENDPOINT}/v1/traces"),
            max_queue_size=2048,
            schedule_delay_millis=5000,
            max_export_batch_size=512,
        )
    )
    trace.set_tracer_provider(tracer_provider)

    metric_reader = PeriodicExportingMetricReader(
        OTLPMetricExporter(endpoint=f"{OTEL_ENDPOINT}/v1/metrics"),
        export_interval_millis=15000,
    )
    meter_provider = MeterProvider(resource=resource, metric_readers=[metric_reader])
    metrics.set_meter_provider(meter_provider)

    LoggingInstrumentor().instrument(set_logging_format=True)
    RequestsInstrumentor().instrument()

    return trace.get_tracer(__name__), metrics.get_meter(__name__)


tracer, meter = configure_telemetry()

request_counter = meter.create_counter(
    "http.server.requests",
    description="Total HTTP requests received",
    unit="1",
)
request_duration = meter.create_histogram(
    "http.server.duration",
    description="HTTP request duration in milliseconds",
    unit="ms",
)
active_requests = meter.create_up_down_counter(
    "http.server.active_requests",
    description="Number of active HTTP requests",
    unit="1",
)
downstream_errors = meter.create_counter(
    "http.client.downstream_errors",
    description="Downstream call failures",
    unit="1",
)

app = Flask(__name__)
FlaskInstrumentor().instrument_app(app, excluded_urls="/health,/ready,/live,/metrics")


def _record_request_metrics(method: str, route: str, status: int, duration_ms: float) -> None:
    labels = {
        "http.method": method,
        "http.route": route,
        "http.status_code": str(status),
    }
    request_counter.add(1, labels)
    request_duration.record(duration_ms, labels)


@app.before_request
def before_request() -> None:
    active_requests.add(1, {"http.route": request.path})


@app.after_request
def after_request(response: Any) -> Any:
    active_requests.add(-1, {"http.route": request.path})
    return response


@app.get("/health")
def health() -> tuple[Any, int]:
    return jsonify({"status": "healthy", "service": SERVICE_NAME}), 200


@app.get("/ready")
def ready() -> tuple[Any, int]:
    return jsonify({"status": "ready", "service": SERVICE_NAME}), 200


@app.get("/live")
def live() -> tuple[Any, int]:
    return jsonify({"status": "alive"}), 200


@app.get("/")
def index() -> tuple[Any, int]:
    start = time.perf_counter()
    with tracer.start_as_current_span("index_handler") as span:
        span.set_attribute("http.route", "/")
        span.add_event("serving_index")

        payload = {
            "service": SERVICE_NAME,
            "environment": DEPLOYMENT_ENV,
            "message": "Service mesh observability demo",
        }
        logger.info("Index request served")
        duration_ms = (time.perf_counter() - start) * 1000
        _record_request_metrics("GET", "/", 200, duration_ms)
        return jsonify(payload), 200


@app.get("/api/work")
def api_work() -> tuple[Any, int]:
    start = time.perf_counter()
    with tracer.start_as_current_span("api_work") as span:
        work_units = random.randint(1, 5)
        span.set_attribute("work.units", work_units)

        with tracer.start_as_current_span("process_work") as process_span:
            delay = random.uniform(0.05, 0.3) * work_units
            process_span.set_attribute("work.delay_seconds", delay)
            time.sleep(delay)

            if random.random() < 0.05:
                process_span.set_status(trace.Status(trace.StatusCode.ERROR, "simulated failure"))
                logger.error("Simulated processing failure")
                duration_ms = (time.perf_counter() - start) * 1000
                _record_request_metrics("GET", "/api/work", 500, duration_ms)
                return jsonify({"error": "processing failed"}), 500

        result = {"work_units": work_units, "status": "completed"}
        logger.info("Work completed units=%s", work_units)
        duration_ms = (time.perf_counter() - start) * 1000
        _record_request_metrics("GET", "/api/work", 200, duration_ms)
        return jsonify(result), 200


@app.get("/api/chain")
def api_chain() -> tuple[Any, int]:
    """Generate a multi-hop trace by calling downstream services."""
    start = time.perf_counter()
    with tracer.start_as_current_span("api_chain") as span:
        hops = random.randint(1, 3)
        span.set_attribute("chain.hops", hops)
        results: list[dict[str, Any]] = []

        for hop in range(hops):
            with tracer.start_as_current_span(f"downstream_hop_{hop}") as hop_span:
                hop_span.set_attribute("chain.hop_index", hop)
                target = f"{DOWNSTREAM_URL}/api/work"
                try:
                    response = requests.get(target, timeout=2)
                    hop_span.set_attribute("http.status_code", response.status_code)
                    results.append(
                        {
                            "hop": hop,
                            "status_code": response.status_code,
                            "body": response.json(),
                        }
                    )
                except requests.RequestException as exc:
                    hop_span.record_exception(exc)
                    hop_span.set_status(trace.Status(trace.StatusCode.ERROR, str(exc)))
                    downstream_errors.add(1, {"hop": str(hop)})
                    logger.exception("Downstream call failed hop=%s", hop)
                    duration_ms = (time.perf_counter() - start) * 1000
                    _record_request_metrics("GET", "/api/chain", 502, duration_ms)
                    return jsonify({"error": "downstream unavailable", "hop": hop}), 502

        duration_ms = (time.perf_counter() - start) * 1000
        _record_request_metrics("GET", "/api/chain", 200, duration_ms)
        return jsonify({"hops": hops, "results": results}), 200


@app.get("/api/slow")
def api_slow() -> tuple[Any, int]:
    start = time.perf_counter()
    with tracer.start_as_current_span("api_slow") as span:
        delay = random.uniform(0.5, 2.0)
        span.set_attribute("delay.seconds", delay)
        time.sleep(delay)
        duration_ms = (time.perf_counter() - start) * 1000
        _record_request_metrics("GET", "/api/slow", 200, duration_ms)
        return jsonify({"delay_seconds": round(delay, 3)}), 200


@app.get("/metrics")
def prometheus_metrics() -> tuple[str, int]:
    """Minimal Prometheus exposition for scrape validation."""
    lines = [
        "# HELP app_info Application info",
        "# TYPE app_info gauge",
        f'app_info{{service="{SERVICE_NAME}",environment="{DEPLOYMENT_ENV}"}} 1',
    ]
    return "\n".join(lines) + "\n", 200, {"Content-Type": "text/plain; charset=utf-8"}


if __name__ == "__main__":
    port = int(os.getenv("PORT", "8080"))
    app.run(host="0.0.0.0", port=port, debug=False)
