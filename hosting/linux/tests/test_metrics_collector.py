import app.main as hosting
import app.metrics_collector as collector


def test_collector_samples_only_active_running_workloads(tmp_path, monkeypatch):
    monkeypatch.setattr(hosting, "ROOT", tmp_path)
    monkeypatch.setattr(hosting, "DB", tmp_path / "state" / "hosting.sqlite3")
    app_id = "a" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,NULL)",
            (app_id, "Sample", "sample", "website", "node", "running", 1),
        )
        connection.execute(
            "INSERT INTO workload_deployments("
            "id,app_id,created,runtime,source_path,state,container_name,port,active) "
            "VALUES(?,?,?,?,?,?,?,?,?)",
            ("b" * 32, app_id, 1, "node", "workloads/sample", "running", "pocketlink-" + app_id, 8080, 1),
        )
        connection.execute(
            "INSERT INTO workload_deployments("
            "id,app_id,created,runtime,source_path,state,container_name,port,active) "
            "VALUES(?,?,?,?,?,?,?,?,?)",
            ("c" * 32, "d" * 32, 1, "python", "workloads/inactive", "stopped", "pocketlink-" + "d" * 32, 8081, 0),
        )

    calls = []
    monkeypatch.setattr(
        collector.runner,
        "metrics",
        lambda requested: calls.append(requested) or {
            "available": True,
            "sampled_at": 1234,
            "cpu_percent": 12.5,
            "memory_usage_bytes": 1024,
            "memory_limit_bytes": 4096,
            "memory_percent": 25.0,
            "network_rx_bytes": 10,
            "network_tx_bytes": 20,
            "block_read_bytes": 30,
            "block_write_bytes": 40,
            "process_count": 2,
        },
    )

    assert collector.collect_once() == 1
    assert calls == [app_id]
    with hosting.database() as connection:
        rows = connection.execute(
            "SELECT app_id,sampled_at,cpu_percent FROM workload_metric_samples"
        ).fetchall()
    assert [(row["app_id"], row["sampled_at"], row["cpu_percent"]) for row in rows] == [
        (app_id, 1234, 12.5)
    ]


def test_metrics_interval_is_bounded(monkeypatch):
    monkeypatch.setenv("POCKETLINK_METRICS_INTERVAL_SECONDS", "5")
    try:
        collector.interval_seconds()
    except RuntimeError as error:
        assert "between 15 and 3600" in str(error)
    else:
        raise AssertionError("interval below the minimum must be rejected")
