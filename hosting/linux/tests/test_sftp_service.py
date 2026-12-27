import asyncio
import socket

import asyncssh
import pytest

from app.sftp_service import (
    RestrictedSFTPServer,
    SFTPAuthServer,
    run_sftp_service,
    start_listener,
)
from app.sftp_store import SFTPStore


PASSWORD = "A-long-and-unique-password-2026"


def _listener_socket():
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    sock.listen(10)
    sock.setblocking(False)
    return sock, sock.getsockname()[1]


def test_sftp_listener_enforces_read_only_chroot_and_no_shell(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        store.create_user("alice", PASSWORD)
        store.set_enabled(True)
        connections = set()
        sock, port = _listener_socket()
        listener = await asyncssh.create_server(
            lambda: SFTPAuthServer(store, connections, {}),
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
                password=PASSWORD, known_hosts=None,
            ) as connection:
                with pytest.raises(asyncssh.ChannelOpenError):
                    await connection.run("id")
                async with connection.start_sftp_client() as sftp:
                    assert all(name in {".", ".."} for name in await sftp.listdir("/"))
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


def test_sftp_public_key_authentication_and_password_fallback_revocation(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        store.create_user("alice", PASSWORD)
        client_key = asyncssh.generate_private_key("ssh-ed25519")
        store.add_public_key("alice", client_key.export_public_key().decode("utf-8"))
        store.set_enabled(True)
        connections = set()
        sock, port = _listener_socket()
        listener = await asyncssh.create_server(
            lambda: SFTPAuthServer(store, connections, {}),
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
            with pytest.raises(asyncssh.PermissionDenied):
                await asyncssh.connect(
                    "127.0.0.1", port, username="alice",
                    password=PASSWORD, known_hosts=None,
                )
            async with await asyncssh.connect(
                "127.0.0.1", port, username="alice",
                client_keys=[client_key], known_hosts=None,
            ) as connection:
                async with connection.start_sftp_client() as sftp:
                    assert all(name in {".", ".."} for name in await sftp.listdir("/"))
        finally:
            listener.close()
            await listener.wait_closed()
            for connection in list(connections):
                connection.close()

    asyncio.run(exercise())


def test_sftp_write_revocation_applies_to_an_existing_session(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        store.create_user("alice", PASSWORD, writable=True)
        store.set_enabled(True)
        connections = set()
        sock, port = _listener_socket()
        listener = await asyncssh.create_server(
            lambda: SFTPAuthServer(store, connections, {}),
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
                password=PASSWORD, known_hosts=None,
            ) as connection:
                async with connection.start_sftp_client() as sftp:
                    await sftp.put(__file__, "/uploaded.txt")
                    store.update_user("alice", writable=False)
                    with pytest.raises(asyncssh.SFTPError):
                        await sftp.put(__file__, "/blocked-after-revocation.txt")
                    store.update_user("alice", enabled=False)
                    with pytest.raises(asyncssh.SFTPError):
                        await sftp.listdir("/")
            assert not (store.home_for("alice") / "blocked-after-revocation.txt").exists()
        finally:
            listener.close()
            await listener.wait_closed()
            for connection in list(connections):
                connection.close()

    asyncio.run(exercise())


def test_sftp_host_key_persists_and_fingerprint_is_stable(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        connections = set()
        auth_failures = {}
        sock, port = _listener_socket()
        sock.close()
        listener, fingerprint = await start_listener(
            store, connections, auth_failures, "127.0.0.1", port
        )
        key_path = store.root / "ssh_host_ed25519_key"
        key_bytes = key_path.read_bytes()
        try:
            assert fingerprint.startswith("SHA256:")
            assert key_path.stat().st_mode & 0o777 == 0o600
        finally:
            listener.close()
            await listener.wait_closed()

        sock, second_port = _listener_socket()
        sock.close()
        second_listener, second_fingerprint = await start_listener(
            store, connections, auth_failures, "127.0.0.1", second_port
        )
        try:
            assert second_fingerprint == fingerprint
            assert key_path.read_bytes() == key_bytes
        finally:
            second_listener.close()
            await second_listener.wait_closed()

    asyncio.run(exercise())


def test_sidecar_enable_disable_lifecycle(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        store.create_user("alice", PASSWORD)
        sock, port = _listener_socket()
        sock.close()
        task = asyncio.create_task(
            run_sftp_service(store, "127.0.0.1", port, poll_interval=0.05)
        )

        async def wait_for(predicate):
            for _ in range(80):
                if predicate():
                    return
                await asyncio.sleep(0.05)
            raise AssertionError("SFTP sidecar did not reach the expected state")

        try:
            await wait_for(lambda: store.status(port)["online"])
            assert store.status(port)["listening"] is False

            store.set_enabled(True)
            await wait_for(lambda: store.status(port)["listening"] is True)
            async with await asyncssh.connect(
                "127.0.0.1", port, username="alice",
                password=PASSWORD, known_hosts=None,
            ) as connection:
                async with connection.start_sftp_client() as sftp:
                    assert all(name in {".", ".."} for name in await sftp.listdir("/"))
                store.set_enabled(False)
                await wait_for(lambda: store.status(port)["listening"] is False)
                await connection.wait_closed()
        finally:
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task

    asyncio.run(exercise())


def test_password_authentication_is_rate_limited_per_peer(tmp_path):
    store = SFTPStore(tmp_path / "sftp")
    store.create_user("alice", PASSWORD)
    server = SFTPAuthServer(store, set(), {})
    server.connection = type(
        "Connection",
        (),
        {"get_extra_info": lambda self, name: ("192.0.2.10", 2200)},
    )()

    for _ in range(5):
        assert not server.validate_password("alice", "wrong-password")
    assert not server.validate_password("alice", PASSWORD)

def test_password_rate_limit_cache_fails_closed_without_evicting_active_lockouts(monkeypatch):
    from app.sftp_service import (
        AUTH_FAILURE_WINDOW_SECONDS,
        MAX_AUTH_FAILURE_PEERS,
    )
    import app.sftp_service as sftp_service

    now = [100.0]
    monkeypatch.setattr(sftp_service.time, "monotonic", lambda: now[0])

    class RejectingStore:
        @staticmethod
        def verify_password(username, password):
            return False

    server = SFTPAuthServer(RejectingStore(), set(), {})

    class Connection:
        def __init__(self, address):
            self.address = address

        def get_extra_info(self, name):
            return (self.address, 2200)

    for index in range(MAX_AUTH_FAILURE_PEERS):
        address = f"192.0.{index // 256}.{index % 256}"
        server.connection = Connection(address)
        assert not server.validate_password("alice", "incorrect-password")

    first_peer = "192.0.0.0"
    assert len(server.auth_failures) == MAX_AUTH_FAILURE_PEERS
    assert len(server.auth_failures[first_peer]) == 1

    # A new source cannot evict an active peer or grow the bounded cache.
    server.connection = Connection("192.0.16.0")
    assert not server.validate_password("alice", "incorrect-password")
    assert len(server.auth_failures) == MAX_AUTH_FAILURE_PEERS
    assert first_peer in server.auth_failures
    assert "192.0.16.0" not in server.auth_failures

    # Once the window expires, stale entries are pruned and a new peer can try.
    now[0] += AUTH_FAILURE_WINDOW_SECONDS + 1
    server.connection = Connection("192.0.16.0")
    assert not server.validate_password("alice", "incorrect-password")
    assert len(server.auth_failures) == 1
    assert "192.0.16.0" in server.auth_failures
