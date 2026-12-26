import sqlite3

from app.metrics_alerts import evaluate_sample, ensure_schema, list_alerts


def _connection():
    connection = sqlite3.connect(":memory:")
    connection.row_factory = sqlite3.Row
    connection.execute(
        "CREATE TABLE workload_metric_samples("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,app_id TEXT,sampled_at INTEGER,"
        "cpu_percent REAL,memory_percent REAL)"
    )
    ensure_schema(connection)
    return connection


def _sample(connection, app_id, timestamp, cpu, memory=20.0):
    connection.execute(
        "INSERT INTO workload_metric_samples(app_id,sampled_at,cpu_percent,memory_percent) "
        "VALUES(?,?,?,?)", (app_id, timestamp, cpu, memory)
    )
    evaluate_sample(connection, app_id, timestamp, {
        "cpu_percent": cpu, "memory_percent": memory,
    })


def test_alert_opens_only_after_three_consecutive_high_samples():
    connection = _connection()
    _sample(connection, "a" * 32, 1, 95.0)
    _sample(connection, "a" * 32, 2, 96.0)
    assert list_alerts(connection, "a" * 32) == []
    _sample(connection, "a" * 32, 3, 97.0)
    alerts = list_alerts(connection, "a" * 32)
    assert len(alerts) == 1
    assert alerts[0]["metric"] == "cpu_percent"
    assert alerts[0]["status"] == "active"
    assert alerts[0]["observed_value"] == 97.0


def test_normal_sample_breaks_consecutive_high_sequence():
    connection = _connection()
    app_id = "b" * 32
    _sample(connection, app_id, 1, 95.0)
    _sample(connection, app_id, 2, 70.0)
    _sample(connection, app_id, 3, 96.0)
    _sample(connection, app_id, 4, 97.0)
    assert list_alerts(connection, app_id) == []


def test_alert_resolves_below_recovery_threshold_and_can_reopen():
    connection = _connection()
    app_id = "c" * 32
    for timestamp in range(1, 4):
        _sample(connection, app_id, timestamp, 95.0)
    _sample(connection, app_id, 4, 79.0)
    alerts = list_alerts(connection, app_id)
    assert alerts[0]["status"] == "resolved"
    assert alerts[0]["resolved_at"] == 4
    for timestamp in range(5, 8):
        _sample(connection, app_id, timestamp, 95.0)
    assert len(list_alerts(connection, app_id)) == 2


def test_cpu_and_memory_alerts_are_independent():
    connection = _connection()
    app_id = "d" * 32
    for timestamp in range(1, 4):
        _sample(connection, app_id, timestamp, 95.0, 92.0)
    assert {item["metric"] for item in list_alerts(connection, app_id)} == {
        "cpu_percent", "memory_percent",
    }
