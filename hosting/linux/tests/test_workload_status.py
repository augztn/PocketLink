import pytest
from fastapi.testclient import TestClient

import app.main as hosting


TOKEN = "b" * 64
AUTH = {"Authorization": "Bearer " + TOKEN}


@pytest.fixture
def client(tmp_path, monkeypatch):
    root = tmp_path / "hosting"
    monkeypatch.setattr(hosting, "TOKEN", TOKEN)
    monkeypatch.setattr(hosting, "ROOT", root)
    monkeypatch.setattr(hosting, "DB", root / "state" / "hosting.sqlite3")
    return TestClient(hosting.app)


def test_workload_health_check_defaults_and_persists_configuration(client):
    app_id = _create_active_workload()
    url = f"/api/apps/{app_id}/health-check"

    default = client.get(url, headers=AUTH)
    assert default.status_code == 200
    assert default.json()["configured"] is False
    assert default.json()["health_check"] == {
        "path": "/",
        "expected_status": None,
        "request_timeout_seconds": 1.0,
        "startup_timeout_seconds": 20.0,
    }

    configured = client.put(url, headers=AUTH, json={
        "path": "/health/ready",
        "expected_status": 204,
        "request_timeout_seconds": 2.5,
        "startup_timeout_seconds": 45,
    })
    assert configured.status_code == 200
    assert configured.json()["configured"] is True
    assert configured.json()["health_check"]["expected_status"] == 204

    fetched = client.get(url, headers=AUTH)
    assert fetched.json()["health_check"]["path"] == "/health/ready"
    assert fetched.json()["health_check"]["startup_timeout_seconds"] == 45.0

    deleted = client.delete(url, headers=AUTH)
    assert deleted.status_code == 200
    assert deleted.json()["configured"] is False
    assert deleted.json()["health_check"]["path"] == "/"


@pytest.mark.parametrize("payload", [
    {"path": "https://example.com/"},
    {"path": "//example.com/"},
    {"path": "/health/../admin"},
    {"path": "/health?redirect=https://example.com"},
    {"path": "/health", "expected_status": 500},
    {"path": "/health", "request_timeout_seconds": 0.01},
    {"path": "/health", "startup_timeout_seconds": 500},
])
def test_workload_health_check_rejects_invalid_configuration(client, payload):
    app_id = _create_active_workload()
    response = client.put(
        f"/api/apps/{app_id}/health-check",
        headers=AUTH,
        json=payload,
    )
    assert response.status_code in {400, 422}


def test_workload_health_check_requires_auth_and_dynamic_workload(client):
    app_id = _create_active_workload()
    url = f"/api/apps/{app_id}/health-check"
    assert client.get(url).status_code == 401

    static_id = "c" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (static_id, "Static", "static-health", "website", "static", "active", 1, "d" * 32),
        )
    assert client.get(
        f"/api/apps/{static_id}/health-check", headers=AUTH,
    ).status_code == 400


def test_capabilities_advertise_interval_scheduling(client):
    response = client.get("/api/capabilities", headers=AUTH)
    assert response.status_code == 200
    assert response.json()["workload_scheduling"] is True
    assert response.json()["workload_scheduling_min_interval_seconds"] == 300


