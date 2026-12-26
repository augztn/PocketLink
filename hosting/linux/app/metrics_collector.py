from __future__ import annotations

import json
import logging
import os
import signal
import sqlite3
import threading
import time
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

ROOT = Path(os.getenv("POCKETLINK_HOSTING_DATA", "/srv/data")).resolve()
DB = ROOT / "state" / "hosting.sqlite3"
API_BASE = os.getenv("POCKETLINK_HOSTING_API", "http://hosting-agent:8090").rstrip("/")
API_TOKEN = os.getenv("POCKETLINK_HOSTING_TOKEN", "")
LOGGER = logging.getLogger("pocketlink.metrics")
DEFAULT_INTERVAL_SECONDS = 60
MIN_INTERVAL_SECONDS = 15
MAX_INTERVAL_SECONDS = 3600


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


def active_workload_ids() -> list[str]:
    if not DB.is_file():
        return []
    # The collector only reads the shared state database. Metric writes happen
    # through the authenticated agent API, so this sidecar needs no Podman socket.
    uri = DB.as_uri() + "?mode=ro"
    with sqlite3.connect(uri, uri=True, timeout=5) as connection:
        rows = connection.execute(
            "SELECT DISTINCT app_id FROM workload_deployments "
            "WHERE active=1 AND state='running' ORDER BY app_id"
        ).fetchall()
    return [row[0] for row in rows]


def collect_once() -> int:
    """Ask the hosting agent to sample each active workload and persist its metrics."""
    if len(API_TOKEN.encode("utf-8")) < 32:
        raise RuntimeError("POCKETLINK_HOSTING_TOKEN must contain at least 32 bytes.")
    saved = 0
    for app_id in active_workload_ids():
        request = Request(
            f"{API_BASE}/api/apps/{app_id}/metrics",
            headers={
                "Authorization": "Bearer " + API_TOKEN,
                "Accept": "application/json",
                "User-Agent": "PocketLink-Metrics-Collector/1",
            },
        )
        try:
            with urlopen(request, timeout=35) as response:
                payload = json.loads(response.read(64 * 1024).decode("utf-8"))
            if payload.get("available") is True and payload.get("app_id") == app_id:
                saved += 1
        except (HTTPError, URLError, TimeoutError, OSError, ValueError, UnicodeDecodeError):
            # A single app or transient API failure must not stop other samples.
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
