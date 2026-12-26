"""Persistent resource alert evaluation for Linux-hosted workloads."""
from __future__ import annotations

import sqlite3
from typing import Any

ALERT_THRESHOLD_PERCENT = 90.0
RECOVERY_THRESHOLD_PERCENT = 80.0
CONSECUTIVE_SAMPLES = 3
RETENTION_PER_APP = 100


def ensure_schema(connection: sqlite3.Connection) -> None:
    connection.execute(
        "CREATE TABLE IF NOT EXISTS workload_metric_alerts("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,app_id TEXT NOT NULL,metric TEXT NOT NULL,"
        "threshold_percent REAL NOT NULL,observed_value REAL NOT NULL,status TEXT NOT NULL,"
        "started_at INTEGER NOT NULL,resolved_at INTEGER)"
    )
    connection.execute(
        "CREATE INDEX IF NOT EXISTS idx_workload_metric_alerts_app_time "
        "ON workload_metric_alerts(app_id,started_at DESC,id DESC)"
    )
    connection.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_workload_metric_alerts_active "
        "ON workload_metric_alerts(app_id,metric) WHERE status='active'"
    )


def evaluate_sample(
    connection: sqlite3.Connection,
    app_id: str,
    sampled_at: int,
    sample: dict[str, Any],
) -> None:
    """Open after three consecutive high samples; resolve below recovery threshold."""
    for metric in ("cpu_percent", "memory_percent"):
        value = sample.get(metric)
        if not isinstance(value, (int, float)):
            continue
        active = connection.execute(
            "SELECT id FROM workload_metric_alerts "
            "WHERE app_id=? AND metric=? AND status='active' LIMIT 1",
            (app_id, metric),
        ).fetchone()
        if active:
            if value < RECOVERY_THRESHOLD_PERCENT:
                connection.execute(
                    "UPDATE workload_metric_alerts SET status='resolved',resolved_at=? "
                    "WHERE id=? AND status='active'",
                    (sampled_at, active[0]),
                )
            else:
                connection.execute(
                    "UPDATE workload_metric_alerts SET observed_value=MAX(observed_value,?) WHERE id=?",
                    (float(value), active[0]),
                )
            continue
        if value < ALERT_THRESHOLD_PERCENT:
            continue
        recent = connection.execute(
            "SELECT " + metric + " FROM workload_metric_samples "
            "WHERE app_id=? ORDER BY sampled_at DESC,id DESC LIMIT ?",
            (app_id, CONSECUTIVE_SAMPLES),
        ).fetchall()
        if len(recent) == CONSECUTIVE_SAMPLES and all(
            isinstance(row[0], (int, float)) and row[0] >= ALERT_THRESHOLD_PERCENT
            for row in recent
        ):
            connection.execute(
                "INSERT INTO workload_metric_alerts(app_id,metric,threshold_percent,"
                "observed_value,status,started_at) VALUES(?,?,?,?,?,?)",
                (app_id, metric, ALERT_THRESHOLD_PERCENT, float(value), "active", sampled_at),
            )
    connection.execute(
        "DELETE FROM workload_metric_alerts WHERE app_id=? AND id NOT IN ("
        "SELECT id FROM workload_metric_alerts WHERE app_id=? "
        "ORDER BY started_at DESC,id DESC LIMIT ?) AND status!='active'",
        (app_id, app_id, RETENTION_PER_APP),
    )


def list_alerts(
    connection: sqlite3.Connection, app_id: str, limit: int = 50
) -> list[dict[str, Any]]:
    rows = connection.execute(
        "SELECT id,metric,threshold_percent,observed_value,status,started_at,resolved_at "
        "FROM workload_metric_alerts WHERE app_id=? "
        "ORDER BY started_at DESC,id DESC LIMIT ?",
        (app_id, limit),
    ).fetchall()
    return [dict(row) for row in rows]