def test_workload_schedules_create_list_toggle_and_delete(client):
    app_id = _create_active_workload()
    created = client.post(
        f"/api/apps/{app_id}/schedules",
        headers=AUTH,
        json={"action": "restart", "interval_seconds": 900},
    )
    assert created.status_code == 200
    schedule = created.json()["schedule"]
    assert schedule["app_id"] == app_id
    assert schedule["action"] == "restart"
    assert schedule["interval_seconds"] == 900
    assert schedule["enabled"] is True
    assert schedule["next_run"] >= schedule["created"] + 900

    listed = client.get(f"/api/apps/{app_id}/schedules", headers=AUTH)
    assert listed.status_code == 200
    assert [item["id"] for item in listed.json()["items"]] == [schedule["id"]]

    disabled = client.patch(
        f"/api/apps/{app_id}/schedules/{schedule['id']}",
        headers=AUTH,
        json={"enabled": False},
    )
    assert disabled.status_code == 200
    assert disabled.json()["schedule"]["enabled"] is False
    assert disabled.json()["schedule"]["last_status"] == "disabled"

    enabled = client.patch(
        f"/api/apps/{app_id}/schedules/{schedule['id']}",
        headers=AUTH,
        json={"enabled": True},
    )
    assert enabled.status_code == 200
    assert enabled.json()["schedule"]["enabled"] is True
    assert enabled.json()["schedule"]["next_run"] >= enabled.json()["schedule"]["updated"] + 900

    deleted = client.delete(
        f"/api/apps/{app_id}/schedules/{schedule['id']}",
        headers=AUTH,
    )
    assert deleted.status_code == 200
    assert deleted.json()["deleted"] is True
    assert client.get(f"/api/apps/{app_id}/schedules", headers=AUTH).json()["items"] == []


def test_workload_schedules_require_auth_valid_interval_and_dynamic_deployment(client):
    app_id = _create_active_workload()
    url = f"/api/apps/{app_id}/schedules"
    assert client.get(url).status_code == 401
    assert client.post(url, headers=AUTH, json={
        "action": "restart", "interval_seconds": 60,
    }).status_code == 422
    assert client.post(url, headers=AUTH, json={
        "action": "shell", "interval_seconds": 300,
    }).status_code == 422

    static_id = "c" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (static_id, "Static", "static-schedule", "website", "static", "deployed", 1, "d" * 32),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,"
            "container_name,port,active) VALUES(?,?,?,?,?,?,?,?,1)",
            ("e" * 32, static_id, 1, "static", "sites/" + static_id + "/releases/" + "d" * 32,
             "running", None, None),
        )
    assert client.post(
        f"/api/apps/{static_id}/schedules",
        headers=AUTH,
        json={"action": "restart", "interval_seconds": 300},
    ).status_code == 400


def test_scheduled_action_starts_stopped_workload(client, monkeypatch):
    app_id = _create_active_workload()
    calls = []
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {"running": False, "state": "exited"})
    monkeypatch.setattr(hosting, "start", lambda aid: calls.append(aid))
    hosting.run_scheduled_action({"app_id": app_id, "action": "start"})
    assert calls == [app_id]


def test_delete_application_removes_its_schedules(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "remove", lambda _aid: None)
    monkeypatch.setattr(hosting, "CADDY_ENABLED", False)
    created = client.post(
        f"/api/apps/{app_id}/schedules",
        headers=AUTH,
        json={"action": "restart", "interval_seconds": 300},
    )
    assert created.status_code == 200
    assert client.put(
        f"/api/apps/{app_id}/health-recovery", headers=AUTH,
        json={"enabled": True},
    ).status_code == 200
    response = client.delete(f"/api/apps/{app_id}", headers=AUTH)
    assert response.status_code == 200
    with hosting.database() as connection:
        assert connection.execute(
            "SELECT COUNT(*) FROM app_schedules WHERE app_id=?", (app_id,)
        ).fetchone()[0] == 0
        assert connection.execute(
            "SELECT COUNT(*) FROM workload_health_recovery WHERE app_id=?", (app_id,)
        ).fetchone()[0] == 0


def test_scheduled_action_start_is_idempotent_when_already_running(client, monkeypatch):
    app_id = _create_active_workload()
    calls = []
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {"running": True, "state": "running"})
    monkeypatch.setattr(hosting, "start", lambda aid: calls.append(aid))
    hosting.run_scheduled_action({"app_id": app_id, "action": "start"})
    assert calls == []
    with hosting.database() as connection:
        assert connection.execute("SELECT state FROM apps WHERE id=?", (app_id,)).fetchone()["state"] == "running"
        assert connection.execute(
            "SELECT state FROM workload_deployments WHERE app_id=? AND active=1", (app_id,)
        ).fetchone()["state"] == "running"


