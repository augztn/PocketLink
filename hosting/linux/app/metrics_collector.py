from __future__ import annotations

import logging
import os
import signal
import threading
import time

from app.main import database, runner

LOGGER = logging.getLogger("pocketlink.metrics")
DEFAULT_INTERVAL_SECONDS = 60
MIN_INTERVAL_SECONDS = 15
MAX_INTERVAL_SECONDS = 3600
RETENTION_SAMPLES = 1440
METRIC_FIELDS = (
    "cpu_percent",
    "memory_usage_bytes",
    "memory_limit_bytes",
    "memory_percent",
    "network_rx_bytes",
    "network_tx_bytes",
    "block_read_bytes",
    "block_write_bytes",
    "process_count",
)


def interval_seconds() -> int:
    try:
        value = int(os.getenv("POCKETLINK_METRICS_INTERVAL_SECONDS", str(DEFAULT_INTERVAL_SECONDS)))
    except (TypeError, ValueError) as error:
        raise RuntimeError("POCKETLINK_METRICS_INTERVAL_SECONDS must be an integer.") from error
    if not MIN_INTERVAL_SECONDS <= value <= MAX_INTERVAL_SECONDS:
        raise RuntimeError(
            f"POCKETLINK_METRICS_INTERVAL_SECONDS must be between {MIN_INTERVAL_SECONDS} and {MAX_INTERVAL_SECONDS}."
        )
    return value


def collect_once() -> int:
    """Sample every active dynamic workload once; return the number of saved samples."""
    with database() as connection:
        workloads = connection.execute(
            "SELECT DISTINCT app_id FROM workload_deployments "
            "WHERE active=1 AND state='running' ORDER BY app_id"
        ).fetchall()

    saved = 0
    for workload in workloads:
        app_id = workload["app_id"]
        try:
            sample = runner.metrics(app_id)
            if sample.get("available") is not True:
                continue
            sampled_at = sample.get("sampled_at")
            if not isinstance(sampled_at, int) or sampled_at < 0:
                raise ValueError("Runner returned an invalid sample timestamp.")
            values = tuple(sample.get(field) for field in METRIC_FIELDS)
            with database() as connection:
                connection.execute(
                    "INSERT INTO workload_metric_samples("
                    "app_id,sampled_at,cpu_percent,memory_usage_bytes,memory_limit_bytes,"
                    "memory_percent,network_rx_bytes,network_tx_bytes,block_read_bytes,"
                    "block_write_bytes,process_count) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                    (app_id, sampled_at, *values),
                )
                connection.execute(
                    "DELETE FROM workload_metric_samples WHERE app_id=? AND id NOT IN "
                    "(SELECT id FROM workload_metric_samples WHERE app_id=? "
                    "ORDER BY sampled_at DESC,id DESC LIMIT ?)",
                    (app_id, app_id, RETENTION_SAMPLES),
                )
            saved += 1
        except Exception:
            # One broken workload must not stop sampling the remaining applications.
            LOGGER.exception("Could not collect workload metrics for app %s.", app_id)
    return saved


def run_forever(stop_event: threading.Event | None = None) -> None:
    stop = stop_event or threading.Event()
    interval = interval_seconds()
    LOGGER.info("Metrics collector started; interval=%ss.", interval)
    while not stop.is_set():
        started = time.monotonic()
        try:
            count = collect_once()
            LOGGER.debug("Persisted %s workload metric samples.", count)
        except Exception:
            LOGGER.exception("Metrics collection cycle failed.")
        elapsed = time.monotonic() - started
        stop.wait(max(1.0, interval - elapsed))


def main() -> None:
    logging.basicConfig(
        level=os.getenv("POCKETLINK_METRICS_LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    run_forever(stop)


if __name__ == "__main__":
    main()
