import io
import json
import sqlite3

import app.metrics_collector as collector


def test_collector_uses_authenticated_agent_api_for_active_workloads(tmp_path, monkeypatch):
    database = tmp_path / "state" / "hosting.sqlite3"
    database.parent.mkdir()
    with sqlite3.connect(database) as connection:
        connection.execute(
            "CREATE TABLE workload_deployments("
            "id TEXT PRIMARY KEY,app_id TEXT,created INTEGER,runtime TEXT,source_path TEXT,"
            "state TEXT,container_name TEXT,port INTEGER,active INTEGER)"
        )
        connection.executemany(
            "INSERT INTO workload_deployments VALUES(?,?,?,?,?,?,?,?,?)",
            [
                ("b" * 32, "a" * 32, 1, "node", "workloads/a", "running", "pocketlink-a", 8080, 1),
                ("c" * 32, "d" * 32, 1, "python", "workloads/d", "stopped", "pocketlink-d", 8081, 0),
            ],
        )
    monkeypatch.setattr(collector, "DB", database)
    monkeypatch.setattr(collector, "API_TOKEN", "t" * 64)
    monkeypatch.setattr(collector, "API_BASE", "http://hosting-agent:8090")
    requests = []

    def fake_urlopen(request, timeout):
        requests.append((request, timeout))
        return io.BytesIO(json.dumps({"app_id": "a" * 32, "available": True}).encode())

    monkeypatch.setattr(collector, "urlopen", fake_urlopen)

    assert collector.collect_once() == 1
    assert len(requests) == 1
    request, timeout = requests[0]
    assert request.full_url == "http://hosting-agent:8090/api/apps/" + "a" * 32 + "/metrics"
    assert request.get_header("Authorization") == "Bearer " + "t" * 64
    assert timeout == 35


def test_collector_interval_is_bounded(monkeypatch):
    monkeypatch.setenv("POCKETLINK_METRICS_INTERVAL_SECONDS", "5")
    try:
        collector.interval_seconds()
    except RuntimeError as error:
        assert "between 15 and 3600" in str(error)
    else:
        raise AssertionError("interval below the minimum must be rejected")


def test_collector_reads_database_without_creating_it(tmp_path, monkeypatch):
    missing = tmp_path / "state" / "hosting.sqlite3"
    monkeypatch.setattr(collector, "DB", missing)
    assert collector.active_workload_ids() == []
    assert not missing.exists()