def test_capabilities_advertise_persistent_data_and_bounded_metrics_history(client):
    response = client.get("/api/capabilities", headers=AUTH)
    assert response.status_code == 200
    assert response.json()["persistent_app_data"] is True
    assert response.json()["workload_metrics_history"] is True
    assert response.json()["workload_metrics_history_retention_samples"] == 1440
    assert client.get("/api/capabilities").status_code == 401


def _create_active_workload():
    app_id = "a" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (app_id, "Example", "example", "website", "node", "running", 1, "d" * 32),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,"
            "container_name,port,active) VALUES(?,?,?,?,?,?,?,?,1)",
            ("d" * 32, app_id, 1, "node", "workloads/" + app_id + "/" + "d" * 32,
             "running", "pocketlink-" + app_id, 43210),
        )
    return app_id


@pytest.mark.parametrize(
    ("observed", "expected"),
    [
        ("running", "running"),
        ("created", "starting"),
        ("exited", "failed"),
        ("dead", "failed"),
        ("stopped", "stopped"),
    ],
)
def test_status_persists_observed_workload_state(client, monkeypatch, observed, expected):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "status", lambda _app_id: {
        "state": observed, "running": observed == "running", "exit_code": 1,
    })

    response = client.get(f"/api/apps/{app_id}/status", headers=AUTH)

    assert response.status_code == 200
    assert response.json()["observed_state"] == observed
    assert response.json()["application_state"] == expected
    with hosting.database() as connection:
        app_state = connection.execute(
            "SELECT state FROM apps WHERE id=?", (app_id,)
        ).fetchone()["state"]
        deployment_state = connection.execute(
            "SELECT state FROM workload_deployments WHERE app_id=? AND active=1",
            (app_id,),
        ).fetchone()["state"]
    assert app_state == expected
    assert deployment_state == expected


def test_status_does_not_leak_runner_errors(client, monkeypatch):
    app_id = _create_active_workload()

    def fail(_app_id):
        raise hosting.RunnerError("Podman is unavailable")

    monkeypatch.setattr(hosting.runner, "status", fail)
    response = client.get(f"/api/apps/{app_id}/status", headers=AUTH)

    assert response.status_code == 503
    assert response.json()["detail"] == "Podman is unavailable"

@pytest.mark.parametrize(
    ("observed", "expected"),
    [
        ("running", "running"),
        ("created", "starting"),
        ("exited", "failed"),
        ("stopped", "stopped"),
    ],
)
def test_restart_persists_observed_state_for_application_and_deployment(
    client, monkeypatch, observed, expected
):
    app_id = _create_active_workload()
    source = hosting.ROOT / "workloads" / app_id / ("d" * 32)
    source.mkdir(parents=True)
    monkeypatch.setattr(hosting, "app_secrets", lambda _app_id: {})
    monkeypatch.setattr(hosting.runner, "start", lambda *args: {
        "container": "pocketlink-" + app_id, "port": 43210,
    })
    monkeypatch.setattr(hosting.runner, "status", lambda _app_id: {
        "state": observed, "running": observed == "running", "exit_code": 1,
    })

    response = client.post(f"/api/apps/{app_id}/restart", headers=AUTH)

    assert response.status_code == 200
    assert response.json()["observed_state"] == observed
    assert response.json()["application_state"] == expected
    with hosting.database() as connection:
        app_state = connection.execute(
            "SELECT state FROM apps WHERE id=?", (app_id,)
        ).fetchone()["state"]
        deployment_state = connection.execute(
            "SELECT state FROM workload_deployments WHERE app_id=? AND active=1",
            (app_id,),
        ).fetchone()["state"]
    assert app_state == expected
    assert deployment_state == expected


