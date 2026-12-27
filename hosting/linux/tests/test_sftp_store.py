import pytest

from app.sftp_store import SFTPStore, SFTPUserError


PASSWORD = "A-long-and-unique-password-2026"


def test_user_passwords_are_hashed_and_accounts_are_isolated(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    created = store.create_user("alice", PASSWORD)

    assert created["username"] == "alice"
    assert created["writable"] == 0
    assert created["enabled"] == 1
    assert store.verify_password("alice", PASSWORD)
    assert not store.verify_password("alice", "incorrect-password")
    assert not store.verify_password("missing", "incorrect-password")
    assert (tmp_path / "sftp" / "users" / "alice").is_dir()

    with store._database() as connection:
        row = connection.execute(
            "SELECT password_salt,password_hash FROM sftp_users WHERE username='alice'"
        ).fetchone()
    assert PASSWORD.encode() not in bytes(row["password_hash"])
    assert len(row["password_salt"]) == 16
    assert len(row["password_hash"]) == 32


def test_user_validation_and_duplicate_accounts(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    with pytest.raises(SFTPUserError):
        store.create_user("../escape", PASSWORD)
    with pytest.raises(SFTPUserError):
        store.create_user("alice", "short")
    store.create_user("alice", PASSWORD)
    with pytest.raises(SFTPUserError) as error:
        store.create_user("alice", "Another-long-password-2026")
    assert error.value.status_code == 409
    assert not (tmp_path / "escape").exists()


def test_user_update_disable_password_and_delete(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    store.create_user("alice", PASSWORD)
    updated = store.update_user(
        "alice", writable=True, enabled=False,
        password="A-different-long-password-2026",
    )
    assert updated["writable"] == 1
    assert updated["enabled"] == 0
    assert not store.verify_password("alice", PASSWORD)
    assert not store.verify_password("alice", "A-different-long-password-2026")
    store.update_user("alice", enabled=True)
    assert store.verify_password("alice", "A-different-long-password-2026")
    store.delete_user("alice")
    assert store.get_user("alice") is None
    assert not (tmp_path / "sftp" / "users" / "alice").exists()


def test_public_key_registration_enables_key_auth_and_disables_password_fallback(tmp_path):
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ed25519

    store = SFTPStore(tmp_path / "sftp")
    store.create_user("alice", PASSWORD)
    private_key = ed25519.Ed25519PrivateKey.generate()
    public_key = private_key.public_key().public_bytes(
        serialization.Encoding.OpenSSH,
        serialization.PublicFormat.OpenSSH,
    ).decode("utf-8")

    created = store.add_public_key("alice", public_key)
    assert created["key_type"] == "ssh-ed25519"
    assert created["fingerprint"].startswith("SHA256:")
    assert store.verify_public_key("alice", public_key.strip())
    other_key = ed25519.Ed25519PrivateKey.generate().public_key().public_bytes(
        serialization.Encoding.OpenSSH,
        serialization.PublicFormat.OpenSSH,
    ).decode("utf-8")
    assert not store.verify_public_key("alice", other_key.strip())
    assert not store.verify_password("alice", PASSWORD)
    assert store.list_public_keys("alice")[0]["id"] == created["id"]

    with pytest.raises(SFTPUserError) as duplicate:
        store.add_public_key("alice", public_key)
    assert duplicate.value.status_code == 409

    store.remove_public_key("alice", created["id"])
    assert store.list_public_keys("alice") == []
    # Once an account opts into key-only authentication, removing its last key
    # must not silently re-enable password authentication.
    assert not store.verify_password("alice", PASSWORD)
    assert store.get_user("alice")["key_auth_required"] == 1


def test_public_key_registration_rejects_invalid_key_and_missing_user(tmp_path):
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    store = SFTPStore(tmp_path / "sftp")
    with pytest.raises(SFTPUserError) as missing:
        store.add_public_key("missing", "ssh-ed25519 " + "A" * 100)
    assert missing.value.status_code == 404
    store.create_user("alice", PASSWORD)
    with pytest.raises(SFTPUserError):
        store.add_public_key("alice", "not-an-ssh-key")

    weak_key = rsa.generate_private_key(public_exponent=65537, key_size=1024)
    weak_public = weak_key.public_key().public_bytes(
        serialization.Encoding.OpenSSH,
        serialization.PublicFormat.OpenSSH,
    ).decode("utf-8")
    with pytest.raises(SFTPUserError, match="at least 2048 bits"):
        store.add_public_key("alice", weak_public)


def test_service_defaults_disabled_and_reports_heartbeat_and_fingerprint(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    status = store.status(8022)
    assert status["enabled"] is False
    assert status["listening"] is False
    assert status["user_count"] == 0
    assert status["host_key_fingerprint"] is None

    store.update_runtime(False, fingerprint="SHA256:test-fingerprint")
    store.set_enabled(True)
    status = store.status(8022)
    assert status["enabled"] is True
    assert status["online"] is True
    assert status["listening"] is False
    assert status["host_key_fingerprint"] == "SHA256:test-fingerprint"


def test_storage_permissions_are_private(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    store.create_user("alice", PASSWORD)
    assert (tmp_path / "sftp").stat().st_mode & 0o777 == 0o700
    assert (tmp_path / "sftp" / "users").stat().st_mode & 0o777 == 0o700
    assert (tmp_path / "sftp" / "users" / "alice").stat().st_mode & 0o777 == 0o700
    assert (tmp_path / "sftp" / "sftp.sqlite3").stat().st_mode & 0o777 == 0o600


def test_existing_runtime_database_is_migrated_for_host_key_fingerprint(tmp_path):
    import sqlite3

    root = tmp_path / "sftp"
    root.mkdir()
    connection = sqlite3.connect(root / "sftp.sqlite3")
    connection.execute(
        "CREATE TABLE sftp_runtime ("
        "id INTEGER PRIMARY KEY CHECK(id=1), listening INTEGER NOT NULL, "
        "heartbeat INTEGER NOT NULL, error TEXT)"
    )
    connection.execute(
        "CREATE TABLE sftp_users ("
        "username TEXT PRIMARY KEY, password_salt BLOB NOT NULL, "
        "password_hash BLOB NOT NULL, writable INTEGER NOT NULL DEFAULT 0, "
        "enabled INTEGER NOT NULL DEFAULT 1, created INTEGER NOT NULL, updated INTEGER NOT NULL)"
    )
    connection.commit()
    connection.close()

    store = SFTPStore(root)
    status = store.status(8022)
    assert status["host_key_fingerprint"] is None
    with store._database() as connection:
        columns = {
            row["name"] for row in connection.execute("PRAGMA table_info(sftp_runtime)")
        }
    assert "host_key_fingerprint" in columns
    with store._database() as connection:
        user_columns = {
            row["name"] for row in connection.execute("PRAGMA table_info(sftp_users)")
        }
    assert "key_auth_required" in user_columns

def test_sftp_storage_root_rejects_a_symbolic_link(tmp_path):
    target = tmp_path / "real-sftp"
    target.mkdir()
    link = tmp_path / "sftp-link"
    link.symlink_to(target, target_is_directory=True)

    store = SFTPStore(link)
    with pytest.raises(RuntimeError, match="storage root must not be a symbolic link"):
        store.list_users()
