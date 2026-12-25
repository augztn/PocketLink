import asyncio
import socket

import asyncssh
import pytest

from app.sftp_service import RestrictedSFTPServer, SFTPAuthServer, start_listener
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


def test_sftp_write_revocation_applies_to_an_existing_session(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        store.create_user("alice", PASSWORD, writable=True)
        store.set_enabled(True)
        connections = set()
        sock, port = _listener_socket()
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
                password=PASSWORD, known_hosts=None,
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


def test_sftp_host_key_persists_and_fingerprint_is_stable(tmp_path):
    async def exercise():
        store = SFTPStore(tmp_path / "sftp")
        connections = set()
        sock, port = _listener_socket()
        sock.close()
        listener, fingerprint = await start_listener(
            store, connections, "127.0.0.1", port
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
            store, connections, "127.0.0.1", second_port
        )
        try:
            assert second_fingerprint == fingerprint
            assert key_path.read_bytes() == key_bytes
        finally:
            second_listener.close()
            await second_listener.wait_closed()

    asyncio.run(exercise())