def test_metrics_endpoint_returns_authenticated_resource_sample(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "metrics", lambda _app_id: {
        "available": True, "cpu_percent": 3.5, "memory_usage_bytes": 1024,
        "memory_limit_bytes": 4096, "memory_percent": 25.0,
        "network_rx_bytes": 10, "network_tx_bytes": 20,
        "block_read_bytes": 30, "block_write_bytes": 40, "process_count": 2,
        "sampled_at": 123,
    })

    response = client.get(f"/api/apps/{app_id}/metrics", headers=AUTH)

    assert response.status_code == 200
    assert response.json()["app_id"] == app_id
    assert response.json()["cpu_percent"] == 3.5
    assert response.json()["memory_usage_bytes"] == 1024
    with hosting.database() as connection:
        row = connection.execute(
            "SELECT sampled_at,cpu_percent,memory_usage_bytes FROM workload_metric_samples WHERE app_id=?",
            (app_id,),
        ).fetchone()
    assert dict(row) == {"sampled_at": 123, "cpu_percent": 3.5, "memory_usage_bytes": 1024}


def test_metrics_history_returns_recent_samples_and_requires_authentication(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "metrics", lambda _app_id: {
        "available": True, "cpu_percent": 1.5, "memory_usage_bytes": 2048,
        "memory_limit_bytes": 4096, "memory_percent": 50.0,
        "network_rx_bytes": 10, "network_tx_bytes": 20,
        "block_read_bytes": 30, "block_write_bytes": 40, "process_count": 2,
        "sampled_at": 200,
    })
    hosting.workload_metrics(app_id)
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO workload_metric_samples(app_id,sampled_at,cpu_percent) VALUES(?,?,?)",
            (app_id, 100, 0.5),
        )

    response = client.get(f"/api/apps/{app_id}/metrics/history?limit=1&since=100", headers=AUTH)

    assert response.status_code == 200
    assert response.json()["retention_limit"] == 1440
    assert len(response.json()["items"]) == 1
    assert response.json()["items"][0]["sampled_at"] == 200
    assert client.get(f"/api/apps/{app_id}/metrics/history").status_code == 401
    assert client.get(f"/api/apps/{app_id}/metrics/history?limit=1001", headers=AUTH).status_code == 400
    assert client.get(f"/api/apps/{app_id}/metrics/history?since=-1", headers=AUTH).status_code == 400


def test_metrics_history_caps_persisted_samples_per_application(client):
    app_id = _create_active_workload()
    with hosting.database() as connection:
        connection.executemany(
            "INSERT INTO workload_metric_samples(app_id,sampled_at,cpu_percent) VALUES(?,?,?)",
            [(app_id, timestamp, 1.0) for timestamp in range(1, 1441)],
        )
    response = client.get(f"/api/apps/{app_id}/metrics/history?limit=1000", headers=AUTH)
    assert response.status_code == 200
    assert len(response.json()["items"]) == 1000
    with hosting.database() as connection:
        count = connection.execute(
            "SELECT COUNT(*) FROM workload_metric_samples WHERE app_id=?", (app_id,)
        ).fetchone()[0]
    assert count == 1440


def test_metrics_endpoint_does_not_persist_unavailable_samples(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "metrics", lambda _app_id: {
        "available": False, "reason": "workload_not_running",
    })
    response = client.get(f"/api/apps/{app_id}/metrics", headers=AUTH)
    assert response.status_code == 200
    with hosting.database() as connection:
        count = connection.execute(
            "SELECT COUNT(*) FROM workload_metric_samples WHERE app_id=?", (app_id,)
        ).fetchone()[0]
    assert count == 0


def test_metrics_endpoint_rejects_unauthenticated_request(client):
    app_id = _create_active_workload()

    response = client.get(f"/api/apps/{app_id}/metrics")

    assert response.status_code == 401


def test_metrics_endpoint_returns_service_unavailable_when_podman_fails(client, monkeypatch):
    app_id = _create_active_workload()

    def fail(_app_id):
        raise hosting.RunnerError("Podman is unavailable")

    monkeypatch.setattr(hosting.runner, "metrics", fail)
    response = client.get(f"/api/apps/{app_id}/metrics", headers=AUTH)

    assert response.status_code == 503
    assert response.json()["detail"] == "Podman is unavailable"


