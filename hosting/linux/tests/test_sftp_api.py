import pytest
from fastapi.testclient import TestClient

import app.main as hosting
from app.sftp_store import SFTPStore


TOKEN = "a" * 64
AUTH = {"Authorization": "Bearer " + TOKEN}
PASSWORD = "a-strong-sftp-password-2026"


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(hosting, "TOKEN", TOKEN)
    monkeypatch.setattr(hosting, "ROOT", tmp_path / "hosting")
    monkeypatch.setattr(hosting, "sftp_store", SFTPStore(tmp_path / "sftp"))
    return TestClient(hosting.app)


def test_sftp_management_requires_hosting_api_authentication(client):
    response = client.get("/api/sftp/status")
    assert response.status_code == 401


def test_sftp_user_lifecycle_and_safe_defaults(client, tmp_path):
    status = client.get("/api/sftp/status", headers=AUTH)
    assert status.status_code == 200
    assert status.json()["enabled"] is False
    assert status.json()["listening"] is False

    created = client.post(
        "/api/sftp/users",
        headers=AUTH,
        json={"username": "alice", "password": PASSWORD},
    )
    assert created.status_code == 200
    assert created.json()["user"]["writable"] == 0
    assert created.json()["user"]["enabled"] == 1
    assert "password" not in created.json()["user"]

    listed = client.get("/api/sftp/users", headers=AUTH)
    assert listed.status_code == 200
    assert [item["username"] for item in listed.json()["items"]] == ["alice"]
    assert "password_hash" not in listed.text
    assert (tmp_path / "sftp" / "users" / "alice").is_dir()

    enabled = client.post("/api/sftp/enable", headers=AUTH)
    assert enabled.status_code == 200
    assert enabled.json()["enabled"] is True

    updated = client.patch(
        "/api/sftp/users/alice",
        headers=AUTH,
        json={"writable": True, "enabled": False},
    )
    assert updated.status_code == 200
    assert updated.json()["user"]["writable"] == 1
    assert updated.json()["user"]["enabled"] == 0

    deleted = client.delete("/api/sftp/users/alice", headers=AUTH)
    assert deleted.status_code == 200
    assert deleted.json()["deleted"] is True
    assert not (tmp_path / "sftp" / "users" / "alice").exists()

    disabled = client.post("/api/sftp/disable", headers=AUTH)
    assert disabled.status_code == 200
    assert disabled.json()["enabled"] is False


def test_sftp_public_key_management_api(client):
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ed25519

    client.post(
        "/api/sftp/users",
        headers=AUTH,
        json={"username": "alice", "password": PASSWORD},
    )
    private_key = ed25519.Ed25519PrivateKey.generate()
    public_key = private_key.public_key().public_bytes(
        serialization.Encoding.OpenSSH,
        serialization.PublicFormat.OpenSSH,
    ).decode("utf-8")

    created = client.post(
        "/api/sftp/users/alice/keys",
        headers=AUTH,
        json={"public_key": public_key},
    )
    assert created.status_code == 200
    assert created.json()["key"]["key_type"] == "ssh-ed25519"
    assert created.json()["password_authentication"] == "disabled_for_account"

    listed = client.get("/api/sftp/users/alice/keys", headers=AUTH)
    assert listed.status_code == 200
    assert len(listed.json()["items"]) == 1
    assert public_key not in listed.text

    duplicate = client.post(
        "/api/sftp/users/alice/keys",
        headers=AUTH,
        json={"public_key": public_key},
    )
    assert duplicate.status_code == 409

    key_id = created.json()["key"]["id"]
    deleted = client.delete(
        f"/api/sftp/users/alice/keys/{key_id}",
        headers=AUTH,
    )
    assert deleted.status_code == 200
    assert client.get("/api/sftp/users/alice/keys", headers=AUTH).json()["items"] == []


def test_sftp_public_key_api_rejects_invalid_keys_and_unknown_users(client):
    missing = client.post(
        "/api/sftp/users/missing/keys",
        headers=AUTH,
        json={"public_key": "ssh-ed25519 " + "A" * 100},
    )
    assert missing.status_code == 404

    client.post(
        "/api/sftp/users",
        headers=AUTH,
        json={"username": "alice", "password": PASSWORD},
    )
    invalid = client.post(
        "/api/sftp/users/alice/keys",
        headers=AUTH,
        json={"public_key": "not-a-valid-ssh-key " + "A" * 100},
    )
    assert invalid.status_code == 400


def test_sftp_api_rejects_weak_passwords_and_invalid_usernames(client):
    weak = client.post(
        "/api/sftp/users",
        headers=AUTH,
        json={"username": "alice", "password": "short"},
    )
    assert weak.status_code == 422

    invalid = client.post(
        "/api/sftp/users",
        headers=AUTH,
        json={"username": "../escape", "password": PASSWORD},
    )
    assert invalid.status_code == 422


def test_sftp_user_update_requires_a_change_and_unknown_users_return_404(client):
    client.post(
        "/api/sftp/users",
        headers=AUTH,
        json={"username": "alice", "password": PASSWORD},
    )
    empty = client.patch("/api/sftp/users/alice", headers=AUTH, json={})
    assert empty.status_code == 400
    missing = client.patch(
        "/api/sftp/users/missing",
        headers=AUTH,
        json={"enabled": False},
    )
    assert missing.status_code == 404
