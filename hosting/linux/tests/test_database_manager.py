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


def test_database_query_is_read_only_and_returns_bounded_rows(client):
    seed_app()
    url = f"/api/apps/{APP_ID}/databases"
    assert client.post(url, headers=AUTH, json={"name": "querydb"}).status_code == 200
    path = hosting.ROOT / "app-data" / APP_ID / "databases" / "querydb.sqlite3"
    import sqlite3
    connection = sqlite3.connect(path)
    connection.execute("CREATE TABLE records(id INTEGER PRIMARY KEY, value TEXT)")
    connection.executemany("INSERT INTO records(value) VALUES(?)", [(f"row-{i}",) for i in range(5)])
    connection.commit()
    connection.close()

    query_url = url + "/querydb/query"
    assert client.post(query_url, json={"query": "SELECT * FROM records"}).status_code == 401
    response = client.post(query_url, headers=AUTH, json={
        "query": "SELECT id, value FROM records ORDER BY id",
        "max_rows": 2,
    })
    assert response.status_code == 200
    assert response.json()["columns"] == ["id", "value"]
    assert response.json()["rows"] == [[1, "row-0"], [2, "row-1"]]
    assert response.json()["truncated"] is True
    exact = client.post(query_url, headers=AUTH, json={
        "query": "SELECT * FROM records LIMIT 2",
        "max_rows": 2,
    })
    assert exact.json()["truncated"] is False



def test_database_schema_inspection_returns_bounded_table_columns(client):
    seed_app()
    url = f"/api/apps/{APP_ID}/databases"
    assert client.post(url, headers=AUTH, json={"name": "schema"}).status_code == 200
    path = hosting.ROOT / "app-data" / APP_ID / "databases" / "schema.sqlite3"
    import sqlite3
    connection = sqlite3.connect(path)
    connection.execute(
        'CREATE TABLE "records" (id INTEGER PRIMARY KEY, title TEXT NOT NULL, note TEXT DEFAULT \'n/a\')'
    )
    connection.execute("CREATE INDEX idx_records_title ON records(title)")
    connection.commit()
    connection.close()

    schema_url = url + "/schema/schema"
    assert client.get(schema_url).status_code == 401
    response = client.get(schema_url, headers=AUTH)
    assert response.status_code == 200
    result = response.json()
    assert result["table_count"] == 1
    assert result["truncated"] is False
    assert result["tables"][0]["name"] == "records"
    assert result["tables"][0]["columns"] == [
        {"name": "id", "type": "INTEGER", "not_null": False, "primary_key": True, "default": None},
        {"name": "title", "type": "TEXT", "not_null": True, "primary_key": False, "default": None},
        {"name": "note", "type": "TEXT", "not_null": False, "primary_key": False, "default": "'n/a'"},
    ]


def test_database_schema_inspection_rejects_invalid_names_and_static_apps(client):
    seed_app()
    assert client.get(f"/api/apps/{APP_ID}/databases/invalid.name/schema", headers=AUTH).status_code == 400
    static_id = "e" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) VALUES(?,?,?,?,?,?,?,?)",
            (static_id, "Static", "static-schema", "website", "static", "ready", 1, None),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,container_name,port,active) "
            "VALUES(?,?,?,?,?,?,?,?,1)",
            ("f" * 32, static_id, 1, "static", "sites/" + static_id, "ready", None, None),
        )
    assert client.get(f"/api/apps/{static_id}/databases/demo/schema", headers=AUTH).status_code == 400

def test_database_query_rejects_mutations_and_multiple_statements(client):
    seed_app()
    url = f"/api/apps/{APP_ID}/databases"
    assert client.post(url, headers=AUTH, json={"name": "safe"}).status_code == 200
    path = hosting.ROOT / "app-data" / APP_ID / "databases" / "safe.sqlite3"
    import sqlite3
    connection = sqlite3.connect(path)
    connection.execute("CREATE TABLE records(value TEXT)")
    connection.execute("INSERT INTO records VALUES('preserve')")
    connection.commit()
    connection.close()

    query_url = url + "/safe/query"
    denied = client.post(query_url, headers=AUTH, json={
        "query": "DELETE FROM records",
    })
    assert denied.status_code == 400
    multiple = client.post(query_url, headers=AUTH, json={
        "query": "SELECT * FROM records; DELETE FROM records",
    })
    assert multiple.status_code == 400
    read = client.post(query_url, headers=AUTH, json={
        "query": "SELECT value FROM records",
    })
    assert read.status_code == 200
    assert read.json()["rows"] == [["preserve"]]