def test_resource_limits_default_to_host_ceiling_and_are_authenticated(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "resource_limit_defaults", lambda: {
        "memory_mib": 512, "cpu_cores": 1.0, "pids": 128,
    })
    response = client.get(f"/api/apps/{app_id}/resource-limits", headers=AUTH)
    assert response.status_code == 200
    assert response.json()["configured"] is False
    assert response.json()["limits"] == {"memory_mib": 512, "cpu_cores": 1.0, "pids": 128}
    assert response.json()["applies"] == "next_start_or_restart"
    assert client.get(f"/api/apps/{app_id}/resource-limits").status_code == 401


def test_resource_limits_update_persists_and_returns_effective_values(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "resource_limit_defaults", lambda: {
        "memory_mib": 512, "cpu_cores": 2.0, "pids": 128,
    })
    response = client.put(f"/api/apps/{app_id}/resource-limits", headers=AUTH, json={
        "memory_mib": 256, "cpu_cores": 1.5, "pids": 64,
    })
    assert response.status_code == 200
    assert response.json()["limits"] == {"memory_mib": 256, "cpu_cores": 1.5, "pids": 64}
    with hosting.database() as connection:
        row = connection.execute(
            "SELECT memory_mib,cpu_cores,pids FROM workload_resource_limits WHERE app_id=?",
            (app_id,),
        ).fetchone()
    assert dict(row) == {"memory_mib": 256, "cpu_cores": 1.5, "pids": 64}


def test_resource_limits_reject_values_above_host_ceilings(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "resource_limit_defaults", lambda: {
        "memory_mib": 512, "cpu_cores": 1.0, "pids": 128,
    })
    response = client.put(f"/api/apps/{app_id}/resource-limits", headers=AUTH, json={
        "memory_mib": 1024, "cpu_cores": 1.0, "pids": 64,
    })
    assert response.status_code == 400


def test_resource_limits_reset_restores_host_defaults(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "resource_limit_defaults", lambda: {
        "memory_mib": 768, "cpu_cores": 1.5, "pids": 160,
    })
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO workload_resource_limits(app_id,memory_mib,cpu_cores,pids,updated) "
            "VALUES(?,?,?,?,?)", (app_id, 256, 0.5, 64, 1),
        )

    response = client.delete(f"/api/apps/{app_id}/resource-limits", headers=AUTH)

    assert response.status_code == 200
    assert response.json()["configured"] is False
    assert response.json()["limits"] == {
        "memory_mib": 768, "cpu_cores": 1.5, "pids": 160,
    }
    with hosting.database() as connection:
        row = connection.execute(
            "SELECT 1 FROM workload_resource_limits WHERE app_id=?", (app_id,)
        ).fetchone()
    assert row is None
    assert client.delete(f"/api/apps/{app_id}/resource-limits").status_code == 401


def test_resource_limits_reject_static_applications(client):
    app_id = "c" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (app_id, "Static", "static", "website", "static", "active", 1, "d" * 32),
        )
    response = client.get(f"/api/apps/{app_id}/resource-limits", headers=AUTH)
    assert response.status_code == 400



def test_metrics_alerts_api_opens_after_three_high_samples_and_requires_authentication(
    client, monkeypatch
):
    app_id = _create_active_workload()
    timestamp = iter((301, 302, 303))
    monkeypatch.setattr(hosting.runner, "metrics", lambda _app_id: {
        "available": True, "cpu_percent": 95.0, "memory_usage_bytes": 1024,
        "memory_limit_bytes": 4096, "memory_percent": 25.0,
        "network_rx_bytes": 10, "network_tx_bytes": 20,
        "block_read_bytes": 30, "block_write_bytes": 40, "process_count": 2,
        "sampled_at": next(timestamp),
    })
    for _ in range(3):
        assert client.get(f"/api/apps/{app_id}/metrics", headers=AUTH).status_code == 200
    response = client.get(f"/api/apps/{app_id}/alerts", headers=AUTH)
    assert response.status_code == 200
    assert response.json()["items"][0]["metric"] == "cpu_percent"
    assert response.json()["items"][0]["status"] == "active"
    assert client.get(f"/api/apps/{app_id}/alerts").status_code == 401
    assert client.get(f"/api/apps/{app_id}/alerts?limit=101", headers=AUTH).status_code == 400



