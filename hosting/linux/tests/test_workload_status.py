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
    monkeypatch.setattr(hosting.runner, "restart", lambda _app_id: None)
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

