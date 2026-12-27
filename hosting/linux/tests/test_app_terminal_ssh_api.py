import pytest
from fastapi.testclient import TestClient
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519

import app.main as hosting


TOKEN = "e" * 64
AUTH = {"Authorization": "Bearer " + TOKEN}


@pytest.fixture
def client(tmp_path, monkeypatch):
    root = tmp_path / "hosting"
    monkeypatch.setattr(hosting, "TOKEN", TOKEN)
    monkeypatch.setattr(hosting, "ROOT", root)
    monkeypatch.setattr(hosting, "DB", root / "state" / "hosting.sqlite3")
    return TestClient(hosting.app)


def create_app():
    app_id = "f" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (app_id, "SSH test", "ssh-test-app", "website", "node", "stopped", 1, None),
        )
    return app_id


def make_public_key():
    private = ed25519.Ed25519PrivateKey.generate()
    return private.public_key().public_bytes(
        serialization.Encoding.OpenSSH,
        serialization.PublicFormat.OpenSSH,
    ).decode("ascii")


def test_app_terminal_ssh_key_lifecycle_is_app_scoped_and_write_only(client):
    app_id = create_app()
    public_key = make_public_key()
    response = client.post(
        f"/api/apps/{app_id}/terminal/ssh-keys",
        headers=AUTH,
        json={"public_key": public_key},
    )
    assert response.status_code == 200
    created = response.json()
    assert created["username"] == "ssh-test-app"
    assert created["port"] == hosting.SSH_TERMINAL_PORT
    assert created["key"]["fingerprint"].startswith("SHA256:")
    assert hosting._validate_app_terminal_ssh_key("ssh-test-app", public_key)
    assert not hosting._validate_app_terminal_ssh_key("other-app", public_key)
    key_id = created["key"]["id"]

    listed = client.get(f"/api/apps/{app_id}/terminal/ssh-keys", headers=AUTH)
    assert listed.status_code == 200
    assert listed.json()["items"][0]["id"] == key_id
    assert "public_key" not in listed.json()["items"][0]

    duplicate = client.post(
        f"/api/apps/{app_id}/terminal/ssh-keys",
        headers=AUTH,
        json={"public_key": public_key},
    )
    assert duplicate.status_code == 409

    other_app = "1" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (other_app, "Other app", "other-app", "website", "node", "stopped", 1, None),
        )
    assert client.get(
        f"/api/apps/{other_app}/terminal/ssh-keys", headers=AUTH
    ).json()["items"] == []

    revoked = client.delete(
        f"/api/apps/{app_id}/terminal/ssh-keys/{key_id}", headers=AUTH
    )
    assert revoked.status_code == 200
    assert not hosting._validate_app_terminal_ssh_key("ssh-test-app", public_key)
    assert client.get(
        f"/api/apps/{app_id}/terminal/ssh-keys", headers=AUTH
    ).json()["items"] == []


def test_app_terminal_ssh_key_rejects_static_apps_and_invalid_keys(client):
    app_id = "2" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (app_id, "Static", "static-app", "website", "static", "stopped", 1, None),
        )
    response = client.post(
        f"/api/apps/{app_id}/terminal/ssh-keys",
        headers=AUTH,
        json={"public_key": "not-a-valid-public-key" * 8},
    )
    assert response.status_code == 409

    dynamic_id = create_app()
    invalid = client.post(
        f"/api/apps/{dynamic_id}/terminal/ssh-keys",
        headers=AUTH,
        json={"public_key": "not-a-valid-public-key" * 8},
    )
    assert invalid.status_code == 400


def test_ssh_terminal_rejects_exec_subsystem_and_missing_pty_before_container_start():
    import asyncio

    class Writer:
        def write(self, payload):
            self.payload = payload

    class FakeProcess:
        def __init__(self, *, command=None, subsystem=None, term_type="xterm"):
            self.command = command
            self.subsystem = subsystem
            self.term_type = term_type
            self.stderr = Writer()
            self.exit_code = None

        def exit(self, code):
            self.exit_code = code

    for process in (
        FakeProcess(command="id"),
        FakeProcess(subsystem="sftp"),
        FakeProcess(term_type=None),
    ):
        asyncio.run(hosting._run_app_terminal_ssh(process))
        assert process.exit_code == 126
        assert b"Only an interactive PTY shell" in process.stderr.payload