def test_backup_api_rejects_running_dynamic_workload(client, monkeypatch):
    app_id = _create_active_workload()
    monkeypatch.setattr(hosting.runner, "status", lambda _app_id: {
        "state": "running", "running": True,
    })
    response = client.get(f"/api/apps/{app_id}/backup", headers=AUTH)
    assert response.status_code == 409
    assert "Stop the dynamic workload" in response.json()["detail"]
    assert client.get(f"/api/apps/{app_id}/backup").status_code == 401

def test_restart_rejects_static_website_without_calling_runner(client, monkeypatch):
    static_id = "c" * 32
    release_id = "d" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (static_id, "Static", "static-restart", "website", "static", "deployed", 1, release_id),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,"
            "container_name,port,active) VALUES(?,?,?,?,?,?,?,?,1)",
            ("e" * 32, static_id, 1, "static",
             "sites/" + static_id + "/releases/" + release_id, "running", None, None),
        )

    def unexpected_start(*_args, **_kwargs):
        raise AssertionError("Static website restart must not invoke the workload runner.")

    monkeypatch.setattr(hosting.runner, "start", unexpected_start)
    response = client.post(f"/api/apps/{static_id}/restart", headers=AUTH)

    assert response.status_code == 400
    assert response.json()["detail"] == "Static websites do not have a process to restart."

def test_stop_rejects_static_website_without_calling_runner(client, monkeypatch):
    static_id = "f" * 32
    release_id = "a" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (static_id, "Static", "static-stop", "website", "static", "deployed", 1, release_id),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,"
            "container_name,port,active) VALUES(?,?,?,?,?,?,?,?,1)",
            ("b" * 32, static_id, 1, "static",
             "sites/" + static_id + "/releases/" + release_id, "running", None, None),
        )

    def unexpected_stop(*_args, **_kwargs):
        raise AssertionError("Static website stop must not invoke the workload runner.")

    monkeypatch.setattr(hosting.runner, "stop", unexpected_stop)
    response = client.post(f"/api/apps/{static_id}/stop", headers=AUTH)

    assert response.status_code == 400
    assert response.json()["detail"] == "Static websites do not have a process to stop."
    with hosting.database() as connection:
        app_state = connection.execute(
            "SELECT state FROM apps WHERE id=?", (static_id,)
        ).fetchone()["state"]
        deployment_state = connection.execute(
            "SELECT state FROM workload_deployments WHERE app_id=?", (static_id,)
        ).fetchone()["state"]
    assert app_state == "deployed"
    assert deployment_state == "running"



def test_health_recovery_is_opt_in_and_configuration_is_bounded(client):
    app_id = _create_active_workload()
    url = f"/api/apps/{app_id}/health-recovery"

    default = client.get(url, headers=AUTH)
    assert default.status_code == 200
    assert default.json()["recovery"]["enabled"] is False
    assert default.json()["recovery"]["failure_threshold"] == 3
    assert default.json()["max_attempts_per_hour"] == 3

    configured = client.put(url, headers=AUTH, json={
        "enabled": True,
        "failure_threshold": 4,
        "check_interval_seconds": 45,
        "cooldown_seconds": 600,
    })
    assert configured.status_code == 200
    assert configured.json()["recovery"]["enabled"] is True
    assert configured.json()["recovery"]["failure_threshold"] == 4
    assert configured.json()["recovery"]["check_interval_seconds"] == 45

    invalid = client.put(url, headers=AUTH, json={
        "enabled": True,
        "failure_threshold": 1,
        "check_interval_seconds": 2,
        "cooldown_seconds": 10,
    })
    assert invalid.status_code == 422
    assert client.get(url).status_code == 401


