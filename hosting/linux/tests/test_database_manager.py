import os

import pytest
from fastapi.testclient import TestClient

import app.main as hosting


TOKEN = "b" * 64
AUTH = {"Authorization": "Bearer " + TOKEN}
APP_ID = "a" * 32


@pytest.fixture
def client(tmp_path, monkeypatch):
    root = tmp_path / "hosting"
    monkeypatch.setattr(hosting, "TOKEN", TOKEN)
    monkeypatch.setattr(hosting, "ROOT", root)
    monkeypatch.setattr(hosting, "DB", root / "state" / "hosting.sqlite3")
    monkeypatch.setattr(hosting, "CADDY_ENABLED", False)
    return TestClient(hosting.app)


def seed_app(runtime="node", state="stopped"):
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) VALUES(?,?,?,?,?,?,?,?)",
            (APP_ID, "Example", "example", "website", runtime, state, 1, "d" * 32),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,container_name,port,active) "
            "VALUES(?,?,?,?,?,?,?,?,1)",
            ("d" * 32, APP_ID, 1, runtime, "workloads/" + APP_ID + "/" + "d" * 32,
             state, "pocketlink-" + APP_ID, 43210),
        )


def test_database_manager_create_list_and_delete(client, monkeypatch):
    seed_app()
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {"running": False, "state": "exited"})
    url = f"/api/apps/{APP_ID}/databases"

    created = client.post(url, headers=AUTH, json={"name": "appdata"})
    assert created.status_code == 200
    assert created.json()["created"] is True
    assert created.json()["database"]["name"] == "appdata"
    path = hosting.ROOT / "app-data" / APP_ID / "databases" / "appdata.sqlite3"
    assert path.is_file()
    assert path.read_bytes().startswith(b"SQLite format 3")
    assert os.stat(path).st_mode & 0o777 == 0o600

    listed = client.get(url, headers=AUTH)
    assert listed.status_code == 200
    assert listed.json()["items"][0]["name"] == "appdata"

    deleted = client.delete(url + "/appdata", headers=AUTH)
    assert deleted.status_code == 200
    assert deleted.json()["deleted"] is True
    assert not path.exists()
    assert client.get(url, headers=AUTH).json()["items"] == []


def test_database_manager_requires_auth_and_rejects_invalid_names(client):
    seed_app()
    url = f"/api/apps/{APP_ID}/databases"
    assert client.get(url).status_code == 401
    assert client.post(url, json={"name": "appdata"}).status_code == 401
    assert client.post(url, headers=AUTH, json={"name": "../outside"}).status_code == 422
    assert client.post(url, headers=AUTH, json={"name": "UpperCase"}).status_code == 422


def test_database_manager_rejects_duplicates_and_static_apps(client):
    seed_app()
    url = f"/api/apps/{APP_ID}/databases"
    assert client.post(url, headers=AUTH, json={"name": "main"}).status_code == 200
    assert client.post(url, headers=AUTH, json={"name": "main"}).status_code == 409

    static_id = "c" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) VALUES(?,?,?,?,?,?,?,?)",
            (static_id, "Static", "static-site", "website", "static", "deployed", 1, "e" * 32),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,container_name,port,active) "
            "VALUES(?,?,?,?,?,?,?,?,1)",
            ("e" * 32, static_id, 1, "static", "sites/" + static_id, "running", None, None),
        )
    assert client.get(f"/api/apps/{static_id}/databases", headers=AUTH).status_code == 400


def test_database_delete_is_blocked_while_workload_is_running(client, monkeypatch):
    seed_app(state="running")
    url = f"/api/apps/{APP_ID}/databases"
    assert client.post(url, headers=AUTH, json={"name": "live"}).status_code == 200
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {"running": True, "state": "running"})
    response = client.delete(url + "/live", headers=AUTH)
    assert response.status_code == 409
    assert (hosting.ROOT / "app-data" / APP_ID / "databases" / "live.sqlite3").is_file()


def test_database_manager_rejects_symlinked_storage(client, tmp_path):
    seed_app()
    outside = tmp_path / "outside"
    outside.mkdir()
    base = hosting.ROOT / "app-data"
    base.mkdir(parents=True)
    (base / APP_ID).symlink_to(outside, target_is_directory=True)
    response = client.post(f"/api/apps/{APP_ID}/databases", headers=AUTH, json={"name": "escape"})
    assert response.status_code == 503
    assert list(outside.iterdir()) == []
