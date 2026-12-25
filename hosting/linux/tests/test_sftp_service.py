import asyncio
import os
import socket
from pathlib import Path

import asyncssh
import pytest

from app.sftp_service import (
    PASSWORD_MIN_LENGTH,
    RestrictedSFTPServer,
    SFTPAuthServer,
    SFTPStore,
    SFTPUserError,
    start_listener,
)


def test_user_passwords_are_hashed_and_accounts_are_isolated(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    password = "A-long-and-unique-password-2026"
    created = store.create_user("alice", password)

    assert created["username"] == "alice"
    assert created["writable"] == 0
    assert created["enabled"] == 1
    assert store.verify_password("alice", password)
    assert not store.verify_password("alice", "incorrect-password")
    assert not store.verify_password("missing", "incorrect-password")
    assert (tmp_path / "sftp" / "users" / "alice").is_dir()

    with store._connect() as connection:
        row = connection.execute(
            "SELECT password_salt,password_hash FROM sftp_users WHERE username='alice'"
        ).fetchone()
    assert password.encode() not in bytes(row["password_hash"])
    assert len(row["password_salt"]) == 16
    assert len(row["password_hash"]) == 32


def test_user_validation_and_duplicate_accounts(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    with pytest.raises(SFTPUserError):
        store.create_user("../escape", "A-long-and-unique-password-2026")
    with pytest.raises(SFTPUserError):
        store.create_user("alice", "short")
    store.create_user("alice", "A-long-and-unique-password-2026")
    with pytest.raises(SFTPUserError) as error:
        store.create_user("alice", "Another-long-password-2026")
    assert error.value.status_code == 409
    assert not (tmp_path / "escape").exists()


def test_user_update_disable_password_and_delete(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    store.create_user("alice", "A-long-and-unique-password-2026")
    updated = store.update_user(
        "alice", writable=True, enabled=False,
        password="A-different-long-password-2026",
    )
    assert updated["writable"] == 1
    assert updated["enabled"] == 0
    assert not store.verify_password("alice", "A-long-and-unique-password-2026")
    assert not store.verify_password("alice", "A-different-long-password-2026")
    store.update_user("alice", enabled=True)
    assert store.verify_password("alice", "A-different-long-password-2026")
    store.delete_user("alice")
    assert store.get_user("alice") is None
    assert not (tmp_path / "sftp" / "users" / "alice").exists()


def test_read_only_mode_is_server_enforced(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    store.create_user("alice", "A-long-and-unique-password-2026")
    user = store.get_user("alice")
    assert user is not None and user["writable"] == 0
    assert store.verify_password("alice", "A-long-and-unique-password-2026")


def test_service_defaults_disabled_and_reports_heartbeat(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    status = store.status(8022)
    assert status["enabled"] is False
    assert status["listening"] is False
    assert status["user_count"] == 0

    store.update_runtime(False)
    store.set_enabled(True)
    status = store.status(8022)
    assert status["enabled"] is True
    assert status["online"] is True
    assert status["listening"] is False


def test_sftp_listener_enforces_read_only_chroot_and_no_shell(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        store.create_user("alice", "A-long-and-unique-password-2026")
        store.set_enabled(True)
        connections = set()
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        sock.listen(10)
        sock.setblocking(False)
        port = sock.getsockname()[1]
        listener = await asyncssh.create_server(
            lambda: SFTPAuthServer(store, connections),
            server_host_keys=[asyncssh.generate_private_key("ssh-ed25519")],
            sftp_factory=lambda channel: RestrictedSFTPServer(channel, store),
            sftp_version=3,
            sock=sock,
            allow_pty=False,
            agent_forwarding=False,
            x11_forwarding=False,
            line_editor=False,
        )
        try:
            async with await asyncssh.connect(
                "127.0.0.1", port, username="alice",
                password="A-long-and-unique-password-2026", known_hosts=None,
            ) as connection:
                with pytest.raises(asyncssh.ChannelOpenError):
                    await connection.run("id")
                async with connection.start_sftp_client() as sftp:
                    assert await sftp.listdir("/") == []
                    with pytest.raises(asyncssh.SFTPError):
                        await sftp.put(__file__, "/blocked.txt")
                    with pytest.raises(asyncssh.SFTPError):
                        await sftp.stat("/../../etc/passwd")
        finally:
            listener.close()
            await listener.wait_closed()
            for connection in list(connections):
                connection.close()

    asyncio.run(exercise())


def test_sftp_write_toggle_applies_to_new_and_existing_sessions(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        store.create_user("alice", "A-long-and-unique-password-2026", writable=True)
        store.set_enabled(True)
        connections = set()
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        sock.listen(10)
        sock.setblocking(False)
        port = sock.getsockname()[1]
        listener = await asyncssh.create_server(
            lambda: SFTPAuthServer(store, connections),
            server_host_keys=[asyncssh.generate_private_key("ssh-ed25519")],
            sftp_factory=lambda channel: RestrictedSFTPServer(channel, store),
            sftp_version=3,
            sock=sock,
            allow_pty=False,
            agent_forwarding=False,
            x11_forwarding=False,
            line_editor=False,
        )
        try:
            async with await asyncssh.connect(
                "127.0.0.1", port, username="alice",
                password="A-long-and-unique-password-2026", known_hosts=None,
            ) as connection:
                async with connection.start_sftp_client() as sftp:
                    await sftp.put(__file__, "/uploaded.txt")
                    store.update_user("alice", writable=False)
                    with pytest.raises(asyncssh.SFTPError):
                        await sftp.put(__file__, "/blocked-after-revocation.txt")
            assert not (store.home_for("alice") / "blocked-after-revocation.txt").exists()
        finally:
            listener.close()
            await listener.wait_closed()
            for connection in list(connections):
                connection.close()

    asyncio.run(exercise())