def test_health_recovery_restarts_only_after_consecutive_failed_probes(client, monkeypatch):
    app_id = _create_active_workload()
    url = f"/api/apps/{app_id}/health-recovery"
    assert client.put(url, headers=AUTH, json={
        "enabled": True,
        "failure_threshold": 3,
        "check_interval_seconds": 30,
        "cooldown_seconds": 300,
    }).status_code == 200

    calls = []
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {
        "running": True, "state": "running",
    })

    def unhealthy(_port, _config, timeout=None):
        raise hosting.RunnerError("HTTP health probe failed")

    monkeypatch.setattr(hosting.runner, "_wait_for_http", unhealthy)
    monkeypatch.setattr(hosting, "start", lambda aid: calls.append(aid))

    assert hosting.health_recovery_cycle(now=100) == 0
    assert hosting.health_recovery_cycle(now=131) == 0
    assert calls == []
    assert hosting.health_recovery_cycle(now=162) == 1
    assert calls == [app_id]

    state = client.get(url, headers=AUTH).json()["recovery"]
    assert state["consecutive_failures"] == 0
    assert state["last_status"] == "recovered"


def test_health_recovery_never_starts_a_manually_stopped_workload(client, monkeypatch):
    app_id = _create_active_workload()
    url = f"/api/apps/{app_id}/health-recovery"
    assert client.put(url, headers=AUTH, json={"enabled": True}).status_code == 200

    calls = []
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {
        "running": False, "state": "stopped",
    })
    monkeypatch.setattr(hosting.runner, "_wait_for_http", lambda *_args, **_kwargs: (
        _ for _ in ()
    ).throw(AssertionError("must not probe a stopped workload")))
    monkeypatch.setattr(hosting, "start", lambda aid: calls.append(aid))

    assert hosting.health_recovery_cycle(now=100) == 0
    assert calls == []
    state = client.get(url, headers=AUTH).json()["recovery"]
    assert state["last_status"] == "not_running"
    assert state["consecutive_failures"] == 0


def test_health_recovery_stops_after_three_attempts_per_hour(client, monkeypatch):
    app_id = _create_active_workload()
    url = f"/api/apps/{app_id}/health-recovery"
    assert client.put(url, headers=AUTH, json={
        "enabled": True,
        "failure_threshold": 2,
        "check_interval_seconds": 15,
        "cooldown_seconds": 60,
    }).status_code == 200

    attempts = []
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {
        "running": True, "state": "running",
    })
    monkeypatch.setattr(hosting.runner, "_wait_for_http", lambda *_args, **_kwargs: (
        _ for _ in ()
    ).throw(hosting.RunnerError("unhealthy")))

    def failed_start(aid):
        attempts.append(aid)
        raise hosting.HTTPException(503, "restart failed")

    monkeypatch.setattr(hosting, "start", failed_start)
    for instant in (100, 115, 175, 190, 250, 265, 325, 340):
        hosting.health_recovery_cycle(now=instant)

    assert attempts == [app_id, app_id, app_id]
    state = client.get(url, headers=AUTH).json()["recovery"]
    assert state["last_status"] == "attempt_limit"


def test_health_recovery_is_not_available_for_static_or_bot_workloads(client):
    static_id = "c" * 32
    bot_id = "f" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (static_id, "Static", "static-recovery", "website", "static", "deployed", 1, "d" * 32),
        )
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (bot_id, "Bot", "bot-recovery", "telegram_bot", "node", "running", 1, "e" * 32),
        )
    assert client.get(f"/api/apps/{static_id}/health-recovery", headers=AUTH).status_code == 400
    assert client.put(f"/api/apps/{bot_id}/health-recovery", headers=AUTH, json={
        "enabled": True,
    }).status_code == 400
